import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'common.dart';

const _zoneColors = [kGood, kWarn, Color(0xFFFB923C), kBad];

/// Дугова стрілка 270° у стилі «приладу»: кольорові зони, заповнена дуга до значення,
/// світна точка, велике число, мін/макс шкали і риска діапазону за 6 год.
class ArcGauge extends StatelessWidget {
  const ArcGauge({super.key, required this.m, required this.value, this.history});
  final Metric m;
  final num? value;
  final List<double>? history;

  /// Шкала: фіксована з метрики або автомасштаб за історією (запам'ятовує мін/макс).
  (double, double) _range() {
    final sc = m.scale;
    final h = [...?history, if (value != null) value!.toDouble()];
    if (sc != null) {
      final hi = h.isEmpty ? sc[1] : max(sc[1], h.reduce(max));
      return (min(sc[0], h.isEmpty ? sc[0] : h.reduce(min)), hi);
    }
    if (h.isEmpty) return (0, 1);
    var lo = h.reduce(min), hi = h.reduce(max);
    final pad = max((hi - lo) * 0.25, m.digits == 0 ? 2.0 : 0.5);
    lo -= pad;
    hi += pad;
    final step = m.digits == 0 ? 1.0 : 0.5;
    return ((lo / step).floorToDouble() * step, (hi / step).ceilToDouble() * step);
  }

  @override
  Widget build(BuildContext context) {
    final (lo, hi) = _range();
    final v = value?.toDouble();
    final col = m.zones == null ? m.line : m.color(value);
    return LayoutBuilder(builder: (context, c) {
      final size = min(c.maxWidth, c.maxHeight / 0.86);
      return Center(
        child: SizedBox(
          width: size,
          height: size * 0.86,
          child: CustomPaint(
            painter: _GaugePainter(m, v, lo, hi, history),
            child: Padding(
              padding: EdgeInsets.only(top: size * 0.22),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                FittedBox(
                  child: Text(m.fmt(v),
                      style: TextStyle(fontSize: size * 0.22, fontWeight: FontWeight.w700, color: col, height: 1.0)),
                ),
                Text(m.unit.isEmpty ? 'індекс' : m.unit, style: TextStyle(color: kMuted, fontSize: max(10, size * 0.08))),
              ]),
            ),
          ),
        ),
      );
    });
  }
}

class _GaugePainter extends CustomPainter {
  _GaugePainter(this.m, this.v, this.lo, this.hi, this.hist);
  final Metric m;
  final double? v, lo, hi;
  final List<double>? hist;

  static const start = 135 * pi / 180, sweep = 270 * pi / 180;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final stroke = s * 0.075;
    final r = s / 2 - stroke;
    final center = Offset(s / 2, s / 2);
    final rect = Rect.fromCircle(center: center, radius: r);
    double frac(double x) => ((x - lo!) / (hi! - lo!)).clamp(0.0, 1.0);

    // градієнт зон уздовж дуги
    final List<Color> colors;
    final List<double> stops;
    final z = m.zones;
    if (z != null) {
      colors = [];
      stops = [];
      final edges = [lo!, ...z, hi!];
      for (var i = 0; i < _zoneColors.length && i < edges.length - 1; i++) {
        colors..add(_zoneColors[i])..add(_zoneColors[i]);
        stops..add(frac(edges[i]) * 0.75)..add(frac(edges[i + 1]) * 0.75);
      }
      // за кінцем дуги (0.75..1) — перехід назад до першого кольору, щоб кругла
      // «шапка» на початку дуги не брала червоний з кінця градієнта
      colors..add(colors.last)..add(_zoneColors.first)..add(_zoneColors.first);
      stops..add(0.87)..add(0.88)..add(1.0);
    } else {
      final dim = m.line.withValues(alpha: 0.35);
      colors = [dim, m.line, m.line, dim, dim];
      stops = [0.0, 0.75, 0.87, 0.88, 1.0];
    }
    final shader = SweepGradient(
      startAngle: 0,
      endAngle: 2 * pi,
      colors: colors,
      stops: stops,
      transform: const GradientRotation(start),
    ).createShader(rect);

    // доріжка (тьмяна)
    canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..shader = shader
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round
          ..colorFilter = const ColorFilter.mode(Color(0x99131C2E), BlendMode.srcATop));
    canvas.drawArc(
        rect,
        start,
        sweep,
        false,
        Paint()
          ..color = const Color(0x8C0B1220)
          ..style = PaintingStyle.stroke
          ..strokeWidth = stroke
          ..strokeCap = StrokeCap.round);

    // поділки
    final tick = Paint()
      ..color = const Color(0x33FFFFFF)
      ..strokeWidth = 1;
    for (var i = 0; i <= 10; i++) {
      final a = start + sweep * i / 10;
      final r1 = r - stroke * 0.95, r2 = r - stroke * (i % 5 == 0 ? 1.55 : 1.25);
      canvas.drawLine(center + Offset(cos(a), sin(a)) * r1, center + Offset(cos(a), sin(a)) * r2, tick);
    }

    // діапазон за історію (мін–макс), тонка дуга зовні
    final h = hist;
    if (h != null && h.length > 1) {
      final a0 = start + sweep * frac(h.reduce(min)), a1 = start + sweep * frac(h.reduce(max));
      canvas.drawArc(
          Rect.fromCircle(center: center, radius: r + stroke * 0.95),
          a0,
          max(a1 - a0, 0.02),
          false,
          Paint()
            ..color = const Color(0x99FFFFFF)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round);
    }

    // заповнення до значення + світна точка
    final val = v;
    if (val != null) {
      final a = sweep * frac(val);
      canvas.drawArc(
          rect,
          start,
          max(a, 0.001),
          false,
          Paint()
            ..shader = shader
            ..style = PaintingStyle.stroke
            ..strokeWidth = stroke
            ..strokeCap = StrokeCap.round);
      final p = center + Offset(cos(start + a), sin(start + a)) * r;
      final c = m.zones == null ? m.line : m.color(val);
      canvas.drawCircle(p, stroke * 0.95, Paint()
        ..color = c.withValues(alpha: 0.55)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, stroke * 0.6));
      canvas.drawCircle(p, stroke * 0.42, Paint()..color = Colors.white);
    }

    // мін / макс шкали біля кінців дуги
    final tp = TextPainter(textDirection: TextDirection.ltr);
    void lab(double x, double ang) {
      tp.text = TextSpan(
          text: x.toStringAsFixed(m.digits == 0 || (hi! - lo!) >= 20 ? 0 : 1),
          style: TextStyle(color: kMuted, fontSize: max(9, s * 0.065)));
      tp.layout();
      final p = center + Offset(cos(ang), sin(ang)) * (r - stroke * 0.2);
      tp.paint(canvas, Offset(p.dx - tp.width / 2, p.dy + stroke * 0.7));
    }

    lab(lo!, start);
    lab(hi!, start + sweep);
  }

  @override
  bool shouldRepaint(_GaugePainter o) => o.v != v || o.lo != lo || o.hi != hi || o.hist != hist;
}
