import 'package:airstation_app/services/whereabouts.dart';
import 'package:airstation_app/services/with_me.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

const fob = 'AA:BB:CC:DD:00:01', bed = 'AA:BB:CC:DD:00:02', room = 'AA:BB:CC:DD:00:03', out = 'AA:BB:CC:DD:00:04';
const t0 = 1798106400; // 2026-12-24 10:00 UTC

WhereHeard h(String mac, int r, String k, [String n = '', Map<String, num>? v]) =>
    WhereHeard(mac, rssi: r, kind: k, name: n, vals: v);

WithMeFob f(int ts, [double t = 17.6]) => WithMeFob(fob, ts: ts, name: 'Брелок', vals: {'temperature': t, 'humidity': 52});

/// Ознаки з перевірки: [tags] — мітки дому, [st] — станція, [g] — геолокація, [fobAt] — брелок поруч.
WithMeSeen seen({List<String> tags = const [], bool st = false, String g = '', int? fobAt}) =>
    WithMeSeen(homeTags: tags, station: st, geo: g, fob: fobAt == null ? null : f(fobAt));

Position pos(double lat, double lon, double acc) => Position(
  latitude: lat,
  longitude: lon,
  accuracy: acc,
  timestamp: DateTime.utc(2026, 12, 24, 10),
  altitude: 0,
  altitudeAccuracy: 0,
  heading: 0,
  headingAccuracy: 0,
  speed: 0,
  speedAccuracy: 0,
);

