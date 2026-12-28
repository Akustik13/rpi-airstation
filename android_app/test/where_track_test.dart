import 'package:airstation_app/services/where_places.dart';
import 'package:airstation_app/services/where_track.dart';
import 'package:airstation_app/services/whereabouts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 28.12.2026 08:00 за годинником телефона.
final t0 = DateTime(2026, 12, 28, 8).millisecondsSinceEpoch ~/ 1000;

/// Точка: [min] хв від початку, [east] м на схід від дому.
Map<String, dynamic> p(double min, double east, {String src = 'home', String name = '', double acc = 10, double north = 0}) => {
  'ts': t0 + (min * 60).round(),
  'lat': 50.45 + north / 111320,
  'lon': 30.52 + east / 70900, // на цій широті градус довготи ≈ 70,9 км
  'acc': acc,
  'src': src,
  if (name.isNotEmpty) 'name': name,
};

void main() {
  test('доба: вдома — дорога — робота; зупинка одним значком, дорога з довжиною', () {
    final rows = [
      for (var m = 0; m <= 20; m += 2) p(m.toDouble(), (m % 4) * 5, src: 'station'), // удома, місце трохи «гуляє»
      for (var k = 1; k <= 10; k++) p(20 + k * 0.5, k * 150, src: 'keyfob'), // їдемо: 150 м що пів хвилини
      for (var m = 0; m <= 30; m += 2) p(26 + m.toDouble(), 1500 + (m % 6) * 4, src: 'room', name: 'Офіс'),
      {'ts': t0 + 3600, 'src': 'room'}, // перевірка без місця — не точка на карті
    ];
    final v = TrackView.of(rows);
    expect(v.pts.length, rows.length - 1);
    expect([for (final x in v.parts) x.stop], [true, false, true]);
    final home = v.parts[0], road = v.parts[1], work = v.parts[2];
    expect([home.src, home.title, home.span.inMinutes], ['station', 'Біля станції', 20]);
    expect([work.src, work.title], ['room', 'Офіс']);
    expect(road.from, home.to, reason: 'дорога починається там, де кінчилась зупинка');
    expect(road.to, work.from);
    expect(road.meters, closeTo(1500, 60));
    expect(v.meters, road.meters);
    expect(v.stopOf[0], 0);
    expect(v.stopOf[home.to + 3], -1);
    expect(v.partOf(home.to + 3), 1);
    expect(trackDist(road.meters), '1,5 км');
  });

  test('місце «стрибнуло» й вернулось — зупинка та сама; груба точка — в межах своєї похибки', () {
    final rows = [
      p(0, 0), p(2, 5), p(4, 600), p(6, 3), p(8, 8), // стрибок на 600 м
      p(10, 220, acc: 200), // груба точка поруч
      p(12, 4), p(14, 2),
    ];
    final v = TrackView.of(rows);
    expect(v.parts.length, 1);
    expect([v.parts.single.stop, v.parts.single.from, v.parts.single.to], [true, 0, 7]);
    expect(v.parts.single.lon, closeTo(30.52, 0.0003), reason: 'центр — за точними точками, без стрибка');
  });

  test('пішки без зупинок — дорога; коротка затримка — ще не зупинка', () {
    final v = TrackView.of([for (var k = 0; k < 12; k++) p(k * 1.2, k * 100.0)]);
    expect(v.parts.single.stop, isFalse);
    expect(v.meters, closeTo(1100, 30));
    // 3 хв на місці посеред дороги
    final w = TrackView.of([p(0, 0), p(1, 150), p(2, 300), p(3, 305), p(5, 300), p(6, 450), p(7, 600)]);
    expect(w.parts.single.stop, isFalse);
  });

  test('перерва без перевірок: шлях невідомий — відстань навпростець і позначка «приблизно»', () {
    final rows = [
      for (var m = 0; m <= 10; m += 2) p(m.toDouble(), 0),
      p(11, 200), p(12, 400),
      p(60, 9000), // 48 хв тиші, телефон уже за 9 км
      for (var m = 0; m <= 10; m += 2) p(61 + m.toDouble(), 9000),
    ];
    final v = TrackView.of(rows);
    expect(v.gap.where((g) => g).length, 1);
    expect(v.gap[7], isTrue);
    expect([for (final x in v.parts) x.stop], [true, false, true]);
    expect(v.meters, closeTo(9000, 30));
    expect([v.parts[1].rough, v.rough], [true, true]);
    // без перерви позначки немає
    expect(TrackView.of([for (var k = 0; k < 12; k++) p(k * 1.2, k * 100.0)]).rough, isFalse);
  });

  test('дорога міряється від центру зупинки до центру зупинки', () {
    // остання точка зупинки «відстрибнула» на 70 м у бік дороги — довжина дороги від цього не міняється
    final rows = [
      for (var m = 0; m <= 10; m += 2) p(m.toDouble(), 0),
      p(12, 70),
      for (var k = 1; k <= 5; k++) p(12 + k * 0.5, 70 + k * 150.0),
      for (var m = 0; m <= 10; m += 2) p(16 + m.toDouble(), 1000),
    ];
    final v = TrackView.of(rows);
    expect([for (final x in v.parts) x.stop], [true, false, true]);
    expect(v.parts[0].to, 6, reason: 'точка за 70 м — ще зупинка');
    expect(v.parts[1].meters, closeTo(1000 - 70 / 7, 15));
  });

  test('груба точка не «зшиває» кінець дороги в зупинку', () {
    // ідемо до парку (точка кожні 100 м), прийшли на 1100 м; друга перевірка там — груба, за сотню метрів убік
    final rows = [
      p(0, 700), p(2, 800), p(4, 900), p(6, 1000),
      p(8, 1100),
      p(18, 1030, north: 70, acc: 76),
      for (var m = 28; m <= 58; m += 10) p(m.toDouble(), 1100 + (m % 20) / 2),
      p(60, 1000), p(62, 900), p(64, 800), p(66, 700),
    ];
    final v = TrackView.of(rows);
    expect([for (final x in v.parts) x.stop], [false, true, false]);
    final park = v.parts[1];
    expect([park.from, park.to], [4, 9], reason: 'зупинка — від приходу до останньої перевірки в парку');
    expect(park.span.inMinutes, 50);
    expect((park.lon - 30.52) * 70900, closeTo(1100, 25));
  });

  test('точка, найближча за часом', () {
    final v = TrackView.of([p(0, 0), p(10, 100), p(30, 200)]);
    expect(v.nearest(t0 - 500), 0);
    expect(v.nearest(t0 + 4 * 60), 0);
    expect(v.nearest(t0 + 6 * 60), 1);
    expect(v.nearest(t0 + 21 * 60), 2);
    expect(v.nearest(t0 + 99 * 60), 2);
    expect(TrackView.of(const []).nearest(t0), -1);
    expect(TrackView.of(const []).parts, isEmpty);
  });

  test('відстань словами', () {
    expect(trackDist(0), '0 м');
    expect(trackDist(847), '850 м');
    expect(trackDist(5230), '5,2 км');
    expect(trackDist(48300), '48 км');
  });

  group('який день на карті', () {
    final now = DateTime(2026, 12, 28, 21, 30); // понеділок

    test('назви: сьогодні, вчора, дата; кілька діб — від і до', () {
      final today = TrackSpan(now);
      expect([today.title(now), today.subtitle(now)], ['Сьогодні', 'Пн, 28 грудня']);
      final y = today.shift(-1, now);
      expect([y.title(now), y.subtitle(now)], ['Вчора', 'Нд, 27 грудня']);
      expect([y.shift(-2, now).title(now), y.shift(-2, now).subtitle(now)], ['Пт, 25 грудня', '3 дні тому']);
      expect(TrackSpan(DateTime(2026, 12, 23)).subtitle(now), '5 днів тому');
      expect(TrackSpan(DateTime(2026, 12, 7)).subtitle(now), '21 день тому');
      expect(TrackSpan(now, days: 7).title(now), '22 – 28 грудня');
      expect(TrackSpan(DateTime(2026, 12, 5), days: 7).title(now), '29 лис – 5 гру');
      expect(TrackSpan(now, days: 7).subtitle(now), '');
    });

    test('межі — опівночі за годинником телефона; гортати можна лише до сьогодні', () {
      final week = TrackSpan(now, days: 7);
      expect([week.from, week.to], [DateTime(2026, 12, 22), DateTime(2026, 12, 29)]);
      expect(week.shift(-1, now).from, DateTime(2026, 12, 15));
      expect(week.shift(-1, now).shift(1, now), week);
      expect(week.shift(1, now), week, reason: 'у майбутнє не гортається');
      expect(TrackSpan(DateTime(2026, 12, 26)).shift(5, now).day, DateTime(2026, 12, 28));
      expect([week.endsToday(now), week.shift(-1, now).endsToday(now)], [true, false]);
      expect(TrackSpan(DateTime(2026, 12, 28, 23, 59)), TrackSpan(DateTime(2026, 12, 28)));
    });
  });

  group('трек із сервера за день', () {
    final now = DateTime(2026, 12, 28, 21, 30);
    final asked = <Map<String, String>>[];

    /// Сервер, як він є: віддає все від «N годин назад» до «зараз» і лишає не більше max записів.
    /// [every] — хвилин між записами; [windowed] — уже розуміє from/to.
    void server({int every = 10, bool windowed = false}) {
      Whereabouts.fake = (m, path, body) async {
        final q = Uri.parse(path).queryParameters;
        asked.add(q);
        final end = now.millisecondsSinceEpoch ~/ 1000;
        // від (включно) і до (не включно)
        var a = end - int.parse(q['hours']!) * 3600 + 1, b = end + 1;
        if (windowed) {
          a = int.parse(q['from']!);
          b = int.parse(q['to']!);
        }
        final rows = [
          for (var ts = end - end % (every * 60); ts >= a; ts -= every * 60)
            if (ts < b) {'ts': ts, 'lat': 50.45, 'lon': 30.52},
        ].reversed.toList();
        final most = int.parse(q['max']!);
        if (rows.length <= most) return {'rows': rows};
        final step = (rows.length - 1) / (most - 1);
        return {'rows': [for (var i = 0; i < most; i++) rows[(i * step).round()]]};
      };
    }

    setUp(asked.clear);
    tearDown(() => Whereabouts.fake = null);

    test('просить від початку дня до «зараз» і лишає тільки цей день', () async {
      server();
      final today = TrackSpan(now);
      final rows = await TrackLoader().rows(today, now: now);
      expect(asked.single['hours'], '23', reason: '21,5 год від півночі + запас');
      expect(asked.single['max'], '5000');
      expect(asked.single['wx'], '1');
      expect(asked.single['from'], '${DateTime(2026, 12, 28).millisecondsSinceEpoch ~/ 1000}');
      expect(asked.single['to'], '${DateTime(2026, 12, 29).millisecondsSinceEpoch ~/ 1000}');
      expect(rows.length, 21 * 6 + 4, reason: 'записи з 00:00 до 21:30, раніших (запас) немає');
      expect(TrackView.timeOf(rows.first), DateTime(2026, 12, 28));
    });

    test('давніший день — новий запит; назад до пізнішого — із запасу', () async {
      server();
      final l = TrackLoader();
      final today = TrackSpan(now);
      await l.rows(today, now: now);
      final y = await l.rows(today.shift(-1, now), now: now);
      expect(asked.length, 2);
      expect(asked.last['hours'], '47');
      expect(y.length, 144);
      expect([TrackView.timeOf(y.first), TrackView.timeOf(y.last)], [DateTime(2026, 12, 27), DateTime(2026, 12, 27, 23, 50)]);
      expect((await l.rows(today, now: now)).length, 130);
      expect((await l.rows(today.shift(-1, now), now: now)).length, 144);
      expect(asked.length, 2, reason: 'обидва дні вже є');
      // за три хвилини запас старіє (сьогоднішній трек росте), а «Оновити» питає одразу
      await l.rows(today, now: now.add(const Duration(minutes: 2)));
      expect(asked.length, 2);
      await l.rows(today, now: now.add(const Duration(minutes: 4)));
      expect(asked.length, 3);
      await l.rows(today, now: now.add(const Duration(minutes: 4)), force: true);
      expect(asked.length, 4);
    });

    test('сервер прорідив точки — така відповідь іншим дням не годиться', () async {
      server(every: 1); // «Точно»: 1440 записів на добу, за 5 діб — більше, ніж сервер віддає за раз
      final l = TrackLoader();
      final old = TrackSpan(DateTime(2026, 12, 24));
      final rows = await l.rows(old, now: now);
      expect(asked.single['hours'], '119');
      expect(rows.length, inInclusiveRange(950, 1100), reason: 'з 1440 записів дня лишилось стільки, скільки дав сервер');
      await l.rows(TrackSpan(now), now: now);
      expect(asked.length, 2, reason: 'сьогодні питаємо окремо — і маємо всі точки');
      expect((await l.rows(TrackSpan(now), now: now)).length, 21 * 60 + 31);
      expect(asked.length, 2);
    });

    test('тиждень і місяць — огляд: просимо менше точок', () async {
      server();
      final l = TrackLoader();
      await l.rows(TrackSpan(now, days: 7), now: now);
      expect([asked.last['hours'], asked.last['max']], ['167', '3000']);
      await l.rows(TrackSpan(now, days: 30), now: now);
      expect([asked.last['hours'], asked.last['max']], ['719', '3000']);
      // найдавніший день календаря: сервер рахує не далі ніж 31 добу
      await l.rows(TrackSpan(DateTime(2026, 11, 28)), now: now);
      expect(asked.last['hours'], '743');
    });

    test('сервер, що розуміє from/to, віддає саме день — у запасі лише він', () async {
      server(windowed: true);
      final l = TrackLoader();
      final y = TrackSpan(DateTime(2026, 12, 27));
      expect((await l.rows(y, now: now)).length, 144);
      expect((await l.rows(y, now: now)).length, 144);
      expect(asked.length, 1);
      expect((await l.rows(TrackSpan(now), now: now)).length, 130);
      expect(asked.length, 2, reason: 'сьогоднішніх точок у тій відповіді не було');
    });
  });

  group('власні назви місць', () {
    test('назва діє на зупинки поруч; нова назва тут замінює стару, порожня — прибирає', () {
      var all = WherePlaces.named(const [], '  Зал ', 50.4372, 30.5425);
      expect(all.single.name, 'Зал');
      expect(WherePlaces.at(all, 50.4372 + 80 / 111320, 30.5425)?.name, 'Зал');
      expect(WherePlaces.at(all, 50.4372 + 200 / 111320, 30.5425), isNull);
      all = WherePlaces.named(all, 'Робота', 50.41, 30.63);
      all = WherePlaces.named(all, 'Спортзал', 50.4372 + 30 / 111320, 30.5425);
      expect([for (final x in all) x.name], ['Робота', 'Спортзал']);
      expect(WherePlaces.at(all, 50.4372, 30.5425)?.name, 'Спортзал');
      all = WherePlaces.named(all, '', 50.4372, 30.5425);
      expect([for (final x in all) x.name], ['Робота']);
      expect(WherePlaces.named(const [], 'Дуже довга назва місця, довша за дозволену', 50, 30).single.name.length, WherePlaces.maxName);
      // два названі місця поруч — бере ближче
      final two = [const WherePlace('А', 50.45, 30.52), WherePlace('Б', 50.45 + 100 / 111320, 30.52)];
      expect(WherePlaces.at(two, 50.45 + 70 / 111320, 30.52)?.name, 'Б');
    });

    test('зберігаються на телефоні; зіпсований запис не ламає карту', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await WherePlaces.load(), isEmpty);
      await WherePlaces.save(const [WherePlace('Зал', 50.4372, 30.5425)]);
      final back = await WherePlaces.load();
      expect([back.single.name, back.single.lat, back.single.lon], ['Зал', 50.4372, 30.5425]);
      SharedPreferences.setMockInitialValues({WherePlaces.key: '[{"n":"Дім","lat":50.45,"lon":30.52},{"n":7},"x"]'});
      expect([for (final x in await WherePlaces.load()) x.name], ['Дім']);
      SharedPreferences.setMockInitialValues({WherePlaces.key: 'не json'});
      expect(await WherePlaces.load(), isEmpty);
    });
  });
}
