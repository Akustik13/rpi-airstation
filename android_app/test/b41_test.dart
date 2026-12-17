import 'dart:io';

import 'package:airstation_app/services/home_widget_sync.dart';
import 'package:airstation_app/services/weather_widget.dart';
import 'package:airstation_app/services/widget_charts.dart';
import 'package:airstation_app/station.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('history: station 6.84 applies sensor correction itself, older one — app adds cal_<key>', () {
    expect(Station.historyOffset({'pts': [], 'cal': -1.2}, 'temperature', {'cal_temperature': '-1.2'}), 0);
    expect(Station.historyOffset({'pts': []}, 'temperature', {'cal_temperature': '-1.2'}), -1.2);
    expect(Station.historyOffset({'pts': []}, 'co2', {}), 0);
    // стара станція без cal_*: оцінка за «зараз» мінус остання сира точка
    final now = DateTime(2026, 12, 17, 12);
    final ts = now.millisecondsSinceEpoch / 1000 - 1800;
    final pts = {
      'pts': [
        [ts, 28.4],
      ],
    };
    expect(Station.historyOffset(pts, 'temperature', {}, current: 22.1, now: now), closeTo(-6.3, 0.01));
    expect(Station.historyOffset(pts, 'temperature', {}, current: 28.2, now: now), 0); // у межах шуму
    expect(Station.historyOffset(pts, 'co2', {}, current: 500, now: now), 0); // швидка величина — не чіпаємо
    expect(Station.historyOffset(pts, 'temperature', {}, current: 22.1, now: now.add(const Duration(hours: 5))), 0);
  });

  test('air widget tiles: level text and colour', () {
    final t = HomeWidgetSync.tiles({'co2': 1300, 'temperature': 22.0, 'humidity': 75, 'pm2_5': 4.2, 'nox_index': 1});
    expect(t['w_co2_lvl'], 'погано');
    expect(t['w_t_lvl'], 'комфорт');
    expect(t['w_h_lvl'], 'дуже волого');
    expect(t['w_voc_name'], 'NOx');
    expect(t['w_pm'], '4.2');
    expect(t['w_co2_col'], startsWith('#'));
    expect(t['w_co2_col']!.length, 7);
    final e = HomeWidgetSync.tiles({});
    expect(e['w_t_lvl'], '');
    expect(e['w_t_col'], '#94A3B8');
  });

  test('ring gauge and Kp chart with "now" marker render', () {
    final ring = img.decodePng(ringGauge('co2', 950))!;
    expect(ring.width, 300);
    expect(img.decodePng(ringGauge('co2', null))!.width, 300);
    final now = DateTime(2026, 12, 17, 10);
    final s = now.millisecondsSinceEpoch ~/ 1000;
    final astro = {
      'hist': [
        for (var i = 7; i >= 0; i--) [s - 3600 - i * 10800, 2.0 + (i % 3)],
      ],
      'days': [
        {
          'date': '2026-12-17',
          'max': 5.3,
          'slots': [
            for (var i = 0; i < 10; i++) {'ts': s + 3600 + i * 10800, 'kp': 3.0 + (i % 4)},
          ],
        },
      ],
    };
    final next = WeatherSync.stormNext(astro, at: now);
    expect(next.length, 8);
    final (hist, days) = WeatherSync.stormSeries(astro, at: now);
    final png = kpChart(hist, days, next: next, now: now);
    // «зараз» за часом: виміри до 07:00, прогноз з 08:00 → 10:00 у другому прогнозному стовпчику
    final times = [
      DateTime(2026, 12, 17, 4),
      DateTime(2026, 12, 17, 7),
      DateTime(2026, 12, 17, 10),
      DateTime(2026, 12, 17, 13),
    ];
    expect(nowPos(times, DateTime(2026, 12, 17, 12, 30)), closeTo(2.83, 0.01));
    expect(nowPos(times, DateTime(2026, 12, 17, 2)), 0);
    expect(nowPos(times, DateTime(2026, 12, 17, 20)), 4);
    expect(img.decodePng(png)!.width, 720);
    final out = Platform.environment['WIDGET_PNG_OUT'];
    if (out != null) {
      File('$out/ring.png').writeAsBytesSync(ringGauge('co2', 950));
      File('$out/kp_now.png').writeAsBytesSync(png);
    }
  });
}
