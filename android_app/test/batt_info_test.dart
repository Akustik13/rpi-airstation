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
}
