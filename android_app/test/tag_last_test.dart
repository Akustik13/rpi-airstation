import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/tag_last.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const mac = 'AA:BB:CC:DD:0E:01';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TagLast.reset();
    TagLast.fake = null;
    TagStore.heard.value = {};
  });

  // станція після перезапуску: мітку прив'язано, час останнього пакета пам'ятає (3 год), значень — ні
  Map<String, Map> extNoVals() => {
    mac: {'mac': mac, 'age': 3 * 3600, 'link': 'lost', 'outdoor': true, 'vals': <String, dynamic>{}},
  };

  test('без значень зараз — останні відомі, з їхнім віком і пригашені', () {
    final now = DateTime.now();
    final meta = TagMeta(mac)
      ..group = 'Надворі'
      ..kind = 'outdoor';
    var v = TagStore.viewsFrom(extNoVals(), {}, [meta], stateLag: 2, now: now).single;
    expect(v.values, isEmpty);

    // телефон бачив її дві години тому
    TagLast.remember([
      TagView(meta, vals: {'temperature': -3.5, 'humidity': 88, 'sensor': 'BME280'}, age: 2 * 3600),
    ], now: now);
    v = TagStore.viewsFrom(extNoVals(), {}, [meta], stateLag: 2, now: now).single;
    expect(v.values, {'temperature': -3.5, 'humidity': 88});
    expect(v.age, closeTo(2 * 3600, 2));
    expect(v.stale, isTrue);

    // давніший знімок не затирає новіший; той самий (картка показує збережене) — теж
    TagLast.remember([TagView(meta, vals: {'temperature': 5}, age: 5 * 3600)], now: now);
    TagLast.remember([v], now: now);
    expect(TagLast.of(mac)!.vals['temperature'], -3.5);
  });

  test('після заміни датчика старі значення з пам\'яті не повертаються', () {
    final now = DateTime.now();
    final meta = TagMeta(mac);
    TagLast.remember([TagView(meta, vals: {'temperature': 21.0, 'humidity': 40, 'gas_resistance': 90000}, age: 600)], now: now);
    // телефон щойно чув самоопис: тепер BMP280 — лише температура й тиск
    final h = SensorSeen(mac)
      ..seen = now.subtract(const Duration(minutes: 20))
      ..descAt = now.subtract(const Duration(minutes: 1));
    h.vals['params'] = ['temperature', 'pressure'];
    h.vals['sensor'] = 'BMP280';
    final v = TagStore.viewsFrom(extNoVals(), {mac: h}, [meta], stateLag: 2, now: now).single;
    expect(v.values.keys, ['temperature']);
  });

  test('нічого не відомо — останні точки історії з сервера', () async {
    final meta = TagMeta(mac)..show = ['temperature'];
    final asked = <String>[];
    final t = DateTime.now().subtract(const Duration(hours: 5)).millisecondsSinceEpoch / 1000;
    TagLast.fake = (v, key, hours) async {
      asked.add('$key/$hours');
      return switch (key) {
        'temperature' => [
          [t - 3600, -1.0],
          [t, -2.0],
        ],
        'humidity' => hours == 48 ? <List<double>>[] : [[t - 7200, 90.0]],
        _ => <List<double>>[],
      };
    };
    final v = TagView(meta);
    TagLast.want(v, params: ['temperature', 'humidity']);
    TagLast.want(v); // удруге за 10 хв не питаємо
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(TagLast.of(mac)!.vals, {'temperature': -2.0, 'humidity': 90.0});
    expect(TagLast.of(mac)!.fromHub, isTrue);
    expect(TagLast.of(mac)!.age, closeTo(5 * 3600, 5));
    expect(TagLast.version.value, 1);
    expect(asked.where((e) => e.startsWith('temperature')).length, 1);
    expect(asked, contains('humidity/720'));
  });

  test('пам\'ять переживає перезапуск додатка', () async {
    TagStore.tags.value = [TagMeta(mac)];
    TagLast.remember([TagView(TagMeta(mac), vals: {'temperature': 4.5}, age: 60)]);
    await TagLast.flush();
    TagLast.reset();
    expect(TagLast.of(mac), isNull);
    await TagLast.load();
    expect(TagLast.of(mac)!.vals, {'temperature': 4.5});
  });

  test('кімната з міткою, яку зараз не чути: останні значення, вік, одразу сторінка мітки', () {
    final now = DateTime.now();
    final meta = TagMeta(mac)
      ..group = 'Надворі'
      ..kind = 'outdoor';
    TagLast.remember([TagView(meta, vals: {'temperature': -3.5, 'humidity': 88}, age: 7200)], now: now);
    final views = TagStore.viewsFrom(extNoVals(), {}, [meta], stateLag: 2, now: now);
    final st = Station()..state = {'room': 'Вітальня', 'sensors': {'co2': 700}};
    final out = Rooms.build([st], tags: views).firstWhere((r) => r.outdoor);
    expect(out.best['temperature']!.$1, -3.5);
    expect(out.anyFresh, isFalse);
    expect(out.lastAge, closeTo(7200, 3));
    expect(out.onlyTag?.mac, mac);
  });

  test('готові кімнати: без тих, що вже є; станції — без «Надворі»', () {
    expect(Rooms.freePresets(['вітальня', 'Кухня']).take(3), ['Спальня', 'Дитяча', 'Кабінет']);
    expect(Rooms.freePresets([], indoorOnly: true), isNot(contains('Надворі')));
    expect(Rooms.presets, containsAll(['Коридор', 'Ванна', 'Балкон', 'Надворі']));
  });
}
