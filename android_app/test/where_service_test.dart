import 'dart:async';
import 'dart:io';

import 'package:airstation_app/services/keep_alive.dart';
import 'package:airstation_app/services/where_log.dart';
import 'package:airstation_app/services/where_service.dart';
import 'package:airstation_app/services/whereabouts.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/ui/where_health.dart';
import 'package:flutter/services.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

/// Bluetooth телефона без Android: увімкнено, міток поруч немає.
final class _FakeBle extends FlutterBluePlusPlatform {
  int starts = 0;
  final _scan = StreamController<BmScanResponse>.broadcast();

  @override
  Future<BmBluetoothAdapterState> getAdapterState(BmBluetoothAdapterStateRequest request) async =>
      BmBluetoothAdapterState(adapterState: BmAdapterStateEnum.on);

  @override
  Stream<BmScanResponse> get onScanResponse => _scan.stream;

  @override
  Future<bool> startScan(BmScanSettings request) async {
    starts++;
    return true;
  }

  @override
  Future<bool> stopScan(BmStopScanRequest request) async => true;
}

/// Місце телефона без Android.
class _FakeGeo extends GeolocatorPlatform {
  LocationPermission perm = LocationPermission.whileInUse;
  bool enabled = true;
  Position? known;
  StreamController<Position> stream = StreamController<Position>.broadcast();
  int streams = 0;
  LocationSettings? streamSettings;

  @override
  Future<LocationPermission> checkPermission() async => perm;

  @override
  Future<bool> isLocationServiceEnabled() async => enabled;

  @override
  Future<Position?> getLastKnownPosition({bool forceLocationManager = false}) async => known;

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    streams++;
    streamSettings = locationSettings;
    return stream.stream;
  }
}

/// Фонова служба Android без Android: запускається, зупиняється, пам'ятає сповіщення.
class _FakeFgs {
  bool running = false, allowStart = true;
  final calls = <String>[];
  List<int> types = [];
  String title = '', text = '', route = '', sigAtStart = '';

  int count(String m) => calls.where((c) => c == m).length;

  Future<Object?> handle(MethodCall c) async {
    calls.add(c.method);
    final a = c.arguments is Map ? (c.arguments as Map) : const {};
    switch (c.method) {
      case 'isRunningService':
        return running;
      case 'startService':
        sigAtStart = '${(await SharedPreferencesStorePlatform.instance.getAll())['flutter.keep_sig'] ?? ''}';
        if (!allowStart) throw PlatformException(code: 'ForegroundServiceStartNotAllowedException', message: 'not allowed');
        running = true;
        types = [...(a['serviceTypes'] as List).cast<int>()];
        title = '${a['notificationContentTitle']}';
        text = '${a['notificationContentText']}';
        route = '${a['initialRoute']}';
        return null;
      case 'updateService':
        title = '${a['notificationContentTitle'] ?? title}';
        text = '${a['notificationContentText'] ?? text}';
        route = '${a['initialRoute'] ?? route}';
        return null;
      case 'stopService':
        running = false;
        return null;
      case 'checkNotificationPermission':
        return 0;
      case 'isIgnoringBatteryOptimizations':
        return true;
    }
    return null;
  }
}

Position _pos(double lat, double lon, {double acc = 10, DateTime? at, double speed = 0}) => Position(
  latitude: lat,
  longitude: lon,
  timestamp: at ?? DateTime.now(),
  accuracy: acc,
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: speed,
  speedAccuracy: 0,
);

Future<void> _wait([int ms = 50]) => Future<void>.delayed(Duration(milliseconds: ms));

/// Дочекатися (до 5 с), поки стане правдою: служба й BleKeeper працюють самі, без await.
Future<void> _until(bool Function() ok, {String why = ''}) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await _wait();
  }
  expect(ok(), isTrue, reason: why);
}

