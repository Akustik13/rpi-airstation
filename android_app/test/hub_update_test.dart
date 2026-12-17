import 'package:airstation_app/services/hub_update.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('версія сервера: розбір відповіді /api/hub/version', () {
    final v = HubVersion({
      'sha': '0123456789abcdef',
      'built': '2026-12-17T15:40:00Z',
      'updater': true,
      'update': {'state': 'idle'},
      'latest': {'sha': 'fedcba9876543210', 'date': '2026-12-17T16:00:00Z'},
      'available': true,
    });
    expect(v.short, '0123456');
    expect(HubVersion.label(v.sha, v.built), '0123456 · 2026-12-17');
    expect((v.updater, v.available, v.building, v.state), (true, true, false, 'idle'));
    expect(HubVersion({}).state, 'idle');
  });
}
