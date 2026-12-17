import 'package:airstation_app/services/allergy.dart';
import 'package:airstation_app/services/widget_prefs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Pollen.levelOf: дерева/трави і бур\'яни мають різні пороги', () {
    expect(Pollen.levelOf('birch', 0.5), 0);
    expect(Pollen.levelOf('birch', 30), 2);
    expect(Pollen.levelOf('birch', 250), 4);
    expect(Pollen.levelOf('ragweed', 30), 3);
  });

  test('OutdoorAir.parse: поточні значення і пік на добу', () {
    final now = DateTime(2026, 4, 10, 12);
    final out = OutdoorAir.parse({
      'current': {'european_aqi': 34, 'pm2_5': 9.4, 'birch_pollen': 20.0, 'grass_pollen': 0.0},
      'hourly': {
        'time': ['2026-04-10T06:00', '2026-04-10T15:00', '2026-04-12T15:00'],
        'birch_pollen': [500.0, 120.0, 900.0],
      },
    }, at: now);
    expect(out.aqi, 34);
    expect(out.pm25, 9.4);
    final birch = out.pollen.firstWhere((p) => p.key == 'birch');
    expect(birch.value, 20);
    expect(birch.peak, 120); // 06:00 у минулому, 12.04 поза добою
    expect(birch.peakLevel, 3);
    expect(out.hasPollen, isTrue);
  });

  test('parse не падає на порожній/дивній відповіді', () {
    final out = OutdoorAir.parse({
      'current': null,
      'hourly': {'time': 'x'},
    });
    expect(out.aqi, isNull);
    expect(out.hasPollen, isFalse);
  });

  test('risk і advice', () {
    final spring = OutdoorAir.parse(demoAirQuality);
    expect(AllergySync.risk({'pm2_5': 5}, spring), 3);
    expect(AllergySync.advice({}, spring), contains('береза'));
    expect(AllergySync.risk({'pm2_5': 5}, null), 0);
    expect(
      AllergySync.advice(
        {},
        OutdoorAir.parse({
          'current': {'european_aqi': 10},
        }),
      ),
      contains('Європи'),
    );
  });

  test('compose: пил з трендом, надворі, пилок', () {
    final v = AllergySync.compose(
      {
        'sensors': {'pm1_0': 3.0, 'pm2_5': 8.0, 'pm10': 40.0},
      },
      OutdoorAir.parse(demoAirQuality),
      {
        'pm2_5': [
          [0, 2.0],
          [1800, 8.0],
        ],
      },
      at: DateTime(2026, 4, 10, 9, 5),
    );
    expect(v['a_time'], '09:05');
    expect(v['a_pm25'], startsWith('8.0'));
    expect(v['a_pm4'], '—');
    expect(v['a_out'], contains('EAQI 34'));
    expect(v['a_p0_name'], contains('Береза'));
    expect(v['a_pollen_none'], '');
    expect(v['a_level'], '3');
    final none = AllergySync.compose({}, null, {});
    expect(none['a_pollen_none'], contains('інтернет'));
    expect(none['a_p0_name'], '');
  });

  test('airstation://allergy відкриває сторінку', () {
    expect(decodeWidgetLaunch(Uri.parse('airstation://allergy'))?.page, 'allergy');
  });

  test('підпис графіка віджета: яка фракція і де «зараз»', () {
    expect(AllergySync.chartLabel('pm10', 30, true), allOf(contains('PM10'), contains('праворуч — зараз')));
    expect(AllergySync.chartLabel('pm4_0', 0, true), contains('ще немає'));
  });
}
