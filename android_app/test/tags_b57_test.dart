import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/app_mode.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/settings_home.dart' show tagsCount;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _reset(List<TagMeta> l, {List<String> order = const []}) async {
  SharedPreferences.setMockInitialValues({});
  await TagStore.setAll(l);
  await TagStore.setGroupOrder(order);
  TagStore.heard.value = {};
}

List<String> _macs() => [for (final t in TagStore.tags.value) t.mac];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TagMeta: збереження і читання (MAC великими, порожні поля)', () {
    final t = TagMeta.fromJson({
      'mac': 'aa:bb',
      'name': 'Спальня',
      'group': 'Дім',
      'hidden': true,
      'show': ['co2'],
    });
    expect(t.mac, 'AA:BB');
    final j = TagMeta.fromJson(t.toJson());
    expect(
      [j.name, j.group, j.hidden, j.show],
      [
        'Спальня',
        'Дім',
        true,
        ['co2'],
      ],
    );
    expect(TagMeta.fromJson({'mac': 'X'}).show, isEmpty);
  });

  test('moveTo: вперед стає після цілі, назад — перед, кімната — як у цілі', () async {
    await _reset([
      TagMeta('A', group: 'К1'),
      TagMeta('B', group: 'К1'),
      TagMeta('C', group: 'К2'),
      TagMeta('D', group: 'К2'),
    ]);
    await TagStore.moveTo('A', 'C');
    expect(_macs(), ['B', 'C', 'A', 'D']);
    expect(TagStore.byMac('A')!.group, 'К2');
    await TagStore.moveTo('D', 'B');
    expect(_macs(), ['D', 'B', 'C', 'A']);
    expect(TagStore.byMac('D')!.group, 'К1');
  });

  test('moveToGroup: у кінець кімнати', () async {
    await _reset([TagMeta('A', group: 'К1'), TagMeta('D'), TagMeta('B', group: 'К2'), TagMeta('C', group: 'К1')]);
    await TagStore.moveToGroup('D', 'К1');
    expect(_macs(), ['A', 'B', 'C', 'D']);
    expect(TagStore.byMac('D')!.group, 'К1');
    expect(
      [
        for (final t in TagStore.tags.value)
          if (t.group == 'К1') t.mac,
      ],
      ['A', 'C', 'D'],
    );
  });

  test('groups: свій порядок, нові кімнати далі, «без кімнати» остання', () async {
    await _reset(
      [TagMeta('A'), TagMeta('B', group: 'Кухня'), TagMeta('C', group: 'Спальня')],
      order: ['Спальня', 'Порожня'],
    );
    expect(TagStore.groups(), ['Спальня', 'Кухня', '']);
    expect(TagStore.groups(withEmpty: true), ['Спальня', 'Порожня', 'Кухня', '']);
    await TagStore.moveGroup('Кухня', -1);
    expect(TagStore.groups(), ['Спальня', 'Кухня', '']);
    expect(TagStore.groupOrder.value.indexOf('Кухня') < TagStore.groupOrder.value.indexOf('Порожня'), isTrue);
    await TagStore.renameGroup('Кухня', 'Кухня 2');
    expect(TagStore.byMac('B')!.group, 'Кухня 2');
    await TagStore.removeGroup('Спальня');
    expect(TagStore.byMac('C')!.group, '');
  });

  test('syncFromStation: прив\'язані мітки додаються самі, «Надворі» — у свою кімнату, без дублів', () async {
    await _reset([TagMeta('11:22')]);
    final st = Station()
      ..state = {
        'ext': [
          {'mac': '11:22', 'outdoor': false},
          {'mac': 'aa:01', 'name': 'AirSensor 0001', 'outdoor': true},
          'сміття',
        ],
      };
    await TagStore.syncFromStation(st);
    await TagStore.syncFromStation(st);
    expect(_macs(), ['11:22', 'AA:01']);
    expect(TagStore.byMac('AA:01')!.group, 'Надворі');
    // назву не копіюємо — показуємо ту, що на мітці
    expect(TagStore.byMac('AA:01')!.name, '');
    expect(TagStore.view(st, 'aa:01')!.title, 'AirSensor 0001');
  });

  test('views: свіжіші дані — станції чи телефона; давні й батарея', () async {
    await _reset([TagMeta('S1'), TagMeta('P1', name: 'Теплиця'), TagMeta('X1')]);
    final st = Station()
      ..state = {
        'ext': [
          {
            'mac': 'S1',
            'age': 30,
            'rssi': -70,
            'vals': {
              'temperature': 20.5,
              'humidity': 40,
              'battery': 9,
              'params': ['x'],
            },
          },
          {'mac': 'X1', 'age': 2000, 'vals': {}},
        ],
      };
    final p = SensorSeen('P1')
      ..rssi = -55
      ..seen = DateTime.now().subtract(const Duration(seconds: 5));
    p.vals.addAll({'temperature': 27.0, 'sensor': 'BME280'});
    final s = SensorSeen('S1')..seen = DateTime.now().subtract(const Duration(seconds: 3));
    s.vals.addAll({'temperature': 21.0});
    TagStore.heard.value = {'P1': p, 'S1': s};
    final v = {for (final x in TagStore.views(st)) x.mac: x};
    // телефон чув S1 3 с тому, станція — 30 с: беремо телефон, але мітка лишається «станційною»
    expect(v['S1']!.vals['temperature'], 21.0);
    expect(v['S1']!.station, isTrue);
    expect(v['P1']!.via, 'телефон поруч');
    expect(v['P1']!.values.containsKey('sensor'), isFalse);
    expect(v['P1']!.info['sensor'], 'BME280');
    expect(v['X1']!.stale, isTrue);
    expect(v['P1']!.stale, isFalse);
    TagStore.heard.value = {};
    final w = TagStore.view(st, 'S1')!;
    expect(w.lowBattery, isTrue);
    expect(w.shown, ['temperature', 'humidity']);
    expect(w.values.containsKey('params'), isFalse);
  });

  test('shown: вибране людиною, а як його немає в даних — типове', () {
    final m = TagMeta('A', show: ['co2', 'battery']);
    expect(TagView(m, vals: {'temperature': 1, 'battery': 50}).shown, ['battery']);
    expect(TagView(m, vals: {'temperature': 1, 'humidity': 2}).shown, ['temperature', 'humidity']);
    expect(TagView(TagMeta('A'), vals: {'voltage': 3.0}).shown, ['voltage']);
    expect(TagView(TagMeta('AA:BB:CC:DD:EE:FF')).title, 'Мітка EEFF');
  });

  test('fmtParam / ageText / tagsCount', () {
    expect(fmtParam('temperature', 21.04), '21.0°');
    expect(fmtParam('humidity', 45.6), '46%');
    expect(fmtParam('gas_resistance', 184000), '184 кОм');
    expect(fmtParam('co2', 800), '800 ppm');
    expect(ageText(null), 'ще немає даних');
    expect(ageText(30), 'щойно');
    expect(ageText(600), '10 хв тому');
    expect(
      [tagsCount(1), tagsCount(3), tagsCount(5), tagsCount(11), tagsCount(22)],
      ['1 мітка', '3 мітки', '5 міток', '11 міток', '22 мітки'],
    );
  });

  test('AppMode: сам визначає, що показувати', () async {
    await _reset([]);
    final st = Station();
    AppMode.mode.value = 'auto';
    AppMode.frame.value = true;
    // нічого немає — стартовий екран (не «лише мітки»)
    expect(AppMode.tagsOnly(st), isFalse);
    expect(AppMode.showTags(st), isFalse);
    // є мітки, станції немає — додаток міток
    await TagStore.setAll([TagMeta('A')]);
    expect(AppMode.tagsOnly(st), isTrue);
    expect(AppMode.showFrame(st), isFalse);
    // з'явилась станція — її Головна з мітками і фоторамкою
    st.offline = true;
    st.settings = {'photo_frame': '0'};
    expect(AppMode.tagsOnly(st), isFalse);
    expect(AppMode.showTags(st), isTrue);
    expect(AppMode.showFrame(st), isTrue);
    // стара станція без фоторамки — вкладки «Фото» немає
    st.settings = {'brightness': '80'};
    expect(AppMode.showFrame(st), isFalse);
    // вибрано вручну
    AppMode.mode.value = 'station';
    expect(AppMode.showTags(st), isFalse);
    AppMode.mode.value = 'tags';
    expect(AppMode.tagsOnly(st), isTrue);
    AppMode.mode.value = 'auto';
  });

  test('Демо: свої мітки окремо, справжні не змішуються і не перезаписуються', () async {
    await _reset(
      [TagMeta('AA:BB:CC:DD:EE:01', name: 'Кухня', group: 'Кухня')],
      order: ['Кухня'],
    );
    final st = Station();
    TagStore.attach(st);
    await st.connect(DemoTransport());
    for (var i = 0; i < 20 && TagStore.tags.value.length < 4; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(TagStore.inDemo, isTrue);
    final names = [for (final t in TagStore.tags.value) t.name];
    expect(names, containsAll(['Надворі', 'Спальня', 'Дитяча', 'Теплиця']));
    expect(names, isNot(contains('Кухня')));
    await TagStore.update(TagStore.tags.value.first..name = 'Перейменована в демо');
    final saved = (await SharedPreferences.getInstance()).getString('tags_meta') ?? '';
    expect(saved, contains('Кухня'));
    expect(saved, isNot(contains('Теплиця')));
    expect(saved, isNot(contains('Перейменована')));
    await st.disconnect();
    expect(TagStore.inDemo, isFalse);
    expect([for (final t in TagStore.tags.value) t.name], ['Кухня']);
    expect(TagStore.groupOrder.value, ['Кухня']);
  });
}
