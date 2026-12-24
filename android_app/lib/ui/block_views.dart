import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/air_sensor.dart' show iaqWord;
import '../services/sensor_blocks.dart';
import '../services/tag_stats.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'common.dart';
import 'gauge.dart';
import 'home_house.dart' show kHouseCard, kHouseEdge;
import 'tags_pages.dart' show kStationSensor, sensorKeys, sensorName, tagMetric;
import 'tags_ui.dart' show paramIcon;

// ───────────────────────────── Звідки дані ─────────────────────────────

/// Датчик, чиї дані показують блоки: мітка (MAC) або станція ([kStationSensor]).
class BlockSrc {
  const BlockSrc(this.st, this.id);
  final Station st;
  final String id;

  bool get isStation => id == kStationSensor;
  TagView? get view => isStation ? null : TagStore.view(st, id);
  bool get outdoor => view?.kind == 'outdoor';

  /// Що датчик міряє (без службових значень).
  List<String> get keys => sensorKeys(st, id);

  /// Кімната одним словом: «Спальня», «З собою», «Станція».
  String get name => sensorName(st, id);

  /// Що це за пристрій: станція, мітка, брелок.
  String get who => isStation ? 'станція' : (view?.carry == true ? 'брелок' : 'мітка');

  /// Дані свіжі (є зв'язок).
  bool get live => isStation ? st.connected && !st.offline && !st.stationOffline : !(view?.stale ?? true);

  /// Значення зараз.
  num? now(String k) {
    if (isStation) {
      final v = (st.state?['sensors'] as Map?)?[k];
      return v is num ? v : null;
    }
    final v = view;
    return v == null ? null : (k == 'feels' ? v.feels : v.values[k]);
  }

  Metric metric(String k) => blockMetric(k, outdoor: outdoor);

  @override
  bool operator ==(Object other) => other is BlockSrc && other.id == id && identical(other.st, st);

  @override
  int get hashCode => id.hashCode;
}

/// Ряди історії: [час с, середнє, мін, макс] і чому їх немає (сервер не налаштовано, помилка).
class BlockRows {
  const BlockRows(this.pts, {this.err});
  final List<List<double>> pts;
  final Object? err;
}

/// Історія для блоків: спільна для всіх блоків сторінки (графік і шкала того самого показника за той самий час
/// беруть один запит), тримається 3 хв; давнє показується, поки йде новий запит, а прийшло — [version] +1.
class BlockData {
  static final version = ValueNotifier<int>(0);
  static final Map<String, _Slot> _slots = {};
  static const fresh = Duration(minutes: 3);

  /// Тести: підмінити джерело — ряди [час, середнє, мін, макс].
  @visibleForTesting
  static Future<List<List<double>>> Function(BlockSrc src, String key, DateTime from, DateTime to, int points)? fake;

  @visibleForTesting
  static void clear() => _slots.clear();

  /// Проміжок: 1h, 6h, day, week, month — за останні N год; «h31» — 31 доба погодинно, рівно по годинах
  /// (для тижня й місяця в підсумках); «d2» — від учорашньої півночі по 10 хв (сьогодні й учора).
  static (DateTime, DateTime, int) spanOf(String span, DateTime now) {
    switch (span) {
      case 'h31':
        final to = DateTime(now.year, now.month, now.day, now.hour + 1);
        final from = DateTime(to.year, to.month, to.day - 31, to.hour);
        return (from, to, to.difference(from).inHours);
      case 'd2':
        final from = DateTime(now.year, now.month, now.day - 1);
        return (from, now, max(1, now.difference(from).inMinutes ~/ 10));
    }
    final h = periodHours(span);
    final n = switch (span) {
      '1h' => 60,
      '6h' => 72,
      'week' => 168,
      'month' => 240,
      _ => 144,
    };
    return (now.subtract(Duration(hours: h)), now, n);
  }

  /// Що вже є (можливо, трохи давнє); давнє чи відсутнє — дозапит у фоні. null — вантажиться вперше.
  static BlockRows? get(BlockSrc src, String key, String span) {
    final s = _slots.putIfAbsent('${src.id}|$key|$span', _Slot.new);
    final now = DateTime.now();
    if (!s.busy && (s.at == null || now.difference(s.at!) > fresh)) {
      s.busy = true;
      final (from, to, n) = spanOf(span, now);
      unawaited(
        _fetch(src, key, from, to, n)
            .then<void>(
              (r) => s.rows = BlockRows(r),
              // не вдалося — лишаємо те, що вже показано; нічого не було — кажемо чому
              onError: (Object e) {
                if (!(s.rows?.pts.isNotEmpty ?? false)) s.rows = BlockRows(const [], err: e);
              },
            )
            .whenComplete(() {
              s.at = DateTime.now();
              s.busy = false;
              version.value++;
            }),
      );
    }
    return s.rows;
  }

  static Future<List<List<double>>> _fetch(BlockSrc src, String key, DateTime from, DateTime to, int points) async {
    final f = fake;
    if (f != null) return f(src, key, from, to, points);
    if (src.isStation ? src.st.isDemo : TagStore.inDemo) {
      return demoToNow(await _real(src, key, from, to, points), src.now(key), to);
    }
    return _real(src, key, from, to, points);
  }

  static Future<List<List<double>>> _real(BlockSrc src, String key, DateTime from, DateTime to, int points) async {
    if (!src.isStation) {
      final v = src.view;
      return v == null ? const [] : TagStats.rows(v, key, from, to, points);
    }
    final hours = to.difference(from).inMinutes / 60;
    // станція тримає тиждень історії; довше — із сервера, а немає його — хоч тиждень
    if (hours > 169 && !src.st.isDemo) {
      try {
        final r = await TagStats.hubRows(key, from, to, points);
        if (r.isNotEmpty) return r;
      } catch (_) {}
    }
    final pts = await src.st.history(key, hours: min(hours, 168.0), points: min(points, 500));
    return [
      for (final p in pts) [p[0], p[1], p[1], p[1]],
    ];
  }
}

