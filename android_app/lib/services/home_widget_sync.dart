import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../station.dart';
import '../transport/cloud_transport.dart';
import '../ui/common.dart';
import 'alerts.dart';
import 'allergy.dart';
import 'diary.dart';
import 'air_report.dart';
import 'connector.dart';
import 'link_diag.dart';
import 'photo_today.dart';
import 'rooms_widget.dart';
import 'send_queue.dart';
import 'tag_sync.dart';
import 'weather_widget.dart';
import 'whereabouts.dart';
import 'widget_charts.dart';
import 'widget_prefs.dart';

/// Віджет на домашньому екрані Android (AirWidget.kt): короткий підсумок + CO₂, t°, вологість.
/// Оновлюється з додатку (коли приходять дані) і у фоні кожні ~15 хв через сервер (MQTT, retained state).
class HomeWidgetSync {
  static const _android = 'com.akustik13.airstation_app.AirWidget';
  static const _task = 'airstation_widget';
  static DateTime? _last;

  static int pct(Object? v, double lo, double hi) =>
      v is num ? (((v - lo) / (hi - lo)) * 100).clamp(0, 100).round() : 0;

  /// Рядки для віджета з даних станції.
  /// Станція вважається офлайн для віджета й сповіщення, якщо даних немає довше за це.
  static const offlineAfter = Duration(minutes: 10);

