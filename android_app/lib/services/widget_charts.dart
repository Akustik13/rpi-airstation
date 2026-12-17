import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../ui/common.dart' show zoneBands, bandColor, metricByKey;

/// Міні-графіки для віджетів (малюються в Dart → PNG, віджет показує картинку).
/// Працює й у фоновій задачі: лише чистий Dart, без Flutter-рендерингу.

img.Color _c(int r, int g, int b, [int a = 255]) => img.ColorRgba8(r, g, b, a);

/// Прямокутник без змішування з прозорим тлом (інакше напівпрозорі кольори темніють).
void _box(img.Image im, int x1, int y1, int x2, int y2, img.Color c) {
  for (var y = max(0, y1); y < min(im.height, y2); y++) {
    for (var x = max(0, x1); x < min(im.width, x2); x++) {
      im.setPixel(x, y, c);
    }
  }
}

/// Погодинна температура (наступні ~24 год): крива з заливкою, підписи t° кожні 3 год,
/// години знизу, блакитні стовпчики — ймовірність опадів.
/// [hours] — (час, t°, ймовірність опадів %).
Uint8List tempChart(List<(DateTime, double, int?)> hours, {int w = 720, int h = 170}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  if (hours.length < 2) return img.encodePng(im);
  final ts = hours.map((e) => e.$2).toList();
  final lo = ts.reduce(min), hi = ts.reduce(max);
  final span = max(hi - lo, 2.0);
  const top = 30, bottom = 28, padX = 18;
  final ch = h - top - bottom;
  double x(int i) => padX + i * (w - 2 * padX) / (hours.length - 1);
  double y(double t) => top + (1 - (t - lo) / span) * ch;

  // опади — стовпчики знизу
  final bw = max(2, ((w - 2 * padX) / hours.length * 0.6).round());
  for (final (i, (_, _, pop)) in hours.indexed) {
    if (pop == null || pop < 10) continue;
    final bh = (pop / 100 * ch * 0.55).round();
    _box(im, (x(i) - bw / 2).round(), h - bottom - bh, (x(i) + bw / 2).round(), h - bottom, _c(147, 197, 253, 170));
  }
  // заливка під кривою
  for (var px = padX; px < w - padX; px++) {
    final f = (px - padX) / (w - 2 * padX) * (hours.length - 1);
    final i = f.floor().clamp(0, hours.length - 2);
    final t = ts[i] + (ts[i + 1] - ts[i]) * (f - i);
    final yy = y(t).round();
    for (var py = yy; py < h - bottom; py++) {
      final a = (110 * (1 - (py - yy) / (h - bottom - yy + 1))).round();
      if (im.getPixel(px, py).a == 0) im.setPixel(px, py, _c(255, 236, 179, a));
    }
  }
  // крива
  for (var i = 0; i < hours.length - 1; i++) {
    img.drawLine(
      im,
      x1: x(i).round(),
      y1: y(ts[i]).round(),
      x2: x(i + 1).round(),
      y2: y(ts[i + 1]).round(),
      color: _c(255, 214, 102),
      thickness: 3,
      antialias: true,
    );
  }
  // підписи
  final font = img.arial14;
  final step = hours.length > 30 ? 6 : 3; // 2 доби — підпис кожні 6 год
  for (var i = 0; i < hours.length; i += step) {
    final (t, v, _) = hours[i];
    img.fillCircle(im, x: x(i).round(), y: y(v).round(), radius: 4, color: _c(255, 255, 255));
    final s = '${v.round()}';
    img.drawString(
      im,
      s,
      font: font,
      x: (x(i) - s.length * 4).round(),
      y: max(0, y(v).round() - 22),
      color: _c(255, 255, 255),
    );
    final hs = t.hour.toString().padLeft(2, '0');
    img.drawString(im, hs, font: font, x: (x(i) - 8).round(), y: h - bottom + 8, color: _c(220, 230, 240, 200));
  }
  return img.encodePng(im);
}

/// Колір рівня Kp: спокійно / збурено / буря / сильна буря.
img.Color kpColor(double kp) => kp >= 7
    ? _c(217, 70, 239)
    : kp >= 6
    ? _c(239, 68, 68)
    : kp >= 5
    ? _c(249, 115, 22)
    : kp >= 4
    ? _c(250, 204, 21)
    : _c(52, 211, 153);

