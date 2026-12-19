import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/tag_stats.dart';
import '../services/tag_store.dart';
import 'common.dart';
import 'tags_pages.dart' show tagMetric;

const _kDayColor = Color(0xFFFB923C), _kNightColor = Color(0xFF60A5FA), _kBarColor = Color(0xFF94A3B8);
const _climate = {'temperature', 'feels', 'humidity', 'dewpoint'};

String _two(int v) => v.toString().padLeft(2, '0');
String _hm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
String _dm(DateTime t) => '${t.day}.${_two(t.month)}';
const _wd = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'нд'];

/// Підсумки мітки, як їх рахують метеорологи: сьогодні й учора (мін і макс з часом, середньодобова, день 9–21 і
/// ніч 21–9), тиждень (середня, порівняння з попереднім) і місяць (середня, крайні дні, тренд) — і графік по днях.
/// Дані — погодинні з сервера; тиждень і місяць з'являються, коли збереться досить повних діб.
class TagTrends extends StatefulWidget {
  const TagTrends({super.key, required this.view, required this.paramKey});
  final TagView view;
  final String paramKey;

  @override
  State<TagTrends> createState() => _TagTrendsState();
}

class _TagTrendsState extends State<TagTrends> {
  List<DayStat>? _days;
  List<List<double>> _fine = const [];
  String? _err, _for;
  bool _loading = true;
  int _span = 7;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(TagTrends old) {
    super.didUpdateWidget(old);
    if (old.paramKey != widget.paramKey || old.view.mac != widget.view.mac) _load();
  }

