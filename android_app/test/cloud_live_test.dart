@Tags(['live'])
library;

import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/cloud_io.dart';
import 'package:flutter_test/flutter_test.dart';

// Потрібен локальний брокер + станція (див. server/README.md). Запуск: flutter test --tags live
void main() {
  test('cloud: state + command via MQTT', () async {
    final st = Station();
    await st.connect(CloudTransport(CloudConfig(
        host: '127.0.0.1', port: 18830, tls: false, user: 'airstation-pi5-app', pass: 'a1', deviceId: 'airstation-pi5')));
    expect(st.state?['sensors']?['co2'], 640);
    expect(await st.command('brightness', {'v': 33}), isTrue);
    await st.disconnect();
  });
}
