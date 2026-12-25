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

  test('дзвіночок: старе після оновлення прочитане, нове рахується, переглянули — нуль', () async {
    SharedPreferences.setMockInitialValues({});
    await NotifLog.add('Ще до дзвіночка', 'старе', at: DateTime.now().subtract(const Duration(hours: 1)));
    NotifLog.unread.value = 0;
    await NotifLog.refreshUnread(); // перший запуск: усе наявне — прочитане
    expect(NotifLog.unread.value, 0);

    await Future<void>.delayed(const Duration(milliseconds: 5));
    await NotifLog.add('Нове', 'щойно', channel: 'station');
    expect(NotifLog.unread.value, 1);
    NotifLog.unread.value = 0;
    await NotifLog.refreshUnread(); // напр. повернулись у додаток після фонового сповіщення
    expect(NotifLog.unread.value, 1);

    await NotifLog.markSeen();
    expect(NotifLog.unread.value, 0);
    await NotifLog.refreshUnread();
    expect(NotifLog.unread.value, 0);
  });
}
