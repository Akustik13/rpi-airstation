import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'common.dart';

/// Одна лінія на графіку: точки [ts, value].
class Series {
  const Series(this.metric, this.pts, this.color);
  final Metric metric;
  final List<List<double>> pts;
  final Color color;
}

/// Лінійний графік на 1–2 серії (друга — з власною шкалою праворуч).
/// Дотик/протягування показує значення в точці.
class LineChart extends StatefulWidget {
  const LineChart({super.key, required this.series});
  final List<Series> series;
  @override
  State<LineChart> createState() => _LineChartState();
}

class _LineChartState extends State<LineChart> {
  double? _touchX;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      void touch(Offset p) => setState(() => _touchX = p.dx);
      return GestureDetector(
        onPanDown: (d) => touch(d.localPosition),
        onPanUpdate: (d) => touch(d.localPosition),
        onPanEnd: (_) => setState(() => _touchX = null),
        onPanCancel: () => setState(() => _touchX = null),
        child: CustomPaint(size: Size(c.maxWidth, c.maxHeight), painter: _Painter(widget.series, _touchX)),
      );
    });
  }
}

class _Painter extends CustomPainter {
  _Painter(this.series, this.touchX);
  final List<Series> series;
  final double? touchX;

  static String _t(double ts, bool days) {
    final d = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
    String two(int v) => v.toString().padLeft(2, '0');
    return days ? '${d.day}.${two(d.month)}' : '${two(d.hour)}:${two(d.minute)}';
  }

  @override
  void paint(Canvas canvas, Size size) {
    final ss = series.where((s) => s.pts.length >= 2).toList();
    if (ss.isEmpty) return;
    final two = ss.length > 1;
    const left = 44.0, bottom = 22.0, top = 8.0;
    final right = two ? 44.0 : 8.0;
    final w = size.width - left - right, h = size.height - bottom - top;
    final t0 = ss.map((s) => s.pts.first[0]).reduce(min);
    final t1 = ss.map((s) => s.pts.last[0]).reduce(max);
    final days = (t1 - t0) > 2 * 86400;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    void label(String text, Offset at, Color c, {bool alignRight = false, bool center = false}) {
      tp.text = TextSpan(text: text, style: TextStyle(color: c, fontSize: 10));
      tp.layout();
      var x = at.dx;
      if (alignRight) x -= tp.width;
      if (center) x -= tp.width / 2;
      tp.paint(canvas, Offset(x, at.dy - tp.height / 2));
    }

    // діапазони
    final ranges = <List<double>>[];
    for (final s in ss) {
      var lo = s.pts.map((p) => p[1]).reduce(min), hi = s.pts.map((p) => p[1]).reduce(max);
      final pad = max((hi - lo) * 0.12, s.metric.digits == 0 ? 1.0 : 0.2);
      ranges.add([lo - pad, hi + pad]);
    }
    // одна серія з зонами: якщо до межі наступної зони недалеко — показати її краєчок, щоб було видно запас
    if (!two && ranges.isNotEmpty) {
      final r = ranges[0], span = r[1] - r[0];
      final vs = ss[0].pts.map((p) => p[1]);
      final hi = vs.reduce(max), lo = vs.reduce(min);
      for (final (a, b, _) in zoneBands(ss[0].metric.key)) {
        if (a <= hi && b > hi && b - hi < span * 0.6) r[1] = max(r[1], b + span * 0.12);
        if (b >= lo && a < lo && lo - a < span * 0.6) r[0] = min(r[0], a - span * 0.12);
      }
    }
    double xOf(double t) => left + (t - t0) / max(t1 - t0, 1) * w;
    double yOf(double v, List<double> r) => top + h - (v - r[0]) / (r[1] - r[0]) * h;

    // кольорові зони першої серії (норма / посередньо / погано) — видно, в яку зону зайшло
    {
      final r = ranges[0], key = ss[0].metric.key;
      for (final (a, b, l) in zoneBands(key)) {
        final y1 = yOf(min(b, r[1]), r), y2 = yOf(max(a, r[0]), r);
        if (y2 - y1 < 0.5) continue;
        final c = bandColor(l);
        canvas.drawRect(Rect.fromLTRB(left, y1, left + w, y2), Paint()..color = c.withValues(alpha: 0.13));
        canvas.drawLine(Offset(left, y1), Offset(left + w, y1), Paint()..color = c.withValues(alpha: 0.35));
        if (y2 - y1 > 14 && !two) {
          label(bandName(key, l), Offset(left + w - 4, y1 + 8), c.withValues(alpha: 0.85), alignRight: true);
        }
      }
    }

    // сітка + підписи
    final grid = Paint()..color = const Color(0x1FFFFFFF);
    for (var i = 0; i <= 4; i++) {
      final y = top + h * i / 4;
      canvas.drawLine(Offset(left, y), Offset(left + w, y), grid);
      final r0 = ranges[0];
      label((r0[1] - (r0[1] - r0[0]) * i / 4).toStringAsFixed(ss[0].metric.digits == 0 ? 0 : 1),
          Offset(left - 6, y), two ? ss[0].color : kMuted, alignRight: true);
      if (two) {
        final r1 = ranges[1];
        label((r1[1] - (r1[1] - r1[0]) * i / 4).toStringAsFixed(ss[1].metric.digits == 0 ? 0 : 1),
            Offset(left + w + 6, y), ss[1].color);
      }
    }
    for (var i = 0; i <= 3; i++) {
      final t = t0 + (t1 - t0) * i / 3;
      label(_t(t, days), Offset(xOf(t), top + h + 12), kMuted, center: true);
    }

    // лінії
    for (var k = 0; k < ss.length; k++) {
      final s = ss[k], r = ranges[k];
      final path = Path()..moveTo(xOf(s.pts.first[0]), yOf(s.pts.first[1], r));
      for (final p in s.pts.skip(1)) {
        path.lineTo(xOf(p[0]), yOf(p[1], r));
      }
      if (k == 0) {
        final fill = Path.from(path)
          ..lineTo(xOf(s.pts.last[0]), top + h)
          ..lineTo(xOf(s.pts.first[0]), top + h)
          ..close();
        canvas.drawPath(
            fill,
            Paint()
              ..shader = LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [s.color.withValues(alpha: 0.30), s.color.withValues(alpha: 0)],
              ).createShader(Rect.fromLTWH(left, top, w, h)));
      }
      canvas.drawPath(
          path,
          Paint()
            ..color = s.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeJoin = StrokeJoin.round);
    }

