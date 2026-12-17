import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'account.dart';
import 'alerts.dart';
import 'link_diag.dart';
import 'pairing.dart';
import 'presence.dart';
import '../transport/ble_transport.dart';
import '../transport/cloud_io.dart' show wsUrl, wsPort;
import '../transport/cloud_transport.dart';

/// Автопідключення: спершу сервер (інтернет), потім Bluetooth.
/// Якщо нічого не вийшло — архівні дані й повторні спроби у фоні (30 с → 1 → 2 → 5 хв).
class Connector {
  Connector(this.st) {
    st.addListener(_watchLost);
    refreshPhoneCloud();
  }
  final Station st;

  /// Що зараз робимо (для показу): null — нічого.
  final status = ValueNotifier<String?>(null);

  /// Остання помилка підключення через інтернет (показується в UI); null — не було / вдалося.
  final cloudError = ValueNotifier<String?>(null);

  /// Чому немає зв'язку через інтернет: немає інтернету / сервер / станція офлайн (null — невідомо або все добре).
  final diag = ValueNotifier<LinkDiag?>(null);

  /// Чи телефон знає, як підключатись через інтернет (сервер + ID + пароль збережені).
  static final phoneCloudReady = ValueNotifier<bool?>(null);
  static Future<void> refreshPhoneCloud() async {
    final c = await savedCloud();
    phoneCloudReady.value = c != null && c.pass.isNotEmpty;
  }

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
    // особистий акаунт із дозволеним доступом: логін 'token' + токен входу (і для MQTT, і для REST)
    final tok = p.getString('acc_token') ?? '';
    final useTok = tok.isNotEmpty && p.getString('acc_st_status') == 'active';
    return CloudConfig(
      host: host,
      port: int.tryParse(p.getString('cloud_port') ?? '') ?? 8883,
      tls: p.getBool('cloud_tls') ?? true,
      user: useTok ? 'token' : (p.getString('cloud_user') ?? ''),
      pass: useTok ? tok : (p.getString('cloud_pass') ?? ''),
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
    if (c.user == 'token') return c; // особистий акаунт — той самий токен
    final u = p.getString('hub_user') ?? '';
    if (u.isEmpty) return c;
    return CloudConfig(
      host: c.host,
      port: c.port,
      tls: c.tls,
      user: u,
      pass: p.getString('hub_pass') ?? '',
      deviceId: c.deviceId,
    );
  }

  Future<String?> _pin() async => (await SharedPreferences.getInstance()).getString('pin');

