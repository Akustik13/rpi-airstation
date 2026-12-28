import 'dart:math';

import 'here_weather.dart';
import 'where_log.dart';
import 'where_places.dart';
import 'whereabouts.dart';
import 'with_me.dart';

/// Демо «Де я» (?demo=1&page=where|wheremap): мітки демо-станції — спальня 7C22, брелок B40C.
/// Будень, як його пише режим «Точно»: ніч у спальні, ранок біля станції, дорога на роботу з брелоком (точка
/// кожні 100 м), обід пішки без брелока, після роботи зал і 2 км додому; у вихідні — прогулянка в парк.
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

/// Власні назви місць для демо карти (`&names=1`).
List<WherePlace> whereDemoPlaces() => [
  WherePlace('Зал', _gym.$1, _gym.$2),
  WherePlace('Робота', _work.$1, _work.$2),
  WherePlace('Дім', _home.$1, _home.$2),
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

Map<String, dynamic> _h(String mac, int r, String k, String n, double t, int h) => {
  mac: {'r': r, 'k': k, 'n': n, 'v': {'temperature': t, 'humidity': h}},
};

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

    void add(double minute, (double, double)? at, String src, {required bool moving, bool gym = false, double acc = 12}) {
      final t = day.add(Duration(seconds: (minute * 60).round()));
      if (t.isAfter(now) || t.isBefore(since)) return;
      final hr = minute / 60;
      // &gaps=1: Android приспав додаток 14:00–16:40, а фонові перевірки 9:30–18:00 ішли без місця
      if (gaps && hr >= 14 && hr < 16.7) return;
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
      rows.add({
        'ts': t.millisecondsSinceEpoch ~/ 1000,
        'tz': tz,
        if (!noPlace) ...{'lat': at.$1, 'lon': at.$2, 'acc': acc.round()},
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
        'heard': src == 'away' ? {} : _h(_fob, -55, 'carry', 'Брелок', (air['t_in'] ?? 20).toDouble(), (air['h_in'] ?? 45).round()),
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
          );
        }
      } else {
        // у дорозі служба ставить точку кожні 100 м
        final w = leg.back ? way.reversed.toList() : way;
        final n = max(2, (_wayLen(w) / 100).round());
        for (var k = 1; k < n; k++) {
          final p = _along(w, k / n);
          add(a + (b - a) * k / n, (p.$1 + j(0.00009), p.$2 + j(0.00013)), leg.src, moving: true, acc: 8 + j(6));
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
