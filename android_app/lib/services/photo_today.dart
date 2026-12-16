import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';

/// Раз на день, коли є зв'язок зі станцією: «Сьогодні: Весілля · 11 років — 24 фото.
/// Переглянути підбірку?» (op photo_today, станція 6.76+). Тап — відкриває спогади.
class PhotoToday {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static final enabled = ValueNotifier<bool>(true);
  static bool _busy = false;
  static String? _done;
  static const _payload = 'photo_today';

  /// Що робити, коли користувач торкнувся сповіщення (ставить main.dart).
  static void Function()? onOpen;

  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    enabled.value = p.getBool('photo_today_on') ?? true;
  }

  static Future<void> setEnabled(bool v) async {
    enabled.value = v;
    final p = await SharedPreferences.getInstance();
    await p.setBool('photo_today_on', v);
  }

  /// Обробник тапу для FlutterLocalNotificationsPlugin.initialize (див. Alerts.init).
  static bool handle(NotificationResponse r) {
    if (r.payload != _payload) return false;
    onOpen?.call();
    return true;
  }

  static String _day(DateTime d) => '${d.year}-${d.month}-${d.day}';

  /// Перевірити (не частіше разу на день). Без особливого дня — тихо.
  static Future<void> check(Station st) async {
    final today = _day(DateTime.now());
    if (_busy || _done == today || !enabled.value || kIsWeb || !st.connected || st.offline) return;
    _busy = true;
    final p = await SharedPreferences.getInstance();
    if (p.getString('photo_today_last') == today) {
      _done = today;
      _busy = false;
      return;
    }
    try {
      final r = await st.request('photo_today', null, const Duration(seconds: 20));
      await p.setString('photo_today_last', today);
      _done = today;
      final n = build(r);
      if (n == null) return;
      await _plugin.show(
        id: 7300,
        title: n.$1,
        body: n.$2,
        payload: _payload,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails('photo_today', 'Спогади й особливі дні',
              channelDescription: 'Раз на день: що за день і підбірка фото на рамці', importance: Importance.defaultImportance),
        ),
      );
    } catch (e) {
      if ('$e'.contains('unknown_op')) {
        await p.setString('photo_today_last', today); // стара станція
        _done = today;
      }
      debugPrint('photo_today: $e');
    } finally {
      _busy = false;
    }
  }

  /// (заголовок, текст) сповіщення або null, якщо день звичайний.
  static (String, String)? build(Map<String, dynamic> r) {
    final occ = ((r['occasions'] as List?) ?? []).cast<Map>();
    if (occ.isNotEmpty) {
      final o = occ.first;
      final sub = '${o['sub'] ?? ''}';
      final desc = '${o['desc'] ?? ''}';
      return (
        '${o['when']}: ${o['title']}${sub.isNotEmpty ? ' · $sub' : ''}',
        '${desc.isNotEmpty ? '$desc. ' : ''}На рамці — підбірка з ${o['count']} фото. Переглянути?',
      );
    }
    final mem = ((r['memories'] as List?) ?? []).cast<Map>().where((m) => m['kind'] == 'otd').toList();
    if (mem.isNotEmpty) {
      final m = mem.first;
      return ('${m['title']}: ${m['sub']}', '${m['count']} фото з цього дня в минулі роки. Переглянути спогади?');
    }
    return null;
  }
}
