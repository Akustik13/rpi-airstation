import 'dart:math';

import 'here_weather.dart';
import 'where_alt.dart';
import 'where_log.dart';
import 'where_places.dart';
import 'whereabouts.dart';
import 'with_me.dart';

/// Демо «Де я» (?demo=1&page=where|wheremap): мітки демо-станції — спальня 7C22, брелок B40C.
/// Будень, як його пише режим «Точно»: ніч у спальні, ранок біля станції, дорога на роботу з брелоком (точка
/// кожні 50 м і перевірка раз на 2 хв), обід пішки без брелока, після роботи зал і 2 км додому; у вихідні —
/// прогулянка в парк.
/// Брелок міряє й тиск, сервер має тиск станції — карта рахує висоту: робота внизу біля річки, парк на пагорбі,
/// дім на п'ятому поверсі. `&alt=off` — тиску станції на сервері немає, `&alt=rel` — висота дому невідома.
/// `&gaps=1` — як у людини без дозволу «Завжди» й з економією батареї: удень точки без місця і перерва.
/// `&one=1` — записано одну-єдину точку з місцем (так виглядає карта одразу після півночі).
const _fob = 'D4:8A:FC:12:B4:0C', _bed = 'D4:8A:FC:12:7C:22';
const _home = (50.4501, 30.5234), _work = (50.4100, 30.6300);
const _gym = (50.4372, 30.5425), _cafe = (50.4128, 30.6262), _park = (50.4592, 30.5158);
const _wayWork = [_home, (50.4478, 30.5290), (50.4435, 30.5362), (50.4390, 30.5440), (50.4342, 30.5560),
  (50.4290, 30.5760), (50.4222, 30.5950), (50.4160, 30.6120), _work];
const _wayCafe = [_work, (50.4112, 30.6282), _cafe];
const _wayGym = [_work, (50.4160, 30.6120), (50.4222, 30.5950), (50.4290, 30.5760), (50.4342, 30.5560),
  (50.4390, 30.5440), _gym];
const _wayHome = [_gym, (50.4405, 30.5385), (50.4442, 30.5330), (50.4476, 30.5275), _home];
const _wayPark = [_home, (50.4528, 30.5215), (50.4561, 30.5190), _park];

/// `&tall=1`: той самий день, повернутий навколо дому на чверть оберта, — дорога йде не на схід, а на
/// південь. На екрані телефона такий трек високий, і видно, чи не ховається він під нижню панель карти.
(double, double) _turn((double, double) at) {
  if (Uri.base.queryParameters['tall'] != '1') return at;
  final k = cos(_home.$1 * pi / 180);
  final north = at.$1 - _home.$1, east = (at.$2 - _home.$2) * k;
  return (_home.$1 - east, _home.$2 + north / k);
}

/// Власні назви місць для демо карти (`&names=1`).
List<WherePlace> whereDemoPlaces() => [
  for (final (name, at) in [('Зал', _gym), ('Робота', _work), ('Дім', _home)])
    WherePlace(name, _turn(at).$1, _turn(at).$2),
];

/// Журнал запису й лічильник дня для демо (`&log=1`): вечір у режимі «Точно» — зал, 2 км додому, дім.
Future<void> whereDemoLog() async {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  int ago(int min) => now - min * 60;
  await WhereLog.add('app', 'увімкнено запис «постійно у фоні»', now: ago(190));
  await WhereLog.add('svc', 'службу запущено', now: ago(190));
  await WhereLog.add('svc', 'запис (таймер): місце точне, міток 1', now: ago(110), times: 40, first: ago(188));
  await WhereLog.add('svc', 'запис (рух): місце точне, міток 1', now: ago(95), times: 19, first: ago(109));
  await WhereLog.add('svc', 'запис (таймер): без місця: Android не дав його вчасно, міток 1', now: ago(93));
  await WhereLog.add('svc', 'запис (таймер): місце точне, міток 2, станція поруч', now: ago(2), times: 45, first: ago(91));
  await WhereStat.bump(place: true, times: 104);
  await WhereStat.bump(place: false, why: 'timeout');
  await WhereStat.bump(place: true);
}

/// Шматок дня демо: до хвилини [until] людина стоїть у місці [at] або йде дорогою [way] ([back] — назад).
class _Leg {
  const _Leg(this.until, this.src, {this.at, this.way, this.back = false});
  final int until;
  final String src;
  final (double, double)? at;
  final List<(double, double)>? way;
  final bool back;
}

