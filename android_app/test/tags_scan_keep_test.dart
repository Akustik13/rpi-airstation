import 'dart:async';

import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:flutter_blue_plus_platform_interface/flutter_blue_plus_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Bluetooth телефона без Android: увімкнено, рахує старти й зупинки пошуку.
final class _FakeBle extends FlutterBluePlusPlatform {
  int starts = 0, stops = 0;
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
  Future<bool> stopScan(BmStopScanRequest request) async {
    stops++;
    return true;
  }
}

/// Пакет у ефірі, як його віддає flutter_blue_plus.
ScanResult _adv(String mac, DateTime t, {List<int>? bthome, int rssi = -67}) => ScanResult(
  device: BluetoothDevice(remoteId: DeviceIdentifier(mac)),
  advertisementData: AdvertisementData(
    advName: bthome == null ? 'Навушники' : 'AirSensor',
    txPowerLevel: null,
    appearance: null,
    connectable: false,
    manufacturerData: const {},
    serviceData: {Guid('fcd2'): ?bthome},
    serviceUuids: const [],
  ),
  rssi: rssi,
  timeStamp: t,
);

// BTHome v2: 21.50 °C, 40 %, батарея 77 %
const _pkt = [0x40, 0x02, 0x66, 0x08, 0x03, 0xA0, 0x0F, 0x01, 77];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final ble = _FakeBle();
  FlutterBluePlusPlatform.instance = ble;

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('пошук міток не гасне: інша сторінка, шторка, згорнули й повернулись', () async {
    TagStore.restartAfter = const Duration(milliseconds: 100);
    Future<void> wait([int ms = 400]) => Future<void>.delayed(Duration(milliseconds: ms));

    await TagStore.listen(); // мітки на Головній
    await wait();
    expect([ble.starts, FlutterBluePlus.isScanningNow], [1, true]);

    // сторінка «Мітки» відкрилась: слухає той самий пошук, без нового старту
    final page = AirSensorScanner();
    await TagStore.listen();
    await page.start(() {}, join: true);
    expect(ble.starts, 1);
    // і закрилась: мітки ще на екрані — пошук іде далі
    await page.stop();
    await TagStore.unlisten();
    await wait();
    expect([ble.stops, FlutterBluePlus.isScanningNow], [0, true]);

    // пошук зупинив хтось інший (з'єднання зі станцією, стара сторінка) — за мить іде знову
    await FlutterBluePlus.stopScan();
    await wait();
    expect([ble.starts, FlutterBluePlus.isScanningNow], [2, true]);

    // шторка, знімок екрана: додаток видно — пошук не чіпаємо
    TagStore.lifecycle(AppLifecycleState.inactive);
    TagStore.lifecycle(AppLifecycleState.resumed);
    await wait();
    expect([TagStore.paused, ble.starts, ble.stops], [false, 2, 1]);

    // згорнули: пошук стоїть і сам не починається
    TagStore.lifecycle(AppLifecycleState.inactive);
    TagStore.lifecycle(AppLifecycleState.hidden);
    TagStore.lifecycle(AppLifecycleState.paused);
    await FlutterBluePlus.stopScan(); // за хвилину зупинився
    await wait();
    expect([TagStore.paused, ble.starts, TagStore.listenAge], [true, 2, null]);

    // повернулись — пошук знову йде
    TagStore.lifecycle(AppLifecycleState.hidden);
    TagStore.lifecycle(AppLifecycleState.inactive);
    TagStore.lifecycle(AppLifecycleState.resumed);
    await wait();
    expect([TagStore.paused, ble.starts, FlutterBluePlus.isScanningNow], [false, 3, true]);

    // поки телефон з'єднується з міткою, пошук не перезапускаємо
    final done = Completer<void>();
    final hold = AirSensorScanner.hold(() => done.future);
    await FlutterBluePlus.stopScan();
    await wait(600);
    expect([ble.starts, FlutterBluePlus.isScanningNow], [3, false]);
    done.complete();
    await hold;
    await wait();
    expect([ble.starts, FlutterBluePlus.isScanningNow], [4, true]);

    // мітки зникли з екрана — пошук зупинено, і сам він більше не починається
    final stops = ble.stops;
    await TagStore.unlisten();
    await wait();
    expect([ble.stops, ble.starts, FlutterBluePlus.isScanningNow], [stops + 1, 4, false]);
  });

  test('старти пошуку — не частіше, ніж дозволяє Android (не більше 4 за 30 с)', () {
    final t0 = DateTime(2026, 12, 18, 23, 0);
    final l = [for (var i = 0; i < 3; i++) t0.add(Duration(seconds: i * 2))];
    expect(TagStore.startWait(l, t0.add(const Duration(seconds: 5))), isNull);
    l.add(t0.add(const Duration(seconds: 6)));
    expect(TagStore.startWait(l, t0.add(const Duration(seconds: 7))), const Duration(seconds: 24));
    // за 30 с найстаршого старту вже не рахуємо
    expect(TagStore.startWait(l, t0.add(const Duration(seconds: 31))), isNull);
    expect(l.length, 3);
  });

  test('сторінка пошуку: мітка «поруч» лише від нових пакетів, час — коли пакет прийшов', () {
    final page = AirSensorScanner();
    final t = DateTime.now().subtract(const Duration(seconds: 40));
    expect(page.note([_adv('aa:bb:cc:dd:ee:02', t, bthome: _pkt)]), isTrue);
    expect(page.found['AA:BB:CC:DD:EE:02']!.seen, t);
    // пошук знову віддає весь список (прийшов пакет іншого пристрою) — мітка не «свіжішає»
    final again = [_adv('AA:BB:CC:DD:EE:02', t, bthome: _pkt, rssi: -50), _adv('11:22:33:44:55:66', DateTime.now())];
    expect(page.note(again), isFalse);
    expect([page.found['AA:BB:CC:DD:EE:02']!.seen, page.found['AA:BB:CC:DD:EE:02']!.rssi], [t, -67]);
    expect(page.found.keys, ['AA:BB:CC:DD:EE:02']);
  });

  test('«Мітки», сторінка мітки й картка кажуть однаково: поруч, пропуски, не чує', () async {
    final now = DateTime.now();
    TagStore.noteScan([_adv('AA:BB:CC:DD:EE:03', now.subtract(const Duration(seconds: 5)), bthome: _pkt, rssi: -81)]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(TagStore.phoneHearing('aa:bb:cc:dd:ee:03', now: now), ('ok', 5, -81));
    expect(TagStore.phoneHearing('AA:BB:CC:DD:EE:03', now: now.add(const Duration(seconds: 120)))?.$1, 'gaps');
    expect(TagStore.phoneHearing('AA:BB:CC:DD:EE:03', now: now.add(const Duration(seconds: 400))), isNull);
    // картка цієї мітки: станція не чує (далеко), телефон — так
    final v = TagStore.viewsFrom(
      {
        'AA:BB:CC:DD:EE:03': {'mac': 'AA:BB:CC:DD:EE:03', 'age': 3480, 'link': 'lost'},
      },
      TagStore.heard.value,
      [TagMeta('AA:BB:CC:DD:EE:03')],
      stateLag: 2,
      now: now,
    ).single;
    expect([v.stationHears, v.phoneState, v.phoneRssi, v.whoText], [false, 'ok', -81, 'лише телефон · щойно']);
  });
}
