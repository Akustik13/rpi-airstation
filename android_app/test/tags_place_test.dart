import 'dart:async';

import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/nav_menu.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/services/tags_widget.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Станція 7.01 без заліза: віддає заданий стан; ext_meta — запам'ятовує або відповідає помилкою [metaErr].
class _Fake implements Transport {
  _Fake(this.st, {this.metaErr});
  final Map<String, dynamic> st;
  String? metaErr;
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
    if (m['op'] == 'ext_meta') {
      sent.add(a);
      if (metaErr != null) {
        scheduleMicrotask(() => _msgs.add({'id': m['id'], 'ok': false, 'err': metaErr}));
        return;
      }
    }
    final data = switch (m['op']) {
      'hello' => {'proto': 1, 'auth_required': false},
      'state' => st,
      'screens' => {'list': <String>[], 'all': <Map>[]},
      'ext_meta' => {'mac': a['mac'], 'room': a['room'], 'kind': a['kind'], 'ext_mac': ''},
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

Map<String, dynamic> _state(List<Map<String, dynamic>> ext) => {
  'ts': DateTime.now().millisecondsSinceEpoch / 1000,
  'ext': ext,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('«Де ця мітка?» для не прив\'язаної мітки — зберігається на телефоні, без «чекає»', () async {
    await _reset([TagMeta('P')]);
    final fake = _Fake(
      _state([
        {'mac': 'A', 'kind': 'room', 'room': 'Кухня'},
      ]),
    );
    final st = Station();
    TagStore.attach(st);
    await st.connect(fake);
    await _settle();
    final r = await TagStore.setPlace(st, 'P', group: 'Дитяча', kind: 'room');
    expect(r.outcome, PlaceOutcome.notBound);
    expect(r.text('Дитяча'), contains('Збережено на телефоні'));
    expect(TagStore.byMac('P')!.group, 'Дитяча');
    expect(TagStore.isPending('P'), isFalse);
    expect(fake.sent, isEmpty);
    // мітки ще немає в списку (знайшов телефон) — з'являється з вибраним місцем
    await TagStore.setPlace(st, 'N', group: 'Ванна', kind: 'room');
    expect(TagStore.byMac('N')!.group, 'Ванна');
    await st.disconnect();
  });

  test(
    'прив\'язана, станція на зв\'язку — станція прийняла, видно одразу; давній стан станції місце не повертає',
    () async {
      await _reset(
        [TagMeta('A', group: 'Кухня', kind: 'room')],
        prefs: {
          'tags_synced': <String>['A'],
        },
      );
      final fake = _Fake(
        _state([
          {'mac': 'A', 'kind': 'room', 'room': 'Кухня'},
        ]),
      );
      final st = Station();
      TagStore.attach(st);
      await st.connect(fake);
      await _settle();
      final r = await TagStore.setPlace(st, 'A', group: 'Дитяча', kind: 'room');
      expect(r.outcome, PlaceOutcome.station);
      expect(r.text('Дитяча'), 'Збережено: Дитяча — на станції й на телефоні');
      expect(fake.sent.last, {'mac': 'A', 'room': 'Дитяча', 'kind': 'room'});
      expect(TagStore.isPending('A'), isFalse);
      expect(TagStore.stationExt(st)['A']!['room'], 'Дитяча'); // стан станції оновлено одразу
      // стан, зібраний станцією ще до зміни, — не повертає «Кухню»
      await TagStore.syncFromExt([
        {'mac': 'A', 'kind': 'room', 'room': 'Кухня'},
      ], station: st);
      expect(TagStore.byMac('A')!.group, 'Дитяча');
      await st.disconnect();
    },
  );

  test('станція відповіла not_bound — збережено на телефоні, позначено «чекає», без сирого коду', () async {
    await _reset(
      [TagMeta('A', group: 'Кухня', kind: 'room')],
      prefs: {
        'tags_synced': <String>['A'],
      },
    );
    final fake = _Fake(
      _state([
        {'mac': 'A', 'kind': 'room', 'room': 'Кухня'},
      ]),
      metaErr: 'not_bound',
    );
    final st = Station();
    TagStore.attach(st);
    await st.connect(fake);
    await _settle();
    final r = await TagStore.setPlace(st, 'A', group: 'Дитяча', kind: 'room');
    expect(r.outcome, PlaceOutcome.queued);
    expect(r.why, 'not_bound');
    expect(r.text('Дитяча'), isNot(contains('not_bound')));
    expect(TagStore.byMac('A')!.group, 'Дитяча');
    expect(TagStore.isPending('A'), isTrue);
    expect(TagStore.pendingText('A'), 'чекає прив\'язки до станції');
    expect(st.error, isNull); // фонові спроби не показують помилку на всю Головну
    // станція знову приймає — «Надіслати» доводить до кінця
    fake.metaErr = null;
    expect(await TagStore.retryPending(st, only: 'A'), isNull);
    expect(TagStore.isPending('A'), isFalse);
    await st.disconnect();
  });

  test('станції немає на зв\'язку — зміна чекає і доходить, щойно станція підключиться', () async {
    await _reset(
      [TagMeta('A', group: 'Кухня', kind: 'room')],
      prefs: {
        'tags_synced': <String>['A'],
      },
    );
    final state = _state([
      {'mac': 'A', 'kind': 'room', 'room': 'Кухня'},
    ]);
    final st = Station()..state = state; // архівні дані, станція не на зв'язку
    TagStore.attach(st);
    await _settle();
    final r = await TagStore.setPlace(st, 'A', group: 'Спальня', kind: 'room');
    expect(r.outcome, PlaceOutcome.queued);
    expect(r.text('Спальня'), contains('передам'));
    expect(TagStore.isPending('A'), isTrue);
    expect(TagStore.pendingText('A'), 'чекає на станцію');
    final fake = _Fake(state);
    await st.connect(fake);
    await _settle();
    expect(fake.sent, [
      {'mac': 'A', 'room': 'Спальня', 'kind': 'room'},
    ]);
    expect(TagStore.isPending('A'), isFalse);
    await st.disconnect();
  });

  test('поки зміна чекала, на станції вибрали інше — головна станція, «чекає» знімається', () async {
    await _reset(
      [TagMeta('A', group: 'Кухня', kind: 'room')],
      prefs: {
        'tags_synced': <String>['A'],
      },
    );
    final st = Station()
      ..state = _state([
        {'mac': 'A', 'kind': 'room', 'room': 'Кухня'},
      ]);
    TagStore.attach(st);
    await _settle();
    await TagStore.setPlace(st, 'A', group: 'Спальня', kind: 'room');
    expect(TagStore.isPending('A'), isTrue);
    // на сайті чи екрані станції тим часом вибрали «Вітальню»
    await TagStore.syncFromExt([
      {'mac': 'A', 'kind': 'room', 'room': 'Вітальня'},
    ], station: st);
    expect(TagStore.byMac('A')!.group, 'Вітальня');
    expect(TagStore.isPending('A'), isFalse);
  });

  test('хто чує: станція, телефон, обоє, ніхто; брелок — «не поруч»', () {
    TagView v({int? sa, int? pa, bool station = true, String kind = ''}) {
      final fromStation = station && (pa == null || (sa != null && sa <= pa));
      return TagView(
        TagMeta('AA:BB', kind: kind),
        age: fromStation ? sa : pa,
        station: station,
        fromStation: fromStation,
        stationAge: station ? sa : null,
        stationPeriod: 2,
        phoneAge: pa,
        phonePeriod: 2,
      );
    }

    expect(v(sa: 3).whoText, 'станція · щойно');
    expect(v(sa: 3, pa: 5).whoText, 'станція і телефон · щойно');
    expect(v(sa: 4000, pa: 5).whoText, 'лише телефон · щойно');
    expect(v(pa: 5, station: false).whoText, 'телефон · щойно');
    expect(v(sa: 2400).whoText, 'ніхто не чує · 40 хв');
    expect(v(sa: 7200, kind: 'carry').whoText, 'не поруч · 2 год');
    expect(v(station: false).whoText, 'ще не чути');
    expect(v(sa: 3).stationHears, isTrue);
    expect(v(sa: 3).phoneHears, isFalse);
  });

  test('Головна: телефон слухає, коли станція якоїсь мітки не чує або її немає на зв\'язку', () async {
    await _reset([TagMeta('A'), TagMeta('B')]);
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    Future<Station> live(List<Map<String, dynamic>> ext) async {
      final st = Station();
      await st.connect(_Fake(_state(ext)));
      await _settle();
      return st;
    }

    expect(TagStore.phoneNeeded(Station()), isTrue); // станції немає — чує лише телефон
    final ok = await live([
      {'mac': 'A', 'last': now - 2, 'pkt_s': 2, 'link': 'ok'},
      {'mac': 'B', 'last': now - 2, 'pkt_s': 2, 'link': 'ok'},
    ]);
    expect(TagStore.phoneNeeded(ok), isFalse); // станція чує обидві — батарею телефона бережемо
    final lost = await live([
      {'mac': 'A', 'last': now - 2, 'pkt_s': 2, 'link': 'ok'},
      {'mac': 'B', 'last': now - 900, 'pkt_s': 2, 'link': 'lost'},
    ]);
    expect(TagStore.phoneNeeded(lost), isTrue); // прив'язана, але станція її загубила
    final half = await live([
      {'mac': 'A', 'last': now - 2, 'pkt_s': 2, 'link': 'ok'},
    ]);
    expect(TagStore.phoneNeeded(half), isTrue); // B до станції не прив'язана
    for (final s in [ok, lost, half]) {
      await s.disconnect();
    }
  });

  test('свіжість стану — за часом отримання, вік — з відліку станції (годинники можуть розходитись)', () {
    final now = DateTime(2026, 12, 18, 23, 28);
    final nowS = now.millisecondsSinceEpoch / 1000;
    // годинник станції відстає на 9 хв, state.ts — час останнього виміру (2 хв тому за станцією)
    final ext = {
      'A': {'mac': 'A', 'age': 4, 'last': nowS - 540 - 4, 'pkt_s': 10, 'link': 'ok', 'rssi': -85},
    };
    List<TagView> at(int? rx) =>
        TagStore.viewsFrom(ext, {}, [TagMeta('A')], stateTs: nowS - 540 - 120, stateLag: rx, now: now);
    final v = at(20).single; // стан прийшов 20 с тому
    expect([v.stationAge, v.stationState, v.stationHears, v.whoText], [24, 'ok', true, 'станція · щойно']);
    expect(v.hearRssi, -85);
    // стан давно не приходить (станція офлайн) — висновку станції вже не віримо, рахуємо за віком
    final old = at(400).single;
    expect([old.stationAge, old.stationState], [404, 'lost']);
    // без часу отримання (архів, віджет у фоні) — як раніше, за state.ts і last
    expect(at(null).single.stationAge, 544);
  });

  test('мітку поставили в кімнату — вона в кімнаті, хоч станція показує її карткою «Надворі»', () {
    TagView v(String group, {String kind = ''}) => TagView(TagMeta('A', group: group, kind: kind), outdoor: true);
    expect(v('Дитяча').kind, 'room');
    expect(v('Дитяча').place, 'Дитяча');
    expect(v('').kind, 'outdoor');
    expect(v('Надворі').kind, 'outdoor');
    expect(v('З собою').kind, 'carry');
    expect(v('Дитяча', kind: 'outdoor').kind, 'outdoor'); // вибрано явно
  });

  test('телефон щойно почав шукати — «телефон шукає…», а не «ніхто не чує»', () {
    TagView v({int? sa, int? listen}) => TagView(
      TagMeta('A'),
      age: sa,
      station: true,
      fromStation: true,
      stationAge: sa,
      stationPeriod: 10,
      phonePeriod: 10,
      phoneListen: listen,
    );
    expect(v(sa: 2400, listen: 5).whoText, 'телефон шукає…');
    expect(v(sa: 2400, listen: 5).phoneSearching, isTrue);
    expect(v(sa: 2400, listen: 40).whoText, 'ніхто не чує · 40 хв'); // три пакети по 10 с уже минули
    expect(v(sa: 2400).whoText, 'ніхто не чує · 40 хв'); // телефон не слухає
    expect(v(sa: 3, listen: 5).phoneSearching, isFalse); // станція чує
    expect(v(sa: 3, listen: 5).hearRssi, isNull); // сигналу станції в цьому записі немає
  });

  test('віджет «Мітки»: хто чує, сигнал того, хто чує, батарея', () {
    final now = DateTime(2026, 12, 18, 21);
    final s = now.millisecondsSinceEpoch / 1000;
    final heard = SensorSeen('B')
      ..rssi = -58
      ..seen = now.subtract(const Duration(seconds: 4));
    heard.vals.addAll({'temperature': 21.0});
    final views = TagStore.viewsFrom(
      {
        'A': {
          'mac': 'A',
          'last': s - 3,
          'pkt_s': 2,
          'link': 'ok',
          'rssi': -67,
          'vals': {'temperature': 22.5, 'battery': 80},
        },
      },
      {'B': heard},
      [TagMeta('A', group: 'Спальня'), TagMeta('B'), TagMeta('C')],
      stateTs: s,
      now: now,
    );
    final out = TagsWidgetSync.compose(views, now: now);
    expect([out['t_who_0'], out['t_sig_0'], out['t_batp_0'], out['t_bound_0']], ['station', '-67', '80', '1']);
    expect([out['t_who_1'], out['t_sig_1'], out['t_batp_1'], out['t_bound_1']], ['phone', '-58', '', '0']);
    expect([out['t_who_2'], out['t_sig_2']], ['', '']);
  });

  test('нижнє меню: Головна є завжди, без повторів, до 5 вкладок; «Як було»', () async {
    SharedPreferences.setMockInitialValues({});
    await NavMenu.set(['astro', 'astro', 'x', 'well', 'tags', 'charts', 'control', 'photo']);
    expect(NavMenu.ids.value, ['home', 'astro', 'well', 'tags', 'charts']);
    await NavMenu.set(['tags', 'home', 'astro']);
    expect(NavMenu.ids.value, ['tags', 'home', 'astro']); // Головну можна переставити, але не прибрати
    expect(NavMenu.custom, isTrue);
    NavMenu.ids.value = NavMenu.defaults;
    await NavMenu.load();
    expect(NavMenu.ids.value, ['tags', 'home', 'astro']);
    await NavMenu.reset();
    expect(NavMenu.custom, isFalse);
  });
}
