import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../transport/cloud_transport.dart';
import 'connector.dart';
import 'photo_send.dart' show hubBase;

/// Щоденник самопочуття (сервер v6.91, server/hub/diary.py).
/// Записи й аналіз живуть на сервері: він сам додає тиск, погоду, магнітні бурі, Місяць.
/// Без зв'язку запис чекає в черзі (prefs `diary_queue`) і дошлеться пізніше —
/// з додатку, з фонового оновлення віджетів або з самого віджета (Kotlin, DiaryWidget).
const diaryFaces = ['', '😣', '🙁', '😐', '🙂', '😄'];
const diaryWords = ['', 'Дуже погано', 'Погано', 'Нормально', 'Добре', 'Чудово'];

/// Симптоми — як у server/hub/diary.py SYMPTOMS (сервер віддає ще й /api/diary/meta).
const diarySymptoms = [
  ('headache', 'Головний біль', '🤕'),
  ('pressure', 'Скаче тиск', '💓'),
  ('joints', 'Ломить суглоби', '🦴'),
  ('sleep', 'Поганий сон', '😴'),
  ('fatigue', 'Втома', '🥱'),
  ('anxiety', 'Тривога', '😟'),
  ('dizzy', 'Запаморочення', '💫'),
  ('irritable', 'Дратівливість', '😤'),
];

/// Уточнення (сервер diary.py CAUSES/PLACES/EXTRAS): питаємо лише коли погано (менше [diaryAskBelow]).
const diaryAskBelow = 3;
const diaryCauses = [
  ('c_stress', 'Стрес', '😣'),
  ('c_sleep', 'Недосип', '🛌'),
  ('c_ill', 'Хвороба, застуда', '🤒'),
  ('c_tired', 'Перевтома', '🏋️'),
  ('c_food', 'Їжа чи алкоголь', '🍷'),
  ('c_weather', 'Мабуть, погода', '🌦️'),
  ('c_none', 'Не знаю, без причини', '🤷'),
];
const diaryPlaces = [
  ('p_home', 'Вдома', '🏠'),
  ('p_out', 'Надворі', '🌳'),
  ('p_work', 'На роботі', '🏢'),
  ('p_road', 'У дорозі', '🚗'),
];
const diaryExtras = [
  ('x_coffee', 'Багато кави', '☕'),
  ('x_alcohol', 'Алкоголь', '🍺'),
  ('x_sport', 'Спорт, рух', '🏃'),
  ('x_nosport', 'Мало руху', '🛋️'),
  ('x_meds', 'Ліки', '💊'),
  ('x_screen', 'Довго за екраном', '💻'),
  ('x_cycle', 'Менструальний цикл', '🩸'),
];

bool diaryLow(int? well, int? mood) => (well != null && well < diaryAskBelow) || (mood != null && mood < diaryAskBelow);

String symptomLabel(String k) {
  for (final s in [...diarySymptoms, ...diaryCauses, ...diaryPlaces, ...diaryExtras]) {
    if (s.$1 == k) return '${s.$3} ${s.$2}';
  }
  return k;
}

class DiaryEntry {
  DiaryEntry(this.j);
  final Map<String, dynamic> j;
  int get id => (j['id'] as num?)?.toInt() ?? 0;
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(((j['ts'] as num?) ?? 0).toInt() * 1000);
  int? get well => (j['well'] as num?)?.toInt();
  int? get mood => (j['mood'] as num?)?.toInt();
  List<String> get tags => ((j['tags'] as List?) ?? const []).map((e) => '$e').toList();
  String get note => '${j['note'] ?? ''}';
  String get person => '${j['person'] ?? ''}';
  Map<String, dynamic> get f => ((j['factors'] as Map?) ?? const {}).cast<String, dynamic>();
  bool get pending => j['pending'] == true;

