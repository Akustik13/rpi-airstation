import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/feels.dart';
import 'package:airstation_app/services/tag_stats.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/tag_trends.dart';
import 'package:airstation_app/ui/tags_pages.dart';
import 'package:airstation_app/ui/tags_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Погодинні ряди за [days] діб до цієї години: 13° + 0.2°/добу вдень (9–21), 7° + 0.2°/добу вночі; мін/макс ±0.5.
List<List<double>> _hourly(int days, {DateTime? until}) {
  final end = until ?? DateTime.now();
  final first = DateTime(end.year, end.month, end.day - days);
  final out = <List<double>>[];
  for (var t = first; t.isBefore(end); t = t.add(const Duration(hours: 1))) {
    final d = DateTime(t.year, t.month, t.day).difference(first).inHours / 24;
    final v = 10 + (t.hour >= 9 && t.hour < 21 ? 3 : -3) + 0.2 * d;
    out.add([t.millisecondsSinceEpoch / 1000, v, v - 0.5, v + 0.5]);
  }
  return out;
}

TagView _view({String kind = 'outdoor', Map<String, dynamic>? vals, List<String>? extra}) => TagStore.viewsFrom(
  {},
  {
    'AA:BB:CC:DD:7E:66': (SensorSeen('AA:BB:CC:DD:7E:66')
      ..seen = DateTime.now().subtract(const Duration(seconds: 5))
      ..rssi = -60
      ..vals.addAll(vals ?? {'temperature': 4.0, 'humidity': 85.0, 'battery': 90})),
  },
  [TagMeta('AA:BB:CC:DD:7E:66', name: 'Балкон', kind: kind, extra: extra)],
).single;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TagStats.reset();
    OutdoorWind.set(null);
  });
  tearDown(() => TagStats.fake = null);

  test('«відчувається як» — уявна температура Стедмана: волога спека тепліше, вітер холодніше', () {
    expect(feelsLike(20, 50)!, closeTo(19.85, 0.05));
    expect(feelsLike(30, 60)!, closeTo(34.4, 0.1));
    // мороз із вітром 20 км/год
    expect(feelsLike(-5, 80, windKmh: 20)!, closeTo(-11.8, 0.1));
    expect(feelsLike(4, 85, windKmh: 18)!, lessThan(feelsLike(4, 85)!));
    expect(feelsLike(20, null), isNull);
    // мітка надворі — є «відчувається», у кімнаті — ні
    OutdoorWind.set(18);
    expect(_view().feels, closeTo(feelsLike(4, 85, windKmh: 18)!, 1e-9));
    expect(_view(kind: 'room').feels, isNull);
  });

  test('надворі — вуличні зони (UTCI), а не кімнатний «комфорт»', () {
    String z(num v) => bandName('feels_out', bandOf('feels_out', v)!.$3);
    expect(
      [z(-20), z(-5), z(5), z(21.4), z(29), z(35), z(41)],
      ['мороз', 'холодно', 'прохолодно', 'комфортно', 'жарко', 'спека', 'небезпечна спека'],
    );
    expect(tagMetric('temperature', outdoor: true).key, 'temperature_out');
    expect(zoneBands('humidity_out'), isEmpty);
    expect(tagMetric('temperature').key, 'temperature');
    // у кімнаті 21.4° — «комфорт», як і було
    expect(bandName('temperature', bandOf('temperature', 21.4)!.$3), 'комфорт');
  });

  test('доби, день і ніч, тиждень, місяць і тренд — як у метеорологів', () {
    final now = DateTime.now();
    final days = TagStats.daysOf(_hourly(20, until: now));
    final today = DateTime(now.year, now.month, now.day);
    final y = days.firstWhere((d) => d.day == DateTime(now.year, now.month, now.day - 1));
    final k = y.day.difference(days.first.day).inHours / 24; // доба №k від початку
    expect(y.full, isTrue);
    expect(y.mean, closeTo(10 + 0.2 * k, 1e-9));
    expect(y.dayMean, closeTo(13 + 0.2 * k, 1e-9));
    // ніч на добу: 21–24 напередодні (7 + 0.2(k−1)) і 0–9 цієї доби (7 + 0.2k)
    expect(y.nightMean, closeTo((3 * (7 + 0.2 * (k - 1)) + 9 * (7 + 0.2 * k)) / 12, 1e-9));
    expect([y.min, y.max], [closeTo(6.5 + 0.2 * k, 1e-9), closeTo(13.5 + 0.2 * k, 1e-9)]);

    final p = TagStats.periods(days, now);
    expect(p.slope, closeTo(0.2, 1e-9));
    expect(p.week! - p.prevWeek!, closeTo(1.4, 1e-9)); // тиждень тому на 7 × 0.2° холодніше
    expect(p.monthDays, 20);
    expect(p.monthMax!.day, y.day);
    expect(days.last.day, today);

    // мало даних — ні тижня, ні тренду
    final few = TagStats.periods(TagStats.daysOf(_hourly(3, until: now)), now);
    expect([few.week, few.month, few.slope], [null, null, null]);

    final s = TagStats.summarize([
      [100, 5, 4, 6],
      [200, 7, 6.5, 9],
      [300, 3, 1, 4],
    ])!;
    expect([s.min, s.max, s.mean, s.n], [1, 9, 5, 3]);
    expect(s.maxAt.millisecondsSinceEpoch, 200000);
  });

  testWidgets('картка мітки надворі: ↑ макс і ↓ мін за добу, «відчув.»; меню — що показувати', (tester) async {
    OutdoorWind.set(10);
    TagStats.fake = (t, key, from, to, points) async => [
      [from.millisecondsSinceEpoch / 1000 + 600, 3.0, 1.2, 3.5],
      [from.millisecondsSinceEpoch / 1000 + 4000, 6.0, 5.5, 7.9],
    ];
    final v0 = _view();
    await tester.runAsync(() async {
      TagStats.want([v0]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(TagStats.day.value['AA:BB:CC:DD:7E:66|temperature']!.max, 7.9);

    Future<void> show(TagView v) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 175,
              height: kTagCardH,
              child: TagCard(view: v),
            ),
          ),
        ),
      ),
    );
    await show(_view());
    expect(find.textContaining('↑7.9°', findRichText: true), findsOneWidget);
    expect(find.textContaining('↓1.2°', findRichText: true), findsOneWidget);
    expect(
      find.textContaining('відчув. ${fmtParam('feels', feelsLike(4, 85, windKmh: 10))}', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    // вибрали лише середнє — без стрілок і без «відчув.»
    await show(_view(extra: ['avg']));
    expect(find.textContaining('↑', findRichText: true), findsNothing);
    expect(find.textContaining('відчув.', findRichText: true), findsNothing);
    expect(find.text('⌀${fmtParam('temperature', 4.5)}'), findsOneWidget);
  });

  testWidgets('підсумки на сторінці мітки: сьогодні, учора, тиждень, місяць і графік по днях', (tester) async {
    tester.view.physicalSize = const Size(400 * 3, 900 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final hourly = _hourly(20);
    TagStats.fake = (t, key, from, to, points) async => [
      for (final r in hourly)
        if (r[0] >= from.millisecondsSinceEpoch / 1000 && r[0] < to.millisecondsSinceEpoch / 1000) r,
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TagTrends(view: _view(), paramKey: 'temperature'),
          ),
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    for (final l in ['Сьогодні', 'Учора', 'Тиждень', 'Місяць']) {
      expect(find.text(l), findsOneWidget, reason: l);
    }
    expect(find.textContaining('теплішає ~1.4° за тиждень'), findsOneWidget);
    expect(find.textContaining('на 1.4° тепліше, ніж тиждень тому'), findsOneWidget);
    expect(find.textContaining('вдень'), findsWidgets);
    // 30 днів і дотик до графіка — без помилок
    await tester.tap(find.text('30 днів'));
    await tester.pump();
    final chart = find.byType(DailyChart);
    await tester.drag(chart, const Offset(-30, 0));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
