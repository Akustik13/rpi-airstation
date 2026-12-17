import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/common.dart';
import 'home_widget_sync.dart';
import 'weather_widget.dart';
import 'widget_charts.dart';
import 'widget_prefs.dart';

/// Пилок одного виду: назва, значок, поточна концентрація (зерен/м³) і рівень 0..4.
class Pollen {
  const Pollen(this.key, this.value, {this.peak});
  final String key;
  final double value;

  /// Максимум на найближчу добу (з погодинного прогнозу).
  final double? peak;

  static const names = {
    'alder': 'Вільха',
    'birch': 'Береза',
    'grass': 'Злакові трави',
    'mugwort': 'Полин',
    'olive': 'Оливка',
    'ragweed': 'Амброзія',
  };
  static const icons = {'alder': '🌳', 'birch': '🌳', 'grass': '🌾', 'mugwort': '🌿', 'olive': '🫒', 'ragweed': '🌼'};

  /// Межі рівнів (зерен/м³): дерева й трави — 10/50/200/500, бур'яни (полин, амброзія) чутливіші — 5/20/50/200.
  static int levelOf(String key, double v) {
    final t = (key == 'mugwort' || key == 'ragweed') ? const [1.0, 5.0, 20.0, 50.0] : const [1.0, 10.0, 50.0, 200.0];
    var l = 0;
    for (final x in t) {
      if (v >= x) l++;
    }
    return l; // 0 — немає, 1 — низький, 2 — помірний, 3 — високий, 4 — дуже високий
  }

  int get level => levelOf(key, value);
  int get peakLevel => levelOf(key, max(value, peak ?? 0));
  String get name => names[key] ?? key;
  String get icon => icons[key] ?? '🌼';
}

const riskNames = ['низький', 'низький', 'помірний', 'високий', 'дуже високий'];
const pollenLevelNames = ['немає', 'низький', 'помірний', 'високий', 'дуже високий'];

/// Якість повітря надворі (Open-Meteo Air Quality, CAMS): європейський індекс, пил, пилок.
class OutdoorAir {
  const OutdoorAir({this.aqi, this.pm25, this.pm10, this.dust, this.pollen = const [], required this.at});
  final double? aqi, pm25, pm10, dust;
  final List<Pollen> pollen;
  final DateTime at;

  static const pollenKeys = ['alder', 'birch', 'grass', 'mugwort', 'olive', 'ragweed'];

  /// Рівень європейського AQI 0..5 (добре, прийнятно, помірно, погано, дуже погано, надзвичайно погано).
  static int aqiLevel(double v) => v < 20
      ? 0
      : v < 40
      ? 1
      : v < 60
      ? 2
      : v < 80
      ? 3
      : v < 100
      ? 4
      : 5;
  static const aqiNames = ['добре', 'прийнятно', 'помірно', 'погано', 'дуже погано', 'надзвичайно погано'];

  static OutdoorAir parse(Map<String, dynamic> j, {DateTime? at}) {
    final c = j['current'] is Map ? j['current'] as Map : const {};
    final h = j['hourly'] is Map ? j['hourly'] as Map : const {};
    final now = at ?? DateTime.now();
    final times = (h['time'] is List ? h['time'] as List : const []).map((e) => DateTime.tryParse('$e')).toList();
    double? num_(Object? v) => v is num ? v.toDouble() : null;
    double? peak(String k) {
      final col = h['${k}_pollen'] is List ? h['${k}_pollen'] as List : const [];
      double? m;
      for (var i = 0; i < col.length && i < times.length; i++) {
        final t = times[i];
        if (t == null ||
            t.isBefore(now.subtract(const Duration(hours: 1))) ||
            t.isAfter(now.add(const Duration(hours: 24)))) {
          continue;
        }
        final v = num_(col[i]);
        if (v != null) m = max(m ?? 0, v);
      }
      return m;
    }

    final pollen = <Pollen>[
      for (final k in pollenKeys)
        if (num_(c['${k}_pollen']) != null || peak(k) != null) Pollen(k, num_(c['${k}_pollen']) ?? 0, peak: peak(k)),
    ];
    return OutdoorAir(
      aqi: num_(c['european_aqi']),
      pm25: num_(c['pm2_5']),
      pm10: num_(c['pm10']),
      dust: num_(c['dust']),
      pollen: pollen,
      at: now,
    );
  }

  /// Чи є дані про пилок (CAMS дає їх лише для Європи; поза сезоном усе ≈ 0).
  bool get hasPollen => pollen.isNotEmpty;
}

/// Віджет «Пил і алергія» (AllergyWidget.kt): пил у кімнаті (PM зі станції, тренди), пилок і якість повітря
/// надворі (телефон бере з Open-Meteo за координатами станції), ризик для алергіків і порада.
class AllergySync {
  static const _android = 'com.akustik13.airstation_app.AllergyWidget';
  static const _key = 'aq_fc';

