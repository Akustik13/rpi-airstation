import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/connector.dart';
import '../station.dart';
import '../transport/ble_transport.dart';
import '../transport/cloud_transport.dart';
import '../transport/demo_transport.dart';
import '../transport/transport.dart';
import 'common.dart';
import 'pair_scan_page.dart';
import '../services/pairing.dart';

/// Вибір станції: Bluetooth поруч, хмара, або демо.
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key, required this.station});
  final Station station;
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

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      _lastBle = p.getString('last_ble');
      // автопідключення робить Connector (сервер → Bluetooth); тут — ручний вибір
      _auto = false;
    });
    _scanSub = FlutterBluePlus.onScanResults.listen((r) {
      if (!mounted) return;
      setState(() => _results = _sorted(r));
      _maybeAutoConnect();
    });
    _scanState = FlutterBluePlus.isScanning.listen((s) {
      if (mounted) setState(() => _scanning = s);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!connector.busy) _scan();
    });
  }

  @override
  void dispose() {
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
    final cfg = await Navigator.of(context).push<CloudConfig>(MaterialPageRoute(builder: (_) => const CloudSetupPage()));
    if (cfg != null) await _connect(CloudTransport(cfg), 'cloud');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('AirStation — підключення')),
      body: RefreshIndicator(
        onRefresh: _scan,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              color: const Color(0xFF12324A),
              child: ListTile(
                leading: const Icon(Icons.qr_code_scanner, color: kAccent, size: 32),
                title: const Text('Сканувати QR на станції', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Меню → Додаток → «Підключити телефон». Без паролів — усе налаштується саме'),
                trailing: const Icon(Icons.chevron_right),
                onTap: _busyId != null
                    ? null
                    : () async {
                        await FlutterBluePlus.stopScan();
                        if (!context.mounted) return;
                        await Navigator.of(context)
                            .push(MaterialPageRoute(builder: (_) => PairScanPage(station: widget.station)));
                      },
              ),
            ),
            const SizedBox(height: 8),
            Row(children: [
              const Expanded(child: SectionTitle('Bluetooth поруч')),
              if (_scanning)
                const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              else
                TextButton.icon(onPressed: _scan, icon: const Icon(Icons.refresh), label: const Text('Шукати')),
            ]),
            if (_results.isEmpty)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _scanning
                        ? 'Шукаю станцію…'
                        : 'Нічого не знайдено. Переконайтесь, що станція увімкнена і Bluetooth на ній працює '
                            '(Меню → Додаток на станції).',
                    style: const TextStyle(color: kMuted),
                  ),
                ),
              ),
            for (final r in _results)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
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
            const SectionTitle('Через інтернет'),
            Card(
              child: ListTile(
                leading: const Icon(Icons.cloud_outlined, color: kAccent),
                title: const Text('Хмара (MQTT)'),
                subtitle: const Text('Керування станцією з будь-якого місця'),
                trailing: _busyId == 'cloud'
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.chevron_right),
                onTap: _busyId != null ? null : _openCloud,
              ),
            ),
            const SizedBox(height: 8),
            Card(
              child: ListTile(
                leading: const Icon(Icons.play_circle_outline, color: kMuted),
                title: const Text('Демо-режим'),
                subtitle: const Text('Подивитися додаток без станції'),
                onTap: _busyId != null ? null : () => _connect(DemoTransport(), 'demo'),
              ),
            ),
            ValueListenableBuilder<String?>(
              valueListenable: connector.status,
              builder: (_, s, _) => s == null
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(children: [
                        const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                        const SizedBox(width: 10),
                        Expanded(child: Text(s, style: const TextStyle(color: kMuted))),
                      ]),
                    ),
            ),
            if (_auto && _busyId == null && _scanning)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text('Автопідключення: знайома станція підключиться сама, щойно буде знайдена',
                    style: TextStyle(color: kMuted, fontSize: 12)),
              ),
            if (_msg != null)
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: Text(_msg!, style: const TextStyle(color: kBad)),
              ),
          ],
        ),
      ),
    );
  }
}

/// Налаштування хмари на телефоні (ті самі дані, що в станції: cloud_*).
class CloudSetupPage extends StatefulWidget {
  const CloudSetupPage({super.key});
  @override
  State<CloudSetupPage> createState() => _CloudSetupPageState();
}

class _CloudSetupPageState extends State<CloudSetupPage> {
  final _host = TextEditingController(), _port = TextEditingController(text: '8883');
  final _user = TextEditingController(), _pass = TextEditingController(), _id = TextEditingController();
  final _lan = TextEditingController(), _hubUser = TextEditingController(), _hubPass = TextEditingController();
  bool _tls = true;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      setState(() {
        _host.text = p.getString('cloud_host') ?? kDefaultCloudHost;
        _port.text = p.getString('cloud_port') ?? '443';
        _lan.text = p.getString('cloud_lan') ?? kDefaultLanHost;
        _hubUser.text = p.getString('hub_user') ?? '';
        _hubPass.text = p.getString('hub_pass') ?? '';
        _user.text = p.getString('cloud_user') ?? '';
        _pass.text = p.getString('cloud_pass') ?? '';
        _id.text = p.getString('cloud_device_id') ?? kDefaultDeviceId;
        _tls = p.getBool('cloud_tls') ?? true;
      });
    });
  }

  Future<void> _go() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('cloud_host', _host.text.trim());
    await p.setString('cloud_port', _port.text.trim());
    await p.setString('cloud_user', _user.text.trim());
    await p.setString('cloud_pass', _pass.text);
    await p.setString('cloud_device_id', _id.text.trim());
    await p.setBool('cloud_tls', _tls);
    await p.setString('cloud_lan', _lan.text.trim());
    await p.setString('hub_user', _hubUser.text.trim());
    await p.setString('hub_pass', _hubPass.text);
    await Connector.refreshPhoneCloud();
    if (!mounted) return;
    Navigator.of(context).pop(CloudConfig(
      host: _host.text.trim(),
      port: int.tryParse(_port.text.trim()) ?? 8883,
      tls: _tls,
      user: _user.text.trim(),
      pass: _pass.text,
      deviceId: _id.text.trim(),
    ));
  }

  Widget _f(TextEditingController c, String label, {bool obscure = false, TextInputType? kb}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          obscureText: obscure,
          keyboardType: kb,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Хмара')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          const Text(
            'Вкажіть ті самі дані брокера, що й на станції (Налаштування → Хмара). '
            'ID станції видно на станції або в додатку після підключення по Bluetooth. '
            'Простіше — відсканувати QR на станції.',
            style: TextStyle(color: kMuted),
          ),
          const SizedBox(height: 16),
          _f(_host, 'Сервер: https://ваш-домен (через HTTPS) або хост брокера'),
          _f(_port, 'Порт', kb: TextInputType.number),
          SwitchListTile(value: _tls, onChanged: (v) => setState(() => _tls = v), title: const Text('TLS (шифрування)')),
          _f(_user, 'Логін'),
          _f(_pass, 'Пароль', obscure: true),
          _f(_id, 'ID станції (напр. airstation-pi5)'),
          _f(_lan, 'Сервер у домашній мережі (запасний)'),
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Логін веб-панелі — для швидкого завантаження фото через сервер (необов\'язково)',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ),
          _f(_hubUser, 'Логін веб-панелі'),
          _f(_hubPass, 'Пароль веб-панелі', obscure: true),
          FilledButton.icon(onPressed: _go, icon: const Icon(Icons.cloud_done_outlined), label: const Text('Підключитися')),
        ]),
      );
}