  /// Погано, а причину/місце ще не вказали — можна один раз ненав'язливо спитати.
  bool get needsAsk => diaryLow(well, mood) && !tags.any((t) => t.startsWith('c_') || t.startsWith('p_'));
}

class DiaryFinding {
  DiaryFinding(this.j);
  final Map<String, dynamic> j;
  String get text => '${j['text'] ?? ''}';
  String get strength => '${j['strength'] ?? 'weak'}';
  String get strengthText => '${j['strength_text'] ?? ''}';
  int get n => (j['n'] as num?)?.toInt() ?? 0;
}

class DiaryInsights {
  DiaryInsights(this.j);
  final Map<String, dynamic> j;
  int get n => (j['n'] as num?)?.toInt() ?? 0;
  int get need => (j['need'] as num?)?.toInt() ?? 14;
  bool get ready => j['ready'] == true;
  int get tested => (j['tested'] as num?)?.toInt() ?? 0;
  double? get avgWell => ((j['summary'] as Map?)?['well'] as num?)?.toDouble();
  double? get avgMood => ((j['summary'] as Map?)?['mood'] as num?)?.toDouble();
  String get causesText => '${j['causes_text'] ?? ''}';
  List<DiaryFinding> get findings =>
      ((j['findings'] as List?) ?? const []).map((e) => DiaryFinding((e as Map).cast<String, dynamic>())).toList();
}

class DiaryList {
  DiaryList(this.entries, this.persons, this.me, this.person);
  final List<DiaryEntry> entries;
  final List<String> persons;

  /// id користувача, якщо на сервері є акаунти; null — спільний пароль.
  final String? me;
  final String? person;
}

class DiaryException implements Exception {
  DiaryException(this.message);
  final String message;
  @override
  String toString() => message;
}

class Diary {
  static const _queueKey = 'diary_queue';
  static const nameKey = 'diary_name';

  /// Демо/тести: підмінити сервер (path, method, body) → JSON.
  static Future<Object?> Function(String method, String path, Map<String, dynamic>? body)? fake;

  /// Сервер з налаштувань хмари: (база, заголовки, id станції); null — не налаштовано.
  static Future<(Uri, Map<String, String>, String)?> ctx() async {
    final c0 = await Connector.savedCloud();
    if (c0 == null) return null;
    final CloudConfig c = await Connector.hubAuth(c0);
    final base = hubBase(c);
    if (base == null) return null;
    return (
      base,
      <String, String>{
        'content-type': 'application/json',
        if (c.user.isNotEmpty || c.pass.isNotEmpty)
          'Authorization': 'Basic ${base64Encode(utf8.encode('${c.user}:${c.pass}'))}',
      },
      c.deviceId,
    );
  }

  static Future<bool> configured() async => fake != null || await ctx() != null;

  static Future<Object?> _req(String method, String path, {Map<String, dynamic>? body, Map<String, String>? q}) async {
    if (fake != null) return fake!(method, path, body);
    final x = await ctx();
    if (x == null) throw DiaryException('Щоденник працює через сервер — підключіть його: Керування → Інтернет');
    final u = x.$1.replace(path: path.replaceAll('{dev}', x.$3), queryParameters: q);
    final rq = http.Request(method, u)..headers.addAll(x.$2);
    if (body != null) rq.body = jsonEncode(body);
    final r = await http.Response.fromStream(await rq.send().timeout(const Duration(seconds: 30)));
    if (r.statusCode == 404 && path.contains('diary')) throw DiaryException('Сервер ще не вміє щоденник — оновіть його (Керування → Оновлення)');
    if (r.statusCode == 401) throw DiaryException('Сервер не прийняв пароль');
    if (r.statusCode == 403) throw DiaryException('Немає доступу до цього щоденника');
    if (r.statusCode != 200) throw DiaryException('Сервер: HTTP ${r.statusCode} ${r.body.length < 120 ? r.body : ''}');
    return r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
  }

