import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:health/health.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diary.dart';

/// Браслет (Garmin, Samsung, Fitbit…) через Health Connect: сон минулої ночі, кроки за день, пульс спокою.
/// Garmin Connect сам передає їх у Health Connect (у Garmin Connect: Налаштування › Health Connect).
/// Читаємо лише ці три типи, по днях, і надсилаємо на свій сервер — аналіз шукає, як вони впливають.
class DiaryHealth {
  static const onKey = 'diary_health_on', syncKey = 'diary_health_sync2', lastKey = 'diary_health_last';
  static const daysKey = 'diary_health_days', diagKey = 'diary_health_diag';
  /// HEART_RATE — запасний варіант: Garmin не завжди передає пульс спокою, тоді рахуємо його з нічного пульсу.
  static const types = [
    HealthDataType.STEPS,
    HealthDataType.SLEEP_SESSION,
    HealthDataType.RESTING_HEART_RATE,
    HealthDataType.HEART_RATE,
  ];
  /// Для веб-демо (`?demo=1`): підставні дні замість Health Connect.
  static List<Map<String, dynamic>>? fake;
  static final _h = Health();
  static bool _configured = false;

  static Future<bool> enabled() async =>
      fake != null || ((await SharedPreferences.getInstance()).getBool(onKey) ?? false);

  /// Підсумок останнього дня для картки: «Сон 7,2 год · 8 340 кроків · пульс 58».
  static Future<String> lastSummary() async => (await SharedPreferences.getInstance()).getString(lastKey) ?? '';

  static Future<void> _cfg() async {
    if (_configured) return;
    await _h.configure();
    _configured = true;
  }

  /// Чи є Health Connect на телефоні: available | update | missing.
  static Future<String> status() async {
    if (kIsWeb) return 'missing';
    try {
      await _cfg();
      final s = await _h.getHealthConnectSdkStatus();
      return switch (s) {
        HealthConnectSdkStatus.sdkAvailable => 'available',
        HealthConnectSdkStatus.sdkUnavailableProviderUpdateRequired => 'update',
        _ => 'missing',
      };
    } catch (e) {
      debugPrint('[health] status: $e');
      return 'missing';
    }
  }

  static Future<void> install() async {
    try {
      await _cfg();
      await _h.installHealthConnect();
    } catch (e) {
      debugPrint('[health] install: $e');
    }
  }

  /// Попросити дозвіл (вікно Health Connect) і одразу підтягнути дані. true — дозволено.
  static Future<bool> connect() async {
    await _cfg();
    final ok = await _h.requestAuthorization(types, permissions: [for (final _ in types) HealthDataAccess.READ]);
    final p = await SharedPreferences.getInstance();
    await p.setBool(onKey, ok);
    if (ok) {
      await allowBg();
      await sync(force: true);
    }
    return ok;
  }

  /// Для тестів і демо: відповідь [bg].
  static String? fakeBg;

  /// Чи віддасть Health Connect дані, поки додаток закритий (саме так збирається ранковий звіт):
  /// ok | ask (можна попросити дозвіл) | none (Health Connect на цьому телефоні такого не вміє).
  static Future<String> bg() async {
    if (fakeBg != null) return fakeBg!;
    if (fake != null || kIsWeb) return 'ok';
    try {
      await _cfg();
      if (!await _h.isHealthDataInBackgroundAvailable()) return 'none';
      return await _h.isHealthDataInBackgroundAuthorized() ? 'ok' : 'ask';
    } catch (e) {
      debugPrint('[health] bg: $e');
      return 'none';
    }
  }

  /// Попросити дозвіл читати у фоні (вікно Health Connect; лише з відкритого додатка).
  static Future<bool> allowBg() async {
    try {
      if (await bg() == 'ask') await _h.requestHealthDataInBackgroundAuthorization();
    } catch (e) {
      debugPrint('[health] allowBg: $e');
    }
    return await bg() == 'ok';
  }

  /// Чому немає сьогоднішнього сну: null — є; off — годинник не підключено; bg / bg_none — телефон не дав
  /// прочитати у фоні; err — не прочиталось; wait — прочиталось, але годинник ще не передав ніч.
  static Future<String?> sleepGap({DateTime? now}) async {
    if (!await enabled()) return 'off';
    final n = now ?? DateTime.now();
    final k = '${n.year}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
    if ((fake ?? await days()).any((d) => d['day'] == k && d['sleep_h'] != null)) return null;
    final d = await diag();
    if (d['sleep_err'] != true && d['err'] == null) return 'wait';
    return switch (await bg()) { 'ask' => 'bg', 'none' => 'bg_none', _ => 'err' };
  }