  /// Спробувати підключитися зараз. true — підключено.
  Future<bool> run({bool manual = false}) async {
    if (_busy) {
      debugPrint('[conn] run(manual=$manual): уже виконується');
      return false;
    }
    if (st.connected && !st.lost) return true;
    debugPrint('[conn] run(manual=$manual) connected=${st.connected} lost=${st.lost} via=${st.label}');
    _busy = true;
    _retry?.cancel();
    try {
      final p = await SharedPreferences.getInstance();
      if (!manual && !(p.getBool('auto_connect') ?? true)) return false;
      final pin = await _pin();
      final cfg = await savedCloud();
      await refreshPhoneCloud();
      if (cfg == null) {
        debugPrint('[conn] хмара: на телефоні не збережено сервер/ID — пропускаю');
      } else if (cfg.pass.isEmpty) {
        debugPrint('[conn] хмара: ${cfg.host} без пароля — пропускаю');
        cloudError.value = 'на телефоні не збережено пароль сервера';
      } else {
        debugPrint(
          '[conn] хмара: ${cfg.host} → ${wsUrl(cfg.host) ?? cfg.host}'
          '${wsUrl(cfg.host) != null ? ' порт ${wsPort(cfg.host)}' : ':${cfg.port}'} id=${cfg.deviceId}',
        );
        status.value = 'Підключення через інтернет…';
        final ct = CloudTransport(cfg, presence: await PhoneId.me());
        final e = await _tryErr(() => st.connect(ct, pin: pin), const Duration(seconds: 15));
        if (e == null) {
          cloudError.value = null;
          diag.value = null;
          debugPrint('[conn] хмара: підключено');
          return _ok();
        }
        cloudError.value = e;
        debugPrint('[conn] хмара: не вдалося — $e');
        diag.value = LinkDiag.of(
          brokerUp: ct.brokerUp,
          peerStatus: ct.peerStatus,
          stateTs: ct.lastStateTs,
          dnsOk: ct.brokerUp || await CloudTransport.hostResolves(cfg.host),
          host: (Uri.tryParse(cfg.host)?.host ?? '').isEmpty ? cfg.host : Uri.parse(cfg.host).host,
        );
        debugPrint('[conn] діагностика: ${diag.value?.title ?? '—'}');
        final lan = await savedLan();
        if (lan != null) {
          status.value = 'Пробую сервер у домашній мережі…';
          debugPrint('[conn] LAN: ${lan.host}');
          final me = await PhoneId.me();
          final e2 = await _tryErr(() => st.connect(CloudTransport(lan, presence: me), pin: pin), const Duration(seconds: 8));
          if (e2 == null) {
            debugPrint('[conn] LAN: підключено');
            return _ok();
          }
          debugPrint('[conn] LAN: не вдалося — $e2');
        }
      }
      if (!manual && p.getString('last_ble') == null && p.getString('last_ble_name') == null) {
        // нова установка: Bluetooth не шукаємо сам — людина вибирає спосіб на стартовому екрані
        debugPrint('[conn] BLE: станцію ще не прив\'язано — без автопошуку');
        if (st.offline) st.clearError();
        if (!st.offline && !st.connected) await st.loadCache();
        return false;
      }
      status.value = 'Шукаю станцію по Bluetooth…';
      final dev = await _findBle(p.getString('last_ble'), p.getString('last_ble_name'));
      debugPrint('[conn] BLE: ${dev == null ? 'станцію не знайдено' : 'знайдено ${dev.$2} ${dev.$1.remoteId.str}'}');
      if (dev != null) {
        status.value = 'Підключення по Bluetooth…';
        if (await _try(() => st.connect(BleTransport(dev.$1, name: dev.$2), pin: pin), const Duration(seconds: 25))) {
          await p.setString('last_ble', dev.$1.remoteId.str);
          return _ok();
        }
      }
      debugPrint(
        '[conn] нічого не вдалося — архівні дані, повтор через ${const [30, 60, 120, 300][_fails.clamp(0, 3)]} с',
      );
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
    _checkAccount();
    if (!(st.label.startsWith('BLE') && diag.value?.problem == LinkProblem.stationOffline)) diag.value = null;
    _retry?.cancel();
    status.value = null;
    return true;
  }

  /// Після підключення: оновити статус акаунта і сповістити власника про нові запити доступу.
  static DateTime? _accChecked;
  static Future<void> _checkAccount() async {
    if (_accChecked != null && DateTime.now().difference(_accChecked!) < const Duration(minutes: 10)) return;
    _accChecked = DateTime.now();
    try {
      final me = await Account.refresh();
      if (me == null) return;
      for (final m in await Account.newPending(me)) {
        await Alerts.notify(
          4100 + (m['id'].hashCode & 0xff),
          'Запит на доступ до станції',
          '${m['name'] ?? m['email']} просить доступ. Відкрийте «Люди і акаунт», щоб дозволити.',
          channel: 'people',
          payload: 'airstation://people',
        );
      }
    } catch (e) {
      debugPrint('[acc] перевірка: $e');
    }
  }

  void _schedule() {
    if (!enabled) return;
    final sec = const [30, 60, 120, 300][(_fails - 1).clamp(0, 3)];
    _retry?.cancel();
    _retry = Timer(Duration(seconds: sec), () => run());
  }

  /// Коли ми в архівному режимі — коли буде наступна спроба (для підказки).
  bool get retrying => _retry?.isActive ?? false;

  /// null — підключено, інакше текст помилки.
  Future<String?> _tryErr(Future<void> Function() f, Duration t) async {
    try {
      await f().timeout(t);
      return st.connected ? null : (st.error ?? 'не підключилось');
    } on TimeoutException {
      return 'немає відповіді за ${t.inSeconds} с';
    } catch (e) {
      return st.error ?? '$e'.replaceFirst('Exception: ', '');
    }
  }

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
          final isSt =
              r.advertisementData.serviceUuids.contains(nusService) ||
              r.advertisementData.advName.toLowerCase().contains('airstation');
          final nm = r.advertisementData.advName;
          final known =
              r.device.remoteId.str.toUpperCase() == last?.toUpperCase() ||
              (lastName != null && lastName.isNotEmpty && nm == lastName);
          if (known && !done.isCompleted) {
            done.complete((r.device, r.advertisementData.advName));
          }
          if (isSt) seen[r.device.remoteId.str] = r;
        }
      });
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 8));
      final res = await done.future.timeout(
        const Duration(seconds: 9),
        onTimeout: () {
          if (last == null && seen.length == 1) {
            final r = seen.values.first;
            return (r.device, r.advertisementData.advName);
          }
          return null;
        },
      );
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
      if (_lostTimer == null) debugPrint('[conn] зв\'язок втрачено (${st.label}) — через 6 с перепідключення');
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
