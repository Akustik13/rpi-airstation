import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, visibleForTesting;
import 'package:http/http.dart' as http;

import 'diary.dart' show Diary;
import 'feels.dart';
import 'tag_store.dart';

/// Сервер не налаштовано — історії мітки немає звідки взяти.
class NoServer implements Exception {
  const NoServer();
  @override
  String toString() => 'сервер не налаштовано';
}

/// Підсумок за проміжок: найменше (коли), найбільше (коли), середнє; [n] — скільки відрізків із даними.
class Summary {
  const Summary(this.min, this.minAt, this.max, this.maxAt, this.mean, {this.n = 0});
  final double min, max, mean;
  final DateTime minAt, maxAt;
  final int n;
}

/// Доба за місцевим часом — як рахують метеорологи: середньодобова — середнє 24 погодинних значень,
/// мін і макс за добу, день — 9:00–21:00, ніч на цю добу — 21:00 напередодні … 9:00.
class DayStat {
  DayStat(this.day);
  final DateTime day;
  double min = double.infinity, max = -double.infinity;
  DateTime? minAt, maxAt;
  double _sum = 0, _dSum = 0, _nSum = 0;
  int hours = 0, _dN = 0, _nN = 0;

  /// Середньодобова (середнє погодинних).
  double get mean => hours == 0 ? double.nan : _sum / hours;

  /// Середня вдень і вночі — коли є хоча б 8 годин із 12.
  double? get dayMean => _dN >= 8 ? _dSum / _dN : null;
  double? get nightMean => _nN >= 8 ? _nSum / _nN : null;

  /// Повна доба: дані щонайменше за 18 годин із 24 (інакше середня викривлена).
  bool get full => hours >= 18;

  /// Добова амплітуда.
  double get range => max - min;

  void _add(List<double> r, DateTime t) {
    hours++;
    _sum += r[1];
    if (r[2] < min) {
      min = r[2];
      minAt = t;
    }
    if (r[3] > max) {
      max = r[3];
      maxAt = t;
    }
    if (t.hour >= 9 && t.hour < 21) {
      _dSum += r[1];
      _dN++;
    }
  }

  void _night(double v) {
    _nSum += v;
    _nN++;
  }
}

/// Тиждень і місяць: середні, крайні значення, тренд.
class Periods {
  const Periods({
    this.week,
    this.prevWeek,
    this.weekDays = 0,
    this.month,
    this.monthMin,
    this.monthMax,
    this.monthDays = 0,
    this.slope,
  });

  /// Середня за останні 7 повних діб (без сьогодні) і за 7 перед ними; скільки повних діб у тижні.
  final double? week, prevWeek;
  final int weekDays;

  /// За 30 діб: середня, найменше й найбільше (доба), скільки повних діб.
  final double? month;
  final DayStat? monthMin, monthMax;
  final int monthDays;

  /// Тренд середньодобових, одиниць за добу (null — замало повних діб).
  final double? slope;
}

class TagStats {
  /// Тести й демо: підмінити сервер — ряди [час, середнє, мін, макс].
  @visibleForTesting
  static Future<List<List<double>>> Function(TagView t, String key, DateTime from, DateTime to, int points)? fake;

  /// Ряди історії мітки з сервера: [час с, середнє, мін, макс] — відрізками ([to] − [from]) / [points].
  /// «Відчувається» — з температури й вологості (вітер — з прогнозу на ту годину).
  static Future<List<List<double>>> rows(TagView t, String key, DateTime from, DateTime to, int points) async {
    if (key == 'feels') {
      final tt = await rows(t, 'temperature', from, to, points);
      final hh = await rows(t, 'humidity', from, to, points);
      return feelsRows(tt, hh, windAt: OutdoorWind.at);
    }
    final f = fake;
    if (f != null) return f(t, key, from, to, points);
    if (TagStore.inDemo) return demoRows(t, key, from, to, points);
    return hubRows(t.outdoor ? 'out_$key' : 'x${t.shortMac.toLowerCase()}_$key', from, to, points);
  }

