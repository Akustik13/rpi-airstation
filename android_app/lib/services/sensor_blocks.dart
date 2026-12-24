import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

/// Як показати значення в блоці на сторінці датчика: шкала (як на станції), лінійка норми, графік,
/// стовпчики, велике число, підсумки (сьогодні, учора, тиждень, місяць).
const blockKinds = ['gauge', 'ruler', 'line', 'bars', 'number', 'stats'];

/// За який час: 1 год, 6 год, доба, тиждень, місяць.
const blockPeriods = ['1h', '6h', 'day', 'week', 'month'];

int periodHours(String p) => switch (p) {
  '1h' => 1,
  '6h' => 6,
  'week' => 168,
  'month' => 720,
  _ => 24,
};

/// Типовий розмір нового блоку: шкала й число — пів ширини, решта — на всю.
bool kindWide(String kind) => kind != 'gauge' && kind != 'number';

/// Один блок на сторінці датчика: який показник ЦЬОГО датчика, як і за який час, якого розміру;
/// для графіка — ще інший датчик, що міряє те саме, пунктиром.
class SensorBlock {
  const SensorBlock(this.kind, this.key, {this.period = 'day', this.wide = false, this.cmp});

  final String kind, key, period;
  final bool wide;

  /// Інший датчик пунктиром (лише графік): MAC мітки або «@station»; null — без порівняння.
  final String? cmp;

  int get hours => periodHours(period);

  SensorBlock copyWith({String? kind, String? key, String? period, bool? wide, String? cmp, bool noCmp = false}) =>
      SensorBlock(
        kind ?? this.kind,
        key ?? this.key,
        period: period ?? this.period,
        wide: wide ?? this.wide,
        cmp: noCmp ? null : (cmp ?? this.cmp),
      );

  Map<String, dynamic> toJson() => {
    'k': kind,
    'm': key,
    if (period != 'day') 'p': period,
    if (wide) 'w': 1,
    if (cmp != null) 'c': cmp,
  };

  static SensorBlock? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = j['k'], key = j['m'];
    if (kind is! String || key is! String || !blockKinds.contains(kind) || key.isEmpty) return null;
    final p = j['p'];
    final c = j['c'];
    return SensorBlock(
      kind,
      key,
      period: p is String && blockPeriods.contains(p) ? p : 'day',
      wide: j['w'] == 1 || j['w'] == true,
      cmp: kind == 'line' && c is String && c.isNotEmpty ? c : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SensorBlock &&
      other.kind == kind &&
      other.key == key &&
      other.period == period &&
      other.wide == wide &&
      other.cmp == cmp;

  @override
  int get hashCode => Object.hash(kind, key, period, wide, cmp);

  @override
  String toString() => 'SensorBlock($kind $key $period${wide ? ' wide' : ''}${cmp == null ? '' : ' vs $cmp'})';
}

/// Свої шкали й графіки на сторінках датчиків: у кожного датчика (MAC мітки чи «@station») свій набір.
/// Немає свого — типовий [defaults] із того, що датчик міряє. Блоки показників, яких датчик зараз не
/// шле, лишаються в наборі (з'являться, щойно він їх знову надішле), лише не показуються.
class SensorBlocks {
  static const _pref = 'sensor_blocks';

