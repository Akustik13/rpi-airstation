import 'dart:convert';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'alerts.dart';
import 'diary.dart';

/// Кнопка в сповіщенні натиснута, коли додаток закрито: Android запускає цей код окремо.
@pragma('vm:entry-point')
Future<void> diaryCheckinBg(NotificationResponse r) async {
  DartPluginRegistrant.ensureInitialized();
  await DiaryCheckin.answer(r);
}

enum Saved { server, queued, failed }

/// «Як ви?» у звичні години (профіль checkins, напр. 9, 14, 20): сповіщення з трьома кнопками —
/// відповідь записується одразу, з часом, без відкриття додатка. Так у щоденнику є й добрі дні,
/// а не лише погані (інакше аналіз викривлюється).
class DiaryCheckin {
  static const id = 7710;
  static const askedKey = 'diary_chk_asked';
  static const answers = [('dg_w2', '😣 Погано', 2), ('dg_w3', '😐 Так собі', 3), ('dg_w4', '🙂 Добре', 4)];

  /// Чи час питати: зараз [h:00, h+2:00) для однієї з годин, сьогодні про цю годину ще не питали,
  /// і з h−1 год не було записів (людина вже відмітилась сама).
  static int? dueHour(DateTime now, List<int> hours, {required int lastEntryMs, required Set<String> asked}) {
    for (final h in hours) {
      if (now.hour < h || now.hour >= h + 2) continue;
      final key = '${now.year}-${now.month}-${now.day}:$h';
      if (asked.contains(key)) continue;
      final from = DateTime(now.year, now.month, now.day, h).subtract(const Duration(hours: 1));
      if (lastEntryMs >= from.millisecondsSinceEpoch) continue;
      return h;
    }
    return null;
  }

  static Future<void> maybe(SharedPreferences p, DateTime now, List<int> hours, {required int lastEntryMs}) async {
    if (kIsWeb) return;
    final asked = (p.getStringList(askedKey) ?? const <String>[]).toSet();
    final h = dueHour(now, hours, lastEntryMs: lastEntryMs, asked: asked);
    if (h == null) return;
    final list = [...asked, '${now.year}-${now.month}-${now.day}:$h'];
    await p.setStringList(askedKey, list.length > 12 ? list.sublist(list.length - 12) : list);
    await Alerts.notify(id, 'Як ви зараз?', 'Торкніться відповіді — запишу з часом. Або відкрийте — там смужки.',
        channel: 'diary', payload: 'diary_quick', actions: actions());
  }

  /// Три кнопки відповіді — для всіх сповіщень «як ви?» (звичні години, нагадування, розумні питання).
  static List<AndroidNotificationAction> actions() =>
      [for (final a in answers) AndroidNotificationAction(a.$1, a.$2, cancelNotification: true)];

  /// Чи це відповідь на «як ви?» (тоді й записуємо). Для обробника натискань у додатку.
  static bool handle(NotificationResponse r) {
    if (!(r.actionId ?? '').startsWith('dg_w')) return false;
    answer(r);
    return true;
  }

  static Map<String, dynamic> body(int well, DateTime t, String person) => {
        'well': well,
        'mood': null,
        'scores': <String, int>{},
        'tags': <String>[],
        'note': '',
        'person': person,
        'ts': t.millisecondsSinceEpoch ~/ 1000,
        'tz': t.timeZoneOffset.inMinutes,
        'src': 'checkin',
      };

  /// Записати відповідь: одразу на сервер (адреса й доступ — ті самі, що у віджета), без мережі — у чергу.
  static Future<void> answer(NotificationResponse r) async {
    final a = answers.where((x) => x.$1 == r.actionId).firstOrNull;
    if (a == null) return;
    final now = DateTime.now();
    try {
      final url = await HomeWidget.getWidgetData<String>('d_url', defaultValue: '') ?? '';
      final auth = await HomeWidget.getWidgetData<String>('d_auth', defaultValue: '') ?? '';
      final person = await HomeWidget.getWidgetData<String>('d_person', defaultValue: '') ?? '';
      final b = jsonEncode(body(a.$3, now, person));
      var ok = false;
      if (url.isNotEmpty) {
        try {
          final res = await http
              .post(Uri.parse(url),
                  headers: {'content-type': 'application/json; charset=utf-8', if (auth.isNotEmpty) 'Authorization': auth},
                  body: b)
              .timeout(const Duration(seconds: 12));
          ok = res.statusCode == 200;
        } catch (_) {}
      }
      if (!ok) {
        final q = await HomeWidget.getWidgetData<String>('d_queue', defaultValue: '') ?? '';
        await HomeWidget.saveWidgetData<String>('d_queue', q.isEmpty ? b : '$q\n$b');
      }
      // смужки віджета й «останній запис»
      Map<String, dynamic> td = {};
      try {
        td = (jsonDecode(await HomeWidget.getWidgetData<String>('d_today', defaultValue: '') ?? '') as Map)
            .cast<String, dynamic>();
      } catch (_) {}
      final hh = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
      await HomeWidget.saveWidgetData<String>('d_today', jsonEncode({...td, 'well': a.$3, 't': now.millisecondsSinceEpoch}));
      await HomeWidget.saveWidgetData<String>('d_last', '${diaryFaces[a.$3]} $hh ${ok ? '✓' : 'у черзі'}');
      await HomeWidget.updateWidget(qualifiedAndroidName: DiaryWidgetSync.android);
      await DiaryNudges.sawEntry(now);
      await _confirm(r, a.$2, hh, ok ? Saved.server : Saved.queued);
    } catch (e) {
      debugPrint('[diary] checkin: $e');
      await _confirm(r, a.$2, '', Saved.failed);
    }
  }

  /// Тексти підтвердження: людина має бачити, що відмітку прийнято (або чому ні).
  static (String, String) confirmText(String answer, String hm, Saved s) => switch (s) {
        Saved.server => ('Записано: $answer, $hm', 'Дякую! Щоб змінити чи додати симптоми, натисніть «Змінити».'),
        Saved.queued => ('Збережено на телефоні: $answer, $hm',
            'Сервер зараз недоступний, тому відправлю, щойно з\'явиться зв\'язок. Нічого робити не треба.'),
        Saved.failed => ('Не вдалося записати відмітку', 'Торкніться, щоб відмітити в додатку.'),
      };

  /// Те саме сповіщення (той самий id) змінюється на «Записано…» з кнопкою «Змінити».
  static Future<void> _confirm(NotificationResponse r, String answer, String hm, Saved s) async {
    try {
      final (t, b) = confirmText(answer, hm, s);
      await Alerts.notify(r.id ?? id, t, b,
          channel: 'diary',
          payload: s == Saved.failed ? 'diary_quick' : 'diary_day',
          actions: s == Saved.failed
              ? null
              : const [AndroidNotificationAction('dg_edit', '✏️ Змінити', showsUserInterface: true, cancelNotification: true)]);
    } catch (e) {
      debugPrint('[diary] confirm: $e');
    }
  }
}
