import 'package:airstation_app/services/app_mode.dart';
import 'package:airstation_app/services/home_layout.dart';
import 'package:airstation_app/services/house_order.dart';
import 'package:airstation_app/services/recent_values.dart';
import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/home_house.dart';
import 'package:airstation_app/ui/home_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

TagView tag(String mac, String group, String kind, Map<String, dynamic> vals, {int age = 10}) => TagView(
  TagMeta(mac)
    ..group = group
    ..kind = kind,
  vals: vals,
  age: age,
  phoneAge: age,
  phonePeriod: 2,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const t = 1800000000; // довільна «зараз», секунди

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await RecentValues.load();
  });

  test('різкий стрибок: зростання й спад за пів години, дрібне й давнє — не стрибок', () {
    RecentValues.add('bath|humidity', 34, at: t - 600);
    RecentValues.add('bath|humidity', 36, at: t - 400);
    final j = RecentValues.jump('bath', 'humidity', 68, at: t)!;
    expect(j.up, isTrue);
    expect(j.delta, 34);
    expect(j.minutes, 10); // від найнижчого значення
    expect(RecentValues.jump('bath', 'humidity', 40, at: t), isNull); // +6% — звичайне коливання

    // CO₂ упав після провітрювання
    RecentValues.add('st|co2', 1400, at: t - 900);
    final d = RecentValues.jump('st', 'co2', 900, at: t)!;
    expect(d.up, isFalse);
    expect(d.delta, -500);
    expect(d.minutes, 15);

    // понад пів години тому — уже не «щойно»
    RecentValues.add('kid|humidity', 30, at: t - 2400);
    expect(RecentValues.jump('kid', 'humidity', 68, at: t), isNull);

    expect(RecentValues.deltaText('humidity', 34), '+34%');
    expect(RecentValues.deltaText('temperature', -2.46), '−2.5°');
    expect(RecentValues.deltaText('co2', -500), '−500');
  });

  test('журнал: точка не частіше ніж раз на 2 хв', () {
    RecentValues.add('a|humidity', 30, at: t - 300);
    RecentValues.add('a|humidity', 60, at: t - 250); // за 50 с після попередньої — не пишемо
    // якби 60 записалось, це був би спад на 20; а так — зростання на 10 від 30
    final j = RecentValues.jump('a', 'humidity', 40, at: t)!;
    expect(j.delta, 10);
    expect(j.minutes, 5);
  });

  test('журнал зберігається й читається знову; надворі не пишемо', () async {
    final st = Station()..state = {'name': 'AirStation', 'room': 'Вітальня', 'sensors': {}};
    final rooms = Rooms.build(
      [st],
      tags: [
        tag('AA:00:00:00:00:05', 'Ванна', 'room', {'temperature': 23.0, 'humidity': 34}),
        tag('AA:00:00:00:00:06', '', 'outdoor', {'temperature': -3.0, 'humidity': 90}),
      ],
    );
    RecentValues.record(rooms, now: t - 600);
    await RecentValues.save(force: true);
    await RecentValues.load();
    expect(RecentValues.jump('AA:00:00:00:00:05', 'humidity', 68, at: t)?.delta, 34);
    expect(RecentValues.jump('AA:00:00:00:00:06', 'humidity', 40, at: t), isNull);
  });

  testWidgets('Головна: різкий стрибок видно на плитці кімнати', (tester) async {
    await tester.runAsync(() async {
      await AppMode.load();
      await HouseOrder.load();
      await HouseView.load();
    });
    final st = Station();
    await tester.runAsync(() async {
      await st.connect(DemoTransport());
      await TagStore.demo(st);
    });
    RecentValues.demoJump(); // 5 хв тому в спальні було 34%, зараз 52%
    HomeLayout.layout.value = 'rooms';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 3200);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: DashboardTab(station: st, onOpenChart: (_) {}, onAll: () {}, onWell: () {}, onControl: () {}),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(RoomTile), findsWidgets);
    expect(find.textContaining('вологість +18% за'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(st.disconnect);
  });
}
