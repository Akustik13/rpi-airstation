import 'package:airstation_app/services/pairing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('QR зі станції розбирається і зберігається', () async {
    SharedPreferences.setMockInitialValues({});
    final i = PairInfo.parse('airstation://pair?v=1&name=AirStation-pi5&mac=d8:3a:dd:01:02:03&pin=1234'
        '&ip=192.168.2.201&id=airstation-pi5&host=https%3A%2F%2Fakustik.synology.me%3A567&port=443&tls=1'
        '&user=airstation-pi5&pass=s%26cr%3Dt')!;
    expect(i.mac, 'D8:3A:DD:01:02:03');
    expect(i.hasCloud, isTrue);
    await i.save();
    final p = await SharedPreferences.getInstance();
    expect(p.getString('pin'), '1234');
    expect(p.getString('cloud_host'), 'https://akustik.synology.me:567');
    expect(p.getString('cloud_pass'), 's&cr=t');
    expect(p.getString('last_ble_name'), 'AirStation-pi5');
  });
  test('чужі QR ігноруються', () {
    expect(PairInfo.parse('https://github.com/x'), isNull);
    expect(PairInfo.parse('airstation://pair?v=1'), isNull);
  });
}
