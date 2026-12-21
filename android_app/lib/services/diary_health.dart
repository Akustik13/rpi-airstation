import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:health/health.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diary.dart';

/// Браслет (Garmin, Samsung, Fitbit…) через Health Connect: сон минулої ночі, кроки за день, пульс спокою.
/// Garmin Connect сам передає їх у Health Connect (у Garmin Connect: Налаштування › Health Connect).
/// Читаємо лише ці три типи, по днях, і надсилаємо на свій сервер — аналіз шукає, як вони впливають.
class DiaryHealth {
  static const onKey = 'diary_health_on', syncKey = 'diary_health_sync', lastKey = 'diary_health_last';
  static const types = [HealthDataType.STEPS, HealthDataType.SLEEP_SESSION, HealthDataType.RESTING_HEART_RATE];
  static final _h = Health();
  static bool _configured = false;

  static Future<bool> enabled() async => (await SharedPreferences.getInstance()).getBool(onKey) ?? false;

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
    if (ok) await sync(force: true);
    return ok;
  }

  static Future<void> disconnect() async => (await SharedPreferences.getInstance()).setBool(onKey, false);

  /// Дані по днях за [days] днів: {day, sleep_h, steps, rhr}. Сон зараховується дню, коли прокинулись.
  static Future<List<Map<String, dynamic>>> read({int days = 14, DateTime? now}) async {
    await _cfg();
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final from = today.subtract(Duration(days: days));
    final pts = await _h.getHealthDataFromTypes(
        types: const [HealthDataType.SLEEP_SESSION, HealthDataType.RESTING_HEART_RATE], startTime: from, endTime: n);
    final out = <String, Map<String, dynamic>>{};
    String key(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    final sleep = <String, double>{}, rhr = <String, List<double>>{};
    for (final x in pts) {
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
        if (st > 0 && i > 0) rec['steps'] = st; // сьогоднішні кроки ще не повні — не надсилаємо
      } catch (_) {}
      if (sleep[k] != null) rec['sleep_h'] = double.parse(sleep[k]!.toStringAsFixed(1));
      final r = rhr[k];
      if (r != null && r.isNotEmpty) rec['rhr'] = (r.reduce((a, b) => a + b) / r.length).round();
      if (rec.length > 1) out[k] = rec;
    }
    return out.values.toList();
  }

  /// Раз на 3 год (або одразу з force): прочитати й надіслати на сервер.
  static Future<int> sync({bool force = false}) async {
    if (kIsWeb || !await enabled()) return 0;
    final p = await SharedPreferences.getInstance();
    final at = p.getInt(syncKey) ?? 0;
    if (!force && DateTime.now().millisecondsSinceEpoch - at < 3 * 3600 * 1000) return 0;
    try {
      final days = await read(days: at == 0 ? 30 : 3);
      final n = await Diary.saveHealth(days);
      await p.setInt(syncKey, DateTime.now().millisecondsSinceEpoch);
      if (days.isNotEmpty) await p.setString(lastKey, summary(days.last));
      return n;
    } catch (e) {
      debugPrint('[health] sync: $e');
      return 0;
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
