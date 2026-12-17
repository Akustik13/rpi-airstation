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

/// Погодинна температура: крива з заливкою, підписи t° кожні 3–6 год, години знизу,
/// блакитні стовпчики — ймовірність опадів. З [now]: минуле — на світлішому тлі, пунктир і плашка з часом — «зараз».
/// [hours] — (час, t°, ймовірність опадів %).
Uint8List tempChart(List<(DateTime, double, int?)> hours, {int w = 720, int h = 170, DateTime? now}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  if (hours.length < 2) return img.encodePng(im);
  final ts = hours.map((e) => e.$2).toList();
  final lo = ts.reduce(min), hi = ts.reduce(max);
  final span = max(hi - lo, 2.0);
  const top = 40, bottom = 34, padX = 22;
  final ch = h - top - bottom;
  double x(int i) => padX + i * (w - 2 * padX) / (hours.length - 1);
  double y(double t) => top + (1 - (t - lo) / span) * ch;

  // «зараз»: позиція за часом між першою й останньою точкою
  final t0 = hours.first.$1, t1 = hours.last.$1;
  int? nowX;
  if (now != null && now.isAfter(t0) && now.isBefore(t1)) {
    nowX = (padX + now.difference(t0).inMinutes / max(1, t1.difference(t0).inMinutes) * (w - 2 * padX)).round();
    _box(im, padX, 0, nowX, h - bottom, _c(255, 255, 255, 26));
  }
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
  if (nowX != null) _nowLine(im, nowX, 0, h - bottom);
  // підписи
  final font = img.arial24; // крупно: на віджеті картинка стискається
  final step = hours.length > 30 ? 6 : 3; // 2 доби — підпис кожні 6 год
  for (var i = 0; i < hours.length; i += step) {
    final (t, v, _) = hours[i];
    img.fillCircle(im, x: x(i).round(), y: y(v).round(), radius: 5, color: _c(255, 255, 255));
    final s = '${v.round()}';
    img.drawString(
      im,
      s,
      font: font,
      x: (x(i) - s.length * 7).round(),
      y: max(0, y(v).round() - 32),
      color: _c(255, 255, 255),
    );
    final hx = (x(i) - 13).round();
    final hs = t.hour.toString().padLeft(2, '0');
    img.drawString(im, hs, font: font, x: hx, y: h - bottom + 5, color: _c(235, 242, 250));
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
  // «зараз» — за справжнім часом: стовпчик i покриває [t_i, t_i + 3 год). Виміри NOAA запізнюються на кілька
  // годин, тож «зараз» часто вже серед прогнозних стовпчиків.
  final pos =
      nowPos([...hist.map((e) => e.$1), if (fut) ...next.map((e) => e.$1)], now ?? DateTime.now()) ??
      hist.length.toDouble();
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
  const top = 12, bottom = 30, padX = 6, right = 84;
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
  final font = img.arial24;
  String f(double v) => v.toStringAsFixed(decimals);
  final mx = vs.reduce(max), mn = vs.reduce(min);
  img.drawString(im, f(mx), font: font, x: w - right + 8, y: max(0, y(mx).round() - 12), color: _c(255, 255, 255));
  img.drawString(
    im,
    f(mn),
    font: font,
    x: w - right + 8,
    y: min(h - bottom - 24, y(mn).round() - 12),
    color: _c(235, 242, 250),
  );
  // години
  var t = DateTime(pts.first.$1.year, pts.first.$1.month, pts.first.$1.day, pts.first.$1.hour + 1);
  while (t.isBefore(last.$1)) {
    if (t.hour % 6 == 0) {
      final s = t.hour.toString().padLeft(2, '0');
      img.drawString(im, s, font: font, x: x(t).round() - 13, y: h - bottom + 3, color: _c(235, 242, 250));
    }
    t = t.add(const Duration(hours: 1));
  }
  return img.encodePng(im);
}

/// Стовпчики замість кривої (як барограф на станції): точки усереднюються в кошики по [binHours] год,
/// вирівняні по годиннику. З [zones] стовпчик фарбується в колір своєї зони (норма/увага/погано);
/// без зон — за зміною від попереднього: росте — бірюзовий, падає — помаранчевий, стоїть — білий.
/// Кошики після [now] (прогноз) — контуром, «зараз» — пунктир із трикутником, минуле — світліше тло.
/// Без зон над першим стовпчиком кожного відрізка росту/спаду/затишшя — стрілка ↑ ↓ →.
Uint8List barChart(
  List<(DateTime, double)> pts, {
  List<Zone> zones = const [],
  int binHours = 1,
  int w = 720,
  int h = 150,
  int decimals = 0,
  DateTime? now,
  double? eps,
  bool fromZero = false,
}) {
  final im = img.Image(width: w, height: h, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  final bins = binSeries(pts, binHours);
  if (bins.length < 2) return img.encodePng(im);
  final vs = bins.map((e) => e.$2).toList();
  final mx = vs.reduce(max), mn = vs.reduce(min);
  // [fromZero] — від нуля (для пилу видно «скільки»), інакше від мінімуму (видно зміну, як барограф)
  final pad = max((mx - mn) * 0.15, decimals > 0 ? 0.5 : 2.0);
  final lo = fromZero && mn >= 0 ? 0.0 : mn - pad * 2, hi = mx + pad;
  final top = zones.isEmpty ? 30 : 12; // без зон над стовпчиками — стрілки тренду
  const bottom = 30, padX = 6, right = 84;
  final ch = h - top - bottom;
  final t0 = bins.first.$1, n = bins.last.$1.difference(t0).inHours ~/ binHours + 1;
  final slot = (w - padX - right) / n;
  double y(double v) => top + (1 - (v - lo) / (hi - lo)) * ch;
  int xOf(DateTime t) => (padX + t.difference(t0).inMinutes / 60 / binHours * slot).round();
  // зони тонкими смугами на тлі
  for (final (a, b, c) in zones) {
    final y1 = y(min(b, hi)).round(), y2 = y(max(a, lo)).round();
    if (y2 <= top || y1 >= h - bottom) continue;
    _box(im, padX, max(top, y1), w - right, min(h - bottom, y2), _c(c.r.toInt(), c.g.toInt(), c.b.toInt(), 40));
  }
  // «зараз» у межах графіка: минуле ліворуч підсвічене світлішим тлом, прогноз праворуч — ні
  final end = bins.last.$1.add(Duration(hours: binHours));
  final nowIn = now != null && now.isAfter(t0) && now.isBefore(end.add(const Duration(minutes: 1)));
  final nowX = nowIn ? min(xOf(now), w - right) : null;
  if (nowX != null && bins.last.$1.isAfter(now!)) _box(im, padX, top - 6, nowX, h - bottom, _c(255, 255, 255, 26));
  final step = eps ?? (decimals > 0 ? 0.3 : 1.0);
  final gap = max(1, (slot * 0.18).round());
  final dirs = [for (var i = 1; i < bins.length; i++) _dir(bins[i].$2 - bins[i - 1].$2, step)];
  dirs.insert(0, dirs.first); // перший стовпчик — як наступний (попереднього немає)
  for (final (i, (t, v)) in bins.indexed) {
    final fut = now != null && t.isAfter(now);
    late img.Color col;
    if (zones.isNotEmpty) {
      final z = zones.where((e) => v >= e.$1 && v < e.$2).firstOrNull ?? zones.last;
      col = _c(z.$3.r.toInt(), z.$3.g.toInt(), z.$3.b.toInt(), 255);
    } else {
      col = switch (dirs[i]) {
        1 => _c(45, 212, 191),
        -1 => _c(251, 146, 60),
        _ => _c(255, 255, 255),
      };
    }
    final x1 = xOf(t) + gap ~/ 2;
    final x2 = max(x1 + 2, (x1 + slot - gap).round());
    final yv = y(v).round();
    if (fut) {
      // прогноз — контур зі слабкою заливкою
      _box(im, x1, yv, x2, h - bottom, _c(col.r.toInt(), col.g.toInt(), col.b.toInt(), 60));
      _box(im, x1, yv, x2, yv + 3, col);
      _box(im, x1, yv, x1 + 3, h - bottom, col);
      _box(im, x2 - 3, yv, x2, h - bottom, col);
    } else {
      _box(im, x1, yv, x2, h - bottom, col);
    }
  }
  if (nowX != null) _nowLine(im, nowX, 0, h - bottom);
  // стрілки тренду: над першим стовпчиком кожного відрізка, де напрям змінився (як позначки на барографі)
  if (zones.isEmpty) {
    for (var i = 0; i < bins.length; i++) {
      if (i > 0 && dirs[i] == dirs[i - 1]) continue;
      final cx = xOf(bins[i].$1) + (slot / 2).round();
      final col = switch (dirs[i]) {
        1 => _c(45, 212, 191),
        -1 => _c(251, 146, 60),
        _ => _c(255, 255, 255),
      };
      _arrow(im, cx, y(bins[i].$2).round() - 14, dirs[i], col);
    }
  }
  final font = img.arial24;
  String f(double v) => v.toStringAsFixed(decimals);
  img.drawString(im, f(mx), font: font, x: w - right + 8, y: max(0, y(mx).round() - 12), color: _c(255, 255, 255));
  img.drawString(
    im,
    f(mn),
    font: font,
    x: w - right + 8,
    y: min(h - bottom - 24, y(mn).round() - 12),
    color: _c(235, 242, 250),
  );
  // години: кожні 6 год (для 3-годинних кошиків — кожні 12)
  final every = binHours >= 3 ? 12 : 6;
  for (var t = t0; t.isBefore(end); t = t.add(const Duration(hours: 1))) {
    if (t.hour % every == 0) {
      final x = max(0, xOf(t) - 13);
      final s = t.hour.toString().padLeft(2, '0');
      img.drawString(im, s, font: font, x: x, y: h - bottom + 3, color: _c(235, 242, 250));
    }
  }
  return img.encodePng(im);
}

int _dir(double d, double step) => d > step ? 1 : (d < -step ? -1 : 0);

/// Пунктир «зараз» з маленьким трикутником угорі.
void _nowLine(img.Image im, int x, int y0, int y1) {
  for (var yy = y0 + 10; yy < y1; yy += 8) {
    _box(im, x - 1, yy, x + 2, yy + 4, _c(255, 255, 255));
  }
  for (var r = 0; r < 9; r++) {
    _box(im, x - 8 + r, y0 + r, x + 9 - r, y0 + r + 1, _c(255, 255, 255));
  }
}

/// Стрілка тренду з центром ([cx], [cy]): 1 — вгору, −1 — вниз, 0 — вправо (рівно). Висота ~18 px.
void _arrow(img.Image im, int cx, int cy, int dir, img.Color c) {
  if (dir == 0) {
    _box(im, cx - 10, cy - 2, cx + 2, cy + 2, c);
    for (var r = 0; r < 8; r++) {
      _box(im, cx + 2 + r, cy - 7 + r, cx + 3 + r, cy + 8 - r, c);
    }
    return;
  }
  // стебло
  if (dir > 0) {
    _box(im, cx - 2, cy - 1, cx + 2, cy + 9, c);
  } else {
    _box(im, cx - 2, cy - 9, cx + 2, cy + 1, c);
  }
  // вістря: трикутник шириною 17 px
  for (var r = 0; r < 9; r++) {
    final yy = dir > 0 ? cy - 9 + r : cy + 9 - r;
    _box(im, cx - r, yy, cx + r + 1, yy + 1, c);
  }
}

/// Середні по кошиках [binHours] год, вирівняних по годиннику (00, 03, 06… для 3 год). Порожні кошики пропущено.
List<(DateTime, double)> binSeries(List<(DateTime, double)> pts, int binHours) {
  final acc = <DateTime, (double, int)>{};
  for (final (t, v) in pts) {
    final k = DateTime(t.year, t.month, t.day, t.hour - t.hour % binHours);
    final (s, c) = acc[k] ?? (0.0, 0);
    acc[k] = (s + v, c + 1);
  }
  final keys = acc.keys.toList()..sort();
  return [for (final k in keys) (k, acc[k]!.$1 / acc[k]!.$2)];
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
    img.fillCircle(
      im,
      x: (cx + rm * cos(a)).round(),
      y: (cy + rm * sin(a)).round(),
      radius: (size * 0.06).round(),
      color: _c(255, 255, 255),
    );
  }
  return img.encodePng(im);
}

class _Rgb {
  const _Rgb(this.r, this.g, this.b);
  final int r, g, b;
}

/// Де «зараз» на ряду 3-годинних стовпчиків (у стовпчиках від лівого краю), null — якщо часів нема.
double? nowPos(List<DateTime> times, DateTime now) {
  if (times.isEmpty) return null;
  for (var i = 0; i < times.length; i++) {
    final end = i + 1 < times.length ? times[i + 1] : times[i].add(const Duration(hours: 3));
    if (!now.isBefore(times[i]) && now.isBefore(end)) {
      return i + now.difference(times[i]).inMinutes / max(1, end.difference(times[i]).inMinutes);
    }
  }
  return now.isBefore(times.first) ? 0 : times.length.toDouble();
}

// ───────────── Місяць з кратерами ─────────────

/// Моря видимого боку: кілька м'яких плям на кожне (x, y у радіусах диска, радіус, темнота).
const _maria = [
  (-0.30, -0.40, 0.24, 0.62), (-0.42, -0.30, 0.18, 0.55), // Море Дощів
  (0.10, -0.38, 0.17, 0.6), // Море Ясності
  (0.30, -0.12, 0.17, 0.6), (0.20, 0.02, 0.12, 0.5), // Море Спокою
  (0.68, -0.30, 0.11, 0.65), // Море Криз
  (0.55, 0.15, 0.12, 0.5), // Море Достатку
  (0.30, 0.30, 0.09, 0.45), // Море Нектару
  (-0.18, 0.28, 0.13, 0.45), // Море Хмар
  (-0.62, -0.10, 0.22, 0.55), (-0.70, 0.18, 0.16, 0.5), (-0.52, -0.42, 0.14, 0.45), // Океан Бур
  (-0.45, 0.42, 0.11, 0.42), // Море Вологості
  (-0.05, -0.60, 0.10, 0.4), // Море Холоду
];

/// Яскраві кратери з променями (x, y, радіус): Тихо, Коперник, Кеплер, Аристарх.
const _rayed = [(-0.10, 0.72, 0.05), (-0.27, -0.09, 0.045), (-0.55, -0.03, 0.03), (-0.68, -0.33, 0.025)];

double _hash(int x, int y) {
  var h = (x * 374761393 + y * 668265263) & 0x7fffffff;
  h = ((h ^ (h >> 13)) * 1274126177) & 0x7fffffff;
  return (h & 0xffff) / 65535.0;
}

double _vnoise(double x, double y) {
  final ix = x.floor(), iy = y.floor();
  final fx = x - ix, fy = y - iy;
  final ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy);
  final a = _hash(ix, iy), b = _hash(ix + 1, iy), c = _hash(ix, iy + 1), d = _hash(ix + 1, iy + 1);
  return a + (b - a) * ux + (c - a) * uy + (a - b - c + d) * ux * uy;
}

