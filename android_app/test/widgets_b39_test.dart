import 'package:airstation_app/services/home_widget_sync.dart';
import 'package:airstation_app/services/photo_today.dart';
import 'package:airstation_app/services/widget_charts.dart';
import 'package:airstation_app/services/widget_prefs.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('zone bands: CO₂ follows station zones, temperature has cold/comfort/hot', () {
    final co2 = zoneBands('co2');
    expect(co2.map((b) => b.$3), [0, 1, 2, 3]);
    expect(co2[1].$1, 800);
    expect(bandOf('co2', 900)!.$3, 1);
    expect(bandName('co2', bandOf('co2', 2500)!.$3), 'дуже погано');
    expect(bandName('temperature', bandOf('temperature', 22)!.$3), 'комфорт');
    expect(zoneBands('pressure'), isEmpty);
    expect(zonesFor('humidity').length, 5);
  });

  test('lineChart renders PNG with zones', () {
    final t0 = DateTime(2026, 12, 16, 0);
    final pts = [for (var i = 0; i < 24; i++) (t0.add(Duration(hours: i)), 600.0 + i * 40)];
    final png = lineChart(pts, zones: zonesFor('co2'));
    final im = img.decodePng(png)!;
    expect(im.width, 720);
    expect(im.height, 150);
    expect(img.decodePng(lineChart(pts.take(1).toList()))!.width, 720); // одна точка — порожня картинка
  });

  test('air log merges station day + own points, trims 24 h, trend arrows', () {
    final now = DateTime(2026, 12, 16, 12);
    final s = now.millisecondsSinceEpoch / 1000;
    final day = {
      'co2': [
        for (var i = 24; i >= 1; i--) [s - i * 3600, 700.0],
      ],
    };
    var log = HomeWidgetSync.mergeLog({}, {'co2': 900, 'temperature': 21.5}, day: day, now: now);
    expect(log['co2']!.length, 24); // найстаріша (рівно 24 год тому) відкинута + зараз
    expect(log['co2']!.last[1], 900);
    expect(log['temperature']!.length, 1);
    // через 2 хв — замінює останню, не додає
    log = HomeWidgetSync.mergeLog(log, {'co2': 950}, now: now.add(const Duration(minutes: 2)));
    expect(log['co2']!.length, 24);
    expect(log['co2']!.last[1], 950);
    expect(HomeWidgetSync.trend(log['co2'], 30), '↑');
    expect(
      HomeWidgetSync.trend([
        [s, 1],
        [s + 3600, 1.1],
      ], 0.3),
      '',
    );
    expect(HomeWidgetSync.chartLabel('co2', log['co2']!), 'CO₂ за добу · 700–950 ppm');
  });

  test('memory widget: rotation index and slides', () {
    expect(PhotoToday.widgetIndex(idx: 0, t0: 0, now: 0, rotMin: 60, n: 5), 0);
    expect(PhotoToday.widgetIndex(idx: 1, t0: 0, now: 3 * 3600000 + 5, rotMin: 60, n: 5), 4);
    expect(PhotoToday.widgetIndex(idx: 4, t0: 0, now: 2 * 3600000, rotMin: 60, n: 5), 1);
    expect(PhotoToday.widgetIndex(idx: 2, t0: 0, now: 99 * 3600000, rotMin: 0, n: 5), 2);
    final a = DayAlbum(
      date: '2026-12-16',
      sections: const [
        DaySection(id: 'a', title: 'Новий рік', when: '2024', photos: ['x.jpg', 'y.jpg']),
        DaySection(id: 'b', title: 'З фоторамки', photos: ['z.jpg']),
      ],
      files: const {'x.jpg': '/f/x', 'z.jpg': '/f/z'},
    );
    final w = PhotoToday.widgetSlides(a);
    expect(w.map((e) => e.$1), ['/f/x', '/f/z']);
    expect(w[1].$2, '✨ З фоторамки');
    expect(w[0].$3, '2024 · 1 / 3');
    expect(PhotoToday.photoIndexOfSlide(a, 1), 2);
  });

  test('widget launch links', () {
    expect(decodeWidgetLaunch(Uri.parse('airstation://morning?i=3')), (page: 'morning', index: 3));
    expect(decodeWidgetLaunch(Uri.parse('airstation://morning')), (page: 'morning', index: 0));
    expect(decodeWidgetLaunch(Uri.parse('airstation://astro'))?.page, 'astro');
    expect(decodeWidgetLaunch(Uri.parse('airstation://pair?v=1')), isNull);
  });
}
