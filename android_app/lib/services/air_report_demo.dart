import 'air_report.dart';

/// Демо звітів (?demo=1&page=report&rep=morning|day|week|month|year) — той самий вигляд, що дає сервер.
Future<Map<String, dynamic>> airReportDemo(String kind, Map<String, String> q) async =>
    kind == 'morning' ? _morning() : _air(q['period'] ?? 'day', DateTime.parse(q['date']!));

Map<String, dynamic> _morning() => {
  'day': AirReports.dayKey(DateTime.now()),
  'night': {
    'place': 'Спальня',
    'min': 540,
    'items': [
      {'key': 'co2', 'label': 'CO₂', 'text': '1 340 ppm', 'zone': 'bad', 'max': '1 720 ppm'},
      {'key': 't', 'label': 'Температура', 'text': '19,4 °C', 'zone': 'good', 'max': '20,1 °C'},
      {'key': 'h', 'label': 'Вологість', 'text': '38 %', 'zone': 'good', 'max': '41 %'},
    ],
    'text': 'Вночі (Спальня): задушливо (1340 ppm).',
  },
  'body': {
    'items': [
      {'key': 'sleep', 'emoji': '😴', 'label': 'Сон за ніч', 'text': '5,8 год', 'norm': 'зазвичай 6,9 год', 'zone': 'warn', 'note': 'менше звичного'},
      {'key': 'rhr', 'emoji': '❤️', 'label': 'Пульс спокою', 'text': '61 уд/хв', 'norm': 'зазвичай 57', 'zone': 'warn', 'note': 'на 4 вище звичного'},
      {'key': 'steps', 'emoji': '👟', 'label': 'Кроки вчора', 'text': '8 877', 'norm': 'зазвичай 8 200', 'zone': 'good', 'note': 'як зазвичай'},
    ],
  },
  'tip': {'emoji': '🪟', 'title': 'На цю ніч', 'text': 'Перед сном провітріть 10 хвилин або лишіть кватирку прочиненою.', 'why': 'night'},
  'guess': {
    'text': 'Сон коротший, коли CO₂ у спальні вночі вище (≥ 1200 ppm): 6,1 год проти 7,3 год.',
    'strength': 'medium',
    'sure': 'помітно',
    'n': 23,
  },
  'risks': [
    {'key': 'storm', 'emoji': '🧲', 'what': 'магнітна буря (Kp 5,3)', 'level': 1, 'tip': 'спокійний режим, раніше лягти спати'},
  ],
  'short': '😴 Ви спали 5 год 50 хв, на 1 год 10 хв менше, ніж зазвичай. Не перевантажуйтесь і ляжте сьогодні раніше.',
  'learn': {'days': 16, 'need_days': 14, 'nights': 23, 'need_nights': 14},
};

Map<String, int> _z(num g, num w, num b) => {'good': g.round(), 'warn': w.round(), 'bad': b.round()};