  static Map<String, String> compose(Map<String, dynamic> state, {DateTime? at}) {
    final s = (state['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    int worst = -1;
    Metric? culprit;
    final bad = <String>[];
    for (final m in metrics) {
      final l = m.level(s[m.key] as num?);
      if (l == null) continue;
      if (l > worst) {
        worst = l;
        culprit = m;
      }
      if ((normLevel(m.key, s[m.key] as num?) ?? 0) > 0) bad.add(m.label);
    }
    String f(String k, int d) => (s[k] as num?)?.toStringAsFixed(d) ?? '—';
    final now = at ?? DateTime.now();
    // дані станції давні (станція офлайн) — показуємо час даних, а не «зараз», і попереджаємо
    final ts = state['ts'];
    final dataAt = ts is num && ts > 0 ? DateTime.fromMillisecondsSinceEpoch((ts * 1000).round()) : null;
    final stale = dataAt != null && now.difference(dataAt) > offlineAfter;
    final t = stale ? dataAt : now;
    String two(int v) => v.toString().padLeft(2, '0');
    return {
      'w_status': switch (worst) {
        < 0 => 'AirStation',
        0 => 'Повітря чисте',
        1 => 'Повітря помірне',
        _ => 'Повітря погане',
      },
      'w_level': '$worst',
      'w_face': switch (worst) {
        < 0 => '🌿',
        0 => '😊',
        1 => '😐',
        _ => '😷',
      },
      ...tiles(s),
      'w_co2_pct': '${pct(s['co2'], 400, 2000)}',
      'w_t_pct': '${pct(s['temperature'], 10, 35)}',
      'w_h_pct': '${pct(s['humidity'], 0, 100)}',
      'w_co2': f('co2', 0),
      'w_t': f('temperature', 1),
      'w_h': f('humidity', 0),
      'w_note': stale
          ? '⚠ ${LinkDiag(LinkProblem.stationOffline, since: dataAt, now: now).title}'
          : bad.isEmpty
          ? 'Усе в нормі'
          : worst >= 2 && culprit != null
          ? 'Провітріть: ${bad.join(', ')}'
          : 'Поза нормою: ${bad.join(', ')}',
      'w_time': '${two(t.hour)}:${two(t.minute)}',
      'w_name': '${state['name'] ?? 'AirStation'}',
    };
  }

  static const logKeys = ['co2', 'temperature', 'humidity', 'pm2_5', 'voc_index', 'nox_index', 'pm1_0', 'pm4_0', 'pm10'];

  /// Історія за добу для графіка віджета: погодинні точки станції (`st.day`, коли додаток на зв'язку)
  /// + власні записи з кожного оновлення (і у фоні — тоді станція історію не дає).
  static Map<String, List<List<double>>> mergeLog(
    Map<String, List<List<double>>> log,
    Map<String, dynamic> sensors, {
    Map<String, List<List<double>>>? day,
    DateTime? now,
  }) {
    final t = (now ?? DateTime.now()).millisecondsSinceEpoch / 1000;
    final out = <String, List<List<double>>>{};
    for (final k in logKeys) {
      var pts = [...?log[k]];
      final d = day?[k];
      if (d != null && d.length >= 2) {
        final last = d.last[0];
        pts = [
          ...d.map((e) => [e[0], e[1]]),
          ...pts.where((e) => e[0] > last),
        ];
      }
      final v = sensors[k];
      if (v is num) {
        if (pts.isNotEmpty && t - pts.last[0] < 300) pts.removeLast(); // частіше ніж раз на 5 хв — замінюємо
        pts.add([t, v.toDouble()]);
      }
      pts = pts.where((e) => e[0] > t - 86400 && e[0] <= t + 60).toList();
      if (pts.isNotEmpty) out[k] = pts;
    }
    return out;
  }

  static Future<Map<String, List<List<double>>>> _readLog() async {
    final p = await SharedPreferences.getInstance();
    try {
      final j = jsonDecode(p.getString('air_log') ?? '{}') as Map;
      return j.map(
        (k, v) => MapEntry('$k', [
          for (final e in v as List) [((e as List)[0] as num).toDouble(), (e[1] as num).toDouble()],
        ]),
      );
    } catch (_) {
      return {};
    }
  }

  static Future<Map<String, List<List<double>>>> _log(
    Map<String, dynamic> sensors,
    Map<String, List<List<double>>>? day,
  ) async {
    final p = await SharedPreferences.getInstance();
    var old = <String, List<List<double>>>{};
    try {
      final j = jsonDecode(p.getString('air_log') ?? '{}') as Map;
      old = j.map(
        (k, v) => MapEntry('$k', [
          for (final e in v as List) [((e as List)[0] as num).toDouble(), (e[1] as num).toDouble()],
        ]),
      );
    } catch (_) {}
    final log = mergeLog(old, sensors, day: day);
    await p.setString('air_log', jsonEncode(log));
    return log;
  }

  /// Стрілка тренду за останню годину: ↑ / ↓ / '' (зміна менша за [eps]).
  static String trend(List<List<double>>? pts, double eps) {
    if (pts == null || pts.length < 2) return '';
    final now = pts.last;
    List<double>? ago;
    for (final e in pts.reversed) {
      if (now[0] - e[0] >= 2700) {
        ago = e;
        break;
      }
    }
    if (ago == null || now[0] - ago[0] > 3 * 3600) return '';
    final d = now[1] - ago[1];
    return d > eps ? '↑' : (d < -eps ? '↓' : '');
  }

  /// Підпис над графіком: «CO₂ за добу · 612–1340 ppm».
  static String chartLabel(String key, List<List<double>> pts) {
    final m = metricByKey(key);
    final vs = pts.map((e) => e[1]);
    final d = m?.digits ?? 1;
    final name = WidgetPrefs.airCharts[key] ?? key;
    return '$name за добу · ${vs.reduce(min).toStringAsFixed(d)}–${vs.reduce(max).toStringAsFixed(d)} ${m?.unit ?? ''}'
        .trim();
  }

  static String hex(Color c) =>
      '#${((c.r * 255).round() << 16 | (c.g * 255).round() << 8 | (c.b * 255).round()).toRadixString(16).padLeft(6, '0')}';

  /// Плитки віджета: значення, підпис рівня (норма / посередньо / погано) і його колір.
  /// w_co2 (кільце), w_t, w_h, w_pm (PM2.5), w_voc (VOC, або NOx, якщо VOC нема).
  static Map<String, String> tiles(Map<String, dynamic> s) {
    final out = <String, String>{};
    final voc = s['voc_index'] is num ? 'voc_index' : 'nox_index';
    for (final (w, k) in [('w_co2', 'co2'), ('w_t', 'temperature'), ('w_h', 'humidity'), ('w_pm', 'pm2_5'), ('w_voc', voc)]) {
      final v = s[k];
      final b = v is num ? bandOf(k, v) : null;
      out['${w}_lvl'] = b == null ? '' : bandName(k, b.$3);
      out['${w}_col'] = b == null ? '#94A3B8' : hex(bandColor(b.$3));
    }
    String f(String k, int d) => (s[k] as num?)?.toStringAsFixed(d) ?? '—';
    out['w_pm'] = f('pm2_5', 1);
    out['w_voc'] = f(voc, 0);
    out['w_voc_name'] = voc == 'voc_index' ? 'VOC' : 'NOx';
    return out;
  }

  static Future<void> push(Map<String, dynamic> state, {Map<String, List<List<double>>>? day}) async {
    if (kIsWeb) return;
    try {
      final vals = compose(state);
      final sensors = (state['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
      final log = await _log(sensors, day);
      for (final (k, w, eps) in const [
        ('co2', 'w_co2', 30.0),
        ('temperature', 'w_t', 0.3),
        ('humidity', 'w_h', 2.0),
        ('pm2_5', 'w_pm', 3.0),
        ('voc_index', 'w_voc', 15.0),
      ]) {
        final a = trend(log[k], eps);
        if (a.isNotEmpty && vals[w] != '—') vals[w] = '${vals[w]} $a';
      }
      final wp = await WidgetPrefs.load();
      final pts = log[wp.airChart] ?? const [];
      final dir0 = Directory('${(await getApplicationSupportDirectory()).path}/widgets');
      if (!dir0.existsSync()) dir0.createSync(recursive: true);
      final ring = File('${dir0.path}/air_ring.png');
      await ring.writeAsBytes(ringGauge('co2', (sensors['co2'] as num?)?.toDouble()));
      vals['w_ring'] = ring.path;
      vals['w_chart'] = '';
      vals['w_chart_lbl'] = '';
      vals['w_bars'] = wp.airBars ? '1' : '0';
      if (wp.airChart != 'off' && pts.length >= 2) {
        final dir = Directory('${(await getApplicationSupportDirectory()).path}/widgets');
        if (!dir.existsSync()) dir.createSync(recursive: true);
        final f = File('${dir.path}/air_chart.png');
        final series = [for (final e in pts) (DateTime.fromMillisecondsSinceEpoch((e[0] * 1000).round()), e[1])];
        final dec = metricByKey(wp.airChart)?.digits == 0 ? 0 : 1;
        await f.writeAsBytes(
          wp.bars
              ? barChart(series, zones: zonesFor(wp.airChart), decimals: dec, fromZero: wp.airChart.startsWith('pm'), now: DateTime.now())
              : lineChart(series, zones: zonesFor(wp.airChart), decimals: dec),
        );
        vals['w_chart'] = f.path;
        vals['w_chart_lbl'] = '${chartLabel(wp.airChart, pts)} · тап по плитці — інший графік';
        vals['w_chart_key'] = wp.airChart;
      }
      // графік для кожної плитки заздалегідь: тап по кільцю CO₂ чи плитці перемикає графік без додатка
      final vocKey = sensors['voc_index'] is num ? 'voc_index' : 'nox_index';
      vals['w_voc_key'] = vocKey;
      if (wp.airChart != 'off') {
        for (final k in ['co2', 'temperature', 'humidity', 'pm2_5', vocKey]) {
          final kp = log[k] ?? const [];
          vals['w_chart_$k'] = '';
          vals['w_lbl_$k'] = '';
          if (kp.length < 2) continue;
          final f = File('${dir0.path}/air_chart_$k.png');
          final series = [for (final e in kp) (DateTime.fromMillisecondsSinceEpoch((e[0] * 1000).round()), e[1])];
          final dec = metricByKey(k)?.digits == 0 ? 0 : 1;
          await f.writeAsBytes(
            wp.bars
                ? barChart(series, zones: zonesFor(k), decimals: dec, fromZero: k.startsWith('pm'), now: DateTime.now())
                : lineChart(series, zones: zonesFor(k), decimals: dec),
          );
          vals['w_chart_$k'] = f.path;
          vals['w_lbl_$k'] = chartLabel(k, kp);
        }
      }
      for (final e in vals.entries) {
        await HomeWidget.saveWidgetData<String>(e.key, e.value);
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: _android);
    } catch (e) {
      debugPrint('[widget] $e');
    }
    await WeatherSync.push(state);
    try {
      await AllergySync.push(state, await _readLog());
    } catch (e) {
      debugPrint('[allergy] $e');
    }
    await RoomsWidgetSync.push(state); // «Кімнати» й «Одна кімната» (сам ловить помилки)
  }

  /// Із додатку: щойно приходять нові дані — оновити віджет (не частіше ніж раз на хвилину).
  static void attach(Station st) {
    if (kIsWeb) return;
    WeatherSync.attach(st);
    st.addListener(() {
      final s = st.state;
      if (s == null || st.offline || !st.connected) return;
      final now = DateTime.now();
      if (_last != null && now.difference(_last!) < const Duration(minutes: 1)) return;
      _last = now;
      push(s, day: st.day);
    });
  }

  static Future<void>? _init;

  /// Workmanager ініціалізується один раз (спільний для віджета, черги фото й ранкового альбому).
  static Future<void> ensureInit() => _init ??= Workmanager().initialize(widgetBackground);

  /// Фонове оновлення кожні ~15 хв (мінімум Android), лише коли є мережа.
  static Future<void> schedule() async {
    if (kIsWeb) return;
    try {
      await ensureInit();
      await Workmanager().registerPeriodicTask(
        _task,
        _task,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (e) {
      debugPrint('[widget] schedule: $e');
    }
  }

  /// Сповіщення «станція офлайн» (раз на кожен випадок): LWT offline або даних немає довше [offlineAfter].
  static Future<void> offlineCheck(num? ts, String? peer, {DateTime? now}) async {
    final p = await SharedPreferences.getInstance();
    if (!(p.getBool('notify_offline') ?? true)) return;
    final at = ts == null || ts <= 0 ? null : DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
    final down = peer == 'offline' || (at != null && (now ?? DateTime.now()).difference(at) > offlineAfter);
    if (!down) {
      await p.remove('offline_notified');
      return;
    }
    final key = '${ts ?? peer}';
    if (p.getString('offline_notified') == key) return;
    await p.setString('offline_notified', key);
    await Alerts.notify(
      9101,
      'AirStation офлайн',
      'Станція не на зв\'язку${at == null ? '' : ' ${LinkDiag.sinceText(at)}'}. '
      'Сервер працює — перевірте живлення і Wi-Fi станції.',
      channel: 'station',
      payload: 'airstation://link',
    );
  }

  /// Фон: підключитися до сервера, взяти останній (retained) стан станції і оновити віджет.
  static Future<bool> refreshFromCloud() async {
    final cfg = await Connector.savedCloud();
    if (cfg == null || cfg.pass.isEmpty) return true; // без інтернет-налаштувань — нічого робити
    final t = CloudTransport(cfg);
    try {
      final got = Completer<Map<String, dynamic>>();
      final sub = t.messages.listen((m) {
        if (m['ev'] == 'state' && m['data'] is Map && !got.isCompleted) {
          got.complete((m['data'] as Map).cast<String, dynamic>());
        }
      });
      await t.open().timeout(const Duration(seconds: 20));
      final state = await got.future.timeout(const Duration(seconds: 15));
      await sub.cancel();
      await push(state);
      await TagSync.remember(state);
      await offlineCheck(state['ts'] as num?, t.peerStatus);
      return true;
    } catch (e) {
      debugPrint('[widget] фон: $e');
      return true; // не повторюємо агресивно — наступний запуск за 15 хв
    } finally {
      await t.close();
    }
  }
}

@pragma('vm:entry-point')
void widgetBackground() {
  Workmanager().executeTask(
    (task, _) => switch (task) {
      SendQueue.task => SendQueue.runBackground(),
      PhotoToday.task => PhotoToday.runBackground(),
      _ => WeatherSync.refreshAstroBackground().then((_) => HomeWidgetSync.refreshFromCloud()).then((ok) async {
        await PhotoToday.ensureBackground(); // «Спогад дня» не порожній одразу після додавання
        await AirReports.background(); // ранковий і вечірній звіти про повітря (перед попередженнями щоденника)
        await DiaryWidgetSync.background(); // щоденник: дослати записи віджета, свіжа порада
        try {
          await Whereabouts.background(); // «Де я»: що чує телефон (брелок, кімнати, станція) → сервер
        } catch (_) {}
        try {
          await TagSync.run(background: true); // журнали BLE-міток поруч → сервер (без дублів)
        } catch (_) {}
        // «Спогад дня» гортається сам: віджет перераховує поточне фото за часом при кожному оновленні
        await HomeWidget.updateWidget(qualifiedAndroidName: 'com.akustik13.airstation_app.MemoryWidget');
        return ok;
      }),
    },
  );
}
