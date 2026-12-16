import 'dart:typed_data';

import 'package:airstation_app/services/exif_lite.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart' show debugPrint;

void main() {
  test('EXIF: дата, GPS і камера переживають зменшення', () {
    final jpeg = img.encodeJpg(img.Image(width: 64, height: 48), quality: 80);
    final e = PhotoExif(taken: DateTime(2023, 12, 16, 14, 3, 22), lat: 48.2915, lon: -24.5612, make: 'samsung', model: 'SM-S918B');
    final out = withExif(Uint8List.fromList(jpeg), e);
    final back = readPhotoExif(out);
    debugPrint('$back');
    expect(back.taken, DateTime(2023, 12, 16, 14, 3, 22));
    expect(back.lat, closeTo(48.2915, 1e-5));
    expect(back.lon, closeTo(-24.5612, 1e-5));
    expect(back.make, 'samsung');
    expect(back.model, 'SM-S918B');
    expect(img.decodeJpg(out), isNotNull);
    // повторно — старий APP1 замінюється, а не дублюється
    final twice = withExif(out, const PhotoExif(taken: null, lat: 1.5, lon: 2.5));
    final b2 = readPhotoExif(twice);
    expect(b2.taken, isNull);
    expect(b2.lat, closeTo(1.5, 1e-6));
    expect(twice.length, lessThan(out.length + 40));
    expect(e.toArgs()['taken'], '2023-12-16T14:03:22');
  });

  test('без EXIF — порожньо', () {
    final jpeg = img.encodeJpg(img.Image(width: 8, height: 8));
    expect(readPhotoExif(Uint8List.fromList(jpeg)).isEmpty, isTrue);
    expect(readPhotoExif(Uint8List.fromList([1, 2, 3])).isEmpty, isTrue);
  });
}
