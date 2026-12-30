import 'package:airstation_app/services/notif_log.dart';
import 'package:airstation_app/services/widget_prefs.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/account_page.dart';
import 'package:airstation_app/ui/air_report_page.dart';
import 'package:airstation_app/ui/charts_page.dart';
import 'package:airstation_app/ui/diary_page.dart';
import 'package:airstation_app/ui/diary_quick_page.dart';
import 'package:airstation_app/ui/diary_risk_page.dart';
import 'package:airstation_app/ui/notif_open.dart';
import 'package:airstation_app/ui/photos_page.dart';
import 'package:airstation_app/ui/tags_pages.dart';
import 'package:airstation_app/ui/where_map_page.dart';
import 'package:airstation_app/ui/whereabouts_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotifLog.unread.value = 0;
  });

  test('кожне сповіщення додатка має свою сторінку', () {
    final st = Station();
    Widget page(String t) => notifDest(st, t)!.page!();
    expect((page('air:voc_index') as ChartsPage).initial, 'voc_index');
    expect((page('air_report:morning') as AirReportPage).initial, 'morning');
    expect(page('diary'), isA<DiaryPage>());
    expect(page('diary_day'), isA<DiaryPage>());
    expect((page('diary_quick') as DiaryQuickPage).risk, isNull);
    expect((page('diary_quick:moon') as DiaryQuickPage).risk, 'moon');
    expect((page('diary_risk:dry') as DiaryRiskPage).focus, 'dry');
    expect((page('tag:AA:BB:CC:DD:EE:FF') as TagPage).mac, 'AA:BB:CC:DD:EE:FF');
    expect(page('photos'), isA<PhotosPage>());
    expect(page('airstation://people'), isA<AccountPage>());
    expect((page('airstation://wheremap') as WhereMapPage).station, st);
    expect(page('airstation://where'), isA<WhereaboutsPage>());
    expect(notifDest(st, 'airstation://link')!.page, isNull, reason: 'аркуш «Хто з ким з\'єднаний»');
    expect(notifDest(st, 'щось нове'), isNull);
    expect(notifDest(st, ''), isNull);
  });

  test('сповіщення попередньої версії (без адреси): сторінка за каналом і текстом', () {
    final st = Station();
    String? id(String channel, [String body = '']) => notifDest(st, '', channel: channel, body: body)?.id;
    expect(id('air_alerts', 'VOC 333 — вище порогу 250.'), 'air:voc_index');
    expect(id('air_alerts', 'PM2.5 41 мкг/м³ — вище порогу 35.'), 'air:pm2_5');
    expect(id('air_alerts', 'PM10 90 мкг/м³ — вище порогу 75.'), 'air:pm10');
    expect(id('air_alerts', 'CO₂ 1350 ppm (поріг 1200). Провітріть приміщення.'), 'air:co2');
    expect(id('station'), 'airstation://link');
    expect(id('photo_send'), 'photos');
    expect(id('diary'), 'diary');
    expect(id('people'), 'airstation://people');
  });

  test('тап по сповіщенню служби приходить тим самим шляхом, що й з віджетів', () {
    for (final p in ['where', 'wheremap', 'link']) {
      expect(decodeWidgetLaunch(Uri.parse('airstation://$p'))?.page, p);
      expect(notifDest(Station(), 'airstation://$p'), isNotNull);
    }
  });

  testWidgets('тап: одразу сторінка; удруге — без копії; прочитане зникає з дзвіночка', (t) async {
    final st = Station(), nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Text('Головна')));
    await t.runAsync(() async {
      await NotifLog.refreshUnread();
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    // як від попередньої версії: у журналі без адреси
    final old = (await t.runAsync(() => NotifLog.add('Якість повітря', 'VOC 333 — вище порогу 250.', channel: 'air_alerts')))!;
    await t.runAsync(() => NotifLog.add('Інше', 'ще не бачили', channel: 'station'));
    expect(NotifLog.unread.value, 2);

    for (var i = 0; i < 2; i++) {
      expect(await t.runAsync(() => openNotif(() => nav.currentState, st, old.key, '')), isTrue);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pumpAndSettle();
      expect(t.widget<ChartsPage>(find.byType(ChartsPage)).initial, 'voc_index');
    }
    expect(NotifLog.unread.value, 1, reason: 'прочитали лише одне');
    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(find.text('Головна'), findsOneWidget, reason: 'назад — одразу на Головну');

    // аркуш зв'язків: другий тап не кладе другого
    for (var i = 0; i < 2; i++) {
      openNotifDest(nav.currentState!, st, notifDest(st, 'airstation://link')!);
      await t.pumpAndSettle();
      expect(find.text('Хто з ким з\'єднаний'), findsOneWidget);
    }
    // про таке сповіщення нічого не відомо → викликач покаже повний текст
    expect(await t.runAsync(() => openNotif(() => nav.currentState, st, 'немає', '')), isFalse);
  });

  // Flutter розбирає назву маршруту як адресу (Uri.parse): «diary_risk:dry» — не адреса, навігатор ламався
  // посеред переходу, і замість сторінки лишався чорний екран (збірки 132–135).
  for (final target in [
    'air:voc_index', 'tag:AA:BB:CC:DD:EE:FF', 'photos', 'diary', 'diary_day', 'diary_quick', 'diary_quick:moon', //
    'diary_risk', 'diary_risk:dry', 'air_report:morning', 'air_report:week', //
    'airstation://people', 'airstation://where', 'airstation://wheremap', 'airstation://link',
  ]) {
    testWidgets('тап справді відкриває сторінку, двічі поспіль і назад: $target', (t) async {
      final st = Station(), nav = GlobalKey<NavigatorState>();
      await t.pumpWidget(MaterialApp(navigatorKey: nav, home: const Scaffold(body: Text('Головна'))));
      final d = notifDest(st, target)!;
      for (var i = 0; i < 2; i++) {
        openNotifDest(nav.currentState!, st, d);
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(t.takeException(), isNull);
        final page = d.page?.call().runtimeType;
        expect(page == null ? find.text('Хто з ким з\'єднаний') : find.byType(page), findsOneWidget);
      }
      nav.currentState!.pop();
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Головна'), findsOneWidget);
      expect(nav.currentState!.canPop(), isFalse);
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 60));
    });
  }

  testWidgets('графік відкрили ще без зв\'язку: дані з\'являються самі, щойно є станція', (t) async {
    final st = Station();
    await t.pumpWidget(MaterialApp(home: ChartsPage(station: st, initial: 'voc_index')));
    await t.pump();
    expect(find.text('Замало даних за цей період'), findsNothing);
    final before = find.textContaining('Exception').evaluate().length;
    expect(before, 1, reason: 'без зв\'язку — помилка');
    await t.runAsync(() async {
      await st.connect(DemoTransport());
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await t.pump();
    expect(find.textContaining('Exception'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await t.runAsync(st.disconnect);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 10));
  });
}
