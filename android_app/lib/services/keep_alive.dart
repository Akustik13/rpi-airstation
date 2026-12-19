import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'whereabouts.dart';

/// Поки додаток підключений до станції по Bluetooth — тримаємо його живим у фоні
/// (служба переднього плану зі сповіщенням), щоб зв'язок не рвався, коли додаток згорнуто
/// або відкрито галерею. Вимикається в «Сповіщення на телефоні» (pref `keep_ble`).
class BleKeeper {
  BleKeeper(this.st) {
    if (kIsWeb) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'airstation_link',
        channelName: 'Зв\'язок зі станцією',
        channelDescription: 'Показується, поки додаток тримає Bluetooth-зв\'язок у фоні',
        onlyAlertOnce: true,
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false, playSound: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        allowWakeLock: true,
      ),
    );
    st.addListener(_sync);
    Whereabouts.service.addListener(_sync); // «Де я» в режимі «постійно у фоні» тримає ту саму службу
  }

  final Station st;
  bool _running = false, _busy = false, _asked = false, _again = false;

  /// Що зараз тримає запущена служба: «ble|where|location» ('' — не запущена).
  String _sig = '';

  Future<void> _sync() async {
    if (_busy) {
      _again = true; // змінилось, поки служба запускалась чи зупинялась, — звіримо ще раз потім
      return;
    }
    final ble =
        st.connected &&
        st.label.startsWith('BLE') &&
        ((await SharedPreferences.getInstance()).getBool('keep_ble') ?? true);
    final where = Whereabouts.service.value, loc = where && Whereabouts.serviceLocation;
    final want = ble || where;
    final sig = want ? '$ble|$where|$loc' : '';
    if (want == _running && sig == _sig) return;
    _busy = true;
    try {
      // змінився тип служби (місце) — Android не дає його змінити на ходу: перезапуск
      if (want && _running && sig.split('|').last != _sig.split('|').last) {
        await FlutterForegroundTask.stopService();
        _running = false;
      }
      final (title, text) = switch ((ble, where)) {
        (true, true) => ('AirStation на зв\'язку', 'Bluetooth зі станцією і «Де я» працюють у фоні'),
        (false, true) => ('AirStation: «Де я»', 'Раз на ${Whereabouts.serviceEvery} хв телефон слухає брелок і мітки поруч'),
        _ => ('AirStation на зв\'язку', 'Bluetooth-з\'єднання зі станцією тримається у фоні'),
      };
      if (want && _running) {
        await FlutterForegroundTask.updateService(notificationTitle: title, notificationText: text);
        _sig = sig;
      } else if (want) {
        // Android 13+: без дозволу на сповіщення служба не покаже сповіщення і система її приб'є
        if (await FlutterForegroundTask.checkNotificationPermission() != NotificationPermission.granted && !_asked) {
          _asked = true;
          final r = await FlutterForegroundTask.requestNotificationPermission();
          debugPrint('[conn] дозвіл на сповіщення: $r');
        }
        final r = await FlutterForegroundTask.startService(
          serviceId: 731,
          serviceTypes: [ForegroundServiceTypes.connectedDevice, if (loc) ForegroundServiceTypes.location],
          notificationTitle: title,
          notificationText: text,
          callback: keepAliveCallback,
        );
        _running = r is ServiceRequestSuccess;
        _sig = _running ? sig : '';
        debugPrint('[conn] фонова служба BLE: ${_running ? 'запущена' : 'не запустилась: $r'}');
      } else {
        await FlutterForegroundTask.stopService();
        _running = false;
        _sig = '';
      }
    } catch (_) {
      _running = false;
      _sig = '';
    } finally {
      _busy = false;
      if (_again) {
        _again = false;
        _sync();
      }
    }
  }

  /// Кнопка «Назад» на головному: згорнути, а не закрити (інакше Android рве Bluetooth).
  static void minimize() {
    if (!kIsWeb) FlutterForegroundTask.minimizeApp();
  }
}

@pragma('vm:entry-point')
void keepAliveCallback() => FlutterForegroundTask.setTaskHandler(_Idle());

class _Idle extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}
  @override
  void onRepeatEvent(DateTime timestamp) {}
  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}
}
