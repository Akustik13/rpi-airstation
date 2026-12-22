import 'package:airstation_app/services/aqi.dart';
import 'package:airstation_app/services/home_layout.dart';
import 'package:airstation_app/services/home_order.dart';
import 'package:airstation_app/services/app_mode.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/home_layouts.dart';
import 'package:airstation_app/ui/home_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('AQI рахується так само, як на станції (US EPA з PM2.5 і PM10)', () {
    // значення — з wx.aqi_from_pm станції
    expect(aqiFromPm(0, null), 0);
    expect(aqiFromPm(5.3, null), 22);
    expect(aqiFromPm(5.3, 7), 22);
    expect(aqiFromPm(12.0, null), 50);
    expect(aqiFromPm(12.05, null), 51);
    expect(aqiFromPm(35.5, null), 101);
    expect(aqiFromPm(55.4, 60), 150);
    expect(aqiFromPm(200, null), 250);
    expect(aqiFromPm(600, null), 500);
    expect(aqiFromPm(null, 60), 53);
    expect(aqiFromPm(4.0, 160), 103);
    expect(aqiFromPm(null, null), isNull);
    expect(
      [aqiWord(22), aqiWord(51), aqiWord(120), aqiWord(180), aqiWord(250), aqiWord(400)],
      ['добре', 'помірно', 'шкідливо чутливим', 'шкідливо', 'дуже шкідливо', 'небезпечно'],
    );
    expect(bandName('aqi', 0), 'добре');

    // історія: до PM2.5 — найближча в часі точка PM10; далека — не береться
    final s = aqiSeries(
      [
        [100, 5.3],
        [200, 12.0],
        [300, 35.5],
      ],
      [
        [101, 7],
        [199, 160],
        [900, 400],
      ],
      50,
    );
    expect(s, [
      [100, 22],
      [200, 103],
      [300, 101],
    ]);
    expect(
      aqiSeries([], [
        [1, 60],
      ], 10),
      [
        [1, 53],
      ],
    );
  });

  test('графік AQI: станція його не зберігає («bad key») — рахуємо з історії PM2.5 і PM10', () async {
    final st = Station();
    await st.connect(DemoTransport());
    final pm25 = await st.history('pm2_5', hours: 24, points: 24);
    final aqi = await st.history('aqi', hours: 24, points: 24);
    expect(aqi.length, pm25.length);
    // демо рахує точки від «зараз», тож два запити різняться на частку секунди
    for (var i = 0; i < aqi.length; i++) {
      expect(aqi[i][0], closeTo(pm25[i][0], 5));
      expect(aqi[i][1], greaterThanOrEqualTo(aqiFromPm(pm25[i][1], null)! - 2));
    }
    await st.disconnect();
  });

  testWidgets('картка «Повітря чисте» показує загальний індекс якості; торкнутись — графік винуватця', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await AppMode.load();
      await HomeOrder.load();
    });
    final st = Station();
    await tester.runAsync(() => st.connect(DemoTransport()));
    HomeLayout.layout.value = 'overview';
    String? opened, culprit;
    for (final w in [320.0, 400.0]) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(w, 2600);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: DashboardTab(
              station: st,
              onOpenChart: (k) => opened = k,
              onAll: () {},
              onWell: () {},
              onControl: () {},
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final ix = airIndex((st.state!['sensors'] as Map).cast<String, dynamic>())!;
      culprit = ix.culprit.key;
      expect(find.byType(AqiLine), findsOneWidget);
      expect(find.textContaining('Індекс якості ${ix.value} · ', findRichText: true), findsOneWidget);
      // шкала справді видна: чотири кольорові відрізки на всю ширину, не нульової висоти (була лише біла позначка)
      final scale = find.byType(AqiScale);
      final segs = find.descendant(of: scale, matching: find.byType(ColoredBox));
      expect(segs, findsNWidgets(4));
      final sw = tester.getSize(scale).width;
      var total = 0.0;
      for (final e in segs.evaluate()) {
        final sz = (e.renderObject! as RenderBox).size;
        expect(sz.height, greaterThanOrEqualTo(3));
        total += sz.width;
      }
      expect(total, closeTo(sw, 1));
      expect(tester.takeException(), isNull);
    }
    await tester.tap(find.byType(AqiLine));
    expect(opened, culprit);
    await tester.runAsync(() => st.disconnect());
  });

  test('індекс якості не суперечить оцінці: VOC 296 при малому пилу — погано', () {
    final s = <String, dynamic>{
      'temperature': 21.5, 'humidity': 37, 'co2': 691, 'voc_index': 296, 'nox_index': 1, 'aqi': 43, 'pm2_5': 10.3, 'pm10': 10.7,
    };
    final ix = airIndex(s)!;
    expect((ix.value, ix.level, ix.culprit.key), (115, 2, 'voc_index'));
    expect(airVerdict(s)!.title, 'Повітря погане');
    // без VOC найгірший — пил, і число те саме, що AQI
    final clean = airIndex({...s, 'voc_index': 90})!;
    expect((clean.value, clean.level, clean.culprit.key), (43, 0, 'pm2_5'));
    expect(airIndex({'temperature': 21}), isNull);
    expect(airIndex({'aqi': 120})!.culprit.key, 'aqi');
  });

  test('індекс кожного показника в тій самій зоні, що його колір, і не спадає', () {
    for (final m in metrics) {
      if (m.level(1) == null) continue;
      var prev = 0.0;
      for (var v = 0.0; v <= 3000; v += 0.5) {
        final x = airSubIndex(m, v)!, r = x.round();
        expect(r <= 50 ? 0 : (r <= 100 ? 1 : 2), m.level(v), reason: '${m.key} $v');
        expect(x, greaterThanOrEqualTo(prev), reason: '${m.key} $v');
        prev = x;
      }
    }
  });

  test('повітря чисте, але сухо — підказка про це каже', () {
    expect(airVerdict({'co2': 600, 'temperature': 21, 'humidity': 45})!.hint, 'Усі показники в нормі');
    expect(airVerdict({'co2': 600, 'temperature': 21, 'humidity': 26})!.hint, 'Пил і гази в нормі, але сухо');
  });
}