double _fbm(double x, double y) {
  var v = 0.0, amp = 0.5, f = 1.0;
  for (var o = 0; o < 4; o++) {
    v += amp * _vnoise(x * f, y * f);
    f *= 2.1;
    amp *= 0.5;
  }
  return v; // ~0..1
}

/// Дрібні кратери (сталий «випадковий» набір): більше в південних материках.
final List<(double, double, double)> _small = () {
  final out = <(double, double, double)>[];
  final rnd = Random(7);
  while (out.length < 70) {
    final x = rnd.nextDouble() * 2 - 1, y = rnd.nextDouble() * 2 - 1;
    if (x * x + y * y > 0.9) continue;
    if (y < 0.1 && rnd.nextDouble() < 0.55) continue; // північ — переважно моря
    out.add((x, y, 0.012 + pow(rnd.nextDouble(), 2.5) * 0.05));
  }
  return out;
}();

/// Місяць з морями й кратерами, освітлений за фазою [phase] (0 — молодик, 0.5 — повня; до 0.5 росте —
/// освітлений правий бік, як видно з північної півкулі). Темний бік ледь видно (попелясте світло).
Uint8List moonImage(double phase, {int size = 240}) {
  final im = img.Image(width: size, height: size, numChannels: 4);
  img.fill(im, color: _c(0, 0, 0, 0));
  final r = size / 2 - 2, cx = size / 2, cy = size / 2;
  final a = 2 * pi * phase;
  final sx = sin(a), sz = -cos(a); // напрям на Сонце (x праворуч, z до глядача)
  for (var py = 0; py < size; py++) {
    for (var px = 0; px < size; px++) {
      final x = (px + 0.5 - cx) / r, y = (py + 0.5 - cy) / r;
      final d2 = x * x + y * y;
      if (d2 > 1.02) continue;
      final z = sqrt(max(0.0, 1 - d2));
      // материки світлі з дрібною плямистістю, моря — м'які темні плями з рваними краями
      var alb = 0.80 + 0.16 * (_fbm(x * 9 + 3, y * 9 + 5) - 0.5);
      final edgeNoise = (_fbm(x * 6, y * 6) - 0.5) * 0.5;
      var mare = 0.0;
      for (final (mx, my, mr, dk) in _maria) {
        final dd = sqrt((x - mx) * (x - mx) + (y - my) * (y - my)) / mr + edgeNoise;
        mare = max(mare, dk * exp(-pow(dd, 4) * 0.9));
      }
      alb *= 1 - mare * 0.62;
      // кратери: темніше дно, світлий обідок з боку Сонця, темний — з тіньового
      var nx = x;
      for (final (kx, ky, kr) in [..._small, for (final c in _rayed) c]) {
        final dx = x - kx, dy = y - ky;
        final dd = sqrt(dx * dx + dy * dy) / kr;
        if (dd < 1.15) {
          final bowl = dd < 0.85 ? -0.10 : 0.08;
          alb += bowl * (1 - mare);
          // нахил стінки кратера змінює освітлення (видно рельєф біля термінатора)
          final slope = dd < 0.85 ? -0.6 : 0.6;
          nx += slope * dx / (kr * 3);
        }
      }
      for (final (kx, ky, kr) in _rayed) {
        final dx = x - kx, dy = y - ky;
        final dd = sqrt(dx * dx + dy * dy) / kr;
        if (dd > 1.1 && dd < 7) {
          final ang = atan2(dy, dx);
          final ray = pow(max(0.0, sin(ang * 9 + kx * 10)), 6).toDouble();
          alb += 0.10 * ray * (1 - dd / 7);
        }
        if (dd < 1.1) alb += 0.12;
      }
      alb = alb.clamp(0.18, 1.0);
      // освітлення: Ламберт + м'який термінатор, легке потемніння краю диска; попелясте світло на нічному боці
      final nz = z;
      final ndl = nx * sx + nz * sz;
      final ndlSmooth = x * sx + z * sz;
      final lit = ((ndlSmooth + 0.05) / 0.10).clamp(0.0, 1.0) * (0.35 + 0.65 * max(0.0, ndl).clamp(0.0, 1.0));
      final limb = 0.82 + 0.18 * z;
      final b = alb * limb * (0.06 + 0.94 * lit);
      final edge = ((1.02 - d2) / 0.04).clamp(0.0, 1.0);
      final v = (b * 255).round().clamp(0, 255);
      im.setPixel(px, py, _c(v, (v * 0.97).round(), (v * 0.90).round(), (255 * edge).round()));
    }
  }
  return img.encodePng(im);
}
