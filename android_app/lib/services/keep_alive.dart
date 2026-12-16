import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';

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
  }

  final Station st;
  bool _running = false, _busy = false, _asked = false;

  Future<void> _sync() async {
    if (_busy) return;
    final want =
        st.connected &&
        st.label.startsWith('BLE') &&
        ((await SharedPreferences.getInstance()).getBool('keep_ble') ?? true);
    if (want == _running) return;
    _busy = true;
    try {
      if (want) {
        // Android 13+: без дозволу на сповіщення служба не покаже сповіщення і система її приб'є
        if (await FlutterForegroundTask.checkNotificationPermission() != NotificationPermission.granted && !_asked) {
          _asked = true;
          final r = await FlutterForegroundTask.requestNotificationPermission();
          debugPrint('[conn] дозвіл на сповіщення: $r');
        }
        final r = await FlutterForegroundTask.startService(
          serviceId: 731,
          serviceTypes: [ForegroundServiceTypes.connectedDevice],
          notificationTitle: 'AirStation на зв\'язку',
          notificationText: 'Bluetooth-з\'єднання зі станцією тримається у фоні',
          callback: keepAliveCallback,
        );
        _running = r is ServiceRequestSuccess;
        debugPrint('[conn] фонова служба BLE: ${_running ? 'запущена' : 'не запустилась: $r'}');
      } else {
        await FlutterForegroundTask.stopService();
        _running = false;
      }
    } catch (_) {
      _running = false;
    } finally {
      _busy = false;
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
