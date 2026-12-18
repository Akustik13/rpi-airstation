import 'package:airstation_app/services/tag_store.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('будь-який пошук телефона оновлює картки: дані, сигнал, час пакета', () async {
    SharedPreferences.setMockInitialValues({});
    TagStore.heard.value = {};
    final t = DateTime.now().subtract(const Duration(seconds: 3));
    // BTHome v2: 21.50 °C, 40 %, батарея 77 %
    const pkt = [0x40, 0x02, 0x66, 0x08, 0x03, 0xA0, 0x0F, 0x01, 77];
    TagStore.noteScan([
      _adv('aa:bb:cc:dd:ee:01', t, bthome: pkt),
      _adv('11:22:33:44:55:66', t), // не мітка — пропускаємо
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(TagStore.heard.value.keys, ['AA:BB:CC:DD:EE:01']);
    final h = TagStore.heard.value['AA:BB:CC:DD:EE:01']!;
    expect([h.vals['temperature'], h.vals['humidity'], h.vals['battery']], [21.5, 40.0, 77]);
    expect([h.rssi, h.seen], [-67, t]);
    // той самий пакет у повторному списку пошуку — не «свіжіший» і не міняє сигнал
    TagStore.noteScan([_adv('AA:BB:CC:DD:EE:01', t, bthome: pkt, rssi: -50)]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(TagStore.heard.value['AA:BB:CC:DD:EE:01']!.rssi, -67);
    // новий пакет — новий час і сигнал
    final t2 = t.add(const Duration(seconds: 2));
    TagStore.noteScan([_adv('AA:BB:CC:DD:EE:01', t2, bthome: pkt, rssi: -58)]);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(
      [TagStore.heard.value['AA:BB:CC:DD:EE:01']!.rssi, TagStore.heard.value['AA:BB:CC:DD:EE:01']!.seen],
      [-58, t2],
    );
  });
}
