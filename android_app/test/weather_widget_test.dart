import 'package:airstation_app/services/weather_widget.dart';
import 'package:flutter_test/flutter_test.dart';

final _om = {
  'current': {'temperature_2m': 3.6, 'relative_humidity_2m': 77, 'weather_code': 61},
  'hourly': {
    'time': ['2026-12-16T15:00', '2026-12-16T16:00', '2026-12-16T17:00', '2026-12-16T18:00', '2026-12-16T19:00'],
    'pressure_msl': [1016.0, 1015.2, 1014.1, 1013.3, 1012.4],
  },
  'daily': {
    'weather_code': [61, 3],
    'temperature_2m_min': [-0.4, -2.0],
    'temperature_2m_max': [4.2, 1.6],
    'precipitation_probability_max': [80, 10],
    'sunrise': ['2026-12-16T07:58', '2026-12-17T07:59'],
    'sunset': ['2026-12-16T16:21', '2026-12-17T16:21'],
  },
};

void main() {
  final now = DateTime(2026, 12, 16, 19, 5);
  final cfg = {
    'lat': '48.14',
    'lon': '11.68',
    'wx_provider': 'om_icon',
    'loc_name': 'Munich, Bavaria',
    'ptrend_h': '3',
  };

  test('надворі з BLE-датчика, тиск з трендом станції', () {
    final plog = [
      (now.subtract(const Duration(hours: 3)), 1012.0),
      (now.subtract(const Duration(hours: 1)), 1013.0),
      (now, 1013.6),
    ];
    final m = WeatherSync.compose(
      {
        'sensors': {'pressure': 1013.6},
        'outdoor': {'temperature': -2.4, 'humidity': 81, 'age': 14},
      },
      cfg,
      Forecast.parse(_om, at: now),
      plog,
      at: now,
    );
    expect(m['x_place'], '📍 Munich');
    expect(m['x_bg'], 'rain');
    expect(m['x_out'], '−2°');
    expect(m['x_src'], 'надворі · датчик');
    expect(m['x_h'], '81 %');
    expect(m['x_p'], '1014');
    expect(m['x_ptrend'], '↑ +1.6 за 3 год');
    expect(m['x_icon'], '🌧');
    expect(m['x_fc'], 'Сьогодні 🌧 0°…4° · опади 80%   Завтра ☁️ −2°…2°');
    expect(m['x_time'], '19:05');
    expect(m['x_astro'], startsWith('🌅 07:58  🌇 16:21   '));
  });

  test('Місяць і Kp', () {
    // повня 2026-12-24 ≈ 01:28 UTC, новий місяць 2026-12-09
    final (full, il) = moonPhase(DateTime.utc(2026, 12, 24, 1));
    expect(full, closeTo(0.5, 0.03));
    expect(il, greaterThan(98));
    expect(moonIcon(full), '🌕');
    expect(moonIcon(moonPhase(DateTime.utc(2026, 12, 9, 12)).$1), '🌑');
    final line = WeatherSync.astroLine(null, {'kp': 3.7, 'status': 'спокійно'}, DateTime.utc(2026, 12, 24, 1));
    expect(line, endsWith('🧲 Kp 3.7 спокійно'));
    expect(WeatherSync.background(null, DateTime(2026, 12, 16, 22)), 'night');
    expect(WeatherSync.background(Forecast(code: 3, at: DateTime(2026)), DateTime(2026, 12, 16, 12)), 'cloud');
  });

  test('без датчика — інтернет, тренд з прогнозу, мм рт. ст.', () {
    final m = WeatherSync.compose(
      {
        'sensors': {'pressure': 1013.0},
        'outdoor': null,
      },
      {...cfg, 'pressure_unit': 'mmhg'},
      Forecast.parse(_om, at: now),
      const [],
      at: now,
    );
    expect(m['x_out'], '4°');
    expect(m['x_src'], 'надворі · інтернет');
    expect(m['x_h'], '77 %');
    expect(m['x_p'], '760');
    expect(m['x_punit'], 'мм');
    expect(m['x_ptrend'], startsWith('⇊ −'));
  });

  test('нічого немає — без падінь', () {
    final m = WeatherSync.compose({}, {}, null, const []);
    expect(m['x_out'], '—');
    expect(m['x_ptrend'], '');
    expect(m['x_fc'], contains('інтернет'));
  });

  test('URL прогнозу з моделлю станції', () {
    final u = WeatherSync.url(cfg)!;
    expect(u.host, 'api.open-meteo.com');
    expect(u.queryParameters['models'], 'icon_seamless');
    expect(u.queryParameters['latitude'], '48.140');
    expect(WeatherSync.url({...cfg, 'wx_provider': 'om_best'})!.queryParameters.containsKey('models'), isFalse);
    expect(WeatherSync.url({}), isNull);
  });
}
