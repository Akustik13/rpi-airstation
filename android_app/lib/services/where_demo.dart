import 'dart:math';

import 'here_weather.dart';
import 'whereabouts.dart';
import 'with_me.dart';

/// Демо «Де я» (?demo=1&page=where|wheremap): мітки демо-станції — спальня 7C22, брелок B40C;
/// доба: ніч у спальні, ранок біля станції, дорога на роботу з брелоком, обід «не вдома», вечір удома.
/// `&gaps=1` — як у людини без дозволу «Завжди» й з економією батареї: удень точки без місця і перерва.
const _fob = 'D4:8A:FC:12:B4:0C', _bed = 'D4:8A:FC:12:7C:22';
const _home = (50.4501, 30.5234), _work = (50.4100, 30.6300);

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

/// Сервер: зараз і трек доби (з повітрям біля людини і погодою в кожній точці).
Future<Object?> whereDemo(String method, String path, Map<String, dynamic>? body) async {
  final now = DateTime.now();
  final tz = now.timeZoneOffset.inMinutes;
  if (path.endsWith('/now')) {
    return {
      'src': 'bed', 'mac': _bed, 'name': 'Спальня', 'why': 'телефон чує мітку спальні', 'extra': _fob,
      'title': 'Спальня', 'vals': {'t_in': 19.6, 'h_in': 52, 't_out': -2.4},
      'at': now.millisecondsSinceEpoch ~/ 1000 - 140, 'bed_guess': null, 'cfg': {},
    };
  }
  if (method == 'DELETE') return {'deleted': 0};
  if (method == 'POST') return {'ok': (body?['rows'] as List?)?.length ?? 0};
  final t0 = DateTime(now.year, now.month, now.day).subtract(const Duration(hours: 24));
  final rows = <Map<String, dynamic>>[];
  final rnd = Random(7);
  double j(double s) => (rnd.nextDouble() - 0.5) * s;
  // година доби → (src, місце 0..1 між домом і роботою, повітря, вітер/пил)
  for (var m = 0; m < 48 * 60; m += 20) {
    final t = t0.add(Duration(minutes: m));
    if (t.isAfter(now)) break;
    final hr = t.hour + t.minute / 60;
    final (String src, double k) = hr < 7
        ? ('bed', 0.0)
        : hr < 8.5
        ? ('station', 0.0)
        : hr < 9.3
        ? ('keyfob', (hr - 8.5) / 0.8)
        : hr < 12.5
        ? ('keyfob', 1.0)
        : hr < 14
        ? ('away', 1.0 - (hr - 12.5) * 0.15)
        : hr < 18
        ? ('keyfob', 1.0)
        : hr < 18.8
        ? ('keyfob', 1 - (hr - 18) / 0.8)
        : hr < 22.5
        ? ('station', 0.0)
        : ('bed', 0.0);
    // &gaps=1: Android приспав додаток 14:00–16:40, а фонові перевірки 9:30–18:00 ішли без місця
    final gaps = Uri.base.queryParameters['gaps'] == '1';
    if (gaps && hr >= 14 && hr < 16.7) continue;
    final noPlace = gaps && hr >= 9.5 && hr < 18 && m % 60 != 0;
    final lat = _home.$1 + (_work.$1 - _home.$1) * k + j(0.0012), lon = _home.$2 + (_work.$2 - _home.$2) * k + j(0.0016);
    final outT = -3.0 + 5 * sin((hr - 9) / 24 * 2 * pi) + j(0.6);
    final air = switch (src) {
      'bed' => {'t_in': 19.2 + j(0.6), 'h_in': 54 + j(4)},
      'station' => {'t_in': 22.4 + j(0.6), 'h_in': 41 + j(4), 'co2': 700 + (hr > 19 ? 600 : 250) + j(150), 'pm25_in': 6 + j(4)},
      'keyfob' => k > 0 && k < 1 ? {'t_in': 6 + j(2), 'h_in': 70 + j(6)} : {'t_in': 23.1 + j(0.8), 'h_in': 35 + j(5)},
      _ => <String, double>{},
    };
    rows.add({
      'ts': t.millisecondsSinceEpoch ~/ 1000,
      'tz': tz,
      if (!noPlace) ...{'lat': lat, 'lon': lon},
      'src': src,
      if (src == 'bed') ...{'mac': _bed, 'name': 'Спальня', 'extra': _fob},
      if (src == 'keyfob') ...{'mac': _fob, 'name': 'Брелок'},
      if (src == 'station') 'extra': _fob,
      if (src == 'away') 'km': 7.9,
      'why': switch (src) {
        'bed' => 'вночі телефон чує мітку спальні',
        'station' => 'телефон біля станції з брелоком',
        'keyfob' => 'телефон чує брелок, інших міток поруч немає',
        _ => 'телефон за 7.9 км від дому',
      },
      'heard': src == 'away' ? {} : _h(_fob, -55, 'carry', 'Брелок', (air['t_in'] ?? 20).toDouble(), (air['h_in'] ?? 45).round()),
      'air': air,
      'wx': {
        't_out': double.parse(outT.toStringAsFixed(1)),
        'h_out': 78 + j(10),
        'p': 1011 + hr / 6 + j(0.5),
        'wind': 9 + k * 14 + j(5),
        'pm25_out': 9 + k * 26 + (hr > 7 && hr < 10 ? 12 : 0) + j(5),
      },
    });
  }
  return {'rows': rows};
}
