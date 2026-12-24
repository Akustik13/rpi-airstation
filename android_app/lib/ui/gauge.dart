import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'common.dart';

/// Стиль шкали: як на станції (налаштування `gauge_style`).
enum GaugeStyle { scan, needle, arc }

/// Типово (і для невідомих значень) — `scan`, як на станції з v6.46.
GaugeStyle gaugeStyleOf(String? s) => switch (s) {
      'arc' => GaugeStyle.arc,
      'needle' => GaugeStyle.needle,
      _ => GaugeStyle.scan,
    };

/// Кольори подвійної шкали (як на станції): синя — довгий період, бірюзова — 1 год.
const kRangeLong = Color(0xFF3478E6), kRangeShort = Color(0xFF26C8AA), kNowDot = Color(0xFFEC48C8);

/// «Круглі» межі шкали та крок (порт gridui.nice_scale).
(double, double, double) niceScale(double lo, double hi, [int maxDiv = 10]) {
  if (hi - lo < 1e-9) hi = lo + 1;
  final raw = (hi - lo) / maxDiv;
  final mag = pow(10, (log(raw) / ln10).floor()).toDouble();
  var step = mag;
  for (final k in [1, 2, 5, 10]) {
    step = k * mag;
    if ((hi / step - 1e-9).ceil() - (lo / step + 1e-9).floor() <= maxDiv) break;
  }
  return ((lo / step + 1e-9).floor() * step, (hi / step - 1e-9).ceil() * step, step);
}

/// Шкала-«прилад», як на екрані станції (gridui.rc_gauge):
/// дуга 240° з сегментів, зони світяться до значення, мін/макс за історію;
/// стиль «стрілка» (як RadiaCode Scan) або «дуга» з трикутником;
/// для тиску — внутрішня ціанова дуга з діапазоном за період.
class ArcGauge extends StatelessWidget {
  const ArcGauge({
    super.key,
    required this.m,
    required this.value,
    this.history,
    this.fixed,
    this.style = GaugeStyle.scan,
    this.band,
    this.bandLabel,
    this.labelColor,
    this.ranges,
  });
  final Metric m;
  final num? value;
  final List<double>? history;
  final (double, double)? fixed;
  final GaugeStyle style;

  /// Внутрішня дуга (мін, макс) за період, напр. тиск за добу.
  final (double, double)? band;
  final String? bandLabel;

  /// Колір підпису [bandLabel] у стилі scan (типово синій, як діапазон); напр. «Сухо» — помаранчевим.
  final Color? labelColor;

  /// Стиль scan: діапазони подвійної шкали [(мін, макс, год)], від довгого до 1 год.
  final List<(double, double, int)>? ranges;

  (double, double, double) _scanRange(int maxDiv) {
    final f = fixed;
    if (f != null) return niceScale(f.$1, f.$2, maxDiv);
    final z = m.zones;
    final val = value?.toDouble();
    if (z != null) {
      var hi = m.scale?[1] ?? z[1] * 1.6;
      if (val != null && val > hi) hi = val * 1.15;
      return niceScale(0, hi, maxDiv);
    }
    if (m.key == 'humidity') return (0, 100, 10);
    final vs = [?val, for (final r in ranges ?? const <(double, double, int)>[]) ...[r.$1, r.$2]];
    if (vs.isEmpty) return niceScale(m.scale?[0] ?? 0, m.scale?[1] ?? 100, maxDiv);
    final mn = vs.reduce(min), mx = vs.reduce(max);
    final minspan = switch (m.key) { 'pressure' => 8.0, 'temperature' => 6.0, _ => max(mx.abs() * 0.2, 1.0) };
    final span = max(mx - mn, minspan), pad = span * 0.3, mid = (mn + mx) / 2;
    return niceScale(mid - span / 2 - pad, mid + span / 2 + pad, min(maxDiv, 8));
  }

