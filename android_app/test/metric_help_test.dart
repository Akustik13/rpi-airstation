import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/home_layouts.dart';
import 'package:airstation_app/ui/metric_help.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('кожен показник з оцінкою має пояснення; межі — ті самі, що й кольори', () {
    for (final m in metrics) {
      if (m.key == 'pressure') continue; // тиск не буває «поза нормою»
      final i = metricInfo(m.key, 1)!;
      for (final t in [i.what, i.from, i.effect, i.act]) {
        expect(t, isNotEmpty, reason: m.key);
      }
      expect(normText(m.key), startsWith('Норма'), reason: m.key);
    }
    expect(normText('voc_index'), 'Норма до 150, увага 150–250, понад 250 — погано.');
    for (final (k, lo, hi) in [('temperature', 19, 25), ('humidity', 30, 60)]) {
      expect(normText(k), contains('$lo–$hi'));
      expect((normLevel(k, lo), normLevel(k, hi), normLevel(k, lo - 1), normLevel(k, hi + 1)), (0, 0, 1, 1));
    }
  });

  test('сухо і волого, холодно і жарко — різні пояснення', () {
    expect(metricInfo('humidity', 22)!.act, contains('зволожувач'));
    expect(metricInfo('humidity', 75)!.effect, contains('плісняви'));
    expect(metricInfo('temperature', 15)!.effect, contains('18 °C'));
    expect(metricInfo('temperature', 29)!.act, contains('затініть'));
  });

  testWidgets('ⓘ лише коли поза нормою; аркуш влазить на вузький екран, «Докладніше» розгортає', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    String? chart;
    Future<void> show(Map<String, dynamic> s) => tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: Builder(builder: (_) {
          final ix = airIndex(s)!;
          return AqiLine(index: ix, onTap: () {}, info: culpritInfo(ix, s, (k) => chart = k));
        }),
      ),
    ));
    await show({'co2': 600, 'voc_index': 90});
    expect(find.byType(MetricInfoButton), findsNothing);
    await show({'co2': 600, 'voc_index': 296});
    await tester.tap(find.byType(MetricInfoButton));
    await tester.pumpAndSettle();
    expect(find.text('Леткі речовини (VOC)'), findsOneWidget);
    expect(find.text('296'), findsOneWidget);
    for (final t in ['Що це', 'Звідки береться', 'На що впливає', 'Що зробити']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(find.textContaining('Датчик звикає'), findsNothing);
    await tester.ensureVisible(find.text('Докладніше: норма'));
    await tester.tap(find.text('Докладніше: норма'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Датчик звикає'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('Графік'));
    await tester.tap(find.text('Графік'));
    await tester.pumpAndSettle();
    expect(chart, 'voc_index');
  });
}