Map<String, dynamic> _air(String period, DateTime d) {
  final now = DateTime.now(), today = DateTime(now.year, now.month, now.day);
  final (from, to) = switch (period) {
    'week' => (DateTime(d.year, d.month, d.day - d.weekday + 1), DateTime(d.year, d.month, d.day - d.weekday + 7)),
    'month' => (DateTime(d.year, d.month), DateTime(d.year, d.month + 1, 0)),
    'year' => (DateTime(d.year), DateTime(d.year, 12, 31)),
    _ => (d, d),
  };
  final bars = <Map<String, dynamic>>[];
  var n = 1;
  if (period != 'day') {
    n = 0;
    for (var x = from; !x.isAfter(to); x = period == 'year' ? DateTime(x.year, x.month + 1) : DateTime(x.year, x.month, x.day + 1)) {
      final seen = !x.isAfter(today), k = period == 'year' ? 30 : 1;
      final bad = 40 + (x.day * 37 + x.month * 53) % 130, warn = 120 + (x.day * 61 + x.month * 29) % 180;
      final away = x.weekday > 5 && period != 'year' ? 180 : 560;
      if (seen) n += k;
      bars.add({
        'k': AirReports.dayKey(x).substring(0, period == 'year' ? 7 : 10),
        'home': seen ? (1440 - away) * k : 0,
        'away': seen ? away * k : 0,
        ...seen ? _z((1300 - bad - warn) * k, warn * k, bad * k) : _z(0, 0, 0),
      });
    }
  }
  String rep(String s, int c) => List.filled(c, s).join();
  final per = period == 'day' ? '' : ' у середньому за день';
  return {
    'period': period,
    'from': AirReports.dayKey(from),
    'to': AirReports.dayKey(to),
    'today': AirReports.dayKey(today),
    'first': AirReports.dayKey(DateTime(today.year, today.month, today.day - 60)),
    'days': n,
    'open': !to.isBefore(today),
    'ok': true,
    'head': 'Повітря добре 76 % часу, на 8 % більше, ${const {'day': 'ніж учора', 'week': 'ніж попереднього тижня', 'month': 'ніж попереднього місяця', 'year': 'ніж торік'}[period]}',
    'where': '14 год удома, 8 год 40 хв не вдома$per',
    'prev': {'good': 68, 'diff': 8},
    'facts': [
      {'key': 'co2', 'emoji': '🪟', 'level': 2, 'min': 170 * n, 'text': 'Задуха (CO₂): ${durText(170 * n)}, до 1720 ppm', 'place': 'Спальня'},
      {'key': 'pm25', 'emoji': '🌫️', 'level': 1, 'min': 110 * n, 'text': 'Дрібного пилу PM2.5 більше норми: ${durText(110 * n)}, до 24 мкг/м³', 'place': 'Не вдома'},
      {'key': 'dry', 'emoji': '🏜️', 'level': 1, 'min': 200 * n, 'text': 'Сухе повітря: ${durText(200 * n)}, найнижче 24 %', 'place': 'Вітальня'},
      {'key': 'storm', 'emoji': '🧲', 'level': 1, 'min': 180, 'text': 'Магнітна буря: 3 год, Kp до 5,3', 'place': ''},
    ],
    'tip': {'emoji': '💡', 'text': 'Спальня: провітрюйте по 10 хвилин, коли CO₂ підходить до 1000 ppm.'},
    'total': {
      'min': 1440 * n,
      'home': 840 * n,
      'away': 520 * n,
      'net': 520 * n,
      'air': _z(990 * n, 210 * n, 100 * n),
      'climate': _z(1060 * n, 260 * n, 40 * n),
      'places': {
        'Спальня': {'at': 'home', 'min': 480 * n, ..._z(310 * n, 70 * n, 100 * n)},
        'Вітальня': {'at': 'home', 'min': 270 * n, ..._z(240 * n, 30 * n, 0)},
        'Кухня': {'at': 'home', 'min': 90 * n, ..._z(0, 0, 0)},
        'Не вдома': {'at': 'away', 'min': 520 * n, ..._z(410 * n, 110 * n, 0)},
      },
      'm': {
        'co2': {..._z(500 * n, 70 * n, 100 * n), 'min': 480, 'max': 1720, 'avg': 940},
        't': {..._z(1200 * n, 160 * n, 0), 'min': 17.6, 'max': 23.9, 'avg': 21.2},
        'h': {..._z(1100 * n, 200 * n, 40 * n), 'min': 24, 'max': 58, 'avg': 38},
      },
      'storm': _z(1080 * n, 180, 180),
      'kp': 5.3,
      'out': {'min': -6.2, 'max': 1.4},
      'press': {'min': 1004.2, 'max': 1013.8, 'swing': 9.6},
      'pollen': _z(0, 0, 0),
    },
    if (period == 'day')
      'line': {
        'air': '${rep('0', 20)}${rep('1', 7)}${rep('2', 10)}${rep('0', 11)}${rep('.', 6)}${rep('0', 26)}${rep('1', 11)}${rep('0', 16)}${rep('-', 8)}${rep('0', 21)}${rep('1', 3)}${rep('0', 5)}',
        'at': '${rep('a', 42)}${rep('b', 6)}${rep('c', 6)}${rep('d', 53)}${rep('-', 8)}${rep('b', 23)}${rep('a', 6)}',
        'names': ['Спальня', 'Вітальня', 'Кухня', 'Не вдома'],
      }
    else
      'bars': bars,
  };
}
