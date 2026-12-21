import 'package:airstation_app/services/storm_outlook.dart';
import 'package:airstation_app/services/weather_widget.dart';
import 'package:airstation_app/ui/astro_more.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _unsettled = {
  'level': 'unsettled',
  'label': 'Неспокійно',
  'expect': 'Магнітне поле неспокійне. Метеочутливі люди можуть відчути легку втому чи головний біль.',
  'advice': 'Висипайтесь, пийте воду, не перевантажуйтесь.',
};

/// День [d] грудня: Kp по 3 год від півночі.
Map<String, dynamic> _day(int d, List<double> kp, [Map? storm]) => {
  'date': '2026-12-$d',
  'max': kp.reduce((a, b) => a > b ? a : b),
  'storm': storm,
  'slots': [
    for (final (i, k) in kp.indexed) {'ts': DateTime(2026, 12, d, i * 3).millisecondsSinceEpoch ~/ 1000, 'kp': k},
  ],
};

Map<String, dynamic> _astro(List days, {double now = 1.7}) => {
  'kp': {'now': now, 'status': 'спокійно', 'days': days},
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final evening = _day(21, [2, 2, 2, 2, 2, 2, 4.3, 4], _unsettled);
  final morning = _day(21, [2, 2, 4.3, 2, 2, 2, 2, 2], _unsettled);
  final calm = _day(22, [2, 2, 2, 2, 2, 2, 2, 2]);
  final noon = DateTime(2026, 12, 21, 12, 30);

  test('зараз спокійно, але ввечері збурення — порада каже і те, і те', () {
    expect(
      stormTip(_astro([evening, calm]), at: noon),
      '🧲 Магнітне поле зараз спокійне, але сьогодні ввечері можливе легке збурення.',
    );
    final s = StormAhead.list([evening, calm], at: noon).single;
    expect(s.hours, '18:00–00:00');
    expect(s.max, 4.3);
  });

  test('збурення було зранку й минуло — просто спокійно', () {
    expect(stormTip(_astro([morning, calm]), at: noon), '🧲 Магнітне поле спокійне.');
    expect(StormAhead.list([morning, calm], at: noon), isEmpty);
  });

  test('сильніша буря далі не губиться за легким збуренням', () {
    final storm = _day(22, [2, 2, 2, 5.3, 2, 2, 2, 2]);
    final t = stormTip(_astro([evening, storm]), at: noon);
    expect(t, contains('сьогодні ввечері можливе легке збурення. Далі, завтра вранці, можлива слабка буря G1.'));
  });

  test('коли саме: ніч, зараз, дата', () {
    String w(DateTime from, DateTime now) =>
        StormAhead(date: from, from: from, to: from.add(const Duration(hours: 3)), max: 4).when(now);
    expect(w(DateTime(2026, 12, 22, 1), DateTime(2026, 12, 21, 20)), 'цієї ночі');
    expect(w(DateTime(2026, 12, 22, 1), DateTime(2026, 12, 21, 9)), 'завтра вночі');
    expect(w(DateTime(2026, 12, 21, 19), DateTime(2026, 12, 21, 20)), 'найближчі години');
    expect(w(DateTime(2026, 12, 23, 13), DateTime(2026, 12, 21, 20)), '23.12 вдень');
  });

  test('віджет: вечірнє збурення видно, хоч статус «спокійно»', () {
    final m = WeatherSync.composeStorm({'kp': 1.7, 'status': 'спокійно', 'days': [evening, calm]}, at: noon);
    expect(m['k_status'], 'Спокійно');
    expect(m['k_note'], '⚠️ Сьогодні ввечері можливе легке збурення (Kp до 4.3)');
  });

  testWidgets('картка не каже «неспокійно» про спокійне зараз', (tester) async {
    SharedPreferences.setMockInitialValues({'astro_open_storm': true});
    await tester.runAsync(AstroFold.load);
    Future<void> show(List days) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(body: StormAdviceCard(a: _astro(days), at: noon)),
      ),
    );
    await show([evening, calm]);
    expect(find.text('⚠️ Можливе легке збурення · сьогодні ввечері'), findsOneWidget);
    expect(find.text('Зараз спокійно (Kp 1.7). 18:00–00:00 Kp до 4.3.'), findsOneWidget);
    expect(find.textContaining('неспокійне'), findsNothing);
    await show([morning, calm]);
    expect(find.textContaining('⚠️'), findsNothing);
  });
}