  Future<void> _load() async {
    final id = '${widget.view.mac}|${widget.paramKey}';
    _for = id;
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final now = DateTime.now();
      // погодинно за 31 добу, рівно по годинах; учора й сьогодні — по 10 хв (точніший час мінімуму й максимуму)
      final to = DateTime(now.year, now.month, now.day, now.hour + 1);
      final from = DateTime(to.year, to.month, to.day - 31, to.hour);
      final hourly = await TagStats.rows(widget.view, widget.paramKey, from, to, to.difference(from).inHours);
      final y0 = DateTime(now.year, now.month, now.day - 1);
      final fine = await TagStats.rows(
        widget.view,
        widget.paramKey,
        y0,
        now,
        max(1, now.difference(y0).inMinutes ~/ 10),
      );
      if (!mounted || _for != id) return;
      setState(() {
        _days = TagStats.daysOf(hourly);
        _fine = fine;
      });
    } catch (e) {
      if (!mounted || _for != id) return;
      setState(() {
        _days = null;
        _err = e is NoServer
            ? 'Підсумки рахуються з історії на сервері — підключіть його: Налаштування → Додаток → Підключення.'
            : 'Не вдалося взяти історію: ${'$e'.replaceFirst('Exception: ', '')}';
      });
    }
    if (mounted && _for == id) setState(() => _loading = false);
  }

  String _f(num x) => fmtParam(widget.paramKey, x);

  /// Порівняння з тижнем тому: «на 1.4° тепліше, ніж тиждень тому», «на 3% більше…»; майже без різниці —
  /// «так само, як тиждень тому».
  String _delta(double d) {
    final k = widget.paramKey;
    final warm = k == 'temperature' || k == 'feels' || k == 'dewpoint';
    if (d.abs() < (warm ? 0.3 : 1)) return 'так само, як тиждень тому';
    final up = d > 0;
    return 'на ${_f(d.abs())} ${warm ? (up ? 'тепліше' : 'холодніше') : (up ? 'більше' : 'менше')}, ніж тиждень тому';
  }

  /// Тренд за тиждень словами: «теплішає ~0.8° за тиждень».
  String _trend(double perDay) {
    final k = widget.paramKey;
    final w = perDay * 7;
    final warm = k == 'temperature' || k == 'feels' || k == 'dewpoint';
    if (w.abs() < (warm ? 0.3 : 1)) return 'без помітного тренду';
    final word = warm ? (w > 0 ? 'теплішає' : 'холоднішає') : (w > 0 ? 'зростає' : 'спадає');
    return '$word ~${_f(w.abs())} за тиждень';
  }

  @override
  Widget build(BuildContext context) {
    final days = _days;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: _loading && days == null
            ? const SizedBox(height: 80, child: Center(child: CircularProgressIndicator()))
            : (_err != null
                  ? Text(_err!, style: const TextStyle(color: kMuted))
                  : (days == null || days.isEmpty
                        ? const Text(
                            'Історії ще немає — підсумки з\'являться, щойно на сервері зберуться дані мітки.',
                            style: TextStyle(color: kMuted),
                          )
                        : _body(days))),
      ),
    );
  }

  Widget _row(String label, String text, {Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 72,
          child: Text(label, style: const TextStyle(color: kMuted, fontSize: 13)),
        ),
        Expanded(
          child: Text(text, style: TextStyle(fontSize: 13, color: color)),
        ),
      ],
    ),
  );

  Widget _body(List<DayStat> days) {
    final k = widget.paramKey;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day), yest = DateTime(now.year, now.month, now.day - 1);
    final climate = _climate.contains(k);
    DayStat? dayOf(DateTime d) => days.where((x) => x.day == d).firstOrNull;
    final dT = dayOf(today), dY = dayOf(yest);
    final sT = TagStats.summarize(_fine, from: today), sY = TagStats.summarize(_fine, from: yest, to: today);
    final p = TagStats.periods(days, now);
    final full = days.where((d) => d.full && d.day.isBefore(today)).length;
    String minMax(Summary s) => '↓ ${_f(s.min)} о ${_hm(s.minAt)}   ↑ ${_f(s.max)} о ${_hm(s.maxAt)}';
    final shown = [
      for (final d in days)
        if (!d.day.isBefore(DateTime(now.year, now.month, now.day - (_span - 1)))) d,
    ];
    final metric = tagMetric(k, outdoor: widget.view.kind == 'outdoor');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (sT != null)
          _row(
            'Сьогодні',
            [
              minMax(sT),
              'середнє ${_f(sT.mean)}',
              if (climate && dT?.nightMean != null) 'вночі ${_f(dT!.nightMean!)}',
            ].join(' · '),
          ),
        if (sY != null)
          _row(
            'Учора',
            [
              minMax(sY),
              // середньодобова — з погодинних, коли доба повна
              '${dY != null && dY.full ? 'середньодобова' : 'середнє'} ${_f(dY != null && dY.full ? dY.mean : sY.mean)}',
              if (climate && dY?.dayMean != null) 'вдень ${_f(dY!.dayMean!)}',
              if (climate && dY?.nightMean != null) 'вночі ${_f(dY!.nightMean!)}',
            ].join(' · '),
          ),
        if (p.week != null)
          _row(
            'Тиждень',
            ['середня ${_f(p.week!)}', if (p.prevWeek != null) _delta(p.week! - p.prevWeek!)].join(' · '),
          ),
        if (p.month != null)
          _row(
            'Місяць',
            [
              'середня ${_f(p.month!)}',
              if (p.monthMin != null) '↓ ${_f(p.monthMin!.min)} (${_dm(p.monthMin!.day)})',
              if (p.monthMax != null) '↑ ${_f(p.monthMax!.max)} (${_dm(p.monthMax!.day)})',
              if (p.slope != null) _trend(p.slope!),
            ].join(' · '),
          ),
        if (p.month == null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              p.week == null
                  ? 'Тиждень і місяць з\'являться, коли збереться хоча б 4 повні доби даних (зараз $full).'
                  : 'Місяць і тренд — з 10 повних діб (зараз $full).',
              style: const TextStyle(color: kMuted, fontSize: 12),
            ),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            const Text('По днях', style: TextStyle(color: kMuted, fontSize: 12)),
            const Spacer(),
            SegmentedButton<int>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(value: 7, label: Text('7 днів')),
                ButtonSegment(value: 30, label: Text('30 днів')),
              ],
              selected: {_span},
              onSelectionChanged: (s) => setState(() => _span = s.first),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 190,
          child: DailyChart(days: shown, metric: metric, fmt: _f, dayNight: climate, trend: shown.length >= 5),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            _legend(_kBarColor.withValues(alpha: 0.5), 'мін–макс', bar: true),
            _legend(Colors.white, 'середня'),
            if (climate) _legend(_kDayColor, 'день'),
            if (climate) _legend(_kNightColor, 'ніч'),
            if (shown.length >= 5) _legend(kMuted, 'тренд', dashed: true),
          ],
        ),
      ],
    );
  }

  Widget _legend(Color c, String t, {bool bar = false, bool dashed = false}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: bar ? 8 : 14,
        height: bar ? 12 : 2,
        decoration: BoxDecoration(color: dashed ? null : c, borderRadius: BorderRadius.circular(2)),
        child: dashed
            ? Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [for (var i = 0; i < 3; i++) Container(width: 3, height: 2, color: c)],
              )
            : null,
      ),
      const SizedBox(width: 4),
      Text(t, style: const TextStyle(color: kMuted, fontSize: 11.5)),
    ],
  );
}