const _weekday = [
  _Leg(430, 'bed', at: _home),
  _Leg(500, 'station', at: _home),
  _Leg(525, 'keyfob', way: _wayWork),
  _Leg(750, 'keyfob', at: _work),
  _Leg(757, 'away', way: _wayCafe),
  _Leg(795, 'away', at: _cafe),
  _Leg(802, 'away', way: _wayCafe, back: true),
  _Leg(1060, 'keyfob', at: _work),
  _Leg(1080, 'keyfob', way: _wayGym),
  _Leg(1165, 'keyfob', at: _gym),
  _Leg(1180, 'keyfob', way: _wayHome),
  _Leg(1350, 'station', at: _home),
  _Leg(1440, 'bed', at: _home),
];
const _weekend = [
  _Leg(510, 'bed', at: _home),
  _Leg(680, 'station', at: _home),
  _Leg(702, 'keyfob', way: _wayPark),
  _Leg(760, 'keyfob', at: _park),
  _Leg(783, 'keyfob', way: _wayPark, back: true),
  _Leg(1380, 'station', at: _home),
  _Leg(1440, 'bed', at: _home),
];

double _wayLen(List<(double, double)> w) {
  var m = 0.0;
  for (var i = 1; i < w.length; i++) {
    m += distM(w[i - 1], w[i]);
  }
  return m;
}

/// Точка на частці [f] (0..1) довжини ламаної.
(double, double) _along(List<(double, double)> w, double f) {
  var left = _wayLen(w) * f.clamp(0.0, 1.0);
  for (var i = 1; i < w.length; i++) {
    final d = distM(w[i - 1], w[i]);
    if (left <= d || i == w.length - 1) {
      final k = d == 0 ? 0.0 : (left / d).clamp(0.0, 1.0);
      return (w[i - 1].$1 + (w[i].$1 - w[i - 1].$1) * k, w[i - 1].$2 + (w[i].$2 - w[i - 1].$2) * k);
    }
    left -= d;
  }
  return w.last;
}

Map<String, dynamic> _h(String mac, int r, String k, String n, double t, int h, {double? p}) => {
  mac: {'r': r, 'k': k, 'n': n, 'v': {'temperature': t, 'humidity': h, 'pressure': ?p}},
};

/// Рельєф демо: на скільки метрів земля тут вища за землю біля дому. До роботи — униз, до річки; парк — на пагорбі.
double _ground((double, double) p) {
  const pts = [(_home, 0.0), (_park, 38.0), (_gym, -22.0), ((50.4290, 30.5760), -66.0), (_work, -58.0), (_cafe, -60.0)];
  var sw = 0.0, sum = 0.0;
  for (final (q, h) in pts) {
    final d = distM(p, q);
    if (d < 5) return h;
    sw += 1 / (d * d);
    sum += h / (d * d);
  }
  return sum / sw;
}

/// Поверх зупинки, м над землею: дім (станція) — п'ятий поверх, робота — третій, зал — другий.
double _floor((double, double) at) => at == _home ? 14 : (at == _work ? 9 : (at == _gym ? 4 : 0));

/// Висота станції демо над рівнем моря, м, і її тиск, гПа: погода міняє його на кілька гПа за добу.
const _homeAlt = 168.0;
double _stationP(num ts) => 992.4 + 2.6 * sin(ts / 86400 * 2 * pi / 3.3) + 0.5 * sin(ts / 3600 * 2 * pi / 5.1);

/// Остання перевірка телефона: чує брелок і спальню (вдень) — повітря спальні, брелок доповнює.
/// Заодно «Зі мною»: `&withme=away` — не вдома з брелоком, `leaving` — виходите, інакше — удома.
(WhereRow, WhereDecision) whereDemoNow() {
  withMeDemo();
  final away = Uri.base.queryParameters['withme'] == 'away'; // не вдома — телефон чує лише брелок
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000 - 140;
  final row = WhereRow.fromJson({
    'ts': now,
    'tz': DateTime.now().timeZoneOffset.inMinutes,
    'heard': {
      ..._h(_fob, -52, 'carry', 'Брелок', away ? 17.6 : 23.4, away ? 52 : 46),
      if (!away) ..._h(_bed, -77, 'room', 'Спальня', 19.6, 52),
    },
  });
  return (row, decide(row, wear: const [_fob], bed: _bed));
}