    // курсор
    final tx = touchX;
    if (tx != null) {
      final x = tx.clamp(left, left + w);
      final t = t0 + (x - left) / w * (t1 - t0);
      canvas.drawLine(Offset(x, top), Offset(x, top + h), Paint()..color = const Color(0x88FFFFFF));
      final lines = <String>[_t(t, false) + (days ? '  ${_t(t, true)}' : '')];
      for (var k = 0; k < ss.length; k++) {
        final s = ss[k];
        var best = s.pts.first;
        for (final p in s.pts) {
          if ((p[0] - t).abs() < (best[0] - t).abs()) best = p;
        }
        canvas.drawCircle(Offset(xOf(best[0]), yOf(best[1], ranges[k])), 4, Paint()..color = s.color);
        final b = bandOf(s.metric.key, best[1]);
        final zn = b == null ? '' : ' · ${bandName(s.metric.key, b.$3)}';
        lines.add('${s.metric.title}: ${s.metric.fmt(best[1])} ${s.metric.unit}$zn');
      }
      tp.text = TextSpan(
          text: lines.join('\n'), style: const TextStyle(color: Colors.white, fontSize: 12, height: 1.35));
      tp.layout(maxWidth: max(40.0, size.width - 16));
      final bw = tp.width + 16;
      // праворуч від позначки; не влазить — ліворуч; і ніколи не за краєм екрана
      final bx = ((x + 10 + bw > size.width) ? x - bw - 10 : x + 10).clamp(0.0, max(0.0, size.width - bw)).toDouble();
      final box = RRect.fromRectAndRadius(Rect.fromLTWH(bx, top + 4, bw, tp.height + 12), const Radius.circular(8));
      canvas.drawRRect(box, Paint()..color = const Color(0xE61E293B));
      tp.paint(canvas, Offset(bx + 8, top + 10));
    }
  }

  @override
  bool shouldRepaint(_Painter old) => old.series != series || old.touchX != touchX;
}

/// Маленький графік без осей — для плиток.
class Sparkline extends StatelessWidget {
  const Sparkline(this.values, {super.key, required this.color});
  final List<double> values;
  final Color color;
  @override
  Widget build(BuildContext context) => CustomPaint(painter: _SparkPainter(values, color), size: Size.infinite);
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.v, this.color);
  final List<double> v;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    if (v.length < 2) return;
    final lo = v.reduce(min), hi = v.reduce(max);
    final span = max(hi - lo, 1e-6);
    Offset at(int i) => Offset(size.width * i / (v.length - 1), size.height - (v[i] - lo) / span * size.height);
    final path = Path()..moveTo(at(0).dx, at(0).dy);
    for (var i = 1; i < v.length; i++) {
      path.lineTo(at(i).dx, at(i).dy);
    }
    final fill = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();
    canvas.drawPath(
        fill,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withValues(alpha: 0.25), color.withValues(alpha: 0)],
          ).createShader(Offset.zero & size));
    canvas.drawPath(
        path,
        Paint()
          ..color = color.withValues(alpha: 0.9)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6);
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.v != v || old.color != color;
}
