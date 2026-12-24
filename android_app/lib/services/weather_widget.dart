import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:path_provider/path_provider.dart';

import '../station.dart';
import '../transport/cloud_transport.dart';
import 'astro_loc.dart';
import 'connector.dart';
import 'kp_phone.dart';
import 'storm_outlook.dart';
import 'widget_charts.dart';
import 'widget_prefs.dart';

/// Прогноз з Open-Meteo (той самий провайдер/модель, що вибрано на станції: wx_provider).
class Forecast {
  const Forecast({
    this.t,
    this.h,
    this.code,
    this.pressure = const [],
    this.days = const [],
    this.dates = const [],
    this.rain = const [],
    this.sunrise,
    this.sunset,
    this.hours = const [],
    this.wind,
    this.winds = const [],
    this.codes = const [],
    required this.at,
  });
  final DateTime? sunrise, sunset;

  /// Погодинно: (час, t°, ймовірність опадів %) — для графіка у віджеті
  final List<(DateTime, double, int?)> hours;
  final double? t, h;
  final int? code;

  /// Вітер на висоті 10 м зараз, км/год, і щогодини (час, км/год) — для «відчувається як» надворі.
  final double? wind;
  final List<(DateTime, double)> winds;

  /// Вітер (км/год) у найближчу до [t] годину — не далі ніж за 90 хв; null — невідомо.
  double? windAt(DateTime t) {
    (DateTime, double)? best;
    for (final e in winds) {
      if (best == null || e.$1.difference(t).abs() < best.$1.difference(t).abs()) best = e;
    }
    return best == null || best.$1.difference(t).abs() > const Duration(minutes: 90) ? null : best.$2;
  }

  /// Погода щогодини: (час, код WMO) — для картинок погодинного прогнозу на Головній.
  final List<(DateTime, int)> codes;

  /// Код погоди в найближчу до [t] годину (не далі ніж за 90 хв); null — невідомо.
  int? codeAt(DateTime t) {
    (DateTime, int)? best;
    for (final e in codes) {
      if (best == null || e.$1.difference(t).abs() < best.$1.difference(t).abs()) best = e;
    }
    return best == null || best.$1.difference(t).abs() > const Duration(minutes: 90) ? null : best.$2;
  }

  /// (час, тиск на рівні моря) — щогодини, включно з минулими годинами (для тренду)
  final List<(DateTime, double)> pressure;

  /// Тиск (гПа) у найближчу до [t] годину.
  double? pressureAt(DateTime t) {
    (DateTime, double)? best;
    for (final e in pressure) {
      if (best == null || e.$1.difference(t).abs() < best.$1.difference(t).abs()) best = e;
    }
    return best?.$2;
  }

  /// (код погоди, мін, макс, ймовірність опадів %) — сьогодні, завтра
  final List<(int?, double?, double?, int?)> days;

  /// Дати днів прогнозу й сума опадів, мм (для клітинок «4 дні»).
  final List<DateTime?> dates;
  final List<double?> rain;
  final DateTime at;

  static Forecast parse(Map<String, dynamic> j, {DateTime? at}) {
    final c = (j['current'] as Map?) ?? {};
    final hr = (j['hourly'] as Map?) ?? {};
    final times = ((hr['time'] as List?) ?? []).map((e) => DateTime.tryParse('$e')).toList();
    final ps = (hr['pressure_msl'] as List?) ?? [];
    final tt = (hr['temperature_2m'] as List?) ?? [];
    final pp = (hr['precipitation_probability'] as List?) ?? [];
    final ww = (hr['wind_speed_10m'] as List?) ?? [];
    final wc = (hr['weather_code'] as List?) ?? [];
    final d = (j['daily'] as Map?) ?? {};
    List<dynamic> col(String k) => (d[k] as List?) ?? const [];
    final n = col('weather_code').length;
    return Forecast(
      t: (c['temperature_2m'] as num?)?.toDouble(),
      h: (c['relative_humidity_2m'] as num?)?.toDouble(),
      code: (c['weather_code'] as num?)?.toInt(),
      wind: (c['wind_speed_10m'] as num?)?.toDouble(),
      winds: [
        for (var i = 0; i < times.length && i < ww.length; i++)
          if (times[i] != null && ww[i] is num) (times[i]!, (ww[i] as num).toDouble()),
      ],
      codes: [
        for (var i = 0; i < times.length && i < wc.length; i++)
          if (times[i] != null && wc[i] is num) (times[i]!, (wc[i] as num).toInt()),
      ],
      pressure: [
        for (var i = 0; i < times.length && i < ps.length; i++)
          if (times[i] != null && ps[i] is num) (times[i]!, (ps[i] as num).toDouble()),
      ],
      days: [
        for (var i = 0; i < n; i++)
          (
            (col('weather_code')[i] as num?)?.toInt(),
            (col('temperature_2m_min').elementAtOrNull(i) as num?)?.toDouble(),
            (col('temperature_2m_max').elementAtOrNull(i) as num?)?.toDouble(),
            (col('precipitation_probability_max').elementAtOrNull(i) as num?)?.toInt(),
          ),
      ],
      dates: [for (var i = 0; i < n; i++) DateTime.tryParse('${col('time').elementAtOrNull(i) ?? ''}')],
      rain: [for (var i = 0; i < n; i++) (col('precipitation_sum').elementAtOrNull(i) as num?)?.toDouble()],
      hours: [
        for (var i = 0; i < times.length && i < tt.length; i++)
          if (times[i] != null && tt[i] is num)
            (times[i]!, (tt[i] as num).toDouble(), (pp.elementAtOrNull(i) as num?)?.toInt()),
      ],
      sunrise: DateTime.tryParse('${col('sunrise').firstOrNull ?? ''}'),
      sunset: DateTime.tryParse('${col('sunset').firstOrNull ?? ''}'),
      at: at ?? DateTime.now(),
    );
  }
}