/// Демо: вигадана історія за останні 3 год плавно сходиться до того, що датчик показує зараз, —
/// без сходинки в кінці графіка. Справжніх даних не чіпає.
@visibleForTesting
List<List<double>> demoToNow(List<List<double>> pts, num? cur, DateTime to) {
  if (cur == null || pts.isEmpty) return pts;
  final end = to.millisecondsSinceEpoch / 1000;
  final d = cur - pts.last[1];
  return [
    for (final p in pts)
      if (end - p[0] >= 3 * 3600)
        p
      else
        () {
          final f = 1 - (end - p[0]) / (3 * 3600);
          return [p[0], for (final v in p.skip(1)) v + d * f * f];
        }(),
  ];
}

class _Slot {
  BlockRows? rows;
  DateTime? at;
  bool busy = false;
}

// ───────────────────────────── Показник: слова, кольори, числа ─────────────────────────────

const _iaqMetric = Metric(
  'iaq',
  'Якість повітря',
  '',
  Icons.eco_outlined,
  Group.air,
  Color(0xFF2DD4BF),
  digits: 0,
  levels: [50, 150],
  scale: [0, 300],
  zones: [50, 150, 300],
);
const _eco2Metric = Metric(
  'eco2',
  'eCO₂ (оцінка)',
  'ppm',
  Icons.air,
  Group.air,
  Color(0xFF34D399),
  digits: 0,
  levels: [800, 1200],
  scale: [400, 2400],
  zones: [800, 1200, 2000],
  short: 'eCO₂',
);

/// Показник для блоків: як деінде в додатку (надворі — вуличні зони); якість повітря мітки (IAQ) і eCO₂ —
/// зі своїми зонами (як на Головній: до 50 добре, до 150 помірно).
Metric blockMetric(String k, {bool outdoor = false}) => switch (k) {
  'iaq' => _iaqMetric,
  'eco2' => _eco2Metric,
  _ => tagMetric(k, outdoor: outdoor),
};

/// Смуги зон показника (норма, посередньо, погано…); без зон — порожньо.
List<Band> blockBands(Metric m) {
  final b = zoneBands(m.key);
  if (b.isNotEmpty) return b;
  final z = m.zones ?? m.levels;
  if (z == null) return const [];
  return [for (var i = 0; i <= z.length; i++) (i == 0 ? -1e9 : z[i - 1], i == z.length ? 1e9 : z[i], i)];
}

Band? _bandAt(List<Band> bands, num v) {
  for (final b in bands) {
    if (v <= b.$2) return b;
  }
  return bands.isEmpty ? null : bands.last;
}

/// Слово й колір значення: «норма», «сухо», «комфорт»…; якість повітря — словами шкали Bosch; без зон — null.
(String, Color)? blockWord(Metric m, num? v) {
  if (v == null) return null;
  final b = _bandAt(blockBands(m), v);
  if (b == null) return null;
  return (m.key == 'iaq' ? iaqWord(v) : bandName(m.key, b.$3), bandColor(b.$3));
}

/// Колір самого числа: у повітря й пилу — колір зони, у клімату — білий (слово поруч кольорове).
Color blockValueColor(Metric m, num? v) {
  if (v == null || m.zones == null) return _kText;
  final b = _bandAt(blockBands(m), v);
  return b == null ? _kText : bandColor(b.$3);
}

/// Число коротко: «22.3°», «45%», «560 ppm», «98»; eCO₂ — «~620 ppm». [unit] false — без ppm, гПа тощо.
String bv(Metric m, num v, {bool unit = true}) {
  final s = '${m.key == 'eco2' ? '~' : ''}${m.fmt(v)}';
  final u = m.unit;
  if (u == '°C') return '$s°';
  if (u == '%') return '$s%';
  return !unit || u.isEmpty ? s : '$s $u';
}

/// Одиниця під великим числом: «ppm», «гПа»; градуси й відсотки вже при числі.
String bu(Metric m) => m.unit == '°C' || m.unit == '%' ? '' : m.unit;

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
String _two(int v) => v.toString().padLeft(2, '0');
const _wd = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'нд'];
DateTime _dt(double ts) => DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
double _nowTs() => DateTime.now().millisecondsSinceEpoch / 1000;

/// «1 год», «доба»… — у заголовку блоку.
String periodShort(String p) => switch (p) {
  '1h' => '1 год',
  '6h' => '6 год',
  'week' => 'тиждень',
  'month' => 'місяць',
  _ => 'доба',
};

/// «за годину», «за добу»…
String periodLong(String p) => switch (p) {
  '1h' => 'за годину',
  '6h' => 'за 6 год',
  'week' => 'за тиждень',
  'month' => 'за місяць',
  _ => 'за добу',
};

/// Коли було найбільше чи найменше: «о 05:10», за тиждень — день тижня, за місяць — дата.
String _when(double ts, String period) {
  final d = _dt(ts);
  if (period == 'week') return _wd[d.weekday - 1];
  if (period == 'month') return '${d.day}.${_two(d.month)}';
  return 'о ${_two(d.hour)}:${_two(d.minute)}';
}

const _kText = Color(0xFFE8EEF7), _kSub = Color(0xFF93A1B7), _kBody = Color(0xFFC9D3E1);

// ───────────────────────────── Ряди: допоміжне ─────────────────────────────

double _lo(List<double> p) => p.length > 2 ? p[2] : p[1];
double _hi(List<double> p) => p.length > 3 ? p[3] : p[1];

/// Ряди за останні [hours] годин, а в кінці — значення зараз (якщо датчик на зв'язку): графік закінчується «зараз».
List<List<double>> blockUpToNow(List<List<double>> pts, num? cur, bool live, int hours) {
  final now = _nowTs(), from = now - hours * 3600;
  final out = [
    for (final p in pts)
      if (p[0] >= from - 60) p,
  ];
  if (live && cur != null && (out.isEmpty || now - out.last[0] > 60)) {
    final c = cur.toDouble();
    out.add([now, c, c, c]);
  }
  return out;
}

/// Найменше й найбільше: [(значення, час)].
((double, double), (double, double))? _extremes(List<List<double>> pts) {
  if (pts.isEmpty) return null;
  var lo = pts.first, hi = pts.first;
  for (final p in pts) {
    if (_lo(p) < _lo(lo)) lo = p;
    if (_hi(p) > _hi(hi)) hi = p;
  }
  return ((_lo(lo), lo[0]), (_hi(hi), hi[0]));
}

