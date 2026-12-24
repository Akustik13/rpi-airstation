import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'rooms.dart';

/// Різка зміна показника: на скільки ([delta], зі знаком) і за скільки хвилин.
class Jump {
  const Jump(this.delta, this.minutes);
  final double delta;
  final int minutes;
  bool get up => delta > 0;
}

/// Короткий журнал показників кімнат (останні 90 хв, точка не частіше ніж раз на 2 хв), щоб помітити
/// різкий стрибок: «68% ↑ +34 за 5 хв» — у ванній хтось прийняв душ. Пишуть Головна (поки відкрита)
/// і оновлення віджетів (з додатку й у фоні раз на ~15 хв), тож журнал є й одразу після запуску.
class RecentValues {
  static const _key = 'recent_vals';
  static const keys = ['temperature', 'humidity', 'co2', 'pm2_5', 'voc_index'];

  /// Яка зміна за пів години вже помітна.
  static const minDelta = {'temperature': 2.0, 'humidity': 10.0, 'co2': 300.0, 'pm2_5': 15.0, 'voc_index': 80.0};
  static const _keepS = 90 * 60, _stepS = 120, _windowS = 30 * 60;

  static final Map<String, List<(int, double)>> _log = {};
  static bool _loaded = false;
  static int _savedAt = 0;

  static int _nowS() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  static Future<void> load() async {
    _log.clear();
    try {
      final s = (await SharedPreferences.getInstance()).getString(_key);
      if (s != null) {
        for (final e in (jsonDecode(s) as Map).entries) {
          _log['${e.key}'] = [
            for (final x in e.value as List) (((x as List)[0] as num).toInt(), (x[1] as num).toDouble()),
          ];
        }
      }
    } catch (_) {}
    _loaded = true;
  }

  static Future<void> ensureLoaded() async {
    if (!_loaded) await load();
  }

  /// Записати, що зараз показують кімнати (час — коли виміряно). Надворі не пишемо: там стрибки — погода.
  static void record(Iterable<Room> rooms, {int? now}) {
    final t = now ?? _nowS();
    for (final r in rooms) {
      if (r.outdoor) continue;
      for (final k in keys) {
        final b = r.best[k];
        if (b == null || !b.$2.fresh) continue;
        add('${b.$2.id}|$k', b.$1.toDouble(), at: t - (b.$2.age ?? 0));
      }
    }
  }

  static void add(String id, double v, {required int at}) {
    final l = _log.putIfAbsent(id, () => []);
    if (l.isNotEmpty && at - l.last.$1 < _stepS) return;
    l.add((at, v));
    l.removeWhere((e) => e.$1 < at - _keepS);
  }

  /// Зберегти (не частіше ніж раз на 2 хв, [force] — одразу, наприклад у фоні).
  static Future<void> save({bool force = false}) async {
    final t = _nowS();
    if (!force && t - _savedAt < _stepS) return;
    _savedAt = t;
    try {
      await (await SharedPreferences.getInstance()).setString(
        _key,
        jsonEncode({
          for (final e in _log.entries)
            if (e.value.isNotEmpty)
              e.key: [
                for (final x in e.value) [x.$1, x.$2],
              ],
        }),
      );
    } catch (_) {}
  }

  /// Різка зміна [k] у джерелі [id]: теперішнє [now] проти найменшого (зростання) чи найбільшого (спад)
  /// за останні пів години; null — нічого помітного.
  static Jump? jump(String id, String k, num now, {int? at}) {
    final l = _log['$id|$k'];
    final th = minDelta[k];
    if (l == null || th == null) return null;
    final t = at ?? _nowS();
    (int, double)? lo, hi;
    for (final e in l) {
      if (e.$1 < t - _windowS || e.$1 > t - 60) continue;
      if (lo == null || e.$2 < lo.$2) lo = e;
      if (hi == null || e.$2 > hi.$2) hi = e;
    }
    final v = now.toDouble();
    final up = lo == null ? 0.0 : v - lo.$2, down = hi == null ? 0.0 : hi.$2 - v;
    if (lo != null && up >= th && up >= down) return Jump(up, max(1, (t - lo.$1) ~/ 60));
    if (hi != null && down >= th) return Jump(-down, max(1, (t - hi.$1) ~/ 60));
    return null;
  }

  /// Те саме для показника кімнати (з того джерела, звідки його показуємо).
  static Jump? of(Room r, String k) {
    final b = r.best[k];
    if (b == null || !b.$2.fresh) return null;
    return jump(b.$2.id, k, b.$1, at: _nowS() - (b.$2.age ?? 0));
  }

  /// Демо (&jump=1): 5 хв тому вологість у спальні була 34%.
  static void demoJump() => add('D4:8A:FC:12:7C:22|humidity', 34, at: _nowS() - 300);

  /// «+34%», «+2.5°», «−600» — на скільки змінилось.
  static String deltaText(String k, double d) {
    final sign = d > 0 ? '+' : '−';
    final a = d.abs();
    return switch (k) {
      'temperature' => '$sign${a.toStringAsFixed(1)}°',
      'humidity' => '$sign${a.round()}%',
      _ => '$sign${a.round()}',
    };
  }
}