  static Future<String> myName() async => (await SharedPreferences.getInstance()).getString(nameKey) ?? '';

  static Future<DiaryList> list({int days = 60, String? person}) async {
    final j = ((await _req('GET', '/api/{dev}/diary', q: {'days': '$days', 'person': ?person})) as Map)
        .cast<String, dynamic>();
    final es = ((j['entries'] as List?) ?? const []).map((e) => DiaryEntry((e as Map).cast<String, dynamic>())).toList();
    return DiaryList(es, ((j['persons'] as List?) ?? const []).map((e) => '$e').toList(), j['me'] as String?,
        j['person'] as String?);
  }

  static Future<DiaryInsights> insights({String? person}) async => DiaryInsights(
      ((await _req('GET', '/api/{dev}/diary/insights', q: {'days': '365', 'person': ?person})) as Map)
          .cast<String, dynamic>());

  static Map<String, dynamic> body({int? well, int? mood, List<String> tags = const [], String note = '', DateTime? at, String person = ''}) {
    final t = at ?? DateTime.now();
    return {
      'well': well,
      'mood': mood,
      'tags': tags,
      'note': note,
      'person': person,
      'ts': t.millisecondsSinceEpoch ~/ 1000,
      'tz': t.timeZoneOffset.inMinutes,
    };
  }

  /// Записати. Без зв'язку — у чергу; повертає (запис або null, чи в черзі).
  static Future<(DiaryEntry?, bool)> add(Map<String, dynamic> b) async {
    try {
      final r = await _req('POST', '/api/{dev}/diary', body: b);
      await _rememberLast(r, b);
      return (DiaryEntry((r as Map).cast<String, dynamic>()), false);
    } on DiaryException catch (e) {
      // без сервера — зберегти й дослати, щойно його підключать; відмову сервера — показати
      if (!e.message.contains('підключіть')) rethrow;
      await _enqueue(b);
      return (null, true);
    } catch (e) {
      debugPrint('[diary] queued: $e');
      await _enqueue(b);
      return (null, true);
    }
  }

  static Future<void> delete(int id) async => _req('DELETE', '/api/{dev}/diary/$id');

  /// Доповнити запис (уточнення причини): сервер приймає повний запис.
  static Future<void> update(DiaryEntry e, {List<String>? tags}) async => _req('PUT', '/api/{dev}/diary/${e.id}', body: {
        'well': e.well,
        'mood': e.mood,
        'tags': tags ?? e.tags,
        'note': e.note,
        'person': e.person,
        'ts': e.time.millisecondsSinceEpoch ~/ 1000,
        'tz': (e.j['tz'] as num?)?.toInt() ?? e.time.timeZoneOffset.inMinutes,
      });

  /// Записи, про які вже питали (щоб не питати двічі).
  static const askedKey = 'diary_asked';
  static Future<Set<int>> asked() async =>
      ((await SharedPreferences.getInstance()).getStringList(askedKey) ?? const []).map(int.parse).toSet();
  static Future<void> markAsked(int id) async {
    final p = await SharedPreferences.getInstance();
    final s = [...(p.getStringList(askedKey) ?? const <String>[]), '$id'];
    await p.setStringList(askedKey, s.length > 50 ? s.sublist(s.length - 50) : s);
  }

  static Future<void> _rememberLast(Object? r, Map<String, dynamic> b) async {
    if (kIsWeb || r is! Map) return;
    final t = DateTime.fromMillisecondsSinceEpoch(((b['ts'] as num?) ?? 0).toInt() * 1000);
    final w = b['well'] as int?, m = b['mood'] as int?;
    final face = diaryFaces[w ?? m ?? 0];
    final hh = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    try {
      await HomeWidget.saveWidgetData<String>('d_last', '$face $hh');
      await DiaryWidgetSync.push();
    } catch (_) {}
  }

