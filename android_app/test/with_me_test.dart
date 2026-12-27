import 'dart:convert';

import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/services/whereabouts.dart';
import 'package:airstation_app/services/with_me.dart';
import 'package:airstation_app/services/with_me_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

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

/// Записати в prefs так, як це робить фонова задача (інший рушій): повз кеш цього рушія.
Future<void> behind(String key, Object value) => SharedPreferencesStorePlatform.instance
    .setValue(value is List ? 'StringList' : 'String', 'flutter.$key', value);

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

    test('додаток відкритий і з хвилину слухає: лише брелок — не вдома одразу', () {
      var s = WithMe.next(const WithMeState(), seen(tags: ['Кухня']), t0);
      s = WithMe.next(s, seen(fobAt: t0 + 90), t0 + 90, steady: true);
      expect(s.away, isTrue, reason: 'людина дивиться на телефон зараз — 4 хв не чекаємо');
      expect(s.fob?.ts, t0 + 90);
    });

    test('ознак дому давно не було (фон запускався рідко) — з першої ж перевірки', () {
      var s = WithMe.next(const WithMeState(), seen(st: true), t0);
      s = WithMe.next(s, seen(fobAt: t0 + WithMe.homeQuietS), t0 + WithMe.homeQuietS);
      expect(s.away, isTrue);
      // стан без жодної ознаки дому (щойно ввімкнули) — як раніше, через дві перевірки
      expect(WithMe.next(const WithMeState(), seen(fobAt: t0), t0).away, isFalse);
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
      final now = DateTime.utc(2026, 12, 24, 10, 5);
      expect(Whereabouts.geoOf(pos(50.4501, 30.5234, 30), home, 300, now: now), 'home');
      expect(Whereabouts.geoOf(pos(50.5000, 30.5234, 100), home, 300, now: now), 'away'); // ~5,5 км
      expect(Whereabouts.geoOf(pos(50.4530, 30.5234, 500), home, 300, now: now), '', reason: '320 м, але похибка 500 м');
      expect(Whereabouts.geoOf(null, home, 300, now: now), '');
    });

    test('старе місце нічого не каже: «вдома» годину тому — не «вдома» зараз', () {
      const home = (50.4501, 30.5234);
      expect(Whereabouts.geoOf(pos(50.4501, 30.5234, 30), home, 300, now: DateTime.utc(2026, 12, 24, 11)), '');
    });

    test('останнє відоме місце — лише свіже (приблизно 10 хв, точно 2 хв)', () {
      final p = pos(50.45, 30.52, 50); // 10:00
      expect(Whereabouts.freshOf(p, 'coarse', now: DateTime.utc(2026, 12, 24, 10, 9)), p);
      expect(Whereabouts.freshOf(p, 'coarse', now: DateTime.utc(2026, 12, 24, 10, 40)), isNull);
      expect(Whereabouts.freshOf(p, 'fine', now: DateTime.utc(2026, 12, 24, 10, 1)), p);
      expect(Whereabouts.freshOf(p, 'fine', now: DateTime.utc(2026, 12, 24, 10, 5)), isNull);
      expect(Whereabouts.freshOf(null, 'coarse'), isNull);
    });
  });

  group('фон і відкритий додаток пишуть той самий стан', () {
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await WithMe.load();
      WithMe.state.value = const WithMeState();
      WithMe.wifiProbe = () async => null;
    });
    tearDown(() => WithMe.wifiProbe = null);

    test('додаток бачить «не вдома», яке вирішив фон, і не затирає його своїм старим станом', () async {
      final p = await SharedPreferences.getInstance(); // кеш цього рушія вже є
      final bg = WithMeState(away: true, since: t0, homeAt: t0 - 3600, checked: t0, why: 'x', fob: f(t0));
      await behind('with_me', jsonEncode(bg.toJson()));
      expect(p.getString('with_me'), isNull, reason: 'кеш про запис фону не знає');
      final s = await WithMe.note(seen(fobAt: t0 + 60), now: t0 + 60);
      expect(s.away, isTrue);
      expect(s.since, t0, reason: 'не вдома відтоді, як вирішив фон');
      expect(WithMe.state.value.away, isTrue);
      expect(p.getString('with_me'), contains('"away":true'));
    });

    test('повернулись у додаток: стан з фону — одразу, ще до нової перевірки', () async {
      await SharedPreferences.getInstance();
      await behind('with_me', jsonEncode(WithMeState(away: true, since: t0, fob: f(t0)).toJson()));
      expect(WithMe.state.value.away, isFalse);
      await WithMe.load(fresh: true);
      expect(WithMe.state.value.away, isTrue);
      expect(WithMe.state.value.showAt(t0 + 60), isTrue);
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

  group('повітря біля брелока: оцінка телефона з опору газу', () {
    test('формула та сама, що на станції (ext_sensor.iaq_estimate)', () {
      expect(FobAir.estimate(200000, 200000, 40), (0, 400));
      // чверть опору — «погано», а не «шкідливо»: корінь пом'якшує
      expect(FobAir.estimate(50000, 200000, 40), (188, 1420));
      // волого: вологість теж додає
      expect(FobAir.estimate(200000, 200000, 60).$1, 42);
      expect(FobAir.estimate(200000, 200000, null).$1, 0);
      expect(FobAir.estimate(100, 0, 40).$1, 375); // базової лінії ще немає
    });

    test('базова лінія — найбільший опір за 72 год; інший датчик — з нуля', () {
      var e = FobAir.learn(null, 'BME688', 150000, t0);
      e = FobAir.learn(e, 'BME688', 180000, t0 + 60);
      e = FobAir.learn(e, '', 90000, t0 + 3600);
      expect(e['h'], [[t0 ~/ 3600, 180000], [t0 ~/ 3600 + 1, 90000]]);
      expect([e['s'], e['t0']], ['BME688', t0]);
      // стара година випадає через 72 год
      e = FobAir.learn(e, 'BME688', 100000, t0 + 72 * 3600 + 10);
      expect((e['h'] as List).length, 2);
      expect((e['h'] as List).first, [t0 ~/ 3600 + 1, 90000]);
      // поставили BME680 замість BME688 — калібрування заново
      final x = FobAir.learn(e, 'BME680', 120000, t0 + 80 * 3600);
      expect([x['s'], x['t0'], x['h']], ['BME680', t0 + 80 * 3600, [[(t0 + 80 * 3600) ~/ 3600, 120000]]]);
    });

    test('перші пів години датчик гріється, далі — оцінка з відсотком калібрування', () {
      final e = FobAir.learn(null, 'BME688', 200000, t0);
      expect(FobAir.judge(e, 200000, 40, t0 + 600), (null, 0));
      expect(FobAir.judge(e, 100000, 40, t0 + 3600), (FobAir.estimate(100000, 200000, 40).$1, 1));
      expect(FobAir.judge(e, 200000, 40, t0 + 73 * 3600).$2, isNull);
    });

    test('«Зі мною» запам\'ятовує оцінку; пакет без газу не стирає її одразу', () async {
      SharedPreferences.setMockInitialValues({'with_me_gas': '{"$fob": {"s": "BME688", "t0": ${t0 - 7200}, "h": [[${t0 ~/ 3600 - 1}, 200000]]}}'});
      WithMe.wifiProbe = () async => null;
      await WithMe.load();
      WithMe.state.value = const WithMeState();
      WithMeFob gas(int ts, num g) => WithMeFob(fob, ts: ts, sensor: 'BME688', vals: {'temperature': 17.6, 'humidity': 40, 'gas_resistance': g});
      await WithMe.note(WithMeSeen(fob: gas(t0, 50000)), now: t0);
      expect(WithMe.state.value.fob?.iaq, FobAir.estimate(50000, 200000, 40).$1);
      expect(WithMe.state.value.fob?.cal, 2);
      await WithMe.note(WithMeSeen(fob: f(t0 + 600)), now: t0 + 600);
      expect(WithMe.state.value.fob?.iaq, FobAir.estimate(50000, 200000, 40).$1);
      await WithMe.note(WithMeSeen(fob: f(t0 + 3000)), now: t0 + 3000);
      expect(WithMe.state.value.fob?.iaq, isNull);
      // переживає перезапуск
      final j = WithMeFob.fromJson(gas(t0, 1).withAir(77, 12).toJson())!;
      expect([j.sensor, j.iaq, j.cal], ['BME688', 77, 12]);
    });
  });

  group('що показати «Зі мною»', () {
    Room carry(Map<String, dynamic> vals, {int age = 20}) {
      final r = Room('', carry: true);
      r.sources.add(RoomSource.tag(TagView(TagMeta(fob)..kind = 'carry', vals: vals, age: age, phoneAge: age, phonePeriod: 2)));
      return r;
    }

    test('не вдома — те, що чує телефон (з його оцінкою); удома — кімната «З собою» зі станцією', () {
      final phone = WithMeFob(fob, ts: t0 - 120, name: 'Ключі', vals: {'temperature': 17.6, 'humidity': 52}, iaq: 38);
      final away = WithMeState(away: true, since: t0 - 3600, fob: phone);
      final room = carry({'temperature': 23.0, 'humidity': 40, 'iaq': 160});
      final a = WithMeView.of(away, room, t0)!;
      expect([a.away, a.ts, a.vals['temperature'], a.iaq, a.estimate], [true, t0 - 120, 17.6, 38, true]);
      expect(a.air?.text, 'Повітря добре');
      final home = WithMeView.of(WithMeState(fob: phone), room, t0)!;
      expect([home.away, home.vals['temperature'], home.iaq, home.estimate], [false, 23.0, 160, false]);
      expect([home.air?.level, home.air?.text], [2, 'Повітря погане']);
      // удома кімнату давно не чути, а телефон чув брелок пізніше — телефон
      expect(WithMeView.of(WithMeState(fob: phone), carry({'temperature': 23.0}, age: 9000), t0)!.vals['temperature'], 17.6);
      // брелок давно не чули — «Зі мною» не першим
      expect(WithMeView.of(WithMeState(away: true, fob: WithMeFob(fob, ts: t0 - 3 * 3600)), null, t0)!.away, isFalse);
      expect(WithMeView.of(const WithMeState(), null, t0), isNull);
    });

    test('висновок: найгірше з CO₂, VOC, пилу й якості з газу; клімат не оцінюємо', () {
      WithMeView v(Map<String, num> vals, {int? iaq, int? cal}) => WithMeView(mac: fob, ts: t0, vals: vals, iaq: iaq, cal: cal);
      expect(v({'temperature': 30, 'humidity': 15}).air, isNull);
      expect(v({'co2': 1600}).air?.text, 'Задушливо · CO₂ 1600');
      expect(v({'co2': 600, 'pm2_5': 60}).air?.text, 'Пил · PM2.5 60');
      expect(v({'humidity': 50}, iaq: 120).air?.text, 'Повітря гірше норми');
      expect(v({'humidity': 50}, iaq: 120).air?.level, 1);
      // VOC справжнього датчика важливіший за оцінку з газу
      expect(v({'voc_index': 90}, iaq: 400).air?.text, 'Повітря добре');
      expect(v({'gas_resistance': 9000}, cal: 0).warming, isTrue);
      expect([for (final q in [10, 80, 140, 190, 250, 420]) WithMeView.airWord(q)], [
        'Повітря добре',
        'Повітря помірне',
        'Повітря гірше норми',
        'Повітря погане',
        'Повітря дуже погане',
        'Повітря шкідливе',
      ]);
    });
  });
}
