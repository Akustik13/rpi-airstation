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
}
