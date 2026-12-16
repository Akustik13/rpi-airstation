import 'package:airstation_app/transport/cloud_io.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('wsUrl', () {
    expect(wsUrl('https://air.example.com'), 'wss://air.example.com/mqtt');
    expect(wsUrl('https://air.example.com/'), 'wss://air.example.com/mqtt');
    expect(wsUrl('wss://h:8443/mq'), 'wss://h:8443/mq');
    expect(wsUrl('broker.local'), isNull);
    expect(wsUrl('10.0.0.5'), isNull);
  });
  test('wsPort бере порт з адреси (NAS :567), а не з поля «Порт»', () {
    expect(wsPort('https://akustik.synology.me:567'), 567);
    expect(wsPort('https://air.example.com'), 443);
    expect(wsPort('http://192.168.2.123:8095'), 8095);
    expect(wsPort('http://h'), 80);
  });
}
