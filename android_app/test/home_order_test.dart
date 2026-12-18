import 'package:airstation_app/services/app_mode.dart';
import 'package:airstation_app/services/home_layout.dart';
import 'package:airstation_app/services/home_order.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/home_page.dart';
import 'package:airstation_app/ui/home_order_page.dart';
import 'package:airstation_app/ui/tags_ui.dart';
import 'package:airstation_app/ui/well_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Картки Головної: свій порядок, сховані, і «мітки вище за станцію» завжди узгоджені', () async {
    SharedPreferences.setMockInitialValues({});
    await AppMode.load();
    await HomeOrder.load();
    expect(HomeOrder.order.value, ['air', 'well', 'norm', 'day', 'tiles', 'tags']);
    expect(HomeOrder.custom, isFalse);

    // старий перемикач «Мітки вище за станцію» — і порядок за ним
    await AppMode.setHomeFirst('tags');
    expect(HomeOrder.order.value, ['tags', 'air', 'well', 'norm', 'day', 'tiles']);
    expect(HomeOrder.custom, isFalse);

    // свій порядок: мітки посередині → перемикач вимикається; невідоме й повтори — геть, забуте — на своє місце
    await HomeOrder.set(['norm', 'air', 'tags', 'bogus', 'air', 'tiles']);
    expect(HomeOrder.order.value, ['norm', 'well', 'air', 'day', 'tags', 'tiles']);
    expect(AppMode.homeFirst.value, 'station');
    expect(HomeOrder.custom, isTrue);

    // мітки першими в аркуші → перемикач теж «мітки першими»
    await HomeOrder.set(['tags', 'norm', 'well', 'air', 'day', 'tiles']);
    expect(AppMode.homeFirst.value, 'tags');
    // а перемикач назад — мітки в кінець, решта як була
    await AppMode.setHomeFirst('station');
    expect(HomeOrder.order.value, ['norm', 'well', 'air', 'day', 'tiles', 'tags']);

    await HomeOrder.show('well', false);
    expect(HomeOrder.hidden.value, {'well'});

    // після перезапуску — те саме
    HomeOrder.order.value = const ['air'];
    HomeOrder.hidden.value = const {};
    await HomeOrder.load();
    expect(HomeOrder.order.value, ['norm', 'well', 'air', 'day', 'tiles', 'tags']);
    expect(HomeOrder.hidden.value, {'well'});

    await HomeOrder.show('well', true);
    await HomeOrder.reset();
    expect(HomeOrder.order.value, ['air', 'well', 'norm', 'day', 'tiles', 'tags']);
    expect(HomeOrder.custom, isFalse);
    final p = await SharedPreferences.getInstance();
    expect(p.getStringList('home_order'), isNull);
  });

  testWidgets('Головна йде за порядком карток; сховане не видно; аркуш відкривається', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await AppMode.load();
      await HomeOrder.load();
    });
    final st = Station();
    await tester.runAsync(() async {
      await st.connect(DemoTransport());
      await TagStore.demo(st);
    });
    HomeLayout.layout.value = 'overview';
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 3000);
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

    double top(Finder f) => tester.getTopLeft(f.first).dy;

    await pump();
    expect(top(find.byType(WellCard)), lessThan(top(find.byType(TagsSection))));

    await tester.runAsync(() => HomeOrder.set(['tags', 'air', 'well', 'norm', 'day', 'tiles']));
    await pump();
    expect(top(find.byType(TagsSection)), lessThan(top(find.byType(WellCard))));

    // затиснули «Самопочуття» → аркуш; сховали саме цю картку — аркуш живе далі (поворот екрана, ручка)
    await tester.longPress(find.byType(WellCard));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final sheet = find.byType(BottomSheet);
    expect(find.descendant(of: sheet, matching: find.text('Картки Головної')), findsOneWidget);
    final row = find.ancestor(
      of: find.descendant(of: sheet, matching: find.text('Самопочуття')),
      matching: find.byType(ListTile),
    );
    await tester.tap(find.descendant(of: row, matching: find.byType(Switch)));
    await tester.pump();
    expect(HomeOrder.hidden.value, {'well'});
    expect(find.byType(WellCard), findsNothing);
    tester.view.physicalSize = const Size(420, 2900);
    await tester.pump();
    await tester.dragFrom(tester.getTopLeft(sheet) + const Offset(200, 12), const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
    Navigator.of(tester.element(sheet)).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));

    await pump();
    expect(find.byType(WellCard), findsNothing);
    expect(find.text('Переставити картки'), findsOneWidget);

    // кнопка внизу Головної — аркуш із вимикачами
    await tester.tap(find.text('Переставити картки'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Картки Головної'), findsOneWidget);
    for (final it in homeItems.values) {
      expect(find.text(it.$2), findsWidgets);
    }
    expect(find.text('сховано'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.runAsync(() async {
      await HomeOrder.reset();
      await st.disconnect();
    });
  });
}
