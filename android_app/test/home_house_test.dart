import 'package:airstation_app/services/app_mode.dart';
import 'package:airstation_app/services/here_weather.dart';
import 'package:airstation_app/services/home_layout.dart';
import 'package:airstation_app/services/house_order.dart';
import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/services/with_me.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/home_house.dart';
import 'package:airstation_app/ui/home_order_page.dart';
import 'package:airstation_app/ui/home_page.dart';
import 'package:airstation_app/ui/home_with_me.dart';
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

  test('«Дім» — типова Головна; хто колись вибрав інший вигляд, переходить на «Дім» один раз', () async {
    // свіжа установка: «Дім», і нічого не записано (порожні налаштування вмикають простий вигляд)
    SharedPreferences.setMockInitialValues({});
    HomeLayout.layout.value = 'rooms';
    await HomeLayout.load();
    expect(HomeLayout.layout.value, 'rooms');
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
    expect(HomeLayout.names['rooms'], 'Дім');

    // колись вибрали «Огляд» — після оновлення «Дім»
    SharedPreferences.setMockInitialValues({'home_layout': 'overview'});
    await HomeLayout.load();
    expect(HomeLayout.layout.value, 'rooms');
    // а вибрали «Огляд» знову — так і лишається
    await HomeLayout.setLayout('overview');
    HomeLayout.layout.value = 'rooms';
    await HomeLayout.load();
    expect(HomeLayout.layout.value, 'overview');
  });

  test('картки «Дому»: свій порядок без невідомих і повторів, сховані, скидання', () async {
    SharedPreferences.setMockInitialValues({
      'house_order': ['rooms', 'bogus', 'sum', 'rooms'],
      'house_off': ['dev', 'nope'],
    });
    await HouseOrder.load();
    // нова картка («Зі мною») стає на своє типове місце й у збереженому порядку
    expect(HouseOrder.order.value, ['me', 'rooms', 'out', 'sum', 'well', 'dev']);
    expect(HouseOrder.hidden.value, {'dev'});
    expect(HouseOrder.custom, isTrue);
    await HouseOrder.reset();
    expect(HouseOrder.order.value, HouseOrder.all);
    expect(HouseOrder.hidden.value, isEmpty);
    expect(HouseOrder.custom, isFalse);
    expect(houseItems.keys, HouseOrder.all);
  });

  test('плитки: що міряє датчик (з того, що він надсилає), стан кімнати одним рядком', () {
    final st = Station()
      ..state = {
        'name': 'AirStation',
        'room': 'Вітальня',
        'sensors': {'temperature': 22.0},
      };
    final rooms = Rooms.build(
      [st],
      tags: [
        tag('AA:00:00:00:00:02', 'Спальня', 'room', {
          'temperature': 21.0,
          'humidity': 25,
          'pressure': 1000,
          'battery': 80,
        }),
        // газ мітки ще калібрується — якість повітря не оцінюємо
        tag('AA:00:00:00:00:03', 'Кухня', 'room', {'temperature': 22.0, 'humidity': 45, 'iaq': 220, 'iaq_cal': 40}),
        tag('AA:00:00:00:00:04', '', 'carry', {'temperature': 30.0, 'humidity': 20}, age: 4000),
      ],
    );
    Room room(String t) => rooms.firstWhere((r) => r.title == t);

    expect(roomCaps(room('Спальня')), ['t', 'h', 'p']);
    expect(roomCaps(room('Кухня')), ['t', 'h', 'gas']);
    expect(capsOf(['co2', 'pm2_5', 'pm10', 'voc_index', 'battery']), ['co2', 'pm', 'gas']);
    expect(roomIn(room('Кухня')), 'на кухні');
    expect(roomIn(room('З собою')), 'біля вас');

    final bed = roomState(room('Спальня'));
    expect(bed.text, 'сухо — зволожте');
    expect(bed.level, greaterThan(0));
    expect(roomState(room('Кухня')).text, 'комфорт');
    // брелок не чути — його взяли з собою: не «мовчить», а «не поруч»
    final fob = roomState(room('З собою'));
    expect(fob.level, isNull);
    expect(fob.text, 'не поруч · 1 год тому');
    expect(quietText(2400), 'мовчить 40 хв');
  });

  testWidgets('Головна «Дім»: підсумок, надворі, кімнати; «Детально» для всіх плиток; сховане не видно', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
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
    HomeLayout.layout.value = 'rooms';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 3200);
    addTearDown(tester.view.reset);
    Future<void> pump() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: DashboardTab(station: st, onOpenChart: (_) {}, onAll: () {}, onWell: () {}, onControl: () {}),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    await pump();
    expect(find.byType(HouseSummaryCard), findsOneWidget);
    expect(find.byType(HouseOutdoorCard), findsOneWidget);
    expect(find.byType(RoomTile), findsWidgets);
    expect(find.textContaining('Магнітна буря', findRichText: true), findsOneWidget);
    // коротко — без рядка «мітка …», «Детально» вмикає його в усіх плитках разом
    expect(find.text('мітка Спальня'), findsNothing);
    await tester.tap(find.text('Детально'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(HouseView.full.value, isTrue);
    expect(find.text('мітка Спальня'), findsOneWidget);

    await tester.runAsync(() => HouseOrder.show('out', false));
    await pump();
    expect(find.byType(HouseOutdoorCard), findsNothing);
    expect(find.text('Переставити картки'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.runAsync(() async {
      await HouseOrder.reset();
      await HouseView.setFull(false);
      await st.disconnect();
    });
  });

  test('дім одним рядком, поки ви не вдома', () {
    final st = Station();
    List<Room> rooms(List<TagView> tags) => Rooms.build([st], tags: tags);
    final fob = tag('AA:00:00:00:00:09', '', 'carry', {'temperature': 17.0, 'humidity': 50});
    final kitchen = tag('AA:00:00:00:00:01', 'Кухня', 'room', {'temperature': 21.6, 'humidity': 45});
    // брелок — не дім: його клімат у рядок не йде
    expect(HouseAwayLine.summary(rooms([fob, kitchen])), (0, 'усе добре · 22°'));
    final dry = HouseAwayLine.summary(
      rooms([
        fob,
        kitchen,
        tag('AA:00:00:00:00:02', 'Спальня', 'room', {'temperature': 20.6, 'humidity': 24}),
      ]),
    );
    expect(dry.$2, 'у спальні сухо, 24%');
    expect(dry.$1, greaterThan(0));
    final two = HouseAwayLine.summary(
      rooms([
        tag('AA:00:00:00:00:02', 'Спальня', 'room', {'temperature': 21.0, 'humidity': 24}),
        tag('AA:00:00:00:00:03', 'Ванна', 'room', {'temperature': 24.0, 'humidity': 85}),
      ]),
    );
    expect(two.$2, endsWith(' · і ще 1'));
    expect(
      HouseAwayLine.summary(
        rooms([
          tag('AA:00:00:00:00:02', 'Спальня', 'room', {'temperature': 21.0}, age: 9000),
        ]),
      ),
      (null, 'датчики зараз не на зв’язку'),
    );
    expect(HouseAwayLine.summary(rooms([fob])), (null, 'кімнат ще немає'));
  });

  testWidgets('не вдома з брелоком: зверху «Зі мною» і погода тут, дім одним рядком; удома — як було', (tester) async {
    SharedPreferences.setMockInitialValues({});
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
    HomeLayout.layout.value = 'rooms';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 3200);
    addTearDown(tester.view.reset);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    WithMe.state.value = WithMeState(
      away: true,
      since: now - 3600,
      fob: WithMeFob(
        'D4:8A:FC:12:B4:0C',
        ts: now - 240,
        name: 'Ключі',
        vals: {'temperature': 17.6, 'humidity': 52, 'pressure': 1016},
        iaq: 38,
      ),
    );
    HereWeather.now.value = HereWx(t: 4.2, h: 81, wind: 14, code: 3, lat: 50.4, lon: 30.6, at: DateTime.now());
    Future<void> pump() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(),
          home: Scaffold(
            body: DashboardTab(station: st, onOpenChart: (_) {}, onAll: () {}, onWell: () {}, onControl: () {}),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }

    await pump();
    expect(find.byType(WithMeCard), findsOneWidget);
    expect(find.text('Зі мною'), findsOneWidget);
    expect(find.text('17.6°'), findsOneWidget);
    expect(find.text('Повітря добре'), findsOneWidget);
    expect(find.textContaining('Погода тут', findRichText: true), findsOneWidget);
    expect(find.byType(HouseAwayLine), findsOneWidget);
    // кімнат, підсумку, надворі вдома й пристроїв не видно — дім одним рядком
    expect(find.byType(RoomTile), findsNothing);
    expect(find.byType(HouseSummaryCard), findsNothing);
    expect(find.byType(HouseOutdoorCard), findsNothing);
    expect(find.byType(HouseDevices), findsNothing);
    // «Зі мною» сховали в «Картках Головної» — Головна як удома
    await tester.runAsync(() => HouseOrder.show('me', false));
    await pump();
    expect(find.byType(WithMeCard), findsNothing);
    expect(find.byType(HouseSummaryCard), findsOneWidget);
    await tester.runAsync(() => HouseOrder.show('me', true));
    // повернулись додому — звичайна Головна
    WithMe.state.value = WithMeState(fob: WithMe.state.value.fob);
    await pump();
    expect(find.byType(WithMeCard), findsNothing);
    expect(find.byType(RoomTile), findsWidgets);
    expect(tester.takeException(), isNull);

    WithMe.state.value = const WithMeState();
    HereWeather.now.value = null;
    await tester.runAsync(() async {
      await HouseOrder.reset();
      await st.disconnect();
    });
  });

  testWidgets('затиснути плитку: одна мітка — її меню; кімната зі станцією — що в кімнаті й «Кімнати дому»', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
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

    Finder tile(String room) => find.ancestor(of: find.text(room), matching: find.byType(RoomTile)).first;
    // кімната станції: станція й «Кімнати дому»
    await tester.longPress(tile('Вітальня'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Станція AirStation'), findsOneWidget);
    expect(find.text('Кімнати дому'), findsOneWidget);
    Navigator.of(tester.element(find.text('Кімнати дому'))).pop();
    await tester.pump(const Duration(milliseconds: 500));

    // одна мітка — її звичне меню (назва, де мітка, на Головній)
    await tester.longPress(tile('Спальня'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Де мітка'), findsOneWidget);
    expect(find.text('Показувати на Головній'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(st.disconnect);
  });
}