  /// Змінився чийсь набір — сторінки перемальовуються.
  static final changed = ValueNotifier<int>(0);
  static Map<String, List<SensorBlock>> _lists = {};
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final s = (await SharedPreferences.getInstance()).getString(_pref);
      if (s != null) _lists = decode(s);
    } catch (_) {}
    changed.value++;
  }

  static Map<String, List<SensorBlock>> decode(String s) {
    final j = jsonDecode(s);
    if (j is! Map) return {};
    return {
      for (final e in j.entries)
        if (e.value is List)
          '${e.key}': [for (final b in e.value as List) ?SensorBlock.fromJson(b)],
    };
  }

  static String encode(Map<String, List<SensorBlock>> m) => jsonEncode({
    for (final e in m.entries) e.key: [for (final b in e.value) b.toJson()],
  });

  static Future<void> _save() async {
    changed.value++;
    try {
      await (await SharedPreferences.getInstance()).setString(_pref, encode(_lists));
    } catch (_) {}
  }

  /// Свій набір датчика; null — типовий.
  static List<SensorBlock>? custom(String id) => _lists[id];

  /// Увесь набір датчика: свій або типовий для [keys] (те, що датчик міряє).
  static List<SensorBlock> all(String id, List<String> keys, {bool station = false}) =>
      _lists[id] ?? defaults(keys, station: station);

  /// Що показати зараз: (місце в наборі, блок) — лише показники, які датчик міряє.
  static List<(int, SensorBlock)> shown(String id, List<String> keys, {bool station = false}) => [
    for (final (i, b) in all(id, keys, station: station).indexed)
      if (keys.contains(b.key)) (i, b),
  ];

  static Future<void> setAll(String id, List<SensorBlock> l) async {
    _lists = {..._lists, id: List.unmodifiable(l)};
    await _save();
  }

  /// Додати в кінець набору (типовий спершу стає своїм).
  static Future<void> add(String id, List<String> keys, SensorBlock b, {bool station = false}) =>
      setAll(id, [...all(id, keys, station: station), b]);

  static Future<void> replace(String id, List<String> keys, int i, SensorBlock b, {bool station = false}) {
    final l = [...all(id, keys, station: station)];
    if (i < 0 || i >= l.length) return Future.value();
    l[i] = b;
    return setAll(id, l);
  }

  static Future<void> remove(String id, List<String> keys, int i, {bool station = false}) {
    final l = [...all(id, keys, station: station)];
    if (i < 0 || i >= l.length) return Future.value();
    l.removeAt(i);
    return setAll(id, l);
  }

  /// Вище (−1) чи нижче (+1) серед показаних: міняється місцями з сусіднім показаним блоком.
  static Future<void> move(String id, List<String> keys, int i, int dir, {bool station = false}) {
    final vis = [for (final (j, _) in shown(id, keys, station: station)) j];
    final p = vis.indexOf(i);
    if (p < 0 || p + dir < 0 || p + dir >= vis.length) return Future.value();
    final l = [...all(id, keys, station: station)];
    final j = vis[p + dir];
    final t = l[i];
    l[i] = l[j];
    l[j] = t;
    return setAll(id, l);
  }

  /// «Повернути як було спочатку» — знову типовий набір.
  static Future<void> reset(String id) async {
    if (!_lists.containsKey(id)) return;
    _lists = {..._lists}..remove(id);
    await _save();
  }

  /// Типовий набір із того, що датчик міряє: дві шкали головного (повітря, інакше клімат), графік за добу;
  /// у станції — ще VOC і NOx числами й вологість лінійкою; у мітки — підсумки, як були на її сторінці.
  static List<SensorBlock> defaults(List<String> keys, {bool station = false}) {
    const air = ['co2', 'iaq', 'pm2_5', 'voc_index'];
    final a = [for (final k in air) if (keys.contains(k)) k];
    final first = a.isNotEmpty
        ? a.first
        : (keys.contains('temperature') ? 'temperature' : (keys.isEmpty ? null : keys.first));
    if (first == null) return const [];
    String? second;
    for (final k in [...a.skip(1), 'humidity', 'temperature', ...keys]) {
      if (k != first && k != 'feels' && keys.contains(k)) {
        second = k;
        break;
      }
    }
    final shown = {first, ?second};
    return [
      SensorBlock('gauge', first),
      if (second != null) SensorBlock('gauge', second),
      SensorBlock('line', first, wide: true),
      if (keys.contains('voc_index') && !shown.contains('voc_index')) const SensorBlock('number', 'voc_index'),
      if (keys.contains('nox_index') && !shown.contains('nox_index')) const SensorBlock('number', 'nox_index'),
      if (keys.contains('humidity') && !shown.contains('humidity'))
        const SensorBlock('ruler', 'humidity', wide: true),
      if (!station) SensorBlock('stats', first, wide: true),
    ];
  }

  @visibleForTesting
  static void resetForTest([Map<String, List<SensorBlock>> lists = const {}]) {
    _lists = {...lists};
    _loaded = true;
    changed.value++;
  }
}