/// Графік по днях: смужка від мінімуму до максимуму доби, лінія середньодобової, середні вдень і вночі,
/// пунктиром — тренд (пряма найменших квадратів через повні доби). Сьогоднішня доба неповна — блідіша.
/// Дотик — числа за той день.
class DailyChart extends StatefulWidget {
  const DailyChart({
    super.key,
    required this.days,
    required this.metric,
    required this.fmt,
    this.dayNight = false,
    this.trend = false,
  });
  final List<DayStat> days;
  final Metric metric;
  final String Function(num) fmt;
  final bool dayNight, trend;

  @override
  State<DailyChart> createState() => _DailyChartState();
}

class _DailyChartState extends State<DailyChart> {
  double? _touchX;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      void touch(Offset p) => setState(() => _touchX = p.dx);
      return GestureDetector(
        onPanDown: (d) => touch(d.localPosition),
        onPanUpdate: (d) => touch(d.localPosition),
        onPanEnd: (_) => setState(() => _touchX = null),
        onPanCancel: () => setState(() => _touchX = null),
        child: CustomPaint(size: Size(c.maxWidth, c.maxHeight), painter: _DailyPainter(widget, _touchX)),
      );
    },
  );
}

class _DailyPainter extends CustomPainter {
  _DailyPainter(this.w, this.touchX);
  final DailyChart w;
  final double? touchX;

