import 'dart:convert';

import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Пакет у ефірі: реклама (BTHome) разом із відповіддю на запит (самоопис "AS" у manufacturer data 0xFFFF).
ScanResult _adv(String mac, DateTime t, {List<int>? bthome, List<int>? desc}) => ScanResult(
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
  rssi: -70,
  timeStamp: t,
);

// самоописи, як шле прошивка: "AS" ver fw sensor parts period(u16) caps(u16) gas(u32)
// BME680: батарея, температура, вологість, тиск, напруга, газ 123456 Ом
const _bme680 = [0x41, 0x53, 1, 0x19, 1, 2, 10, 0, 0x3F, 0, 0x40, 0xE2, 0x01, 0x00];
// BME280: те саме без газу
const _bme280 = [0x41, 0x53, 1, 0x19, 4, 1, 10, 0, 0x1F, 0, 0, 0, 0, 0];
// BMP280: без вологості й газу
const _bmp280 = [0x41, 0x53, 1, 0x19, 5, 1, 10, 0, 0x1B, 0, 0, 0, 0, 0];
// датчика немає (витягли): лише батарея, напруга, «батарея розряджена»
const _none = [0x41, 0x53, 1, 0x19, 0, 1, 10, 0, 0x11, 0x10, 0, 0, 0, 0];

// BTHome: 21.50 °C, 40 %, батарея 77 %
const _thb = [0x40, 0x00, 0x07, 0x01, 77, 0x02, 0x66, 0x08, 0x03, 0xA0, 0x0F];
// BTHome: батарея 77 %, 21.50 °C, 1000.00 гПа
const _tpb = [0x40, 0x00, 0x08, 0x01, 77, 0x02, 0x66, 0x08, 0x04, 0xA0, 0x86, 0x01];

