import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:material_ui/material_ui.dart' show DateUtils;
import 'package:flutter_local_notifications/flutter_local_notifications.dart' show AndroidNotificationAction;
import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../transport/cloud_transport.dart';
import 'alerts.dart';
import 'connector.dart';
import 'diary_checkin.dart';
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
  ('runny', 'Нежить, чхання', '🤧'),
  ('eyes', 'Сверблять, сльозяться очі', '👁️'),
  ('breath', 'Важко дихати, кашель', '😮‍💨'),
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
/// Приймали ліки (кілька відповідей, тег m_*): таблетка ховає симптом — сервер це враховує в аналізі.
const diaryMeds = [
  ('m_pain', 'Від болю', '💊'),
  ('m_pressure', 'Від тиску', '🩺'),
  ('m_allergy', 'Від алергії', '🌿'),
  ('m_sleep', 'Снодійне, заспокійливе', '🌙'),
  ('m_other', 'Інші ліки', '💉'),
];

/// Чим займалися (кілька відповідей, тег a_*): будь-коли, не лише коли погано. Сервер шукає, як це
/// впливає на самопочуття й симптоми того ж дня (до 16 год після).
const diaryActivities = [
  ('a_gym', 'Спортзал', '🏋️'),
  ('a_run', 'Біг, велосипед', '🚴'),
  ('a_walk', 'Прогулянка', '🚶'),
  ('a_swim', 'Плавання', '🏊'),
  ('a_yoga', 'Йога, розтяжка', '🧘'),
  ('a_sauna', 'Сауна, лазня', '🧖'),
  ('a_physical', 'Фізична робота, сад', '🛠️'),
  ('a_desk', "Робота за комп'ютером", '💻'),
  ('a_trip', 'Дорога, поїздка', '🚗'),
  ('a_party', 'Гості, свято', '🎉'),
];