/// Фаза Місяця (0 — новий, 0.5 — повний) і освітленість, %.
(double, int) moonPhase(DateTime t) {
  const syn = 29.530588853;
  final ref = DateTime.utc(2000, 1, 6, 18, 14);
  final days = t.toUtc().difference(ref).inSeconds / 86400.0;
  final ph = (days / syn) % 1.0;
  final illum = ((1 - cos(2 * pi * ph)) / 2 * 100).round();
  return (ph, illum);
}

String moonName(double ph) => const [
  'Молодик',
  'Молодий місяць',
  'Перша чверть',
  'Прибуває',
  'Повня',
  'Спадає',
  'Остання чверть',
  'Старий місяць',
][((ph * 8) + 0.5).floor() % 8];

/// «росте ↑» / «спадає ↓» / «повня» / «молодик».
String moonTrend(double ph) => ph < 0.03 || ph > 0.97
    ? 'молодик'
    : (ph > 0.47 && ph < 0.53)
    ? 'повня'
    : ph < 0.5
    ? 'росте ↑'
    : 'спадає ↓';

String moonIcon(double ph) => const ['🌑', '🌒', '🌓', '🌔', '🌕', '🌖', '🌗', '🌘'][((ph * 8) + 0.5).floor() % 8];

/// Віджет «Погода» (WeatherWidget.kt): надворі (BLE-датчик станції або інтернет), тиск з трендом,
/// вологість, іконка й прогноз на сьогодні/завтра, час оновлення.
/// Дані станції — з того ж стану, що й віджет повітря; прогноз телефон бере сам з Open-Meteo
/// (раз на 30 хв), за координатами й провайдером зі станції.
class WeatherSync {
  static const _android = 'com.akustik13.airstation_app.WeatherWidget';
  static const _cfgKey = 'wx_cfg';
  static const _fcKey = 'wx_fc';
  static const _pKey = 'wx_plog';
  static const _astroKey = 'wx_astro';

  static const models = {
    'om_icon': 'icon_seamless',
    'om_ecmwf': 'ecmwf_ifs025',
    'om_gfs': 'gfs_seamless',
    'metno': 'metno_seamless',
  };

  /// Запам'ятати координати/провайдера зі станції (у фоні налаштувань немає — лише стан).
  static Future<void> rememberSettings(Map<String, String> s) async {
    if (s['lat'] == null || s['lon'] == null) return;
    final cfg = {
      for (final k in ['lat', 'lon', 'wx_provider', 'loc_name', 'ptrend_h', 'pressure_unit']) k: s[k] ?? '',
    };
    final p = await SharedPreferences.getInstance();
    final enc = jsonEncode(cfg);
    if (p.getString(_cfgKey) != enc) {
      await p.setString(_cfgKey, enc);
      await p.remove(_fcKey); // нове місце чи провайдер — новий прогноз
    }
  }

  /// Координати/налаштування станції, запам'ятані для фонових задач.
  static Future<Map<String, String>> cfg() => _cfg();