Map<String, dynamic>? _bt(List<int> d) => parseBthome(d)..remove('packet');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    TagStore.tags.value = [];
    TagStore.heard.value = {};
  });

  test('інший датчик у самоописі — старих значень не лишається', () {
    final s = SensorSeen('AA:BB:CC:DD:5A:01');
    expect(mergeTagPacket(s, _bt(_thb), parseDescriptor(_bme680)), isFalse);
    expect([s.vals['sensor'], s.vals['humidity'], s.vals['gas_resistance']], ['BME680', 40.0, 123456]);

    // BME680 → BME280: газу більше немає, вологість — з нового пакета
    expect(mergeTagPacket(s, _bt(_thb), parseDescriptor(_bme280)), isTrue);
    expect(s.vals['sensor'], 'BME280');
    expect(s.vals.containsKey('gas_resistance'), isFalse);
    expect(s.vals['humidity'], 40.0);

    // BME280 → BMP280: вологість лишалася б зі старого датчика назавжди
    expect(mergeTagPacket(s, _bt(_tpb), parseDescriptor(_bmp280)), isTrue);
    expect(s.vals.keys.toSet().intersection({'humidity', 'gas_resistance'}), isEmpty);
    expect([s.vals['temperature'], s.vals['pressure'], s.vals['battery']], [21.5, 1000.0, 77]);
  });

  test('той самий датчик, але міряє менше — прибираємо лише те, чого нема в самоописі', () {
    final s = SensorSeen('AA:BB:CC:DD:5A:02');
    mergeTagPacket(s, _bt(_thb), parseDescriptor(_bme280));
    s.vals['Bad-Key'] = 1; // невідоме й службове — не чіпаємо
    // вологість не читається: у самоописі її вже немає
    expect(mergeTagPacket(s, null, parseDescriptor([..._bme280.sublist(0, 8), 0x1B, 0, 0, 0, 0, 0])), isFalse);
    expect(s.vals.containsKey('humidity'), isFalse);
    expect([s.vals['temperature'], s.vals['fw'], s.vals['period'], s.vals['Bad-Key']], [21.5, '1.9', 10, 1]);

    // пакет без самоопису — просто доливає значення (мітка шле їх частинами)
    final at = s.descAt;
    mergeTagPacket(s, {'battery': 70}, null);
    expect([s.vals['temperature'], s.vals['battery'], s.descAt], [21.5, 70, at]);
  });

  test('сторінка «Мітки»: пошук телефона після заміни датчика не показує старі значення', () {
    const mac = 'AA:BB:CC:DD:5A:03';
    final t = DateTime.now().subtract(const Duration(seconds: 30));
    final page = AirSensorScanner();
    page.note([_adv(mac, t, bthome: _thb, desc: _bme680)]);
    expect(page.found[mac]!.vals['gas_resistance'], 123456);
    page.note([_adv(mac, t.add(const Duration(seconds: 10)), bthome: _tpb, desc: _bmp280)]);
    final v = page.found[mac]!.vals;
    expect([v['sensor'], v.containsKey('humidity'), v.containsKey('gas_resistance')], ['BMP280', false, false]);
    expect(page.found[mac]!.descAt, t.add(const Duration(seconds: 10)));
  });

  test('телефон помічає заміну датчика на мітці зі списку й пам\'ятає її', () async {
    const mac = 'AA:BB:CC:DD:5A:04', other = 'AA:BB:CC:DD:5A:05';
    TagStore.tags.value = [TagMeta(mac)];
    final t = DateTime.now().subtract(const Duration(seconds: 50));
    TagStore.noteScan([_adv(mac, t, bthome: _thb, desc: _bme680), _adv(other, t, bthome: _thb, desc: _bme680)]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(TagStore.swapOf(mac), isNull);

    // датчик витягли («немає»), потім поставили BMP280: заміна — BME680 → BMP280
    TagStore.noteScan([_adv(mac, t.add(const Duration(seconds: 10)), desc: _none)]);
    TagStore.noteScan([_adv(mac, t.add(const Duration(seconds: 20)), bthome: _tpb, desc: _bmp280)]);
    // чужа мітка (не в списку) — не відстежуємо
    TagStore.noteScan([_adv(other, t.add(const Duration(seconds: 20)), bthome: _tpb, desc: _bmp280)]);
    await Future<void>.delayed(const Duration(milliseconds: 600));

    final sw = TagStore.swapOf(mac);
    expect([sw?.from, sw?.to], ['BME680', 'BMP280']);
    expect(TagStore.swapOf(other), isNull);
    expect(TagStore.swapOf(mac, now: DateTime.now().add(const Duration(days: 2))), isNull);
    final h = TagStore.heard.value[mac]!;
    expect(
      [h.vals['sensor'], h.vals.containsKey('humidity'), h.vals.containsKey('gas_resistance')],
      ['BMP280', false, false],
    );

    // збережено: після перезапуску додатка заміну видно й далі
    final p = await SharedPreferences.getInstance();
    expect(jsonDecode(p.getString('tags_sensor')!), {mac: 'BMP280'});
    expect((jsonDecode(p.getString('tags_swaps')!) as Map)[mac].sublist(0, 2), ['BME680', 'BMP280']);
  });

  test('заміну, зроблену поки додаток був закритий, теж видно', () async {
    const mac = 'AA:BB:CC:DD:5A:06';
    SharedPreferences.setMockInitialValues({
      'tags_meta': jsonEncode([TagMeta(mac).toJson()]),
      'tags_sensor': jsonEncode({mac: 'BME280'}),
    });
    await TagStore.load();
    expect(TagStore.swapOf(mac), isNull);
    TagStore.noteScan([_adv(mac, DateTime.now(), bthome: _tpb, desc: _bmp280)]);
    expect([TagStore.swapOf(mac)?.from, TagStore.swapOf(mac)?.to], ['BME280', 'BMP280']);
  });

  test('станція ще пам\'ятає старий датчик — картка за свіжим самоописом, який чув телефон', () {
    const mac = 'AA:BB:CC:DD:5A:07';
    final now = DateTime.now();
    final h = SensorSeen(mac)..rssi = -80;
    mergeTagPacket(h, _bt(_tpb), parseDescriptor(_bmp280), at: now.subtract(const Duration(minutes: 1)));
    h.seen = now.subtract(const Duration(minutes: 1));
    // станція чує мітку краще (свіжіші дані), але її значення — ще від BME680
    final ext = {
      mac: {
        'mac': mac,
        'age': 5,
        'link': 'ok',
        'sensor': 'BME680',
        'vals': {'temperature': 21.4, 'humidity': 41.0, 'pressure': 1000.5, 'gas_resistance': 99000, 'battery': 76},
      },
    };
    TagView view() => TagStore.viewsFrom(ext, {mac: h}, [TagMeta(mac)], stateLag: 2, now: now).single;

    var v = view();
    expect(v.fromStation, isTrue);
    expect(v.vals, {'temperature': 21.4, 'pressure': 1000.5, 'battery': 76});
    expect(v.info['sensor'], 'BMP280');

    // «Мітки» (дані станції): те саме правило
    TagStore.heard.value = {mac: h};
    expect(TagStore.trimToTag(mac, Map<String, dynamic>.from(ext[mac]!['vals'] as Map), now: now).keys, [
      'temperature',
      'pressure',
      'battery',
    ]);
    expect(TagStore.sensorNow(mac, now: now), 'BMP280');

    // самоопис давній (телефон мітку давно не чув) — не вгадуємо, показуємо як є
    h.descAt = now.subtract(const Duration(minutes: 20));
    v = view();
    expect(v.vals.containsKey('humidity'), isTrue);
    expect(v.info['sensor'], 'BME680');
    expect(TagStore.sensorNow(mac, now: now), isNull);
  });
}
