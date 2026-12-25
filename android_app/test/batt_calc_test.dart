import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/batt_calc.dart';
import 'package:airstation_app/ui/batt_calc_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

CalcBatt _b(String n) => calcBatts.firstWhere((b) => b.name == n);

SensorState _tag({int type = 4, String fw = '2.4'}) {
  final c = SensorCfg.fromBytes(List<int>.filled(40, 0)..[0] = 3)
    ..ledMode = 1
    ..advIntervalMs = 1000
    ..measPeriodS = 30
    ..txPower = 0x1F
    ..connMode = 1
    ..gasEnable = 1
    ..heaterTempC = 300
    ..logPeriodMin = 10
    ..battMinMv = 2100
    ..name = 'Balkon'
    ..battType = type;
  return SensorState(c, {'sensor': 'BME688', 'fw': fw}, {});
}

void main() {
  const calc = BattCalc(sensor: 'BME688');

  test('заводські налаштування: струм моделі, CR2032 з газом — місяці, ER14505 — роки', () {
    const c = CalcCfg();
    expect(calc.ua(c, _b('ER14250')), closeTo(88, 1));
    expect(calc.days(c, _b('CR2032')), inInclusiveRange(45, 65));
    expect(calc.days(c, _b('ER14505')), greaterThan(900));
  });

  test('SMPS здешевлює лише пакети', () {
    const z = BattCalc(sensor: 'BME688', smps: true);
    final a = calc.parts(const CalcCfg(), _b('CR2032')), b = z.parts(const CalcCfg(), _b('CR2032'));
    expect(b['Радіо, пакети']! / a['Радіо, пакети']!, closeTo(.7, 1e-9));
    expect(b['Нагрів газу'], a['Нагрів газу']);
  });

  test('підбір: термін дотримано, закріплене не змінено, days збігається з прямим розрахунком', () {
    for (final b in calcBatts) {
      for (final y in [.5, 1.0, 2.0, 5.0]) {
        for (final lock in [<CalcField>{}, {CalcField.meas}, {CalcField.gas, CalcField.adv}, CalcField.values.toSet()]) {
          const want = CalcCfg();
          final r = calc.solve(y * 365.25, want, lock, b);
          expect(r.ok, r.days >= y * 365.25);
          expect(calc.days(r.cfg, b), closeTo(r.days, .01));
          for (final f in lock) {
            expect(r.cfg[f], want[f]);
          }
        }
      }
    }
  });

  test('запас уже є — нічого не міняємо', () {
    final r = calc.solve(182, const CalcCfg(), {}, _b('ER14505'));
    expect(r.cfg.toMap(), const CalcCfg().toMap());
  });

  test('запис: профіль упізнано, чужі поля цілі, свій діапазон лише для нового типу 0', () {
    final c = _tag().cfg;
    CalcCfg.profile(tagProfiles[2]).applyTo(c, _b('ER14250'), battChanged: false);
    expect((c.profile, c.measPeriodS, c.gasEnable, c.battType, c.name, c.battMinMv), (3, 300, 0, 4, 'Balkon', 2100));
    const CalcCfg(meas: 120).applyTo(c, _b('CR2450'));
    expect((c.profile, c.battType, c.battMinMv, c.battMaxMv, c.toBytes()[39]), (0, 0, 2000, 3000, 0x80));
  });

  Future<void> open(WidgetTester t, SensorState tag, Future<SensorState> Function(SensorCfg) write, {double? goal}) async {
    t.view.physicalSize = const Size(390 * 3, 844 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: BattCalcPage(tag: tag, tagName: 'Balkon', write: write, goalYears: goal)));
  }

  testWidgets('підібране записується в мітку після підтвердження', (t) async {
    SensorCfg? sent;
    await open(t, _tag(), (c) async {
      sent = c;
      return SensorState(c, {'sensor': 'BME688', 'fw': '2.4'}, {});
    }, goal: 2);
    await t.tap(find.text('Записати в «Balkon»'));
    await t.pumpAndSettle();
    expect(sent, null);
    await t.tap(find.text('Записати'));
    await t.pumpAndSettle();
    expect(calc.days(CalcCfg.of(sent!), _b('ER14250')), greaterThanOrEqualTo(730.5));
    expect(sent!.battType, 4);
    expect(find.text('Записано в «Balkon»'), findsOneWidget);
  });

  testWidgets('помилка запису видно, стара прошивка не пише', (t) async {
    await open(t, _tag(), (c) async => throw Exception('Датчик не відповів'), goal: 2);
    await t.tap(find.text('Записати в «Balkon»'));
    await t.pumpAndSettle();
    await t.tap(find.text('Записати'));
    await t.pumpAndSettle();
    expect(find.text('Датчик не відповів'), findsOneWidget);

    var wrote = false;
    await t.pumpWidget(const SizedBox());
    await open(t, _tag(fw: '2.0'), (c) async {
      wrote = true;
      return _tag();
    }, goal: 2);
    await t.tap(find.text('Записати в «Balkon»'));
    await t.pumpAndSettle();
    expect(find.textContaining('стара прошивка'), findsOneWidget);
    expect(wrote, false);
  });
}
