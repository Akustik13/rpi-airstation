import 'dart:convert';

import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/rooms_widget.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/services/weather_widget.dart';
import 'package:airstation_app/services/widget_prefs.dart';
import 'package:airstation_app/services/with_me.dart';
import 'package:airstation_app/ui/home_house.dart' show roomState;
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
    WithMeState withMe = const WithMeState(),
    Forecast? forecast,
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
    withMe: withMe,
    forecast: forecast,
  );
  Map row(Map d, String id) => (d['rooms'] as List).firstWhere((r) => r['id'] == id) as Map;
  final all = {'B': tag(19.8, 52), 'W': tag(23.6, 78), 'O': tag(-2.1, 88), 'K': tag(22, 40)};

  test('станція й мітки разом, порядок як у додатку, найгірша кімната в заголовку', () {
    final d = run(all);
    expect([for (final r in d['rooms']) r['name']], ['Вітальня', 'Спальня', 'Ванна', 'Надворі']);
    expect([d['title'], d['tc'], d['key']], ['Ванна: волого', RoomsWidgetSync.cool, 'near']);
    expect([row(d, 'вітальня')['v'], row(d, 'вітальня')['v2'], row(d, 'вітальня')['sub']], ['22.4°', '41%', 'комфорт · CO₂ 780']);
    expect([row(d, 'ванна')['sub'], row(d, 'ванна')['c2']], ['волого', RoomsWidgetSync.cool]);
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
    expect([d['title'], d['tc']], ['Вітальня: задушливо · CO₂ 1450', RoomsWidgetSync.bad]);
    expect([row(d, 'спальня')['v'], row(d, 'спальня')['sub']], ['—', 'ще немає даних']);
    expect(RoomsWidgetSync.compose([])['rooms'], isEmpty);
    expect(decodeWidgetLaunch(Uri.parse('airstation://room?i=2')), (page: 'room', index: 2));
  });

  test('«Зі мною»: удома — брелок з кімнати «З собою» (не першим); не вдома — що чує телефон, першим', () {
    var d = run(all);
    final home = d['me'] as Map;
    expect([home['id'], home['name'], home['icon'], home['v'], home['v2'], home['away'], home['lost']],
        ['@me', 'Зі мною', 'key', '22.0°', '40%', false, false]);
    expect(home['ts'], (s - 5) * 1000);
    // брелок поруч не вдома: числа телефона, висновок з його оцінки, час — коли чув, а не «щойно»
    final ts = s.round() - 300;
    final away = WithMeState(
      away: true,
      since: ts - 3600,
      fob: WithMeFob('K', ts: ts, vals: {'temperature': 17.6, 'humidity': 52, 'pressure': 1016}, iaq: 170),
    );
    d = run({...all, 'K': tag(22, 40, ago: 4000)}, withMe: away);
    final me = d['me'] as Map;
    expect([me['v'], me['v2'], me['p'], me['sub'], me['sc'], me['lvl'], me['away'], me['ts']],
        ['17.6°', '52%', '1016 гПа', 'Повітря погане', RoomsWidgetSync.bad, 2, true, ts * 1000]);
    // брелока немає — і «Зі мною» немає
    expect(run(all, tags: metas.take(3).toList()).containsKey('me'), isFalse);
    expect(decodeWidgetLaunch(Uri.parse('airstation://withme'))?.page, 'withme');
  });

  test('після фонової перевірки — лише «Зі мною»; удома свіжіший запис від станції лишається', () {
    final first = jsonDecode(jsonEncode(run(all))) as Map<String, dynamic>;
    final ts = s.round();
    final fobAt = WithMeFob('K', ts: ts - 600, vals: {'temperature': 18.0, 'humidity': 50});
    // удома: станція чула брелок 5 с тому, телефон — 10 хв тому: лишається станція
    expect(RoomsWidgetSync.withMeOnly(first, WithMeState(fob: fobAt), now), isNull);
    // не вдома — телефон, першим; решта даних — як була
    final out = RoomsWidgetSync.withMeOnly(first, WithMeState(away: true, fob: fobAt), now)!;
    expect([out['me']['v'], out['me']['away']], ['18.0°', true]);
    expect([out['rooms'], out['title'], out['upd']], [first['rooms'], first['title'], first['upd']]);
    // повернулись: «Зі мною» більше не першим, числа — найсвіжіші
    final back = RoomsWidgetSync.withMeOnly(out, WithMeState(fob: fobAt), now)!;
    expect([back['me']['v'], back['me']['away']], ['18.0°', false]);
    expect(RoomsWidgetSync.withMeOnly(first, const WithMeState(), now), isNull);
  });

  test('віджет каже те саме, що Головна: якість повітря з газу мітки, сухо', () {
    Map<String, Map> bed(num iaq, [num cal = 100]) =>
        {...all, 'B': tag(21.9, 34, more: {'iaq': iaq, 'iaq_cal': cal}), 'W': tag(23, 25)};
    final d = run(bed(84));
    expect([row(d, 'спальня')['sub'], row(d, 'спальня')['sc'], row(d, 'спальня')['si'], row(d, 'спальня')['lvl']],
        ['повітря помірне', RoomsWidgetSync.warn, 'leaf', 1]);
    expect([row(d, 'ванна')['sub'], row(d, 'ванна')['si']], ['сухо', 'dry']);
    expect(row(run(bed(210)), 'спальня')['sub'], 'повітря погане');
    // датчик ще калібрується — не судимо
    expect(row(run(bed(210, 40)), 'спальня')['sub'], 'комфорт');
    for (final r in Rooms.fromState(null, TagStore.viewsFrom(bed(84), {}, metas, stateTs: s, now: now))) {
      if (r.carry || r.outdoor) continue;
      expect(row(d, r.name.toLowerCase())['sub'], roomState(r).text.split(' — ').first);
    }
  });

  test('батарея сідає: скільки лишилось, а висновок про кімнату лишається', () {
    Map bath(int days, {num pct = 3}) => {
      ...tag(23.4, 45, more: {'battery': pct}),
      'batt': {'t': 4, 'cap': 1200, 'used': 1160000, 'ua': 500, 'days': days},
    };
    Map r(Map b) => row(run({...all, 'W': b}), 'ванна');
    expect([r(bath(3))['low'], r(bath(3))['bat'], r(bath(3))['sub']], [true, '3 дні', 'комфорт']);
    expect([for (final d in [0, 1, 5, 11, 21, 22]) r(bath(d))['bat']],
        ['до доби', '1 день', '5 днів', '11 днів', '21 день', '22 дні']);
    expect(r(bath(400))['bat'], '3%'); // прогноз не схожий на порожню батарею
    expect(r(tag(23, 45, more: {'battery': 3}))['bat'], '3%'); // прогнозу немає
    expect(r(bath(3, pct: 80)).containsKey('low'), isFalse);
  });

  test('погода біля «Надворі»', () {
    Forecast fc(int code, DateTime at) => Forecast(
      codes: [(at, code)],
      winds: [(at, 20.0)],
      sunrise: DateTime(2026, 12, 24, 8, 12),
      sunset: DateTime(2026, 12, 24, 16, 5),
      at: at,
    );
    String wx(int c, [DateTime? t]) => RoomsWidgetSync.weather(fc(c, t ?? now), t ?? now);
    expect([for (final c in [0, 2, 3, 48, 61, 80, 73, 86, 95]) wx(c)],
        ['sun', 'part', 'cloud', 'fog', 'rain', 'rain', 'snow', 'snow', 'storm']);
    expect(wx(0, DateTime(2026, 12, 24, 20)), 'moon');
    expect(RoomsWidgetSync.weather(fc(0, now.subtract(const Duration(hours: 5))), now), ''); // давній прогноз
    final d = run(all, forecast: fc(73, now));
    expect(row(d, 'надворі')['wx'], 'snow');
    expect(row(d, 'спальня').containsKey('wx'), isFalse);
  });
}