  static Future<void> disconnect() async => (await SharedPreferences.getInstance()).setBool(onKey, false);

  /// Дані по днях за [days] днів: {day, sleep_h, steps, rhr}. Сон зараховується дню, коли прокинулись.
  static Future<List<Map<String, dynamic>>> read({int days = 14, DateTime? now}) async {
    await _cfg();
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final from = today.subtract(Duration(days: days));
    // кожен тип окремо: без дозволу на один (напр. новий HEART_RATE) інші все одно читаються
    final pts = <HealthDataPoint>[];
    _errs = [];
    for (final t in const [HealthDataType.SLEEP_SESSION, HealthDataType.RESTING_HEART_RATE, HealthDataType.HEART_RATE]) {
      try {
        pts.addAll(await _h.getHealthDataFromTypes(types: [t], startTime: from, endTime: n));
      } catch (e) {
        _errs.add('${t.name}: $e');
      }
    }
    _raw = {'sleep': 0, 'rhr': 0, 'hr': 0, 'steps': 0};
    final out = <String, Map<String, dynamic>>{};
    String key(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final sleep = <String, double>{}, rhr = <String, List<double>>{}, hr = <String, List<double>>{};
    for (final x in pts) {
      if (x.type == HealthDataType.HEART_RATE && x.value is NumericHealthValue) {
        _raw['hr'] = _raw['hr']! + 1;
        hr.putIfAbsent(key(x.dateFrom), () => []).add((x.value as NumericHealthValue).numericValue.toDouble());
        continue;
      }
      _raw[x.type == HealthDataType.SLEEP_SESSION ? 'sleep' : 'rhr'] =
          _raw[x.type == HealthDataType.SLEEP_SESSION ? 'sleep' : 'rhr']! + 1;
      if (x.type == HealthDataType.SLEEP_SESSION) {
        final h = x.dateTo.difference(x.dateFrom).inMinutes / 60;
        if (h > 0 && h < 20) sleep[key(x.dateTo)] = (sleep[key(x.dateTo)] ?? 0) + h;
      } else if (x.type == HealthDataType.RESTING_HEART_RATE && x.value is NumericHealthValue) {
        rhr.putIfAbsent(key(x.dateFrom), () => []).add((x.value as NumericHealthValue).numericValue.toDouble());
      }
    }
    for (var i = days; i >= 0; i--) {
      final d0 = today.subtract(Duration(days: i));
      final d1 = i == 0 ? n : d0.add(const Duration(days: 1));
      final k = key(d0);
      final rec = <String, dynamic>{'day': k};
      try {
        final st = await _h.getTotalStepsInInterval(d0, d1);
        if (st > 0) _raw['steps'] = _raw['steps']! + 1;
        if (st > 0 && i > 0) rec['steps'] = st; // сьогоднішні кроки ще не повні — не надсилаємо
      } catch (e) {
        if (!_errs.any((x) => x.startsWith('STEPS'))) _errs.add('STEPS: $e');
      }
      if (sleep[k] != null) rec['sleep_h'] = double.parse(sleep[k]!.toStringAsFixed(1));
      final r = rhr[k];
      if (r != null && r.isNotEmpty) {
        rec['rhr'] = (r.reduce((a, b) => a + b) / r.length).round();
      } else if ((hr[k]?.length ?? 0) >= 20) {
        // немає пульсу спокою — оцінка: середнє найнижчих 10 % вимірів за день
        final v = [...hr[k]!]..sort();
        final low = v.sublist(0, (v.length / 10).ceil());
        rec['rhr'] = (low.reduce((a, b) => a + b) / low.length).round();
        rec['rhr_est'] = true;
      }
      if (rec.length > 1) out[k] = rec;
    }
    return out.values.toList();
  }

  static Map<String, int> _raw = {};
  static List<String> _errs = [];

  /// Скільки днів перечитати: від останнього вдалого читання (щонайменше 3), уперше — 30.
  static int span(int lastMs, DateTime now) => lastMs == 0
      ? 30
      : (now.difference(DateTime.fromMillisecondsSinceEpoch(lastMs)).inDays + 2).clamp(3, 30);

  /// Раз на 3 год (або одразу з force; з [quick] — лише дні від останнього разу, а не всі 30):
  /// прочитати, зберегти на телефоні й надіслати на сервер.
  /// Що вийшло (скільки вимірів, помилка, дозвіл) — у diag(), щоб людина бачила, чому даних немає.
  static Future<int> sync({bool force = false, bool quick = false}) async {
    if (!await enabled()) return 0;
    final p = await SharedPreferences.getInstance();
    final at = p.getInt(syncKey) ?? 0;
    if (!force && DateTime.now().millisecondsSinceEpoch - at < 3 * 3600 * 1000) return 0;
    final diag = <String, dynamic>{'ts': DateTime.now().millisecondsSinceEpoch};
    try {
      if (fake != null) {
        _raw = {'sleep': fake!.length, 'rhr': fake!.length, 'hr': 0, 'steps': fake!.length};
      } else {
        if (kIsWeb) return 0;
        diag['perm'] = await perm();
      }
      final days = fake ?? await read(days: force && !quick ? 30 : span(at, DateTime.now()));
      diag['raw'] = _raw;
      final sleepErr = fake == null && _errs.any((x) => x.startsWith('SLEEP'));
      if (sleepErr) diag['sleep_err'] = true;
      if (_errs.isNotEmpty) diag['warn'] = _errs.join('\n');
      diag['days'] = days.length;
      await _store(p, days);
      final n = await Diary.saveHealth([for (final d in days) {...d}..remove('rhr_est')]);
      diag['sent'] = n;
      // сон не прочитався (фон без дозволу) — це не вдале читання: щойно додаток відкриють, спробуємо знову
      if (!sleepErr) await p.setInt(syncKey, DateTime.now().millisecondsSinceEpoch);
      final all = local(p);
      if (all.isNotEmpty) await p.setString(lastKey, summary(all.last));
      return n;
    } catch (e) {
      debugPrint('[health] sync: $e');
      diag['err'] = '$e';
      return 0;
    } finally {
      await p.setString(diagKey, jsonEncode(diag));
    }
  }

  /// Чи дав Health Connect дозвіл на всі типи (null — невідомо).
  static Future<bool?> perm() async {
    try {
      await _cfg();
      return await _h.hasPermissions(types, permissions: [for (final _ in types) HealthDataAccess.READ]);
    } catch (_) {
      return null;
    }
  }

  static Future<void> _store(SharedPreferences p, List<Map<String, dynamic>> days) async {
    final m = {for (final d in local(p)) d['day'] as String: d};
    for (final d in days) {
      m[d['day'] as String] = {...?m[d['day']], ...d};
    }
    final keys = m.keys.toList()..sort();
    await p.setString(daysKey, jsonEncode([for (final k in keys.skip(keys.length > 90 ? keys.length - 90 : 0)) m[k]]));
  }

  /// Дні, отримані з Health Connect (до 90, від старих до нових).
  static List<Map<String, dynamic>> local(SharedPreferences p) {
    try {
      return [for (final x in jsonDecode(p.getString(daysKey) ?? '[]') as List) (x as Map).cast<String, dynamic>()];
    } catch (_) {
      return [];
    }
  }

  static Future<List<Map<String, dynamic>>> days() async => local(await SharedPreferences.getInstance());

  /// Остання синхронізація: {ts, perm, raw:{sleep,rhr,hr,steps}, days, sent, err}.
  static Future<Map<String, dynamic>> diag() async {
    try {
      return (jsonDecode((await SharedPreferences.getInstance()).getString(diagKey) ?? '{}') as Map).cast<String, dynamic>();
    } catch (_) {
      return {};
    }
  }

  static String summary(Map<String, dynamic> d) {
    String f1(num v) => v.toStringAsFixed(1).replaceAll('.', ',');
    return [
      if (d['sleep_h'] != null) 'сон ${f1(d['sleep_h'] as num)} год',
      if (d['steps'] != null) '${d['steps']} кроків',
      if (d['rhr'] != null) 'пульс ${d['rhr']}',
    ].join(' · ');
  }
}