/// Коли турбувало (для симптомів): одна відповідь, тег d_*.
const diaryDurations = [
  ('d_now', 'Щойно', '⏱️'),
  ('d_morning', 'Зранку', '🌅'),
  ('d_day', 'Вдень', '☀️'),
  ('d_evening', 'Увечері', '🌆'),
  ('d_night', 'Вночі', '🌙'),
  ('d_allday', 'Весь день', '🔁'),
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

/// Одноразове налаштування (сервер diary.py BELIEFS/TRACK_GROUPS/CONDITIONS/AGES/SEXES).
/// «Здогадки» — що, на думку людини, на неї впливає; аналіз чесно скаже, чи видно це в записах.
const diaryBeliefs = [
  ('pressure', 'Перепади тиску', '🌡️'),
  ('weather', 'Зміна погоди (похолодання, дощ, вітер)', '🌦️'),
  ('storm', 'Магнітні бурі', '🧲'),
  ('moon', 'Місяць, повня', '🌕'),
  ('retro', 'Ретроградні планети', '🪐'),
  ('air', 'Задуха в кімнаті', '🪟'),
  ('humid', 'Вологість', '💧'),
  ('pollen', 'Цвітіння, пилок', '🌼'),
  ('dust', 'Пил у повітрі', '🌫️'),
];

/// Що система враховує сама (key, назва, емодзі, пояснення) — кожну групу можна вимкнути.
const diaryTrack = [
  ('pressure', 'Атмосферний тиск', '🌡️', 'тиск і як він змінився за 3 год і добу (датчик станції)'),
  ('weather', 'Погода надворі', '🌦️', 'температура, її зміна за добу, вологість, вітер, опади, хмарність'),
  ('storm', 'Магнітні бурі', '🧲', 'індекс Kp за добу і за попередню добу (GFZ, NOAA)'),
  ('moon', 'Фаза Місяця', '🌕', 'освітленість, молодик, повня'),
  ('air', 'Повітря в кімнаті', '🪟', 'CO₂ і леткі речовини VOC за 3 год, якість повітря з мітки (оцінка), температура й вологість у кімнаті'),
  ('planets', 'Ретроградні планети', '🪐', 'скільки планет ретроградні, ретроградний Меркурій'),
  ('time', 'День тижня й пора доби', '🗓️', 'вихідні чи будні, ранок, день, вечір'),
  ('allergy', 'Пилок і пил (алергія)', '🌼',
      'пилок дерев, трав, бур\'янів і пил надворі (з інтернету, Європа); пил PM1, PM2.5, PM10 у кімнаті (датчик станції). '
          'Вмикається для алергії'),
  ('body', 'Браслет: сон, кроки, пульс', '⌚',
      'скільки спали минулої ночі, кроків напередодні, пульс спокою — з Health Connect (Garmin, Samsung, Fitbit…). '
          'Лише якщо підключили браслет'),
];

/// Назви своїх ліків і занять людини (m_u1 → «Ібупрофен»); оновлюється разом з анкетою.
final diaryOwnNames = <String, (String, String)>{};

/// Групи «за потреби»: аналізуються, лише якщо людині це потрібно (алергія, астма або здогадка про пилок/пил).
const diaryOptInTrack = {'allergy'};
bool diaryAllergyWanted(Iterable<String> conditions, Iterable<String> beliefs) =>
    conditions.any((c) => c == 'allergy' || c == 'asthma') || beliefs.any((b) => b == 'pollen' || b == 'dust');

/// «Що вас стосується?» → одразу пропонуємо симптоми й здогадки.
const diaryConditions = [
  ('meteo', 'Метеозалежність', '🌦️', ['headache', 'fatigue'], ['pressure', 'weather', 'storm']),
  ('hyper', 'Підвищений тиск', '🔺', ['pressure', 'headache', 'dizzy'], ['pressure', 'storm']),
  ('hypo', 'Знижений тиск', '🔻', ['pressure', 'dizzy', 'fatigue'], ['pressure', 'weather']),
  ('migraine', 'Мігрені, головний біль', '🤕', ['headache'], ['pressure', 'weather', 'air']),
  ('joints', 'Суглоби, ревматизм', '🦴', ['joints'], ['weather', 'humid', 'pressure']),
  ('heart', 'Серце', '💓', ['pressure', 'dizzy', 'anxiety'], ['storm', 'pressure']),
  ('sleep', 'Проблеми зі сном', '😴', ['sleep', 'fatigue'], ['moon', 'air']),
  ('anxiety', 'Тривожність, стрес', '😟', ['anxiety', 'irritable', 'sleep'], ['moon', 'storm']),
  ('allergy', 'Алергія (пилок, пил)', '🤧', ['runny', 'eyes', 'breath'], ['pollen', 'dust']),
  ('asthma', 'Астма, чутливі легені', '🫁', ['breath', 'runny'], ['dust', 'pollen', 'air']),
];
const diaryAges = [('<25', 'до 25'), ('25-44', '25–44'), ('45-64', '45–64'), ('65+', '65+')];
const diarySexes = [('f', 'Жінка'), ('m', 'Чоловік')];

/// Спосіб життя (сервер diary.py LIFESTYLE): ключ, питання, варіанти, деталь «Детальніше» для відповідей, крім першої.
const diaryLifestyle = <(String, String, List<(String, String)>, String?)>[
  ('life_smoke', 'Палите?', [('no', 'Ні'), ('some', 'Іноді'), ('daily', 'Щодня')], null),
  ('life_alcohol', 'Алкоголь', [('no', 'Не п\'ю'), ('rare', 'Рідко'), ('week', 'Щотижня'), ('often', 'Часто')], 'x_alcohol'),
  ('life_move', 'Скільки рухаєтесь за день', [('low', 'Мало, сидяча робота'), ('mid', 'Помірно'), ('high', 'Багато, на ногах')], null),
  ('life_sport', 'Спорт, спортзал', [('no', 'Ні'), ('1-2', '1–2 рази на тиждень'), ('3+', '3 і більше')], 'x_sport'),
  ('life_coffee', 'Кава', [('no', 'Не п\'ю'), ('1-2', '1–2 чашки'), ('3+', '3 і більше')], 'x_coffee'),
];

/// Профіль щоденника (сервер GET/PUT `/api/<id>/diary/profile`, приватний для кожної людини).
class DiaryProfile {
  DiaryProfile([Map<String, dynamic>? j]) : j = {...?j};
  final Map<String, dynamic> j;
  List<String> _l(String k) => ((j[k] as List?) ?? const []).map((e) => '$e').toList();

  /// Чи людина вже проходила налаштування.
  bool get done => j['done'] != null;
  String get age => '${j['age'] ?? ''}';
  String get sex => '${j['sex'] ?? ''}';

  /// Календар місячних: відмічені дні 'YYYY-MM-DD' і розрахунок сервера (лише для жінок, приватно).
  List<String> get cycle => ((j['cycle'] as List?) ?? const []).map((e) => '$e').toList();
  DiaryCycle get cycleInfo => DiaryCycle(((j['cycle_info'] as Map?) ?? const {}).cast<String, dynamic>());
  List<String> get conditions => _l('conditions');

  /// Симптоми, які показувати одразу; порожньо — усі.
  List<String> get symptoms => _l('symptoms');
  List<String> get beliefs => _l('beliefs');

  /// Що оцінювати щоразу (і показувати на віджеті): завжди починається з самопочуття.
  List<String> get rate {
    final valid = {'well', 'mood', for (final s in diaryScores) s.$1};
    final r = j.containsKey('rate') ? _l('rate').where(valid.contains).toList() : ['well', 'mood'];
    return ['well', ...r.where((k) => k != 'well')].take(diaryRateMax).toList();
  }

  List<String> get trackOff => _l('track_off');
  List<String> get trackOn => _l('track_on');

  /// Які групи фактично не аналізуються (сервер off_eff; без нього — рахуємо так само).
  List<String> get offEff => j.containsKey('off_eff')
      ? _l('off_eff')
      : [
          ...trackOff,
          for (final g in diaryOptInTrack)
            if (!trackOn.contains(g) && !trackOff.contains(g) && !diaryAllergyWanted(conditions, beliefs)) g,
        ];
  bool get askWhy => j['ask_why'] != false;
  bool get askPlace => j['ask_place'] != false;

  /// Нагадати відмітитись, якщо записів не було [remindH] годин (вмикає сама людина).
  bool get remind => j['remind'] == true;
  int get remindH => (j['remind_h'] as num?)?.toInt() ?? 24;

  /// Режим роботи: active — стежить за всім і питає детально; proactive — питає лише про обране;
  /// passive — нічого не питає, лише аналізує записи; off — нічого не відстежує, лише поради на день.
  String get mode {
    final m = '${j['mode'] ?? ''}';
    if (diaryModes.any((x) => x.$1 == m)) return m;
    return j['smart'] == true ? 'proactive' : 'passive';
  }

  /// Розумні питання (буря, падіння тиску, повня, підозри з записів) — в активному й проактивному режимах.
  bool get smart => mode == 'active' || mode == 'proactive';

  /// Попередження (магнітна буря, імовірний ризик для вас, повітря не в нормі) — раз на день, за замовчуванням увімкнено.
  bool get warn => j['warn'] != false;

  /// Звіт сповіщенням: off | day (щовечора) | week | month.
  String get report => '${j['report'] ?? 'off'}';

  String life(String key) => '${j[key] ?? ''}';

  /// «Як ви?» у звичні години (сповіщення з відміткою одним дотиком); порожньо — вимкнено.
  List<int> get checkins => ((j['checkins'] as List?) ?? const []).map((e) => (e as num).toInt()).toList();

  /// Свої ліки й заняття: (ключ m_u1|a_u1, назва, емодзі).
  List<(String, String, String)> get own => [
        for (final x in (j['own'] as List?) ?? const [])
          if (x is Map && '${x['key'] ?? ''}'.isNotEmpty) ('${x['key']}', '${x['name'] ?? ''}', '${x['emoji'] ?? ''}'),
      ];

  /// Ліки й заняття для чипів: стандартні + свої.
  List<(String, String, String)> get meds => [...diaryMeds, for (final o in own) if (o.$1.startsWith('m_')) o];
  List<(String, String, String)> get acts => [...diaryActivities, for (final o in own) if (o.$1.startsWith('a_')) o];

  Map<String, dynamic> toJson() => {
        ...(Map.of(j)
          ..remove('done')
          ..remove('off_eff')),
        'age': age,
        'sex': sex,
        'conditions': conditions,
        'rate': rate,
        'symptoms': symptoms,
        'beliefs': beliefs,
        'track_off': trackOff,
        'extras': _l('extras'),
        'ask_why': askWhy,
        'ask_place': askPlace,
        'remind': remind,
        'mode': mode,
        'smart': smart,
        'warn': warn,
        'remind_h': remindH,
        'report': report,
      };
}

/// Прогноз на сьогодні (/diary/today): що може вплинути і на що прислухатися.
class DiaryRisk {
  DiaryRisk(this.j);
  final Map<String, dynamic> j;
  String get key => '${j['key'] ?? ''}';
  String get emoji => '${j['emoji'] ?? ''}';
  String get what => '${j['what'] ?? ''}';
  String get text => '${j['text'] ?? ''}';
  String get tip => '${j['tip'] ?? ''}';
  String get why => '${j['why'] ?? ''}';

  /// 1 можливо, 2 імовірно, 3 дуже імовірно.
  int get level => (j['level'] as num?)?.toInt() ?? 1;
  bool get personal => j['personal'] == true;

  /// Ваша чутливість до цієї умови з записів, % (null — ще не відомо).
  int? get sens => (j['sens'] as num?)?.toInt();

  /// Шкала норми: значення зараз, зони норма/помірно/погано, наскільки поза нормою (null — без числа, напр. Місяць).
  DiaryGauge? get gauge => j['gauge'] is Map ? DiaryGauge((j['gauge'] as Map).cast<String, dynamic>()) : null;
  List<String> get symptoms => ((j['symptoms'] as List?) ?? const []).map((e) => '$e').toList();
}

/// Розрахунок циклу: середня тривалість, прогноз наступних місячних і днів овуляції.
class DiaryCycle {
  DiaryCycle(this.j);
  final Map<String, dynamic> j;
  int get len => (j['len'] as num?)?.toInt() ?? 28;
  int get period => (j['period'] as num?)?.toInt() ?? 5;

  /// true — тривалість уже порахована з відмічених циклів, false — поки типова (28).
  bool get known => j['known'] == true;
  DateTime? _d(Object? v) => v == null ? null : DateTime.tryParse('$v');
  DateTime? get next => _d(j['next']);
  DateTime? get nextEnd => _d(j['next_end']);
  List<DateTime> get ovul => ((j['ovul'] as List?) ?? const []).map((e) => DateTime.parse('$e')).toList();
}

class DiaryGauge {
  DiaryGauge(this.j);
  final Map<String, dynamic> j;
  String get label => '${j['label'] ?? ''}';
  double get value => (j['value'] as num?)?.toDouble() ?? 0;
  String get text => '${j['text'] ?? ''}';
  double get min => (j['min'] as num?)?.toDouble() ?? 0;
  double get max => (j['max'] as num?)?.toDouble() ?? 1;

  /// good | warn | bad — у якій зоні зараз.
  String get zone => '${j['zone'] ?? 'good'}';
  String get normText => '${j['norm_text'] ?? ''}';
  String get dev => '${j['dev'] ?? ''}';
  List<(double, double, String)> get zones => ((j['zones'] as List?) ?? const []).map((z) {
        final l = z as List;
        return ((l[0] as num).toDouble(), (l[1] as num).toDouble(), '${l[2]}');
      }).toList();
}

class DiaryToday {
  DiaryToday(this.j);
  final Map<String, dynamic> j;
  String get summary => '${j['summary'] ?? ''}';
  List<DiaryRisk> get risks =>
      ((j['risks'] as List?) ?? const []).map((e) => DiaryRisk((e as Map).cast<String, dynamic>())).toList();
  List<String> get watch => ((j['watch'] as List?) ?? const []).map((e) => '$e').toList();
  List<DiaryBodyItem> get body => ((((j['body'] as Map?)?['items']) as List?) ?? const [])
      .map((e) => DiaryBodyItem((e as Map).cast<String, dynamic>()))
      .toList();
  List<DiaryAdvice> get advice => diaryAdviceList(j['advice']);

  /// Що людина відстежує (сон, головний біль…) і що зараз теоретично може це порушити.
  List<(String, List<String>, String)> get focus => ((j['focus'] as List?) ?? const []).map((e) {
        final m = (e as Map).cast<String, dynamic>();
        return ('${m['name'] ?? ''}', ((m['causes'] as List?) ?? const []).map((x) => '$x').toList(), '${m['hint'] ?? ''}');
      }).toList();

  /// Рядок для віджета: головні ризики і на що звернути увагу.
  /// «🧲 Магнітна буря (Kp 6) · стежте: тиск, головний біль»; порожньо — нічого особливого.
  String widgetLine() {
    final rs = risks.take(2).toList();
    if (rs.isEmpty) return '';
    String cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
    final head = rs.map((r) => '${r.emoji} ${cap(r.what)}').join(' · ');
    final syms = <String>[];
    for (final r in rs) {
      for (final s in r.symptoms) {
        if (!syms.contains(s)) syms.add(s);
      }
    }
    final names = syms.take(3).map((k) => diaryScale(k).$1.toLowerCase()).join(', ');
    return names.isEmpty ? head : '$head · стежте: $names';
  }

  /// Найвищий рівень (0 — нічого) — для кольору рядка у віджеті.
  int get top => risks.isEmpty ? 0 : risks.map((r) => r.level).reduce((a, b) => a > b ? a : b);
}

/// Симптом і що з поточних умов могло його спричинити (сухе повітря → очі).
class DiaryMaybe {
  DiaryMaybe(this.j);
  final Map<String, dynamic> j;
  String get name => '${j['name'] ?? ''}';
  String get hint => '${j['hint'] ?? ''}';
  List<DiaryRisk> get causes =>
      ((j['causes'] as List?) ?? const []).map((e) => DiaryRisk((e as Map).cast<String, dynamic>())).toList();
}

/// «Зараз магнітна буря. Як ви?» / «Перевіримо здогадку» — від сервера (/diary/nudge).
class DiaryNudge {
  DiaryNudge(this.j);
  final Map<String, dynamic> j;
  String get id => '${j['id'] ?? ''}';
  String get title => '${j['title'] ?? ''}';
  String get body => '${j['body'] ?? ''}';

  /// suspect — перевірка підозри з записів; explore — з'ясувати чутливість.
  String get kind => '${j['kind'] ?? ''}';

  /// Які шкали запропонувати (обрані + напр. сон, якщо підозра про сон).
  List<String> get keys => ((j['keys'] as List?) ?? const []).map((e) => '$e').toList();
}

class DiaryBelief {
  DiaryBelief(this.j);
  final Map<String, dynamic> j;
  String get key => '${j['key'] ?? ''}';

  /// yes | maybe | no | no_data | wait | off
  String get verdict => '${j['verdict'] ?? ''}';
  String get text => '${j['text'] ?? ''}';
}

bool diaryLow(int? well, int? mood, [Map<String, int> scores = const {}]) =>
    (well != null && well < diaryAskBelow) ||
    (mood != null && mood < diaryAskBelow) ||
    scores.values.any((v) => v < diaryAskBelow);

/// Шкали оцінок 1–5 (5 — добре), сервер diary.py SCORE_ITEMS. Людина сама обирає в налаштуваннях,
/// що оцінювати щоразу (загальне самопочуття — завжди), і саме ці шкали показує віджет.
const diaryPainWords = ['', 'Дуже сильно', 'Сильно', 'Помірно', 'Ледь', 'Немає'];
const diaryQualityWords = ['', 'Жахливо', 'Погано', 'Так собі', 'Добре', 'Чудово'];
const diaryScores = [
  ('headache', 'Головний біль', '🤕', diaryPainWords),
  ('sleep', 'Сон', '😴', diaryQualityWords),
  ('pressure', 'Тиск, серцебиття', '💓', diaryPainWords),
  ('joints', 'Суглоби', '🦴', diaryPainWords),
  ('fatigue', 'Втома', '🥱', diaryPainWords),
  ('anxiety', 'Тривога', '😟', diaryPainWords),
  ('dizzy', 'Запаморочення', '💫', diaryPainWords),
  ('irritable', 'Дратівливість', '😤', diaryPainWords),
  ('runny', 'Нежить, чхання', '🤧', diaryPainWords),
  ('eyes', 'Очі (свербіж, сльози)', '👁️', diaryPainWords),
  ('breath', 'Дихання, кашель', '😮‍💨', diaryPainWords),
];
const diaryRateMax = 6;

/// З якої оцінки шкала вважається симптомом (як на сервері: сон, втома, дратівливість — від «погано»).
int diaryScoreThreshold(String key) => const {'sleep', 'fatigue', 'irritable'}.contains(key) ? 2 : 3;

/// Назва, емодзі й слова шкали (well, mood або ключ із [diaryScores]).
(String, String, List<String>) diaryScale(String key) {
  if (key == 'well') return ('Самопочуття', '🙂', diaryWords);
  if (key == 'mood') return ('Настрій', '💜', diaryWords);
  for (final s in diaryScores) {
    if (s.$1 == key) return (s.$2, s.$3, s.$4);
  }
  return (key, '', diaryWords);
}

String symptomLabel(String k) {
  final own = diaryOwnNames[k];
  if (own != null) return '${own.$2} ${own.$1}'.trim();
  for (final s in [...diarySymptoms, ...diaryCauses, ...diaryPlaces, ...diaryExtras, ...diaryDurations, ...diaryMeds, ...diaryActivities]) {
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

  /// Лише у відповіді на новий запис: «може бути пов'язано» для відмічених симптомів.
  List<DiaryMaybe> get maybe =>
      ((j['maybe'] as List?) ?? const []).map((e) => DiaryMaybe((e as Map).cast<String, dynamic>())).toList();
  String get note => '${j['note'] ?? ''}';
  String get person => '${j['person'] ?? ''}';
  Map<String, int> get scores =>
      ((j['scores'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', (v as num).toInt()));
  Map<String, dynamic> get f => ((j['factors'] as Map?) ?? const {}).cast<String, dynamic>();
  bool get pending => j['pending'] == true;

  /// Погано, а причину/місце ще не вказали — можна один раз ненав'язливо спитати.
  bool get needsAsk => diaryLow(well, mood, scores) && !tags.any((t) => t.startsWith('c_') || t.startsWith('p_'));
}

class DiaryFinding {
  DiaryFinding(this.j);
  final Map<String, dynamic> j;
  String get text => '${j['text'] ?? ''}';
  String get strength => '${j['strength'] ?? 'weak'}';
  String get strengthText => '${j['strength_text'] ?? ''}';
  int get n => (j['n'] as num?)?.toInt() ?? 0;
}

/// Режими роботи щоденника: (ключ, назва, емодзі, пояснення).
const diaryModes = [
  ('active', 'Активний', '🔎',
      'Стежить за всім: питає під час кожної особливої умови (буря, тиск, Місяць, повітря, пилок) і перевіряє підозри.'),
  ('proactive', 'Проактивний', '🎯',
      'Питає лише про те, що ви обрали відстежувати (ваші шкали, симптоми, здогадки). Решту аналізує мовчки.'),
  ('passive', 'Пасивний', '📝',
      'Нічого не питає. Лише аналізує те, що ви самі записали, і показує, що може порушувати ваш сон, тиск тощо.'),
  ('off', 'Вимкнено', '💤', 'Нічого не відстежує й не аналізує — лише загальний прогноз і поради на день.'),
];

/// Чутливість до умови з ваших записів (розширений звіт).
class DiarySens {
  DiarySens(this.j);
  final Map<String, dynamic> j;
  String get key => '${j['key'] ?? ''}';
  String get name => '${j['name'] ?? ''}';
  String get emoji => '${j['emoji'] ?? ''}';
  String get text => '${j['text'] ?? ''}';

  /// yes — впливає, no — не впливає (прибрано з прогнозу), maybe — ще не ясно, unknown — мало даних.
  String get verdict => '${j['verdict'] ?? 'unknown'}';

  /// Наскільки частіше погано під час умови, ніж зазвичай, 0–100 %.
  int? get sens => (j['sens'] as num?)?.toInt();
  int get nIn => (j['n_in'] as num?)?.toInt() ?? 0;
  int get need => (j['need'] as num?)?.toInt() ?? 6;

  /// % поганих записів під час умови і в інші дні.
  int? get pIn => (j['p_in'] as num?)?.toInt();
  int? get pOut => (j['p_out'] as num?)?.toInt();
}

class DiaryInsights {
  DiaryInsights(this.j);
  final Map<String, dynamic> j;
  int get n => (j['n'] as num?)?.toInt() ?? 0;
  int get need => (j['need'] as num?)?.toInt() ?? 14;

  /// Днів із записами і скільки треба до перших висновків (~2 тижні; старий сервер — лише записи).
  int get days => (j['days'] as num?)?.toInt() ?? n;
  int get needDays => (j['need_days'] as num?)?.toInt() ?? need;
  bool get ready => j['ready'] == true;
  int get tested => (j['tested'] as num?)?.toInt() ?? 0;
  double? get avgWell => ((j['summary'] as Map?)?['well'] as num?)?.toDouble();
  double? get avgMood => ((j['summary'] as Map?)?['mood'] as num?)?.toDouble();
  String get causesText => '${j['causes_text'] ?? ''}';
  List<DiaryBelief> get beliefs =>
      ((j['beliefs'] as List?) ?? const []).map((e) => DiaryBelief((e as Map).cast<String, dynamic>())).toList();
  List<DiarySens> get sens =>
      ((j['sens'] as List?) ?? const []).map((e) => DiarySens((e as Map).cast<String, dynamic>())).toList();
  List<DiaryFinding> get findings =>
      ((j['findings'] as List?) ?? const []).map((e) => DiaryFinding((e as Map).cast<String, dynamic>())).toList();

  /// Поради з власних висновків (або загальні, поки висновків немає).
  List<DiaryAdvice> get advice => diaryAdviceList(j['advice']);

  /// Сон і пульс спокою: з чим пов'язані (браслет). null — браслета немає або старий сервер.
  DiaryBodyLinks? get body => j['body'] is Map ? DiaryBodyLinks((j['body'] as Map).cast<String, dynamic>()) : null;
}

List<DiaryAdvice> diaryAdviceList(Object? v) =>
    ((v as List?) ?? const []).map((e) => DiaryAdvice((e as Map).cast<String, dynamic>())).toList();

/// Порада: що робити (з порогом із ваших даних) і чому (висновок, на якому вона стоїть).
class DiaryAdvice {
  DiaryAdvice(this.j);
  final Map<String, dynamic> j;
  String get key => '${j['key'] ?? ''}';
  String get emoji => '${j['emoji'] ?? ''}';
  String get title => '${j['title'] ?? ''}';
  String get text => '${j['text'] ?? ''}';
  String get why => '${j['why'] ?? ''}';
  String get strengthText => '${j['strength_text'] ?? ''}';
  bool get general => j['general'] == true;

  /// Кнопка під порадою: 'warn' — увімкнути попередження (сервер дає її, лише коли вони вимкнені).
  String get action => '${(j['action'] as Map?)?['key'] ?? ''}';
  String get actionLabel => '${(j['action'] as Map?)?['label'] ?? ''}';
}

class DiaryBodyLinks {
  DiaryBodyLinks(this.j);
  final Map<String, dynamic> j;
  int get n => (j['n'] as num?)?.toInt() ?? 0;
  int get need => (j['need'] as num?)?.toInt() ?? 14;
  bool get ready => j['ready'] == true;
  List<DiaryFinding> get links =>
      ((j['links'] as List?) ?? const []).map((e) => DiaryFinding((e as Map).cast<String, dynamic>())).toList();
}

/// Браслет сьогодні відносно вашої норми: плитки сон / пульс спокою / кроки вчора.
class DiaryBodyItem {
  DiaryBodyItem(this.j);
  final Map<String, dynamic> j;
  String get emoji => '${j['emoji'] ?? ''}';
  String get label => '${j['label'] ?? ''}';
  String get text => '${j['text'] ?? ''}';
  String get norm => '${j['norm'] ?? ''}';
  String get note => '${j['note'] ?? ''}';

  /// good | warn | bad
  String get zone => '${j['zone'] ?? 'good'}';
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
    if (x == null) throw DiaryException('Щоденник працює через сервер — підключіть його: Налаштування › Додаток › Підключення');
    final u = x.$1.replace(path: path.replaceAll('{dev}', x.$3), queryParameters: q);
    final rq = http.Request(method, u)..headers.addAll(x.$2);
    if (body != null) rq.body = jsonEncode(body);
    final r = await http.Response.fromStream(await rq.send().timeout(const Duration(seconds: 30)));
    if (r.statusCode == 404 && path.contains('diary')) throw DiaryException('Сервер ще не вміє щоденник — оновіть його (Налаштування › Додаток › Оновлення)');
    if (r.statusCode == 401) throw DiaryException('Сервер не прийняв пароль');
    if (r.statusCode == 403) throw DiaryException('Немає доступу до цього щоденника');
    if (r.statusCode != 200) throw DiaryException('Сервер: HTTP ${r.statusCode} ${r.body.length < 120 ? r.body : ''}');
    return r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
  }

  static const profileKey = 'diary_profile';

  /// Профіль з телефону (останній отриманий із сервера) — для фону й без мережі.
  static Future<DiaryProfile> cachedProfile() async {
    final s = (await SharedPreferences.getInstance()).getString(profileKey);
    if (s == null || s.isEmpty) return DiaryProfile();
    try {
      final p = DiaryProfile((jsonDecode(s) as Map).cast<String, dynamic>());
      _ownNames(p);
      return p;
    } catch (_) {
      return DiaryProfile();
    }
  }

  /// Звіт для лікаря: тимчасове посилання (1 год) — відкривається в браузері, «Друк → Зберегти як PDF».
  static Future<Uri> reportLink({int days = 30}) async {
    final x = await ctx();
    if (x == null) throw DiaryException('Щоденник працює через сервер — підключіть його');
    final n = await myName();
    final r = await _req('POST', '/api/{dev}/diary/report_link', q: {'days': '$days', 'person': ?(n.isEmpty ? null : n)});
    final path = '${(r as Map?)?['path'] ?? ''}';
    if (path.isEmpty) throw DiaryException('Сервер ще не вміє звіт — оновіть його');
    return x.$1.replace(path: path, queryParameters: null);
  }

  /// Дані браслета по днях → сервер (сон, кроки, пульс спокою).
  static Future<int> saveHealth(List<Map<String, dynamic>> days) async {
    if (days.isEmpty) return 0;
    final n = await myName();
    final r = await _req('PUT', '/api/{dev}/diary/health', body: {'days': days, 'person': n});
    return ((r as Map?)?['n'] as num?)?.toInt() ?? 0;
  }

  /// Що з браслета вже є на сервері (саме це бере аналіз): {day: {sleep_h, steps, rhr}}.
  static Future<Map<String, dynamic>> healthOnServer() async {
    final n = await myName();
    final r = await _req('GET', '/api/{dev}/diary/health', q: {'person': ?(n.isEmpty ? null : n)});
    return (((r as Map?)?['days'] as Map?) ?? const {}).cast<String, dynamic>();
  }

  static Future<void> _cacheProfile(DiaryProfile p) async {
    _ownNames(p);
    await (await SharedPreferences.getInstance()).setString(profileKey, jsonEncode(p.j));
  }

  static void _ownNames(DiaryProfile p) {
    diaryOwnNames
      ..clear()
      ..addAll({for (final o in p.own) o.$1: (o.$2, o.$3)});
  }

  /// Свій профіль із сервера (без акаунтів — за іменем «Хто»); без зв'язку — з телефону.
  static Future<DiaryProfile> profile() async {
    try {
      final n = await myName();
      final r = await _req('GET', '/api/{dev}/diary/profile', q: {'person': ?(n.isEmpty ? null : n)});
      final p = DiaryProfile(((r as Map?) ?? const {}).cast<String, dynamic>());
      await _cacheProfile(p);
      return p;
    } catch (e) {
      debugPrint('[diary] profile: $e');
      return cachedProfile();
    }
  }

  /// Зберегти дні місячних; повертає профіль із новим розрахунком.
  static Future<DiaryProfile> saveCycle(DiaryProfile p, List<String> days) async {
    final n = await myName();
    final r = await _req('PUT', '/api/{dev}/diary/cycle', body: {'days': days}, q: {'person': ?(n.isEmpty ? null : n)});
    final m = ((r as Map?) ?? const {}).cast<String, dynamic>();
    final out = DiaryProfile({...p.j, 'cycle': m['cycle'] ?? days, 'cycle_info': m['cycle_info'] ?? const {}});
    await _cacheProfile(out);
    return out;
  }

  static Future<DiaryProfile> saveProfile(DiaryProfile p) async {
    final n = await myName();
    final r = await _req('PUT', '/api/{dev}/diary/profile', body: p.toJson(), q: {'person': ?(n.isEmpty ? null : n)});
    final out = DiaryProfile(((r as Map?) ?? p.j).cast<String, dynamic>());
    await _cacheProfile(out);
    return out;
  }

  /// Прогноз самопочуття на сьогодні.
  static Future<DiaryToday> today() async {
    final n = await myName();
    final r = await _req('GET', '/api/{dev}/diary/today', q: {'person': ?(n.isEmpty ? null : n)});
    return DiaryToday(((r as Map?) ?? const {}).cast<String, dynamic>());
  }

  /// Розумне питання від сервера (null — зараз не треба питати).
  static Future<DiaryNudge?> nudge() async {
    final n = await myName();
    final r = await _req('GET', '/api/{dev}/diary/nudge', q: {'person': ?(n.isEmpty ? null : n)});
    final j = ((r as Map?) ?? const {}).cast<String, dynamic>();
    return j['ask'] == true ? DiaryNudge(j) : null;
  }

  /// Чи людина вже налаштувала щоденник (для банера на Головній / у щоденнику).
  static Future<bool> setupDone() async => (await cachedProfile()).done;

  static Future<String> myName() async => (await SharedPreferences.getInstance()).getString(nameKey) ?? '';

  static Future<DiaryList> list({int days = 60, String? person}) async {
    final j = ((await _req('GET', '/api/{dev}/diary', q: {'days': '$days', 'person': ?person})) as Map)
        .cast<String, dynamic>();
    final es = ((j['entries'] as List?) ?? const []).map((e) => DiaryEntry((e as Map).cast<String, dynamic>())).toList();
    final me = (j['me'] as String?) ?? (person ?? await myName());
    final mine = es.where((e) => e.person == me).toList();
    if (mine.isNotEmpty) await DiaryNudges.sawEntry(mine.last.time);
    await DiaryWidgetSync.saveToday(mine);
    return DiaryList(es, ((j['persons'] as List?) ?? const []).map((e) => '$e').toList(), j['me'] as String?,
        j['person'] as String?);
  }

  static Future<DiaryInsights> insights({String? person}) async => DiaryInsights(
      ((await _req('GET', '/api/{dev}/diary/insights', q: {'days': '365', 'person': ?person})) as Map)
          .cast<String, dynamic>());

  static Map<String, dynamic> body(
      {int? well,
      int? mood,
      Map<String, int> scores = const {},
      List<String> tags = const [],
      String note = '',
      DateTime? at,
      String person = ''}) {
    final t = at ?? DateTime.now();
    return {
      'well': well,
      'mood': mood,
      'scores': scores,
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
  /// Змінити свій запис (уточнення причини або редагування). Не задане — лишається як було.
  static Future<void> update(DiaryEntry e,
          {List<String>? tags,
          int? well,
          int? mood,
          bool clearWell = false,
          bool clearMood = false,
          Map<String, int>? scores,
          String? note,
          DateTime? at}) async =>
      _req('PUT', '/api/{dev}/diary/${e.id}', body: {
        'well': clearWell ? null : (well ?? e.well),
        'mood': clearMood ? null : (mood ?? e.mood),
        'scores': scores ?? e.scores,
        'tags': tags ?? e.tags,
        'note': note ?? e.note,
        'person': e.person,
        'ts': (at ?? e.time).millisecondsSinceEpoch ~/ 1000,
        'tz': (e.j['tz'] as num?)?.toInt() ?? e.time.timeZoneOffset.inMinutes,
      });

  /// «Почати заново»: скинути анкету і, якщо [entries], видалити всі свої записи (на сервері — лише власні).
  static Future<int> reset({bool entries = false}) async {
    final r = await _req('POST', '/api/{dev}/diary/reset', body: {'person': await myName(), 'profile': true, 'entries': entries});
    final p = await SharedPreferences.getInstance();
    await p.remove(profileKey);
    if (entries) {
      await p.remove(askedKey);
      await p.remove(DiaryNudges.lastEntryKey);
      await p.remove(_queueKey);
      await DiaryWidgetSync.saveToday(const []);
    }
    await DiaryWidgetSync.push();
    return ((r as Map?)?['deleted'] as num?)?.toInt() ?? 0;
  }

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
    await DiaryNudges.sawEntry(DateTime.now());
    if (kIsWeb || r is! Map) return;
    final t = DateTime.fromMillisecondsSinceEpoch(((b['ts'] as num?) ?? 0).toInt() * 1000);
    final w = b['well'] as int?, m = b['mood'] as int?;
    final sc = ((b['scores'] as Map?) ?? const {}).values.whereType<int>();
    final face = diaryFaces[w ?? m ?? (sc.isEmpty ? 0 : sc.first)];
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

/// Віджет «Як ви?» (DiaryWidget.kt): смужки оцінок за сьогодні + ліки; тап — вікно з повзунками
/// (DiaryQuickActivity.kt). Kotlin сам відправляє POST на сервер (d_url, d_auth), без мережі — пише в d_queue.
class DiaryWidgetSync {
  static const android = 'com.akustik13.airstation_app.DiaryWidget';

  /// Смужки віджета: останні оцінки кожної шкали за сьогодні → d_today {"well":4,"headache":5,"t":ms}.
  static Map<String, int> todayValues(List<DiaryEntry> mine, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final day = DateTime(n.year, n.month, n.day);
    final out = <String, int>{};
    for (final e in mine.where((e) => !e.time.isBefore(day))) {
      if (e.well != null) out['well'] = e.well!;
      if (e.mood != null) out['mood'] = e.mood!;
      out.addAll(e.scores);
    }
    return out;
  }

  /// Ліки за сьогодні для віджета → d_meds_day {"day":"2026-12-20","items":[{"k","e","n","t"}]}, за часом.
  static Map<String, dynamic> todayMeds(List<DiaryEntry> mine, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final day = DateTime(n.year, n.month, n.day);
    String two(int x) => x.toString().padLeft(2, '0');
    final items = <Map<String, dynamic>>[];
    final list = [...mine.where((e) => !e.time.isBefore(day))]..sort((a, b) => a.time.compareTo(b.time));
    for (final e in list) {
      final own = [for (final o in diaryOwnNames.entries) if (o.key.startsWith('m_')) (o.key, o.value.$1, o.value.$2)];
      for (final m in [...diaryMeds, ...own].where((m) => e.tags.contains(m.$1))) {
        items.add({'k': m.$1, 'e': m.$3, 'n': m.$2, 't': '${two(e.time.hour)}:${two(e.time.minute)}'});
      }
    }
    return {'day': '${day.year}-${two(day.month)}-${two(day.day)}', 'items': items};
  }

  static Future<void> saveToday(List<DiaryEntry> mine) async {
    if (kIsWeb) return;
    final v = todayValues(mine);
    try {
      await HomeWidget.saveWidgetData<String>(
          'd_today', v.isEmpty ? '' : jsonEncode({...v, 't': DateTime.now().millisecondsSinceEpoch}));
      await HomeWidget.saveWidgetData<String>('d_meds_day', jsonEncode(todayMeds(mine)));
    } catch (_) {}
  }

  static const riskAtKey = 'diary_risk_at';

  /// Рядок ризиків дня у віджет (d_risk, d_risk_lvl). Свіжий прогноз — не частіше, ніж раз на годину.
  static Future<void> saveRisk(DiaryToday? d) async {
    if (kIsWeb) return;
    final p = await SharedPreferences.getInstance();
    final on = p.getBool('wp_diary_risks') ?? true;
    try {
      await HomeWidget.saveWidgetData<String>('d_risk', on && d != null ? d.widgetLine() : '');
      await HomeWidget.saveWidgetData<String>('d_risk_lvl', '${d?.top ?? 0}');
    } catch (_) {}
    if (d != null) await p.setInt(riskAtKey, DateTime.now().millisecondsSinceEpoch);
  }

  static Future<void> _refreshRisk({bool force = false}) async {
    final p = await SharedPreferences.getInstance();
    if (!(p.getBool('wp_diary_risks') ?? true)) return saveRisk(null);
    final at = p.getInt(riskAtKey) ?? 0;
    if (!force && DateTime.now().millisecondsSinceEpoch - at < 3600 * 1000) return;
    if (!await Diary.configured()) return;
    try {
      await saveRisk(await Diary.today());
    } catch (e) {
      debugPrint('[diary] risk: $e');
    }
  }

  static Future<void> push({String? tip, bool refreshRisk = false}) async {
    if (kIsWeb) return;
    try {
      await _refreshRisk(force: refreshRisk);
      final x = await Diary.ctx();
      final name = await Diary.myName();
      await HomeWidget.saveWidgetData<String>(
          'd_url', x == null ? '' : x.$1.replace(path: '/api/${x.$3}/diary').toString());
      await HomeWidget.saveWidgetData<String>('d_auth', x?.$2['Authorization'] ?? '');
      await HomeWidget.saveWidgetData<String>('d_person', name);
      // рядки віджета = шкали з профілю (самопочуття + обране людиною)
      final rows = (await Diary.cachedProfile()).rate;
      await HomeWidget.saveWidgetData<String>('d_rows', rows.join(','));
      for (var i = 0; i < rows.length; i++) {
        final sc = diaryScale(rows[i]);
        await HomeWidget.saveWidgetData<String>('d_l$i', '${sc.$2} ${sc.$1}');
      }
      // ліки для вікна віджета: «m_pain|💊|Від болю»
      final prof = await Diary.cachedProfile();
      await HomeWidget.saveWidgetData<String>('d_meds_list', [for (final m in prof.meds) '${m.$1}|${m.$3}|${m.$2}'].join('\n'));
      await HomeWidget.saveWidgetData<String>(
          'd_acts_list', [for (final m in prof.acts) '${m.$1}|${m.$3}|${m.$2}'].join('\n'));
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
      await DiaryNudges.run();
    } catch (e) {
      debugPrint('[diary] bg: $e');
    }
  }

  static String tipText(DiaryInsights ins) {
    if (!ins.ready) return 'Днів спостережень: ${ins.days} з ${ins.needDays} — далі покажу закономірності';
    final f = ins.findings.where((f) => f.strength != 'weak').toList();
    if (f.isEmpty) return 'Записів: ${ins.n}. Помітних закономірностей поки немає';
    return f.first.text;
  }
}

/// Проактивний режим (вмикає сама людина в налаштуваннях щоденника):
/// нагадування, якщо давно не було записів, і звіт раз на тиждень/місяць.
/// Працює у фоні разом з оновленням віджетів (~15 хв), лише вдень і не частіше, ніж задано.
class DiaryNudges {
  static const lastEntryKey = 'diary_last_entry_ms';
  static const lastRemindKey = 'diary_remind_at';
  static const lastReportKey = 'diary_report_at';
  static const smartAtKey = 'diary_smart_at', smartIdsKey = 'diary_smart_ids';

  /// Розумні питання не частіше, ніж раз на 3 год, і кожне — один раз.
  static const smartGap = Duration(hours: 3);
  static const dayFrom = 9, dayTo = 21;

  static Future<void> sawEntry(DateTime t) async {
    final p = await SharedPreferences.getInstance();
    if (t.millisecondsSinceEpoch > (p.getInt(lastEntryKey) ?? 0)) await p.setInt(lastEntryKey, t.millisecondsSinceEpoch);
  }

  /// Час останнього запису: з додатку або з віджета (Kotlin пише d_last_ms).
  static Future<int> _lastEntry(SharedPreferences p) async {
    var t = p.getInt(lastEntryKey) ?? 0;
    if (!kIsWeb) {
      try {
        final w = await HomeWidget.getWidgetData<int>('d_last_ms', defaultValue: 0) ?? 0;
        if (w > t) t = w;
      } catch (_) {}
    }
    return t;
  }

  /// Чи пора нагадати: давно немає записів, вдень, і після минулого нагадування теж минуло [hours].
  static bool remindDue({required DateTime now, required int lastEntryMs, required int lastRemindMs, required int hours}) {
    if (now.hour < dayFrom || now.hour >= dayTo || lastEntryMs == 0) return false;
    final gap = Duration(hours: hours).inMilliseconds;
    final n = now.millisecondsSinceEpoch;
    return n - lastEntryMs >= gap && n - lastRemindMs >= gap;
  }

  /// Чи пора звіт: тиждень/місяць від минулого (перший — через період після ввімкнення).
  static bool reportDue({required DateTime now, required String mode, required int lastReportMs}) {
    if (mode == 'day') {
      // щовечора о 20–22, раз на день
      final last = DateTime.fromMillisecondsSinceEpoch(lastReportMs);
      return now.hour >= 20 && now.hour < 22 && !DateUtils.isSameDay(last, now);
    }
    if (mode != 'week' && mode != 'month') return false;
    if (now.hour < dayFrom || now.hour >= dayTo) return false;
    final days = mode == 'week' ? 7 : 30;
    return now.millisecondsSinceEpoch - lastReportMs >= Duration(days: days).inMilliseconds - 3600 * 1000;
  }

  static Future<void> run({DateTime? now}) async {
    final t = now ?? DateTime.now();
    final p = await SharedPreferences.getInstance();
    final prof = await Diary.cachedProfile();
    if (prof.remind && prof.mode != 'off') {
      final last = await _lastEntry(p);
      if (last == 0) await sawEntry(t); // ще не бачили записів — відлік з цього моменту
      if (remindDue(now: t, lastEntryMs: last, lastRemindMs: p.getInt(lastRemindKey) ?? 0, hours: prof.remindH)) {
        await p.setInt(lastRemindKey, t.millisecondsSinceEpoch);
        final rows = prof.rate.map((k) => diaryScale(k).$1.toLowerCase()).join(', ');
        await Alerts.notify(7700, 'Як ви сьогодні?', 'Відмітьте за кілька секунд: $rows. Так закономірності знайдуться швидше.',
            channel: 'diary', payload: 'diary_quick', actions: DiaryCheckin.actions());
      }
    }
    if (prof.checkins.isNotEmpty && prof.mode != 'off') {
      await DiaryCheckin.maybe(p, t, prof.checkins, lastEntryMs: await _lastEntry(p));
    }
    if (prof.warn) await _warn(p, t);
    if (prof.smart) await _smart(p, t);
    if (prof.report == 'off') return;
    final lastRep = p.getInt(lastReportKey);
    if (lastRep == null) {
      await p.setInt(lastReportKey, t.millisecondsSinceEpoch); // перший звіт — через тиждень/місяць
      return;
    }
    if (!reportDue(now: t, mode: prof.report, lastReportMs: lastRep) || !await Diary.configured()) return;
    final days = switch (prof.report) { 'day' => 1, 'week' => 7, _ => 30 };
    final name = await Diary.myName();
    final l = await Diary.list(days: days * 2, person: name.isEmpty ? null : name);
    final ins = await Diary.insights(person: name.isEmpty ? null : name);
    var (title, body) = reportText(l.entries, ins, days: days, now: t, rate: prof.rate);
    if (days == 1) {
      try {
        final td = await Diary.today();
        final tip = td.advice.isEmpty ? '' : ' 💡 ${td.advice.first.title}: ${td.advice.first.text}';
        body = '${td.summary} $body$tip';
      } catch (_) {}
    }
    await p.setInt(lastReportKey, t.millisecondsSinceEpoch);
    await Alerts.notify(7701, title, body, channel: 'diary', payload: 'diary');
  }

  static const warnIdsKey = 'diary_warn_ids';
  static const lastingKey = 'diary_warn_lasting';

  /// Тривалі умови (як на сервері): про них не щодня.
  static const lasting = {'dry'};

  static String _ymd(DateTime t) => DateUtils.dateOnly(t).toIso8601String().substring(0, 10);

  static bool lastingFresh(Map<String, dynamic> told, String key, int lvl, DateTime now) {
    // рівень 3 тут не «критично сухо», а «імовірно саме для вас» (профіль + записи), тож винятку для нього немає:
    // інакше чутливій людині про сухе повітря нагадувало б щодня
    if (!lasting.contains(key)) return true;
    final x = told[key];
    if (x is! Map) return true;
    final day = _ymd(now);
    if (x['day'] == day) return true;
    final seen = '${x['seen'] ?? ''}';
    if (seen.isNotEmpty && seen.compareTo(_ymd(now.subtract(const Duration(days: 1)))) < 0) return true;
    if (lvl > ((x['lvl'] as num?) ?? 0)) return true;
    return '${x['day'] ?? ''}'.compareTo(_ymd(now.subtract(const Duration(days: 7)))) <= 0;
  }

  static Map<String, dynamic> lastingMark(Map<String, dynamic> told, String key, int lvl, DateTime now,
      {required bool said}) {
    if (!lasting.contains(key)) return told;
    final x = Map<String, dynamic>.from((told[key] as Map?) ?? const {});
    x['seen'] = _ymd(now);
    if (said) {
      x['day'] = _ymd(now);
      x['lvl'] = lvl;
    }
    return {...told, key: x};
  }

  /// Які ризики варті сповіщення: магнітна буря завжди, повітря в кімнаті не в нормі — з рівня «імовірно»,
  /// решта — лише «імовірно» і вище саме для цієї людини.
  static bool warnWorthy(DiaryRisk r) =>
      r.key == 'storm' ||
      // задуха, пил, VOC уже мають власні тривоги за порогом (Alerts) — не дублюємо
      (r.level >= 2 &&
          (r.personal || r.key == 'dry' || (!Alerts.enabled && const {'stuffy', 'dust', 'voc', 'iaq'}.contains(r.key))));

  static Future<void> _warn(SharedPreferences p, DateTime t) async {
    if (t.hour < 8 || t.hour >= dayTo || !await Diary.configured()) return;
    DiaryToday? d;
    try {
      d = await Diary.today();
    } catch (e) {
      debugPrint('[diary] today: $e');
      return;
    }
    final day = '${t.year}-${t.month}-${t.day}';
    final seen = p.getStringList(warnIdsKey) ?? const <String>[];
    // тривале (сухо щодня) — раз на тиждень, або коли гірше, або коли поверталось
    var told = <String, dynamic>{};
    try {
      told = (jsonDecode(p.getString(lastingKey) ?? '{}') as Map).cast<String, dynamic>();
    } catch (_) {}
    final fresh = d.risks
        .where((r) => warnWorthy(r) && !seen.contains('$day:${r.key}') && lastingFresh(told, r.key, r.level, t))
        .toList();
    for (final r in d.risks) {
      told = lastingMark(told, r.key, r.level, t, said: fresh.any((x) => x.key == r.key));
    }
    await p.setString(lastingKey, jsonEncode(told));
    if (fresh.isEmpty) return;
    await p.setStringList(warnIdsKey, [
      ...seen.where((s) => s.startsWith(day)),
      for (final r in fresh) '$day:${r.key}',
    ]);
    final r = fresh.first;
    final more = fresh.length > 1 ? ' Також: ${fresh.skip(1).map((x) => x.what).join(', ')}.' : '';
    // порада, а не «імовірно головний біль…» — щоб не налаштовувати на погане (користувач 2026-12-26)
    final tip = r.tip.isEmpty ? '' : '💡 ${r.tip[0].toUpperCase()}${r.tip.substring(1)}.';
    await Alerts.notify(7703, '${r.emoji} ${r.key == 'dry' ? 'Зверніть увагу: ' : 'Сьогодні '}${r.what}', '$tip$more',
        channel: 'diary',
        payload: 'diary_risk:${r.key}',
        actions: const [
          AndroidNotificationAction('dg_more', 'Дізнатись більше', showsUserInterface: true, cancelNotification: true),
        ]);
  }

  static Future<void> _smart(SharedPreferences p, DateTime t) async {
    if (t.hour < dayFrom || t.hour >= dayTo) return;
    if (t.millisecondsSinceEpoch - (p.getInt(smartAtKey) ?? 0) < smartGap.inMilliseconds) return;
    if (!await Diary.configured()) return;
    DiaryNudge? n;
    try {
      n = await Diary.nudge();
    } catch (e) {
      debugPrint('[diary] nudge: $e');
    }
    if (n == null) return;
    final seen = p.getStringList(smartIdsKey) ?? const <String>[];
    if (seen.contains(n.id)) return;
    await p.setStringList(smartIdsKey, [...seen.length > 40 ? seen.sublist(seen.length - 40) : seen, n.id]);
    await p.setInt(smartAtKey, t.millisecondsSinceEpoch);
    // три кнопки — відповіді; тап по самому сповіщенню → смужки з «Дізнатись більше» про цю умову
    final parts = n.id.split(':');
    final k = parts.length > 1 && (parts[0] == 'risk' || parts[0] == 'trg') ? parts[1] : null;
    final risk = k == 'full' || k == 'new' ? 'moon' : k;
    await Alerts.notify(7702, n.title, n.body,
        channel: 'diary', payload: risk == null ? 'diary_quick' : 'diary_quick:$risk', actions: DiaryCheckin.actions());
  }

  /// Текст звіту: скільки записів, середнє за період проти попереднього, частий симптом, головна закономірність.
  static (String, String) reportText(List<DiaryEntry> es, DiaryInsights ins,
      {required int days, required DateTime now, List<String> rate = const ['well']}) {
    final from = now.subtract(Duration(days: days)), prev = now.subtract(Duration(days: days * 2));
    final cur = es.where((e) => e.time.isAfter(from)).toList();
    final old = es.where((e) => e.time.isAfter(prev) && !e.time.isAfter(from)).toList();
    final title = days == 7 ? 'Самопочуття за тиждень' : 'Самопочуття за місяць';
    if (cur.isEmpty) return (title, 'Записів не було. Відмітьтесь сьогодні — це кілька секунд.');
    int? val(DiaryEntry e, String k) => k == 'well' ? e.well : (k == 'mood' ? e.mood : e.scores[k]);
    double? avg(List<DiaryEntry> l, String k) {
      final v = l.map((e) => val(e, k)).whereType<int>().toList();
      return v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;
    }

    String f(double v) => v.toStringAsFixed(1).replaceAll('.', ',');
    final parts = <String>['Записів: ${cur.length}.'];
    for (final k in rate) {
      final a = avg(cur, k);
      if (a == null) continue;
      final b = avg(old, k);
      final trend = b == null ? '' : (a - b >= 0.3 ? ' ↑ (було ${f(b)})' : (b - a >= 0.3 ? ' ↓ (було ${f(b)})' : ''));
      parts.add('${diaryScale(k).$1}: ${f(a)} з 5$trend.');
    }
    final tags = <String, int>{};
    for (final e in cur) {
      for (final t in e.tags) {
        if (!t.contains('_')) tags[t] = (tags[t] ?? 0) + 1;
      }
    }
    if (tags.isNotEmpty) {
      final top = tags.entries.reduce((a, b) => b.value > a.value ? b : a);
      parts.add('Найчастіше: ${symptomLabel(top.key).toLowerCase()} — ${top.value} раз.');
    }
    final strong = ins.findings.where((x) => x.strength != 'weak').toList();
    if (strong.isNotEmpty) parts.add(strong.first.text);
    return (title, parts.join(' '));
  }
}
