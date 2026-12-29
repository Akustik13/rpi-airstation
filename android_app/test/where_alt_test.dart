import 'dart:math';

import 'package:airstation_app/services/where_alt.dart';
import 'package:airstation_app/services/where_track.dart';
import 'package:airstation_app/services/whereabouts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _fob = 'AA:BB:CC:DD:00:01', _room = 'AA:BB:CC:DD:00:03';
const _home = (48.1400, 11.6800);
final _t0 = DateTime(2026, 12, 29, 8).millisecondsSinceEpoch ~/ 1000;

/// Тиск на висоті [h] м над місцем з тиском [ref] (обернене до [TrackAlt.above]).
double _pAt(double ref, double h, {double tC = 10}) => ref * exp(-h / (29.2717 * (tC + 273.15 + 0.00325 * h)));

/// Тиск станції вдома: погода псується — за день падає на 6 гПа, з хвилями.
double _station(int ts) => 952.0 - 6.0 * (ts - _t0) / 36000 + 0.4 * sin((ts - _t0) / 2400);

List<(int, double)> _series(int from, int to, {int step = 180}) => [
  for (var t = from; t <= to; t += step) (t, double.parse(_station(t).toStringAsFixed(2))),
];

/// Запис треку: хвилина [min] від початку, висота над домом [h] м (null — брелока не чути), [east] м на схід.
Map<String, dynamic> _row(
  double min, {
  double? h,
  double east = 0,
  String src = 'keyfob',
  double offset = 1.3,
  bool place = true,
  Map<String, dynamic>? vals,
  double tOut = 2,
}) {
  final ts = _t0 + (min * 60).round();
  final p = h == null ? null : double.parse((_pAt(_station(ts), h, tC: tOut) + offset).toStringAsFixed(2));
  return {
    'ts': ts,
    if (place) ...{'lat': _home.$1, 'lon': _home.$2 + east / 74300, 'acc': 10},
    'src': src,
    if (src == 'station') 'st': 1,
    'heard': {
      if (p != null || vals != null)
        _fob: {'r': -50, 'k': 'carry', 'n': 'Брелок', 'v': vals ?? {'temperature': 20 + min / 100, 'pressure': p}},
      if (src == 'room') _room: {'r': -60, 'k': 'room', 'n': 'Кухня', 'v': {'temperature': 22.0, 'pressure': 990.0}},
    },
    'wx': {'t_out': tOut, 'p': 1015.0},
  };
}

double? _alt(Map<String, dynamic> r) => TrackAlt.of(r);

