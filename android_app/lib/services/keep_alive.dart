import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:geolocator/geolocator.dart' show Geolocator, LocationPermission;
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'where_log.dart';
import 'where_service.dart';
import 'whereabouts.dart';

/// Фонова служба зі сповіщенням (одна на додаток). Тримає дві речі: Bluetooth-зв'язок зі станцією, коли
/// додаток згорнуто, і запис «Де я» в режимі «постійно у фоні» — той працює в самій службі ([WhereService]) і
/// тому не залежить від вікна додатка.
///
/// Тут — спільне для тих, хто службу запускає: відкритий додаток ([BleKeeper]) і фонова перевірка раз на
/// ~15 хв, яка оживляє службу, якщо Android її зупинив ([revive]).
class KeepService {
  /// Що тримає запущена служба: «ble|where|location» ('' — не запущена). У prefs, бо служба переживає вікно
  /// додатка, а той, хто її знайшов уже запущеною, має знати, чи є в неї право на місце.
  static const sigKey = 'keep_sig';
  static bool _init = false;

  static void init() {
    if (_init || kIsWeb) return;
    _init = true;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'airstation_link',
        channelName: 'Зв\'язок зі станцією',
        channelDescription: 'Показується, поки додаток тримає Bluetooth-зв\'язок або записує «Де я» у фоні',
        onlyAlertOnce: true,
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false, playSound: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        // раз на 30 с служба дивиться, чи час перевіряти «Де я» (сама перевірка — раз на кілька хвилин)
        eventAction: ForegroundTaskEventAction.repeat(30000),
        autoRunOnBoot: false,
        allowWakeLock: true,
        // оживляємо самі ([revive]): вбудований перезапуск при відмові Android пробує знову щокілька секунд
        allowAutoRestart: false,
      ),
    );
  }

  /// [fresh] — перечитавши prefs: службу міг запустити інший рушій (додаток, фонова перевірка).
  static Future<String> sig({bool fresh = true}) async {
    try {
      final p = await SharedPreferences.getInstance();
      try {
        if (fresh) await p.reload();
      } catch (_) {}
      return p.getString(sigKey) ?? '';
    } catch (_) {
      return '';
    }
  }

  static Future<void> saveSig(String sig) async {
    try {
      await (await SharedPreferences.getInstance()).setString(sigKey, sig);
    } catch (_) {}
  }

  /// Служба працює і має право на місце (запущена з типом location).
  static Future<bool> hasLocation({bool fresh = true}) async {
    if (kIsWeb) return false;
    try {
      return await FlutterForegroundTask.isRunningService && (await sig(fresh: fresh)).endsWith('|true');
    } catch (_) {
      return false;
    }
  }

  /// Запустити службу. [loc] — з правом на місце: Android дозволяє це лише з дозволом на місце, а з фону — лише
  /// з дозволом «Завжди».
  static Future<ServiceRequestResult> start({
    required bool ble,
    required bool where,
    required bool loc,
    required String title,
    required String text,
  }) async {
    init();
    // уже працює (її встиг підняти інший рушій): не чіпати, інакше затремо її позначку про місце
    if (await FlutterForegroundTask.isRunningService) {
      return ServiceRequestFailure(error: ServiceAlreadyStartedException());
    }
    Future<ServiceRequestResult> go(List<ForegroundServiceTypes> types) => FlutterForegroundTask.startService(
      serviceId: 731,
      serviceTypes: types,
      notificationTitle: title,
      notificationText: text,
      notificationInitialRoute: where ? 'airstation://where' : 'airstation://link', // куди веде тап
      callback: keepAliveCallback,
    );
    // до запуску: служба з першої ж секунди дивиться сюди, чи має вона право на місце
    await saveSig('$ble|$where|$loc');
    var r = await go([ForegroundServiceTypes.connectedDevice, if (loc) ForegroundServiceTypes.location]);
    // немає дозволу на «пристрої поблизу» — Android не дасть тип connectedDevice; запису місць досить location
    if (r is! ServiceRequestSuccess && loc && !ble) r = await go([ForegroundServiceTypes.location]);
    if (r is! ServiceRequestSuccess) await saveSig('');
    return r;
  }

  /// Фонова перевірка: режим «постійно у фоні» ввімкнено, а служби немає (Android зупинив її, додаток
  /// оновився, телефон перезавантажили) — запустити знову. → чи працює служба з правом на місце.
  ///
  /// З фону Android дозволяє це, лише коли для додатка вимкнено економію батареї; право на місце службі дає
  /// лише з дозволом «Завжди» — без нього служба підніметься, але писатиме перевірки без координат, доки
  /// людина не відкриє додаток.
  static Future<bool> revive(WhereCfg c) async {
    if (kIsWeb) return false;
    try {
      init();
      if (await FlutterForegroundTask.isRunningService) return (await sig()).endsWith('|true');
      var loc = false;
      try {
        loc = c.geo != 'off' && await Geolocator.checkPermission() == LocationPermission.always;
      } catch (_) {}
      final r = await start(
        ble: false,
        where: true,
        loc: loc,
        title: 'AirStation: «Де я» записує',
        text: 'Службу запису запущено знову.',
      );
      if (r is ServiceRequestSuccess) {
        await WhereLog.add(
          'bg',
          'служби запису не було: запущено знову'
          '${loc || c.geo == 'off' ? '' : ' без місця (потрібен дозвіл «Дозволити завжди» або відкрити додаток)'}',
        );
        return loc;
      }
      await WhereLog.add(
        'bg',
        'служби запису немає, запустити з фону не вдалось'
        '${r is ServiceRequestFailure ? ': ${Whereabouts.short(r.error)}' : ''}',
      );
    } catch (e) {
      debugPrint('[conn] оживити службу: $e');
    }
    return false;
  }
}

