import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/app_mode.dart';
import '../services/connector.dart';
import '../station.dart';
import '../transport/ble_transport.dart';
import '../transport/demo_transport.dart';
import '../transport/transport.dart';
import 'cloud_link_page.dart';
import 'common.dart';
import 'pair_scan_page.dart';

/// Вибір станції: Bluetooth поруч, хмара, демо — або лише мітки без станції.
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.station, this.pushed = false});
  final Station station;

  /// Відкрито поверх іншої сторінки (з режиму «лише мітки»): після підключення закривається сама.
  final bool pushed;
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  List<ScanResult> _results = [];
  bool _scanning = false;
  String? _msg;
  String? _busyId;
  StreamSubscription? _scanSub, _scanState;
  String? _lastBle;
  bool _auto = true, _autoTried = false;

  /// Показувати пошук Bluetooth (на новій установці — лише коли людина обере «Bluetooth»).
  bool _showBle = false;

  bool _popped = false;
  void _onStation() {
    if (!widget.pushed || _popped || !widget.station.showHome || !mounted) return;
    _popped = true;
    Navigator.of(context).maybePop();
  }

  @override
  void initState() {
    super.initState();
    widget.station.addListener(_onStation);
    SharedPreferences.getInstance().then((p) {
      _lastBle = p.getString('last_ble');
      // автопідключення робить Connector (сервер → Bluetooth); тут — ручний вибір
      _auto = false;
      // станцію вже колись підключали по Bluetooth — одразу шукаємо її; нова установка — стартовий екран
      if (_lastBle != null && mounted) {
        setState(() => _showBle = true);
        if (!connector.busy) _scan();
      }
    });
    _scanSub = FlutterBluePlus.onScanResults.listen((r) {
      if (!mounted) return;
      setState(() => _results = _sorted(r));
      _maybeAutoConnect();
    });
    _scanState = FlutterBluePlus.isScanning.listen((s) {
      if (mounted) setState(() => _scanning = s);
    });
  }

  @override
  void dispose() {
    widget.station.removeListener(_onStation);
    _scanSub?.cancel();
    _scanState?.cancel();
    FlutterBluePlus.stopScan();
    super.dispose();
  }

  static bool _isStation(ScanResult r) =>
      r.advertisementData.serviceUuids.contains(nusService) ||
      r.advertisementData.advName.toLowerCase().contains('airstation');

  List<ScanResult> _sorted(List<ScanResult> r) {
    final l = r.where((x) => x.advertisementData.advName.isNotEmpty || _isStation(x)).toList();
    l.sort((a, b) {
      final sa = _isStation(a) ? 0 : 1, sb = _isStation(b) ? 0 : 1;
      return sa != sb ? sa - sb : b.rssi - a.rssi;
    });
    return l;
  }

  /// Автопідключення: знайома станція (останній MAC) або єдина знайдена AirStation.
  void _maybeAutoConnect() {
    if (!_auto || _autoTried || _busyId != null) return;
    final stations = _results.where(_isStation).toList();
    ScanResult? pick;
    for (final r in _results) {
      if (r.device.remoteId.str == _lastBle) pick = r;
    }
    if (pick == null && _lastBle == null && stations.length == 1) pick = stations.first;
    if (pick == null) return;
    _autoTried = true;
    _connect(BleTransport(pick.device, name: pick.advertisementData.advName), pick.device.remoteId.str);
  }

  Future<void> _scan() async {
    setState(() => _msg = null);
    try {
      if (!await FlutterBluePlus.isSupported) {
        setState(() => _msg = 'Bluetooth LE не підтримується на цьому пристрої');
        return;
      }
      if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) {
        try {
          await FlutterBluePlus.turnOn();
        } catch (_) {}
      }
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 12));
    } catch (e) {
      setState(() => _msg = 'Не вдалося почати пошук: $e');
    }
  }

  Future<String?> _savedPin() async => (await SharedPreferences.getInstance()).getString('pin');

  Future<void> _connect(Transport t, String busyId) async {
    await FlutterBluePlus.stopScan();
    setState(() {
      _busyId = busyId;
      _msg = null;
    });
    try {
      await widget.station.connect(t, pin: await _savedPin());
      final p = await SharedPreferences.getInstance();
      if (t is BleTransport) await p.setString('last_ble', t.device.remoteId.str);
    } catch (e) {
      if (mounted) setState(() => _msg = widget.station.error ?? '$e');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _openCloud() async {
    await FlutterBluePlus.stopScan();
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => CloudLinkPage(station: widget.station)));
  }

  Widget _option({
    required IconData icon,
    required String title,
    required String sub,
    required VoidCallback? onTap,
    bool primary = false,
    Widget? trailing,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Card(
          color: primary ? const Color(0xFF12324A) : null,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _busyId != null ? null : onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
              child: Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: kAccent.withValues(alpha: primary ? 0.22 : 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: kAccent, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                    const SizedBox(height: 2),
                    Text(sub, style: const TextStyle(color: kMuted, fontSize: 12.5)),
                  ]),
                ),
                trailing ?? const Icon(Icons.chevron_right, color: kMuted),
              ]),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.pushed ? AppBar(title: const Text('Підключити станцію')) : null,
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _scan,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
            children: [
              Row(children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.asset('assets/logo.png', width: 48, height: 48, errorBuilder: (_, _, _) => const SizedBox()),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('AirStation', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600)),
                    Text('Підключіть свою станцію', style: TextStyle(color: kMuted)),
                  ]),
                ),
              ]),
              const SizedBox(height: 22),
              _option(
                icon: Icons.cloud_outlined,
                title: 'Через інтернет',
                sub: 'Лише пароль сервера — станція доступна звідусіль',
                primary: true,
                onTap: _openCloud,
              ),
              _option(
                icon: Icons.qr_code_scanner,
                title: 'Сканувати QR станції',
                sub: 'На станції: Меню → «Підключити телефон». Без паролів',
                onTap: () async {
                  await FlutterBluePlus.stopScan();
                  if (!context.mounted) return;
                  await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PairScanPage(station: widget.station)));
                },
              ),
              _option(
                icon: Icons.bluetooth_searching,
                title: 'Bluetooth поруч',
                sub: 'Знайти станцію поблизу і підключитися напряму',
                trailing: _scanning
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(_showBle ? Icons.refresh : Icons.chevron_right, color: kMuted),
                onTap: () {
                  setState(() => _showBle = true);
                  _scan();
                },
              ),
              if (_showBle) ...[
                if (_results.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                    child: Text(
                      _scanning
                          ? 'Шукаю станцію…'
                          : 'Нічого не знайдено. Переконайтесь, що станція увімкнена і Bluetooth на ній працює.',
                      style: const TextStyle(color: kMuted),
                    ),
                  ),
                for (final r in _results)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8, left: 12),
                    child: Card(
                      child: ListTile(
                        leading: Icon(_isStation(r) ? Icons.sensors : Icons.bluetooth,
                            color: _isStation(r) ? kAccent : kMuted),
                        title: Text(r.advertisementData.advName.isEmpty ? r.device.remoteId.str : r.advertisementData.advName),
                        subtitle: Text('${r.device.remoteId.str} · ${r.rssi} dBm'),
                        trailing: _busyId == r.device.remoteId.str
                            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.chevron_right),
                        onTap: _busyId != null
                            ? null
                            : () => _connect(BleTransport(r.device, name: r.advertisementData.advName), r.device.remoteId.str),
                      ),
                    ),
                  ),
              ],
              if (!widget.pushed)
                _option(
                  icon: Icons.sensors,
                  title: 'Лише мітки, без станції',
                  sub: 'Телефон сам читає мітки поруч: температура, вологість, повітря',
                  onTap: () async {
                    await FlutterBluePlus.stopScan();
                    await AppMode.setMode('tags');
                  },
                ),
              _option(
                icon: Icons.play_circle_outline,
                title: 'Демо-режим',
                sub: 'Подивитися додаток без станції',
                onTap: () => _connect(DemoTransport(), 'demo'),
              ),
              ValueListenableBuilder<String?>(
                valueListenable: connector.status,
                builder: (_, s, _) => s == null
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 8),
                        child: Row(children: [
                          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                          const SizedBox(width: 10),
                          Expanded(child: Text(s, style: const TextStyle(color: kMuted))),
                        ]),
                      ),
              ),
              if (_msg != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_msg!, style: const TextStyle(color: kBad)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
