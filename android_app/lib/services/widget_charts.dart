import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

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
  for (var i = 0; i < hours.length; i += 3) {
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
Uint8List kpChart(List<(DateTime, double)> hist, List<(String, double)> days, {int w = 720, int h = 170}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  final n = hist.length + days.length;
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
  for (final (j, (d, k)) in days.indexed) {
    bar(hist.length + j, k, d, true);
  }
  return img.encodePng(im);
}
