import 'package:airstation_app/services/photo_send.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('зменшення фото без «сходинок»: дрібна шахівниця стає рівним сірим', () async {
    // 2560×1440, клітинка 1 px — найгірший випадок для nearest
    final im = img.Image(width: 2560, height: 1440);
    for (var y = 0; y < 1440; y++) {
      for (var x = 0; x < 2560; x++) {
        final v = (x + y).isEven ? 255 : 0;
        im.setPixelRgb(x, y, v, v, v);
      }
    }
    final out = img.decodeJpg(await prepareJpeg(img.encodePng(im)))!;
    expect(out.width, 1280);
    var dev = 0.0;
    for (var i = 0; i < 200; i++) {
      final p = out.getPixel(100 + i * 5, 300 + i);
      dev += (p.r - 128).abs();
    }
    expect(dev / 200, lessThan(30)); // nearest дав би ~128 (чорне/біле)
  });
}
