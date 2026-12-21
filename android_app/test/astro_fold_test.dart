import 'package:airstation_app/ui/astro_more.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('згорнута порада — перше речення (дати з крапками не ріже)', () {
    expect(
      firstSentence('Пориньте у справу без поспіху — день сприяє зосередженню. Місяць у знаку Овен: енергія.'),
      'Пориньте у справу без поспіху — день сприяє зосередженню.',
    );
    expect(
      firstSentence('🧲 20.12.2026 очікується слабка буря g1: Менше кави. Гіпертонікам — міряти тиск.'),
      '🧲 20.12.2026 очікується слабка буря g1: Менше кави.',
    );
    expect(firstSentence('Без крапки в кінці'), 'Без крапки в кінці');
    expect(firstSentence(''), '');
  });

  testWidgets('попередження про бурю: спершу коротко, тап — усе, і так лишається', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(AstroFold.load);
    final a = <String, dynamic>{
      'kp': {
        'days': [
          {
            'date': '2026-12-20',
            'storm': {
              'level': 'G1',
              'label': 'Слабка буря G1',
              'expect': 'Можливі головний біль, сонливість, перепади настрою.',
              'advice': 'Менше кави й алкоголю, більше води й прогулянок.',
            },
          },
        ],
      },
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(body: StormAdviceCard(a: a, at: DateTime(2026, 12, 19, 12))),
      ),
    );
    expect(find.text('⚠️ Можлива слабка буря G1 · завтра'), findsOneWidget);
    expect(find.textContaining('Менше кави'), findsNothing);
    final expect1 = tester.widget<Text>(find.textContaining('Можливі головний біль'));
    expect(expect1.maxLines, 1);

    await tester.tap(find.textContaining('слабка буря G1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('💡 Менше кави'), findsOneWidget);
    expect(find.text('Графік Kp і подробиці ›'), findsOneWidget);
    expect(AstroFold.storm.value, isTrue);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    expect((await tester.runAsync(SharedPreferences.getInstance))!.getBool('astro_open_storm'), isTrue);

    await tester.tap(find.textContaining('слабка буря G1'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('💡 Менше кави'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
