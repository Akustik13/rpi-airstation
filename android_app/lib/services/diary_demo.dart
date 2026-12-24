import 'dart:math';

import 'diary_health.dart';

/// Демо-сервер щоденника для веб-перегляду (`?demo=1&page=diary`) і тестів.
Future<Object?> demoDiary(String method, String path, Map<String, dynamic>? body) async {
  DiaryHealth.fake ??= demoHealthDays();
  if (method == 'POST') {
    final e = {...?body, 'id': 999, 'factors': _f(0, 0)};
    _demo.add(e);
    final tags = ((body?['tags'] as List?) ?? const []).map((x) => '$x');
    return {
      ...e,
      if (tags.contains('eyes'))
        'maybe': [
          {
            'sym': 'eyes', 'name': 'Сверблять, сльозяться очі', 'hint': '',
            'causes': [
              {'key': 'dry', 'emoji': '🏜️', 'level': 1, 'what': 'сухе повітря в кімнаті (28 %)',
               'tip': 'зволожувач або мокрий рушник, пити воду'},
            ],
          },
        ],
    };
  }
  if (path.endsWith('/today')) {
    return {
      'summary': 'Сон за ніч 5,6 год (менше звичного); пульс спокою 63 уд/хв (на 5 вище звичного). '
          'Сьогодні тиск падає (−7,4 гПа за добу), магнітна буря (Kp 5,7). Варто прислухатися: головний біль, втома.',
      'body': {
        'items': [
          {'key': 'sleep', 'emoji': '😴', 'label': 'Сон за ніч', 'text': '5,6 год', 'norm': 'зазвичай 6,9 год', 'zone': 'warn', 'note': 'менше звичного'},
          {'key': 'rhr', 'emoji': '❤️', 'label': 'Пульс спокою', 'text': '63 уд/хв', 'norm': 'зазвичай 58', 'zone': 'warn', 'note': 'на 5 вище звичного'},
          {'key': 'steps', 'emoji': '👟', 'label': 'Кроки вчора', 'text': '8 877', 'norm': 'зазвичай 8 200', 'zone': 'good', 'note': 'як зазвичай'},
        ],
      },
      'advice': [
        {'key': 'dp24:lo', 'emoji': '🌡️', 'title': 'Дні падіння тиску', 'text': 'У такі дні: більше води, менше кави.', 'why': ''},
      ],
      'watch': ['headache', 'fatigue'],
      'focus': [
        {'sym': 'headache', 'name': 'Головний біль', 'causes': ['тиск падає (−7,4 гПа за добу)', 'магнітна буря (Kp 5,7)'], 'hint': ''},
        {'sym': 'sleep', 'name': 'Поганий сон', 'causes': ['магнітна буря (Kp 5,7)'], 'hint': ''},
      ],
      'risks': [
        {
          'key': 'p_fall', 'emoji': '🌡️', 'level': 3, 'what': 'тиск падає (−7,4 гПа за добу)', 'personal': true, 'sens': 72,
          'text': 'Тиск падає (−7,4 гПа за добу): дуже імовірно головний біль, втома, запаморочення',
          'why': 'у ваших записах це підтверджується', 'tip': 'більше води, менше кави й навантажень',
          'symptoms': ['headache', 'fatigue', 'dizzy', 'pressure'],
          'gauge': {
            'label': 'Зміна тиску за добу', 'value': -7.4, 'text': '−7,4 гПа', 'unit': 'гПа', 'min': -15, 'max': 5,
            'zones': [[-15, -8, 'bad'], [-8, -3, 'warn'], [-3, 5, 'good']], 'norm_text': 'норма −3…+5 гПа',
            'zone': 'warn', 'dev': 'нижче норми на 4,4 гПа',
          },
        },
        {
          'key': 'storm', 'emoji': '🧲', 'level': 1, 'what': 'магнітна буря (Kp 5,7)', 'personal': false,
          'text': 'Магнітна буря (Kp 5,7): можливо головний біль, скаче тиск, поганий сон, тривога',
          'why': 'загальне спостереження', 'tip': 'спокійний режим, раніше лягти спати',
          'symptoms': ['headache', 'pressure', 'sleep', 'anxiety', 'fatigue'],
          'gauge': {
            'label': 'Геомагнітний індекс Kp', 'value': 5.7, 'text': '5,7', 'unit': '', 'min': 0, 'max': 9,
            'zones': [[0, 4, 'good'], [4, 6, 'warn'], [6, 9, 'bad']], 'norm_text': 'норма 0…4',
            'zone': 'warn', 'dev': 'вище норми на 1,7',
          },
        },
      ],
    };
  }
  if (path.endsWith('/nudge')) {
    return _prof['smart'] == true
        ? {
            'ask': true,
            'id': 'trg:storm:demo',
            'kind': 'explore',
            'title': 'Зараз магнітна буря (Kp 6,3). Як ви?',
            'body': 'Щоб з\'ясувати, чи ви до цього чутливі, відмітьте самопочуття: записів під час магнітних бур поки 2 з 8 потрібних.',
            'keys': ['well', 'headache'],
          }
        : {'ask': false};
  }
  if (path.endsWith('/reset')) {
    _prof = {};
    final n = body?['entries'] == true ? _demo.length : 0;
    if (body?['entries'] == true) _demo.clear();
    return {'ok': true, 'deleted': n};
  }
  if (path.endsWith('/cycle')) {
    final days = ((body?['days'] as List?) ?? const []).map((e) => '$e').toList()..sort();
    _prof = {..._prof, 'cycle': days, 'cycle_info': _cycleInfo(days)};
    return {'cycle': days, 'cycle_info': _cycleInfo(days)};
  }
  if (path.endsWith('/diary/health')) {
    if (method == 'PUT') return {'ok': true, 'n': ((body?['days'] as List?) ?? const []).length};
    return {'days': {for (final d in demoHealthDays()) d['day']: ({...d}..remove('day')..remove('rhr_est'))}};
  }
  if (path.endsWith('/profile')) {
    if (method == 'PUT') _prof = {...?body, 'done': 1}..remove('off_eff');
    return _prof;
  }
  if (method == 'DELETE' || method == 'PUT') return {'ok': true};
  if (path.endsWith('/insights')) {
    return {
      'advice': [
        {'key': 'dp24:lo', 'emoji': '🌡️', 'title': 'Дні падіння тиску',
         'text': 'Коли тиск за добу падає (≤ −4,2 гПа), вам гірше. У такі дні: більше води, менше кави й алкоголю, '
             'не плануйте важкого. Увімкніть попередження — щоденник скаже заздалегідь.',
         'why': 'Коли тиск за добу падає, самопочуття в середньому 2,3 проти 4,1', 'strength_text': 'впевнено'},
        {'key': 'sleep_h:lo', 'emoji': '😴', 'title': 'Висипайтесь',
         'text': 'Коли спите 5,8 год і менше, вам гірше. Лягайте так, щоб спати від 7,2 год — у такі ночі вам помітно краще.',
         'why': 'Коли спали мало (сон ≤ 5,8 год), самопочуття в середньому 2,6 проти 3,9', 'strength_text': 'помітно'},
        {'key': 'night_co2:hi', 'emoji': '🪟', 'title': 'Провітрюйте спальню',
         'text': 'Коли вночі CO₂ ≥ 1350 ppm, ви спите менше. Відчиніть кватирку на ніч або провітріть перед сном.',
         'why': 'Сон коротший, коли CO₂ у спальні вночі вище (≥ 1350 ppm): 6,1 год проти 7,0 год', 'strength_text': 'помітно'},
      ],
      'body': {
        'n': 20, 'need': 14, 'ready': true,
        'links': [
          {'text': 'Сон коротший, коли CO₂ у спальні вночі вище (≥ 1350 ppm): 6,1 год проти 7,0 год', 'strength': 'medium', 'strength_text': 'помітно', 'n': 20},
          {'text': 'Пульс спокою нижчий, коли сон минулої ночі вище (≥ 7,0 год): 57 уд/хв проти 61 уд/хв', 'strength': 'strong', 'strength_text': 'впевнено', 'n': 20},
          {'text': 'Після «Спортзал напередодні» сон довший: 7,3 год проти 6,5 год', 'strength': 'weak', 'strength_text': 'можливо — треба більше записів', 'n': 20},
        ],
      },
      'n': _demo.length,
      'need': 14,
      'ready': true,
      'tested': 51,
      'summary': {'well': 3.4, 'mood': 3.6},
      'beliefs': [
        {'key': 'pressure', 'verdict': 'yes', 'text': 'Перепади тиску: так, у ваших записах це помітно.'},
        {'key': 'moon', 'verdict': 'no', 'text': 'Місяць, повня: поки не видно — у такі дні ви почуваєтесь так само, як в інші'},
      ],
      'causes_text': 'Коли було погано (9 разів): стрес — 3, не знаю, без причини — 2; без відповіді — 4',
      'sens': [
        {'key': 'p_fall', 'name': 'Падіння тиску', 'emoji': '🌡️', 'verdict': 'yes', 'sens': 72, 'n_in': 14, 'need': 6, 'p_in': 78, 'p_out': 21,
         'text': 'Впливає: майже завжди відчуваєте (погано в 78 % таких випадків, зазвичай 21 %).'},
        {'key': 'storm', 'name': 'Магнітні бурі', 'emoji': '🧲', 'verdict': 'maybe', 'sens': 30, 'n_in': 7, 'need': 6, 'p_in': 43, 'p_out': 21,
         'text': 'Поки не ясно: погано в 43 % таких випадків, зазвичай 21 % — стежимо далі.'},
        {'key': 'moon', 'name': 'Повня і молодик', 'emoji': '🌕', 'verdict': 'no', 'sens': 0, 'n_in': 11, 'need': 6, 'p_in': 20, 'p_out': 21,
         'text': 'Схоже, не впливає: погано в 20 % таких випадків, як і зазвичай (21 %). Прибрано з прогнозу.'},
        {'key': 'dry', 'name': 'Сухе повітря в кімнаті', 'emoji': '🏜️', 'verdict': 'unknown', 'n_in': 2, 'need': 6,
         'text': 'Ще мало даних'},
        {'key': 'dust', 'name': 'Пил', 'emoji': '🌫️', 'verdict': 'unknown', 'n_in': 3, 'need': 6, 'text': ''},
        {'key': 'stuffy', 'name': 'Задуха (CO₂)', 'emoji': '🪟', 'verdict': 'unknown', 'n_in': 0, 'need': 6, 'text': ''},
        {'key': 'cold', 'name': 'Різке похолодання', 'emoji': '🥶', 'verdict': 'unknown', 'n_in': 1, 'need': 6, 'text': ''},
      ],
      'findings': [
        {
          'text': 'Коли тиск за добу падає (зміна тиску за добу ≤ −2,3 гПа), самопочуття в середньому 2,4 проти 4,3',
          'strength': 'strong',
          'strength_text': 'впевнено',
          'n': 45
        },
        {
          'text': 'Головний біль частіше, коли тиск за добу падає: зміна тиску за добу у такі дні в середньому −3,5 гПа проти +0,6 гПа',
          'strength': 'strong',
          'strength_text': 'впевнено',
          'n': 45
        },
        {
          'text': 'Під час магнітної бурі самопочуття гірше: в середньому 2,8 проти 3,5 (6 записів проти 39)',
          'strength': 'weak',
          'strength_text': 'можливо — треба більше записів',
          'n': 45
        },
      ],
    };
  }
  return {'entries': _demo, 'persons': [''], 'me': null, 'person': null};
}