double _mean(List<List<double>> pts) => pts.map((p) => p[1]).reduce((a, b) => a + b) / pts.length;

/// Значення приблизно [ago] секунд тому (найближча точка, не далі ніж половина проміжку).
double? _valueAgo(List<List<double>> pts, double ago) {
  if (pts.length < 2) return null;
  final t = pts.last[0] - ago;
  List<double>? best;
  for (final p in pts) {
    if (best == null || (p[0] - t).abs() < (best[0] - t).abs()) best = p;
  }
  return best == null || (best[0] - t).abs() > ago / 2 ? null : best[1];
}

/// Куди йде тиск за 3 год (за меншого проміжку — за нього): «Падає», «Росте», «Стабільно».
(String, Color) _pressureWord(List<List<double>> pts) {
  if (pts.length < 2) return ('Стабільно', _kSub);
  final back = min(3 * 3600.0, pts.last[0] - pts.first[0]);
  final a = _valueAgo(pts, back) ?? pts.first[1];
  final d = pts.last[1] - a;
  if (d.abs() < 0.5) return ('Стабільно', _kSub);
  return d < 0 ? ('Падає', const Color(0xFF60A5FA)) : ('Росте', kWarn);
}

/// Доба за місцевим часом: найменше, середнє, найбільше — з рядів будь-якої частоти.
class _Day {
  _Day(this.day);
  final DateTime day;
  double lo = double.infinity, hi = -double.infinity, _sum = 0;
  int n = 0;
  double get mean => _sum / n;
}

List<_Day> _daysOf(List<List<double>> pts) {
  final m = <DateTime, _Day>{};
  for (final p in pts) {
    final t = _dt(p[0]);
    final d = m.putIfAbsent(DateTime(t.year, t.month, t.day), () => _Day(DateTime(t.year, t.month, t.day)));
    d.lo = min(d.lo, _lo(p));
    d.hi = max(d.hi, _hi(p));
    d._sum += p[1];
    d.n++;
  }
  return m.values.toList()..sort((a, b) => a.day.compareTo(b.day));
}

/// Стовпчики за годинами (чи по 5 / 30 хв): середнє кожного відрізка, від давніших; порожні — null.
List<double?> _slots(List<List<double>> pts, double from, double step, int n) {
  final sum = List<double>.filled(n, 0), cnt = List<int>.filled(n, 0);
  for (final p in pts) {
    final i = ((p[0] - from) / step).floor();
    if (i < 0 || i >= n) continue;
    sum[i] += p[1];
    cnt[i]++;
  }
  return [for (var i = 0; i < n; i++) cnt[i] == 0 ? null : sum[i] / cnt[i]];
}

// ───────────────────────────── Блок ─────────────────────────────

/// Один блок на сторінці датчика: заголовок (показник · за який час) і шкала, лінійка, графік, стовпчики,
/// число чи підсумки. Дотик — [onTap] (графік докладно), затиснути — [onLongPress] (змінити чи прибрати).
class BlockCard extends StatelessWidget {
  const BlockCard({super.key, required this.src, required this.block, this.onTap, this.onLongPress});
  final BlockSrc src;
  final SensorBlock block;
  final VoidCallback? onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final m = src.metric(block.key);
    return Material(
      color: kHouseCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: kHouseEdge),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [_head(m), const SizedBox(height: 6), _body(m)],
          ),
        ),
      ),
    );
  }

  Widget _head(Metric m) {
    final b = block;
    final sub = switch (b.kind) {
      'stats' => 'підсумки',
      'bars' when b.period == 'week' => '7 днів',
      'bars' when b.period == 'month' => '30 днів',
      _ => periodShort(b.period),
    };
    return Row(
      children: [
        Icon(paramIcon(b.key) == Icons.circle_outlined ? m.icon : paramIcon(b.key), size: 15, color: m.line),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            m.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: _kText),
          ),
        ),
        const SizedBox(width: 5),
        Text('· $sub', style: const TextStyle(fontSize: 12, color: _kSub)),
      ],
    );
  }

  Widget _body(Metric m) => switch (block.kind) {
    'ruler' => _RulerBody(src: src, block: block, m: m),
    'line' => _LineBody(src: src, block: block, m: m),
    'bars' => _BarsBody(src: src, block: block, m: m),
    'number' => _NumberBody(src: src, block: block, m: m),
    'stats' => _StatsBody(src: src, block: block, m: m),
    _ => _GaugeBody(src: src, block: block, m: m),
  };
}

/// Історії немає: чому, коротко.
String blockNoData(BlockRows? r) {
  final e = r?.err;
  if (e is NoServer) return 'Історія — на сервері: підключіть його в Налаштуваннях → Додаток → Підключення.';
  if (e != null) return 'Не вдалося взяти історію.';
  return 'Історії ще немає.';
}

Widget _wait(double h) => SizedBox(
  height: h,
  child: const Center(
    child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
  ),
);

Widget _note(String t, {double? h}) => SizedBox(
  height: h,
  child: Align(
    alignment: Alignment.centerLeft,
    child: Text(t, style: const TextStyle(fontSize: 12, color: _kSub, height: 1.35)),
  ),
);

Widget _line(String t) => Text(t, style: const TextStyle(fontSize: 12, color: _kBody, height: 1.4));

/// Велике число з одиницею (стискається, якщо не влазить) і слово праворуч («норма», «сухо»).
Widget _bigRow(String value, String unit, Color vc, (String, Color)? word, double size) => Row(
  crossAxisAlignment: CrossAxisAlignment.center,
  children: [
    Expanded(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: value,
                style: TextStyle(fontSize: size, fontWeight: FontWeight.w500, height: 1.1, color: vc),
              ),
              if (unit.isNotEmpty)
                TextSpan(
                  text: ' $unit',
                  style: const TextStyle(fontSize: 12.5, color: _kSub),
                ),
            ],
          ),
        ),
      ),
    ),
    if (word != null && word.$1.isNotEmpty) ...[
      const SizedBox(width: 6),
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 96),
        child: Text(
          word.$1,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500, color: word.$2),
        ),
      ),
    ],
  ],
);

// ── Шкала, як на екрані станції

class _GaugeBody extends StatelessWidget {
  const _GaugeBody({required this.src, required this.block, required this.m});
  final BlockSrc src;
  final SensorBlock block;
  final Metric m;