/// Kp: стовпчики за останню добу (по 3 год) + прогноз максимумів на наступні дні (прозоріші),
/// пунктир на Kp 5 — межа бурі.
/// Kp: минулі 3-годинні значення (суцільні) + прогноз — по 3 год ([next], якщо станція дала slots)
/// або максимум по днях ([days]); біла лінія з трикутником — де ми зараз у часі.
Uint8List kpChart(
  List<(DateTime, double)> hist,
  List<(String, double)> days, {
  List<(DateTime, double)> next = const [],
  DateTime? now,
  int w = 720,
  int h = 170,
}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  final fut = next.isNotEmpty;
  final n = hist.length + (fut ? next.length : days.length);
  if (n == 0) return img.encodePng(im);
  const top = 24, bottom = 26, padX = 10, maxKp = 9.0;
  final ch = h - top - bottom;
  final slot = (w - 2 * padX) / n;
  final bw = max(6, (slot * 0.68).round());
  int yv(double k) => (top + (1 - k / maxKp) * ch).round();
  // межа бурі
  for (var px = padX; px < w - padX; px += 12) {
    img.drawLine(
      im,
      x1: px,
      y1: yv(5),
      x2: min(px + 6, w - padX),
      y2: yv(5),
      color: _c(255, 255, 255, 90),
      thickness: 1,
    );
  }
  final font = img.arial14;
  void bar(int i, double k, String label, bool forecast) {
    final cx = (padX + slot * (i + 0.5)).round();
    final col = kpColor(k);
    if (forecast) {
      // прогноз — світліший стовпчик з рамкою
      int mix(num v) => (v + (255 - v) * 0.45).round();
      _box(im, cx - bw ~/ 2, yv(max(k, 0.3)), cx + bw ~/ 2, h - bottom, _c(mix(col.r), mix(col.g), mix(col.b), 150));
      img.drawRect(
        im,
        x1: cx - bw ~/ 2,
        y1: yv(max(k, 0.3)),
        x2: cx + bw ~/ 2,
        y2: h - bottom,
        color: col,
        thickness: 2,
      );
    } else {
      img.fillRect(im, x1: cx - bw ~/ 2, y1: yv(max(k, 0.3)), x2: cx + bw ~/ 2, y2: h - bottom, color: col, radius: 4);
    }
    final s = k.toStringAsFixed(k >= 9.95 ? 0 : 1);
    img.drawString(im, s, font: font, x: cx - s.length * 4, y: max(0, yv(max(k, 0.3)) - 18), color: _c(255, 255, 255));
    img.drawString(im, label, font: font, x: cx - label.length * 4, y: h - bottom + 7, color: _c(220, 230, 240, 200));
  }

  for (final (i, (t, k)) in hist.indexed) {
    bar(i, k, t.hour.toString().padLeft(2, '0'), false);
  }
  if (fut) {
    for (final (j, (t, k)) in next.indexed) {
      bar(hist.length + j, k, t.hour.toString().padLeft(2, '0'), true);
    }
  } else {
    for (final (j, (d, k)) in days.indexed) {
      bar(hist.length + j, k, d, true);
    }
  }
  // «зараз»: усередині останнього минулого інтервалу (кожен стовпчик = 3 год від його часу)
  final t = now ?? DateTime.now();
  double pos = hist.length.toDouble();
  if (hist.isNotEmpty) {
    final f = t.difference(hist.last.$1).inMinutes / 180;
    pos = hist.length - 1 + f.clamp(0.0, 1.0);
  }
  final nx = (padX + slot * pos).round();
  for (var y = top - 6; y < h - bottom; y += 2) {
    _box(im, nx - 1, y, nx + 1, y + 1, _c(255, 255, 255, 230));
  }
  img.fillPolygon(
    im,
    vertices: [img.Point(nx - 8, top - 14), img.Point(nx + 8, top - 14), img.Point(nx, top - 4)],
    color: _c(255, 255, 255),
  );
  return img.encodePng(im);
}

/// Зони для лінійного графіка: (від, до, колір) — фонові смуги (зелена норма, жовта, червона).
typedef Zone = (double, double, img.Color);

List<Zone> zonesFor(String key) => [
  for (final (a, b, l) in zoneBands(key))
    (
      a,
      b,
      () {
        final c = bandColor(l);
        return _c((c.r * 255).round(), (c.g * 255).round(), (c.b * 255).round(), 70);
      }(),
    ),
];