  (double, double) _range() {
    if (fixed != null) return fixed!;
    final sc = m.scale;
    final h = [
      ...?history,
      if (value != null) value!.toDouble(),
      if (band != null) ...[band!.$1, band!.$2],
    ];
    if (sc != null) return (sc[0], max(sc[1], h.isEmpty ? sc[1] : h.reduce(max)));
    if (h.isEmpty) return (0, 1);
    final lo = h.reduce(min), hi = h.reduce(max);
    final pad = max((hi - lo) * 0.25, m.digits == 0 ? 2.0 : 0.5);
    final step = m.digits == 0 ? 1.0 : 0.5;
    return (((lo - pad) / step).floorToDouble() * step, ((hi + pad) / step).ceilToDouble() * step);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final w = min(c.maxWidth, c.maxHeight / 0.92);
      if (style == GaugeStyle.scan) {
        final (lo, hi, step) = _scanRange(w < 200 ? 6 : 10);
        return Center(
          child: SizedBox(
            width: w,
            height: w * 0.92,
            child: CustomPaint(
                painter: _ScanPainter(m, value?.toDouble(), lo, hi, step, ranges ?? const [], bandLabel, labelColor)),
          ),
        );
      }
      final (lo, hi) = _range();
      return Center(
        child: SizedBox(
          width: w,
          height: w * 0.92,
          child: CustomPaint(painter: _GaugePainter(m, value?.toDouble(), lo, hi, history, style, band, bandLabel)),
        ),
      );
    });
  }
}

Color _gradAt(List<Color> stops, double t) {
  t = t.clamp(0.0, 1.0) * (stops.length - 1);
  final i = min(t.floor(), stops.length - 2);
  return Color.lerp(stops[i], stops[i + 1], t - i)!;
}

class _GaugePainter extends CustomPainter {
  _GaugePainter(this.m, this.v, this.lo, this.hi, this.hist, this.style, this.band, this.bandLabel);
  final Metric m;
  final double? v;
  final double lo, hi;
  final List<double>? hist;
  final GaugeStyle style;
  final (double, double)? band;
  final String? bandLabel;

  static const a0 = 150 * pi / 180, sw = 240 * pi / 180;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final c = Offset(s / 2, s * 0.5);
    final rOut = s / 2 - s * 0.09;
    final thick = max(7.0, rOut * 0.16);
    final rIn = rOut - thick;
    final span = hi > lo ? hi - lo : 1.0;
    double frac(double x) => ((x - lo) / span).clamp(0.0, 1.0);
    Offset pol(double a, double r) => c + Offset(cos(a), sin(a)) * r;
    final fv = v == null ? null : frac(v!);
    final grad = m.grad ?? [m.line.withValues(alpha: 0.6), m.line];
    final needle = style == GaugeStyle.needle;
    final zi = m.zone(v);
    final mcol = fv == null ? kMuted : (m.zones != null ? m.color(v) : _gradAt(grad, fv));

    // ── сегменти дуги
    final nseg = max(24, min(60, (rOut * 0.55).round()));
    final gap = (rOut > 70 ? 1.6 : 2.2) * pi / 180;
    for (var i = 0; i < nseg; i++) {
      final t0 = i / nseg, t1 = (i + 1) / nseg, tm = (t0 + t1) / 2;
      var col = m.zones != null ? zoneColors[m.zone(lo + tm * span)!] : _gradAt(grad, tm);
      if (!(fv != null && tm <= fv)) col = Color.lerp(kBg, col, 0.26)!;
      final s0 = a0 + sw * t0 + gap / 2, s1 = a0 + sw * t1 - gap / 2;
      final path = Path()
        ..moveTo(pol(s0, rOut).dx, pol(s0, rOut).dy)
        ..arcTo(Rect.fromCircle(center: c, radius: rOut), s0, s1 - s0, false)
        ..lineTo(pol(s1, rIn).dx, pol(s1, rIn).dy)
        ..arcTo(Rect.fromCircle(center: c, radius: rIn), s1, s0 - s1, false)
        ..close();
      canvas.drawPath(path, Paint()..color = col);
    }

    // ── поділки
    final rt = rIn - max(4.0, thick / 2);
    for (var k = 0; k <= 10; k++) {
      final a = a0 + sw * k / 10;
      final big = k % 5 == 0;
      canvas.drawLine(pol(a, rt), pol(a, rt - (big ? 7 : 4)), Paint()
        ..color = big ? const Color(0xFFB4C0D3) : const Color(0xFF2A3650)
        ..strokeWidth = big ? 2 : 1);
    }