  @override
  Widget build(BuildContext context) {
    final k = block.key, cur = src.now(k);
    final r = BlockData.get(src, k, block.period);
    final pts = blockUpToNow(r?.pts ?? const [], cur, src.live, block.hours);
    final long = _extremes(pts);
    // за годину: з тих самих рядів, а для тижня й місяця — окремо
    var hour = block.hours <= 24
        ? [
            for (final p in pts)
              if (p[0] >= _nowTs() - 3600) p,
          ]
        : blockUpToNow(BlockData.get(src, k, '1h')?.pts ?? const [], cur, src.live, 1);
    final sp = src.isStation ? src.st.sparks[k] : null;
    if (hour.isEmpty && sp != null && sp.isNotEmpty) {
      hour = [
        for (final v in sp.sublist(max(0, sp.length - 6))) [0, v, v, v],
      ];
    }
    final short = _extremes(hour);
    final ranges = <(double, double, int)>[
      if (long != null) (long.$1.$1, long.$2.$1, block.hours),
      if (short != null) (short.$1.$1, short.$2.$1, 1),
    ];
    // клімат: шкала навколо даних (не вужча за 6° чи 8 гПа), вологість — 0…100
    final base = metricByKey(k) ?? m;
    (double, double)? fixed;
    if (m.zones == null) {
      final vs = [?cur?.toDouble(), for (final x in ranges) ...[x.$1, x.$2]];
      if (k == 'humidity') {
        fixed = (0, 100);
      } else if (vs.isNotEmpty) {
        final mn = vs.reduce(min), mx = vs.reduce(max);
        final minspan = switch (k) {
          'pressure' => 8.0,
          'temperature' || 'feels' || 'dewpoint' => 6.0,
          _ => max(mx.abs() * 0.2, 1.0),
        };
        final span = max(mx - mn, minspan), pad = span * 0.3, mid = (mn + mx) / 2;
        fixed = (mid - span / 2 - pad, mid + span / 2 + pad);
      }
    }
    // слово під числом: у повітря — зона, у клімату — «комфорт», «сухо», у тиску — куди йде
    String? label;
    Color? lc;
    if (k == 'pressure') {
      (label, lc) = _pressureWord(pts);
    } else if (m.zones == null || k == 'iaq') {
      final w = blockWord(m, cur);
      if (w != null && w.$1.isNotEmpty) (label, lc) = (_cap(w.$1), w.$2);
    }
    final g = SizedBox(
      height: 128,
      child: ArcGauge(
        m: base,
        value: cur,
        style: GaugeStyle.scan,
        ranges: ranges,
        fixed: fixed,
        bandLabel: label,
        labelColor: lc,
      ),
    );
    if (!block.wide) return g;
    Widget leg(Widget mark, String t) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(width: 20, child: Center(child: mark)),
          const SizedBox(width: 6),
          Expanded(child: _line(t)),
        ],
      ),
    );
    Widget bar(Color c) => Container(
      width: 14,
      height: 4,
      decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2)),
    );
    return Row(
      children: [
        SizedBox(width: 148, child: g),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (long != null) leg(bar(kRangeLong), '${_cap(periodLong(block.period))}: ${bv(m, long.$1.$1)} – ${bv(m, long.$2.$1)}'),
              if (short != null) leg(bar(kRangeShort), 'За годину: ${bv(m, short.$1.$1)} – ${bv(m, short.$2.$1)}'),
              if (cur != null)
                leg(
                  Container(
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(color: kNowDot, shape: BoxShape.circle),
                  ),
                  'Зараз ${bv(m, cur)}',
                ),
              if (long == null && r != null) _note(blockNoData(r)),
            ],
          ),
        ),
      ],
    );
  }
}

// ── Лінійка норми

class _RulerBody extends StatelessWidget {
  const _RulerBody({required this.src, required this.block, required this.m});
  final BlockSrc src;
  final SensorBlock block;
  final Metric m;

  @override
  Widget build(BuildContext context) {
    final k = block.key, cur = src.now(k);
    final r = BlockData.get(src, k, block.period);
    final pts = blockUpToNow(r?.pts ?? const [], cur, src.live, block.hours);
    final ex = _extremes(pts);
    final vals = [?cur?.toDouble(), if (ex != null) ...[ex.$1.$1, ex.$2.$1]];
    final bands = blockBands(m);
    // межі лінійки: вологість 0…100, повітря — від початку шкали до «погано» з запасом, решта — навколо даних
    double lo, hi;
    if (k == 'humidity') {
      (lo, hi) = (0, 100);
    } else if (m.zones != null) {
      final z = m.zones!;
      lo = m.scale?.first ?? 0;
      hi = max(z[min(2, z.length - 1)] * 1.1, vals.isEmpty ? 0 : vals.reduce(max) * 1.1);
    } else if (vals.isNotEmpty) {
      final mn = vals.reduce(min), mx = vals.reduce(max);
      final sp = max(mx - mn, k == 'pressure' ? 8.0 : 6.0), mid = (mn + mx) / 2;
      (lo, hi) = (mid - sp * 0.9, mid + sp * 0.9);
    } else {
      (lo, hi) = (0, 1);
    }
    final w = blockWord(m, cur);
    final vc = cur == null ? _kText : (w?.$2 ?? _kText);
    // норма словами: «норма 30–60%», «комфорт 19–25°», «норма до 800 ppm»
    String norm = '';
    final ok = bands.where((b) => b.$3 == 0).firstOrNull;
    if (ok != null) {
      final word = k == 'temperature' && !src.outdoor ? 'комфорт' : 'норма';
      norm = ok.$1 <= -1e8 ? '$word до ${bv(m, ok.$2)}' : '$word ${m.fmt(ok.$1)}–${bv(m, ok.$2)}';
    }
    final range = ex == null ? '' : 'синя смужка — ${periodLong(block.period)}: ${bv(m, ex.$1.$1)} – ${bv(m, ex.$2.$1)}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _bigRow(cur == null ? '—' : bv(m, cur, unit: false), bu(m), vc, w, 26),
        const SizedBox(height: 4),
        SizedBox(
          height: 46,
          child: CustomPaint(
            painter: _RulerPainter(
              bands: bands,
              lo: lo,
              hi: hi,
              m: m,
              cur: cur?.toDouble(),
              range: ex == null ? null : (ex.$1.$1, ex.$2.$1),
            ),
          ),
        ),
        if (norm.isNotEmpty || range.isNotEmpty) _line([norm, range].where((s) => s.isNotEmpty).join(' · ')),
        if (ex == null && r != null && cur == null) _note(blockNoData(r)),
      ],
    );
  }
}

