import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/connector.dart';
import '../station.dart';
import 'common.dart';

/// Wi-Fi станції через Bluetooth: які мережі бачить, підключити до нової, забути.
/// Ops станції v6.71: wifi_status, wifi_scan, wifi_connect, wifi_forget (лише по BLE).
class WifiPage extends StatefulWidget {
  const WifiPage({super.key, required this.station});
  final Station station;
  @override
  State<WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends State<WifiPage> {
  Map<String, dynamic>? _status;
  List<Map<String, dynamic>> _nets = [];
  bool _scanning = false, _connecting = false;
  String? _msg, _err;
  Timer? _poll;

  Station get st => widget.station;
  bool get _viaBle => st.connected && !st.lost && (st.label.startsWith('BLE') || st.label.startsWith('Демо'));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    if (!st.connected) {
      setState(() => _msg = 'Підключаюсь до станції…');
      await connector.run(manual: true);
      if (!mounted) return;
      setState(() => _msg = null);
    }
    if (!_viaBle) {
      setState(() {});
      return;
    }
    await _refreshStatus();
    await _scan();
  }

  Future<void> _refreshStatus() async {
    try {
      final r = await st.request('wifi_status', null, const Duration(seconds: 10));
      if (mounted) setState(() => _status = r);
    } catch (e) {
      if (mounted) setState(() => _err = _human(e));
    }
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _err = null;
    });
    try {
      final r = await st.request('wifi_scan', {'max': 25}, const Duration(seconds: 35));
      final nets = ((r['nets'] as List?) ?? []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      nets.sort((a, b) {
        if ((a['active'] == true) != (b['active'] == true)) return a['active'] == true ? -1 : 1;
        return ((b['signal'] as num?) ?? 0).compareTo((a['signal'] as num?) ?? 0);
      });
      if (mounted) setState(() => _nets = nets);
    } catch (e) {
      if (mounted) setState(() => _err = _human(e));
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  String _human(Object e) {
    final s = '$e'.replaceFirst('Exception: ', '');
    if (s.contains('busy')) return 'Станція ще підключається до попередньої мережі — зачекайте';
    if (s.toLowerCase().contains('auth') || s.toLowerCase().contains('pin')) return 'Потрібен PIN станції (Налаштування → PIN)';
    return s;
  }

  Future<void> _connect(String ssid, {bool open = false, bool saved = false, bool hidden = false}) async {
    String? pass;
    if (!open && !saved) {
      pass = await _askPass(ssid);
      if (pass == null) return;
    }
    setState(() {
      _connecting = true;
      _err = null;
      _msg = 'Станція підключається до «$ssid»…';
    });
    try {
      await st.request('wifi_connect', {'ssid': ssid, 'pass': ?pass, if (hidden) 'hidden': true},
          const Duration(seconds: 15));
      final until = DateTime.now().add(const Duration(seconds: 60));
      _poll?.cancel();
      while (mounted && DateTime.now().isBefore(until)) {
        await Future.delayed(const Duration(seconds: 2));
        Map<String, dynamic> r;
        try {
          r = await st.request('wifi_status', null, const Duration(seconds: 8));
        } catch (_) {
          continue; // зв'язок по BLE може смикнутись під час перемикання Wi-Fi
        }
        final last = (r['last'] as Map?) ?? {};
        if (mounted) setState(() => _status = r);
        if (last['state'] == 'ok') {
          setState(() => _msg = 'Готово: станція в мережі «$ssid»${r['ip'] != null ? ' (${r['ip']})' : ''}');
          break;
        }
        if (last['state'] == 'error') {
          setState(() {
            _msg = null;
            _err = 'Не вдалося: ${last['msg'] ?? 'помилка'}${(last['msg'] ?? '').toString().contains('ecret') ? ' — мабуть, невірний пароль' : ''}';
          });
          break;
        }
      }
      if (mounted && _msg != null && _msg!.startsWith('Станція підключається')) {
        setState(() => _msg = 'Станція ще підключається — перевірте за хвилину');
      }
      await _scan();
    } catch (e) {
      if (mounted) {
        setState(() {
          _msg = null;
          _err = _human(e);
        });
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _forget(String ssid) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Забути «$ssid»?'),
        content: const Text('Станція більше не підключатиметься до цієї мережі сама.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Забути')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await st.request('wifi_forget', {'ssid': ssid});
      await _scan();
    } catch (e) {
      if (mounted) setState(() => _err = _human(e));
    }
  }

  Future<String?> _askPass(String ssid) {
    final c = TextEditingController();
    var show = false;
    return showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text('Пароль до «$ssid»'),
          content: TextField(
            controller: c,
            autofocus: true,
            obscureText: !show,
            decoration: InputDecoration(
              labelText: 'Пароль Wi-Fi',
              suffixIcon: IconButton(
                icon: Icon(show ? Icons.visibility_off : Icons.visibility),
                onPressed: () => set(() => show = !show),
              ),
            ),
            onSubmitted: (v) => Navigator.pop(ctx, v),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
            FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Підключити')),
          ],
        ),
      ),
    );
  }

  Future<void> _hidden() async {
    final c = TextEditingController();
    final ssid = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Прихована мережа'),
        content: TextField(controller: c, autofocus: true, decoration: const InputDecoration(labelText: 'Назва мережі (SSID)')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Далі')),
        ],
      ),
    );
    if (ssid != null && ssid.isNotEmpty) await _connect(ssid, hidden: true);
  }

  IconData _bars(num s) => s >= 70
      ? Icons.network_wifi
      : s >= 45
          ? Icons.network_wifi_3_bar
          : s >= 25
              ? Icons.network_wifi_2_bar
              : Icons.network_wifi_1_bar;

  Widget _current() {
    final s = _status;
    if (s == null) return const SizedBox.shrink();
    final on = s['connected'] == true;
    return Card(
      child: ListTile(
        leading: Icon(on ? Icons.wifi : Icons.wifi_off, color: on ? kGood : kWarn, size: 30),
        title: Text(on ? 'Станція в мережі «${s['ssid'] ?? ''}»' : 'Станція не підключена до Wi-Fi'),
        subtitle: Text(
          on ? [if (s['ip'] != null) 'IP ${s['ip']}', if (s['signal'] != null) 'сигнал ${s['signal']}%'].join(' · ')
              : (s['available'] == false ? 'Wi-Fi на станції недоступний' : 'Виберіть мережу нижче'),
          style: const TextStyle(color: kMuted),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Wi-Fi станції'),
          actions: [
            if (_viaBle)
              IconButton(onPressed: _scanning || _connecting ? null : _scan, icon: const Icon(Icons.refresh)),
          ],
        ),
        body: ListenableBuilder(
          listenable: st,
          builder: (_, _) => ListView(padding: const EdgeInsets.all(16), children: [
            if (!_viaBle) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Row(children: [
                      Icon(Icons.bluetooth, color: kAccent),
                      SizedBox(width: 8),
                      Expanded(child: Text('Потрібен Bluetooth', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16))),
                    ]),
                    const SizedBox(height: 8),
                    Text(
                      st.connected
                          ? 'Wi-Fi станції змінюється лише по Bluetooth (зараз зв\'язок через ${st.label}). Підійдіть до станції і підключіться по Bluetooth.'
                          : 'Підійдіть до станції з увімкненим Bluetooth — додаток підключиться сам.',
                      style: const TextStyle(color: kMuted),
                    ),
                    if (_msg != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_msg!)),
                    const SizedBox(height: 8),
                    FilledButton.tonal(
                      onPressed: () async {
                        if (st.connected) await st.disconnect();
                        await _start();
                      },
                      child: const Text('Підключитися по Bluetooth'),
                    ),
                  ]),
                ),
              ),
            ] else ...[
              _current(),
              const SizedBox(height: 8),
              if (_msg != null || _connecting)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(children: [
                    if (_connecting) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                    if (_connecting) const SizedBox(width: 10),
                    Expanded(child: Text(_msg ?? '')),
                  ]),
                ),
              if (_err != null)
                Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(_err!, style: const TextStyle(color: kBad))),
              Row(children: [
                const Expanded(child: SectionTitle('Мережі поруч зі станцією')),
                if (_scanning) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
              ]),
              if (_nets.isEmpty && !_scanning)
                const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Мереж не знайдено. Натисніть ⟳ щоб шукати ще раз.', style: TextStyle(color: kMuted)),
                ),
              if (_nets.isNotEmpty)
                Card(
                  child: Column(children: [
                    for (final (i, n) in _nets.indexed) ...[
                      if (i > 0) const Divider(height: 1, indent: 56),
                      ListTile(
                        leading: Icon(_bars((n['signal'] as num?) ?? 0),
                            color: n['active'] == true ? kGood : kAccent),
                        title: Text('${n['ssid']}', maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          [
                            if (n['active'] == true) 'підключено',
                            if (n['saved'] == true && n['active'] != true) 'збережена',
                            n['open'] == true ? 'відкрита' : '${n['security'] ?? 'захищена'}',
                            '${n['signal'] ?? '?'}%',
                          ].join(' · '),
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                          if (n['open'] != true) const Icon(Icons.lock_outline, size: 16, color: kMuted),
                          if (n['saved'] == true)
                            IconButton(
                              tooltip: 'Забути',
                              onPressed: _connecting ? null : () => _forget('${n['ssid']}'),
                              icon: const Icon(Icons.delete_outline, size: 20),
                            ),
                        ]),
                        onTap: _connecting || n['active'] == true
                            ? null
                            : () => _connect('${n['ssid']}', open: n['open'] == true, saved: n['saved'] == true),
                      ),
                    ],
                  ]),
                ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: _connecting ? null : _hidden,
                icon: const Icon(Icons.add),
                label: const Text('Прихована мережа'),
              ),
            ],
          ]),
        ),
      );
}