  /// Ряди з сервера за його ключем: мітки — «x<4 hex MAC>_<параметр>» чи «out_<параметр>», станції — сам параметр
  /// (сервер зберігає історію довше, ніж станція свій тиждень).
  static Future<List<List<double>>> hubRows(String k, DateTime from, DateTime to, int points) async {
    final x = await Diary.ctx();
    if (x == null) throw const NoServer();
    final u = x.$1.replace(
      path: '/api/${x.$3}/history',
      queryParameters: {
        'key': k,
        'from': '${from.millisecondsSinceEpoch ~/ 1000}',
        'to': '${to.millisecondsSinceEpoch ~/ 1000}',
        'points': '$points',
      },
    );
    final r = await http.get(u, headers: x.$2).timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception('сервер: HTTP ${r.statusCode}');
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    double? n(List p, int i) => i < p.length && p[i] is num ? (p[i] as num).toDouble() : null;
    return [
      for (final p in (j is Map ? j['pts'] as List? : null) ?? const [])
        if (p is List && n(p, 0) != null && n(p, 1) != null)
          [n(p, 0)!, n(p, 1)!, n(p, 2) ?? n(p, 1)!, n(p, 3) ?? n(p, 1)!],
    ];
  }

  /// «Відчувається» з рядів температури й вологості: вологість — найближча за часом (до 30 хв).
  static List<List<double>> feelsRows(
    List<List<double>> temp,
    List<List<double>> hum, {
    double? Function(DateTime t)? windAt,
  }) {
    final out = <List<double>>[];
    var j = 0;
    for (final p in temp) {
      while (j + 1 < hum.length && (hum[j + 1][0] - p[0]).abs() <= (hum[j][0] - p[0]).abs()) {
        j++;
      }
      if (hum.isEmpty || (hum[j][0] - p[0]).abs() > 1800) continue;
      final w = windAt?.call(_dt(p[0]));
      double f(double t) => feelsLike(t, hum[j][1], windKmh: w)!;
      out.add([p[0], f(p[1]), f(p.length > 2 ? p[2] : p[1]), f(p.length > 3 ? p[3] : p[1])]);
    }
    return out;
  }

  static DateTime _dt(double s) => DateTime.fromMillisecondsSinceEpoch((s * 1000).round());

  /// Підсумок рядів (з [from] до [to], якщо задано): мін — найменше з мінімумів, макс — найбільше з максимумів,
  /// середнє — середнє відрізків (кожен відрізок важить однаково, як погодинні в середньодобовій).
  static Summary? summarize(List<List<double>> rows, {DateTime? from, DateTime? to}) {
    final a = from == null ? null : from.millisecondsSinceEpoch / 1000;
    final b = to == null ? null : to.millisecondsSinceEpoch / 1000;
    var n = 0;
    var sum = 0.0;
    List<double>? lo, hi;
    for (final p in rows) {
      if ((a != null && p[0] < a) || (b != null && p[0] >= b)) continue;
      n++;
      sum += p[1];
      if (lo == null || p[2] < lo[2]) lo = p;
      if (hi == null || p[3] > hi[3]) hi = p;
    }
    if (n == 0) return null;
    return Summary(lo![2], _dt(lo[0]), hi![3], _dt(hi[0]), sum / n, n: n);
  }

  /// Погодинні ряди → доби за місцевим часом (лише ті, де є дані), від давніших.
  static List<DayStat> daysOf(List<List<double>> hourly) {
    final m = <DateTime, DayStat>{};
    for (final p in hourly) {
      final t = _dt(p[0]);
      final d = DateTime(t.year, t.month, t.day);
      m.putIfAbsent(d, () => DayStat(d))._add(p, t);
      // ніч на добу: 21–24 год — до наступної доби, 0–9 — до цієї
      if (t.hour >= 21) {
        final nd = DateTime(t.year, t.month, t.day + 1);
        m.putIfAbsent(nd, () => DayStat(nd))._night(p[1]);
      } else if (t.hour < 9) {
        m[d]!._night(p[1]);
      }
    }
    return m.values.where((d) => d.hours > 0).toList()..sort((a, b) => a.day.compareTo(b.day));
  }

  /// Нахил прямої найменших квадратів через середньодобові повних діб, одиниць за добу; null — менше [minDays].
  static double? slope(List<DayStat> days, {int minDays = 7}) {
    final f = days.where((d) => d.full).toList();
    if (f.length < minDays) return null;
    final x0 = f.first.day;
    final xs = [for (final d in f) d.day.difference(x0).inHours / 24.0];
    final ys = [for (final d in f) d.mean];
    final mx = xs.reduce((a, b) => a + b) / xs.length, my = ys.reduce((a, b) => a + b) / ys.length;
    var num = 0.0, den = 0.0;
    for (var i = 0; i < xs.length; i++) {
      num += (xs[i] - mx) * (ys[i] - my);
      den += (xs[i] - mx) * (xs[i] - mx);
    }
    return den == 0 ? null : num / den;
  }

