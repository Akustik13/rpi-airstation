import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'pairing.dart';
import '../transport/ble_transport.dart';
import '../transport/cloud_transport.dart';

/// Автопідключення: спершу сервер (інтернет), потім Bluetooth.
/// Якщо нічого не вийшло — архівні дані й повторні спроби у фоні (30 с → 1 → 2 → 5 хв).
class Connector {
  Connector(this.st) {
    st.addListener(_watchLost);
  }
  final Station st;

  /// Що зараз робимо (для показу): null — нічого.
  final status = ValueNotifier<String?>(null);
  bool get busy => _busy;
  bool _busy = false;
  Timer? _retry, _lostTimer;
  int _fails = 0;
  bool enabled = true;

  static Future<CloudConfig?> savedCloud() async {
    final p = await SharedPreferences.getInstance();
    final host = p.getString('cloud_host') ?? '';
    final id = p.getString('cloud_device_id') ?? '';
    if (host.isEmpty || id.isEmpty) return null;
    return CloudConfig(
      host: host,
      port: int.tryParse(p.getString('cloud_port') ?? '') ?? 8883,
      tls: p.getBool('cloud_tls') ?? true,
      user: p.getString('cloud_user') ?? '',
      pass: p.getString('cloud_pass') ?? '',
      deviceId: id,
    );
  }

  /// Той самий сервер у домашній мережі (якщо зовнішня адреса через проксі недоступна).
  static Future<CloudConfig?> savedLan() async {
    final c = await savedCloud();
    if (c == null) return null;
    final p = await SharedPreferences.getInstance();
    final lan = (p.getString('cloud_lan') ?? (c.host == kDefaultCloudHost ? kDefaultLanHost : '')).trim();
    if (lan.isEmpty || lan == c.host) return null;
    return CloudConfig(host: lan, port: c.port, tls: c.tls, user: c.user, pass: c.pass, deviceId: c.deviceId);
  }

  /// Налаштування для завантаження фото через сервер: окремий логін додатку (hub_user), якщо є.
  static Future<CloudConfig> hubAuth(CloudConfig c) async {
    final p = await SharedPreferences.getInstance();
    final u = p.getString('hub_user') ?? '';
    if (u.isEmpty) return c;
    return CloudConfig(host: c.host, port: c.port, tls: c.tls, user: u, pass: p.getString('hub_pass') ?? '', deviceId: c.deviceId);
  }

  Future<String?> _pin() async => (await SharedPreferences.getInstance()).getString('pin');

  /// Спробувати підключитися зараз. true — підключено.
  Future<bool> run({bool manual = false}) async {
    if (_busy) return false;
    if (st.connected && !st.lost) return true;
    _busy = true;
    _retry?.cancel();
    try {
      final p = await SharedPreferences.getInstance();
      if (!manual && !(p.getBool('auto_connect') ?? true)) return false;
      final pin = await _pin();
      final cfg = await savedCloud();
      if (cfg != null) {
        status.value = 'Підключення через інтернет…';
        if (await _try(() => st.connect(CloudTransport(cfg), pin: pin), const Duration(seconds: 15))) {
          return _ok();
        }
        final lan = await savedLan();
        if (lan != null) {
          status.value = 'Пробую сервер у домашній мережі…';
          if (await _try(() => st.connect(CloudTransport(lan), pin: pin), const Duration(seconds: 8))) {
            return _ok();
          }
        }
      }
      status.value = 'Шукаю станцію по Bluetooth…';
      final dev = await _findBle(p.getString('last_ble'), p.getString('last_ble_name'));
      if (dev != null) {
        status.value = 'Підключення по Bluetooth…';
        if (await _try(() => st.connect(BleTransport(dev.$1, name: dev.$2), pin: pin), const Duration(seconds: 25))) {
          await p.setString('last_ble', dev.$1.remoteId.str);
          return _ok();
        }
      }
      // нічого не доступно — архів і повтор у фоні
      if (st.offline) st.clearError();
      if (!st.offline && !st.connected) await st.loadCache();
      _fails++;
      _schedule();
      return false;
    } finally {
      _busy = false;
      if (status.value != null && !st.connected) status.value = null;
    }
  }

  bool _ok() {
    _fails = 0;
    _retry?.cancel();
    status.value = null;
    return true;
  }

  void _schedule() {
    if (!enabled) return;
    final sec = const [30, 60, 120, 300][(_fails - 1).clamp(0, 3)];
    _retry?.cancel();
    _retry = Timer(Duration(seconds: sec), () => run());
  }

  /// Коли ми в архівному режимі — коли буде наступна спроба (для підказки).
  bool get retrying => _retry?.isActive ?? false;

  Future<bool> _try(Future<void> Function() f, Duration t) async {
    try {
      await f().timeout(t);
      return st.connected;
    } catch (_) {
      return false;
    }
  }

  /// Знайти станцію: знайомий MAC або єдина AirStation в ефірі.
  Future<(BluetoothDevice, String)?> _findBle(String? last, [String? lastName]) async {
    try {
      if (!await FlutterBluePlus.isSupported) return null;
      if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) return null;
      final done = Completer<(BluetoothDevice, String)?>();
      final seen = <String, ScanResult>{};
      final sub = FlutterBluePlus.onScanResults.listen((rs) {
        for (final r in rs) {
          final isSt = r.advertisementData.serviceUuids.contains(nusService) ||
              r.advertisementData.advName.toLowerCase().contains('airstation');
          final nm = r.advertisementData.advName;
          final known = r.device.remoteId.str.toUpperCase() == last?.toUpperCase() ||
              (lastName != null && lastName.isNotEmpty && nm == lastName);
          if (known && !done.isCompleted) {
            done.complete((r.device, r.advertisementData.advName));
          }
          if (isSt) seen[r.device.remoteId.str] = r;
        }
      });
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
      final res = await done.future.timeout(const Duration(seconds: 9), onTimeout: () {
        if (last == null && seen.length == 1) {
          final r = seen.values.first;
          return (r.device, r.advertisementData.advName);
        }
        return null;
      });
      await sub.cancel();
      await FlutterBluePlus.stopScan();
      return res;
    } catch (_) {
      return null;
    }
  }

  /// Зв'язок «втрачено» понад 6 с — перепідключаємось сам.
  void _watchLost() {
    if (st.connected && st.lost) {
      _lostTimer ??= Timer(const Duration(seconds: 6), () {
        _lostTimer = null;
        if (st.connected && st.lost) run();
      });
    } else {
      _lostTimer?.cancel();
      _lostTimer = null;
    }
  }

  void stop() {
    enabled = false;
    _retry?.cancel();
  }
}

/// Єдиний на застосунок (створюється в main).
late Connector connector;
