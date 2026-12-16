import 'dart:io';

import 'package:airstation_app/services/weather_widget.dart';
import 'package:airstation_app/services/widget_charts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

final _astro = {
  'kp': 5.3,
  'status': 'буря G1',
  'hist': [
    for (var i = 0; i < 10; i++)
      [
        DateTime(2026, 12, 16, 0).millisecondsSinceEpoch / 1000 + i * 10800,
        [2.0, 2.3, 3.0, 4.3, 3.7, 2.7, 3.3, 4.7, 5.3, 5.3][i],
      ],
  ],
  'days': [
    {'date': '2026-12-16', 'max': 5.3},
    {
      'date': '2026-12-17',
      'max': 5.7,
      'storm': {'level': 'G1', 'label': 'Слабка буря G1'},
    },
    {'date': '2026-12-18', 'max': 2.7},
  ],
  'aurora': 'Аврора — за Kp ≥ 8',
  'retro': [
    {'planet': 'Юпітер', 'glyph': '♃', 'to': '31.12'},
    {'planet': 'Меркурій', 'glyph': '☿', 'to': '20.12'},
  ],
  'stormx': {
    'level': 'G1',
    'label': 'Слабка буря G1',
    'expect': 'Можлива втома й головний біль.',
    'advice': 'Більше води, менше кави.',
  },
  'forecast': 'Буря слабка: тиск стрибає — більше води й прогулянок.',
};

void main() {
  final now = DateTime(2026, 12, 16, 21, 10);

  test('віджет «Астро»: рівень, Місяць, ретро, порада, прогноз на завтра', () {
    final m = WeatherSync.composeStorm(_astro, at: now);
    expect(m['k_kp'], '5.3');
    expect(m['k_bg'], 'storm');
    expect(m['k_emoji'], '🟠');
    expect(m['k_status'], 'Слабка буря G1');
    expect(m['k_retro'], '♃ Юпітер ℞ до 31.12 · ☿ Меркурій ℞ до 20.12');
    expect(m['k_tip'], '⚠️ Можлива втома й головний біль. Більше води, менше кави.');
    expect(m['k_note'], startsWith('⚠️ 17.12: Слабка буря G1 (Kp 5.7)'));
    final calm = WeatherSync.composeStorm({..._astro, 'kp': 2.3, 'stormx': null, 'days': []}, at: now);
    expect(calm['k_bg'], 'calm');
    expect(calm['k_tip'], startsWith('💡 Буря слабка'));
    expect(m['k_moon'], contains('%'));
    expect(WeatherSync.composeStorm({}, at: now)['k_kp'], '—');
    expect(WeatherSync.retroLine({}), contains('немає'));
  });

  test('графіки малюються (PNG потрібного розміру)', () {
    final (hist, days) = WeatherSync.stormSeries(_astro, at: now);
    expect(hist.length, 8);
    expect(days.map((d) => d.$1), ['17.12', '18.12']);
    final kp = img.decodePng(kpChart(hist, days))!;
    expect((kp.width, kp.height), (720, 170));
    final hours = [
      for (var i = 0; i < 24; i++) (now.add(Duration(hours: i)), -2 + 6 * (i / 23) + (i % 5) * 0.3, i > 14 ? 70 : 0),
    ];
    final t = img.decodePng(tempChart(hours))!;
    expect(t.width, 720);
    // для перегляду очима
    final out = Directory.systemTemp.path;
    File('$out/kp_chart.png').writeAsBytesSync(kpChart(hist, days));
    File('$out/wx_chart.png').writeAsBytesSync(tempChart(hours));
  });
}