    // ── внутрішня дуга-діапазон (тиск) або ціанові мітки мін/макс
    final b = band;
    if (b != null) {
      final rb = rt - 7 - max(4.0, s * 0.03);
      final bw = rOut <= 60 ? 4.0 : 6.0;
      final rect = Rect.fromCircle(center: c, radius: rb);
      canvas.drawArc(rect, a0, sw, false, Paint()
        ..color = kCyan.withValues(alpha: 0.18)
        ..style = PaintingStyle.stroke
        ..strokeWidth = bw
        ..strokeCap = StrokeCap.round);
      final f0 = frac(b.$1), f1 = frac(b.$2);
      canvas.drawArc(rect, a0 + sw * f0, max(sw * (f1 - f0), 0.02), false, Paint()
        ..color = kCyan
        ..style = PaintingStyle.stroke
        ..strokeWidth = bw
        ..strokeCap = StrokeCap.round);
      for (final f in [f0, f1]) {
        final p = pol(a0 + sw * f, rb);
        canvas.drawCircle(p, bw * 0.75 + 1.5, Paint()..color = Colors.white);
        canvas.drawCircle(p, bw * 0.75, Paint()..color = kCyan);
      }
    } else {
      final h = hist;
      if (h != null && h.length > 1) {
        for (final x in [h.reduce(min), h.reduce(max)]) {
          final a = a0 + sw * frac(x);
          canvas.drawLine(pol(a, rOut + 3), pol(a, rOut + 9), Paint()
            ..color = kCyan
            ..strokeWidth = 3
            ..strokeCap = StrokeCap.round);
        }
      }
    }