class _RulerPainter extends CustomPainter {
  _RulerPainter({
    required this.bands,
    required this.lo,
    required this.hi,
    required this.m,
    required this.cur,
    required this.range,
  });
  final List<Band> bands;
  final double lo, hi;
  final Metric m;
  final double? cur;
  final (double, double)? range;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    double x(double v) => ((v - lo) / (hi - lo == 0 ? 1 : hi - lo)).clamp(0.0, 1.0) * w;
    final labels = <double>[];
    if (bands.isEmpty) {
      canvas.drawRect(Rect.fromLTRB(0, 4, w, 16), Paint()..color = const Color(0xFF38BDF8).withValues(alpha: 0.45));
      labels.addAll([lo + (hi - lo) * 0.25, lo + (hi - lo) * 0.75]);
    } else {
      for (final (a, b, l) in bands) {
        final x0 = x(max(a, lo)), x1 = x(min(b, hi));
        if (x1 - x0 < 0.5) continue;
        canvas.drawRect(Rect.fromLTRB(x0, 4, x1, 16), Paint()..color = bandColor(l).withValues(alpha: 0.6));
        if (b > lo && b < hi) labels.add(b);
      }
    }
    final rg = range;
    if (rg != null) {
      final a = x(rg.$1), b = max(x(rg.$2), a + 2);
      canvas.drawRect(Rect.fromLTRB(a, 21, b, 26), Paint()..color = kRangeLong);
    }
    final c = cur;
    if (c != null) {
      final cx = x(c);
      canvas.drawRect(Rect.fromLTRB(cx - 2.5, 0, cx + 2.5, 30), Paint()..color = const Color(0xFF0B1220));
      canvas.drawRect(Rect.fromLTRB(cx - 1.5, 0, cx + 1.5, 30), Paint()..color = Colors.white);
    }
    final tp = TextPainter(textDirection: TextDirection.ltr);
    for (final v in labels) {
      final digits = (v - v.roundToDouble()).abs() < 1e-6 ? 0 : 1;
      final t = v.toStringAsFixed(digits);
      tp.text = TextSpan(
        text: m.unit == '%' ? '$t%' : (m.unit == '°C' ? '$t°' : t),
        style: const TextStyle(fontSize: 10.5, color: _kSub),
      );
      tp.layout();
      final px = (x(v) - tp.width / 2).clamp(0.0, max(0.0, w - tp.width)).toDouble();
      tp.paint(canvas, Offset(px, 32));
    }
  }

  @override
  bool shouldRepaint(_RulerPainter o) => o.cur != cur || o.range != range || o.lo != lo || o.hi != hi || o.m != m;
}

// ── Графік

class _LineBody extends StatelessWidget {
  const _LineBody({required this.src, required this.block, required this.m});
  final BlockSrc src;
  final SensorBlock block;
  final Metric m;

  @override
  Widget build(BuildContext context) {
    final k = block.key, cur = src.now(k);
    final r = BlockData.get(src, k, block.period);
    final h = block.wide ? 112.0 : 84.0;
    if (r == null) return _wait(h + 40);
    final pts = blockUpToNow(r.pts, cur, src.live, block.hours);
    if (pts.length < 2) return _note(blockNoData(r), h: h + 20);
    final cid = block.cmp;
    final cs = cid == null || cid == src.id ? null : BlockSrc(src.st, cid);
    final cmp = cs == null ? null : blockUpToNow(BlockData.get(cs, k, block.period)?.pts ?? const [], cs.now(k), cs.live, block.hours);
    final ex = _extremes(pts)!;
    final ok = blockBands(m).where((b) => b.$3 == 0).firstOrNull;
    final word = k == 'temperature' && !src.outdoor ? 'комфорт' : 'норма';
    final cc = cs?.now(k);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: h,
          child: CustomPaint(
            painter: _LinePainter(
              pts: pts,
              cmp: cmp != null && cmp.length > 1 ? cmp : null,
              m: m,
              hours: block.hours,
              band: ok == null ? null : (ok.$1, ok.$2, word),
            ),
          ),
        ),
        const SizedBox(height: 3),
        _xAxis(block.period, wide: block.wide),
        if (cs != null) ...[
          const SizedBox(height: 4),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              _legend(m.line, false, '${src.name}${cur == null ? '' : ' ${bv(m, cur)}'}'),
              _legend(const Color(0xFFA9B6CA), true, '${cs.name}${cc == null ? '' : ' ${bv(m, cc)}'}'),
            ],
          ),
        ],
        const SizedBox(height: 4),
        _line(
          '↓ ${bv(m, ex.$1.$1)} ${_when(ex.$1.$2, block.period)} · ↑ ${bv(m, ex.$2.$1)} ${_when(ex.$2.$2, block.period)}'
          ' · ⌀ ${bv(m, _mean(pts))}',
        ),
      ],
    );
  }
}

Widget _legend(Color c, bool dashed, String t) => Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    SizedBox(
      width: 14,
      height: 3,
      child: dashed
          ? Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [for (var i = 0; i < 3; i++) Container(width: 3, height: 2, color: c)],
            )
          : DecoratedBox(
              decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2)),
            ),
    ),
    const SizedBox(width: 6),
    Text(t, style: const TextStyle(fontSize: 12, color: _kBody)),
  ],
);