/// Демо-профіль: `?demo=1&page=diary&setup=1` — ще не налаштовано (показує картку налаштування).
Map<String, dynamic> _prof = Uri.base.queryParameters['setup'] == '1'
    ? {}
    : {
        'done': 1,
        'rate': ['well', 'headache', 'sleep'],
        'symptoms': ['pressure', 'fatigue'],
        'beliefs': ['pressure', 'moon'],
        'smart': true,
        // `&f=1` — жінка з календарем циклу (картка «Календар циклу»)
        if (Uri.base.queryParameters['f'] == '1') ...{
          'sex': 'f',
          'cycle': _demoCycle(),
          'cycle_info': _cycleInfo(_demoCycle()),
        },
      };

List<String> _demoCycle() {
  final now = DateTime.now();
  final out = <String>[];
  for (final back in [44, 16]) {
    final s = DateTime(now.year, now.month, now.day - back);
    for (var i = 0; i < 5; i++) {
      out.add(s.add(Duration(days: i)).toIso8601String().substring(0, 10));
    }
  }
  return out;
}

Map<String, dynamic> _f(int i, double dp) => {
      'dp24': dp,
      'p': (1013 + 10 * sin(i / 3.1 - 0.4)).roundToDouble(),
      'kp': i % 9 == 0 ? 5.3 : 2.0 + (i % 3) * 0.7,
      'moon_ill': (50 + 50 * cos(i / 29.5 * 2 * pi)).roundToDouble(),
    };