/// «Зі мною» для демо (Головна й «Де я»): `&withme=away|leaving|home`; `&fobiaq=168` — якість повітря біля
/// брелока (типово 38, «добре»). Погода тут — 4°, хмарно.
void withMeDemo() {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  const why = 'брелок поруч, а міток дому й станції не чути';
  final iaq = int.tryParse(Uri.base.queryParameters['fobiaq'] ?? '') ?? 38;
  final fob = WithMeFob(
    _fob,
    ts: now - 240,
    name: 'Брелок',
    rssi: -58,
    vals: const {'temperature': 17.6, 'humidity': 52, 'pressure': 1016, 'gas_resistance': 182000},
    sensor: 'BME688',
    iaq: iaq,
  );
  HereWeather.now.value = HereWx(t: 4.2, h: 81, wind: 14, code: 3, lat: _work.$1, lon: _work.$2, at: DateTime.now());
  WithMe.state.value = switch (Uri.base.queryParameters['withme']) {
    'away' => WithMeState(away: true, since: now - 47 * 60, homeAt: now - 52 * 60, checked: now - 240, why: why, fob: fob),
    'leaving' => WithMeState(since: now - 3 * 3600, homeAt: now - 180, awayAt: now - 120, checked: now - 30, why: why, fob: fob),
    _ => WithMeState(since: now - 3 * 3600, homeAt: now - 140, checked: now - 140, why: 'чути «Спальня»', fob: fob),
  };
  WithMe.rememberWifi('Domivka');
}

