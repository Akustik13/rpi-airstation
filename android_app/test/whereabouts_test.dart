import 'package:airstation_app/services/whereabouts.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/where_map_page.dart';
import 'package:flutter_test/flutter_test.dart';

const fob = 'AA:BB:CC:DD:00:01', bed = 'AA:BB:CC:DD:00:02', room = 'AA:BB:CC:DD:00:03';

/// 12:00 і 02:00 за UTC (tz = 0).
final day = DateTime.utc(2026, 12, 19, 12).millisecondsSinceEpoch ~/ 1000;
final night = DateTime.utc(2026, 12, 19, 2).millisecondsSinceEpoch ~/ 1000;

WhereHeard h(String mac, int r, String k, [String n = '']) => WhereHeard(mac, rssi: r, kind: k, name: n);

void main() {
  group('decide — як на сервері', () {
    test('без перевірок — станція', () => expect(decide(null).src, 'home'));

    test('лише брелок — брелок', () {
      final d = decide(WhereRow(day, heard: {fob: h(fob, -50, 'carry')}), wear: [fob]);
      expect(d.src, 'keyfob');
      expect(d.mac, fob);
    });

    test('брелок без вибору — за типом carry', () {
      expect(decide(WhereRow(day, heard: {fob: h(fob, -50, 'carry')})).src, 'keyfob');
    });

    test('біля станції — станція, брелок у запасі', () {
      final d = decide(WhereRow(day, st: true, heard: {fob: h(fob, -50, 'carry')}), wear: [fob]);
      expect(d.src, 'station');
      expect(d.extra, fob);
    });

    test('кімната важливіша за брелок, брелок — додаткове джерело', () {
      final d = decide(WhereRow(day, heard: {room: h(room, -75, 'room', 'Кухня'), fob: h(fob, -40, 'carry')}), wear: [fob]);
      expect(d.src, 'room');
      expect(d.title, 'Кухня');
      expect(d.extra, fob);
    });

    test('найсильніша з кімнат', () {
      final d = decide(WhereRow(day, heard: {room: h(room, -85, 'room', 'Кухня'), bed: h(bed, -60, 'room', 'Спальня')}));
      expect(d.mac, bed);
    });

    test('вночі спальня важливіша навіть за станцію', () {
      final d = decide(WhereRow(night, st: true, heard: {bed: h(bed, -90, 'room'), room: h(room, -50, 'room')}), bed: bed);
      expect(d.src, 'bed');
    });

    test('вдень спальня — як кімната, але з назвою «спальня»', () {
      final d = decide(WhereRow(day, heard: {bed: h(bed, -70, 'room')}), bed: bed);
      expect(d.src, 'bed');
      expect(d.why, contains('спальні'));
    });

    test('мітка з кімнати станції — біля станції (7.04)', () {
      final d = decide(
        WhereRow(day, sr: 'Вітальня', heard: {room: WhereHeard(room, rssi: -60, kind: 'room', name: 'Вітальня', room: 'вітальня'), fob: h(fob, -50, 'carry')}),
        wear: [fob],
      );
      expect(d.src, 'station');
      expect(d.room, 'Вітальня');
      expect(d.extra, fob);
      expect(d.title, 'Вітальня · станція');
    });

    test('мітка з іншої кімнати — та кімната, хоч кімнату станції задано', () {
      final d = decide(WhereRow(day, sr: 'Вітальня', heard: {room: WhereHeard(room, rssi: -60, kind: 'room', name: 'Кухня', room: 'Кухня')}));
      expect(d.src, 'room');
      expect(d.room, 'Кухня');
    });

    test('вночі спальня важливіша і за кімнату станції', () {
      final d = decide(
        WhereRow(night, sr: 'Спальня', st: true, heard: {bed: WhereHeard(bed, rssi: -70, kind: 'room', room: 'Спальня')}),
        bed: bed,
      );
      expect(d.src, 'bed');
    });

    test('кімната станції і кімната мітки йдуть на сервер (sr, g)', () {
      final r = WhereRow(day, sr: 'Вітальня', heard: {room: WhereHeard(room, rssi: -60, kind: 'room', room: 'Вітальня')});
      final j = r.toJson();
      expect(j['sr'], 'Вітальня');
      expect((j['heard'] as Map)[room]['g'], 'Вітальня');
      final back = WhereRow.fromJson(j);
      expect(back.sr, 'Вітальня');
      expect(back.heard[room]!.room, 'Вітальня');
    });

    test('далеко від дому — не вдома', () {
      final d = decide(WhereRow(day, lat: 50.40, lon: 30.60), home: (50.45, 30.52));
      expect(d.src, 'away');
      expect(d.km, closeTo(7.9, 0.2));
      expect(d.title, startsWith('Не вдома · 7'));
    });

    test('поруч із домом без міток — станція', () {
      expect(decide(WhereRow(day, lat: 50.4505, lon: 30.5205), home: (50.45, 30.52)).src, 'home');
    });

    test('ніч за місцевим часом (tz)', () {
      // 20:00 UTC = 23:00 у Києві взимку (+120 хв)? Ні: +2 год → 22:00 — уже ніч
      final t = DateTime.utc(2026, 12, 19, 20).millisecondsSinceEpoch ~/ 1000;
      expect(isNight(t, 0), isFalse);
      expect(isNight(t, 120), isTrue);
    });
  });

  test('біля станції: обидва чують брелок або телефон чує станцію', () {
    final heard = {fob: h(fob, -50, 'carry')};
    expect(Whereabouts.stationNear(false, heard, {fob}, [fob]), isTrue);
    expect(Whereabouts.stationNear(false, heard, {}, [fob]), isFalse);
    expect(Whereabouts.stationNear(false, {}, {fob}, [fob]), isFalse, reason: 'брелок удома, людина — ні');
    expect(Whereabouts.stationNear(true, {}, {}, []), isTrue);
  });

  test('налаштування: набори і «свій»', () {
    final c = WhereCfg()..applyPreset('precise');
    expect(c.listen, 'fg');
    expect(c.matchingPreset, 'precise');
    c.every = 5;
    expect(c.matchingPreset, 'custom');
    final back = WhereCfg.fromJson(c.toJson());
    expect(back.every, 5);
    expect(back.listen, 'fg');
    expect(WhereCfg.fromJson({'listen': 'bogus', 'every': 999}).listen, 'bg');
    expect(WhereCfg.fromJson({'every': 999}).every, 60);
  });

  test('запис туди й назад (JSON для сервера)', () {
    final r = WhereRow(day, tz: 60, st: true, lat: 50.1, lon: 30.2, acc: 12,
        heard: {fob: WhereHeard(fob, rssi: -50, kind: 'carry', name: 'Брелок', vals: {'temperature': 21.5})});
    final j = r.toJson();
    expect(j['st'], 1);
    expect((j['heard'] as Map)[fob], {'r': -50, 'k': 'carry', 'n': 'Брелок', 'v': {'temperature': 21.5}});
    final b = WhereRow.fromJson(j);
    expect(b.heard[fob]!.vals['temperature'], 21.5);
    expect(b.lat, 50.1);
    expect(WhereRow(day).toJson().containsKey('lat'), isFalse);
  });

  test('трек → відрізки дня', () {
    Map<String, dynamic> row(int t, String src, [String? mac]) =>
        {'ts': t, 'tz': 0, 'src': src, 'mac': ?mac, 'heard': {?mac: {'v': {'temperature': 20.0 + t % 7}}}};
    final s = Whereabouts.segments([
      row(day, 'bed', bed),
      row(day + 900, 'bed', bed),
      row(day + 1800, 'station'),
      row(day + 1800 + 3 * 3600, 'station'), // розрив понад 40 хв — новий відрізок
      row(day + 1800 + 3 * 3600 + 600, 'keyfob', fob),
    ]);
    expect(s.map((e) => e.d.src).toList(), ['bed', 'station', 'station', 'keyfob']);
    expect(s.first.to.difference(s.first.from).inMinutes, 15);
    expect(s.first.t, isNotNull);
  });

  group('карта', () {
    final r = <String, dynamic>{
      'src': 'keyfob',
      'air': {'t_in': 23.5, 'co2': 1500},
      'wx': {'t_out': -3.0, 'pollen_tree': 4, 'pollen_grass': 60, 'pm25_out': 40},
    };
    test('значення з air і wx, пилок — найбільший', () {
      expect(mapValue(r, 'air.t_in'), 23.5);
      expect(mapValue(r, 'wx.pollen'), 60);
      expect(mapValue(r, 'air.h_in'), isNull);
      expect(mapValue(r, 'src'), isNull);
    });
    test('кольори за зонами', () {
      final co2 = mapParams.firstWhere((p) => p.key == 'air.co2');
      expect(mapColor(r, co2).$2, 'погано'); // 1500 ppm: між 1200 і 2000
      final pm = mapParams.firstWhere((p) => p.key == 'wx.pm25_out');
      expect(mapColor(r, pm).$1, bandColor(2));
      final none = mapParams.firstWhere((p) => p.key == 'air.h_in');
      expect(mapColor(r, none).$2, 'немає даних');
      expect(mapColor(r, mapParams.first).$2, 'З брелоком');
    });
  });

  test('вигляди карти — відкриті джерела без ключів', () {
    expect(mapStyles.map((m) => m.key), ['osm', 'dark', 'topo', 'sat']);
    for (final m in mapStyles) {
      expect(m.url, isNot(contains('key=')));
      expect(m.attr, isNotEmpty);
      expect(m.url, contains('{z}'));
    }
    expect(mapStyles.firstWhere((m) => m.key == 'sat').maxNative, 14);
  });
}
