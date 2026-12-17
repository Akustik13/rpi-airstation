import 'dart:math';

/// Демо-сервер щоденника для веб-перегляду (`?demo=1&page=diary`) і тестів.
Future<Object?> demoDiary(String method, String path, Map<String, dynamic>? body) async {
  if (method == 'POST') {
    final e = {...?body, 'id': 999, 'factors': _f(0, 0)};
    _demo.add(e);
    return e;
  }
  if (method == 'DELETE') return {'ok': true};
  if (path.endsWith('/insights')) {
    return {
      'n': _demo.length,
      'need': 14,
      'ready': true,
      'tested': 51,
      'summary': {'well': 3.4, 'mood': 3.6},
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

Map<String, dynamic> _f(int i, double dp) => {
      'dp24': dp,
      'kp': i % 9 == 0 ? 5.3 : 2.0 + (i % 3) * 0.7,
      'moon_ill': (50 + 50 * cos(i / 29.5 * 2 * pi)).roundToDouble(),
    };

final List<Map<String, dynamic>> _demo = () {
  final r = Random(3);
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return [
    for (var i = 0; i < 45; i++)
      () {
        final dp = 6 * sin(i / 3.1) + r.nextDouble() - .5;
        final w = (3.4 + dp / 3 + r.nextDouble() - .5).round().clamp(1, 5);
        return <String, dynamic>{
          'id': i + 1,
          'ts': now - (58 - i) * 86400 * 13 ~/ 10,
          'tz': 60,
          'well': w,
          'mood': (3 + r.nextInt(3)).clamp(1, 5),
          'tags': dp < -3 ? ['headache'] : <String>[],
          'note': i % 11 == 0 ? 'після роботи' : '',
          'person': '',
          'factors': _f(i, double.parse(dp.toStringAsFixed(1))),
        };
      }(),
  ];
}();