  static Uri? url(Map<String, String> cfg) {
    final lat = double.tryParse(cfg['lat'] ?? ''), lon = double.tryParse(cfg['lon'] ?? '');
    if (lat == null || lon == null) return null;
    final pol = [for (final k in OutdoorAir.pollenKeys) '${k}_pollen'].join(',');
    return Uri.https('air-quality-api.open-meteo.com', '/v1/air-quality', {
      'latitude': lat.toStringAsFixed(3),
      'longitude': lon.toStringAsFixed(3),
      'current': 'european_aqi,pm2_5,pm10,dust,$pol',
      'hourly': pol,
      'forecast_days': '2',
      'timezone': 'auto',
    });
  }

  /// Надворі: кеш 60 хв або свіже.
  static Future<OutdoorAir?> outdoor({bool force = false}) async {
    final p = await SharedPreferences.getInstance();
    OutdoorAir? old;
    final u = url(await WeatherSync.cfg());
    try {
      final raw = p.getString(_key);
      if (raw != null) {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        final at = DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt());
        old = OutdoorAir.parse((j['data'] as Map).cast(), at: DateTime.now());
        // інше місце — кеш не годиться
        if (!force && j['u'] == '$u' && DateTime.now().difference(at) < const Duration(minutes: 60)) return old;
      }
    } catch (_) {}
    if (u == null) return old;
    try {
      final r = await http.get(u).timeout(const Duration(seconds: 15));
      if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      await p.setString(_key, jsonEncode({'at': DateTime.now().millisecondsSinceEpoch, 'u': '$u', 'data': j}));
      return OutdoorAir.parse(j);
    } catch (e) {
      debugPrint('[allergy] $e');
      return old;
    }
  }

  /// Ризик для алергіків 0..4: найгірше з пилку (з прогнозом на добу), пилу надворі й пилу в кімнаті.
  static int risk(Map<String, dynamic> sensors, OutdoorAir? out) {
    var r = 0;
    for (final p in out?.pollen ?? const <Pollen>[]) {
      r = max(r, p.peakLevel);
    }
    final aqi = out?.aqi;
    if (aqi != null) r = max(r, (OutdoorAir.aqiLevel(aqi) - 1).clamp(0, 4));
    final pm = sensors['pm2_5'];
    if (pm is num) r = max(r, normLevel('pm2_5', pm) ?? 0);
    return r;
  }

  /// Порада: що робити саме зараз.
  static String advice(Map<String, dynamic> sensors, OutdoorAir? out) {
    final top = [...?out?.pollen]..sort((a, b) => b.peakLevel.compareTo(a.peakLevel));
    final pol = top.isEmpty ? 0 : top.first.peakLevel;
    final aqi = out?.aqi == null ? 0 : OutdoorAir.aqiLevel(out!.aqi!);
    final inPm = (sensors['pm2_5'] as num?)?.toDouble();
    final inBad = inPm != null && inPm > 25;
    if (pol >= 3) {
      return 'Багато пилку (${top.first.name.toLowerCase()}): вікна закриті вдень, провітрюйте пізно ввечері або після дощу, '
          'одяг з вулиці — не в спальню.';
    }
    if (aqi >= 3) return 'Надворі брудне повітря: не провітрюйте зараз, краще пізніше; очищувач — на вищу швидкість.';
    if (inBad) return 'Пилу в кімнаті багато: увімкніть очищувач або провітріть, якщо надворі чисто.';
    if (pol == 2) return 'Пилок помірний: провітрюйте коротко, чутливим — ліки під рукою.';
    if (out != null && !out.hasPollen) return 'Пил у нормі. Дані про пилок є лише для Європи.';
    return 'Повітря добре: можна провітрювати, ризик для алергіків низький.';
  }

  /// Рядки віджета.
  static Map<String, String> compose(
    Map<String, dynamic> state,
    OutdoorAir? out,
    Map<String, List<List<double>>> log, {
    DateTime? at,
  }) {
    final s = (state['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final t = at ?? DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final r = risk(s, out);
    final vals = <String, String>{
      'a_time': '${two(t.hour)}:${two(t.minute)}',
      'a_risk': 'Алергія: ризик ${riskNames[r]}',
      'a_level': '$r',
      'a_face': const ['😌', '😌', '🙂', '🤧', '😷'][r],
      'a_advice': advice(s, out),
    };
    // пил у кімнаті: PM1, PM2.5, PM4, PM10 + стрілка тренду + колір рівня
    for (final (w, k, eps) in const [
      ('a_pm1', 'pm1_0', 2.0),
      ('a_pm25', 'pm2_5', 3.0),
      ('a_pm4', 'pm4_0', 3.0),
      ('a_pm10', 'pm10', 4.0),
    ]) {
      final v = s[k];
      final arrow = HomeWidgetSync.trend(log[k], eps);
      vals[w] = v is num ? '${v.toStringAsFixed(v < 10 ? 1 : 0)}${arrow.isEmpty ? '' : ' $arrow'}' : '—';
      final l = v is num ? (normLevel(k, v) ?? 0) : -1;
      vals['${w}_col'] = l < 0 ? '#94A3B8' : const ['#34D399', '#FBBF24', '#F87171'][l.clamp(0, 2)];
    }
    // надворі
    final aqi = out?.aqi;
    vals['a_out'] = aqi == null
        ? 'Надворі: немає даних'
        : 'Надворі: ${OutdoorAir.aqiNames[OutdoorAir.aqiLevel(aqi)]} (EAQI ${aqi.round()})'
              '${out?.pm25 != null ? ' · PM2.5 ${out!.pm25!.toStringAsFixed(0)}' : ''}';
    vals['a_out_col'] = aqi == null
        ? '#94A3B8'
        : const ['#34D399', '#A3E635', '#FBBF24', '#FB923C', '#F87171', '#C084FC'][OutdoorAir.aqiLevel(aqi)];
    // пилок: до 3 найсильніших (з прогнозом на добу)
    final top = [...?out?.pollen]..sort((a, b) => max(b.value, b.peak ?? 0).compareTo(max(a.value, a.peak ?? 0)));
    for (var i = 0; i < 3; i++) {
      final p = i < top.length ? top[i] : null;
      vals['a_p${i}_name'] = p == null ? '' : '${p.icon} ${p.name}';
      vals['a_p${i}_lvl'] = p == null ? '' : pollenLevelNames[p.peakLevel];
      vals['a_p${i}_val'] = p == null
          ? ''
          : '${p.value.round()}${p.peak != null && p.peak! > p.value + 1 ? '→${p.peak!.round()}' : ''}';
      vals['a_p${i}_col'] = p == null
          ? '#94A3B8'
          : const ['#94A3B8', '#34D399', '#FBBF24', '#FB923C', '#F87171'][p.peakLevel];
    }
    vals['a_pollen_none'] = out == null
        ? 'Пилок: відкрийте додаток, коли буде інтернет'
        : !out.hasPollen
        ? 'Пилок: немає даних для цього місця'
        : top.every((p) => p.peakLevel == 0)
        ? 'Пилок: не сезон — у повітрі майже нема'
        : '';
    return vals;
  }

  /// Фракції пилу у віджеті: ключ станції → підпис.
  static const pmKeys = {'pm1_0': 'PM1', 'pm2_5': 'PM2.5', 'pm4_0': 'PM4', 'pm10': 'PM10'};

  /// Підпис над графіком віджета: що показано і як читати.
  static String chartLabel(String key, int points, bool bars) {
    final n = pmKeys[key] ?? key;
    if (points < 2) return '📊 $n: історії за добу ще немає';
    return '📊 $n у кімнаті за добу${bars ? ', стовпчик = 1 год' : ''} · праворуч — зараз · '
        'тап по плитці PM — інша фракція';
  }

  static Future<void> push(Map<String, dynamic> state, Map<String, List<List<double>>> log) async {
    if (kIsWeb) return;
    try {
      final out = await outdoor();
      final vals = compose(state, out, log);
      final bars = (await WidgetPrefs.load()).bars;
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/widgets');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      // графік для кожної фракції заздалегідь: тап по плитці PM у віджеті перемикає без додатка
      for (final k in pmKeys.keys) {
        final pts = log[k] ?? const [];
        vals['a_chart_$k'] = '';
        vals['a_lbl_$k'] = chartLabel(k, pts.length, bars);
        if (pts.length < 2) continue;
        final f = File('${dir.path}/pm_chart_$k.png');
        final series = [for (final e in pts) (DateTime.fromMillisecondsSinceEpoch((e[0] * 1000).round()), e[1])];
        await f.writeAsBytes(
          bars
              ? barChart(series, zones: zonesFor(k), decimals: 0, fromZero: true, now: DateTime.now())
              : lineChart(series, zones: zonesFor(k), decimals: 0),
        );
        vals['a_chart_$k'] = f.path;
      }
      for (final e in vals.entries) {
        await HomeWidget.saveWidgetData<String>(e.key, e.value);
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: _android);
    } catch (e) {
      debugPrint('[allergy] widget: $e');
    }
  }
}

/// Демо-відповідь Open-Meteo Air Quality (весна: береза й трави) — для `?demo=1&page=allergy` і тестів.
const demoAirQuality = <String, dynamic>{
  'current': {
    'european_aqi': 34,
    'pm2_5': 9.4,
    'pm10': 16.0,
    'dust': 1.0,
    'alder_pollen': 2.0,
    'birch_pollen': 86.0,
    'grass_pollen': 14.0,
    'mugwort_pollen': 0.0,
    'olive_pollen': 0.0,
    'ragweed_pollen': 0.0,
  },
  'hourly': {'time': [], 'birch_pollen': []},
};
