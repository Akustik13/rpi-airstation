import 'dart:math';

import 'package:airstation_app/services/air_sensor.dart' show SensorSeen;
import 'package:airstation_app/services/sensor_blocks.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/block_section.dart';
import 'package:airstation_app/ui/block_views.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/tags_pages.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ряди для блоків без сервера: добовий хід навколо типового значення показника.
Future<List<List<double>>> fakeRows(BlockSrc src, String key, DateTime from, DateTime to, int n) async {
  final base = switch (key) {
    'co2' => 700.0,
    'pm2_5' => 6.0,
    'voc_index' => 110.0,
    'nox_index' => 3.0,
    'humidity' => 44.0,
    'pressure' => 1009.0,
    _ => 21.0,
  };
  final a = from.millisecondsSinceEpoch / 1000, b = to.millisecondsSinceEpoch / 1000;
  return [
    for (var i = 0; i < n; i++)
      () {
        final t = a + (b - a) * (i + 0.5) / n;
        final v = base * (1 + 0.08 * sin(t / 86400 * 2 * pi));
        return [t, v, v * 0.99, v * 1.01];
      }(),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('блок: збереження і назад; невідомі й биті записи відкидаються', () {
    const b = SensorBlock('line', 'temperature', period: 'week', wide: true, cmp: '@station');
    expect(SensorBlock.fromJson(b.toJson()), b);
    expect(SensorBlock.fromJson(const SensorBlock('gauge', 'co2').toJson()), const SensorBlock('gauge', 'co2'));
    // порівняння — лише в графіка; невідомий час — доба
    expect(SensorBlock.fromJson({'k': 'gauge', 'm': 'co2', 'c': 'AA', 'p': 'year'}), const SensorBlock('gauge', 'co2'));
    expect(SensorBlock.fromJson({'k': 'pie', 'm': 'co2'}), isNull);
    expect(SensorBlock.fromJson({'k': 'gauge'}), isNull);
    final m = SensorBlocks.decode('{"AA":[{"k":"number","m":"humidity","w":1},{"k":"?"}],"@station":[]}');
    expect(m['AA'], [const SensorBlock('number', 'humidity', wide: true)]);
    expect(m['@station'], isEmpty);
    expect(SensorBlocks.decode(SensorBlocks.encode(m)), m);
    expect(periodHours('1h'), 1);
    expect(periodHours('month'), 720);
    expect(kindWide('gauge'), isFalse);
    expect(kindWide('stats'), isTrue);
  });

  test('типовий набір — із того, що датчик міряє', () {
    // станція: CO₂ і пил шкалами, CO₂ за добу, VOC і NOx числами, вологість лінійкою; підсумків немає
    expect(
      SensorBlocks.defaults(const ['co2', 'pm2_5', 'voc_index', 'nox_index', 'temperature', 'humidity', 'pressure'], station: true),
      const [
        SensorBlock('gauge', 'co2'),
        SensorBlock('gauge', 'pm2_5'),
        SensorBlock('line', 'co2', wide: true),
        SensorBlock('number', 'voc_index'),
        SensorBlock('number', 'nox_index'),
        SensorBlock('ruler', 'humidity', wide: true),
      ],
    );
    // мітка в кімнаті: температура й вологість шкалами, температура за добу і підсумки, як було на її сторінці
    expect(SensorBlocks.defaults(const ['temperature', 'humidity', 'pressure']), const [
      SensorBlock('gauge', 'temperature'),
      SensorBlock('gauge', 'humidity'),
      SensorBlock('line', 'temperature', wide: true),
      SensorBlock('stats', 'temperature', wide: true),
    ]);
    // брелок із газовим датчиком: якість повітря головна
    expect(SensorBlocks.defaults(const ['temperature', 'humidity', 'pressure', 'iaq', 'eco2']).first, const SensorBlock('gauge', 'iaq'));
    // одна температура — одна шкала, графік, підсумки; нічого — нічого
    expect(SensorBlocks.defaults(const ['temperature']).length, 3);
    expect(SensorBlocks.defaults(const []), isEmpty);
  });

  test('свій набір: додати, вище/нижче серед показаних, прибрати, повернути типовий; зберігається', () async {
    SharedPreferences.setMockInitialValues({});
    SensorBlocks.resetForTest();
    const id = 'AA:BB:CC:DD:EE:01';
    const keys = ['temperature', 'humidity'];
    expect(SensorBlocks.custom(id), isNull);
    await SensorBlocks.add(id, keys, const SensorBlock('number', 'humidity'));
    final all = SensorBlocks.all(id, keys);
    expect(all.length, 5);
    expect(all.last, const SensorBlock('number', 'humidity'));
    await SensorBlocks.move(id, keys, 4, -1);
    expect(SensorBlocks.all(id, keys)[3], const SensorBlock('number', 'humidity'));
    // показник, якого датчик зараз не шле, лишається в наборі, але не показується і не заважає стрілкам
    await SensorBlocks.setAll(id, const [
      SensorBlock('gauge', 'temperature'),
      SensorBlock('gauge', 'co2'),
      SensorBlock('line', 'humidity'),
    ]);
    expect([for (final (i, _) in SensorBlocks.shown(id, keys)) i], [0, 2]);
    await SensorBlocks.move(id, keys, 2, -1);
    expect(SensorBlocks.all(id, keys).map((b) => b.key), ['humidity', 'co2', 'temperature']);
    await SensorBlocks.remove(id, keys, 1);
    expect(SensorBlocks.all(id, keys).length, 2);
    // збережено: нове завантаження бачить те саме
    final saved = (await SharedPreferences.getInstance()).getString('sensor_blocks')!;
    expect(SensorBlocks.decode(saved)[id]!.map((b) => b.key), ['humidity', 'temperature']);
    await SensorBlocks.reset(id);
    expect(SensorBlocks.custom(id), isNull);
    expect(SensorBlocks.all(id, keys), SensorBlocks.defaults(keys));
  });

  test('демо: історія сходиться до значення зараз, давніше не змінюється', () {
    final to = DateTime(2026, 12, 24, 12);
    final t0 = to.millisecondsSinceEpoch / 1000;
    final pts = [
      for (var i = 24; i >= 0; i--) [t0 - i * 1800.0, 20.0, 19.5, 20.5],
    ];
    final r = demoToNow(pts, 18, to);
    expect(r.length, pts.length);
    expect(r.first, pts.first);
    expect(r[pts.length - 7], pts[pts.length - 7]); // 3 год тому — ще без змін
    expect(r.last[1], closeTo(18, 1e-9));
    expect(r.last[2], closeTo(17.5, 1e-9));
    expect(r[pts.length - 2][1], inExclusiveRange(18, 20)); // плавно, без сходинки
    expect(demoToNow(pts, null, to), same(pts));
  });

  test('слова, кольори й числа блоків', () {
    final co2 = blockMetric('co2');
    expect(blockWord(co2, 650)!.$1, 'норма');
    expect(blockWord(co2, 1500)!.$1, 'погано');
    expect(blockValueColor(co2, 650), kGood);
    expect(blockWord(blockMetric('humidity'), 25)!.$1, 'сухо');
    expect(blockWord(blockMetric('temperature'), 21)!.$1, 'комфорт');
    // надворі — вуличні зони, вологість без «норми»
    expect(blockWord(blockMetric('temperature', outdoor: true), -5)!.$1, 'холодно');
    expect(blockWord(blockMetric('humidity', outdoor: true), 90), isNull);
    // якість повітря мітки — словами шкали Bosch, з тими самими межами, що на Головній
    final iaq = blockMetric('iaq');
    expect(blockWord(iaq, 40)!.$1, 'добре');
    expect(blockWord(iaq, 120)!.$1, 'гірше');
    expect(iaq.zone(120), 1);
    expect(bv(blockMetric('temperature'), 21.46), '21.5°');
    expect(bv(blockMetric('humidity'), 44.4), '44%');
    expect(bv(co2, 612), '612 ppm');
    expect(bv(co2, 612, unit: false), '612');
    expect(bv(blockMetric('eco2'), 620), '~620 ppm');
    expect(bv(blockMetric('voc_index'), 98), '98');
  });

  group('на екрані', () {
    late Station st;
    late String tagId;

    Future<void> setUpStation(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      SensorBlocks.resetForTest();
      BlockData.clear();
      BlockData.fake = fakeRows;
      st = Station();
      await tester.runAsync(() async {
        await st.connect(DemoTransport());
        await TagStore.demo(st);
      });
      tagId = sensorOrder(st).firstWhere((m) => m != kStationSensor && sensorKeys(st, m).contains('temperature'));
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(412, 2400);
      addTearDown(tester.view.reset);
      addTearDown(() => BlockData.fake = null);
    }

    testWidgets('кожен вид блоку за кожен час, пів ширини й на всю — без помилок і переповнень', (tester) async {
      await setUpStation(tester);
      // ще брелок із газовим датчиком (якість повітря й eCO₂), якого чує лише телефон
      const fob = 'D4:8A:FC:12:44:C9';
      TagStore.heard.value = {
        ...TagStore.heard.value,
        fob: SensorSeen(fob)
          ..airsensor = true
          ..seen = DateTime.now()
          ..vals.addAll({'temperature': 22.4, 'humidity': 41, 'pressure': 1008, 'iaq': 86, 'eco2': 720}),
      };
      TagStore.tags.value = [...TagStore.tags.value, TagMeta(fob, name: 'Брелок', group: kCarryGroup, kind: 'carry')];
      expect(sensorKeys(st, fob), containsAll(['iaq', 'eco2']));
      final ids = sensorOrder(st);
      expect(ids, containsAll([kStationSensor, tagId, fob]));
      for (final id in ids) {
        final src = BlockSrc(st, id);
        for (final k in src.keys) {
          for (final kind in blockKinds) {
            for (final p in blockPeriods) {
              for (final wide in [false, true]) {
                final b = SensorBlock(kind, k, period: p, wide: wide);
                await tester.pumpWidget(
                  MaterialApp(
                    theme: buildTheme(),
                    home: Scaffold(
                      body: Center(
                        child: SizedBox(
                          width: wide ? 380 : 185,
                          child: ListenableBuilder(
                            listenable: BlockData.version,
                            builder: (_, _) => BlockCard(src: src, block: b),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
                await tester.pump(const Duration(milliseconds: 20));
                await tester.pump(const Duration(milliseconds: 20));
                expect(tester.takeException(), isNull, reason: '$id $b');
                expect(find.byType(BlockCard), findsOneWidget);
              }
            }
          }
        }
      }
    });

    testWidgets('розділ: типовий набір, «Змінити» ↑ ↓ ×, повернути як було; додати з копією на інший датчик', (
      tester,
    ) async {
      await setUpStation(tester);
      final src = BlockSrc(st, tagId);
      final keys = src.keys;
      final n = SensorBlocks.defaults(keys).length;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [SensorBlocksSection(src: src)],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(BlockCard), findsNWidgets(n));
      expect(tester.takeException(), isNull);

      // «Змінити»: над кожним блоком ↑ ↓ ×
      await tester.tap(find.text('Змінити'));
      await tester.pump();
      expect(find.byTooltip('Прибрати блок'), findsNWidgets(n));
      await tester.tap(find.byTooltip('Нижче').first);
      await tester.pump();
      expect(SensorBlocks.all(src.id, keys)[1], SensorBlocks.defaults(keys)[0]);
      await tester.tap(find.byTooltip('Прибрати блок').first);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(BlockCard), findsNWidgets(n - 1));
      expect(find.text('Блок прибрано'), findsOneWidget);
      await tester.tap(find.text('Повернути як було спочатку'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(SensorBlocks.custom(src.id), isNull);
      expect(find.byType(BlockCard), findsNWidgets(n));
      await tester.tap(find.text('Готово'));
      await tester.pump();
      expect(find.byTooltip('Прибрати блок'), findsNothing);

      // затиснути блок — аркуш «Змінити блок»
      await tester.longPress(find.byType(BlockCard).first);
      await tester.pumpAndSettle();
      expect(find.textContaining('Змінити блок на сторінці'), findsOneWidget);
      expect(find.text('Прибрати'), findsOneWidget);
      await tester.tap(find.text('Скасувати'));
      await tester.pumpAndSettle();

      // «Додати»: число, і такий самий блок на станції
      await tester.ensureVisible(find.text('Додати шкалу чи графік'));
      await tester.tap(find.text('Додати шкалу чи графік'));
      await tester.pumpAndSettle();
      expect(find.text('Додати на сторінку «${src.name}»'), findsOneWidget);
      // вибір — лише з того, що мітка міряє
      expect(find.widgetWithText(ChoiceChip, 'CO₂'), findsNothing);
      await tester.tap(find.text('Число'));
      await tester.pump();
      final other = find.widgetWithText(CheckboxListTile, BlockSrc(st, kStationSensor).name);
      await tester.ensureVisible(other);
      await tester.tap(other);
      await tester.pump();
      await tester.tap(find.text('Додати на сторінку'));
      await tester.pumpAndSettle();
      expect(find.byType(BlockCard), findsNWidgets(n + 1));
      expect(SensorBlocks.all(src.id, keys).last.kind, 'number');
      expect(SensorBlocks.custom(kStationSensor)!.last, SensorBlocks.all(src.id, keys).last);
      expect(find.textContaining('Додано число'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('дотик до блоку — графік докладно з «Підсумками» мітки', (tester) async {
      await setUpStation(tester);
      final src = BlockSrc(st, tagId);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMetricSheet(context, src, 'temperature'),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Доба'), findsOneWidget);
      expect(find.textContaining('мін '), findsOneWidget);
      expect(find.text('Додати такий графік на сторінку'), findsOneWidget);
      expect(find.textContaining('Підсумки'), findsWidgets);
      await tester.tap(find.text('Тиждень'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
    });
  });
}
