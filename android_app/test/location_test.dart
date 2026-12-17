import 'package:airstation_app/services/astro_loc.dart';
import 'package:airstation_app/services/weather_widget.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('пошук міста: розбір відповіді геокодера', () {
    final l = AstroLoc.parsePlaces({
      'results': [
        {'name': 'Мюнхен', 'latitude': 48.137, 'longitude': 11.575, 'admin1': 'Баварія', 'country': 'Німеччина'},
        {'name': 'без координат'},
      ],
    });
    expect(l, hasLength(1));
    expect(l.first.name, 'Мюнхен');
    expect(l.first.region, 'Баварія, Німеччина');
    expect(AstroLoc.parsePlaces('x'), isEmpty);
  });

  test('вибране місто замінює координати станції для погоди, пилку й астро', () async {
    SharedPreferences.setMockInitialValues({
      'wx_cfg': '{"lat":"50.45","lon":"30.52","loc_name":"Київ","pressure_unit":"mmhg"}',
    });
    var c = await WeatherSync.cfg();
    expect((c['lat'], c['loc_src']), ('50.45', 'station'));
    expect(await AstroLoc.args(ask: false), isNull);
    await AstroLoc.setManual((name: 'Мюнхен', region: 'Баварія', lat: 48.137, lon: 11.575));
    c = await WeatherSync.cfg();
    expect((c['lat'], c['loc_name'], c['loc_src'], c['pressure_unit']), ('48.137', 'Мюнхен', 'manual', 'mmhg'));
    expect((await AstroLoc.args(ask: false))?['name'], 'Мюнхен');
  });

  test('не місце станції — датчик і барометр станції не показуємо', () {
    final now = DateTime(2026, 12, 16, 19, 5);
    final fc = Forecast.parse({
      'current': {'temperature_2m': 3.6, 'relative_humidity_2m': 77, 'weather_code': 3},
      'hourly': {
        'time': ['2026-12-16T18:00', '2026-12-16T19:00'],
        'pressure_msl': [1013.3, 1012.4],
      },
    }, at: now);
    final m = WeatherSync.compose(
      {
        'sensors': {'pressure': 990.0},
        'outdoor': {'temperature': -2.4, 'humidity': 81, 'age': 14},
      },
      {'loc_name': 'Мюнхен', 'loc_src': 'manual'},
      fc,
      const [],
      at: now,
    );
    expect(m['x_src'], 'надворі · інтернет');
    expect(m['x_p'], '1012');
    expect(m['x_place'], '📍 Мюнхен');
  });
}