  // ── черга ──────────────────────────────────────────────────────────────────
  static Future<List<Map<String, dynamic>>> queue() async {
    final p = await SharedPreferences.getInstance();
    return (p.getStringList(_queueKey) ?? const [])
        .map((s) => (jsonDecode(s) as Map).cast<String, dynamic>())
        .toList();
  }

  static Future<void> _enqueue(Map<String, dynamic> b) async {
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_queueKey, [...(p.getStringList(_queueKey) ?? const []), jsonEncode(b)]);
  }

  /// Дослати чергу (з додатку й віджета). Повертає, скільки відправлено.
  static Future<int> flush() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    var items = [...(p.getStringList(_queueKey) ?? const <String>[])];
    // записи, зроблені віджетом без мережі (Kotlin пише рядки JSON у d_queue)
    if (!kIsWeb) {
      try {
        final w = await HomeWidget.getWidgetData<String>('d_queue', defaultValue: '') ?? '';
        if (w.trim().isNotEmpty) {
          items.addAll(w.split('\n').where((s) => s.trim().isNotEmpty));
          await HomeWidget.saveWidgetData<String>('d_queue', '');
        }
      } catch (_) {}
    }
    if (items.isEmpty) return 0;
    var sent = 0;
    final left = <String>[];
    for (final s in items) {
      try {
        await _req('POST', '/api/{dev}/diary', body: (jsonDecode(s) as Map).cast<String, dynamic>());
        sent++;
      } on DiaryException catch (e) {
        // поганий запис (400) не тримаємо вічно; інші помилки — пізніше
        if (!e.message.contains('HTTP 400')) left.add(s);
      } catch (_) {
        left.add(s);
      }
    }
    await p.setStringList(_queueKey, left);
    return sent;
  }
}

/// Віджет «Як ви?» (DiaryWidget.kt): 5 смайлів самопочуття + 5 настрою.
/// Kotlin сам відправляє POST на сервер (d_url, d_auth), без мережі — пише в d_queue.
class DiaryWidgetSync {
  static const android = 'com.akustik13.airstation_app.DiaryWidget';

  static Future<void> push({String? tip}) async {
    if (kIsWeb) return;
    try {
      final x = await Diary.ctx();
      final name = await Diary.myName();
      await HomeWidget.saveWidgetData<String>(
          'd_url', x == null ? '' : x.$1.replace(path: '/api/${x.$3}/diary').toString());
      await HomeWidget.saveWidgetData<String>('d_auth', x?.$2['Authorization'] ?? '');
      await HomeWidget.saveWidgetData<String>('d_person', name);
      if (tip != null) await HomeWidget.saveWidgetData<String>('d_tip', tip);
      await HomeWidget.updateWidget(qualifiedAndroidName: android);
    } catch (e) {
      debugPrint('[diary] widget: $e');
    }
  }

  /// Фон (кожні ~15 хв разом з іншими віджетами): дослати чергу, раз на 6 год — свіжа порада.
  static Future<void> background() async {
    try {
      await Diary.flush();
      final p = await SharedPreferences.getInstance();
      final last = p.getInt('diary_tip_at') ?? 0;
      String? tip;
      if (DateTime.now().millisecondsSinceEpoch - last > 6 * 3600 * 1000 && await Diary.configured()) {
        final ins = await Diary.insights(person: (await Diary.myName()).isEmpty ? null : await Diary.myName());
        tip = tipText(ins);
        await p.setInt('diary_tip_at', DateTime.now().millisecondsSinceEpoch);
      }
      await push(tip: tip);
    } catch (e) {
      debugPrint('[diary] bg: $e');
    }
  }

  static String tipText(DiaryInsights ins) {
    if (!ins.ready) return 'Записів: ${ins.n} з ${ins.need} — далі покажу закономірності';
    final f = ins.findings.where((f) => f.strength != 'weak').toList();
    if (f.isEmpty) return 'Записів: ${ins.n}. Помітних закономірностей поки немає';
    return f.first.text;
  }
}