/// Підписи часу під графіком і стовпчиками: години (праворуч «зараз»), за тиждень — дні тижня, за місяць — дати.
/// Вузький блок — три підписи замість п'яти; малюються, тож не переповнюють рядок.
Widget _xAxis(String period, {bool wide = true}) {
  final now = DateTime.now();
  final h = periodHours(period);
  final n = wide ? 5 : 3;
  List<String> l;
  if (period == 'week') {
    l = [for (var i = 6; i >= 0; i--) _wd[DateTime(now.year, now.month, now.day - i).weekday - 1]];
  } else if (period == 'month') {
    l = [
      for (var i = n - 1; i >= 0; i--)
        if (i == 0)
          'сьогодні'
        else
          () {
            final d = DateTime(now.year, now.month, now.day - (i * 29 / (n - 1)).round());
            return '${d.day}.${_two(d.month)}';
          }(),
    ];
  } else {
    l = [
      for (var i = n - 1; i >= 0; i--)
        if (i == 0)
          'зараз'
        else
          () {
            final t = now.subtract(Duration(minutes: (h * 60 * i / (n - 1)).round()));
            return '${_two(t.hour)}:${_two(t.minute)}';
          }(),
    ];
  }
  return SizedBox(
    height: 15,
    child: CustomPaint(painter: _AxisPainter(l, around: period == 'week')),
  );
}

class _AxisPainter extends CustomPainter {
  _AxisPainter(this.labels, {this.around = false});
  final List<String> labels;

  /// Підпис посередині свого дня (тиждень), інакше — від краю до краю.
  final bool around;

  @override
  void paint(Canvas canvas, Size size) {
    final n = labels.length;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    for (var i = 0; i < n; i++) {
      tp.text = TextSpan(text: labels[i], style: const TextStyle(fontSize: 11, color: _kSub));
      tp.layout();
      final double x;
      if (around) {
        x = size.width * (i + 0.5) / n - tp.width / 2;
      } else if (i == 0) {
        x = 0;
      } else if (i == n - 1) {
        x = size.width - tp.width;
      } else {
        x = size.width * i / (n - 1) - tp.width / 2;
      }
      tp.paint(canvas, Offset(x, 0));
    }
  }

  @override
  bool shouldRepaint(_AxisPainter o) => o.labels.join() != labels.join() || o.around != around;
}

class _LinePainter extends CustomPainter {
  _LinePainter({required this.pts, required this.cmp, required this.m, required this.hours, required this.band});
  final List<List<double>> pts;
  final List<List<double>>? cmp;
  final Metric m;
  final int hours;
  final (double, double, String)? band;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final t1 = _nowTs(), t0 = t1 - hours * 3600;
    final all = [...pts, ...?cmp];
    var lo = all.map((p) => p[1]).reduce(min), hi = all.map((p) => p[1]).reduce(max);
    final pad = max((hi - lo) * 0.12, m.digits == 0 ? 1.0 : 0.2);
    lo -= pad;
    hi += pad;
    double x(double t) => ((t - t0) / (t1 - t0)).clamp(0.0, 1.0) * w;
    double y(double v) => 6 + (h - 12) * (1 - (v - lo) / (hi - lo));

    // норма — блідо-зеленим і підписом праворуч
    final b = band;
    if (b != null) {
      final ya = y(min(max(b.$2, lo), hi)), yb = y(min(max(b.$1, lo), hi));
      if (yb - ya > 0.5) {
        canvas.drawRect(Rect.fromLTRB(0, ya, w, yb), Paint()..color = kGood.withValues(alpha: 0.09));
        if (yb - ya > 16) {
          final tp = TextPainter(
            text: TextSpan(text: b.$3, style: const TextStyle(fontSize: 10, color: Color(0xFF6EE7B7))),
            textDirection: TextDirection.ltr,
          )..layout();
          final r = RRect.fromRectAndRadius(
            Rect.fromLTWH(w - tp.width - 12, ya + 2, tp.width + 8, tp.height),
            const Radius.circular(4),
          );
          canvas.drawRRect(r, Paint()..color = kHouseCard);
          tp.paint(canvas, Offset(w - tp.width - 8, ya + 2));
        }
      }
    }
    final grid = Paint()
      ..color = const Color(0xFF22304A)
      ..strokeWidth = 1;
    for (final gy in [6.0, h / 2, h - 6]) {
      canvas.drawLine(Offset(0, gy), Offset(w, gy), grid);
    }

    // розрив, де даних немає довше, ніж утричі звичайний крок
    Path path(List<List<double>> s) {
      final p = Path();
      final step = (s.last[0] - s.first[0]) / max(1, s.length - 1);
      for (var i = 0; i < s.length; i++) {
        final o = Offset(x(s[i][0]), y(s[i][1]));
        if (i == 0 || s[i][0] - s[i - 1][0] > max(step * 3, 900)) {
          p.moveTo(o.dx, o.dy);
        } else {
          p.lineTo(o.dx, o.dy);
        }
      }
      return p;
    }

    final c = cmp;
    final main = path(pts);
    if (c == null) {
      final fill = Path.from(main)
        ..lineTo(x(pts.last[0]), h)
        ..lineTo(x(pts.first[0]), h)
        ..close();
      canvas.drawPath(fill, Paint()..color = m.line.withValues(alpha: 0.11));
    } else {
      final dash = Paint()
        ..color = const Color(0xFFA9B6CA)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6;
      for (final metric in path(c).computeMetrics()) {
        for (var d = 0.0; d < metric.length; d += 7) {
          canvas.drawPath(metric.extractPath(d, min(d + 4, metric.length)), dash);
        }
      }
    }
    canvas.drawPath(
      main,
      Paint()
        ..color = m.line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );

    // найбільше й найменше на осі — ліворуч угорі й унизу
    final tp = TextPainter(textDirection: TextDirection.ltr);
    void label(String t, double top) {
      tp.text = TextSpan(text: t, style: const TextStyle(fontSize: 10, color: _kSub));
      tp.layout();
      tp.paint(canvas, Offset(3, top));
    }

    label(bv(m, hi - pad), 0);
    tp.text = TextSpan(text: bv(m, lo + pad), style: const TextStyle(fontSize: 10));
    tp.layout();
    label(bv(m, lo + pad), h - tp.height);
  }

  @override
  bool shouldRepaint(_LinePainter o) => o.pts != pts || o.cmp != cmp || o.m != m || o.hours != hours;
}

// ── Стовпчики

class _BarsBody extends StatelessWidget {
  const _BarsBody({required this.src, required this.block, required this.m});
  final BlockSrc src;
  final SensorBlock block;
  final Metric m;

