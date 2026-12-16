import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('demo: connect, state, commands, settings', () async {
    SharedPreferences.setMockInitialValues({});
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

  test('offline cache: save and restore', () async {
    SharedPreferences.setMockInitialValues({});
    final st = Station();
    await st.connect(DemoTransport());
    await st.saveCache(force: true);
    await st.disconnect();
    expect(st.showHome, isFalse);
    expect(await st.loadCache(), isTrue);
    expect(st.offline, isTrue);
    expect(st.showHome, isTrue);
    expect(st.state?['sensors'], isA<Map>());
    expect(st.cachedAt, isNotNull);
  });
}