final List<Map<String, dynamic>> _demo = () {
  final r = Random(3);
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return [
    for (var i = 0; i < 46; i++)
      () {
        final dp = 6 * sin(i / 3.1) + r.nextDouble() - .5;
        final w = (3.4 + dp / 3 + r.nextDouble() - .5).round().clamp(1, 5);
        return <String, dynamic>{
          'id': i + 1,
          'ts': i == 45 ? now - 3600 : i >= 34 ? now - (45 - i) * 86400 * 9 ~/ 20 : now - (58 - i) * 86400 * 13 ~/ 10,
          'tz': 60,
          'well': i == 45 ? 2 : w,
          'mood': (3 + r.nextInt(3)).clamp(1, 5),
          'tags': [
            if (dp < -3) 'headache',
            if (dp < -4.5) 'm_pain',
            if (i % 4 == 1) 'a_gym',
          ],
          'note': i % 11 == 0 ? 'після роботи' : '',
          'person': '',
          'factors': _f(i, double.parse(dp.toStringAsFixed(1))),
        };
      }(),
  ];
}();

/// Демо-розрахунок циклу (на сервері — diary.cycle_info): старт — перший день після перерви, цикл 28 днів.
Map<String, dynamic> _cycleInfo(List<String> days) {
  if (days.isEmpty) return {'starts': [], 'len': 28, 'period': 5, 'known': false};
  final ds = days.map(DateTime.parse).toList()..sort();
  final starts = <DateTime>[ds.first];
  for (var i = 1; i < ds.length; i++) {
    if (ds[i].difference(ds[i - 1]).inDays > 2) starts.add(ds[i]);
  }
  String iso(DateTime d) => d.toIso8601String().substring(0, 10);
  var next = starts.last.add(const Duration(days: 28));
  while (next.add(const Duration(days: 5)).isBefore(DateTime.now())) {
    next = next.add(const Duration(days: 28));
  }
  final ov = next.subtract(const Duration(days: 14));
  return {
    'starts': starts.map(iso).toList(), 'len': 28, 'period': 5, 'known': starts.length > 1,
    'next': iso(next), 'next_end': iso(next.add(const Duration(days: 4))),
    'ovul': [iso(ov.subtract(const Duration(days: 2))), iso(ov.add(const Duration(days: 2)))],
  };
}

/// Демо-дані браслета: 20 днів сну, кроків і пульсу спокою (сьогодні — лише сон).
List<Map<String, dynamic>> demoHealthDays() {
  final r = Random(7), now = DateTime.now();
  String k(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  return [
    for (var i = 19; i >= 0; i--)
      {
        'day': k(now.subtract(Duration(days: i))),
        'sleep_h': double.parse((5.2 + r.nextDouble() * 3).toStringAsFixed(1)),
        if (i > 0) 'steps': 3000 + r.nextInt(9000),
        if (i != 3) 'rhr': 54 + r.nextInt(9),
        if (i < 3) 'rhr_est': true,
      },
  ];
}
