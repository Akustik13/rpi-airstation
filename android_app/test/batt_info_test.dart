import 'package:flutter_test/flutter_test.dart';
import 'package:airstation_app/services/air_sensor.dart';

void main() {
  test('battery type is byte 39; 0 is written as 0x80 (0 keeps the tag\'s type)', () {
    final b = List<int>.filled(40, 0)..[0] = 3..[39] = 4;
    final c = SensorCfg.fromBytes(b);
    expect(c.battType, 4);
    expect(c.toBytes()[39], 4);
    c.battType = 0;
    expect(c.toBytes()[39], 0x80);
    expect(c.toJson()['batt_type'], 0);
  });

  test('info batt: used, current, days left', () {
    final b = BattInfo({'t': 4, 'cap': 1200, 'used': 12345, 'ua': 432, 'days': 1100});
    expect(b.usedMah, closeTo(12.345, 1e-9));
    expect(b.avgUa, closeTo(43.2, 1e-9));
    expect(b.left, '≈ 3 роки');
    expect(BattInfo({'days': 45}).left, '≈ 45 дн.');
    expect(BattInfo({'days': 200}).left, '≈ 7 міс.');
    expect(BattInfo({'days': -1}).left, null);
  });

  test('power-up question and command codes', () {
    expect(BattInfo({'t': 4, 'pu': [3610, 3620]}).powerUp, (3610, 3620));
    expect(BattInfo({'t': 4}).powerUp, null);
    expect(cmdCode('batt_new'), 9);
    expect(cmdCode('batt_same'), 10);
    expect(cmdCode('batt_left_50'), 0x15);
    expect(cmdCode('batt_left_90'), 0x19);
  });

  test('battery estimate: from the tag, from settings, or what is missing', () {
    final cfg = {'meas_period_s': 30, 'adv_interval_ms': 1000, 'tx_power': 0x1F, 'gas_enable': 1, 'led_mode': 1, 'batt_type': 4};
    // мітка сама порахувала
    expect(BattEstimate.of(batt: {'t': 4, 'days': 400, 'ua': 860}, cfg: cfg).days, 400);
    // тип є, мітка ще не рахувала: за налаштуваннями, газ коштує найбільше
    final withGas = BattEstimate.of(batt: {'t': 4, 'days': -1}, cfg: cfg, sensor: 'BME688', pct: 99);
    final noGas = BattEstimate.of(batt: {'t': 4, 'days': -1}, cfg: {...cfg, 'gas_enable': 0}, sensor: 'BME688', pct: 99);
    expect(withGas.days, greaterThan(100));
    expect(noGas.days, greaterThan(withGas.days));
    // рідші виміри — довше
    expect(BattEstimate.of(cfg: {...cfg, 'meas_period_s': 300}, sensor: 'BME688').days, greaterThan(withGas.days));
    // тип не вибрано, 3,6 В — схоже на ER14250
    final guess = BattEstimate.of(cfg: {...cfg, 'batt_type': 0}, sensor: 'BME688', mv: 3580);
    expect(guess.line, startsWith('Схоже на ER14250'));
    expect(guess.needType, true);
    // тип не вибрано, 3 В — не вгадуємо
    expect(BattEstimate.of(cfg: {...cfg, 'batt_type': 0}, mv: 3000).needType, true);
    expect(BattEstimate.of(cfg: {...cfg, 'batt_type': 0}, mv: 3000).days, -1);
    // налаштувань ще немає
    expect(BattEstimate.of(batt: {'t': 4, 'days': -1}).needCfg, true);
  });

  test('current model fw 2.1-2.3: measured with a PPK2 (BME688, 3.6 V), what each setting saves', () {
    final f = {'meas_period_s': 30, 'adv_interval_ms': 1000, 'tx_power': 0x1F, 'gas_enable': 1, 'led_mode': 1, 'heater_temp_c': 300};
    final base = tagModelUa(f, 'BME688', fw: 203);
    expect(base, closeTo(110, 3)); // заводські, журнал 10 хв, станція сканує активно
    // газ — найбільша частина, далі пакети
    final p = tagModelParts(f, 'BME688', fw: 203);
    expect(p.gas, greaterThan(p.adv));
    expect(tagModelBreakdown(f, 'BME688', fw: 203), startsWith('нагрів газу'));
    expect(tagModelUa({...f, 'gas_enable': 0}, 'BME688', fw: 203), lessThan(base * 0.6));
    // нижча потужність, рідші пакети, без світлодіода, без журналу — менше
    expect(tagModelUa({...f, 'tx_power': 0x19}, 'BME688', fw: 203), lessThan(base - 4));
    expect(tagModelUa({...f, 'adv_interval_ms': 2000}, 'BME688', fw: 203), closeTo(base - 18, 1));
    expect(tagModelUa({...f, 'led_mode': 0}, 'BME688', fw: 203), closeTo(base - 5.4, 0.5));
    expect(tagModelUa({...f, 'log_period_min': 0}, 'BME688', fw: 203), closeTo(base - 5.4, 0.2));
    // світлодіод на 2 × AA світить слабше (≈ 1,5 мА проти 5,4 при 3,6 В)
    expect(tagModelParts({...f, 'batt_type': 3}, 'BME688', fw: 203).led, closeTo(1.5, 0.01));
    expect(tagLedMa(0, mv: 3000), closeTo(2.0, 0.1));
    expect(tagLedMa(0, mv: 2400), 0);
    // інші датчики без газу: AHT10 довго чекає перетворення, BMP581 — найшвидший
    expect(tagModelUa(f, 'AHT10', fw: 203), greaterThan(tagModelUa(f, 'BME280', fw: 203)));
    expect(tagModelUa(f, 'BMP581', fw: 203), lessThan(tagModelUa(f, 'BME280', fw: 203)));
    expect(tagModelUa(f, 'BME280', fw: 203), closeTo(59, 3));
  });

  test('current model fw 2.4: matches the PPK2 run on A460 (86 uA; fw 2.1 with log 1 min 154 uA)', () {
    final f = {'meas_period_s': 30, 'adv_interval_ms': 1000, 'tx_power': 0x1F, 'gas_enable': 1, 'led_mode': 1, 'heater_temp_c': 300};
    expect(tagModelUa({...f, 'log_period_min': 1}, 'BME688', fw: 204), closeTo(86, 4));
    expect(tagModelUa({...f, 'log_period_min': 1}, 'BME688', fw: 203), closeTo(154, 8));
    // a measurement with gas: 1.33 mC measured (wake, heater, LED, Stop1 while the sensor converts)
    final p = tagModelParts(f, 'BME688', fw: 204);
    expect((p.meas + p.gas + p.led) * 30, closeTo(1333, 40));
    // the log costs almost nothing now
    expect(tagModelUa(f, 'BME688', fw: 204), closeTo(tagModelUa({...f, 'log_period_min': 0}, 'BME688', fw: 204), 0.2));
  });

  test('tag name from the advert: the shortened "AirSens" gets the end of the address', () {
    expect(tagAdvName('AirSens', 'E2:00:E1:0E:a4:60', true), 'AirSens-A460');
    expect(tagAdvName('', 'E2:00:E1:0E:A4:60', true), 'AirSens-A460');
    expect(tagAdvName('Kitchen', 'E2:00:E1:0E:A4:60', true), 'Kitchen');
    expect(tagAdvName('', 'E2:00:E1:0E:A4:60', false), '');
  });

  test('battery estimate: self-discharge, CR2032 with the gas heater, unsaved settings', () {
    final cfg = {'meas_period_s': 600, 'adv_interval_ms': 10000, 'tx_power': 0x19, 'gas_enable': 0, 'led_mode': 0, 'batt_type': 3};
    // 2 × AA, максимальна автономність: обмежує саморозряд і термін, а не мітка
    expect(BattEstimate.of(cfg: cfg, sensor: 'BME280', pct: 100).days, 3650);
    expect(BattInfo.daysText(3650), 'понад 10 років');
    // CR2032 з нагрівом газу — попередження
    final cr = BattEstimate.of(cfg: {...cfg, 'batt_type': 1, 'gas_enable': 1, 'meas_period_s': 30}, sensor: 'BME688', pct: 100);
    expect(cr.note, contains('CR2032 погано тягне нагрів газу'));
    // налаштування змінено, але не збережено: не прогноз мітки, а модель
    final own = BattEstimate.of(batt: {'t': 3, 'days': 900, 'ua': 500}, cfg: cfg, sensor: 'BME280', pct: 100);
    expect(own.days, 900);
    final edited = BattEstimate.of(batt: {'t': 3, 'days': 900, 'ua': 500}, cfg: cfg, sensor: 'BME280', pct: 100, own: false);
    expect(edited.days, 3650);
  });
}