/// Відкритий додаток стежить, щоб фонова служба працювала рівно тоді, коли треба: поки є Bluetooth зі
/// станцією (щоб зв'язок не рвався, коли додаток згорнуто або відкрито галерею; вимикається в «Сповіщення на
/// телефоні», pref `keep_ble`) і поки ввімкнено запис «Де я» «постійно у фоні».
class BleKeeper with WidgetsBindingObserver {
  BleKeeper(this.st) {
    if (kIsWeb) return;
    KeepService.init();
    // служба питає додаток, що він чує (Bluetooth зі станцією, мітки поруч), і каже, коли записала точку
    MainLink.serve(Whereabouts.snapshot, onEvent: Whereabouts.onServiceEvent);
    st.addListener(_sync);
    Whereabouts.service.addListener(_sync); // «Де я» в режимі «постійно у фоні» тримає ту саму службу
    Whereabouts.serviceRev.addListener(_resync);
    WidgetsBinding.instance.addObserver(this);
    _resync(); // служба могла лишитися з минулого запуску додатка
  }

  final Station st;
  bool _running = false, _busy = false, _asked = false, _again = false;

  /// Що зараз тримає запущена служба: «ble|where|location» ('' — не запущена).
  String _sig = '';

  /// Коли востаннє питали Android, чи служба жива (null — спитати зараз), і коли запуск не вдався.
  DateTime? _seenAt, _failAt;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // повернулись у додаток: дозвіл на місце могли змінити в налаштуваннях, службу — зупинити
    if (state == AppLifecycleState.resumed) _resync();
  }

  void _resync() {
    _seenAt = null;
    _failAt = null;
    _sync();
  }

  static String _locOf(String sig) => sig.isEmpty ? '' : sig.split('|').last;

  Future<void> _sync() async {
    if (_busy) {
      _again = true; // змінилось, поки служба запускалась чи зупинялась, — звіримо ще раз потім
      return;
    }
    _busy = true;
    try {
      final ble =
          st.connected &&
          st.label.startsWith('BLE') &&
          ((await SharedPreferences.getInstance()).getBool('keep_ble') ?? true);
      final where = Whereabouts.service.value, loc = where && Whereabouts.serviceLocation;
      final want = ble || where;
      final sig = want ? '$ble|$where|$loc' : '';
      final now = DateTime.now();
      var look = _seenAt == null || now.difference(_seenAt!) > const Duration(seconds: 60);
      if (!look && want == _running && sig == _sig) return;
      // не вийшло запустити (Android не дав з фону) — не пробувати на кожну зміну стану станції
      final wait = _failAt != null && now.difference(_failAt!) < const Duration(minutes: 1);
      if (!look && want && !_running) {
        if (wait) return;
        look = true; // перед запуском: службу міг уже підняти хтось інший (фонова перевірка)
      }
      if (look) {
        // служба живе окремо від вікна додатка: могла лишитися з минулого запуску, або її зупинив Android
        _running = await FlutterForegroundTask.isRunningService;
        _sig = _running ? await KeepService.sig() : '';
        _seenAt = now;
        if (want == _running && sig == _sig) return;
        if (want && !_running && wait) return;
      }
      // змінився тип служби (місце) — Android не дає його змінити на ходу: перезапуск
      if (want && _running && _locOf(sig) != _locOf(_sig)) {
        await FlutterForegroundTask.stopService();
        _running = false;
      }
      final (title, text) = switch ((ble, where)) {
        (true, true) => ('AirStation на зв\'язку · «Де я» записує', 'Запис запускається…'),
        (false, true) => ('AirStation: «Де я» записує', 'Запис запускається…'),
        _ => ('AirStation на зв\'язку', 'Bluetooth-з\'єднання зі станцією тримається у фоні'),
      };
      if (want && _running) {
        // поки йде запис, текст сповіщення веде сама служба (остання точка, скільки сьогодні)
        if (where) {
          FlutterForegroundTask.sendDataToTask('cfg');
        } else {
          await FlutterForegroundTask.updateService(
            notificationTitle: title,
            notificationText: text,
            notificationInitialRoute: 'airstation://link',
          );
        }
        _sig = sig;
        await KeepService.saveSig(sig);
      } else if (want) {
        // Android 13+: без дозволу на сповіщення служба не покаже сповіщення і система її приб'є
        try {
          if (await FlutterForegroundTask.checkNotificationPermission() != NotificationPermission.granted && !_asked) {
            _asked = true;
            final r = await FlutterForegroundTask.requestNotificationPermission();
            debugPrint('[conn] дозвіл на сповіщення: $r');
          }
        } catch (_) {}
        final r = await KeepService.start(ble: ble, where: where, loc: loc, title: title, text: text);
        _running = r is ServiceRequestSuccess;
        _sig = _running ? sig : '';
        _failAt = _running ? null : now;
        debugPrint('[conn] фонова служба: ${_running ? 'запущена' : 'не запустилась: $r'}');
        if (where && !_running) {
          await WhereLog.add(
            'app',
            'служба запису не запустилась${r is ServiceRequestFailure ? ': ${Whereabouts.short(r.error)}' : ''}',
          );
        }
      } else {
        await FlutterForegroundTask.stopService();
        _running = false;
        _sig = '';
        await KeepService.saveSig('');
      }
    } catch (e) {
      debugPrint('[conn] фонова служба: $e');
      _running = false;
      _sig = '';
      _seenAt = null;
    } finally {
      _busy = false;
      if (_again) {
        _again = false;
        unawaited(_sync());
      }
    }
  }

  /// Кнопка «Назад» на головному: згорнути, а не закрити (інакше Android рве Bluetooth).
  static void minimize() {
    if (!kIsWeb) FlutterForegroundTask.minimizeApp();
  }
}

/// Рушій фонової служби: тут живе запис «Де я» в режимі «постійно у фоні».
@pragma('vm:entry-point')
void keepAliveCallback() => FlutterForegroundTask.setTaskHandler(_Keeper());

class _Keeper extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) =>
      WhereService.start(system: starter == TaskStarter.system);

  @override
  void onRepeatEvent(DateTime timestamp) => unawaited(WhereService.tick());

  /// Додаток змінив налаштування «Де я» або те, що тримає служба.
  @override
  void onReceiveData(Object data) {
    if (data == 'cfg') unawaited(WhereService.tick(reload: true));
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) => WhereService.stop();
}
