import 'dart:async';

import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/services/tags_widget.dart';
import 'package:airstation_app/services/widget_prefs.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/transport/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Станція 7.01 без заліза: віддає заданий стан і запам'ятовує ext_meta.
class _Fake implements Transport {
  _Fake(this.st);
  final Map<String, dynamic> st;
  final sent = <Map<String, dynamic>>[];
  final _msgs = StreamController<Map<String, dynamic>>.broadcast();

  @override
  String get label => 'fake';
  @override
  Stream<Map<String, dynamic>> get messages => _msgs.stream;
  @override
  Stream<bool> get alive => const Stream.empty();
  @override
  Future<void> open() async {}
  @override
  Future<void> close() async {}
  @override
  Future<void> send(Map<String, dynamic> m) async {
    final a = (m['args'] as Map?)?.cast<String, dynamic>() ?? {};
    if (m['op'] == 'ext_meta') sent.add(a);
    final data = switch (m['op']) {
      'hello' => {'proto': 1, 'auth_required': false},
      'state' => st,
      'screens' => {'list': <String>[], 'all': <Map>[]},
      'ext_meta' => {'mac': a['mac'], 'room': a['room'], 'kind': a['kind']},
      _ => <String, dynamic>{},
    };
    scheduleMicrotask(() => _msgs.add({'id': m['id'], 'ok': true, 'data': data}));
  }
}

Future<void> _reset(List<TagMeta> l, {Map<String, Object> prefs = const {}}) async {
  SharedPreferences.setMockInitialValues(prefs);
  await TagStore.load();
  await TagStore.setAll(l);
  await TagStore.setGroupOrder([]);
  TagStore.heard.value = {};
}

Future<void> _settle() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