void main() {
  group('«не вдома» — з затримкою', () {
    test('ознака дому — одразу вдома', () {
      final s = WithMe.next(const WithMeState(away: true, since: t0 - 3600), seen(tags: ['Спальня'], fobAt: t0), t0);
      expect(s.away, isFalse);
      expect(s.since, t0);
      expect(s.homeAt, t0);
      expect(s.why, 'чути «Спальня»');
    });

    test('брелок без міток дому: спершу «виходите», через кілька хвилин — не вдома', () {
      var s = WithMe.next(const WithMeState(), seen(tags: ['Кухня']), t0);
      s = WithMe.next(s, seen(fobAt: t0 + 60), t0 + 60);
      expect(s.away, isFalse);
      expect(s.leaving, isTrue);
      s = WithMe.next(s, seen(fobAt: t0 + 120), t0 + 120);
      expect(s.away, isFalse, reason: 'дві хвилини — ще біля дверей');
      s = WithMe.next(s, seen(fobAt: t0 + 60 + WithMe.awayAfterS), t0 + 60 + WithMe.awayAfterS);
      expect(s.away, isTrue);
      expect(s.since, t0 + 60 + WithMe.awayAfterS);
      expect(s.fob?.ts, t0 + 60 + WithMe.awayAfterS);
    });

    test('біля дверей: мітку дому знову чути — лічба з початку', () {
      var s = WithMe.next(const WithMeState(), seen(fobAt: t0), t0);
      s = WithMe.next(s, seen(tags: ['Надворі'], fobAt: t0 + 120), t0 + 120);
      expect(s.leaving, isFalse);
      s = WithMe.next(s, seen(fobAt: t0 + 180), t0 + 180);
      s = WithMe.next(s, seen(fobAt: t0 + 300), t0 + 300);
      expect(s.away, isFalse, reason: 'від останньої мітки дому лише 3 хв');
    });

    test('у фоні раз на 15 хв: друга перевірка поспіль без дому — не вдома', () {
      var s = WithMe.next(const WithMeState(), seen(st: true), t0);
      s = WithMe.next(s, seen(fobAt: t0 + 900), t0 + 900);
      expect(s.away, isFalse);
      s = WithMe.next(s, seen(fobAt: t0 + 1800), t0 + 1800);
      expect(s.away, isTrue);
    });

    test('геолокація далеко від дому — одразу', () {
      final s = WithMe.next(const WithMeState(), seen(g: 'away'), t0);
      expect(s.away, isTrue);
      expect(s.fob, isNull);
    });

    test('нічого не чути — як було, брелок лишається останній', () {
      final away = WithMeState(away: true, since: t0, checked: t0, fob: f(t0));
      final s = WithMe.next(away, seen(), t0 + 900);
      expect(s.away, isTrue);
      expect(s.since, t0);
      expect(s.fob?.ts, t0);
      expect(s.why, 'брелок зараз не чути');
      expect(WithMe.next(const WithMeState(), seen(), t0).away, isFalse);
    });

    test('брелок у віджеті — лише не вдома і свіжий', () {
      final s = WithMeState(away: true, since: t0, fob: f(t0));
      expect(s.showAt(t0 + 600), isTrue);
      expect(s.showAt(t0 + WithMe.fobFreshS + 1), isFalse);
      expect(WithMeState(fob: f(t0)).showAt(t0), isFalse);
    });

    test('стан туди й назад (prefs)', () {
      final s = WithMeState(away: true, since: t0, homeAt: t0 - 600, awayAt: 0, checked: t0 + 5, why: 'x', fob: f(t0));
      final b = WithMeState.fromJson(s.toJson());
      expect(b.away, isTrue);
      expect(b.homeAt, t0 - 600);
      expect(b.fob?.vals['temperature'], 17.6);
      expect(b.fob?.name, 'Брелок');
    });
  });

  group('що чує телефон', () {
    test('мітки дому — кімнати, спальня і «Надворі»; брелок — найсильніший', () {
      const fob2 = 'AA:BB:CC:DD:00:09';
      final s = Whereabouts.seenOf(
        {
          room: h(room, -80, 'room', 'Кухня'),
          bed: h(bed, -85, '', 'Спальня'),
          out: h(out, -90, 'outdoor', 'Надворі'),
          fob: h(fob, -70, 'carry', 'Брелок', {'temperature': 21.5}),
          fob2: h(fob2, -50, 'carry', 'Ключі'),
        },
        wear: [fob, fob2],
        bed: bed,
        now: t0,
      );
      expect(s.homeTags, unorderedEquals(['Кухня', 'Спальня', 'Надворі']));
      expect(s.fob?.mac, fob2);
      expect(s.fob?.ts, t0);
      expect(s.home, isTrue);
    });

    test('лише брелок — ознака «не вдома», з його значеннями', () {
      final s = Whereabouts.seenOf({fob: h(fob, -60, 'carry', 'Брелок', {'temperature': 18.2})}, wear: [fob], at: {fob: t0 - 30});
      expect(s.home, isFalse);
      expect(s.away, isTrue);
      expect(s.fob?.vals['temperature'], 18.2);
      expect(s.fob?.ts, t0 - 30);
    });

    test('станція чує той самий брелок — удома', () {
      final heard = {fob: h(fob, -60, 'carry')};
      final st = Whereabouts.stationNear(false, heard, {fob}, [fob]);
      expect(Whereabouts.seenOf(heard, wear: [fob], station: st).home, isTrue);
    });

    test('геолокація з запасом на похибку', () {
      const home = (50.4501, 30.5234);
      expect(Whereabouts.geoOf(pos(50.4501, 30.5234, 30), home, 300), 'home');
      expect(Whereabouts.geoOf(pos(50.5000, 30.5234, 100), home, 300), 'away'); // ~5,5 км
      expect(Whereabouts.geoOf(pos(50.4530, 30.5234, 500), home, 300), '', reason: '320 м, але похибка 500 м');
      expect(Whereabouts.geoOf(null, home, 300), '');
    });
  });

  group('домашній Wi-Fi', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await WithMe.load();
      WithMe.state.value = const WithMeState();
    });
    tearDown(() => WithMe.wifiProbe = null);

    test('запам\'ятовується, коли телефон точно вдома, і далі сам каже «вдома»', () async {
      WithMe.wifiProbe = () async => '"Domivka"';
      await WithMe.note(seen(tags: ['Кухня']), now: t0);
      expect(await WithMe.homeWifi(), ['Domivka']);
      // кімната без мітки: чути лише брелок, але телефон у домашньому Wi-Fi
      final s = await WithMe.note(seen(fobAt: t0 + 600), now: t0 + 600);
      expect(s.away, isFalse);
      expect(s.homeAt, t0 + 600);
      expect(s.why, 'домашній Wi-Fi «Domivka»');
    });

    test('чужа мережа не запам\'ятовується без ознак дому', () async {
      WithMe.wifiProbe = () async => 'Cafe';
      await WithMe.note(seen(fobAt: t0), now: t0);
      expect(await WithMe.homeWifi(), isEmpty);
    });

    test('без назви мережі (немає дозволу) — вирішують мітки', () async {
      WithMe.wifiProbe = () async => '<unknown ssid>';
      expect(await WithMe.wifiName(), isNull);
      await WithMe.note(seen(st: true), now: t0);
      expect(await WithMe.homeWifi(), isEmpty);
    });

    test('стан зберігається і вимикається', () async {
      WithMe.wifiProbe = () async => null;
      await WithMe.note(seen(g: 'away'), now: t0);
      expect((await SharedPreferences.getInstance()).getString('with_me'), contains('"away":true'));
      await WithMe.load();
      expect(WithMe.state.value.away, isTrue);
      await WithMe.setOn(false);
      expect(WithMe.on.value, isFalse);
      expect(WithMe.state.value.away, isFalse);
      expect((await SharedPreferences.getInstance()).getString('with_me'), isNull);
      await WithMe.setOn(true);
    });

    test('мереж не більше шести, найновіша перша', () async {
      for (var i = 0; i < 8; i++) {
        WithMe.wifiProbe = () async => 'net$i';
        await WithMe.note(seen(tags: ['Кухня']), now: t0 + i);
      }
      expect(await WithMe.homeWifi(), ['net7', 'net6', 'net5', 'net4', 'net3', 'net2']);
      await WithMe.forgetWifi();
      expect(await WithMe.homeWifi(), isEmpty);
    });
  });
}
