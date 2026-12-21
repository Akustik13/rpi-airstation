import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:airstation_app/services/notif_log.dart';

void main() {
  test('payload round trip', () {
    final e = NotifEntry(key: '123', at: DateTime(2026), title: 't', body: 'b', target: 'airstation://people');
    expect(NotifLog.parse(NotifLog.payloadFor(e)), ('123', 'airstation://people'));
    expect(NotifLog.parse('diary'), isNull);
    expect(NotifLog.parse(null), isNull);
  });

  test('log keeps full text, newest first', () async {
    SharedPreferences.setMockInitialValues({});
    final long = 'Дуже довгий текст ' * 40;
    await NotifLog.add('Перше', 'коротко', channel: 'station');
    final e = await NotifLog.add('Звіт', long, channel: 'diary', target: 'diary');
    final all = await NotifLog.all();
    expect(all.length, 2);
    expect(all.first.key, e.key);
    expect(all.first.body, long);
    expect(all.first.target, 'diary');
    expect(all.last.channel, 'station');
  });
}
