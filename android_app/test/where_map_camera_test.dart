import 'package:airstation_app/services/whereabouts.dart';
import 'package:airstation_app/ui/where_map_page.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Учора — довга дорога з півночі на південь і назад (≈ 6,7 км в один бік): на екрані трек високий і
/// вузький, масштаб визначає висота — саме такий ховався низом під панель. Позавчора — коротка прогулянка
/// на схід (≈ 2 км): трек широкий і зовсім іншого розміру. З [_diagonal] учорашня дорога йде навскоси, на
/// південний захід: дім опиняється в правому верхньому куті карти — там, де дві круглі кнопки.
var _diagonal = false;

Future<Object?> _server(String method, String path, Map<String, dynamic>? body) async {
  final uri = Uri.parse(path);
  if (uri.path.endsWith('/history')) return {'key': 'pressure', 'pts': <dynamic>[]};
  if (uri.path.endsWith('/now') || method != 'GET') return <String, dynamic>{};
  final now = DateTime.now();
  final rows = <Map<String, dynamic>>[];
  void add(DateTime day, double minute, double lat, double lon, String src) => rows.add({
    'ts': day.add(Duration(seconds: (minute * 60).round())).millisecondsSinceEpoch ~/ 1000,
    'tz': now.timeZoneOffset.inMinutes,
    'lat': lat,
    'lon': lon,
    'acc': 12,
    'src': src,
    'why': 'телефон чує брелок, інших міток поруч немає',
    'heard': <String, dynamic>{},
    // з повітрям і погодою картка точки висока, як у справжніх записах: рядок причини й два ряди значень
    'air': {'t_in': 21.5, 'h_in': 45, 'co2': 800, 'pm25_in': 7},
    'wx': {'t_out': 3.0, 'h_out': 80, 'p': 1012, 'wind': 10, 'pm25_out': 12},
  });
  final home = _diagonal ? (50.4500, 30.5600) : (50.4500, 30.5200);
  final south = _diagonal ? (50.3900, 30.4800) : (50.3900, 30.5230);
  final east = (home.$1 + 0.0005, home.$2 + 0.03);

  final walk = DateTime(now.year, now.month, now.day - 2);
  for (var m = 540.0; m < 600; m += 2) {
    add(walk, m, home.$1, home.$2, 'station');
  }
  for (var k = 1; k < 20; k++) {
    add(walk, 600.0 + k, home.$1 + (east.$1 - home.$1) * k / 20, home.$2 + (east.$2 - home.$2) * k / 20, 'away');
  }
  for (var m = 620.0; m <= 660; m += 2) {
    add(walk, m, east.$1, east.$2, 'away');
  }

  final trip = DateTime(now.year, now.month, now.day - 1);
  for (var m = 420.0; m < 480; m += 2) {
    add(trip, m, home.$1, home.$2, 'station');
  }
  for (var k = 1; k < 30; k++) {
    add(trip, 480.0 + k, home.$1 + (south.$1 - home.$1) * k / 30, home.$2 + (south.$2 - home.$2) * k / 30, 'away');
  }
  for (var m = 510.0; m < 600; m += 2) {
    add(trip, m, south.$1, south.$2, 'away');
  }
  for (var k = 1; k < 30; k++) {
    // назад — іншою вулицею, трохи західніше
    add(trip, 600.0 + k, south.$1 + (home.$1 - south.$1) * k / 30, south.$2 + (home.$2 - south.$2) * k / 30 - 0.006, 'away');
  }
  for (var m = 630.0; m <= 720; m += 2) {
    add(trip, m, home.$1, home.$2, 'station');
  }
  return {'rows': rows};
}

