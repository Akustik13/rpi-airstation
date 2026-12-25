import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/batt_calc.dart';

/// Малюнок батарейки в спільному масштабі: [scale] — пікселів на міліметр, тож розміри можна порівняти на око.
class BattPicture extends StatelessWidget {
  const BattPicture(this.batt, {super.key, required this.scale});
  final CalcBatt batt;
  final double scale;

  static const _gap = 2.0; // між двома циліндрами, мм

  static Size sizeMm(CalcBatt b) =>
      b.coin ? Size(b.d, b.d * .5 + b.h) : Size(b.pair ? b.d * 2 + _gap : b.d, b.h);

  @override
  Widget build(BuildContext context) => Semantics(
        label: 'Батарейка ${batt.name}',
        image: true,
        child: CustomPaint(size: sizeMm(batt) * scale, painter: _BattPainter(batt, scale)),
      );
}

class _BattPainter extends CustomPainter {
  _BattPainter(this.b, this.scale);
  final CalcBatt b;
  final double scale;

  static const _steel = [Color(0xFF8D9192), Color(0xFFF3F4F3), Color(0xFF6D7273)];

  Paint _metal(Rect r, List<Color> c) =>
      Paint()..shader = LinearGradient(colors: c, stops: const [0, .3, 1]).createShader(r);

  void _text(Canvas c, String t, double size, Color color, {double dy = 0, double squash = 1}) {
    final p = TextPainter(
      text: TextSpan(text: t, style: TextStyle(fontSize: size, color: color, fontWeight: FontWeight.w600)),
      textDirection: TextDirection.ltr,
    )..layout();
    c.save();
    c.scale(1, squash);
    p.paint(c, Offset(-p.width / 2, dy - p.height / 2));
    c.restore();
    p.dispose();
  }

  @override
  void paint(Canvas c, Size size) {
    c.scale(scale);
    if (b.coin) {
      _coin(c);
    } else {
      _cell(c, 0, false);
      if (b.pair) _cell(c, b.d + BattPicture._gap, true);
    }
  }

  void _coin(Canvas c) {
    final d = b.d, ry = d * .25;
    final top = Rect.fromLTWH(0, 0, d, ry * 2);
    final side = Path()
      ..moveTo(0, ry)
      ..lineTo(0, ry + b.h)
      ..arcTo(top.translate(0, b.h), pi, -pi, false)
      ..lineTo(d, ry)
      ..close();
    c.drawPath(side, _metal(Rect.fromLTWH(0, 0, d, ry * 2 + b.h), _steel));
    // прокладка між плюсом і мінусом
    c.drawArc(top.translate(0, b.h * .72), 0, pi, false,
        Paint()..style = PaintingStyle.stroke..strokeWidth = .35..color = const Color(0xFF3A3E3F));
    c.drawOval(
        top,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFFBFBFA), Color(0xFFC9CDCD), Color(0xFFE9EBEA)],
          ).createShader(top));
    c.drawOval(top.deflate(d * .05),
        Paint()..style = PaintingStyle.stroke..strokeWidth = .25..color = const Color(0xFF9DA2A2));
    c.save();
    c.translate(d / 2, ry);
    const ink = Color(0xFF4B5051);
    _text(c, '+', d * .22, ink, dy: -d * .2, squash: .55);
    _text(c, b.name, d * .17, ink, dy: d * .07, squash: .55);
    _text(c, '3 V', d * .12, ink, dy: d * .26, squash: .55);
    c.restore();
  }

  void _cell(Canvas c, double x, bool flip) {
    final d = b.d, h = b.h, ry = d * .13, nub = h * .03 + .7;
    final er = !b.pair;
    c.save();
    c.translate(x, 0);
    c.save();
    if (flip) {
      c.translate(d / 2, h / 2);
      c.rotate(pi);
      c.translate(-d / 2, -h / 2);
    }
    final all = Rect.fromLTWH(0, 0, d, h);
    c.drawRRect(RRect.fromLTRBR(d * .33, 0, d * .67, nub + ry, const Radius.circular(.6)), _metal(all, _steel));
    Path body(double to) => Path()
      ..moveTo(0, nub + ry)
      ..arcTo(Rect.fromLTWH(0, nub, d, ry * 2), pi, pi, false)
      ..lineTo(d, to)
      ..arcTo(Rect.fromLTWH(0, to - ry, d, ry * 2), 0, pi, false)
      ..close();
    c.drawPath(body(h - ry), _metal(all, er
        ? const [Color(0xFFCFCAC4), Colors.white, Color(0xFFA9A39C)]
        : const [Color(0xFF26211F), Color(0xFF5A514C), Color(0xFF1A1514)]));
    c.drawPath(body(h * (er ? .16 : .3)), _metal(all, er
        ? const [Color(0xFF5D2A13), Color(0xFFA5522B), Color(0xFF45200F)]
        : const [Color(0xFFA55327), Color(0xFFF0B28D), Color(0xFF8B431D)]));
    c.restore();
    c.translate(d / 2, h * (flip ? .36 : .62));
    c.rotate(-pi / 2);
    _text(c, er ? b.name : b.name.substring(4), min(d * .3, h * .13), er ? const Color(0xFF1B1613) : Colors.white);
    c.restore();
  }

  @override
  bool shouldRepaint(_BattPainter o) => o.b != b || o.scale != scale;
}