TagView _v({
  String kind = '',
  int? stationAge,
  double? stationPeriod,
  String? stationLink,
  int? phoneAge,
  bool station = true,
}) {
  final fromStation = station && (phoneAge == null || (stationAge != null && stationAge <= phoneAge));
  return TagView(
    TagMeta('AA:BB', kind: kind),
    age: fromStation ? stationAge : phoneAge,
    station: station,
    fromStation: fromStation,
    stationAge: stationAge,
    stationPeriod: stationPeriod,
    stationLink: stationLink,
    phoneAge: phoneAge,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('зв\'язок: 3 пропущені пакети — пропуски, 10 — немає зв\'язку; висновок станції головніший', () {
    // пакет раз на секунду: станції — щонайменше 15 / 60 с
    expect(_v(stationAge: 5, stationPeriod: 1).link, 'ok');
    expect(_v(stationAge: 20, stationPeriod: 1).link, 'gaps');
    expect(_v(stationAge: 61, stationPeriod: 1).link, 'lost');
    // раз на 10 с: 30 / 100 с
    expect(_v(stationAge: 50, stationPeriod: 10).link, 'gaps');
    expect(_v(stationAge: 101, stationPeriod: 10).link, 'lost');
    // станція сама рахує пропуски (час, коли не слухала ефір, не рахується)
    expect(_v(stationAge: 1, stationLink: 'gaps').link, 'gaps');
    expect(_v(stationAge: 30, stationPeriod: 1, stationLink: 'ok').link, 'ok');
    expect(_v(stationLink: 'none').link, 'lost');
    // телефон слухає уривками — запас 90 / 300 с
    expect(_v(station: false, phoneAge: 60).link, 'ok');
    expect(_v(station: false, phoneAge: 100).link, 'gaps');
    expect(_v(station: false, phoneAge: 301).link, 'lost');
    expect(TagView.limitsFor(2, station: true), (15, 60));
    expect(TagView.limitsFor(null, station: false), (90, 300));
  });

  test('текст: пропуски, немає зв\'язку, брелок «не поруч», станція не чує — телефон чує', () {
    expect(_v(stationAge: 20, stationPeriod: 1).linkText, 'пропуски · 20 с тому');
    expect(_v(stationAge: 300, stationPeriod: 1).linkText, 'немає зв\'язку 5 хв');
    final carry = _v(kind: 'carry', stationAge: 7200, stationPeriod: 1);
    expect(carry.link, 'lost');
    expect(carry.linkText, 'не поруч · 2 год');
    expect(carry.linkAdvice, contains('це нормально'));
    // станція загубила, телефон поруч чує — дані з телефона, але видно, де пропала
    final away = _v(stationAge: 900, stationPeriod: 1, phoneAge: 3);
    expect(away.fromStation, isFalse);
    expect(away.link, 'ok');
    expect(away.stationLost, isTrue);
    expect(away.linkText, 'станція не чує');
    expect(away.stationState, 'lost');
    expect(away.phoneState, 'ok');
    expect(TagView.stateLine('gaps', 12, carry: false, miss: 4), 'пропуски: 4 пак. · щойно');
    expect(TagView.stateLine('lost', null, carry: false), 'ще не чула');
    expect(durText(45), '45 с');
    expect(durText(3 * 86400 + 5), '3 дн');
  });

  test('призначення: зі станції, з групи «Надворі» / «З собою», мітка «Надворі» станції', () {
    expect(TagView(TagMeta('A')).kind, 'room');
    expect(TagView(TagMeta('A', group: kOutdoorGroup)).kind, 'outdoor');
    expect(TagView(TagMeta('A', group: kCarryGroup)).kind, 'carry');
    expect(TagView(TagMeta('A'), outdoor: true).kind, 'outdoor');
    expect(TagView(TagMeta('A', group: kOutdoorGroup, kind: 'room')).kind, 'room');
    final j = TagMeta.fromJson(TagMeta('a', kind: 'carry').toJson());
    expect(j.kind, 'carry');
    expect(TagMeta('A').toJson().containsKey('kind'), isFalse);
    expect(kindAfterMove(kCarryGroup, ''), 'carry');
    expect(kindAfterMove('Спальня', 'carry'), 'room');
    expect(kindAfterMove('Балкон', 'outdoor'), 'outdoor');
  });

  test('viewsFrom: «last» станції; стан станції давній — її «ok» не рахується', () {
    final now = DateTime(2026, 12, 18, 12);
    final s = now.millisecondsSinceEpoch / 1000;
    final ext = {
      'A': {'mac': 'A', 'last': s - 30, 'age': 1, 'pkt_s': 2, 'link': 'ok', 'miss': 0},
    };
    final fresh = TagStore.viewsFrom(ext, {}, [TagMeta('A')], stateTs: s, now: now).single;
    expect(fresh.age, 30);
    expect(fresh.link, 'ok'); // станція щойно сказала «на зв'язку»
    final old = TagStore.viewsFrom(ext, {}, [TagMeta('A')], stateTs: s - 200, now: now).single;
    expect(old.stationLink, isNull);
    expect(old.link, 'gaps'); // 30 с при пакеті раз на 2 с
    // без last: вік у стані + скільки стан пролежав
    final noLast = TagStore.viewsFrom(
      {
        'A': {'mac': 'A', 'age': 10},
      },
      {},
      [TagMeta('A')],
      stateTs: s - 100,
      now: now,
    ).single;
    expect(noLast.age, 110);
    final p = SensorSeen('A')..seen = now.subtract(const Duration(seconds: 4));
    final both = TagStore.viewsFrom(ext, {'A': p}, [TagMeta('A')], stateTs: s, now: now).single;
    expect([both.fromStation, both.phoneAge, both.stationAge], [false, 4, 30]);
  });

  test('syncFromExt: станція 7.01 головна, стара — кімнати лише на телефоні; брелок без кімнати — «З собою»', () async {
    await _reset([TagMeta('A', group: 'Кухня')]);
    // стара станція (без kind): своє не чіпає
    await TagStore.syncFromExt([
      {'mac': 'A', 'outdoor': false},
    ]);
    expect(TagStore.byMac('A')!.group, 'Кухня');
    // 7.01: нова мітка-брелок і явно вибрана кімната для A
    await TagStore.syncFromExt([
      {'mac': 'A', 'kind': 'room', 'room': 'Спальня'},
      {'mac': 'B', 'kind': 'carry', 'room': ''},
      {'mac': 'C', 'kind': 'outdoor', 'room': 'Надворі', 'outdoor': true},
    ]);
    expect([TagStore.byMac('A')!.group, TagStore.byMac('A')!.kind], ['Спальня', 'room']);
    expect([TagStore.byMac('B')!.group, TagStore.byMac('B')!.kind], [kCarryGroup, 'carry']);
    expect([TagStore.byMac('C')!.group, TagStore.byMac('C')!.kind], [kOutdoorGroup, 'outdoor']);
    // далі станція — головна: інший телефон прибрав кімнату
    await TagStore.syncFromExt([
      {'mac': 'A', 'kind': 'room', 'room': ''},
    ]);
    expect(TagStore.byMac('A')!.group, '');
    expect((await SharedPreferences.getInstance()).getStringList('tags_synced'), containsAll(['A', 'B', 'C']));
  });

  test('перший раз зі станцією 7.01: вибране на телефоні переїжджає на неї; далі зміни — через ext_meta', () async {
    await _reset([
      TagMeta('A', group: 'Спальня'),
      TagMeta('B', group: 'Кухня'),
      TagMeta('K', group: kCarryGroup, kind: 'carry'),
    ]);
    final fake = _Fake({
      'ts': DateTime.now().millisecondsSinceEpoch / 1000,
      'ext': [
        {'mac': 'A', 'kind': 'room', 'room': ''}, // типове — ще не вибирали на станції
        {'mac': 'B', 'kind': 'room', 'room': 'Кабінет'}, // вибрали на станції — вона головна
        {'mac': 'K', 'kind': 'room', 'room': ''},
      ],
    });
    final st = Station();
    TagStore.attach(st);
    await st.connect(fake);
    await _settle();
    expect(
      fake.sent,
      containsAll([
        {'mac': 'A', 'room': 'Спальня', 'kind': 'room'},
        {'mac': 'K', 'room': '', 'kind': 'carry'},
      ]),
    );
    expect(fake.sent.any((a) => a['mac'] == 'B'), isFalse);
    expect(TagStore.byMac('A')!.group, 'Спальня');
    expect(TagStore.byMac('B')!.group, 'Кабінет');
    // зміна кімнати — на станцію; назва лишається на телефоні
    fake.sent.clear();
    await TagStore.update(TagStore.byMac('B')!.copy()..group = 'Вітальня');
    await TagStore.update(TagStore.byMac('B')!.copy()..name = 'Термометр');
    await _settle();
    expect(fake.sent, [
      {'mac': 'B', 'room': 'Вітальня', 'kind': 'room'},
    ]);
    await st.disconnect();
  });

  test('змінили кімнату без зв\'язку зі станцією — своє лишається і доходить, щойно станція підключиться', () async {
    await _reset(
      [TagMeta('A', group: 'Кухня', kind: 'room')],
      prefs: {
        'tags_synced': <String>['A'],
      },
    );
    final state = {
      'ts': DateTime.now().millisecondsSinceEpoch / 1000,
      'ext': [
        {'mac': 'A', 'kind': 'room', 'room': 'Кухня'},
      ],
    };
    final st = Station()..state = state; // архів: станція не на зв'язку
    TagStore.attach(st);
    await _settle();
    await TagStore.update(TagStore.byMac('A')!.copy()..group = 'Спальня');
    expect((await SharedPreferences.getInstance()).getStringList('tags_dirty'), ['A']);
    // станція ще каже «Кухня» — але своє головніше, доки не дійде
    await TagStore.syncFromStation(st);
    expect(TagStore.byMac('A')!.group, 'Спальня');
    final fake = _Fake(state);
    await st.connect(fake);
    await _settle();
    expect(fake.sent, [
      {'mac': 'A', 'room': 'Спальня', 'kind': 'room'},
    ]);
    expect((await SharedPreferences.getInstance()).getStringList('tags_dirty'), isEmpty);
    await st.disconnect();
  });

  test('перенести в «Надворі» / «З собою» міняє тип; перейменувати «Надворі» — лишаються надворі', () async {
    await _reset([TagMeta('A', group: 'Спальня'), TagMeta('B', group: kOutdoorGroup), TagMeta('C', group: 'Кухня')]);
    await TagStore.moveToGroup('A', kCarryGroup);
    expect(TagStore.byMac('A')!.kind, 'carry');
    await TagStore.moveToGroup('A', 'Кухня');
    expect(TagStore.byMac('A')!.kind, 'room');
    await TagStore.moveTo('C', 'B');
    expect([TagStore.byMac('C')!.group, TagStore.byMac('C')!.kind], [kOutdoorGroup, 'outdoor']);
    await TagStore.renameGroup(kOutdoorGroup, 'Двір');
    expect([TagStore.byMac('B')!.group, TagStore.byMac('B')!.kind], ['Двір', 'outdoor']);
    await TagStore.removeGroup('Двір');
    expect([TagStore.byMac('B')!.group, TagStore.byMac('B')!.kind], ['', 'outdoor']);
  });

  test('демо: брелок, пропуски й немає зв\'язку; кімната пишеться на демо-станцію', () async {
    await _reset([]);
    final st = Station();
    TagStore.attach(st);
    await st.connect(DemoTransport());
    for (var i = 0; i < 40 && TagStore.tags.value.length < 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final v = {for (final x in TagStore.views(st)) x.title: x};
    expect(v['Брелок']!.carry, isTrue);
    expect(v['Брелок']!.group, kCarryGroup);
    expect(v['Брелок']!.linkText, startsWith('не поруч'));
    expect(v['Спальня']!.link, 'gaps');
    expect(v['Дитяча']!.link, 'lost');
    expect(v['Надворі']!.link, 'ok');
    await TagStore.update(TagStore.byMac('D4:8A:FC:12:7C:22')!.copy()..group = 'Кабінет');
    await _settle();
    final ext = (await st.request('state'))['ext'] as List;
    expect(ext.firstWhere((e) => e['mac'] == 'D4:8A:FC:12:7C:22')['room'], 'Кабінет');
    await st.disconnect();
  });

  test('віджет «Мітки»: рядки, пороги для Kotlin, останні відомі значення, тап', () {
    final now = DateTime(2026, 12, 18, 12);
    final s = now.millisecondsSinceEpoch / 1000;
    final views = TagStore.viewsFrom(
      {
        'A': {
          'mac': 'A',
          'last': s - 20,
          'pkt_s': 1,
          'link': 'gaps',
          'vals': {'temperature': 21.5, 'humidity': 40},
        },
      },
      {},
      [
        TagMeta('A', name: 'Спальня', group: 'Спальня'),
        TagMeta('B', name: 'Брелок', group: kCarryGroup, kind: 'carry'),
        TagMeta('H', name: 'Схована', hidden: true),
      ],
      stateTs: s,
      now: now,
    );
    final hourAgo = '${now.millisecondsSinceEpoch - 3600000}';
    final out = TagsWidgetSync.compose(
      views,
      now: now,
      cache: {
        'B': {'val': '24.1°', 'ts': hourAgo, 'gap': '90', 'lost': '300'},
      },
    );
    expect([out['t_n'], out['t_total']], ['2', '2']);
    expect([out['t_name_0'], out['t_room_0'], out['t_val_0'], out['t_val2_0']], ['Спальня', 'Спальня', '21.5°', '40%']);
    expect([out['t_link_0'], out['t_gap_0'], out['t_lost_0'], out['t_src_0']], ['gaps', '15', '60', 'station']);
    expect(out['t_ts_0'], '${now.millisecondsSinceEpoch - 20000}');
    // брелок зараз ніхто не чує — останні відомі значення й час
    expect(
      [out['t_room_1'], out['t_carry_1'], out['t_val_1'], out['t_ts_1']],
      ['Брелок, з собою', '1', '24.1°', hourAgo],
    );
    expect(out['t_mac_2'], '');
    final c = TagsWidgetSync.updateCache({}, out);
    expect(c.keys, containsAll(['A', 'B']));
    expect((c['A'] as Map)['val'], '21.5°');
    expect(decodeWidgetLaunch(Uri.parse('airstation://tag?i=2')), (page: 'tag', index: 2));
    expect(decodeWidgetLaunch(Uri.parse('airstation://tags')), (page: 'tags', index: 0));
  });
}