Future<List<String>> _journal() async => [for (final l in (await WhereLog.read()).reversed) '${l.who}: ${l.text}${l.n > 1 ? ' ×${l.n}' : ''}'];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ble = _FakeBle(), geo = _FakeGeo(), fgs = _FakeFgs();
  FlutterBluePlusPlatform.instance = ble;
  GeolocatorPlatform.instance = geo;
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel('flutter_foreground_task/methods'), fgs.handle);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Whereabouts.fake = null;
    Whereabouts.locate = null;
    Whereabouts.healthProbe = null;
    geo
      ..perm = LocationPermission.whileInUse
      ..enabled = true
      ..known = null;
    fgs
      ..running = false
      ..allowStart = true
      ..calls.clear();
  });

  group('журнал запису', () {
    test('однакові події підряд стискаються, різні й від іншого місця — ні', () async {
      await WhereLog.add('svc', 'запис (таймер): місце точне, міток 1', now: 1000);
      await WhereLog.add('svc', 'запис (таймер): місце точне, міток 1', now: 1120);
      await WhereLog.add('svc', 'запис (таймер): місце точне, міток 1', now: 1240);
      await WhereLog.add('bg', 'запис (таймер): місце точне, міток 1', now: 1300);
      await WhereLog.add('svc', 'запис (рух): місце точне, міток 1', now: 1400);
      final l = await WhereLog.read();
      expect(l.length, 3);
      expect([l[2].who, l[2].n, l[2].ts, l[2].until], ['svc', 3, 1000, 1240]);
      expect([l[1].who, l[1].n], ['bg', 1]);
      expect(l.first.text, 'запис (рух): місце точне, міток 1', reason: 'найновіше першим');
    });

    test('те, що дописав інший рушій, не губиться; довгий журнал обрізається', () async {
      await WhereLog.add('app', 'перше', now: 10);
      // фонова служба (свій рушій, свій кеш prefs) дописала рядок повз цей рушій
      final store = SharedPreferencesStorePlatform.instance;
      final had = ((await store.getAll())['flutter.where_log'] as List).cast<String>();
      await store.setValue('StringList', 'flutter.where_log', [...had, const WhereLogLine(20, 'svc', 'друге').encode()]);
      await WhereLog.add('app', 'третє', now: 30);
      expect([for (final l in await WhereLog.read()) l.text], ['третє', 'друге', 'перше']);
      for (var i = 0; i < WhereLog.max + 20; i++) {
        await WhereLog.add('svc', 'подія $i', now: 100 + i);
      }
      final l = await WhereLog.read();
      expect(l.length, WhereLog.max);
      expect(l.first.text, 'подія ${WhereLog.max + 19}');
    });

    test('кілька однакових одразу (точки за рухом дописуються пачкою)', () async {
      await WhereLog.add('svc', 'запис (рух): місце точне, міток 1', now: 1000);
      await WhereLog.add('svc', 'запис (рух): місце точне, міток 1', first: 1010, now: 1050, times: 4);
      await WhereLog.add('svc', 'запис (рух): місце приблизне, міток 1', first: 1060, now: 1080, times: 2);
      final l = await WhereLog.read();
      expect([l.last.n, l.last.ts, l.last.until], [5, 1000, 1050]);
      expect([l.first.n, l.first.ts, l.first.until], [2, 1060, 1080]);
    });

    test('текстом для копіювання', () {
      final t = DateTime(2026, 12, 28, 18, 22).millisecondsSinceEpoch ~/ 1000;
      expect(
        WhereLog.asText([
          WhereLogLine(t, 'svc', 'запис (таймер): місце точне, міток 1', n: 3, until: t + 240),
          WhereLogLine(t - 60, 'app', 'увімкнено запис «постійно у фоні»'),
        ]),
        '28.12 18:22 служба: запис (таймер): місце точне, міток 1 ×3 до 18:26\n'
        '28.12 18:21 додаток: увімкнено запис «постійно у фоні»',
      );
    });
  });

  test('лічильник дня: з місцем і без, новий день — з нуля', () {
    final d = DateTime(2026, 12, 28, 18, 20);
    var s = const WhereStat().plus(place: true, now: d);
    s = s.plus(place: false, why: 'timeout', now: d.add(const Duration(minutes: 2)));
    expect([s.n, s.place, s.why], [2, 1, 'timeout']);
    expect(s.lastPlace, d.millisecondsSinceEpoch ~/ 1000);
    s = s.plus(place: true, now: d.add(const Duration(minutes: 4)));
    expect([s.n, s.place, s.why], [3, 2, '']);
    final next = s.plus(place: false, why: 'perm', now: d.add(const Duration(days: 1)));
    expect([next.day, next.n, next.place, next.lastPlace], ['2026-12-29', 1, 0, 0]);
    expect(WhereStat.fromJson(s.toJson()).toJson(), s.toJson());
    final cfg = WhereCfg(on: true)..applyPreset('precise');
    expect(whereStatLine(s, cfg, now: d), 'Сьогодні точок: 2 (ще 1 без місця)');
    expect(whereStatLine(s, cfg, now: d.add(const Duration(days: 1))), 'Сьогодні ще нічого не записано');
    expect(whereStatLine(s, cfg.copy()..geo = 'off', now: d), 'Сьогодні перевірок: 3');
  });

  test('точка «за рухом»: пройдено крок, і місце не грубіше за крок', () {
    const from = (50.4501, 30.5234);
    expect(movedEnough(from, _pos(50.4501, 30.5234 + 0.0040), 250), isTrue, reason: '≈285 м');
    expect(movedEnough(from, _pos(50.4501, 30.5234 + 0.0020), 250), isFalse, reason: '≈140 м');
    expect(movedEnough(from, _pos(50.4501, 30.5234 + 0.0100, acc: 900), 250), isFalse, reason: 'груба точка рух не доводить');
    expect(movedEnough(null, _pos(50.46, 30.53), 250), isFalse);
    expect(movedEnough(from, _pos(50.46, 30.53), 0), isFalse, reason: 'трек за рухом вимкнено');
    // дрібний крок: точне місце — точка що 50 (чи 25) м; грубе — лише коли пройдено помітно більше за похибку
    (double, double) east(double m) => (50.4501, 30.5234 + m / 70890);
    Position at(double m, {double acc = 10}) => _pos(east(m).$1, east(m).$2, acc: acc);
    expect(movedEnough(from, at(60), 50), isTrue);
    expect(movedEnough(from, at(40), 50), isFalse);
    expect(movedEnough(from, at(30), 25), isTrue);
    expect(movedEnough(from, at(60, acc: 60), 50), isFalse, reason: '60 м з похибкою 60 м — ще не рух');
    expect(movedEnough(from, at(95, acc: 60), 50), isTrue, reason: 'у півтора раза більше за похибку');
    expect(movedEnough(from, at(400, acc: 120), 50), isFalse, reason: 'для дрібного кроку похибка — до 100 м');
    expect(movedEnough(from, at(110, acc: 80), 100), isFalse);
    expect(movedEnough(from, at(125, acc: 80), 100), isTrue);
  });

  test('у дорозі мітки слухаємо щохвилини; на місці — за розкладом', () {
    final c = WhereCfg(on: true)..applyPreset('precise');
    expect([c.every, c.trackM], [2, 50]);
    expect(WhereService.dueS(c, sinceMove: 5), 60);
    expect(WhereService.dueS(c, sinceMove: 90), 60);
    expect(WhereService.dueS(c, sinceMove: 91), 120, reason: 'точок за рухом півтори хвилини не було — приїхали');
    // рідший розклад у дорозі теж стискається до хвилини, частіший — лишається своїм
    expect(WhereService.dueS(c..every = 15, sinceMove: 5), 60);
    expect(WhereService.dueS(c..every = 1, sinceMove: 5), 60);
    expect(WhereService.dueS(c..every = 1, sinceMove: 500), 60);
    // без треку між перевірками чи без геолокації «дороги» немає
    expect(WhereService.dueS(c..every = 5..trackM = 0, sinceMove: 5), 300);
    expect(WhereService.dueS(c..trackM = 50..geo = 'off', sinceMove: 5), 300);
  });

  test('сповіщення служби: коли остання точка і скільки сьогодні', () {
    final cfg = WhereCfg(on: true)..applyPreset('precise');
    final now = DateTime(2026, 12, 28, 18, 30);
    int ts(int h, int m) => DateTime(2026, 12, 28, h, m).millisecondsSinceEpoch ~/ 1000;
    expect(WhereService.notice(cfg, const WhereStat(), now: now), (
      'AirStation: «Де я» записує',
      'Перевірка раз на 2 хв і кожні 50 м. Перша точка ось-ось.',
    ));
    final ok = WhereStat(day: '2026-12-28', n: 40, place: 34, last: ts(18, 28), lastPlace: ts(18, 28));
    expect(WhereService.notice(cfg, ok, ble: true, now: now), (
      'AirStation на зв\'язку · «Де я» записує',
      'Остання точка о 18:28. Сьогодні точок: 34 (ще 6 без місця).',
    ));
    final no = WhereStat(day: '2026-12-28', n: 41, place: 34, last: ts(18, 30), lastPlace: ts(18, 28), why: 'timeout');
    expect(WhereService.notice(cfg, no, now: now).$2, 'О 18:30 без місця: Android не дав його вчасно. Сьогодні точок: 34 (ще 7 без місця).');
    final bg = WhereStat(day: '2026-12-28', n: 41, place: 34, last: ts(18, 30), lastPlace: ts(18, 28), why: 'bg_perm');
    expect(WhereService.notice(cfg, bg, now: now).$2, startsWith('Зараз без місця: відкрийте додаток'));
    // учорашній лічильник — це не «сьогодні»
    expect(WhereService.notice(cfg, ok, now: now.add(const Duration(days: 1))).$2, contains('Перша точка'));
    expect(WhereService.notice(cfg.copy()..geo = 'off', ok, now: now).$2, 'Остання перевірка о 18:28, сьогодні їх 40 (раз на 2 хв).');
    // куди веде тап: точки пишуться — карта; місця немає, вимкнено чи ще жодної точки — «Де я»
    String tap(WhereCfg c, WhereStat s) => WhereService.tapTarget(c, s, now: now);
    expect(tap(cfg, ok), 'airstation://wheremap');
    for (final s in [no, bg, const WhereStat()]) {
      expect(tap(cfg, s), 'airstation://where');
    }
    expect(tap(cfg.copy()..geo = 'off', ok), 'airstation://where');
    expect(WhereService.tapTarget(cfg, ok, now: now.add(const Duration(days: 1))), 'airstation://where');
  });

  test('що заважає в режимі «Точно»: служба не працює або без місця; «Завжди» — лише порада', () {
    final fg = WhereCfg(on: true)..applyPreset('precise');
    List<String> codes(WhereHealth h) => [for (final i in h.issues(fg)) i.$1];
    const use = LocationPermission.whileInUse, always = LocationPermission.always;
    expect(codes(const WhereHealth(perm: always, battery: true, service: false)), ['svc_off']);
    expect(codes(const WhereHealth(perm: always, battery: true, service: true, serviceLoc: false)), ['svc_noloc']);
    expect(codes(const WhereHealth(perm: use, battery: true, service: true, serviceLoc: true)), ['always_fg']);
    expect(const WhereHealth(perm: use, battery: true, service: true, serviceLoc: true).bad(fg), isFalse);
    expect(const WhereHealth(perm: always, battery: true, service: false).bad(fg), isTrue);
    // служба без місця, бо місце й не просили чи дозволу немає, — це не її провина
    expect(codes(const WhereHealth(perm: LocationPermission.denied, battery: true, service: true, serviceLoc: false)), ['perm']);
    expect(
      [for (final i in const WhereHealth(perm: always, service: true, serviceLoc: false).issues(fg.copy()..geo = 'off')) i.$1],
      ['geo_off'],
    );
    expect(whereFix('svc_off')?.$1, 'Запустити');
    expect(whereFix('svc_noloc')?.$1, 'Перезапустити');
    expect(whereFix('always_fg')?.$1, 'Дозволити завжди');
  });

  group('місце', () {
    test('служба місця Google мовчить — питаємо Android напряму', () async {
      final asked = <bool>[];
      Whereabouts.locate = (acc, {required plain, required limit}) async {
        asked.add(plain);
        if (!plain) throw TimeoutException('fused');
        return _pos(50.45, 30.52);
      };
      final p = await Whereabouts.position('fine', background: true, service: true);
      expect(p?.latitude, 50.45);
      expect(asked, [false, true]);
      expect(Whereabouts.placeWhy, '');
    });

    test('ніхто не дав: причина — у журнал', () async {
      Whereabouts.locate = (acc, {required plain, required limit}) async => throw TimeoutException('gps');
      expect(await Whereabouts.position('fine', background: true, service: true), isNull);
      expect(Whereabouts.placeWhy, 'timeout');
      Whereabouts.locate = (acc, {required plain, required limit}) async =>
          throw (plain ? TimeoutException('gps') : const LocationServiceDisabledException());
      expect(await Whereabouts.position('coarse', background: true, service: true), isNull);
      expect(Whereabouts.placeWhy, 'settings');
      expect(Whereabouts.placeWhyText('settings'), contains('Точність місцезнаходження'));
    });

    test('у фоні без служби й без «Завжди» — навіть не питаємо; вимкнене місце й дозвіл', () async {
      var asked = 0;
      Whereabouts.locate = (acc, {required plain, required limit}) async {
        asked++;
        return _pos(50.45, 30.52);
      };
      expect(await Whereabouts.position('coarse', background: true), isNull);
      expect([Whereabouts.placeWhy, asked], ['bg_perm', 0]);
      expect((await Whereabouts.position('coarse', background: true, service: true))?.latitude, 50.45);
      geo.perm = LocationPermission.always;
      expect((await Whereabouts.position('coarse', background: true))?.latitude, 50.45);
      geo.perm = LocationPermission.denied;
      expect(await Whereabouts.position('coarse', background: false), isNull);
      expect(Whereabouts.placeWhy, 'perm');
      geo.enabled = false;
      expect(await Whereabouts.position('coarse', background: false), isNull);
      expect(Whereabouts.placeWhy, 'off');
    });

    test('свіже останнє відоме місце — одразу, старе — ні', () async {
      var asked = 0;
      Whereabouts.locate = (acc, {required plain, required limit}) async {
        asked++;
        return _pos(50.0, 30.0);
      };
      geo.known = _pos(50.45, 30.52, at: DateTime.now().subtract(const Duration(seconds: 40)));
      expect((await Whereabouts.position('fine', background: false))?.latitude, 50.45);
      expect(asked, 0);
      geo.known = _pos(50.45, 30.52, at: DateTime.now().subtract(const Duration(minutes: 30)));
      expect((await Whereabouts.position('fine', background: false))?.latitude, 50.0);
    });
  });

  group('черга на сервер', () {
    test('точка, яку інший рушій додав під час надсилання, лишається в черзі й іде наступною', () async {
      final got = <int>[];
      Whereabouts.fake = (m, path, body) async {
        final rows = (body!['rows'] as List).cast<Map>();
        if (got.isEmpty) {
          // поки йшов запит, фонова служба дописала свою точку
          final store = SharedPreferencesStorePlatform.instance;
          final q = ((await store.getAll())['flutter.where_queue'] as List).cast<String>();
          await store.setValue('StringList', 'flutter.where_queue', [...q, '{"ts":2,"heard":{}}']);
        }
        got.addAll([for (final r in rows) (r['ts'] as num).toInt()]);
        return {'ok': rows.length};
      };
      await Whereabouts.enqueue(WhereRow(1));
      expect(await Whereabouts.flush(), 2);
      expect(got, [1, 2]);
      expect(await Whereabouts.queued(), 0);
    });

    test('точки «за рухом» лягають у чергу пачкою: не переписувати файл налаштувань що 5 с', () async {
      final got = <int>[];
      Whereabouts.fake = (m, path, body) async {
        got.addAll([for (final r in (body!['rows'] as List).cast<Map>()) (r['ts'] as num).toInt()]);
        return {'ok': 1};
      };
      Future<int> saved() async =>
          (((await SharedPreferencesStorePlatform.instance.getAll())['flutter.where_queue'] as List?) ?? const []).length;
      await Whereabouts.enqueue(WhereRow(1)); // перевірка за розкладом — одразу
      expect(await saved(), 1);
      await Whereabouts.enqueue(WhereRow(2), hold: true);
      await Whereabouts.enqueue(WhereRow(3), hold: true);
      expect([await saved(), await Whereabouts.queued()], [1, 3], reason: 'дві точки за рухом чекають у пам\'яті');
      await Whereabouts.settle(); // такт служби раз на 30 с, перевірка за розкладом, зупинка служби
      expect([await saved(), await Whereabouts.queued()], [3, 3]);
      // а надсилання забирає й те, що ще не дописано
      await Whereabouts.enqueue(WhereRow(4), hold: true);
      expect(await saved(), 3);
      expect(await Whereabouts.flush(), 4);
      expect(got, [1, 2, 3, 4]);
      expect([await saved(), await Whereabouts.queued()], [0, 0]);
    });

    test('сервер недоступний: точки чекають, у журналі — один рядок, потім «знову на зв\'язку»', () async {
      var down = true;
      Whereabouts.fake = (m, path, body) async => down ? throw TimeoutException('net') : {'ok': 1};
      await Whereabouts.enqueue(WhereRow(1));
      expect(await Whereabouts.flush(who: 'svc'), 0);
      await Whereabouts.enqueue(WhereRow(2));
      expect(await Whereabouts.flush(who: 'svc'), 0);
      expect(await Whereabouts.queued(), 2);
      down = false;
      expect(await Whereabouts.flush(who: 'svc'), 2);
      expect(await _journal(), ['svc: точки чекають у черзі: сервер не відповів', 'svc: сервер знову на зв\'язку, дослано точок: 2']);
    });
  });

  group('фонова служба', () {
    final loc = ForegroundServiceTypes.location.rawValue;

    test('запуск: позначка «з місцем» лягає до старту; не вийшло — стирається', () async {
      final r = await KeepService.start(ble: false, where: true, loc: true, title: 'т', text: 'х');
      expect(r, isA<ServiceRequestSuccess>());
      expect(fgs.sigAtStart, 'false|true|true', reason: 'служба з першої секунди читає, чи має право на місце');
      expect(fgs.types, contains(loc));
      expect(await KeepService.hasLocation(), isTrue);
      // уже працює: другий запуск нічого не чіпає
      expect(await KeepService.start(ble: true, where: false, loc: false, title: 'т', text: 'х'), isA<ServiceRequestFailure>());
      expect(await KeepService.sig(), 'false|true|true');
      fgs
        ..running = false
        ..allowStart = false;
      expect(await KeepService.start(ble: false, where: true, loc: true, title: 'т', text: 'х'), isA<ServiceRequestFailure>());
      expect(await KeepService.sig(), '');
      expect(await KeepService.hasLocation(), isFalse);
    });

    test('фонова перевірка оживляє службу: з місцем — лише з дозволом «Завжди»', () async {
      final cfg = WhereCfg(on: true)..applyPreset('precise');
      expect(await KeepService.revive(cfg), isFalse, reason: 'без «Завжди» служба підніметься без місця');
      expect(fgs.running, isTrue);
      expect(fgs.types, isNot(contains(loc)));
      expect((await _journal()).single, startsWith('bg: служби запису не було: запущено знову без місця'));
      // працює — нічого не робимо, кажемо, як є
      final starts = fgs.count('startService');
      expect(await KeepService.revive(cfg), isFalse);
      expect(fgs.count('startService'), starts);
      fgs.running = false;
      geo.perm = LocationPermission.always;
      expect(await KeepService.revive(cfg), isTrue);
      expect(fgs.types, contains(loc));
      // Android не дав запустити з фону (економія батареї)
      fgs
        ..running = false
        ..allowStart = false;
      expect(await KeepService.revive(cfg), isFalse);
      expect((await _journal()).last, startsWith('bg: служби запису немає, запустити з фону не вдалось'));
    });

    test('додаток тримає службу: запуск для «Де я», перезапуск при зміні права на місце, пауза після відмови', () async {
      final st = Station();
      Whereabouts.service.value = false;
      BleKeeper(st);
      await _wait(200);
      expect(fgs.count('startService'), 0);
      Whereabouts.serviceLocation = true;
      Whereabouts.service.value = true;
      await _until(() => fgs.running, why: 'службу запущено');
      expect(fgs.types, contains(loc));
      await _until(() => fgs.sigAtStart == 'false|true|true');
      expect(fgs.route, 'airstation://where');
      // дозвіл на місце забрали: тип служби на ходу не змінити — перезапуск
      Whereabouts.serviceLocation = false;
      Whereabouts.serviceRev.value++;
      await _until(() => fgs.count('stopService') == 1 && fgs.running && !fgs.types.contains(loc), why: 'перезапущено без місця');
      expect(await KeepService.sig(), 'false|true|false');
      // «Де я» вимкнули, Bluetooth зі станцією немає — служба не потрібна
      Whereabouts.service.value = false;
      await _until(() => !fgs.running);
      expect(await KeepService.sig(), '');
      // Android не дав запустити: одна спроба, далі хвилина тиші, хоч стан станції й смикається
      fgs.allowStart = false;
      Whereabouts.service.value = true;
      await _until(() => fgs.count('startService') >= 3);
      await _wait(300);
      final tries = fgs.count('startService');
      st.notifyListeners();
      st.notifyListeners();
      await _wait(300);
      expect(fgs.count('startService'), tries);
      expect((await _journal()).where((l) => l.startsWith('app: служба запису не запустилась')), hasLength(1));
      Whereabouts.service.value = false;
      await _wait(200);
    });

    test('служба пише сама: перевірка за розкладом, точки за рухом, сповіщення, збій потоку', () async {
      const fob = 'AA:BB:CC:DD:00:01', room = 'AA:BB:CC:DD:00:03';
      final cfg = WhereCfg(on: true)
        ..applyPreset('precise')
        ..scanS = 4;
      await cfg.save();
      await (await SharedPreferences.getInstance()).setString(
        'tags_meta',
        '[{"mac":"$fob","name":"Брелок","group":"","kind":"carry","hidden":false,"show":[]},'
            '{"mac":"$room","name":"","group":"Кухня","kind":"room","hidden":false,"show":[]}]',
      );
      fgs.running = true;
      await KeepService.saveSig('false|true|true');
      // додаток відкритий: він на Bluetooth зі станцією і чує брелок та мітку кухні
      MainLink.serve(() {
        final at = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        return {
          'vis': true,
          'ble': true,
          'busy': false,
          'heard': {
            fob: {'r': -50, 'at': at, 'v': {'temperature': 21.5}},
            room: {'r': -70, 'at': at, 'v': {'temperature': 22.0}},
          },
        };
      });
      final posted = <Map>[];
      Whereabouts.fake = (m, path, body) async {
        if (m == 'POST') posted.addAll((body!['rows'] as List).cast<Map>());
        return {'ok': 1};
      };
      var asked = 0;
      Whereabouts.locate = (acc, {required plain, required limit}) async {
        asked++;
        return _pos(50.4501, 30.5234);
      };

      WhereService.noteS = 0; // у тесті все відбувається за секунду: сповіщення — після кожної точки
      await WhereService.start();
      // перша перевірка — одразу: потік місць уже запущено, але ще мовчить, тож місце питаємо окремо
      expect(geo.streams, 1);
      expect((geo.streamSettings as AndroidSettings).forceLocationManager, isFalse);
      expect(asked, 1);
      await _until(() => posted.length == 1, why: 'перша точка пішла на сервер');
      expect([posted.single['lat'], posted.single['lon'], posted.single['st']], [50.4501, 30.5234, 1]);
      expect((posted.single['heard'] as Map).keys, unorderedEquals([fob, room]));
      expect(fgs.title, 'AirStation на зв\'язку · «Де я» записує');
      expect(fgs.text, matches(RegExp(r'^Остання точка о \d\d:\d\d\. Сьогодні точок: 1\.$')));
      expect(fgs.route, 'airstation://wheremap', reason: 'тап — на карту');
      final checkedAt = (await SharedPreferences.getInstance()).getInt(Whereabouts.lastKey);

      // місце «стрибнуло» на 700 м і вернулось — це не рух
      final scans = ble.starts;
      geo.stream.add(_pos(50.4501, 30.5334));
      geo.stream.add(_pos(50.4501, 30.5235));
      await _wait(200);
      // телефон поїхав: два місця поспіль далі за крок (50 м) — точка; міток вдруге не слухаємо
      Future<int> saved() async =>
          (((await SharedPreferencesStorePlatform.instance.getAll())['flutter.where_queue'] as List?) ?? const []).length;
      geo.stream.add(_pos(50.4501, 30.5254));
      geo.stream.add(_pos(50.4501, 30.5275));
      await _wait(300);
      // далі він уже їде (GPS показує швидкість): кожне наступне місце далі за крок — одразу точка, другого
      // підтвердження не чекаємо
      geo.stream.add(_pos(50.4501, 30.5296, speed: 12));
      await _wait(300);
      geo.stream.add(_pos(50.4501, 30.5317, speed: 12));
      await _wait(300);
      // а місце без швидкості (за Wi-Fi) — це може бути й «стрибок»: одне таке точки не дає
      geo.stream.add(_pos(50.4501, 30.5338));
      await _wait(300);
      expect(ble.starts, scans);
      expect(asked, 1, reason: 'місце — з потоку, окремо не питали');
      expect(posted.length, 1, reason: 'точки за рухом ідуть на сервер пачкою, не кожна окремо');
      expect(await Whereabouts.queued(), 3);
      expect(await saved(), 1, reason: 'і в чергу на телефоні — пачкою: наступні дві чекають у пам\'яті');
      expect((await SharedPreferences.getInstance()).getInt(Whereabouts.lastKey), checkedAt, reason: 'розклад рахує від перевірок');
      await _until(() => fgs.text.contains('Сьогодні точок: 4.'));

      // такт без діла: час наступної перевірки ще не настав; черга, лічильник дня й журнал доганяють точки за рухом
      expect((await WhereStat.load()).n, 2, reason: 'друга й третя точки за рухом ще лише в сповіщенні');
      await WhereService.tick();
      final st = await WhereStat.load();
      expect([st.n, st.place], [4, 4]);
      expect([await Whereabouts.queued(), await saved()], [3, 3]);
      expect(await Whereabouts.flush(who: 'svc'), 3);
      // мітка кухні й станція лишились удома: за 290 м від місця, де їх чули, з людиною їде лише брелок
      expect([for (final r in posted.skip(1)) r['lon']], [30.5275, 30.5296, 30.5317]);
      for (final r in posted.skip(1)) {
        expect((r['heard'] as Map).keys, [fob]);
        expect(r['st'] ?? 0, 0);
      }

      // він у дорозі (точки за рухом щойно були): від перевірки минула хвилина, а не дві — такт слухає мітки знову
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(Whereabouts.lastKey, checkedAt! - 55);
      await WhereService.tick();
      expect(sp.getInt(Whereabouts.lastKey), greaterThanOrEqualTo(checkedAt), reason: 'у дорозі перевірка щохвилини');
      expect(asked, 1, reason: 'місце для неї — теж із потоку');

      // служба місця Google відмовила (у фоні не може показати своє вікно) — далі потік напряму від Android
      geo.stream.addError(const LocationServiceDisabledException());
      await _wait(200);
      await WhereService.tick();
      expect(geo.streams, 2);
      expect((geo.streamSettings as AndroidSettings).forceLocationManager, isTrue);
      geo.stream.add(_pos(50.4501, 30.5318));
      await _wait(200);

      final j = await _journal();
      expect(j.first, 'svc: службу запущено');
      expect(j, contains('svc: запис (таймер): місце точне, міток 2, станція поруч'));
      expect(j, contains('svc: запис (рух): місце точне, міток 1 ×3'));
      expect(j.where((l) => l.startsWith('svc: потік місць зупинився')), hasLength(1));
      expect(j.last, 'svc: потік місць знову йде');
      await WhereService.stop();
      WhereService.noteS = 10;
      MainLink.close();
    });

    test('телефон лежить на місці — місце питаємо рідше; зрушив — знову часто', () async {
      expect([WhereService.streamEvery('fine', slow: false), WhereService.streamEvery('fine', slow: true)], [5, 30]);
      await (WhereCfg(on: true)
            ..applyPreset('precise')
            ..scanS = 4)
          .save();
      fgs.running = true;
      await KeepService.saveSig('false|true|true');
      Whereabouts.fake = (m, path, body) async => {'ok': 1};
      Whereabouts.locate = (acc, {required plain, required limit}) async => _pos(50.4501, 30.5234);
      Duration every() => (geo.streamSettings as AndroidSettings).intervalDuration!;
      WhereService.restAfterS = 0;
      await WhereService.start();
      final n = geo.streams;
      expect(every(), const Duration(seconds: 5));
      geo.stream.add(_pos(50.4501, 30.5234));
      geo.stream.add(_pos(50.4501, 30.52341));
      await _wait(200);
      expect([geo.streams, every()], [n + 1, const Duration(seconds: 30)]);
      geo.stream.add(_pos(50.4501, 30.5290));
      await _wait(200);
      expect([geo.streams, every()], [n + 2, const Duration(seconds: 5)]);
      WhereService.restAfterS = 180;
      await WhereService.stop();
    });

    test('служба лише заради Bluetooth: додаток закрили — зупиняє себе; додаток живий — працює', () async {
      await (WhereCfg(on: true)..applyPreset('balanced')).save();
      fgs.running = true;
      await KeepService.saveSig('true|false|false');
      MainLink.serve(() => {'vis': false, 'ble': true, 'busy': false, 'heard': <String, dynamic>{}});
      for (var i = 0; i < 4; i++) {
        await WhereService.tick(reload: i == 0);
      }
      expect(fgs.running, isTrue);
      // вікно додатка закрили: його рушія більше немає, відповідати нікому
      MainLink.close();
      await WhereService.tick();
      await WhereService.tick();
      expect(fgs.running, isTrue, reason: 'одна-дві тиші — ще не «закрито»');
      await WhereService.tick();
      expect(fgs.running, isFalse);
      expect(await KeepService.sig(), '');
      expect((await _journal()).last, 'svc: додаток закрито, запис «Точно» не ввімкнено: служба не потрібна');
      await WhereService.stop();
    });
  });

  // stopWithTask="true" зупиняв службу разом з вікном додатка: змахнули додаток — трек обривався
  test('маніфест: служба запису переживає закриття вікна додатка і має право на місце', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final at = m.indexOf('com.pravera.flutter_foreground_task.service.ForegroundService');
    final svc = m.substring(at, m.indexOf('/>', at));
    expect(svc, contains('android:stopWithTask="false"'));
    expect(svc, contains('android:foregroundServiceType="connectedDevice|location"'));
    expect(m, contains('android.permission.FOREGROUND_SERVICE_LOCATION'));
  });

  test('«Точно»: хто вже вибрав цей набір, отримує щільніший трек (50 м замість 100 чи 250)', () async {
    for (final old in [250, 100]) {
      SharedPreferences.setMockInitialValues({
        'where_cfg': '{"on":true,"preset":"precise","listen":"fg","every":2,"scan_s":12,"geo":"fine","track_m":$old}',
      });
      final c = await WhereCfg.load();
      expect([c.trackM, c.matchingPreset], [50, 'precise']);
    }
    // свій вибір 100 м з іншим темпом перевірок (набір «Свій») не чіпаємо
    SharedPreferences.setMockInitialValues({
      'where_cfg': '{"on":true,"preset":"custom","listen":"fg","every":1,"scan_s":12,"geo":"fine","track_m":100}',
    });
    expect((await WhereCfg.load()).trackM, 100);
    // свій вибір 250 м (набір «Свій») не чіпаємо
    SharedPreferences.setMockInitialValues({
      'where_cfg': '{"on":true,"preset":"custom","listen":"fg","every":5,"scan_s":12,"geo":"fine","track_m":250}',
    });
    expect((await WhereCfg.load()).trackM, 250);
  });

  test('зв\'язок служби з додатком: знімок і подія', () async {
    final events = <String>[];
    MainLink.serve(() => {'ble': true, 'heard': <String, dynamic>{}}, onEvent: events.add);
    expect((await MainLink.ask())?['ble'], isTrue);
    MainLink.tell('checked');
    await _wait();
    expect(events, ['checked']);
    MainLink.close();
    expect(await MainLink.ask(wait: const Duration(milliseconds: 200)), isNull);
  });
}
