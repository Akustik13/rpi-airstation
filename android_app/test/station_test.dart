import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('demo: connect, state, commands, settings', () async {
    final st = Station();
    await st.connect(DemoTransport());
    expect(st.connected, isTrue);
    expect(st.state?['sensors'], isA<Map>());
    expect(st.screens, contains('air'));
    expect(await st.command('screen', {'to': 'next'}), isTrue);
    expect(st.state?['screen'], 'wx1');
    expect(await st.command('brightness', {'v': 40}), isTrue);
    expect(st.state?['brightness'], 40);
    expect(st.settings['bright_mode'], 'const');
    expect(await st.saveSettings({'screen_off_from': '23:30'}), isTrue);
    expect(st.settings['screen_off_from'], '23:30');
    final h = await st.request('history', {'key': 'co2', 'hours': 6, 'points': 50});
    expect((h['pts'] as List).length, 50);
    await st.disconnect();
    expect(st.connected, isFalse);
  });
}