/// Лінійний графік за добу з кольоровими зонами, крапкою «зараз» і підписами годин.
Uint8List lineChart(
  List<(DateTime, double)> pts, {
  List<Zone> zones = const [],
  int w = 720,
  int h = 150,
  int decimals = 0,
}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  if (pts.length < 2) return img.encodePng(im);
  final vs = pts.map((e) => e.$2).toList();
  var lo = vs.reduce(min), hi = vs.reduce(max);
  final pad = max((hi - lo) * 0.15, decimals > 0 ? 0.5 : 5.0);
  lo -= pad;
  hi += pad;
  const top = 8, bottom = 22, padX = 6, right = 56;
  final ch = h - top - bottom;
  final t0 = pts.first.$1.millisecondsSinceEpoch, t1 = pts.last.$1.millisecondsSinceEpoch;
  double x(DateTime t) => padX + (t.millisecondsSinceEpoch - t0) / max(1, t1 - t0) * (w - padX - right);
  double y(double v) => top + (1 - (v - lo) / (hi - lo)) * ch;
  // зони
  for (final (a, b, c) in zones) {
    final y1 = y(min(b, hi)).round(), y2 = y(max(a, lo)).round();
    if (y2 <= top || y1 >= h - bottom) continue;
    _box(im, padX, max(top, y1), w - right, min(h - bottom, y2), c);
  }
  // лінія
  for (var i = 0; i < pts.length - 1; i++) {
    img.drawLine(
      im,
      x1: x(pts[i].$1).round(),
      y1: y(pts[i].$2).round(),
      x2: x(pts[i + 1].$1).round(),
      y2: y(pts[i + 1].$2).round(),
      color: _c(255, 255, 255),
      thickness: 3,
      antialias: true,
    );
  }
  final last = pts.last;
  img.fillCircle(im, x: x(last.$1).round(), y: y(last.$2).round(), radius: 6, color: _c(255, 255, 255));
  // мін/макс праворуч
  final font = img.arial14;
  String f(double v) => v.toStringAsFixed(decimals);
  final mx = vs.reduce(max), mn = vs.reduce(min);
  img.drawString(im, f(mx), font: font, x: w - right + 8, y: y(mx).round() - 8, color: _c(255, 255, 255));
  img.drawString(im, f(mn), font: font, x: w - right + 8, y: y(mn).round() - 8, color: _c(220, 230, 240, 200));
  // години
  var t = DateTime(pts.first.$1.year, pts.first.$1.month, pts.first.$1.day, pts.first.$1.hour + 1);
  while (t.isBefore(last.$1)) {
    if (t.hour % 6 == 0) {
      final s = t.hour.toString().padLeft(2, '0');
      img.drawString(im, s, font: font, x: x(t).round() - 8, y: h - bottom + 5, color: _c(220, 230, 240, 200));
    }
    t = t.add(const Duration(hours: 1));
  }
  return img.encodePng(im);
}


/// Кільцева шкала 270° для віджета (як на станції): кольорові зони, заповнено до значення, біла мітка.
/// Числа віджет пише поверх (TextView), тут лише графіка.
Uint8List ringGauge(String key, double? v, {int size = 300}) {
  final im = img.Image(width: size, height: size, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  final m = metricByKey(key);
  final sc = m?.scale ?? const [0.0, 100.0];
  final lo = sc[0], hi = sc[1];
  final bands = zoneBands(key);
  final cx = size / 2, cy = size / 2;
  final rOut = size / 2 - 6, rIn = rOut - size * 0.09;
  const start = 135.0, sweep = 270.0;
  final frac = v == null ? -1.0 : ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
  img.Color colAt(double val, bool filled) {
    var c = const _Rgb(0x94, 0xA3, 0xB8);
    for (final (a, b, l) in bands) {
      if (val >= a && val <= b) {
        final k = bandColor(l);
        c = _Rgb((k.r * 255).round(), (k.g * 255).round(), (k.b * 255).round());
        break;
      }
    }
    return _c(c.r, c.g, c.b, filled ? 255 : 70);
  }

  for (var y = 0; y < size; y++) {
    for (var x = 0; x < size; x++) {
      final dx = x + 0.5 - cx, dy = y + 0.5 - cy;
      final r = sqrt(dx * dx + dy * dy);
      if (r < rIn - 1 || r > rOut + 1) continue;
      var ang = atan2(dy, dx) * 180 / pi; // 0 = праворуч, за годинниковою
      if (ang < 0) ang += 360;
      var t = (ang - start) % 360;
      if (t > sweep) continue;
      final f = t / sweep;
      final c = colAt(lo + f * (hi - lo), f <= frac);
      // м'які краї
      final edge = min(r - (rIn - 1), (rOut + 1) - r).clamp(0.0, 1.0);
      im.setPixel(x, y, _c(c.r.toInt(), c.g.toInt(), c.b.toInt(), (c.a * edge).round()));
    }
  }
  if (frac >= 0) {
    final a = (start + frac * sweep) * pi / 180;
    final rm = (rIn + rOut) / 2;
    img.fillCircle(im, x: (cx + rm * cos(a)).round(), y: (cy + rm * sin(a)).round(), radius: (size * 0.06).round(),
        color: _c(255, 255, 255));
  }
  return img.encodePng(im);
}

class _Rgb {
  const _Rgb(this.r, this.g, this.b);
  final int r, g, b;
}