  @override
  Widget build(BuildContext context) {
    final k = block.key, cur = src.now(k), p = block.period;
    final r = BlockData.get(src, k, p);
    final h = block.wide ? 92.0 : 72.0;
    if (r == null) return _wait(h + 36);
    final pts = blockUpToNow(r.pts, cur, src.live, block.hours);
    if (pts.isEmpty) return _note(blockNoData(r), h: h + 20);
    final bars = <_Bar>[];
    String stats;
    if (p == 'week' || p == 'month') {
      final n = p == 'week' ? 7 : 30;
      final now = DateTime.now();
      final first = DateTime(now.year, now.month, now.day - (n - 1));
      final days = {for (final d in _daysOf(pts)) d.day: d};
      for (var i = 0; i < n; i++) {
        final d = days[DateTime(first.year, first.month, first.day + i)];
        bars.add(
          d == null
              ? const _Bar.empty()
              : _Bar(d.lo, d.hi, mean: d.mean, color: i == n - 1 ? kAccent : const Color(0xFF41557A), alpha: i == n - 1 ? 0.75 : 1),
        );
      }
      final full = [
        for (final b in bars.take(n - 1))
          if (b.mean != null) b.mean!,
      ];
      stats =
          'стовпчик — від мін до макс за день, риска — середнє'
          '${full.isEmpty ? '' : ' · ⌀ ${p == 'week' ? 'тижня' : 'місяця'} ${bv(m, full.reduce((a, b) => a + b) / full.length)}'}';
    } else {
      // за добу — погодинно, за 6 год — по 30 хв, за годину — по 5 хв; останній стовпчик — зараз
      final n = p == 'day' ? 24 : 12;
      final step = block.hours * 3600 / n;
      final from = _nowTs() - block.hours * 3600;
      final s = _slots(pts, from, step, n);
      final bands = blockBands(m);
      for (var i = 0; i < n; i++) {
        final v = s[i];
        if (v == null) {
          bars.add(const _Bar.empty());
          continue;
        }
        final b = _bandAt(bands, v);
        bars.add(_Bar(null, v, color: b == null ? m.line : bandColor(b.$3), alpha: i == n - 1 ? 1 : 0.62));
      }
      final ex = _extremes(pts)!;
      stats =
          '↑ ${bv(m, ex.$2.$1)} ${_when(ex.$2.$2, p)} · ↓ ${bv(m, ex.$1.$1)} · ⌀ ${bv(m, _mean(pts))}'
          ' · останній стовпчик — зараз';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: h,
          child: CustomPaint(painter: _BarsPainter(bars, m)),
        ),
        const SizedBox(height: 3),
        _xAxis(p, wide: block.wide),
        const SizedBox(height: 4),
        _line(stats),
      ],
    );
  }
}

/// Стовпчик: від [lo] до [hi] (lo == null — від низу), риска [mean]; порожній — даних немає.
class _Bar {
  const _Bar(this.lo, this.hi, {this.mean, required this.color, this.alpha = 1});
  const _Bar.empty() : lo = null, hi = null, mean = null, color = Colors.transparent, alpha = 0;
  final double? lo, hi, mean;
  final Color color;
  final double alpha;
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.bars, this.m);
  final List<_Bar> bars;
  final Metric m;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final vals = [
      for (final b in bars) ...[?b.lo, ?b.hi],
    ];
    if (vals.isEmpty) return;
    var lo = vals.reduce(min), hi = vals.reduce(max);
    final daily = bars.any((b) => b.lo != null);
    double base;
    if (daily) {
      final pad = max((hi - lo) * 0.1, m.digits == 0 ? 1.0 : 0.2);
      base = lo - pad;
      hi += pad;
    } else if (m.zones != null) {
      // повітря: від початку шкали, щоб висота читалась як «скільки»; угорі — хоч трохи понад норму
      base = min(m.scale?.first ?? 0, lo);
      hi = max(hi, m.zones!.first * 1.05);
      if (base >= lo) base = lo - (hi - lo) * 0.1;
    } else {
      final sp = max(hi - lo, m.digits == 0 ? 2.0 : 0.6);
      base = lo - sp * 0.6;
    }
    double y(double v) => (h - 1) - (h - 6) * ((v - base) / (hi - base == 0 ? 1 : hi - base)).clamp(0.03, 1.0);
    canvas.drawLine(Offset(0, h - 0.5), Offset(w, h - 0.5), Paint()..color = kHouseEdge);
    final n = bars.length, cw = w / n, bw = cw * (daily ? (n > 10 ? 0.6 : 0.42) : 0.68);
    for (var i = 0; i < n; i++) {
      final b = bars[i];
      final top = b.hi;
      if (top == null) continue;
      final x0 = i * cw + (cw - bw) / 2;
      final bottom = b.lo == null ? h - 1 : y(b.lo!);
      final rect = Rect.fromLTRB(x0, y(top), x0 + bw, max(bottom, y(top) + 2));
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(2)),
        Paint()..color = b.color.withValues(alpha: b.alpha),
      );
      final mean = b.mean;
      if (mean != null) {
        canvas.drawRect(
          Rect.fromLTRB(x0 - 1, y(mean) - 1.2, x0 + bw + 1, y(mean) + 1.2),
          Paint()..color = Colors.white.withValues(alpha: 0.95),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_BarsPainter o) => true;
}

// ── Велике число

class _NumberBody extends StatelessWidget {
  const _NumberBody({required this.src, required this.block, required this.m});
  final BlockSrc src;
  final SensorBlock block;
  final Metric m;

