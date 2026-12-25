import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'alerts.dart';
import 'diary.dart' show Diary, DiaryNudges;
import 'diary_health.dart';
import 'whereabouts.dart';

/// «Звіти про повітря»: скільки часу людина була в яких умовах (день, тиждень, місяць, рік) і ранковий звіт
/// (ніч, сон і пульс із годинника, порада дня, помічений зв'язок). Рахує сервер (server/hub/air_report.py)
/// з записів «Де я» ([Whereabouts]); тут — запити й два сповіщення на день.
class AirReports {
  /// Демо/тести: підмінити сервер (kind: air | morning, параметри) → JSON.
  static Future<Map<String, dynamic>> Function(String kind, Map<String, String> q)? fake;

  static const periods = ['day', 'week', 'month', 'year'];

  static Future<Map<String, dynamic>> _get(String kind, Map<String, String> q) {
    final f = fake;
    return f != null ? f(kind, q) : Whereabouts.report(kind, {...q, 'tz': '${DateTime.now().timeZoneOffset.inMinutes}'});
  }

  /// Звіт за період, у який потрапляє день [date].
  static Future<Map<String, dynamic>> load(String period, DateTime date) =>
      _get('air', {'period': period, 'date': dayKey(date)});

  static Future<Map<String, dynamic>> morning() => _get('morning', const {});

  static String dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ── сповіщення ─────────────────────────────────────────────────────────────
  static const morningOn = 'air_rep_morning', eveningOn = 'air_rep_evening';
  static const morningAt = 'air_rep_morning_at', eveningAt = 'air_rep_evening_at';
  static const morningDef = '08:00', eveningDef = '21:00';
  static const _morningDay = 'air_rep_morning_day', _eveningDay = 'air_rep_evening_day';

  /// Скільки чекати сьогоднішнього сну з годинника, перш ніж надіслати ранковий звіт без нього.
  static const sleepWait = Duration(hours: 2);

  /// Вечірній звіт — коли дім і дорога видно хоча б стільки хвилин за добу.
  static const minKnown = 240;

  static DateTime _at(DateTime now, String hhmm) {
    final p = hhmm.split(':');
    return DateTime(now.year, now.month, now.day, int.tryParse(p.first) ?? 0, p.length > 1 ? int.tryParse(p[1]) ?? 0 : 0);
  }

  /// Чи час надсилати: сьогодні ще не надсилали, година [at] настала і минуло не більше [window]
  /// (фон прокидається приблизно раз на 15 хв, а телефон міг бути вимкнений).
  static bool due(DateTime now, String at, String? lastDay, Duration window) {
    final t = _at(now, at);
    return lastDay != dayKey(now) && !now.isBefore(t) && now.isBefore(t.add(window));
  }

  /// Який звіт надіслати цього вечора: один, за найдовший період, що сьогодні закінчується.
  static String eveningPeriod(DateTime d) {
    if (d.month == 12 && d.day == 31) return 'year';
    if (DateTime(d.year, d.month, d.day + 1).day == 1) return 'month';
    return d.weekday == DateTime.sunday ? 'week' : 'day';
  }

  static const eveningTitles = {
    'day': 'Повітря навколо вас сьогодні',
    'week': 'Ваш тиждень: повітря навколо вас',
    'month': 'Ваш місяць: повітря навколо вас',
    'year': 'Ваш рік: повітря навколо вас',
  };

  /// Фон (раз на ~15 хв).
  static Future<void> background({DateTime? now}) async {
    try {
      final t = now ?? DateTime.now();
      final p = await SharedPreferences.getInstance();
      final m = (p.getBool(morningOn) ?? true) &&
          due(t, p.getString(morningAt) ?? morningDef, p.getString(_morningDay), const Duration(hours: 4));
      final e = (p.getBool(eveningOn) ?? true) &&
          due(t, p.getString(eveningAt) ?? eveningDef, p.getString(_eveningDay), const Duration(hours: 3));
      if (!m && !e || fake == null && !await Diary.configured()) return;
      if (m) await _morning(p, t);
      if (e) await _evening(p, t);
    } catch (e) {
      debugPrint('[report] фон: $e'); // сервер старий чи недоступний — спробуємо наступного разу
    }
  }