    // ── світна точка на дузі
    if (fv != null) {
      final a = a0 + sw * fv;
      final g = pol(a, (rOut + rIn) / 2);
      canvas.drawCircle(g, thick * 1.3, Paint()
        ..color = mcol.withValues(alpha: 0.45)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, thick * 0.7));
      canvas.drawCircle(g, max(3.0, thick / 2 - 1), Paint()..color = Colors.white);
      canvas.drawCircle(g, max(2.0, thick / 2 - 3), Paint()..color = mcol);
      if (!needle) {
        final d = 5 * pi / 180;
        canvas.drawPath(
            Path()
              ..moveTo(pol(a, rOut + 4).dx, pol(a, rOut + 4).dy)
              ..lineTo(pol(a - d, rOut + 15).dx, pol(a - d, rOut + 15).dy)
              ..lineTo(pol(a + d, rOut + 15).dx, pol(a + d, rOut + 15).dy)
              ..close(),
            Paint()..color = Colors.white);
      }
    }

    // ── підписи країв
    final tp = TextPainter(textDirection: TextDirection.ltr, textAlign: TextAlign.center);
    String f(double x) => x == x.roundToDouble() ? x.toStringAsFixed(0) : x.toStringAsFixed(1);
    for (final (x, a, right) in [(lo, a0, true), (hi, a0 + sw, false)]) {
      tp.text = TextSpan(text: f(x), style: TextStyle(color: kMuted, fontSize: max(9, s * 0.058)));
      tp.layout();
      final p = pol(a, rOut + 4);
      tp.paint(canvas, Offset(right ? p.dx - tp.width + 4 : p.dx - 4, p.dy + 2));
    }

    final numStr = m.fmt(v);
    final unit = m.unit.isEmpty ? 'індекс' : m.unit;
    final status = b != null && bandLabel != null ? bandLabel! : (zi != null ? zoneNames[zi] : null);
    final statusCol = b != null ? kCyan : (zi != null ? zoneColors[zi] : kMuted);

    void pill(String text, Color col, double cy, double fs, {bool box = true}) {
      tp.text = TextSpan(text: text, style: TextStyle(color: col, fontSize: fs, fontWeight: FontWeight.w700));
      tp.layout(maxWidth: rIn * 1.9);
      if (box) {
        final r = RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(c.dx, cy), width: tp.width + fs * 1.2, height: tp.height + 2),
            Radius.circular(tp.height));
        canvas.drawRRect(r, Paint()..color = col.withValues(alpha: 0.2));
      }
      tp.paint(canvas, Offset(c.dx - tp.width / 2, cy - tp.height / 2));
    }

    if (!needle) {
      // ── «дуга»: число в центрі
      tp.text = TextSpan(text: numStr, style: TextStyle(color: Colors.white, fontSize: s * 0.2, fontWeight: FontWeight.w700, height: 1));
      tp.layout();
      var scale = min(1.0, (rIn * 1.6) / tp.width);
      tp.text = TextSpan(text: numStr, style: TextStyle(color: Colors.white, fontSize: s * 0.2 * scale, fontWeight: FontWeight.w700, height: 1));
      tp.layout();
      final ny = c.dy - tp.height * 0.55;
      tp.paint(canvas, Offset(c.dx - tp.width / 2, ny));
      final uy = ny + tp.height + s * 0.045;
      tp.text = TextSpan(text: unit, style: TextStyle(color: const Color(0xFFB4C0D3), fontSize: max(10, s * 0.07)));
      tp.layout();
      tp.paint(canvas, Offset(c.dx - tp.width / 2, uy - tp.height / 2));
      if (status != null) pill(status, statusCol, uy + s * 0.11, max(9, s * 0.06), box: b == null);
      return;
    }

    // ── «стрілка»: звужена біла стрілка від центру до значення
    if (fv != null) {
      final a = a0 + sw * fv;
      final tipR = rIn - 0.05 * rOut, half = 0.045 * rOut, tail = 0.14 * rOut;
      Path needlePath(Offset o) {
        final tip = pol(a, tipR) + o, back = pol(a + pi, tail) + o;
        final l = pol(a + pi / 2, half) + o, r = pol(a - pi / 2, half) + o;
        return Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(l.dx, l.dy)
          ..lineTo(back.dx, back.dy)
          ..lineTo(r.dx, r.dy)
          ..close();
      }

      canvas.drawPath(needlePath(const Offset(2, 3)), Paint()
        ..color = const Color(0x88000000)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2));
      canvas.drawPath(needlePath(Offset.zero), Paint()..color = Colors.white);
      if (m.zones != null) {
        // кінчик (28%) — колір зони
        final p0 = pol(a, tipR * 0.72);
        final w0 = half * (1 - 0.72);
        final perp = Offset(cos(a + pi / 2), sin(a + pi / 2));
        final l = p0 + perp * w0, r = p0 - perp * w0;
        final tip = pol(a, tipR);
        canvas.drawPath(
            Path()
              ..moveTo(tip.dx, tip.dy)
              ..lineTo(l.dx, l.dy)
              ..lineTo(r.dx, r.dy)
              ..close(),
            Paint()..color = mcol);
      }
    }
    final hub = 0.075 * rOut;
    canvas.drawCircle(c, hub, Paint()..color = const Color(0xFF1E293B));
    canvas.drawCircle(c, hub, Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);

    // число + одиниця в рядок під віссю, на плашці кольору панелі
    final nfs = s * 0.15;
    final spans = TextSpan(children: [
      TextSpan(text: numStr, style: TextStyle(color: Colors.white, fontSize: nfs, fontWeight: FontWeight.w700, height: 1)),
      TextSpan(text: ' $unit', style: TextStyle(color: const Color(0xFFB4C0D3), fontSize: max(9, nfs * 0.45))),
    ]);
    tp.text = spans;
    tp.layout();
    final k = min(1.0, (rIn * 1.7) / tp.width);
    if (k < 1) {
      tp.text = TextSpan(children: [
        TextSpan(text: numStr, style: TextStyle(color: Colors.white, fontSize: nfs * k, fontWeight: FontWeight.w700, height: 1)),
        TextSpan(text: ' $unit', style: TextStyle(color: const Color(0xFFB4C0D3), fontSize: max(9, nfs * 0.45 * k))),
      ]);
      tp.layout();
    }
    final by = c.dy + hub + s * 0.05 + tp.height / 2;
    final box = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(c.dx, by), width: tp.width + s * 0.06, height: tp.height + s * 0.02),
        Radius.circular(s * 0.04));
    canvas.drawRRect(box, Paint()..color = kCard);
    tp.paint(canvas, Offset(c.dx - tp.width / 2, by - tp.height / 2));
    if (status != null) pill(status, statusCol, by + tp.height / 2 + s * 0.07, max(9, s * 0.055), box: b == null);
  }

  @override
  bool shouldRepaint(_GaugePainter o) =>
      o.v != v || o.lo != lo || o.hi != hi || o.hist != hist || o.style != style || o.band != band;
}

