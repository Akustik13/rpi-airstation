import 'dart:math';

/// Демо-сервер щоденника для веб-перегляду (`?demo=1&page=diary`) і тестів.
Future<Object?> demoDiary(String method, String path, Map<String, dynamic>? body) async {
  if (method == 'POST') {
    final e = {...?body, 'id': 999, 'factors': _f(0, 0)};
    _demo.add(e);
    return e;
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
  if (path.endsWith('/profile')) {
    if (method == 'PUT') _prof = {...?body, 'done': 1}..remove('off_eff');
    return _prof;
  }
  if (method == 'DELETE' || method == 'PUT') return {'ok': true};
  if (path.endsWith('/insights')) {
    return {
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
      };

Map<String, dynamic> _f(int i, double dp) => {
      'dp24': dp,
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
          'ts': i == 45 ? now - 3600 : now - (58 - i) * 86400 * 13 ~/ 10,
          'tz': 60,
          'well': i == 45 ? 2 : w,
          'mood': (3 + r.nextInt(3)).clamp(1, 5),
          'tags': dp < -3 ? ['headache'] : <String>[],
          'note': i % 11 == 0 ? 'після роботи' : '',
          'person': '',
          'factors': _f(i, double.parse(dp.toStringAsFixed(1))),
        };
      }(),
  ];
}();