  static Future<void> _morning(SharedPreferences p, DateTime now) async {
    await DiaryHealth.sync(force: true, quick: true); // сон минулої ночі, якщо годинник його вже передав
    final r = await morning();
    final waitTill = _at(now, p.getString(morningAt) ?? morningDef).add(sleepWait);
    final gap = await DiaryHealth.sleepGap(now: now);
    // без дозволу читати у фоні чекати марно: сон сам не прийде
    if (r['wait_sleep'] == true && gap != 'bg' && gap != 'bg_none' && now.isBefore(waitTill)) return;
    await p.setString(_morningDay, dayKey(now));
    if (!worthMorning(r)) return;
    await _riskTold(p, r, now);
    final (title, text) = morningText(r, gap);
    await Alerts.notify(7720, title, text, channel: 'air_report', payload: 'air_report:morning');
  }

  /// Чому в ранковому сповіщенні немає сну (див. [DiaryHealth.sleepGap]).
  static const gapPush = {
    'bg': '😴 Про сон поки не знаю: телефон не дає читати годинник у фоні. Торкніться, всередині є кнопка дозволу.',
    'bg_none': '😴 Сон з\'явиться, коли відкриєте звіт: цей телефон не дає читати годинник у фоні.',
    'err': '😴 Не вдалося прочитати сон із годинника. Торкніться, спробую ще раз.',
    'wait': '😴 Годинник ще не передав сьогоднішній сон. Відкрийте його застосунок, щоб він синхронізувався.',
  };

  static List<Map> _lines(Map<String, dynamic> r) =>
      [for (final x in ((r['push'] as Map?)?['lines'] as List?) ?? const []) if (x is Map) x];

  /// Заголовок і текст ранкового сповіщення: рядки сервера, а якщо сну немає — спершу чому.
  @visibleForTesting
  static (String, String) morningText(Map<String, dynamic> r, String? gap) {
    final push = r['push'];
    if (push is! Map) return ('Доброго ранку', '${r['short']}'); // сервер ще старий
    final lines = _lines(r);
    final why = lines.any((x) => x['k'] == 'sleep') ? null : gapPush[gap];
    return ('${push['title']}', [?why, for (final x in lines) '${x['text']}'].join('\n'));
  }

  static bool _tipToday(Map<String, dynamic> r) {
    final tip = r['tip'];
    return tip is Map && tip['why'] == 'today';
  }

  /// Є що сказати саме цій людині (а не лише загальна порада).
  @visibleForTesting
  static bool worthMorning(Map<String, dynamic> r) =>
      '${r['short'] ?? ''}'.isNotEmpty &&
      (r['night'] != null || r['body'] != null || r['guess'] != null || _tipToday(r));

  /// Порада дня вже сказала про сьогоднішню умову (буря, тиск…) — щоденник не повторює її окремим попередженням.
  static Future<void> _riskTold(SharedPreferences p, Map<String, dynamic> r, DateTime now) async {
    if (!_tipToday(r)) return;
    final risk = ((r['risks'] as List?) ?? const []).whereType<Map>().where((x) => ((x['level'] as num?) ?? 0) >= 2).firstOrNull;
    if (risk == null) return;
    final id = '${now.year}-${now.month}-${now.day}:${risk['key']}';
    final seen = p.getStringList(DiaryNudges.warnIdsKey) ?? const <String>[];
    if (!seen.contains(id)) await p.setStringList(DiaryNudges.warnIdsKey, [...seen, id]);
  }

  static Future<void> _evening(SharedPreferences p, DateTime now) async {
    final period = eveningPeriod(now);
    final r = await load(period, now);
    await p.setString(_eveningDay, dayKey(now));
    final t = r['total'] as Map?;
    final known = ((t?['home'] as num?) ?? 0) + ((t?['away'] as num?) ?? 0);
    if (r['ok'] != true || known < minKnown) return;
    final tip = r['tip'], push = r['push'];
    await Alerts.notify(
        7721,
        push is Map ? '${push['title']}' : eveningTitles[period]!,
        push is Map
            ? [for (final x in _lines(r)) '${x['text']}'].join('\n')
            : '${r['short']}${period == 'day' && tip is Map ? ' 💡 ${tip['text']}' : ''}',
        channel: 'air_report', payload: 'air_report:$period');
  }
}

/// «2 год 10 хв», «40 хв»; від 10 год — лише години (так само пише сервер).
String durText(num minutes) {
  final m = minutes.round();
  if (m >= 600) return '${(m / 60).round()} год';
  final h = m ~/ 60, r = m % 60;
  return h == 0 ? '$r хв' : (r == 0 ? '$h год' : '$h год $r хв');
}