void main() {
  test('формула: 1 гПа біля 950 гПа — близько 8,7 м; кілометр стандартної атмосфери', () {
    expect(TrackAlt.above(950, 949, tC: 10), closeTo(8.73, 0.05));
    expect(TrackAlt.above(949, 950, tC: 10), closeTo(-8.72, 0.05));
    // стандартна атмосфера: на рівні моря 1013,25 гПа і 15°, на 1000 м — 898,75 гПа і 8,5°
    expect(TrackAlt.above(1013.25, 898.75, tC: 8.5), closeTo(1000, 3));
    // у мороз повітря щільніше: та сама різниця тисків — менша різниця висот
    expect(TrackAlt.above(950, 940, tC: -10), lessThan(TrackAlt.above(950, 940, tC: 25)));
    expect(_pAt(950, TrackAlt.above(950, 931.4)), closeTo(931.4, 0.001));
  });

  test('чий тиск: брелок, що найчастіше був з людиною; мітки кімнат — ні', () {
    const other = 'AA:BB:CC:DD:00:09';
    final rows = [
      for (var m = 0; m < 10; m += 2) _row(m.toDouble(), h: 0, src: 'room'),
      {
        'ts': _t0 + 5000,
        'src': 'keyfob',
        'heard': {other: {'k': 'carry', 'v': {'pressure': 951.0}}},
      },
    ];
    expect(TrackAlt.fob(rows), _fob);
    expect(TrackAlt.fob([_row(0, vals: {'temperature': 21.0})]), isNull, reason: 'брелок без датчика тиску');
    expect(TrackAlt.fob([_row(0, src: 'away')]), isNull);
  });

  test('тиск станції: між вимірами — лінійно; станція мовчала — нічого', () {
    final st = [(1000, 950.0), (1180, 950.6), (5000, 948.0)];
    expect(TrackAlt.refAt(st, 1090), closeTo(950.3, 1e-9));
    expect(TrackAlt.refAt(st, 1000), 950.0);
    expect(TrackAlt.refAt(st, 900), 950.0, reason: 'до першого виміру — він сам, якщо недалеко');
    expect(TrackAlt.refAt(st, 1500), 950.6, reason: 'сусід з одного боку ближче ніж за 10 хв');
    expect(TrackAlt.refAt(st, 3000), isNull, reason: 'перерва в станції');
    expect(TrackAlt.refAt(st, 5400), 948.0);
    expect(TrackAlt.refAt(st, 9000), isNull);
    expect(TrackAlt.refAt(const [], 1000), isNull);
  });

  group('висота треку', () {
    /// Ранок удома, підйом на пагорб (+60 м за 20 хв, 1,2 км), пів години нагорі, спуск, удома.
    List<Map<String, dynamic>> day({double offset = 1.3, double offsetBack = 1.3, bool home = true}) {
      double hill(double min) => min <= 60
          ? 0
          : min <= 80
          ? 60 * (min - 60) / 20
          : min <= 110
          ? 60
          : min <= 130
          ? 60 * (130 - min) / 20
          : 0;
      double east(double min) => hill(min) * 20;
      final rows = <Map<String, dynamic>>[];
      for (var m = 0.0; m <= 190; m += 2) {
        final atHome = m <= 60 || m >= 130;
        final check = _row(
          m,
          h: hill(m),
          east: east(m),
          src: atHome && home ? 'station' : 'keyfob',
          offset: m < 100 ? offset : offsetBack,
          place: !(atHome && m % 10 == 4), // удома місце часом не визначається
        );
        rows.add(check);
        // у дорозі між перевірками — точки «за рухом»: місце нове, а від брелока — те, що чули на перевірці
        if (!atHome && hill(m) != hill(m + 2)) {
          for (final dm in const [0.5, 1.0, 1.5]) {
            rows.add({...check, 'ts': _t0 + ((m + dm) * 60).round(), 'lon': _home.$2 + east(m + dm) / 74300});
          }
        }
      }
      return rows;
    }

    test('удома — висота дому, на пагорбі — на 60 м вище; погода (−6 гПа за день) у висоту не потрапляє', () {
      final rows = day();
      final info = TrackAlt.attach(rows, station: _series(_t0 - 600, _t0 + 12000), home: 520);
      expect([info.mac, info.levelled, info.noRef, info.home], [_fob, true, false, 520]);
      expect(info.n, rows.length);
      double at(double min) => _alt(rows.firstWhere((r) => r['ts'] == _t0 + (min * 60).round()))!;
      for (final m in const [0.0, 30.0, 58.0, 140.0, 190.0]) {
        expect(at(m), closeTo(520, 0.7), reason: 'удома, хвилина $m');
      }
      expect(at(70), closeTo(550, 1.5));
      for (final m in const [80.0, 96.0, 110.0]) {
        expect(at(m), closeTo(580, 1.5), reason: 'нагорі, хвилина $m');
      }
      // точки «за рухом» несуть старий тиск — їхня висота береться між сусідніми вимірами, а не сходинкою
      expect(at(70.5), closeTo(551.5, 1.5));
      expect(at(71), closeTo(553, 1.5));
      expect(at(121.5), closeTo(545.5, 1.5));
      final road = [for (final r in rows) if (r['ts'] >= _t0 + 3600 && r['ts'] <= _t0 + 4800) _alt(r)!];
      for (var i = 1; i < road.length; i++) {
        expect(road[i], greaterThanOrEqualTo(road[i - 1] - 0.3), reason: 'підйом без сходинок назад');
      }
      // якби рахували без станції, сама погода дала б за ці три години «підйом» на півтора десятка метрів
      expect(TrackAlt.above(_station(_t0), _station(_t0 + 11400)), greaterThan(12));
      // рівень дому запам'ятовується: датчик брелока показує на 1,3 гПа більше — це «на 11 м нижче за станцію»
      expect(info.level!.mac, _fob);
      expect(info.level!.bias, closeTo(-11.0, 0.3));
      expect(info.level!.ts, _t0 + 190 * 60);
    });

    test('день без дому: рівень — запам\'ятований раніше; не звіряли ніколи — висота є, але «не звірено»', () {
      final st = _series(_t0 - 600, _t0 + 12000);
      final rows = day(home: false);
      final info = TrackAlt.attach(rows, station: st, home: 520, saved: const AltLevel(_fob, -11.0, 1));
      expect([info.levelled, info.level], [true, null]);
      double at(List<Map<String, dynamic>> rs, double min) => _alt(rs.firstWhere((r) => r['ts'] == _t0 + (min * 60).round()))!;
      expect(at(rows, 30), closeTo(520, 0.8));
      expect(at(rows, 96), closeTo(580, 1.5));
      // рівень іншого брелока не годиться
      final raw = day(home: false);
      final none = TrackAlt.attach(raw, station: st, home: 520, saved: const AltLevel('AA:BB:CC:DD:00:09', 30, 1));
      expect([none.levelled, none.any], [false, true]);
      expect(at(raw, 96) - at(raw, 30), closeTo(60, 1.5), reason: 'форма правильна, рівень — ні');
      expect(at(raw, 30), closeTo(520 - 11.0, 0.8));
    });

    test('датчик у дорозі «поплив» (холод): рівень до виходу й після повернення різний — зшиваємо між ними', () {
      final rows = day(offsetBack: 1.6);
      TrackAlt.attach(rows, station: _series(_t0 - 600, _t0 + 12000), home: 520);
      double at(double min) => _alt(rows.firstWhere((r) => r['ts'] == _t0 + (min * 60).round()))!;
      expect(at(30), closeTo(520, 0.7));
      expect(at(160), closeTo(520, 0.7), reason: 'після повернення дім знову на своїй висоті');
      expect(at(96), closeTo(580, 3), reason: 'нагорі — між двома рівнями');
    });

    test('висота дому невідома — рахуємо від рівня дому', () {
      final rows = day();
      final info = TrackAlt.attach(rows, station: _series(_t0 - 600, _t0 + 12000));
      expect(info.home, isNull);
      final top = rows.firstWhere((r) => r['ts'] == _t0 + 96 * 60);
      expect((top['me'] as Map).keys, ['up']);
      expect(_alt(top), closeTo(60, 1.5));
      // перерахунок старе не лишає
      TrackAlt.attach(rows, station: _series(_t0 - 600, _t0 + 12000), home: 300);
      expect((top['me'] as Map).keys, ['alt']);
      expect(_alt(top), closeTo(360, 1.5));
    });

    test('станція мовчала — висоти немає; мовчала частину дня — немає лише там', () {
      final rows = day();
      final info = TrackAlt.attach(rows, station: const [], home: 520);
      expect([info.any, info.noRef, info.mac], [false, true, _fob]);
      expect(rows.every((r) => _alt(r) == null), isTrue);
      final half = TrackAlt.attach(rows, station: _series(_t0 - 600, _t0 + 3600), home: 520);
      expect(half.any, isTrue);
      expect(_alt(rows.firstWhere((r) => r['ts'] == _t0 + 30 * 60)), closeTo(520, 0.7));
      expect(_alt(rows.firstWhere((r) => r['ts'] == _t0 + 96 * 60)), isNull);
    });

    test('брелока не чути — висоти немає; запис поруч з виміром бере його', () {
      final rows = [
        for (var m = 0.0; m <= 20; m += 2) _row(m, h: 0, src: 'station'),
        _row(21, src: 'away', east: 40),
        _row(40, src: 'away', east: 900),
        _row(60, h: 25, east: 1500),
        _row(62, h: 25, east: 1500),
      ];
      final info = TrackAlt.attach(rows, station: _series(_t0 - 600, _t0 + 4000), home: 520);
      expect(info.n, 14);
      expect(_alt(rows[11]), closeTo(520, 0.7), reason: 'за хвилину після останнього виміру');
      expect(_alt(rows[12]), isNull, reason: 'за 20 хв від вимірів — невідомо');
      expect(_alt(rows[13]), closeTo(545, 1.5));
    });

    test('ті самі показники вдома всю ніч — це виміри, а не копії: висота є в кожному записі', () {
      final same = {'temperature': 21.0, 'pressure': 953.3};
      final rows = [for (var m = 0.0; m <= 120; m += 10) _row(m, vals: same, src: 'bed', place: m % 20 == 0)];
      final st = [for (var t = _t0 - 600; t <= _t0 + 8000; t += 180) (t, 952.0)];
      expect(TrackAlt.attach(rows, station: st, home: 520).n, rows.length);
      expect(rows.every((r) => (_alt(r)! - 520).abs() < 0.2), isTrue);
      // і коли місце в приміщенні «гуляє» на десятки метрів, а перевірки йдуть що 2 хв — дірок у висоті немає
      final jitter = [
        for (var m = 0.0; m <= 60; m += 2) _row(m, vals: same, src: 'bed', east: (m ~/ 2).isOdd ? 40 : 0),
      ];
      expect(TrackAlt.attach(jitter, station: st, home: 520).n, jitter.length);
      expect(jitter.every((r) => (_alt(r)! - 520).abs() < 0.2), isTrue);
    });

    test('удома телефон чує сам лише брелок — рівень дають записи, що за місцем лягли на дім', () {
      final st = _series(_t0 - 600, _t0 + 12000);
      double at(List<Map<String, dynamic>> rs, double min) => _alt(rs.firstWhere((r) => r['ts'] == _t0 + (min * 60).round()))!;
      // місце дому відоме: записи біля нього — рівень, решта дня рахується від нього
      final rows = day(home: false);
      final info = TrackAlt.attach(rows, station: st, home: 520, place: _home);
      expect(info.levelled, isTrue);
      expect(info.level!.bias, closeTo(-11.0, 0.3));
      expect(at(rows, 30), closeTo(520, 0.8));
      expect(at(rows, 96), closeTo(580, 1.5));
      // дім в іншому місці (станцію налаштували «на око», за 2 км): записів біля нього немає — рівня теж
      final far = day(home: false);
      final none = TrackAlt.attach(far, station: st, home: 520, place: (_home.$1 + 0.018, _home.$2));
      expect([none.levelled, none.any], [false, true]);
      // повз дім лише пройшли (два записи) чи місце грубе — це ще не «вдома»
      final by = [
        for (var m = 0.0; m <= 2; m += 2) _row(m, h: -9),
        for (var m = 4.0; m <= 40; m += 2) _row(m, h: 25, east: 900),
        for (var m = 42.0; m <= 60; m += 2) {..._row(m, h: -9), 'acc': 400},
      ];
      expect(TrackAlt.attach(by, station: st, home: 520, place: _home).levelled, isFalse);
      // сигнал станції вагоміший за місце: є записи біля станції — рівень від них, двір не рахуємо
      final yard = [
        for (var m = 0.0; m <= 20; m += 2) _row(m, h: 0, src: 'station'),
        for (var m = 22.0; m <= 60; m += 2) _row(m, h: -12, east: 60),
      ];
      TrackAlt.attach(yard, station: st, home: 520, place: _home);
      expect(_alt(yard.first), closeTo(520, 0.8));
      expect(_alt(yard.last), closeTo(508, 1.0));
    });

    test('мало записів біля станції — рівень дають мітки кімнат', () {
      final rows = [for (var m = 0.0; m <= 30; m += 2) _row(m, h: 0, src: 'room'), _row(40, h: 30, east: 800)];
      final info = TrackAlt.attach(rows, station: _series(_t0 - 600, _t0 + 4000), home: 520);
      expect(info.levelled, isTrue);
      expect(_alt(rows.first), closeTo(520, 0.7));
      expect(_alt(rows.last), closeTo(550, 1.5));
    });
  });

  test('набір і спуск: дрібне тремтіння датчика не рахується', () {
    expect(TrackAlt.climb(const [520, 521, 519.5, 520.5, 520]), (0.0, 0.0));
    final (up, down) = TrackAlt.climb(const [520, 524, 531, 530, 532, 540, 538, 525, 521, 520]);
    expect([up, down], [20.0, 19.0]);
    expect(TrackAlt.climb(const <double>[]), (0.0, 0.0));
    expect(TrackAlt.climb(const [500, 497, 494, 491]), (0.0, 9.0));
  });

  group('завантаження', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      TrackAlt.fakeHome = null;
    });
    tearDown(() => Whereabouts.fake = null);

    test('тиск станції питаємо за той самий проміжок і лише коли брелок міряв тиск; рівень запам\'ятовується', () async {
      final asked = <Uri>[];
      Whereabouts.fake = (m, path, body) async {
        final u = Uri.parse(path);
        asked.add(u);
        final a = int.parse(u.queryParameters['from']!), b = int.parse(u.queryParameters['to']!);
        return {'key': 'pressure', 'pts': [for (final (t, p) in _series(a, b)) [t, p, p, p]]};
      };
      SharedPreferences.setMockInitialValues({'cache_v1': '{"at":1,"state":{},"settings":{"altitude_m":"520"}}'});
      final span = TrackSpan(DateTime(2026, 12, 29));
      final now = DateTime(2026, 12, 29, 12);
      final loader = TrackLoader();
      // трек без тиску — сервер не турбуємо
      expect((await loader.altitude([_row(0, src: 'away')], span, now: now)).any, isFalse);
      expect(asked, isEmpty);

      final rows = [for (var m = 0.0; m <= 60; m += 2) _row(m, h: m < 40 ? 0 : 12, src: m < 40 ? 'station' : 'keyfob', east: m < 40 ? 0 : 500)];
      final info = await loader.altitude(rows, span, now: now);
      expect([info.any, info.home, info.levelled], [true, 520, true]);
      expect(asked.single.path, endsWith('/history'));
      final q = asked.single.queryParameters;
      expect(q['key'], 'pressure');
      expect(int.parse(q['from']!), span.from.millisecondsSinceEpoch ~/ 1000 - 1200);
      expect(int.parse(q['to']!), now.millisecondsSinceEpoch ~/ 1000 + 600);
      expect(int.parse(q['points']!), (12 * 60 + 30) ~/ 3);
      expect(TrackAlt.of(rows.last), closeTo(532, 1));
      final lv = (await AltLevel.load())!;
      expect([lv.mac, lv.ts], [_fob, _t0 + 38 * 60]);
      expect(lv.bias, closeTo(-11.0, 0.3));

      // той самий проміжок за хвилину — із запасу; учорашній день — новий запит, а свіжий рівень не затирає
      await loader.altitude(rows, span, now: now.add(const Duration(minutes: 1)));
      expect(asked, hasLength(1));
      final old = [for (var m = 0.0; m <= 20; m += 2) _row(m - 1440, h: 0, src: 'station', offset: 2.0)];
      await loader.altitude(old, span.shift(-1, now), now: now);
      expect(asked, hasLength(2));
      expect((await AltLevel.load())!.ts, lv.ts);
    });
  });
}