  @override
  Widget build(BuildContext context) {
    final k = block.key, cur = src.now(k), p = block.period;
    final r = BlockData.get(src, k, p);
    final pts = blockUpToNow(r?.pts ?? const [], cur, src.live, block.hours);
    final ex = _extremes(pts);
    final w = m.zones != null ? blockWord(m, cur) : null;
    final vc = blockValueColor(m, cur);
    // куди йде: за годину (тиск — за 3 год), але не довше, ніж показаний проміжок
    String trend = '';
    IconData ti = Icons.trending_flat;
    Color tc = _kSub;
    if (pts.length > 1) {
      final win = min(k == 'pressure' ? 3 * 3600.0 : 3600.0, pts.last[0] - pts.first[0]);
      final ago = _valueAgo(pts, win);
      if (ago != null) {
        final d = pts.last[1] - ago;
        final double eps = k == 'pressure' ? 0.3 : (m.digits > 0 ? 0.15 : max(1.0, pts.last[1].abs() * 0.02));
        final span = win >= 3 * 3600 - 1 ? 'за 3 год' : (win >= 3500 ? 'за годину' : 'за ${(win / 60).round()} хв');
        if (d.abs() < eps) {
          trend = 'стабільно $span';
        } else {
          ti = d < 0 ? Icons.trending_down : Icons.trending_up;
          tc = _kBody;
          final dd = (k == 'pressure' ? d.abs().toStringAsFixed(1) : m.fmt(d.abs()));
          final u = m.unit == '°C' ? '°' : (m.unit == '%' ? '%' : (m.unit.isEmpty ? '' : ' ${m.unit}'));
          trend = '${d < 0 ? '↓' : '↑'} $dd$u $span${k == 'pressure' && d < -0.5 ? ' · падає' : ''}';
        }
      }
    }
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _bigRow(cur == null ? '—' : bv(m, cur, unit: false), bu(m), vc, w, 34),
        const SizedBox(height: 4),
        if (ex != null)
          Wrap(
            spacing: 10,
            runSpacing: 2,
            children: [
              _line('↑ ${bv(m, ex.$2.$1)} ${_when(ex.$2.$2, p)}'),
              _line('↓ ${bv(m, ex.$1.$1)} ${_when(ex.$1.$2, p)}'),
              _line('⌀ ${bv(m, _mean(pts))} ${periodLong(p)}'),
            ],
          )
        else if (r != null)
          _note(blockNoData(r)),
        if (trend.isNotEmpty) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(ti, size: 16, color: tc),
              const SizedBox(width: 6),
              Flexible(
                child: Text(trend, style: TextStyle(fontSize: 12.5, color: tc)),
              ),
            ],
          ),
        ],
      ],
    );
    if (!block.wide || pts.length < 2) return info;
    return Row(
      children: [
        Expanded(child: info),
        const SizedBox(width: 12),
        SizedBox(
          width: 124,
          height: 60,
          child: CustomPaint(painter: _SparkPainter(pts, m.line)),
        ),
      ],
    );
  }
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.pts, this.color);
  final List<List<double>> pts;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final lo = pts.map((p) => p[1]).reduce(min), hi = pts.map((p) => p[1]).reduce(max);
    final t0 = pts.first[0], t1 = pts.last[0];
    Offset at(List<double> p) => Offset(
      4 + (size.width - 8) * ((p[0] - t0) / (t1 - t0 == 0 ? 1 : t1 - t0)),
      6 + (size.height - 12) * (1 - (p[1] - lo) / (hi - lo == 0 ? 1 : hi - lo)),
    );
    final path = Path()..moveTo(at(pts.first).dx, at(pts.first).dy);
    for (final p in pts.skip(1)) {
      path.lineTo(at(p).dx, at(p).dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    canvas.drawCircle(at(pts.last), 3.2, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_SparkPainter o) => o.pts != pts || o.color != color;
}

// ── Підсумки

class _StatsBody extends StatelessWidget {
  const _StatsBody({required this.src, required this.block, required this.m});
  final BlockSrc src;
  final SensorBlock block;
  final Metric m;

  @override
  Widget build(BuildContext context) {
    final k = block.key;
    final fine = BlockData.get(src, k, 'd2'), hourly = BlockData.get(src, k, 'h31');
    if (fine == null && hourly == null) return _wait(block.wide ? 120 : 64);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day), yest = DateTime(now.year, now.month, now.day - 1);
    final f = fine?.pts ?? const <List<double>>[];
    final sT = TagStats.summarize(f, from: today), sY = TagStats.summarize(f, from: yest, to: today);
    String hm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
    String dm(DateTime t) => '${t.day}.${_two(t.month)}';
    final rows = <(String, String)>[
      if (sT != null)
        ('Сьогодні', '↓ ${bv(m, sT.min)} о ${hm(sT.minAt)} · ↑ ${bv(m, sT.max)} о ${hm(sT.maxAt)} · ⌀ ${bv(m, sT.mean)}'),
      if (sY != null) ('Учора', '↓ ${bv(m, sY.min)} · ↑ ${bv(m, sY.max)} · ⌀ ${bv(m, sY.mean)}'),
    ];
    if (block.wide) {
      final days = TagStats.daysOf(hourly?.pts ?? const []);
      final per = TagStats.periods(days, now);
      final fullDays = days.where((d) => d.full && d.day.isBefore(today)).length;
      final warm = k == 'temperature' || k == 'feels' || k == 'dewpoint';
      if (per.week != null) {
        var t = 'середня ${bv(m, per.week!)}';
        final pw = per.prevWeek;
        if (pw != null) {
          final d = per.week! - pw;
          if (d.abs() < (warm ? 0.3 : 1)) {
            t += ' · так само, як тиждень тому';
          } else {
            final more = warm ? (d > 0 ? 'тепліше' : 'холодніше') : (d > 0 ? 'більше' : 'менше');
            t += ' · на ${bv(m, d.abs())} $more, ніж тиждень тому';
          }
        }
        rows.add(('Тиждень', t));
      } else if (hourly != null) {
        rows.add(('Тиждень', 'з\'явиться, коли збереться 4 повні доби (зараз $fullDays)'));
      }
      if (per.month != null) {
        rows.add((
          'Місяць',
          [
            'середня ${bv(m, per.month!)}',
            if (per.monthMin != null) '↓ ${bv(m, per.monthMin!.min)} (${dm(per.monthMin!.day)})',
            if (per.monthMax != null) '↑ ${bv(m, per.monthMax!.max)} (${dm(per.monthMax!.day)})',
          ].join(' · '),
        ));
      } else if (per.week != null) {
        rows.add(('Місяць', 'з\'явиться з 10 повних діб (зараз $fullDays)'));
      }
    }
    if (rows.isEmpty) return _note(blockNoData(fine ?? hourly), h: block.wide ? 60 : 48);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, (a, b)) in rows.indexed)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: i == 0 ? Colors.transparent : const Color(0xFF22304A))),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 66,
                  child: Text(a, style: const TextStyle(fontSize: 12.5, color: _kSub, height: 1.4)),
                ),
                Expanded(
                  child: Text(b, style: const TextStyle(fontSize: 12.5, color: _kBody, height: 1.4)),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