  /// Тиждень і місяць до [today] (сьогоднішня доба неповна — не рахуємо).
  static Periods periods(List<DayStat> days, DateTime today) {
    final t0 = DateTime(today.year, today.month, today.day);
    List<DayStat> span(int from, int to) => [
      for (final d in days)
        if (d.full &&
            !d.day.isBefore(DateTime(t0.year, t0.month, t0.day - to)) &&
            d.day.isBefore(DateTime(t0.year, t0.month, t0.day - from)))
          d,
    ];
    double? mean(List<DayStat> l, int need) =>
        l.length < need ? null : l.map((d) => d.mean).reduce((a, b) => a + b) / l.length;
    final w = span(0, 7), pw = span(7, 14), mo = span(0, 30);
    final all = [
      for (final d in days)
        if (!d.day.isBefore(DateTime(t0.year, t0.month, t0.day - 30)) && d.day.isBefore(t0)) d,
    ];
    DayStat? lo, hi;
    for (final d in all) {
      if (lo == null || d.min < lo.min) lo = d;
      if (hi == null || d.max > hi.max) hi = d;
    }
    return Periods(
      week: mean(w, 4),
      prevWeek: mean(pw, 4),
      weekDays: w.length,
      month: mean(mo, 10),
      monthMin: all.length >= 7 ? lo : null,
      monthMax: all.length >= 7 ? hi : null,
      monthDays: mo.length,
      slope: slope(mo, minDays: 10),
    );
  }

  /// Мін / макс / середнє за останні 24 год для карток: «MAC|ключ» → підсумок.
  static final day = ValueNotifier<Map<String, Summary>>({});
  static final Map<String, DateTime> _asked = {};

  /// Картки на екрані: оновити підсумки, давніші за 10 хв (один запит на мітку — для головного значення).
  static void want(Iterable<TagView> list) {
    final now = DateTime.now();
    for (final v in list) {
      if (!v.meta.extras.any((e) => e == 'min' || e == 'max' || e == 'avg')) continue;
      final keys = v.shown;
      if (keys.isEmpty) continue;
      final id = '${v.mac}|${keys.first}';
      final a = _asked[id];
      if (a != null && now.difference(a) < const Duration(minutes: 10)) continue;
      _asked[id] = now;
      unawaited(_dayOf(v, keys.first, id));
    }
  }

  /// Те саме для одного показника, навіть коли на картці мітки мін / макс не ввімкнено (Головна «Дім»).
  static void wantKey(TagView v, String key) {
    if (!v.values.containsKey(key)) return;
    final id = '${v.mac}|$key';
    final now = DateTime.now(), a = _asked[id];
    if (a != null && now.difference(a) < const Duration(minutes: 10)) return;
    _asked[id] = now;
    unawaited(_dayOf(v, key, id));
  }

  static Future<void> _dayOf(TagView v, String key, String id) async {
    try {
      final now = DateTime.now();
      final s = summarize(await rows(v, key, now.subtract(const Duration(hours: 24)), now, 96));
      final m = Map.of(day.value);
      s == null ? m.remove(id) : m[id] = s;
      day.value = m;
    } catch (e) {
      if (e is! NoServer) debugPrint('[stats] $id: $e');
    }
  }

  /// Тести: забути, що вже питали.
  @visibleForTesting
  static void reset() {
    _asked.clear();
    day.value = {};
  }

  /// Демо: добовий хід (тепліше вдень), повільний тренд і трохи шуму — 40 діб історії.
  static List<List<double>> demoRows(TagView t, String key, DateTime from, DateTime to, int points) {
    final base = (t.values[key] ?? 20).toDouble();
    final out = <List<double>>[];
    final a = from.millisecondsSinceEpoch / 1000, b = to.millisecondsSinceEpoch / 1000;
    final step = (b - a) / points;
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    final amp = switch (key) {
      'temperature' => t.kind == 'outdoor' ? 4.0 : 1.5,
      'humidity' => 8.0,
      'pressure' => 3.0,
      _ => max(0.5, base * 0.03),
    };
    final seed = t.mac.codeUnits.fold(0, (s, c) => s + c);
    for (var i = 0; i < points; i++) {
      final ts = a + (i + 0.5) * step;
      if (ts > now || ts < now - 40 * 86400) continue;
      final d = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
      final h = d.hour + d.minute / 60;
      final days = (now - ts) / 86400;
      final v =
          base +
          (key == 'pressure' ? 0 : -amp * cos((h - 4) / 24 * 2 * pi)) -
          (key == 'temperature' ? -days * 0.1 : 0) +
          amp * 0.35 * sin(days * 1.3 + seed);
      final spread = amp * 0.15 * min(1.0, step / 3600);
      out.add([ts, v, v - spread, v + spread]);
    }
    return out;
  }
}