/// Сервер: зараз і трек (з повітрям біля людини і погодою в кожній точці). Як справжній, рахує назад від
/// «зараз»: `?hours=24` (до 31 доби; у демо записів — на 9 діб).
Future<Object?> whereDemo(String method, String path, Map<String, dynamic>? body) async {
  final now = DateTime.now();
  final tz = now.timeZoneOffset.inMinutes;
  final uri = Uri.parse(path);
  if (uri.path.endsWith('/now')) {
    return {
      'src': 'bed', 'mac': _bed, 'name': 'Спальня', 'why': 'телефон чує мітку спальні', 'extra': _fob,
      'title': 'Спальня', 'vals': {'t_in': 19.6, 'h_in': 52, 't_out': -2.4},
      'at': now.millisecondsSinceEpoch ~/ 1000 - 140, 'bed_guess': null, 'cfg': {},
    };
  }
  if (method == 'DELETE') return {'deleted': 0};
  if (method == 'POST') return {'ok': (body?['rows'] as List?)?.length ?? 0};
  final altMode = Uri.base.queryParameters['alt'];
  TrackAlt.fakeHome = altMode == 'rel' ? null : _homeAlt;
  if (uri.path.endsWith('/history')) {
    // тиск станції за проміжок — як його віддає сервер: середнє за відрізок часу
    final a = int.parse(uri.queryParameters['from']!), b = int.parse(uri.queryParameters['to']!);
    final step = max(60, (b - a) ~/ (int.tryParse(uri.queryParameters['points'] ?? '') ?? 300));
    final end = min(b, now.millisecondsSinceEpoch ~/ 1000);
    return {
      'key': 'pressure',
      'pts': [
        if (altMode != 'off')
          for (var t = a + step ~/ 2; t <= end; t += step) [t, double.parse(_stationP(t).toStringAsFixed(2))],
      ],
    };
  }
  final hours = (int.tryParse(uri.queryParameters['hours'] ?? '') ?? 24).clamp(1, 744);
  final since = now.subtract(Duration(hours: hours));
  final gaps = Uri.base.queryParameters['gaps'] == '1';
  final rows = <Map<String, dynamic>>[];
  for (var back = 8; back >= 0; back--) {
    final day = DateTime(now.year, now.month, now.day - back);
    if (DateTime(day.year, day.month, day.day + 1).isBefore(since)) continue;
    final rnd = Random(7 + day.day);
    double j(double s) => (rnd.nextDouble() - 0.5) * s;
    final legs = day.weekday >= 6 ? _weekend : _weekday;
    final shift = back == 0 ? 0 : rnd.nextInt(17) - 8; // будні не хвилина в хвилину однакові

    // [rise] — на скільки метрів це місце вище за станцію (брелок міряє там тиск); [heard] — точка «за рухом»:
    // мітки не слухала, несе те, що чула остання перевірка. → що почуто в цьому записі
    Map<String, dynamic>? add(
      double minute,
      (double, double)? at,
      String src, {
      required bool moving,
      bool gym = false,
      double acc = 12,
      double? rise,
      Map<String, dynamic>? heard,
    }) {
      final t = day.add(Duration(seconds: (minute * 60).round()));
      if (t.isAfter(now) || t.isBefore(since)) return null;
      final hr = minute / 60;
      // &gaps=1: Android приспав додаток 14:00–16:40, а фонові перевірки 9:30–18:00 ішли без місця
      if (gaps && hr >= 14 && hr < 16.7) return null;
      final noPlace = at == null || (gaps && hr >= 9.5 && hr < 18 && (minute % 60).round() != 0);
      // що далі від дому (до роботи ~9 км), то вітряніше й більше пилу
      final far = at == null ? 1.0 : (distM(_home, at) / 8800).clamp(0.0, 1.0);
      final outT = -3.0 + 5 * sin((hr - 9) / 24 * 2 * pi) + j(0.6);
      final air = switch (src) {
        'bed' => {'t_in': 19.2 + j(0.6), 'h_in': 54 + j(4)},
        'station' => {'t_in': 22.4 + j(0.6), 'h_in': 41 + j(4), 'co2': 700 + (hr > 19 ? 600 : 250) + j(150), 'pm25_in': 6 + j(4)},
        'keyfob' => moving
            ? {'t_in': 6 + j(2), 'h_in': 70 + j(6)}
            : (gym ? {'t_in': 20.4 + j(0.8), 'h_in': 58 + j(5)} : {'t_in': 23.1 + j(0.8), 'h_in': 35 + j(5)}),
        _ => <String, double>{},
      };
      final ts = t.millisecondsSinceEpoch ~/ 1000;
      // датчик брелока показує на 0,9 гПа більше за станційний — карта звіряє рівень удома сама
      final p = rise == null
          ? null
          : double.parse((_stationP(ts) * exp(-rise / (29.2717 * (outT + 273.15))) + 0.9 + j(0.05)).toStringAsFixed(2));
      heard ??= src == 'away'
          ? <String, dynamic>{}
          : _h(_fob, -55, 'carry', 'Брелок', (air['t_in'] ?? 20).toDouble(), (air['h_in'] ?? 45).round(), p: p);
      rows.add({
        'ts': ts,
        'tz': tz,
        if (!noPlace) ...{'lat': _turn(at).$1, 'lon': _turn(at).$2, 'acc': acc.round()},
        'src': src,
        if (src == 'bed') ...{'mac': _bed, 'name': 'Спальня', 'extra': _fob},
        if (src == 'keyfob') ...{'mac': _fob, 'name': 'Брелок'},
        if (src == 'station') 'extra': _fob,
        if (src == 'away') 'km': double.parse((distM(_home, at ?? _work) / 1000).toStringAsFixed(1)),
        'why': switch (src) {
          'bed' => 'вночі телефон чує мітку спальні',
          'station' => 'телефон біля станції з брелоком',
          'keyfob' => 'телефон чує брелок, інших міток поруч немає',
          _ => 'міток не чути, телефон далеко від дому',
        },
        'heard': heard,
        'air': air,
        if (!noPlace)
          'wx': {
            't_out': double.parse(outT.toStringAsFixed(1)),
            'h_out': 78 + j(10),
            'p': 1011 + hr / 6 + j(0.5),
            'wind': 9 + far * 14 + j(5),
            'pm25_out': 9 + far * 26 + (hr > 7 && hr < 10 ? 12 : 0) + j(5),
          },
      });
      return heard;
    }

    var from = 0;
    for (final leg in legs) {
      final a = from == 0 ? 0 : from + shift, b = leg.until == 1440 ? 1440 : leg.until + shift;
      from = leg.until;
      final way = leg.way;
      if (way == null || gaps) {
        // на місці (а з &gaps=1 і в дорозі) — лише перевірки раз на 10 хв; у приміщенні місце трохи «гуляє»
        for (var m = a.toDouble(); m < b; m += 10) {
          final wild = rnd.nextInt(14) == 0;
          final p = way == null ? leg.at! : _along(leg.back ? way.reversed.toList() : way, (m - a) / (b - a));
          final r = wild ? 0.0012 : 0.00022;
          add(
            m + (m == a ? 0 : j(0.8)),
            (p.$1 + j(r), p.$2 + j(r * 1.5)),
            leg.src,
            moving: way != null,
            gym: leg.at == _gym,
            acc: wild ? 95 + j(40) : 14 + j(12),
            rise: _ground(p) - _floor(_home) + (way == null ? _floor(leg.at!) : 0) + j(0.4),
          );
        }
      } else {
        // у дорозі служба ставить точку кожні 50 м, а раз на 2 хв перевіряє, що чути: точки між перевірками
        // несуть показники брелока з останньої перевірки
        final w = leg.back ? way.reversed.toList() : way;
        final n = max(2, (_wayLen(w) / 50).round());
        Map<String, dynamic>? heard;
        var checked = a.toDouble() - 2;
        for (var k = 1; k < n; k++) {
          final m = a + (b - a) * k / n;
          final p = _along(w, k / n);
          final at = (p.$1 + j(0.00009), p.$2 + j(0.00013));
          if (m - checked >= 2) {
            checked = m;
            heard = add(m, at, leg.src, moving: true, acc: 8 + j(6), rise: _ground(p) - _floor(_home) + j(0.4));
          } else {
            add(m, at, leg.src, moving: true, acc: 8 + j(6), heard: heard);
          }
        }
      }
    }
  }
  if (Uri.base.queryParameters['one'] == '1') {
    final at = rows.lastIndexWhere((r) => r['lat'] != null);
    return {'rows': at < 0 ? <Object>[] : [rows[at]]};
  }
  return {'rows': rows};
}
