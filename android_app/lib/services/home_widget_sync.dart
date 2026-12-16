import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:workmanager/workmanager.dart';

import '../station.dart';
import '../transport/cloud_transport.dart';
import '../ui/common.dart';
import 'connector.dart';
import 'photo_today.dart';
import 'send_queue.dart';
import 'weather_widget.dart';

/// Віджет на домашньому екрані Android (AirWidget.kt): короткий підсумок + CO₂, t°, вологість.
/// Оновлюється з додатку (коли приходять дані) і у фоні кожні ~15 хв через сервер (MQTT, retained state).
class HomeWidgetSync {
  static const _android = 'com.akustik13.airstation_app.AirWidget';
  static const _task = 'airstation_widget';
  static DateTime? _last;

  static int pct(Object? v, double lo, double hi) =>
      v is num ? (((v - lo) / (hi - lo)) * 100).clamp(0, 100).round() : 0;

  /// Рядки для віджета з даних станції.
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
    final t = at ?? DateTime.now();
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
      'w_co2_pct': '${pct(s['co2'], 400, 2000)}',
      'w_t_pct': '${pct(s['temperature'], 10, 35)}',
      'w_h_pct': '${pct(s['humidity'], 0, 100)}',
      'w_co2': f('co2', 0),
      'w_t': f('temperature', 1),
      'w_h': f('humidity', 0),
      'w_note': bad.isEmpty
          ? 'Усе в нормі'
          : worst >= 2 && culprit != null
          ? 'Провітріть: ${bad.join(', ')}'
          : 'Поза нормою: ${bad.join(', ')}',
      'w_time': '${two(t.hour)}:${two(t.minute)}',
      'w_name': '${state['name'] ?? 'AirStation'}',
    };
  }

  static Future<void> push(Map<String, dynamic> state) async {
    if (kIsWeb) return;
    try {
      for (final e in compose(state).entries) {
        await HomeWidget.saveWidgetData<String>(e.key, e.value);
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: _android);
    } catch (e) {
      debugPrint('[widget] $e');
    }
    await WeatherSync.push(state);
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
      push(s);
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
        return ok;
      }),
    },
  );
}