/// Шкала як у RadiaCode Scan (порт gridui.scan_gauge, станція v6.46):
/// 270°, дрібні поділки кольору зон, клин від 0 до тонкої червоної стрілки,
/// зовні — подвійна шкала (мін–макс за довгий період і за 1 год), пурпурова крапка = зараз.
class _ScanPainter extends CustomPainter {
  _ScanPainter(this.m, this.v, this.lo, this.hi, this.step, this.ranges, this.bandLabel, [this.labelColor]);
  final Metric m;
  final double? v;
  final double lo, hi, step;
  final List<(double, double, int)> ranges;
  final String? bandLabel;
  final Color? labelColor;

  // Екранні кути (за годинниковою): старт знизу ліворуч, 270° за годинниковою.
  static const a0 = 135 * pi / 180, sw = 270 * pi / 180;

  Color _base() => switch (m.key) {
        'pressure' => const Color(0xFF38BDF8),
        'temperature' => kCyan,
        _ => const Color(0xFF78BEEB),
      };

  Color _zcol(double x) {
    if (m.zones != null) return m.color(x);
    if (m.key == 'humidity') {
      return x < 30 ? const Color(0xFFFB923C) : (x < 60 ? kGood : const Color(0xFF60A5FA));
    }
    return _base();
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width;
    final nr = ranges.length;
    // зовнішній радіус із кільцями діапазонів; шкала займає ≈1.71·Ro по висоті
    final ro = min(s / 2 - 2, (size.height - 4) / 1.72);
    final r = ro / (1.06 + nr * 0.085);
    final c = Offset(s / 2, ro + 2);
    final span = hi - lo == 0 ? 1.0 : hi - lo;
    double frac(double x) => ((x - lo) / span).clamp(0.0, 1.0);
    Offset pol(double f, double rr) {
      final a = a0 + sw * f.clamp(0.0, 1.0);
      return c + Offset(cos(a), sin(a)) * rr;
    }

    final fv = v == null ? null : frac(v!);

    // ── клин від початку шкали до стрілки (прозорість зростає до стрілки)
    if (fv != null && fv > 0.002) {
      final wc = _zcol(v!);
      final n = max(3, (fv * 40).round());
      final rect = Rect.fromCircle(center: c, radius: r * 0.86);
      for (var i = 0; i < n; i++) {
        final al = (18 + 92 * pow((i + 1) / n, 1.6)) / 255;
        canvas.drawArc(rect, a0 + sw * fv * i / n, sw * fv / n + 0.004, true, Paint()..color = wc.withValues(alpha: al));
      }
    }

    // ── поділки: дрібні кожні step/5, великі з числами
    final minor = step / 5;
    final nmin = min(200, (span / minor).round());
    final lw = max(1.0, r / 90);
    final tp = TextPainter(textDirection: TextDirection.ltr, textAlign: TextAlign.center);
    final lfs = max(8.0, min(14.0, r * 0.12));
    String tick(double x) =>
        (step >= 1 && (x - x.roundToDouble()).abs() < 1e-6) ? x.round().toString() : x.toStringAsFixed(step >= 0.1 ? 1 : 2);
    for (var i = 0; i <= nmin; i++) {
      final x = lo + i * minor;
      final f = (x - lo) / span;
      final major = i % 5 == 0;
      final len = r * (major ? 0.13 : 0.075);
      var col = _zcol(x);
      if (!major) col = Color.lerp(Colors.black, col, 0.82)!;
      canvas.drawLine(pol(f, r), pol(f, r - len), Paint()
        ..color = col
        ..strokeWidth = major ? lw + 1.5 : lw);
      if (major) {
        tp.text = TextSpan(text: tick(x), style: TextStyle(color: const Color(0xFFB4C0D3), fontSize: lfs, fontWeight: FontWeight.w600));
        tp.layout();
        final a = a0 + sw * f;
        final ext = (cos(a)).abs() * tp.width / 2 + (sin(a)).abs() * tp.height / 2;
        final p = pol(f, r - len - 3 - ext);
        tp.paint(canvas, p - Offset(tp.width / 2, tp.height / 2));
      }
    }

    // ── подвійна шкала: дуги діапазонів назовні
    var rr = r + max(3.0, r * 0.04);
    final bw = max(4.0, r * 0.06);
    final r0 = rr;
    final cols = [kRangeLong, kRangeShort];
    for (var i = 0; i < nr; i++) {
      var fa = frac(ranges[i].$1), fb = frac(ranges[i].$2);
      if (fb - fa < 0.012) {
        final mid = (fa + fb) / 2;
        fa = mid - 0.006;
        fb = mid + 0.006;
      }
      final rad = rr + bw / 2;
      canvas.drawArc(Rect.fromCircle(center: c, radius: rad), a0 + sw * fa, sw * (fb - fa), false, Paint()
        ..color = cols[min(i, 1)]
        ..style = PaintingStyle.stroke
        ..strokeWidth = bw);
      rr += bw + 2.5;
    }
    if (nr > 0 && fv != null) {
      final p = pol(fv, (r0 + rr - 2.5) / 2);
      canvas.drawCircle(p, max(4.0, bw / 2 + 2.5), Paint()..color = const Color(0xFF140A1E));
      canvas.drawCircle(p, max(3.0, bw / 2 + 1.5), Paint()..color = kNowDot);
    }

    // ── тонка червона стрілка
    if (fv != null) {
      final a = a0 + sw * fv;
      final d = Offset(cos(a), sin(a)), nn = Offset(-sin(a), cos(a));
      final len = r * 0.93, half = max(2.0, r * 0.03), tail = r * 0.06;
      final tip = c + d * len, b1 = c + nn * half - d * tail, b2 = c - nn * half - d * tail;
      Path tri(Offset o) => Path()
        ..moveTo(tip.dx + o.dx, tip.dy + o.dy)
        ..lineTo(b1.dx + o.dx, b1.dy + o.dy)
        ..lineTo(b2.dx + o.dx, b2.dy + o.dy)
        ..close();
      canvas.drawPath(tri(const Offset(2, 2)), Paint()..color = const Color(0xAA04070E));
      canvas.drawPath(tri(Offset.zero), Paint()..color = const Color(0xFFD63031));
    }
    final hub = max(4.0, r * 0.04);
    canvas.drawCircle(c, hub + 2, Paint()..color = const Color(0xFF1E0C0E));
    canvas.drawCircle(c, hub, Paint()
      ..color = const Color(0xFFF05A5A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);

    // ── число над віссю, одиниця під віссю, статус унизу між «ногами» шкали
    final numStr = m.fmt(v);
    var nfs = max(14.0, r * 0.3);
    tp.text = TextSpan(text: numStr, style: TextStyle(color: Colors.white, fontSize: nfs, fontWeight: FontWeight.w700, height: 1));
    tp.layout();
    if (tp.width > r * 0.85) {
      nfs *= r * 0.85 / tp.width;
      tp.text = TextSpan(text: numStr, style: TextStyle(color: Colors.white, fontSize: nfs, fontWeight: FontWeight.w700, height: 1));
      tp.layout();
    }
    tp.paint(canvas, Offset(c.dx - tp.width / 2, c.dy - r * 0.3 - tp.height / 2));
    final unit = m.unit.isEmpty ? 'індекс' : m.unit;
    tp.text = TextSpan(text: unit, style: TextStyle(color: const Color(0xFFB4C0D3), fontSize: max(9.0, min(16.0, r * 0.12)), fontWeight: FontWeight.w600));
    tp.layout();
    tp.paint(canvas, Offset(c.dx - tp.width / 2, c.dy + r * 0.24 - tp.height / 2));

    final zi = m.zone(v);
    final status = bandLabel ?? (zi != null ? zoneNames[zi] : null);
    if (status != null) {
      final col = bandLabel != null ? (labelColor ?? kRangeLong) : zoneColors[zi!];
      final fs = max(9.0, min(14.0, r * 0.11));
      final tc = bandLabel != null ? (labelColor ?? const Color(0xFF8FB8FF)) : col;
      tp.text = TextSpan(text: status, style: TextStyle(color: tc, fontSize: fs, fontWeight: FontWeight.w700));
      tp.layout(maxWidth: r * 1.2);
      final cy = c.dy + r * 0.62;
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(c.dx, cy), width: tp.width + fs * 1.2, height: tp.height + 2),
              Radius.circular(tp.height)),
          Paint()..color = col.withValues(alpha: 0.2));
      tp.paint(canvas, Offset(c.dx - tp.width / 2, cy - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(_ScanPainter o) =>
      o.v != v ||
      o.lo != lo ||
      o.hi != hi ||
      o.step != step ||
      o.ranges != ranges ||
      o.bandLabel != bandLabel ||
      o.labelColor != labelColor;
}