  @override
  void paint(Canvas canvas, Size size) {
    final days = w.days;
    if (days.isEmpty) return;
    const left = 40.0, right = 8.0, top = 8.0, bottom = 22.0;
    final cw = size.width - left - right, ch = size.height - top - bottom;
    var lo = days.map((d) => d.min).reduce(min), hi = days.map((d) => d.max).reduce(max);
    final pad = max((hi - lo) * 0.1, w.metric.digits == 0 ? 1.0 : 0.3);
    lo -= pad;
    hi += pad;
    final n = days.length, slot = cw / n;
    double xOf(int i) => left + slot * (i + 0.5);
    double yOf(double v) => top + ch - (v - lo) / (hi - lo) * ch;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    void label(String t, Offset at, Color c, {bool right = false, bool center = false}) {
      tp.text = TextSpan(
        text: t,
        style: TextStyle(color: c, fontSize: 10),
      );
      tp.layout();
      tp.paint(canvas, Offset(at.dx - (right ? tp.width : (center ? tp.width / 2 : 0)), at.dy - tp.height / 2));
    }

    // зони (кімнатні чи вуличні) — блідо, як на графіку історії
    for (final (a, b, l) in zoneBands(w.metric.key)) {
      final y1 = yOf(min(b, hi)), y2 = yOf(max(a, lo));
      if (y2 - y1 < 0.5) continue;
      canvas.drawRect(Rect.fromLTRB(left, y1, left + cw, y2), Paint()..color = bandColor(l).withValues(alpha: 0.09));
    }
    // сітка й підписи
    final grid = Paint()..color = const Color(0x1FFFFFFF);
    for (var i = 0; i <= 4; i++) {
      final y = top + ch * i / 4;
      canvas.drawLine(Offset(left, y), Offset(left + cw, y), grid);
      final v = hi - (hi - lo) * i / 4;
      label(
        v.toStringAsFixed(w.metric.digits == 0 || (hi - lo) > 20 ? 0 : 1),
        Offset(left - 6, y),
        kMuted,
        right: true,
      );
    }
    final every = max(1, (n / 6).ceil());
    for (var i = n - 1; i >= 0; i -= every) {
      label(_dm(days[i].day), Offset(xOf(i), top + ch + 12), kMuted, center: true);
    }

    // смужки мін–макс
    final today = DateTime.now();
    for (var i = 0; i < n; i++) {
      final d = days[i];
      final part = !d.full || d.day == DateTime(today.year, today.month, today.day);
      final bw = min(16.0, slot * 0.55);
      final r = RRect.fromRectAndRadius(
        Rect.fromLTRB(xOf(i) - bw / 2, yOf(d.max), xOf(i) + bw / 2, max(yOf(d.min), yOf(d.max) + 2)),
        const Radius.circular(3),
      );
      canvas.drawRRect(r, Paint()..color = _kBarColor.withValues(alpha: part ? 0.18 : 0.4));
    }

    void line(List<(int, double)> pts, Color c, {double width = 2}) {
      if (pts.isEmpty) return;
      final path = Path()..moveTo(xOf(pts.first.$1), yOf(pts.first.$2));
      for (final p in pts.skip(1)) {
        path.lineTo(xOf(p.$1), yOf(p.$2));
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = c
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeJoin = StrokeJoin.round,
      );
      for (final p in pts) {
        canvas.drawCircle(Offset(xOf(p.$1), yOf(p.$2)), n > 14 ? 1.8 : 2.6, Paint()..color = c);
      }
    }

    if (w.dayNight) {
      line(
        [
          for (var i = 0; i < n; i++)
            if (days[i].dayMean != null) (i, days[i].dayMean!),
        ],
        _kDayColor,
        width: 1.4,
      );
      line(
        [
          for (var i = 0; i < n; i++)
            if (days[i].nightMean != null) (i, days[i].nightMean!),
        ],
        _kNightColor,
        width: 1.4,
      );
    }
    line([for (var i = 0; i < n; i++) (i, days[i].mean)], Colors.white.withValues(alpha: 0.9));

    // тренд: пряма найменших квадратів через середньодобові повних діб
    if (w.trend) {
      final f = [
        for (var i = 0; i < n; i++)
          if (days[i].full) (i.toDouble(), days[i].mean),
      ];
      if (f.length >= 3) {
        final mx = f.map((e) => e.$1).reduce((a, b) => a + b) / f.length;
        final my = f.map((e) => e.$2).reduce((a, b) => a + b) / f.length;
        var num = 0.0, den = 0.0;
        for (final (x, y) in f) {
          num += (x - mx) * (y - my);
          den += (x - mx) * (x - mx);
        }
        if (den > 0) {
          final k = num / den;
          final a = Offset(xOf(0), yOf(my + k * (0 - mx))), b = Offset(xOf(n - 1), yOf(my + k * (n - 1 - mx)));
          final dash = Paint()
            ..color = kMuted
            ..strokeWidth = 1.4;
          final len = (b - a).distance;
          for (var s = 0.0; s < len; s += 9) {
            canvas.drawLine(a + (b - a) * (s / len), a + (b - a) * (min(s + 5, len) / len), dash);
          }
        }
      }
    }

    // дотик: числа за день
    final tx = touchX;
    if (tx != null) {
      final i = ((tx - left) / slot).floor().clamp(0, n - 1);
      final d = days[i];
      final x = xOf(i);
      canvas.drawLine(Offset(x, top), Offset(x, top + ch), Paint()..color = const Color(0x88FFFFFF));
      final lines = [
        '${_wd[d.day.weekday - 1]} ${_dm(d.day)}${d.full ? '' : ' (неповна доба)'}',
        '↓ ${w.fmt(d.min)}   ↑ ${w.fmt(d.max)}',
        'середня ${w.fmt(d.mean)}',
        if (w.dayNight && (d.dayMean != null || d.nightMean != null))
          [
            if (d.dayMean != null) 'вдень ${w.fmt(d.dayMean!)}',
            if (d.nightMean != null) 'вночі ${w.fmt(d.nightMean!)}',
          ].join(' · '),
      ];
      tp.text = TextSpan(
        text: lines.join('\n'),
        style: const TextStyle(color: Colors.white, fontSize: 12, height: 1.35),
      );
      tp.layout(maxWidth: max(40.0, size.width - 16));
      final bw = tp.width + 16;
      final bx = ((x + 10 + bw > size.width) ? x - bw - 10 : x + 10).clamp(0.0, max(0.0, size.width - bw)).toDouble();
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(bx, top + 4, bw, tp.height + 12), const Radius.circular(8)),
        Paint()..color = const Color(0xE61E293B),
      );
      tp.paint(canvas, Offset(bx + 8, top + 10));
    }
  }

  @override
  bool shouldRepaint(_DailyPainter old) => old.w != w || old.touchX != touchX;
}
