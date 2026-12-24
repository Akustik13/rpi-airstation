import 'dart:convert';

import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/rooms_widget.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/services/widget_prefs.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 24, 14, 32);
  final s = now.millisecondsSinceEpoch / 1000;
  Map<String, dynamic> tag(num t, num h, {num ago = 5, Map<String, num> more = const {}}) => {
    'last': s - ago,
    'pkt_s': 5,
    'vals': {'temperature': t, 'humidity': h, ...more},
  };
  final metas = [
    TagMeta('B', name: 'Мітка 2', group: 'Спальня'),
    TagMeta('W', name: 'Мітка 3', group: 'Ванна'),
    TagMeta('O', name: 'Вулиця', group: 'Надворі', kind: 'outdoor'),
    TagMeta('K', name: 'Ключі', group: kCarryGroup, kind: 'carry'),
  ];
  Map<String, dynamic> run(
    Map<String, Map> ext, {
    List<TagMeta>? tags,
    Map<String, dynamic>? state,
    String room = 'Вітальня',
    int? age = 3,
    Map<String, dynamic> prev = const {},
    DateTime? at,
    bool noStation = false,
  }) => RoomsWidgetSync.compose(
    Rooms.fromState(
      noStation
          ? null
          : state ?? {'name': 'AirStation', 'sensors': {'co2': 780, 'temperature': 22.4, 'humidity': 41}},
      TagStore.viewsFrom(ext, {}, tags ?? metas, stateTs: s, now: at ?? now),
      room: room,
      stationAge: age,
      fresh: (age ?? 0) <= 600,
      order: ['Вітальня', 'Спальня', 'Ванна', 'Надворі'],
    ),
    now: at ?? now,
    prev: prev,
    hasStation: !noStation,
  );
  Map row(Map d, String id) => (d['rooms'] as List).firstWhere((r) => r['id'] == id) as Map;
  final all = {'B': tag(19.8, 52), 'W': tag(23.6, 78), 'O': tag(-2.1, 88), 'K': tag(22, 40)};

  test('станція й мітки разом, порядок як у додатку, найгірша кімната в заголовку', () {
    final d = run(all);
    expect([for (final r in d['rooms']) r['name']], ['Вітальня', 'Спальня', 'Ванна', 'Надворі']);
    expect([d['title'], d['tc'], d['key']], ['Ванна: дуже волого', RoomsWidgetSync.cool, 'near']);
    expect([row(d, 'вітальня')['v'], row(d, 'вітальня')['v2'], row(d, 'вітальня')['sub']], ['22.4°', '41%', 'CO₂ 780 · норма']);
    expect([row(d, 'ванна')['sub'], row(d, 'ванна')['c2']], ['дуже волого', RoomsWidgetSync.cool]);
    expect(row(d, 'спальня')['sub'], 'комфорт');
    // надворі вологість 88 % — не відхилення; мінус — справжній
    expect([row(d, 'надворі')['v'], row(d, 'надворі')['lvl'], row(d, 'надворі')['c2']], ['−2.1°', 0, '']);
    expect(row(d, 'надворі')['sub'], startsWith('відчувається −'));
    jsonEncode(d);
  });

  test('усе в нормі, брелок не поруч', () {
    final d = run({...all, 'W': tag(23, 50), 'K': tag(22, 40, ago: 9000)});
    expect([d['title'], d['tc'], d['key']], ['Удома все добре', RoomsWidgetSync.good, 'away']);
  });

  test('мітка зникла: числа лишаються, час — останніх даних, а не оновлення', () {
    final d = run({...all, 'W': tag(23, 50), 'B': tag(19.8, 52, ago: 5 * 3600 + 20 * 60)});
    final r = row(d, 'спальня');
    expect([r['lost'], r['v'], r['sub']], [true, '19.8°', "немає зв'язку з 09:12"]);
    expect(d['title'], "Спальня: немає зв'язку");
  });

  test('порожнє оновлення: 20 хв віримо минулим даним, далі — немає зв\'язку', () {
    final first = jsonDecode(jsonEncode(run(all))) as Map<String, dynamic>;
    final soon = now.add(const Duration(minutes: 15));
    var d = run({}, prev: first, at: soon, noStation: true);
    expect([row(d, 'спальня')['v'], row(d, 'спальня')['lost']], ['19.8°', false]);
    expect([row(d, 'вітальня')['v'], row(d, 'вітальня')['lost']], ['22.4°', false]); // станція з минулого разу
    d = run({}, prev: jsonDecode(jsonEncode(d)) as Map<String, dynamic>, at: now.add(const Duration(minutes: 40)), noStation: true);
    expect([row(d, 'спальня')['v'], row(d, 'спальня')['lost'], row(d, 'спальня')['sub']], ['19.8°', true, "немає зв'язку з 14:31"]);
    expect(d['title'], "Немає зв'язку");
  });

  test('станція офлайн; без кімнати; мітки без кімнати не зливаються', () {
    var d = run({}, tags: [], age: 7200);
    expect([row(d, 'вітальня')['lost'], row(d, 'вітальня')['sub']], [true, "немає зв'язку з 12:32"]);
    d = run({'A': tag(20, 40), 'C': tag(25, 45)}, tags: [TagMeta('A', name: 'Перша'), TagMeta('C', name: 'Друга')], room: '');
    expect([for (final r in d['rooms']) r['name']], ['AirStation', 'Перша', 'Друга']);
    expect(row(d, 'друга')['v'], '25.0°');
  });

  test('погане повітря червоним, нова мітка без даних, порожньо', () {
    final d = run({}, state: {'name': 'A', 'sensors': {'co2': 1450, 'temperature': 22, 'humidity': 40}}, tags: [metas.first]);
    expect([d['title'], d['tc']], ['Вітальня: CO₂ 1450 · погано', RoomsWidgetSync.bad]);
    expect([row(d, 'спальня')['v'], row(d, 'спальня')['sub']], ['—', 'ще немає даних']);
    expect(RoomsWidgetSync.compose([])['rooms'], isEmpty);
    expect(decodeWidgetLaunch(Uri.parse('airstation://room?i=2')), (page: 'room', index: 2));
  });
}