  /// Налаштування станції + місце, вибране в додатку (станція / телефон / місто — AstroLoc).
  /// `loc_src` = station | phone | manual: для чужого місця датчик і тиск станції не показуємо.
  static Future<Map<String, String>> _cfg() async {
    final p = await SharedPreferences.getInstance();
    Map<String, String> c;
    try {
      c = (jsonDecode(p.getString(_cfgKey) ?? '{}') as Map).map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {
      c = {};
    }
    final o = await AstroLoc.override();
    if (o == null) return {...c, 'loc_src': 'station'};
    return {
      ...c,
      'lat': o.lat.toStringAsFixed(3),
      'lon': o.lon.toStringAsFixed(3),
      'loc_name': o.name,
      'loc_src': await AstroLoc.current(),
    };
  }

  static Uri? url(Map<String, String> cfg) {
    final lat = double.tryParse(cfg['lat'] ?? ''), lon = double.tryParse(cfg['lon'] ?? '');
    if (lat == null || lon == null) return null;
    final m = models[cfg['wx_provider']];
    return Uri.https('api.open-meteo.com', '/v1/forecast', {
      'latitude': lat.toStringAsFixed(3),
      'longitude': lon.toStringAsFixed(3),
      'current': 'temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m',
      'hourly': 'pressure_msl,temperature_2m,precipitation_probability,wind_speed_10m,weather_code',
      'daily': 'weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum,sunrise,sunset',
      'past_hours': '168', // тиждень історії — гортати дні у віджеті
      'forecast_hours': '120', // 5 діб погодинно — для перегляду окремого дня у віджеті
      'forecast_days': '5',
      'timezone': 'auto',
      'models': ?m,
    });
  }

  /// Прогноз з кешу (до 30 хв) або свіжий.
  static Future<Forecast?> forecast({bool force = false}) async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_fcKey);
    Forecast? old;
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        old = Forecast.parse(
          (j['data'] as Map).cast(),
          at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()),
        );
        if (!force &&
            j['u'] == '${url(await _cfg())}' &&
            DateTime.now().difference(old.at) < const Duration(minutes: 30)) {
          return old;
        }
      } catch (_) {}
    }
    final u = url(await _cfg());
    if (u == null) return old;
    try {
      final r = await http.get(u).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      await p.setString(_fcKey, jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'u': '$u', 'data': j}));
      return Forecast.parse(j);
    } catch (e) {
      debugPrint('[wx] прогноз: $e');
      return old; // старий кращий, ніж нічого
    }
  }

  /// Журнал тиску станції (для тренду, ~12 год).
  static Future<List<(DateTime, double)>> logPressure(double? v, {DateTime? at}) async {
    final p = await SharedPreferences.getInstance();
    var l = <(DateTime, double)>[];
    try {
      l = [
        for (final e in jsonDecode(p.getString(_pKey) ?? '[]') as List)
          (DateTime.fromMillisecondsSinceEpoch(((e as List)[0] as num).toInt()), (e[1] as num).toDouble()),
      ];
    } catch (_) {}
    final now = at ?? DateTime.now();
    if (v != null && (l.isEmpty || now.difference(l.last.$1) >= const Duration(minutes: 10))) l.add((now, v));
    l = l.where((e) => now.difference(e.$1) < const Duration(hours: 12)).toList();
    await p.setString(
      _pKey,
      jsonEncode([
        for (final e in l) [e.$1.millisecondsSinceEpoch, e.$2],
      ]),
    );
    return l;
  }

  /// Зміна тиску за [hours] год (гПа) або null, якщо даних замало.
  static double? trend(List<(DateTime, double)> l, int hours, {DateTime? now}) {
    if (l.length < 2) return null;
    final n = now ?? l.last.$1;
    final want = n.subtract(Duration(hours: hours));
    // найближча точка до «hours тому», але не новіша за половину періоду
    (DateTime, double)? best;
    for (final e in l) {
      if (e.$1.isAfter(n.subtract(Duration(minutes: hours * 30)))) continue;
      if (best == null || (e.$1.difference(want).abs() < best.$1.difference(want).abs())) best = e;
    }
    if (best == null) return null;
    return l.last.$2 - best.$2;
  }

  static String arrow(double? d) => switch (d) {
    null => '',
    >= 2 => '⇈',
    >= 0.5 => '↑',
    <= -2 => '⇊',
    <= -0.5 => '↓',
    _ => '→',
  };

  /// WMO weather code → (іконка, опис).
  static (String, String) wmo(int? c) => switch (c) {
    null => ('·', ''),
    0 => ('☀️', 'Ясно'),
    1 => ('🌤', 'Переважно ясно'),
    2 => ('⛅', 'Мінлива хмарність'),
    3 => ('☁️', 'Хмарно'),
    45 || 48 => ('🌫', 'Туман'),
    51 || 53 || 55 || 56 || 57 => ('🌦', 'Мряка'),
    61 || 63 || 80 || 81 => ('🌧', 'Дощ'),
    65 || 82 => ('🌧', 'Злива'),
    66 || 67 => ('🌧', 'Крижаний дощ'),
    71 || 73 || 77 || 85 => ('🌨', 'Сніг'),
    75 || 86 => ('❄️', 'Сильний сніг'),
    95 || 96 || 99 => ('⛈️', 'Гроза'),
    _ => ('☁️', ''),
  };

  static String _t(double? v) => v == null ? '—' : '${v.round() == 0 ? 0 : v.round()}°'.replaceFirst('-', '−');

  /// Kp з астромодуля станції (op astro) — запам'ятати для віджета.
  /// op astro для вибраного місця (станція / телефон) + Kp з NOAA напряму, якщо станція його не дала.
  static Future<Map<String, dynamic>> fetchAstro(Station st, {bool ask = true}) async {
    final args = await AstroLoc.args(ask: ask);
    var a = await st.request('astro', args, const Duration(seconds: 25));
    if ('${a['error'] ?? ''}' == 'bad_latlon' && args != null) {
      a = await st.request('astro', null, const Duration(seconds: 25));
    }
    final kp = (a['kp'] as Map?) ?? {};
    if (kp['now'] == null && ((kp['hist'] as List?) ?? []).isEmpty) {
      final ph = await KpPhone.fetch();
      if (ph != null) a = {...a, 'kp': ph};
    }
    return a;
  }

  /// Змінюється, коли запам'ятали свіже астро (Kp) — Головна перечитує попередження про бурю.
  static final astroVersion = ValueNotifier<int>(0);

  /// Запам'ятоване астро (Kp, прогноз бур), не старше 6 год; порожньо — нічого свіжого.
  static Future<Map<String, dynamic>> astroCached() => _astro();

  static Future<void> rememberAstro(Map<String, dynamic> a) async {
    final kp = (a['kp'] as Map?)?.cast<String, dynamic>();
    final p = await SharedPreferences.getInstance();
    await p.setString(
      _astroKey,
      jsonEncode({
        'at': DateTime.now().millisecondsSinceEpoch,
        'kp': kp?['now'],
        'status': kp?['status'] ?? '',
        'storm': kp?['storm'],
        'hist': kp?['hist'] ?? [],
        'days': kp?['days'] ?? [],
        'aurora': (a['aurora'] as Map?)?['text'] ?? '',
        'stormx': a['storm'], // 6.81: {level, label, expect, advice} або null
        'retro': a['retro'] ?? [],
        'tip': a['tip'] ?? '',
        'forecast': a['forecast'] ?? '',
        'loc': AstroLoc.label(a),
        'kpsrc': kp?['source'] == 'phone'
            ? 'NOAA'
            : switch ('${(((a['sources'] as Map?) ?? {})['kp'] as Map?)?['used'] ?? ''}') {
                'gfz' => 'GFZ',
                'noaa' => 'NOAA',
                _ => '',
              },
      }),
    );
    astroVersion.value++;
  }

  /// Вік кешу астро (для фонового оновлення).
  static Future<Duration> astroAge() async {
    final p = await SharedPreferences.getInstance();
    try {
      final at = ((jsonDecode(p.getString(_astroKey) ?? '{}') as Map)['at'] as num?)?.toInt() ?? 0;
      return DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(at));
    } catch (_) {
      return const Duration(days: 1);
    }
  }

  /// Рядки віджета «Магнітні бурі».
  static Map<String, String> composeStorm(Map<String, dynamic> astro, {DateTime? at}) {
    final kp = (astro['kp'] as num?)?.toDouble();
    final t = at ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final days = ((astro['days'] as List?) ?? []).cast<Map>();
    final today = '${t.year}-${two(t.month)}-${two(t.day)}';
    final next = days.where((d) => '${d['date']}'.compareTo(today) > 0).toList();
    String level(double k) => k >= 7 ? 'severe' : (k >= 5 ? 'storm' : (k >= 4 ? 'active' : 'calm'));
    // сьогодні ще буде збурення, хоч зараз спокійно
    final soon = StormAhead.nearest(days, at: t).$1;
    final soonToday = kp != null && kp < 4 && soon?.from != null && soon!.from!.difference(t).inHours < 12;
    final aur = '${astro['aurora'] ?? ''}';
    // 6.81: буря зараз {level: unsettled|G1..G4, label, expect, advice}
    final sx = (astro['stormx'] as Map?)?.cast<String, dynamic>();
    final g = '${sx?['level'] ?? ''}';
    String lvl(double k) => g == 'G3' || g == 'G4' ? 'severe' : (g.startsWith('G') ? 'storm' : level(k));
    // найближчий день з бурею в прогнозі
    final stormDay = next.where((d) => d['storm'] is Map).firstOrNull;
    return {
      'k_kp': kp == null ? '—' : kp.toStringAsFixed(1),
      'k_status': kp == null
          ? 'Немає даних — відкрийте додаток'
          : '${sx?['label'] ?? ''}'.isNotEmpty
          ? '${sx!['label']}'
          : '${astro['status'] ?? ''}'.isNotEmpty
          ? '${astro['status']}'[0].toUpperCase() + '${astro['status']}'.substring(1)
          : switch (level(kp)) {
              'calm' => 'Спокійно',
              'active' => 'Збурено',
              _ => 'Магнітна буря',
            },
      'k_emoji': kp == null
          ? '🧲'
          : switch (lvl(kp)) {
              'calm' => '🟢',
              'active' => '🟡',
              'storm' => '🟠',
              _ => '🔴',
            },
      'k_bg': kp == null ? 'calm' : lvl(kp),
      'k_note': [
        if (soonToday)
          '⚠️ ${soon.when(t)[0].toUpperCase()}${soon.when(t).substring(1)} ${soon.what} (Kp до ${soon.max.toStringAsFixed(1)})',
        if (stormDay != null && (!soonToday || '${(stormDay['storm'] as Map)['level']}'.startsWith('G')))
          '⚠️ ${_dm('${stormDay['date']}')}: ${(stormDay['storm'] as Map)['label'] ?? 'буря'} (Kp ${((stormDay['max'] as num?) ?? 0).toStringAsFixed(1)})'
        else if (!soonToday && next.isNotEmpty)
          'Завтра до Kp ${((next.first['max'] as num?) ?? 0).toStringAsFixed(1)}',
        if (aur.isNotEmpty) aur,
      ].join(' · '),
      'k_time': '${two(t.hour)}:${two(t.minute)}',
      'k_moon': () {
        final (ph, il) = moonPhase(t);
        return '${moonName(ph)} · $il%\n${moonTrend(ph)}';
      }(),
      'k_retro': retroLine(astro),
      'k_loc': [
        '${astro['loc'] ?? ''}',
        if ('${astro['kpsrc'] ?? ''}'.isNotEmpty) 'Kp: ${astro['kpsrc']}',
      ].where((e) => e.isNotEmpty).join(' · '),
      'k_tip': () {
        // спершу буря (зараз або в прогнозі), потім порада дня (з гороскопом, якщо ввімкнено)
        if (sx != null && '${sx['level']}'.startsWith('G')) {
          final t = [sx['expect'], sx['advice']].where((e) => '${e ?? ''}'.isNotEmpty).join(' ');
          if (t.isNotEmpty) return '⚠️ $t';
        }
        final sd = (stormDay?['storm'] as Map?);
        final tip = '${astro['tip'] ?? ''}', f = '${astro['forecast'] ?? ''}';
        final base = tip.isNotEmpty ? tip : f;
        if (sd != null && '${sd['advice'] ?? ''}'.isNotEmpty) {
          return '⚠️ ${_dm('${stormDay!['date']}')}: ${sd['advice']}${base.isEmpty ? '' : ' 💡 $base'}';
        }
        if (base.isNotEmpty) return '💡 $base';
        return kp != null && kp >= 5 ? '💡 Магнітна буря: менше кави, більше води й сну' : '';
      }(),
    };
  }

  static String _dm(String d) => d.length >= 10 ? '${d.substring(8, 10)}.${d.substring(5, 7)}' : d;

  /// Ретроградні планети: «♃ Юпітер ℞ до 31.12 · ☿ Меркурій ℞ ще 5 дн».
  static String retroLine(Map<String, dynamic> astro) {
    final r = ((astro['retro'] as List?) ?? []).cast<Map>();
    if (r.isEmpty) return '✨ Ретроградних планет немає';
    return r
        .take(3)
        .map(
          (p) => '${p['glyph'] ?? ''} ${p['planet']} ℞ ${'${p['to'] ?? ''}'.isNotEmpty ? 'до ${p['to']}' : ''}'.trim(),
        )
        .join(' · ');
  }

  /// Дані для графіка Kp: остання доба (по 3 год) + прогноз на наступні дні.
  static (List<(DateTime, double)>, List<(String, double)>) stormSeries(Map<String, dynamic> astro, {DateTime? at}) {
    final t = at ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final today = '${t.year}-${two(t.month)}-${two(t.day)}';
    final hist = [
      for (final e in (astro['hist'] as List?) ?? [])
        if (e is List && e.length >= 2 && e[0] is num && e[1] is num)
          (DateTime.fromMillisecondsSinceEpoch(((e[0] as num) * 1000).round()), (e[1] as num).toDouble()),
    ];
    final days = [
      for (final d in ((astro['days'] as List?) ?? []).cast<Map>())
        if ('${d['date']}'.compareTo(today) > 0 && d['max'] is num)
          (
            '${d['date']}'.length >= 10
                ? '${'${d['date']}'.substring(8, 10)}.${'${d['date']}'.substring(5, 7)}'
                : '${d['date']}',
            (d['max'] as num).toDouble(),
          ),
    ];
    return (hist.length > 8 ? hist.sublist(hist.length - 8) : hist, days.take(3).toList());
  }

  /// Прогноз Kp по 3 год після останнього виміру (station 6.83+ kp.days[].slots): до 8 стовпчиків (доба).
  static List<(DateTime, double)> stormNext(Map<String, dynamic> astro, {DateTime? at}) {
    final (hist, _) = stormSeries(astro, at: at);
    final after = hist.isEmpty ? (at ?? DateTime.now()).subtract(const Duration(hours: 3)) : hist.last.$1;
    final out = <(DateTime, double)>[];
    for (final d in ((astro['days'] as List?) ?? []).whereType<Map>()) {
      for (final sl in ((d['slots'] as List?) ?? []).whereType<Map>()) {
        if (sl['ts'] is! num || sl['kp'] is! num) continue;
        final t = DateTime.fromMillisecondsSinceEpoch(((sl['ts'] as num) * 1000).round());
        if (t.isAfter(after)) out.add((t, (sl['kp'] as num).toDouble()));
      }
    }
    out.sort((a, b) => a.$1.compareTo(b.$1));
    return out.take(8).toList();
  }

  static Future<Map<String, dynamic>> _astro() async {
    final p = await SharedPreferences.getInstance();
    try {
      final j = (jsonDecode(p.getString(_astroKey) ?? '{}') as Map).cast<String, dynamic>();
      final at = (j['at'] as num?)?.toInt() ?? 0;
      return DateTime.now().millisecondsSinceEpoch - at < 6 * 3600000 ? j : {};
    } catch (_) {
      return {};
    }
  }

  /// Рядок «астро»: схід–захід Сонця, Місяць, Kp.
  static String astroLine(Forecast? fc, Map<String, dynamic> astro, DateTime t) {
    String hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    final (ph, il) = moonPhase(t);
    final kp = (astro['kp'] as num?)?.toDouble();
    final st = '${astro['status'] ?? ''}';
    return [
      if (fc?.sunrise != null && fc?.sunset != null) '🌅 ${hm(fc!.sunrise!)}  🌇 ${hm(fc.sunset!)}',
      '${moonIcon(ph)} $il% ${ph < 0.5 ? '↑' : '↓'}',
      if (kp != null) '🧲 Kp ${kp.toStringAsFixed(1)}${st.isNotEmpty ? ' $st' : ''}',
    ].join('   ');
  }

  /// Фон віджета: ніч / дощ / сніг / хмарно / день.
  static String background(Forecast? fc, DateTime t) {
    final rise = fc?.sunrise, set = fc?.sunset;
    final night = rise != null && set != null
        ? (t.hour * 60 + t.minute < rise.hour * 60 + rise.minute || t.hour * 60 + t.minute > set.hour * 60 + set.minute)
        : (t.hour < 7 || t.hour >= 18);
    final c = fc?.code;
    if (c != null && (c >= 71 && c <= 77 || c == 85 || c == 86)) return 'snow';
    if (c != null && (c >= 51 && c <= 67 || c >= 80 && c <= 82 || c >= 95)) return 'rain';
    if (night) return 'night';
    if (c == 3 || c == 45 || c == 48) return 'cloud';
    return 'day';
  }

  /// Рядки віджета.
  static Map<String, String> compose(
    Map<String, dynamic> state,
    Map<String, String> cfg,
    Forecast? fc,
    List<(DateTime, double)> plog, {
    DateTime? at,
    Map<String, dynamic> astro = const {},
  }) {
    final s = (state['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final out = (state['outdoor'] as Map?)?.cast<String, dynamic>();
    // місце не станції — її вуличний датчик і барометр не про те місце
    final atStation = (cfg['loc_src'] ?? 'station') == 'station';
    final sensorOk = atStation && out != null && out['temperature'] is num && ((out['age'] as num?) ?? 0) < 1800;
    final tOut = sensorOk ? (out['temperature'] as num).toDouble() : fc?.t;
    final hOut = sensorOk && out['humidity'] is num ? (out['humidity'] as num).toDouble() : fc?.h;
    final p = atStation ? (s['pressure'] as num?)?.toDouble() : fc?.pressureAt(at ?? DateTime.now());
    final hours = int.tryParse(cfg['ptrend_h'] ?? '') ?? 3;
    var d = atStation ? trend(plog, hours) : null;
    if (d == null && fc != null && fc.pressure.length >= 2) {
      // мало власних даних — тренд з прогнозу (тиск на рівні моря за останні години)
      final now = at ?? DateTime.now();
      final past = fc.pressure.where((e) => !e.$1.isAfter(now)).toList();
      d = trend(past.isEmpty ? fc.pressure : past, hours, now: past.isEmpty ? null : now);
    }
    final unit = cfg['pressure_unit'] ?? 'hpa';
    final k = switch (unit) {
      'mmhg' => 0.750062,
      'inhg' => 0.02953,
      _ => 1.0,
    };
    final (icon, desc) = wmo(fc?.code);
    final t = at ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    String day(int i, String name) {
      if (fc == null || fc.days.length <= i) return '';
      final (c, mn, mx, pr) = fc.days[i];
      final w = wmo(c);
      return '$name ${w.$1} ${_t(mn)}…${_t(mx)}${pr != null && pr >= 20 ? ' · опади $pr%' : ''}';
    }

    final fcLine = [day(0, 'Сьогодні'), day(1, 'Завтра')].where((e) => e.isNotEmpty).join('   ');
    return {
      ...dayCells(fc, t),
      'x_place':
          '📍 ${(cfg['loc_name'] ?? '').split(',').first.trim().isEmpty ? 'Погода' : (cfg['loc_name'] ?? '').split(',').first.trim()}',
      'x_time': '${two(t.hour)}:${two(t.minute)}',
      'x_icon': background(fc, t) == 'night' && (fc?.code ?? 9) <= 1 ? '🌙' : icon,
      'x_desc': desc,
      'x_out': _t(tOut),
      'x_src': tOut == null ? 'надворі: немає даних' : (sensorOk ? 'надворі · датчик' : 'надворі · інтернет'),
      'x_p': p == null ? '—' : (p * k).toStringAsFixed(unit == 'inhg' ? 2 : 0),
      'x_punit': switch (unit) {
        'mmhg' => 'мм',
        'inhg' => 'inHg',
        _ => 'гПа',
      },
      'x_ptrend': d == null
          ? ''
          : '${arrow(d)} ${d >= 0 ? '+' : '−'}${(d.abs() * k).toStringAsFixed(unit == 'inhg' ? 2 : 1)}/$hours год',
      'x_h': hOut == null ? '—' : '${hOut.round()} %',
      'x_astro': astroLine(fc, astro, t),
      'x_bg': background(fc, t),
      'x_fc': fcLine.isEmpty ? 'Прогноз з\'явиться, коли буде інтернет' : fcLine,
    };
  }

  /// Куди йде тиск у найближчі 12 год (з прогнозу): «росте» / «падає» / «стабільний».
  static String pressureOutlook(List<(DateTime, double)> pp, DateTime now) {
    (DateTime, double)? at(Duration d) {
      final want = now.add(d);
      (DateTime, double)? best;
      for (final e in pp) {
        if (best == null || (e.$1.difference(want).abs() < best.$1.difference(want).abs())) best = e;
      }
      return best;
    }

    final a = at(Duration.zero), b = at(const Duration(hours: 12));
    if (a == null || b == null || a == b) return '';
    final d = (b.$2 - a.$2) / (pp.first.$2 > 100 ? 1 : 0.02953); // inHg → ~гПа для порогу
    return d > 2 ? 'росте ↗' : (d < -2 ? 'падає ↘' : 'стабільний →');
  }

  static const _wd = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'];

  /// Клітинки «4 дні»: x_d{i}_name / icon / max / min / pr (опади: мм або ймовірність).
  static Map<String, String> dayCells(Forecast? fc, DateTime now) {
    final out = <String, String>{};
    for (var i = 0; i < 4; i++) {
      final ok = fc != null && fc.days.length > i;
      final (c, mn, mx, pr) = ok ? fc.days[i] : (null, null, null, null);
      final d = ok ? fc.dates.elementAtOrNull(i) : null;
      final mm = ok ? fc.rain.elementAtOrNull(i) : null;
      out['x_d${i}_name'] = !ok
          ? ''
          : i == 0
          ? 'Сьог.'
          : d == null
          ? '+$i'
          : '${_wd[d.weekday - 1]} ${d.day}';
      out['x_d${i}_icon'] = ok ? wmo(c).$1 : '';
      out['x_d${i}_max'] = ok ? _t(mx) : '';
      out['x_d${i}_min'] = ok ? _t(mn) : '';
      out['x_d${i}_pr'] = !ok
          ? ''
          : mm != null && mm >= 0.5
          ? '💧${mm >= 10 ? mm.round() : mm.toStringAsFixed(1)} мм'
          : pr != null && pr >= 20
          ? '💧$pr%'
          : '';
    }
    return out;
  }

  /// Оновити віджет «Погода» (з додатку або з фонової задачі).
  static Future<void> push(Map<String, dynamic> state) async {
    if (kIsWeb) return;
    try {
      final s = (state['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
      final plog = await logPressure((s['pressure'] as num?)?.toDouble());
      final fc = await forecast();
      final astro = await _astro();
      final vals = compose(state, await _cfg(), fc, plog, astro: astro);
      final wp = await WidgetPrefs.load();
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/widgets');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // графік: t° на наступну добу
      final now = DateTime.now();
      // температура: минуле (як і на тиску — wp.pHist год) + прогноз на 2 доби
      final hours =
          fc?.hours
              .where(
                (e) =>
                    !e.$1.isBefore(now.subtract(Duration(hours: wp.pHist))) &&
                    !e.$1.isAfter(now.add(const Duration(hours: 48))),
              )
              .toList() ??
          [];
      if (!wp.wxChart) vals['x_chart'] = '';
      if (wp.wxChart && hours.length >= 2) {
        final f = File('${dir.path}/wx_chart.png');
        await f.writeAsBytes(tempChart(hours, now: now));
        vals['x_tlbl'] = '🌡 Температура · ◀ ${wp.pHist} год було │ прогноз 2 доби ▶';
        vals['x_chart'] = f.path;
      }
      // графік тиску: 6 год тому → 2 доби вперед (видно, куди йде), в одиницях станції
      final cfg = await _cfg();
      final (pk, pu, pd) = switch (cfg['pressure_unit'] ?? 'hpa') {
        'mmhg' => (0.750062, 'мм рт. ст.', 0),
        'inhg' => (0.02953, 'inHg', 2),
        _ => (1.0, 'гПа', 0),
      };
      final pp = [
        for (final e in fc?.pressure ?? const <(DateTime, double)>[])
          if (!e.$1.isBefore(now.subtract(Duration(hours: wp.pHist))) &&
              !e.$1.isAfter(now.add(const Duration(hours: 48))))
            (e.$1, e.$2 * pk),
      ];
      vals['x_pchart'] = '';
      if (wp.wxChart && pp.length >= 2) {
        final f = File('${dir.path}/wx_pchart.png');
        await f.writeAsBytes(
          wp.bars ? barChart(pp, binHours: 3, decimals: pd, now: now, eps: 0.5 * pk) : lineChart(pp, decimals: pd),
        );
        vals['x_pchart'] = f.path;
        vals['x_plbl'] =
            '🧭 Тиск, $pu · ◀ ${wp.pHist} год було │ прогноз 2 доби ▶ · '
            '${pressureOutlook(pp, now)}';
      }
      // окремі дні (тап по клітинці дня у віджеті): t° і тиск по годинах на той день
      vals['x_day'] = '${wp.pHist} год було · 2 доби прогнозу';
      for (var i = -7; i < 4; i++) {
        final day = DateTime(now.year, now.month, now.day + i);
        bool same(DateTime t) => t.year == day.year && t.month == day.month && t.day == day.day;
        final dh = fc?.hours.where((e) => same(e.$1)).toList() ?? [];
        final dp = [
          for (final e in fc?.pressure ?? const <(DateTime, double)>[])
            if (same(e.$1)) (e.$1, e.$2 * pk),
        ];
        vals['x_chart_d$i'] = '';
        vals['x_pchart_d$i'] = '';
        if (!wp.wxChart || dh.length < 6) continue;
        final dn = switch (i) {
          0 => 'сьогодні',
          -1 => 'вчора',
          1 => 'завтра',
          _ => '${_wd[day.weekday - 1]} ${day.day}.${day.month.toString().padLeft(2, '0')}',
        };
        vals['x_day_d$i'] =
            '${i < 0
                ? 'історія'
                : i == 0
                ? 'сьогодні'
                : 'прогноз'} · $dn';
        final f = File('${dir.path}/wx_chart_d$i.png');
        await f.writeAsBytes(tempChart(dh, now: i == 0 ? now : null));
        vals['x_chart_d$i'] = f.path;
        vals['x_tlbl_d$i'] = '🌡 Температура · $dn по годинах · тап по графіку — знову 2 доби';
        if (dp.length >= 2) {
          final pf = File('${dir.path}/wx_pchart_d$i.png');
          await pf.writeAsBytes(
            wp.bars
                ? barChart(dp, binHours: 1, decimals: pd, now: i == 0 ? now : null, eps: 0.3 * pk)
                : lineChart(dp, decimals: pd),
          );
          vals['x_pchart_d$i'] = pf.path;
          final dlt = dp.last.$2 - dp.first.$2;
          vals['x_plbl_d$i'] =
              '🧭 Тиск, $pu · $dn: ${dp.first.$2.toStringAsFixed(pd)} → ${dp.last.$2.toStringAsFixed(pd)} '
              '(${dlt.abs() < 1.5 * pk
                  ? 'стабільний →'
                  : dlt > 0
                  ? 'росте ↗'
                  : 'падає ↘'})';
        }
      }
      for (final e in vals.entries) {
        await HomeWidget.saveWidgetData<String>(e.key, e.value);
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: _android);
      // «Магнітні бурі»
      final storm = composeStorm(astro);
      if (!wp.astroRetro) storm['k_retro'] = '';
      if (!wp.astroTip) storm['k_tip'] = '';
      final (hist, days) = stormSeries(astro);
      if (hist.isNotEmpty || days.isNotEmpty) {
        final f = File('${dir.path}/kp_chart.png');
        await f.writeAsBytes(kpChart(hist, days, next: stormNext(astro)));
        storm['k_chart'] = f.path;
      }
      // Місяць з кратерами (фаза — локальний розрахунок, як і підпис)
      final mf = File('${dir.path}/moon.png');
      await mf.writeAsBytes(moonImage(moonPhase(now).$1, size: 160));
      storm['k_moon_img'] = mf.path;
      for (final e in storm.entries) {
        await HomeWidget.saveWidgetData<String>(e.key, e.value);
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: 'com.akustik13.airstation_app.StormWidget');
    } catch (e) {
      debugPrint('[wx] widget: $e');
    }
  }

  /// Фон: астро (Kp) старше 3 год — взяти зі станції через сервер.
  static Future<void> refreshAstroBackground() async {
    if (await astroAge() < const Duration(hours: 3)) return;
    final cfg = await Connector.savedCloud();
    if (cfg == null || cfg.pass.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    final st = Station();
    try {
      await st.connect(CloudTransport(cfg), pin: p.getString('pin'));
      if (st.connected) await rememberAstro(await fetchAstro(st, ask: false));
    } catch (e) {
      debugPrint('[wx] astro bg: $e');
    } finally {
      await st.disconnect();
    }
  }

  /// З додатку: запам'ятати налаштування погоди станції, щойно вони відомі.
  static void attach(Station st) {
    if (kIsWeb) return;
    String? last;
    DateTime? astroAt;
    st.addListener(() {
      if (st.offline || !st.connected) return;
      final now = DateTime.now();
      if (astroAt == null || now.difference(astroAt!) > const Duration(hours: 3)) {
        astroAt = now;
        // «де телефон»: оновити координати поки додаток відкритий (фон бере їх з кешу)
        AstroLoc.current().then((m) => m == 'phone' ? AstroLoc.phone() : null).catchError((_) => null);
        fetchAstro(st, ask: false).then(rememberAstro).catchError((_) {});
      }
      if (st.settings['lat'] == null) return;
      final k =
          '${st.settings['lat']}|${st.settings['lon']}|${st.settings['wx_provider']}|${st.settings['loc_name']}|${st.settings['ptrend_h']}';
      if (k == last) return;
      last = k;
      rememberSettings(st.settings);
    });
  }
}
