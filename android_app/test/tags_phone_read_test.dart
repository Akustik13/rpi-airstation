import 'dart:convert';

import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Пакет у ефірі, як його віддає flutter_blue_plus на Android: реклама (BTHome) разом із відповіддю на
/// запит (назва + самоопис "AS" у manufacturer data 0xFFFF).
ScanResult _adv(String mac, DateTime t, {List<int>? bthome, List<int>? desc, int rssi = -71}) => ScanResult(
  device: BluetoothDevice(remoteId: DeviceIdentifier(mac)),
  advertisementData: AdvertisementData(
    advName: 'AirSens',
    txPowerLevel: null,
    appearance: null,
    connectable: true,
    manufacturerData: {0xFFFF: ?desc},
    serviceData: {Guid('fcd2'): ?bthome},
    serviceUuids: const [],
  ),
  rssi: rssi,
  timeStamp: t,
);

// BTHome v2: пакет 7, 21.50 °C, 40 %, батарея 77 %
const _pkt = [0x40, 0x00, 0x07, 0x02, 0x66, 0x08, 0x03, 0xA0, 0x0F, 0x01, 77];

// самоопис, як шле прошивка (app_ble.c): "AS" ver=1 fw=1.9 BME280 parts=1 period=10 с caps=0x001F gas=0
const _desc = [0x41, 0x53, 1, 0x19, 4, 1, 10, 0, 0x1F, 0, 0, 0, 0, 0];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    TagStore.fakePost = null;
    TagStore.tags.value = [];
  });

  test('самоопис мітки — 14 байтів, як у прошивці й станції', () {
    expect(parseDescriptor(_desc), {
      'fw': '1.9',
      'sensor': 'BME280',
      'parts': 1,
      'period': 10,
      'params': ['battery', 'temperature', 'humidity', 'pressure', 'voltage'],
    });
    // BME680: газ (опір, Ом) — у самоописі, коли є біт газу
    final d = parseDescriptor([0x41, 0x53, 1, 0x19, 1, 2, 30, 0, 0x3F, 0, 0x40, 0xE2, 0x01, 0x00]);
    expect([d['sensor'], d['parts'], d['period'], d['gas_resistance']], ['BME680', 2, 30, 123456]);
    expect((d['params'] as List).last, 'gas_resistance');
    // коротший чи іншої версії — не наш формат, без помилки
    expect(parseDescriptor(_desc.sublist(0, 12)), isEmpty);
    expect(parseDescriptor([0x41, 0x53, 2, ..._desc.sublist(3)]), isEmpty);
  });

  test('реклама разом із самоописом: телефон чує мітку — і картка, і «Мітки»', () async {
    final t = DateTime.now().subtract(const Duration(seconds: 2));
    final r = _adv('AA:BB:CC:DD:7E:01', t, bthome: _pkt, desc: _desc);
    final page = AirSensorScanner();
    expect(page.note([r]), isTrue);
    expect(page.found['AA:BB:CC:DD:7E:01']!.vals['period'], 10);

    TagStore.noteScan([r]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    final h = TagStore.heard.value['AA:BB:CC:DD:7E:01'];
    expect(h, isNotNull);
    expect(
      [h!.vals['temperature'], h.vals['humidity'], h.vals['battery'], h.vals['sensor']],
      [21.5, 40.0, 77, 'BME280'],
    );
    expect(h.vals.containsKey('packet'), isFalse);
    expect(TagStore.phoneHearing('AA:BB:CC:DD:7E:01')?.$1, 'ok');

    // пакет, якого додаток не розуміє, не зупиняє решту: мітка однаково «чути»
    final odd = _adv('AA:BB:CC:DD:7E:02', DateTime.now(), bthome: [0x40, 0x02, 0x66], desc: [0x41, 0x53, 1, 0x19]);
    expect(page.note([odd]), isTrue);
    TagStore.noteScan([odd]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(TagStore.heard.value.containsKey('AA:BB:CC:DD:7E:02'), isTrue);
  });

  test('телефон чує мітку, а станція ні — сам передає її дані на сервер, раз на хвилину', () async {
    SharedPreferences.setMockInitialValues({
      'cloud_host': 'https://hub.test',
      'cloud_device_id': 'st1',
      'cloud_user': 'app',
      'cloud_pass': 'pw',
    });
    final posts = <(Uri, Map<String, String>, Map)>[];
    var code = 200;
    TagStore.fakePost = (u, h, b) async {
      posts.add((u, h, jsonDecode(b) as Map));
      return code;
    };
    TagStore.tags.value = [TagMeta('AA:BB:CC:DD:7E:44')];
    final t = DateTime.now().subtract(const Duration(seconds: 40));
    TagStore.noteScan([_adv('AA:BB:CC:DD:7E:44', t, bthome: _pkt, desc: _desc)]);
    // чужа мітка (не в списку) — не наша, на сервер не йде
    TagStore.noteScan([_adv('11:22:33:44:55:66', t, bthome: _pkt)]);
    await Future<void>.delayed(const Duration(milliseconds: 800));

    final ts = t.millisecondsSinceEpoch ~/ 1000;
    expect(posts.length, 1);
    final (u, h, b) = posts.single;
    expect('$u', 'https://hub.test/api/st1/tag_log');
    expect(h['Authorization'], 'Basic ${base64Encode(utf8.encode('app:pw'))}');
    expect(b, {
      'mac': 'AA:BB:CC:DD:7E:44',
      'prefix': 'x7e44_',
      'rows': [
        [
          -ts,
          ts,
          {'battery': 77, 'temperature': 21.5, 'humidity': 40.0},
        ],
      ],
    });
    expect(TagStore.sent.value['AA:BB:CC:DD:7E:44'], DateTime.fromMillisecondsSinceEpoch(ts * 1000));

    // за 10 с новий пакет — ще рано, хвилина не минула
    TagStore.noteScan([_adv('AA:BB:CC:DD:7E:44', t.add(const Duration(seconds: 10)), bthome: _pkt)]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(posts.length, 1);

    // сервер не прийняв — без повторів щосекунди: наступна спроба за 5 хв
    code = 500;
    final s = {...TagStore.sent.value}..remove('AA:BB:CC:DD:7E:44');
    TagStore.sent.value = s;
    await TagStore.sendHeardNow();
    expect(posts.length, 2);
    TagStore.noteScan([_adv('AA:BB:CC:DD:7E:44', t.add(const Duration(seconds: 20)), bthome: _pkt)]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(posts.length, 2);
    expect(TagStore.sent.value.containsKey('AA:BB:CC:DD:7E:44'), isFalse);

    // сервер не налаштовано — тихо нічого
    SharedPreferences.setMockInitialValues({});
    code = 200;
    await TagStore.sendHeardNow();
    expect(posts.length, 2);
  });

  test('що передавати: лише те, що чує сам телефон; ключі як у станції', () {
    final now = DateTime.now();
    final h = SensorSeen('AA:BB:CC:DD:7E:55')
      ..seen = now.subtract(const Duration(seconds: 4))
      ..rssi = -70;
    h.vals.addAll({
      'temperature': 3.2,
      'humidity': 88.0,
      'battery_low': 0,
      'fw': '1.9',
      'period': 10,
      'params': ['temperature'],
      'Bad-Key': 1,
    });
    List<TagView> v(Map<String, Map> ext) =>
        TagStore.viewsFrom(ext, {h.mac: h}, [TagMeta(h.mac)], stateLag: 2, now: now);
    final ts = h.seen.millisecondsSinceEpoch ~/ 1000;

    // станція мітку не чує (давно загубила) — передає телефон; «Надворі» станції — ключі out_
    final lost = {
      h.mac: {'mac': h.mac, 'age': 4000, 'link': 'lost', 'outdoor': true},
    };
    final due = TagStore.toSend(v(lost), {h.mac: h}, {});
    expect([due.length, due.single.$1, due.single.$2], [1, h.mac, 'out_']);
    expect(due.single.$3, [
      -ts,
      ts,
      {'temperature': 3.2, 'humidity': 88.0, 'battery_low': 0},
    ]);
    // не прив'язана — x<4 hex>_
    expect(TagStore.toSend(v({}), {h.mac: h}, {}).single.$2, 'x7e55_');
    // станція чує сама — вона й передає
    final ok = {
      h.mac: {'mac': h.mac, 'age': 5, 'link': 'ok'},
    };
    expect(TagStore.toSend(v(ok), {h.mac: h}, {}), isEmpty);
    // передано 30 с тому — ще рано; 61 с тому — пора
    expect(TagStore.toSend(v({}), {h.mac: h}, {h.mac: h.seen.subtract(const Duration(seconds: 30))}), isEmpty);
    expect(TagStore.toSend(v({}), {h.mac: h}, {h.mac: h.seen.subtract(const Duration(seconds: 61))}).length, 1);
    // телефон давно не чує — нічого
    h.seen = now.subtract(const Duration(minutes: 20));
    expect(TagStore.toSend(v({}), {h.mac: h}, {}), isEmpty);
  });
}
