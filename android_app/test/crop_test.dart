import 'package:airstation_app/services/photo_send.dart';
import 'package:airstation_app/ui/frame_preview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('copyRotate 90 — за годинниковою (як RotatedBox)', () {
    final im = img.Image(width: 2, height: 1);
    im.setPixelRgb(0, 0, 255, 0, 0); // лівий — червоний
    final r = img.copyRotate(im, angle: 90);
    expect(r.width, 1);
    expect(r.getPixel(0, 0).r, 255); // за годинниковою лівий край стає верхнім
  });

  test('кадр 16:9 → рівно 1280×720, з правильної частини', () async {
    // 3200×1800: ліва половина червона, права синя
    final im = img.Image(width: 3200, height: 1800);
    img.fillRect(im, x1: 0, y1: 0, x2: 1599, y2: 1799, color: img.ColorRgb8(255, 0, 0));
    img.fillRect(im, x1: 1600, y1: 0, x2: 3199, y2: 1799, color: img.ColorRgb8(0, 0, 255));
    final raw = img.encodeJpg(im);
    final out = img.decodeJpg(await cropJpeg(raw, 0, 2, 0.1, 0.5))!;
    expect(out.width, 1280);
    expect(out.height, 720);
    expect(out.getPixel(640, 360).r, greaterThan(200)); // зум ×2 у лівій частині — червоне
  });

  test('центр не виходить за межі', () {
    final c = clampCrop(1600, 900, const Crop(z: 2, cx: 0, cy: 1));
    expect(c.cx, 0.25);
    expect(c.cy, 0.75);
  });
}
