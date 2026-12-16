import 'dart:convert';

import 'package:http/http.dart' as http;

/// Магнітні бурі напряму з NOAA SWPC — запасне джерело, коли станція не віддала Kp
/// (немає інтернету на станції, стара версія). Формат як у op astro: {now, status, storm, hist, days}.
class KpPhone {
  static const _now = 'https://services.swpc.noaa.gov/products/noaa-planetary-k-index.json';
  static const _fc = 'https://services.swpc.noaa.gov/products/noaa-planetary-k-index-forecast.json';

  /// (час UTC, Kp) з рядка NOAA — байдуже, масив чи об'єкт (NOAA міняла формат).
  static (DateTime, double)? row(Object? r) {
    Object? t, k;
    if (r is Map) {
      t = r['time_tag'] ?? r['time'];
      k = r['Kp'] ?? r['kp'] ?? r['kp_index'];
    } else if (r is List && r.length >= 2) {
      t = r[0];
      k = r[1];
    }
    final kv = k is num ? k.toDouble() : double.tryParse('$k');
    final s = '$t'.replaceFirst(' ', 'T');
    final tv = DateTime.tryParse(s.endsWith('Z') ? s : '${s}Z');
    if (kv == null || tv == null) return null;
    return (tv, kv);
  }

  static (String, String?) status(double? k) {
    if (k == null) return ('немає даних', null);
    if (k < 4) return ('спокійно', null);
    if (k < 5) return ('неспокійно', null);
    final g = (k.floor() - 4).clamp(1, 5);
    const names = ['слабка буря', 'помірна буря', 'сильна буря', 'дуже сильна буря', 'екстремальна буря'];
    return (names[g - 1], 'G$g');
  }

  static Map<String, dynamic> build(List now, List fc, {DateTime? at}) {
    final n = (at ?? DateTime.now()).toUtc();
    final hist = [for (final r in now) ?row(r)]..sort((a, b) => a.$1.compareTo(b.$1));
    final last = hist.isEmpty ? null : hist.last.$2;
    final today = DateTime.utc(n.year, n.month, n.day);
    final per = <String, List<(DateTime, double)>>{};
    for (final r in fc) {
      final x = row(r);
      if (x == null || x.$1.isBefore(today)) continue;
      final d = x.$1.toIso8601String().substring(0, 10);
      per.putIfAbsent(d, () => []).add(x);
    }
    final days = [
      for (final d in (per.keys.toList()..sort()).take(3))
        {
          'date': d,
          'max': per[d]!.map((e) => e.$2).reduce((a, b) => a > b ? a : b),
          'slots': [
            for (final e in per[d]!) {'ts': e.$1.millisecondsSinceEpoch ~/ 1000, 'kp': e.$2},
          ],
        },
    ];
    final st = status(last);
    return {
      'now': last,
      'status': st.$1,
      'storm': st.$2,
      'hist': [
        for (final e in hist.reversed.take(8).toList().reversed) [e.$1.millisecondsSinceEpoch ~/ 1000, e.$2],
      ],
      'days': days,
      'source': 'phone',
    };
  }

  /// GFZ Потсдам (офіційне джерело Kp) — якщо NOAA не відповіла; прогнозу GFZ не дає.
  static Map<String, dynamic>? buildGfz(Map j) {
    final t = (j['datetime'] as List?) ?? [], k = (j['Kp'] as List?) ?? [];
    final rows = [
      for (var i = 0; i < t.length && i < k.length; i++) [t[i], k[i]],
    ];
    if (rows.isEmpty) return null;
    return {...build(rows, const []), 'source': 'phone_gfz'};
  }

  static Future<Map<String, dynamic>?> _gfz() async {
    try {
      final n = DateTime.now().toUtc();
      String f(DateTime d) => '${d.toIso8601String().substring(0, 19)}Z';
      final u = Uri.https('kp.gfz-potsdam.de', '/app/json/', {
        'start': f(n.subtract(const Duration(days: 2))),
        'end': f(n),
        'index': 'Kp',
      });
      final r = await http.get(u).timeout(const Duration(seconds: 10));
      return r.statusCode == 200 ? buildGfz(jsonDecode(r.body) as Map) : null;
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> fetch() async => await _noaa() ?? await _gfz();

  static Future<Map<String, dynamic>?> _noaa() async {
    try {
      final r = await Future.wait([
        http.get(Uri.parse(_now)).timeout(const Duration(seconds: 10)),
        http.get(Uri.parse(_fc)).timeout(const Duration(seconds: 10)),
      ]);
      if (r[0].statusCode != 200) return null;
      return build(jsonDecode(r[0].body) as List, r[1].statusCode == 200 ? jsonDecode(r[1].body) as List : const []);
    } catch (_) {
      return null;
    }
  }
}
