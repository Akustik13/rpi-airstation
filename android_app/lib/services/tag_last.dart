import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'tag_stats.dart';
import 'tag_store.dart';

/// Останні відомі значення мітки і коли вони були.
class TagLastRec {
  TagLastRec(this.at, this.vals, {this.fromHub = false});
  final DateTime at;
  final Map<String, num> vals;

  /// Узято з історії на сервері (телефон сам цих значень не бачив).
  final bool fromHub;

  int get age => DateTime.now().difference(at).inSeconds;

  Map<String, dynamic> toJson() => {'t': at.millisecondsSinceEpoch ~/ 1000, 'v': vals, if (fromHub) 'h': 1};

  static TagLastRec? fromJson(Object? j) {
    if (j is! Map || j['t'] is! num || j['v'] is! Map) return null;
    final v = <String, num>{
      for (final e in (j['v'] as Map).entries)
        if (e.value is num) '${e.key}': e.value as num,
    };
    if (v.isEmpty) return null;
    return TagLastRec(DateTime.fromMillisecondsSinceEpoch((j['t'] as num).toInt() * 1000), v, fromHub: j['h'] == 1);
  }
}

/// Останні відомі значення міток — щоб картки й сторінка мітки не були порожні, коли мітку зараз ніхто не чує.
///
/// Станція після перезапуску пам'ятає лише, коли востаннє чула мітку, а не що та показувала; телефон після
/// перезапуску додатка теж починає з нуля. Тож телефон сам пам'ятає останній знімок кожної мітки (prefs
/// `tags_last_vals`), а коли не бачив нічого — бере останні точки історії мітки з сервера.
class TagLast {
  static const _key = 'tags_last_vals';
  static final Map<String, TagLastRec> _m = {};

  /// Змінюється, коли з сервера прийшли значення, яких ще не було (картки перебудовуються).
  static final version = ValueNotifier<int>(0);
  static bool _loaded = false;
  static Timer? _saveT, _rememberT;
  static final Map<String, DateTime> _asked = {};
  static Station? _st;

  static Future<void> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw != null) {
        for (final e in (jsonDecode(raw) as Map).entries) {
          final r = TagLastRec.fromJson(e.value);
          if (r != null) _m.putIfAbsent('${e.key}', () => r);
        }
      }
    } catch (_) {}
    _loaded = true;
  }

  static TagLastRec? of(String mac) => _m[mac.toUpperCase()];

  /// Значення [key] з останнього знімка мітки.
  static num? valueOf(String mac, String key) => of(mac)?.vals[key];

  /// Запам'ятати, що мітки показують зараз (лише новіше за те, що вже знаємо). Без сповіщень — безпечно
  /// викликати під час побудови екрана.
  static void remember(Iterable<TagView> views, {DateTime? now}) {
    final t0 = now ?? DateTime.now();
    var changed = false;
    for (final v in views) {
      final vals = v.values;
      if (vals.isEmpty || v.age == null) continue;
      final at = t0.subtract(Duration(seconds: v.age!));
      final cur = _m[v.mac];
      // лише новіше (картки, що самі показують збережене, дають той самий час — пропускаємо)
      if (cur != null && !at.isAfter(cur.at.add(const Duration(seconds: 2)))) continue;
      _m[v.mac] = TagLastRec(at, Map.of(vals));
      changed = true;
    }
    if (changed && !TagStore.inDemo) _saveLater();
  }

  static void _saveLater() {
    if (_saveT?.isActive == true) return;
    _saveT = Timer(const Duration(seconds: 30), _save);
  }

  static Future<void> _save() async {
    if (!_loaded) await load();
    try {
      final known = {for (final t in TagStore.tags.value) t.mac};
      await (await SharedPreferences.getInstance()).setString(
        _key,
        jsonEncode({
          for (final e in _m.entries)
            if (known.isEmpty || known.contains(e.key)) e.key: e.value.toJson(),
        }),
      );
    } catch (_) {}
  }

  /// Слідкувати за станцією й ефіром: що мітки показують — запам'ятовується (не частіше ніж раз на 5 с).
  static void attach(Station st) {
    if (identical(_st, st)) return;
    _st = st;
    void go() {
      if (_rememberT?.isActive == true) return;
      _rememberT = Timer(const Duration(seconds: 5), () => remember(TagStore.views(st)));
    }

    st.addListener(go);
    TagStore.heard.addListener(go);
    go();
  }

  /// Тести й демо: підмінити сервер — ключ → ряди [час с, значення].
  @visibleForTesting
  static Future<List<List<double>>> Function(TagView v, String key, int hours)? fake;

  /// Мітка порожня і телефон про неї нічого не знає — взяти останні точки історії з сервера
  /// (раз на 10 хв на мітку). [params] — що мітка міряє (state.ext[].params), якщо відомо.
  static void want(TagView v, {List<String>? params}) {
    if (v.values.isNotEmpty || of(v.mac) != null) return;
    final a = _asked[v.mac];
    if (a != null && DateTime.now().difference(a) < const Duration(minutes: 10)) return;
    _asked[v.mac] = DateTime.now();
    unawaited(_fetch(v, keysFor(v, params: params)));
  }

  /// Що питати в сервера: вибране людиною на картці, що мітка міряє, і типові клімат-ключі.
  static List<String> keysFor(TagView v, {List<String>? params}) {
    final out = <String>[];
    for (final k in [...v.meta.show, ...?params, 'temperature', 'humidity', 'pressure']) {
      if (k != 'feels' && !out.contains(k)) out.add(k);
    }
    return out.take(5).toList();
  }

  static Future<void> _fetch(TagView v, List<String> keys) async {
    final vals = <String, num>{};
    DateTime? at;
    for (final k in keys) {
      try {
        var pts = await _rows(v, k, 48);
        if (pts.isEmpty) pts = await _rows(v, k, 24 * 30);
        if (pts.isEmpty) continue;
        final p = pts.last;
        vals[k] = p[1];
        final t = DateTime.fromMillisecondsSinceEpoch((p[0] * 1000).round());
        if (at == null || t.isAfter(at)) at = t;
      } catch (e) {
        debugPrint('[tag last] ${v.mac} $k: $e');
        break; // сервер недоступний — інші ключі теж не вийдуть
      }
    }
    if (vals.isEmpty || at == null || of(v.mac) != null) return;
    _m[v.mac] = TagLastRec(at, vals, fromHub: true);
    if (!TagStore.inDemo) _saveLater();
    version.value++;
  }

  static Future<List<List<double>>> _rows(TagView v, String key, int hours) async {
    final f = fake;
    if (f != null) return f(v, key, hours);
    if (TagStore.inDemo) {
      // демо: правдоподібна зимова доба, остання точка — 3 год тому
      final seed = TagView(v.meta, vals: const {'temperature': -2.0, 'humidity': 82, 'pressure': 1008.5});
      final now = DateTime.now().subtract(const Duration(hours: 3));
      return [for (final r in TagStats.demoRows(seed, key, now.subtract(Duration(hours: hours)), now, 48)) [r[0], r[1]]];
    }
    return TagStore.hubHistory(v, key, hours: hours);
  }

  /// Тести: записати одразу, не чекаючи 30 с.
  @visibleForTesting
  static Future<void> flush() async {
    _saveT?.cancel();
    await _save();
  }

  /// Тести: забути все.
  @visibleForTesting
  static void reset() {
    _m.clear();
    _asked.clear();
    _st = null;
    version.value = 0;
  }
}