void main() {
  const map = Size(412, 784);

  test('вільна частина карти: під кнопкою показника й над панеллю; на низькому екрані — не менше третини', () {
    expect(mapFree(map, 150), const Rect.fromLTRB(0, 52, 412, 618));
    expect(mapFree(map, 300), const Rect.fromLTRB(0, 52, 412, 468));
    // панель майже на всю карту: вільною вважаємо хоч щось, інакше наводити нікуди
    expect(mapFree(const Size(400, 300), 280), const Rect.fromLTRB(0, 52, 400, 148));
    expect(mapFree(const Size(400, 120), 300).height, greaterThan(0));
  });

  test('поля наведення: трек зі значками й підписами — у вільній частині, і місце для нього лишається завжди', () {
    expect(fitPad(map, 300), const EdgeInsets.fromLTRB(64, 76, 64, 380));
    expect(fitPad(map, 150), const EdgeInsets.fromLTRB(64, 76, 64, 230));
    expect(fitPad(const Size(320, 784), 150).left, closeTo(57.6, 0.01));
    for (final s in const [Size(400, 300), Size(400, 200), Size(240, 120), Size(412, 784)]) {
      for (final panel in const [0.0, 150.0, 300.0, 600.0]) {
        final p = fitPad(s, panel);
        expect(s.height - p.vertical, greaterThanOrEqualTo(40), reason: '$s, панель $panel');
        expect(s.width - p.horizontal, greaterThan(s.width / 2), reason: '$s, панель $panel');
      }
    }
    // наведене на трек не потребує ще й зсуву: значок зупинки з назвою (60 точок під ним, підпис на всю
    // ширину) уже на видноті
    for (final panel in const [150.0, 300.0, 420.0]) {
      final p = fitPad(map, panel);
      for (final at in [Offset(p.left, p.top), Offset(map.width - p.right, map.height - p.bottom)]) {
        expect(revealShift(at, map, panel, below: 60, half: 66, center: true), Offset.zero, reason: 'панель $panel, $at');
      }
    }
  });

  test('під кнопками праворуч угорі: значок зупинки з підписом туди не ставимо', () {
    expect(underButtons(const Offset(380, 100), map), isTrue);
    expect(underButtons(const Offset(300, 100), map), isFalse);
    expect(underButtons(const Offset(300, 100), map, half: 60), isTrue, reason: 'довгий підпис дістає до кнопок');
    expect(underButtons(const Offset(380, 160), map), isTrue, reason: 'коло значка ще зачіпає нижню кнопку');
    expect(underButtons(const Offset(380, 170), map), isFalse, reason: 'нижче від кнопок');
    expect(underButtons(const Offset(380, -40), map), isFalse, reason: 'вище від екрана');
    // вибраний значок виходить з-під кнопок туди, куди ближче: лівіше або нижче
    expect(revealShift(const Offset(340, 120), map, 300, half: 41), const Offset(-29, 0));
    expect(revealShift(const Offset(340, 140), map, 300, half: 41), const Offset(0, 26));
    expect(underButtons(const Offset(340 - 29, 120), map, half: 41), isFalse);
    expect(underButtons(const Offset(340, 140 + 26), map, half: 41), isFalse);
    // а підпис не ріжеться й краєм екрана
    expect(revealShift(const Offset(400, 300), map, 300, half: 41), const Offset(-33, 0));
    expect(revealShift(const Offset(10, 300), map, 300, half: 41), const Offset(35, 0));
  });

  test('чи видно точку: під панеллю, за краєм, під кнопками — зсув рівно до видимого', () {
    expect(revealShift(const Offset(200, 300), map, 300), Offset.zero);
    // під панеллю (вона починається з 468): угору, до 22 точок над нею
    expect(revealShift(const Offset(200, 700), map, 300), const Offset(0, -254));
    // значок зупинки з підписом потребує місця й під собою
    expect(revealShift(const Offset(200, 440), map, 300, below: 60), const Offset(0, -32));
    expect(revealShift(const Offset(200, 440), map, 300), Offset.zero);
    // угорі — кнопка показника, праворуч угорі — дві кнопки
    expect(revealShift(const Offset(200, 30), map, 300), const Offset(0, 44));
    expect(revealShift(const Offset(390, 100), map, 300), const Offset(-42, 0));
    expect(revealShift(const Offset(390, 300), map, 300), Offset.zero);
    // за краями
    expect(revealShift(const Offset(405, 300), map, 300), const Offset(-15, 0));
    expect(revealShift(const Offset(-50, 300), map, 300), const Offset(72, 0));
    expect(revealShift(const Offset(900, 900), map, 150), const Offset(-510, -304));
    // повзунок: мітка, що вийшла з видноти, стає посеред вільної частини; а яку видно — не чіпаємо
    expect(revealShift(const Offset(200, 700), map, 300, center: true), const Offset(6, -440));
    expect(revealShift(const Offset(200, 300), map, 300, center: true), Offset.zero);
    expect(revealShift(const Offset(390, 440), map, 300, center: true), Offset.zero);
  });

  group('карта на екрані', () {
    setUp(() {
      _diagonal = false;
      SharedPreferences.setMockInitialValues({});
      Whereabouts.fake = _server;
      Whereabouts.healthProbe = () async => const WhereHealth();
    });
    tearDown(() {
      Whereabouts.fake = null;
      Whereabouts.healthProbe = null;
    });

    Future<void> settle(WidgetTester t) => t.pumpAndSettle(const Duration(milliseconds: 20));

    Future<void> open(WidgetTester t, {bool wait = true}) async {
      t.view.physicalSize = const Size(412, 892);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(home: WhereMapPage(day: DateTime.now().subtract(const Duration(days: 1)))),
      );
      if (wait) await settle(t);
    }

    MapController ctl(WidgetTester t) => t.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
    MapCamera cam(WidgetTester t) => ctl(t).camera;
    Rect panel(WidgetTester t) => t.getRect(find.ancestor(of: find.byType(Slider), matching: find.byType(Card)).first);
    Rect mapRect(WidgetTester t) => t.getRect(find.byType(FlutterMap));
    dynamic state(WidgetTester t) => t.state(find.byType(WhereMapPage));
    LatLng ll(Map<String, dynamic> r) => LatLng((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble());
    List<Map<String, dynamic>> pts(WidgetTester t) => (state(t).view.pts as List).cast<Map<String, dynamic>>();

    /// Підпис під значком зупинки сягає 42 точок нижче від неї.
    const label = 42.0;

    /// Точка на видноті: над панеллю (з місцем [below] під собою), під кнопкою показника, не за краєм.
    void seen(WidgetTester t, LatLng at, String what, {double below = 0}) {
      final m = mapRect(t), p = cam(t).latLngToScreenOffset(at), top = panel(t).top - m.top;
      expect(p.dy, lessThanOrEqualTo(top - 8 - below), reason: '$what під панеллю: $p, панель з $top');
      expect(p.dy, greaterThanOrEqualTo(52), reason: '$what під кнопкою показника: $p');
      expect(p.dx, inInclusiveRange(20, m.width - 20), reason: '$what за краєм: $p');
    }

    /// Усі точки [from]…[to] на видноті; → скільки екрана вони займають (ширина, висота).
    Size allSeen(WidgetTester t, String when, {int from = 0, int? to}) {
      final all = pts(t);
      expect(all, isNotEmpty);
      var box = Rect.fromCenter(center: cam(t).latLngToScreenOffset(ll(all[from])), width: 0, height: 0);
      for (var i = from; i <= (to ?? all.length - 1); i++) {
        seen(t, ll(all[i]), '$when: точка $i', below: label); // на будь-якій може стояти значок із підписом
        final p = cam(t).latLngToScreenOffset(ll(all[i]));
        box = box.expandToInclude(Rect.fromCenter(center: p, width: 0, height: 0));
      }
      return box.size;
    }

    Future<void> slide(WidgetTester t, double x) async {
      final s = t.getRect(find.byType(Slider));
      await t.tapAt(Offset(s.left + s.width * x, s.center.dy));
      await settle(t);
    }

    testWidgets('карта відкривається одразу наведеною на весь трек — над панеллю, без стрибка', (t) async {
      await open(t, wait: false);
      for (var n = 0; n < 50 && find.byType(FlutterMap).evaluate().isEmpty; n++) {
        await t.pump(const Duration(milliseconds: 10));
      }
      final first = cam(t);
      await settle(t);
      expect(cam(t).center, first.center, reason: 'після першого кадру карта вже не рухається');
      expect(cam(t).zoom, first.zoom);
      final size = allSeen(t, 'день');
      // трек високий: займає майже всю вільну висоту, а не дрібніє посеред екрана
      final free = panel(t).top - mapRect(t).top - 52;
      expect(size.height, greaterThan(free * 0.7), reason: 'вільна висота $free');
    });

    testWidgets('повзунок відкрив картку точки, панель виросла — трек знову весь над нею', (t) async {
      await open(t);
      final h0 = panel(t).height, z0 = cam(t).zoom;
      await slide(t, 0.5);
      expect(state(t).sel, isNotNull);
      expect(panel(t).height, greaterThan(h0 + 40), reason: 'картка точки вища за підсумок дня');
      allSeen(t, 'картка точки');
      expect(cam(t).zoom, lessThan(z0), reason: 'місця поменшало — трек дрібніший');
      // далі повзунок карту не смикає: трек увесь на видноті, мітка їде по ньому
      final at = cam(t);
      for (final x in const [0.1, 0.3, 0.7, 0.9]) {
        await slide(t, x);
        seen(t, state(t).selectedAt as LatLng, 'мітка (повзунок на $x)');
        expect(cam(t).center, at.center, reason: 'повзунок на $x');
        expect(cam(t).zoom, at.zoom);
      }
    });

    testWidgets('інший день — карта наводиться на новий трек', (t) async {
      await open(t);
      final n0 = pts(t).length, z0 = cam(t).zoom;
      await t.tap(find.byTooltip('Попередній день'));
      await settle(t);
      expect(pts(t).length, isNot(n0));
      final size = allSeen(t, 'позавчора');
      expect(size.width, greaterThan(mapRect(t).width * 0.5), reason: 'короткий трек — великим планом');
      expect(cam(t).zoom, greaterThan(z0 + 0.5));
    });

    testWidgets('зупинка чи дорога зі списку — вся у вільній частині, значок зупинки з підписом теж', (t) async {
      await open(t);
      final parts = state(t).view.parts as List;
      expect(parts.length, 5, reason: 'дім, дорога, зупинка, дорога, дім');

      await t.tap(find.text('Список'));
      await settle(t);
      await t.tap(find.byType(ListTile).at(2));
      await settle(t);
      expect(state(t).focus, 2);
      expect(cam(t).zoom, 16.5, reason: 'одне місце — зблизька');
      seen(t, state(t).selectedAt as LatLng, 'значок зупинки', below: label);
      allSeen(t, 'зупинка', from: parts[2].from as int, to: parts[2].to as int);

      await t.tap(find.byTooltip('Що було далі'));
      await settle(t);
      expect(state(t).focus, 3);
      final size = allSeen(t, 'дорога назад', from: parts[3].from as int, to: parts[3].to as int);
      expect(size.height, greaterThan(200), reason: 'дорога — на всю вільну висоту');
    });

    testWidgets('людина наблизила карту сама — повзунок веде мітку, карта підсувається за нею, масштаб її', (t) async {
      await open(t);
      await t.drag(find.byType(FlutterMap), const Offset(-30, 40));
      await settle(t);
      ctl(t).move(cam(t).center, cam(t).zoom + 2.5);
      await settle(t);
      final zoom = cam(t).zoom;
      var moved = 0;
      for (final x in const [0.02, 0.2, 0.37, 0.5, 0.63, 0.8, 0.98, 0.4]) {
        final before = cam(t).center;
        await slide(t, x);
        final at = state(t).selectedAt as LatLng?;
        expect(at, isNotNull, reason: 'повзунок на $x');
        seen(t, at!, 'мітка (повзунок на $x)', below: (state(t).view.stopOf[state(t).sel] as int) < 0 ? 0 : label);
        expect(cam(t).zoom, zoom, reason: 'масштаб людини не чіпаємо');
        if (cam(t).center != before) moved++;
      }
      expect(moved, greaterThan(3), reason: 'трек більший за екран — карта мусить їхати за міткою');
    });

    testWidgets('дім у правому верхньому куті — значок із підписом не під круглими кнопками', (t) async {
      _diagonal = true;
      await open(t);
      final size = allSeen(t, 'навскоси');
      expect(size.width, greaterThan(200), reason: 'трек лишився великим');
      final m = mapRect(t), home = cam(t).latLngToScreenOffset(ll(pts(t).first)) + m.topLeft;
      // коло значка й підпис під ним (≈ 72 точки завширшки)
      final icon = Rect.fromLTRB(home.dx - 36, home.dy - 18, home.dx + 36, home.dy + 42);
      for (final tip in const ['Увесь трек', 'Остання точка']) {
        expect(icon.overlaps(t.getRect(find.byTooltip(tip))), isFalse, reason: '$tip: $icon');
      }
      // і коли панель виросла — теж
      await slide(t, 0.02);
      allSeen(t, 'навскоси, картка точки');
      final home2 = cam(t).latLngToScreenOffset(ll(pts(t).first)) + m.topLeft;
      final icon2 = Rect.fromLTRB(home2.dx - 36, home2.dy - 18, home2.dx + 36, home2.dy + 42);
      for (final tip in const ['Увесь трек', 'Остання точка']) {
        expect(icon2.overlaps(t.getRect(find.byTooltip(tip))), isFalse, reason: '$tip, картка: $icon2');
      }
    });

    testWidgets('кнопки «Увесь трек» і «Остання точка» теж ставлять усе над панеллю', (t) async {
      await open(t);
      await slide(t, 0.3);
      ctl(t).move(const LatLng(50.5, 30.6), 14);
      await t.drag(find.byType(FlutterMap), const Offset(10, 10));
      await settle(t);

      await t.tap(find.byTooltip('Увесь трек'));
      await settle(t);
      expect(state(t).sel, isNull);
      allSeen(t, 'увесь трек');

      await t.tap(find.byTooltip('Остання точка'));
      await settle(t);
      final last = ll(pts(t).last);
      seen(t, last, 'остання точка', below: label);
      expect(cam(t).zoom, greaterThanOrEqualTo(15));
      expect(cam(t).latLngToScreenOffset(last).dx, closeTo(mapRect(t).width / 2, 1));
    });
  });
}
