import 'package:airstation_app/services/widget_charts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('binSeries: середні по 3-годинних кошиках, вирівняних по годиннику', () {
    final b = binSeries([
      (DateTime(2026, 12, 17, 1, 10), 10.0),
      (DateTime(2026, 12, 17, 2, 50), 20.0),
      (DateTime(2026, 12, 17, 4), 7.0),
    ], 3);
    expect(b, [(DateTime(2026, 12, 17), 15.0), (DateTime(2026, 12, 17, 3), 7.0)]);
  });

  test('barChart: PNG потрібного розміру, зона в кольорі, порожньо при <2 кошиків', () {
    final t0 = DateTime(2026, 12, 16, 15);
    final pts = [for (var i = 0; i < 24 * 6; i++) (t0.add(Duration(minutes: 10 * i)), i < 60 ? 5.0 : 40.0)];
    final im = img.decodePng(barChart(pts, zones: zonesFor('pm2_5'), fromZero: true))!;
    expect((im.width, im.height), (720, 150));
    // останній стовпчик (40 мкг/м³) — не прозорий
    expect(im.getPixel(600, 115).a, 255);
    final p = [for (var i = 0; i < 54; i++) (t0.add(Duration(hours: i)), 1015.0 - i * 0.3)];
    expect(img.decodePng(barChart(p, binHours: 3, now: t0.add(const Duration(hours: 6))))!.width, 720);
    expect(img.decodePng(barChart([(t0, 1.0)]))!.getPixel(100, 100).a, 0);
  });
}
