import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'air_sensor.dart';
import 'connector.dart';
import 'diary.dart' show Diary;
import 'feels.dart';
import 'photo_send.dart' show hubBase;
import 'tag_last.dart';
import 'with_me.dart';

/// Як мітка показується в додатку (зберігається на телефоні): назва, кімната/група, порядок,
/// які значення на картці, чи схована з Головної.
class TagMeta {
  TagMeta(
    this.mac, {
    this.name = '',
    this.group = '',
    this.kind = '',
    this.hidden = false,
    List<String>? show,
    this.extra,
  }) : show = show ?? [];
  final String mac;
  String name, group;

  /// Призначення: room — у кімнаті, outdoor — надворі, carry — брелок (носять із собою); '' — само
  /// (надворі, якщо це мітка «Надворі» станції).
  String kind;
  bool hidden;

  /// Ключі значень на картці в порядку важливості (порожньо — автоматично).
  List<String> show;

  /// Що ще на картці біля головного значення: max, min, avg (за добу, з сервера), feels («відчувається», надворі).
  /// null — як заведено: [extraDefault].
  List<String>? extra;

  static const extraDefault = ['max', 'min', 'feels'];
  List<String> get extras => extra ?? extraDefault;

  TagMeta copy() => TagMeta(
    mac,
    name: name,
    group: group,
    kind: kind,
    hidden: hidden,
    show: List.of(show),
    extra: extra == null ? null : List.of(extra!),
  );

  Map<String, dynamic> toJson() => {
    'mac': mac,
    'name': name,
    'group': group,
    if (kind.isNotEmpty) 'kind': kind,
    'hidden': hidden,
    'show': show,
    'extra': ?extra,
  };
  static TagMeta fromJson(Map<String, dynamic> j) => TagMeta(
    '${j['mac']}'.toUpperCase(),
    name: '${j['name'] ?? ''}',
    group: '${j['group'] ?? ''}',
    kind: '${j['kind'] ?? ''}',
    hidden: j['hidden'] == true,
    show: [for (final e in (j['show'] as List?) ?? const []) '$e'],
    extra: j['extra'] is List ? [for (final e in j['extra'] as List) '$e'] : null,
  );
}

/// Групи для призначень, коли кімнату не вибрано.
const kOutdoorGroup = 'Надворі';
const kCarryGroup = 'З собою';

String groupForKind(String kind) => switch (kind) {
  'outdoor' => kOutdoorGroup,
  'carry' => kCarryGroup,
  _ => '',
};

/// Де мітка, словами: «Спальня», «Балкон · надворі», «Брелок, з собою»; '' — кімнату не вибрано.
String placeName(String group, String kind) => switch (kind) {
  'carry' => group.isEmpty || group == kCarryGroup ? 'Брелок, з собою' : '$group · брелок',
  'outdoor' => group.isEmpty || group == kOutdoorGroup ? 'Надворі' : '$group · надворі',
  _ => group,
};

/// Сила сигналу 0…4 за RSSI, дБм: ≥ −60 відмінний, ≥ −70 добрий, ≥ −80 середній, ≥ −90 слабкий.
int signalLevel(int? rssi) =>
    rssi == null ? 0 : (rssi >= -60 ? 4 : (rssi >= -70 ? 3 : (rssi >= -80 ? 2 : (rssi >= -90 ? 1 : 0))));

/// «добрий сигнал (−67 дБм)».
String signalText(int? rssi) => rssi == null
    ? ''
    : '${const ['дуже слабкий', 'слабкий', 'середній', 'добрий', 'відмінний'][signalLevel(rssi)]} сигнал'
          ' ($rssi дБм)';

/// Що сталося з новим місцем мітки: station — станція прийняла; queued — на телефоні, чекає на станцію;
/// notBound — мітка не прив'язана до станції (місце лише на телефоні); oldStation — станція до 7.01 кімнат
/// не знає; phone — станції немає (лише мітки), місце на телефоні.
enum PlaceOutcome { station, queued, notBound, oldStation, phone }

class PlaceSaved {
  const PlaceSaved(this.outcome, [this.why]);
  final PlaceOutcome outcome;

  /// Чому не дійшло до станції: not_bound, bad_pin, timeout… (null — станції не було на зв'язку).
  final String? why;

  /// Повідомлення для людини: що збережено і де.
  String text(String place) {
    final p = place.isEmpty ? 'без кімнати' : place;
    return switch (outcome) {
      PlaceOutcome.station => 'Збережено: $p — на станції й на телефоні',
      PlaceOutcome.phone => 'Збережено: $p',
      PlaceOutcome.notBound =>
        'Збережено на телефоні: $p. Мітка не прив\'язана до станції, тож станція її місця не знає',
      PlaceOutcome.oldStation => 'Збережено на телефоні: $p. Щоб і станція знала кімнату, оновіть її до 7.01',
      PlaceOutcome.queued => switch (why) {
        'bad_pin' => 'Збережено на телефоні: $p. Станція не прийняла (невірний PIN) — передам пізніше',
        'not_bound' => 'Збережено на телефоні: $p. Станція ще не знає цю мітку — передам, щойно її прив\'яжете',
        'timeout' || 'error' => 'Збережено на телефоні: $p. Станція не відповіла — передам сам, щойно вийде',
        _ => 'Збережено на телефоні: $p. Станції зараз немає на зв\'язку — передам, щойно з\'явиться',
      },
    };
  }
}

/// Групи, що самі кажуть призначення: «Надворі» → outdoor, «З собою» → carry.
String kindOfGroup(String g) => switch (g) {
  kOutdoorGroup => 'outdoor',
  kCarryGroup => 'carry',
  _ => '',
};

/// Призначення після перенесення в групу [g]: «Надворі» / «З собою» кажуть самі, брелок у кімнаті — вже не брелок.
String kindAfterMove(String g, String kind) {
  final k = kindOfGroup(g);
  if (k.isNotEmpty) return k;
  return kind == 'carry' ? 'room' : kind;
}

/// Призначення мітки словами.
String kindName(String kind) => switch (kind) {
  'outdoor' => 'Надворі',
  'carry' => 'Брелок, з собою',
  _ => 'У кімнаті',
};

/// «14:32» сьогодні, «вчора 14:32», далі — дата.
String sinceText(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  final d = DateTime(n.year, n.month, n.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  return d <= 0 ? hm : (d == 1 ? 'вчора $hm' : '${two(t.day)}.${two(t.month)}');
}

/// Службові поля в даних мітки — не показуємо як значення.
const _metaKeys = {'params', 'parts', 'period', 'fw', 'sensor', 'packet', 'rssi', 'count', 'iaq_acc'};

/// Що рахує станція з даних мітки (мітка цього не шле): беремо від станції, навіть коли телефон чує мітку свіжіше.
const _stationDerived = ['iaq', 'eco2', 'iaq_acc', 'iaq_cal'];

/// Стільки, с, оцінка станції ще про теперішнє повітря. Далі (брелок понесли з дому) — лише оцінка телефона.
const _derivedFreshS = 10 * 60;

/// Є хоч одне вимірювання (не службові поля).
bool _hasData(Map<String, dynamic> vals) =>
    vals.entries.any((e) => e.value is num && !_metaKeys.contains(e.key) && e.key != 'battery_low');

/// Типовий порядок важливості значень на картці.
const tagPriority = [
  'temperature',
  'humidity',
  'co2',
  'iaq',
  'eco2',
  'iaq_cal',
  'pm2_5',
  'tvoc',
  'pressure',
  'illuminance',
  'pm10',
  'gas_resistance',
  'dewpoint',
  'battery',
  'voltage',
];

/// «40 с», «5 хв», «3 год», «2 дн».
String durText(int s) =>
    s < 60 ? '$s с' : (s < 3600 ? '${s ~/ 60} хв' : (s < 86400 ? '${s ~/ 3600} год' : '${s ~/ 86400} дн'));

/// Поточний стан мітки: значення, коли востаннє чули, звідки дані, чи на зв'язку зі станцією і телефоном.
class TagView {
  TagView(
    this.meta, {
    this.vals = const {},
    this.age,
    this.rssi,
    this.via = '',
    this.station = false,
    this.outdoor = false,
    this.fallbackName = '',
    this.info = const {},
    this.fromStation = false,
    this.stationAge,
    this.stationPeriod,
    this.stationLink,
    this.stationMiss,
    this.phoneAge,
    this.phonePeriod,
    this.stationRssi,
    this.phoneRssi,
    this.phoneListen,
  });
  final TagMeta meta;
  final Map<String, dynamic> vals;

  /// Скільки секунд тому були показані дані (null — ще не чули).
  final int? age;
  final int? rssi;
  final String via;

  /// Прив'язана до станції (станція збирає її дані цілодобово).
  final bool station;

  /// Головна зовнішня мітка станції («Надворі»).
  final bool outdoor;
  final String fallbackName;

  /// Датчик, прошивка, живлення — з опису мітки.
  final Map<String, dynamic> info;

  /// Показані дані прийшли зі станції (а не з телефона).
  final bool fromStation;

  /// Що знає станція: вік її даних, як часто мітка шле пакет (pkt_s), її власний висновок про зв'язок
  /// (ok | gaps | lost | none — лише коли стан станції свіжий) і скільки пакетів поспіль пропущено.
  final int? stationAge;
  final double? stationPeriod;
  final String? stationLink;
  final int? stationMiss;

  /// Що чує сам телефон: вік даних з ефіру і період пакетів з опису мітки (null — телефон її не чув).
  final int? phoneAge;
  final double? phonePeriod;

  /// Сигнал мітки, як його чують станція і телефон, дБм (null — не чують).
  final int? stationRssi;
  final int? phoneRssi;

  /// Скільки секунд телефон уже слухає ефір (null — зараз не слухає).
  final int? phoneListen;

  String get mac => meta.mac;
  String get shortMac {
    final m = mac.replaceAll(':', '');
    return m.substring(max(0, m.length - 4));
  }

  String get title => meta.name.isNotEmpty
      ? meta.name
      : (fallbackName.isNotEmpty && fallbackName != mac ? fallbackName : 'Мітка $shortMac');
  String get group => meta.group;

  /// Призначення: вибране людиною чи станцією; інакше за групою («Надворі», «З собою», кімната), а без групи —
  /// «надворі» для мітки «Надворі» станції, решта — кімната.
  String get kind {
    if (meta.kind.isNotEmpty) return meta.kind;
    final k = kindOfGroup(meta.group);
    if (k.isNotEmpty) return k;
    // людина поставила мітку в кімнату — вона в кімнаті, хоч станція й показує її карткою «Надворі»
    if (meta.group.isNotEmpty) return 'room';
    return outdoor ? 'outdoor' : 'room';
  }

  /// Брелок: його носять із собою, тож зникнення — не тривога, а «не поруч».
  bool get carry => kind == 'carry';

  /// Де мітка, словами: «Спальня», «Балкон · надворі», «Брелок, з собою»; '' — кімнату не вибрано.
  String get place => placeName(group, kind);

  /// Після скількох секунд тиші «пропуски» і «немає зв'язку»: 3 і 10 пропущених пакетів.
  /// Телефон слухає ефір уривками (Android приглушує пошук) — йому більший запас.
  static (int, int) limitsFor(double? period, {required bool station}) {
    final p = max(period ?? 20.0, 1.0);
    return ((max(3 * p, station ? 15.0 : 90.0)).round(), (max(10 * p, station ? 60.0 : 300.0)).round());
  }

  /// ok | gaps | lost за віком даних; висновок станції (коли є) головніший — так само, як на її екрані.
  static String linkOf(int? age, (int, int) limits, [String? given]) {
    if (given == 'ok' || given == 'gaps' || given == 'lost') return given!;
    if (age == null || given == 'none') return 'lost';
    return age > limits.$2 ? 'lost' : (age > limits.$1 ? 'gaps' : 'ok');
  }

  /// Зв'язок станції з міткою (null — мітка не прив'язана до станції).
  String? get stationState => station ? linkOf(stationAge, limitsFor(stationPeriod, station: true), stationLink) : null;

  /// Зв'язок телефона з міткою (null — телефон її не чув).
  String? get phoneState => phoneAge == null ? null : linkOf(phoneAge, limitsFor(phonePeriod, station: false));

  /// Зв'язок для показаних даних: ok — пакети йдуть; gaps — пропущено ≥ 3 поспіль; lost — ≥ 10: дані застарілі.
  String get link => (fromStation ? stationState : phoneState) ?? 'lost';

  /// Пороги (с) для показаних даних — для віджета, що сам старіє між оновленнями.
  (int, int) get limits => limitsFor(fromStation ? stationPeriod : phonePeriod, station: fromStation);

  /// Дані давні: зв'язок із міткою втрачено.
  bool get stale => link == 'lost';

  /// Станція загубила прив'язану мітку, хоча телефон поруч її чує (показані дані — з телефона).
  bool get stationLost => station && !fromStation && stationState == 'lost';

  /// Станція зараз чує мітку (прив'язана, пакети йдуть).
  bool get stationHears => stationState == 'ok' || stationState == 'gaps';

  /// Телефон зараз чує мітку в ефірі.
  bool get phoneHears => phoneState == 'ok' || phoneState == 'gaps';

  /// Телефон щойно почав слухати й ще не мав часу почути мітку (кілька її пакетів, 15–90 с):
  /// поки так — не «ніхто не чує», а «телефон шукає…».
  bool get phoneSearching {
    final l = phoneListen;
    if (l == null || stationHears || phoneHears) return false;
    final p = phonePeriod ?? stationPeriod ?? 20.0;
    return l < (3 * p).clamp(15, 90);
  }

  /// Сигнал того, хто чує зараз (станції, інакше телефона), дБм; null — ніхто не чує.
  int? get hearRssi => stationHears ? stationRssi : (phoneHears ? phoneRssi : null);

  /// Хто чує мітку, коротко: «станція · щойно», «телефон · 2 хв тому», «станція і телефон · щойно»,
  /// «ніхто не чує · 40 хв»; брелок, якого немає поруч, — «не поруч · 2 год» (це не тривога).
  String get whoText {
    final a = age;
    if (phoneSearching) return 'телефон шукає…';
    if (a == null) return station ? 'станція ще не чула' : 'ще не чути';
    final s = stationHears, p = phoneHears;
    if (!s && !p) return carry ? 'не поруч · ${durText(a)}' : 'ніхто не чує · ${durText(a)}';
    // прив'язану мітку чує лише телефон — отже, станція її не чує (значок станції помаранчевий)
    final who = s && p ? 'станція і телефон' : (s ? 'станція' : (station ? 'лише телефон' : 'телефон'));
    return '$who · ${link == 'gaps' ? 'пропуски' : ageText(a)}';
  }

  /// Коли востаннє були дані.
  DateTime? get lastSeen => age == null ? null : DateTime.now().subtract(Duration(seconds: age!));

  /// Коротко для картки: «щойно», «пропуски · 40 с тому», «немає зв'язку 5 хв», брелок — «не поруч · 2 год».
  String get linkText {
    final a = age;
    if (a == null) return 'ще немає даних';
    return switch (link) {
      'gaps' => 'пропуски · ${a < 90 ? '$a с тому' : ageText(a)}',
      'lost' => carry ? 'не поруч · ${durText(a)}' : 'немає зв\'язку ${durText(a)}',
      _ => stationLost && !carry ? 'станція не чує' : ageText(a),
    };
  }

  /// Один рядок «хто як чує» для сторінки мітки: «Станція: немає зв'язку з 14:32 (5 хв)».
  static String stateLine(String state, int? age, {required bool carry, int? miss}) {
    if (age == null) return 'ще не чула';
    final since = sinceText(DateTime.now().subtract(Duration(seconds: age)));
    return switch (state) {
      'gaps' => 'пропуски${miss != null && miss > 0 ? ': $miss пак.' : ''} · ${ageText(age)}',
      'lost' => '${carry ? 'не поруч' : 'немає зв\'язку'} з $since (${durText(age)})',
      _ => 'на зв\'язку · ${ageText(age)}',
    };
  }

  /// Що це означає і що робити — для сторінки мітки; порожньо, коли все гаразд.
  String get linkAdvice {
    if (age == null) {
      return station
          ? 'Станція ще не чула цю мітку. Перевірте батарейку і чи мітка не задалеко від станції.'
          : 'Мітку ще не чути. Піднесіть телефон ближче або перевірте батарейку.';
    }
    if (carry) {
      return link == 'lost' || stationState == 'lost'
          ? 'Брелок не поруч — це нормально. Він пише дані в пам\'ять, і їх заберуть станція чи телефон, '
                'щойно він повернеться.'
          : '';
    }
    if (stationLost) {
      return 'Станція не чує мітку, а телефон чує: мітка поруч із вами, але далеко від станції '
          '(або між ними стіни). Дані зараз — з телефона.';
    }
    return switch (link) {
      'gaps' =>
        '${fromStation ? 'Станція' : 'Телефон'} пропускає пакети від мітки: вона далеко або заважають стіни. '
            'Дані ще свіжі.',
      'lost' =>
        '${fromStation ? 'Станція' : 'Телефон'} не чує мітку з ${sinceText(lastSeen!)}: показані дані застарілі. '
            'Мітка далеко, вимкнена або сіла батарейка.',
      _ => '',
    };
  }

  /// «Відчувається як» — лише надворі, коли є температура й вологість; вітер — з прогнозу погоди.
  double? get feels =>
      kind == 'outdoor' ? feelsLike(values['temperature'], values['humidity'], windKmh: OutdoorWind.now.value) : null;

  /// Батарея сідає: прапорець мітки, мало відсотків або стан живлення зі станції.
  bool get lowBattery =>
      vals['battery_low'] == 1 ||
      vals['battery_low'] == true ||
      (vals['battery'] is num && (vals['battery'] as num) <= 15) ||
      info['pwr'] == 'low' ||
      info['pwr'] == 'crit';

  /// Числові значення без службових полів.
  Map<String, num> get values => {
    for (final e in vals.entries)
      if (e.value is num && !_metaKeys.contains(e.key) && e.key != 'battery_low') e.key: e.value as num,
  };

  /// Що показувати на картці: вибране людиною або перші два з типових.
  List<String> get shown => shownUpTo(2);

  /// Те саме для широкої картки: вибране людиною або до [n] типових.
  List<String> shownUpTo(int n) {
    final v = values;
    if (meta.show.isNotEmpty) {
      final l = meta.show.where(v.containsKey).toList();
      if (l.isNotEmpty) return l;
    }
    final l = tagPriority.where(v.containsKey).take(n).toList();
    return l.isNotEmpty ? l : v.keys.take(n).toList();
  }
}

/// Прогноз батарейки мітки: на скільки вистачить при теперішніх налаштуваннях, або чого для прогнозу бракує.
/// Налаштування, які телефон читав сам, — у [TagCfgCache] (спершу load).
BattEstimate tagBattEstimate(TagView v) {
  final batt = v.info['batt'] is Map ? v.info['batt'] as Map : null;
  final cfg = v.info['cfg'] is Map ? v.info['cfg'] as Map : TagCfgCache.of(v.mac);
  final volts = v.values['voltage'];
  return BattEstimate.of(
    batt: batt,
    cfg: cfg,
    sensor: v.info['sensor']?.toString(),
    fw: v.info['fw'] == null ? null : fwNum('${v.info['fw']}'),
    pct: v.values['battery'],
    mv: volts is num ? (volts < 10 ? volts * 1000 : volts) : null,
  );
}

/// Назва й одиниця параметра мітки.
(String, String) paramName(String key) {
  if (key == 'feels') return ('Відчувається', '°C');
  if (key == 'iaq') return ('Якість повітря', '');
  if (key == 'eco2') return ('eCO₂ (оцінка)', 'ppm');
  if (key == 'iaq_cal') return ('Калібрування IAQ', '%');
  for (final (_, k, n, u) in capParams) {
    if (k == key) return (n, u);
  }
  return (key, '');
}

String fmtParam(String key, Object? v) {
  if (v is! num) return v == null ? '—' : '$v';
  if (key == 'iaq') return '${v.toInt()} · ${iaqWord(v)}';
  if (key == 'eco2') return '~${v.toInt()} ppm';
  if (key == 'iaq_cal') return '${v.toInt()}%';
  if (key == 'gas_resistance') return '${(v / 1000).toStringAsFixed(v < 10000 ? 1 : 0)} кОм';
  final (_, u) = paramName(key);
  final d = switch (key) {
    'temperature' || 'dewpoint' || 'feels' => 1,
    'voltage' => 2,
    _ => 0,
  };
  final s = v.toStringAsFixed(d);
  if (key == 'temperature' || key == 'dewpoint' || key == 'feels') return '$s°';
  return u.isEmpty ? s : (u == '%' ? '$s%' : '$s $u');
}

String ageText(int? age) {
  if (age == null) return 'ще немає даних';
  if (age < 90) return 'щойно';
  if (age < 3600) return '${age ~/ 60} хв тому';
  if (age < 86400) return '${age ~/ 3600} год тому';
  return '${age ~/ 86400} дн тому';
}

/// Підказки для кімнати / групи мітки.
const kRoomSuggestions = [
  'Вітальня',
  'Спальня',
  'Дитяча',
  'Кухня',
  'Кабінет',
  'Ванна',
  'Надворі',
  'Балкон',
  'Теплиця',
  'Гараж',
  'Підвал',
  'Дача',
];

/// Список міток на телефоні + живі дані зі станції (state.ext) і з ефіру (телефон сам слухає мітки).
class TagStore {
  static const _key = 'tags_meta';
  static final tags = ValueNotifier<List<TagMeta>>([]);

  /// Порядок кімнат / груп (і порожні кімнати, створені наперед).
  static final groupOrder = ValueNotifier<List<String>>([]);

  /// Згорнуті на Головній кімнати.
  static final collapsed = ValueNotifier<Set<String>>({});

  /// Дані, почуті телефоном (режим «лише мітки» або поруч зі станцією).
  static final heard = ValueNotifier<Map<String, SensorSeen>>({});
  static int _listeners = 0;
  static Timer? _dog, _kickT;
  static bool _paused = false, _starting = false;
  static _Life? _life;

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    try {
      _sensors = (jsonDecode(p.getString('tags_sensor') ?? '{}') as Map).map((k, v) => MapEntry('$k', '$v'));
      swaps.value = {
        for (final e in (jsonDecode(p.getString('tags_swaps') ?? '{}') as Map).entries)
          if (e.value is List && (e.value as List).length == 3)
            '${e.key}': SensorSwap(
              '${e.value[0]}',
              '${e.value[1]}',
              DateTime.fromMillisecondsSinceEpoch((e.value[2] as num).toInt()),
            ),
      };
    } catch (_) {
      _sensors = {};
    }
    try {
      final raw = p.getString(_key);
      tags.value = raw == null
          ? []
          : [for (final e in jsonDecode(raw) as List) TagMeta.fromJson((e as Map).cast<String, dynamic>())];
    } catch (_) {
      tags.value = [];
    }
    groupOrder.value = p.getStringList('tags_groups') ?? [];
    collapsed.value = (p.getStringList('tags_collapsed') ?? []).toSet();
    _synced = (p.getStringList('tags_synced') ?? []).toSet();
    _dirty = (p.getStringList('tags_dirty') ?? []).toSet();
    try {
      _base = (jsonDecode(p.getString('tags_dirty_base') ?? '{}') as Map).map((k, v) => MapEntry('$k', '$v'));
    } catch (_) {
      _base = {};
    }
  }

  static Future<void> _save(List<TagMeta> l, {bool push = true}) async {
    final old = {for (final t in tags.value) t.mac: (t.group, t.kind)};
    tags.value = List.of(l);
    if (push) _pushMeta(old, l);
    if (inDemo) return; // демо нічого не записує на телефон
    await (await SharedPreferences.getInstance()).setString(_key, jsonEncode([for (final t in l) t.toJson()]));
  }

  /// Станція, до якої приєднано список (для ext_meta).
  static Station? _st;

  /// Кімната й призначення, як їх зберігає станція (v7.01, op ext_meta): кімната до 24 знаків, тип завжди є.
  static (String, String) _metaFor(TagMeta t, Map e) {
    final k = t.kind.isNotEmpty
        ? t.kind
        : (kindOfGroup(t.group).isNotEmpty ? kindOfGroup(t.group) : (e['outdoor'] == true ? 'outdoor' : 'room'));
    var g = t.group.split(RegExp(r'\s+')).where((x) => x.isNotEmpty).join(' '); // як зберігає станція
    if (k == 'carry' && g == kCarryGroup) g = ''; // брелок без кімнати — на станції «не вказано»
    return (g.length > 24 ? g.substring(0, 24) : g, k);
  }

  /// Людина змінила кімнату чи призначення прив'язаної мітки — сказати станції (op ext_meta), щоб те саме
  /// бачили всі телефони, сайт і екран станції. Станції до v7.01 (без поля kind у state.ext) — лише на телефоні.
  /// Назва мітки лишається на телефоні: станція показує ту, що на самій мітці.
  /// Станція зараз не на зв'язку — запам'ятовуємо (tags_dirty) і дошлемо, щойно підключиться.
  static void _pushMeta(Map<String, (String, String)> old, List<TagMeta> l) {
    final st = _st;
    if (st == null) return;
    final ext = stationExt(st);
    var marked = false;
    for (final t in l) {
      final o = old[t.mac], e = ext[t.mac];
      if (o == null || e == null || !e.containsKey('kind') || (o.$1 == t.group && o.$2 == t.kind)) continue;
      _markDirty(t.mac, _cur(e));
      marked = true;
      if (_live(st)) _deliver(st, t.mac, _metaFor(t, e));
    }
    if (marked) {
      _saveSets();
      _notify();
    }
  }

  /// Станція справді на зв'язку: телефон підключений і стан станції свіжий.
  static bool _live(Station st) => st.connected && !st.offline && !st.stationOffline;

  /// Кімната й тип, як їх зараз показує станція: «кімната|тип».
  static String _cur(Map e) => '${e['room'] ?? ''}|${e['kind'] ?? ''}';

  static void _markDirty(String mac, String base) {
    _dirty.add(mac);
    _base[mac] = base;
  }

  static void _clearDirty(String mac) {
    _dirty.remove(mac);
    _base.remove(mac);
    _why.remove(mac);
  }

  /// Перемалювати все, що показує мітки (позначка «чекає» з'явилась чи зникла).
  static void _notify() => tags.value = List.of(tags.value);

  /// Надіслати кімнату й тип на станцію; дійшло — станція знову головна для цієї мітки.
  /// Не дійшло — лишається в черзі (tags_dirty) з причиною; дошлемо, коли станція знову з'явиться.
  /// null — дійшло; інакше код: not_bound, bad_pin, timeout, unknown_op (стара станція), busy.
  static Future<String?> _deliver(Station st, String mac, (String, String) m) async {
    if (!_sending.add(mac)) return 'busy';
    final err = await _send(st, mac, m);
    _sending.remove(mac);
    if (err == null || err == 'unknown_op') {
      _clearDirty(mac); // станція до 7.01 кімнат не знає — місце лишається на телефоні, чекати нічого
      if (err == null) {
        _synced.add(mac);
        _sent[mac] = ('${m.$1}|${m.$2}', DateTime.now());
      }
    } else {
      _why[mac] = err;
    }
    await _saveSets();
    _notify();
    return err;
  }

  /// op ext_meta. Станція прийняла — одразу показуємо збережене (не чекаючи її наступного стану).
  static Future<String?> _send(Station st, String mac, (String, String) m) async {
    try {
      final r = await st.request('ext_meta', {'mac': mac, 'room': m.$1, 'kind': m.$2}, const Duration(seconds: 8));
      final main = r['ext_mac'] is String ? (r['ext_mac'] as String).toUpperCase() : null;
      final ext = st.state?['ext'];
      if (ext is List) {
        for (final e in ext) {
          if (e is! Map) continue;
          final em = '${e['mac']}'.toUpperCase();
          if (em == mac) {
            e['room'] = '${r['room'] ?? m.$1}';
            e['kind'] = '${r['kind'] ?? m.$2}';
          }
          // мітка «надворі» могла стати головною міткою «Надворі» станції
          if (main != null && main.isNotEmpty) e['outdoor'] = em == main;
        }
      }
      if (main != null) st.settings['ext_mac'] = main;
      return null;
    } catch (e) {
      final s = '$e';
      for (final c in const ['not_bound', 'unknown_op', 'bad_pin']) {
        if (s.contains(c)) return c;
      }
      return e is TimeoutException ? 'timeout' : 'error';
    }
  }

  /// Людина вибрала, де мітка: [group] — кімната на телефоні (для брелока без кімнати — «З собою»,
  /// надворі без місця — «Надворі»), [kind] — room | outdoor | carry.
  /// Завжди зберігається на телефоні. Мітка прив'язана до станції — іде й на станцію (тоді однаково на всіх
  /// телефонах, на сайті й на екрані станції); не вийшло — чекає в черзі з позначкою «чекає» і дійде сама.
  static Future<PlaceSaved> setPlace(Station? st, String mac, {required String group, required String kind}) async {
    final m = mac.toUpperCase();
    final l = snapshot();
    var t = l.where((x) => x.mac == m).firstOrNull;
    if (t == null) l.add(t = TagMeta(m));
    t
      ..group = group
      ..kind = kind;
    await _save(l, push: false);
    final e = st == null ? null : stationExt(st)[m];
    if (st == null || e == null) {
      if (_dirty.contains(m)) {
        _clearDirty(m);
        await _saveSets();
      }
      _notify();
      return PlaceSaved(st?.state?['ext'] is List ? PlaceOutcome.notBound : PlaceOutcome.phone);
    }
    if (!e.containsKey('kind')) return const PlaceSaved(PlaceOutcome.oldStation);
    _sent.remove(m);
    _markDirty(m, _cur(e));
    await _saveSets();
    _notify();
    if (!_live(st)) return const PlaceSaved(PlaceOutcome.queued);
    final err = await _deliver(st, m, _metaFor(t, e));
    return switch (err) {
      null => const PlaceSaved(PlaceOutcome.station),
      'unknown_op' => const PlaceSaved(PlaceOutcome.oldStation),
      'busy' => const PlaceSaved(PlaceOutcome.queued),
      _ => PlaceSaved(PlaceOutcome.queued, err),
    };
  }

  /// Демо (?demo=1&pending=1): показати, як виглядає мітка, чиє нове місце ще чекає на станцію.
  static void demoPending(String mac) {
    if (!inDemo) return;
    _markDirty(mac.toUpperCase(), '');
    _notify();
  }

  /// Демо: телефон чує мітку (наприклад ту, яку загубила станція).
  static void demoPhoneHears(String mac, Map<String, dynamic> vals) {
    if (!inDemo) return;
    final m = mac.toUpperCase();
    final s = SensorSeen(m)
      ..rssi = -64
      ..seen = DateTime.now().subtract(const Duration(seconds: 4));
    s.vals.addAll(vals);
    heard.value = {...heard.value, m: s};
  }

  /// Нове місце мітки ще не дійшло до станції (на картці — «чекає на станцію»).
  static bool isPending(String mac) => _dirty.contains(mac.toUpperCase());

  /// Скільки змін чекає на станцію.
  static int get pendingCount => _dirty.length;

  /// Коротко, чого чекає зміна.
  static String pendingText(String mac) => switch (_why[mac.toUpperCase()]) {
    'not_bound' => 'чекає прив\'язки до станції',
    'bad_pin' => 'чекає: PIN станції',
    _ => 'чекає на станцію',
  };

  /// «Надіслати зараз»: дошле зміни, що чекають ([only] — лише цієї мітки). null — усе дійшло.
  static Future<String?> retryPending(Station st, {String? only}) async {
    if (!_live(st)) return 'offline';
    final ext = stationExt(st);
    String? last;
    for (final mac in [..._dirty]) {
      if (only != null && mac != only.toUpperCase()) continue;
      final e = ext[mac], t = byMac(mac);
      if (e == null || t == null || !e.containsKey('kind')) {
        _why[mac] = 'not_bound';
        last = 'not_bound';
        continue;
      }
      last = await _deliver(st, mac, _metaFor(t, e)) ?? last;
    }
    _notify();
    return last;
  }

  /// Замінити весь список (порядок, кімнати) — для сторінки «Порядок і кімнати» і «Скасувати».
  static Future<void> setAll(List<TagMeta> l) => _save(l);

  /// Копія списку (щоб змінювати, не чіпаючи поточний, і для «Скасувати»).
  static List<TagMeta> snapshot() => [for (final t in tags.value) t.copy()];

  static TagMeta? byMac(String mac) {
    final m = mac.toUpperCase();
    for (final t in tags.value) {
      if (t.mac == m) return t;
    }
    return null;
  }

  static Future<TagMeta> add(String mac, {String name = '', String group = ''}) async {
    final have = byMac(mac);
    if (have != null) return have;
    final t = TagMeta(mac.toUpperCase(), name: name, group: group);
    await _save([...tags.value, t]);
    return t;
  }

  static Future<void> update(TagMeta t) async => _save([for (final e in tags.value) e.mac == t.mac ? t : e]);
  static Future<void> remove(String mac) async => _save(tags.value.where((e) => e.mac != mac.toUpperCase()).toList());

  static Future<void> reorder(List<String> macs) async {
    final by = {for (final t in tags.value) t.mac: t};
    await _save([for (final m in macs) ?by[m], ...tags.value.where((t) => !macs.contains(t.mac))]);
  }

  /// Перетягування на Головній: мітка стає на місце [target] і переходить у його кімнату.
  static Future<void> moveTo(String mac, String target) async {
    final l = snapshot();
    final from = l.indexWhere((t) => t.mac == mac);
    final to = l.indexWhere((t) => t.mac == target);
    if (from < 0 || to < 0 || from == to) return;
    final t = l.removeAt(from);
    final g = l[to > from ? to - 1 : to].group;
    if (g != t.group) {
      t
        ..group = g
        ..kind = kindAfterMove(g, t.kind);
    }
    final ti = l.indexWhere((x) => x.mac == target);
    l.insert(from < to ? ti + 1 : ti, t);
    await _save(l);
  }

  /// Перенести мітку в кімнату (у кінець її списку).
  static Future<void> moveToGroup(String mac, String group) async {
    final l = snapshot();
    final i = l.indexWhere((t) => t.mac == mac);
    if (i < 0) return;
    final t = l.removeAt(i);
    if (t.group != group) {
      t
        ..group = group
        ..kind = kindAfterMove(group, t.kind);
    }
    final last = l.lastIndexWhere((x) => x.group == group);
    l.insert(last < 0 ? l.length : last + 1, t);
    await _save(l);
  }

  /// Кімнати у потрібному порядку; «без кімнати» ('') — остання.
  /// [withEmpty] — разом із ще порожніми кімнатами (для сторінки «Порядок і кімнати»).
  static List<String> groups({bool withEmpty = false}) {
    final used = <String>[];
    for (final t in tags.value) {
      if (!used.contains(t.group)) used.add(t.group);
    }
    return [
      for (final g in groupOrder.value)
        if (g.isNotEmpty && (withEmpty || used.contains(g))) g,
      for (final g in used)
        if (g.isNotEmpty && !groupOrder.value.contains(g)) g,
      if (used.contains('') || withEmpty) '',
    ];
  }

  static Future<void> setGroupOrder(List<String> l) async {
    groupOrder.value = [
      for (final g in l)
        if (g.isNotEmpty) g,
    ];
    if (inDemo) return;
    await (await SharedPreferences.getInstance()).setStringList('tags_groups', groupOrder.value);
  }

  static Future<void> addGroup(String g) async {
    final n = g.trim();
    if (n.isEmpty || groups(withEmpty: true).contains(n)) return;
    await setGroupOrder([...groups(withEmpty: true), n]);
  }

  /// Підняти (−1) чи опустити (+1) кімнату.
  static Future<void> moveGroup(String g, int delta) async {
    final l = groups(withEmpty: true).where((x) => x.isNotEmpty).toList();
    final i = l.indexOf(g), j = i + delta;
    if (i < 0 || j < 0 || j >= l.length) return;
    l[i] = l[j];
    l[j] = g;
    await setGroupOrder(l);
  }

  static Future<void> renameGroup(String from, String to) async {
    final n = to.trim();
    if (from.isEmpty || n.isEmpty || n == from) return;
    await setGroupOrder([for (final g in groups(withEmpty: true)) g == from ? n : g]);
    await _save([
      for (final t in snapshot())
        if (t.group != from)
          t
        else
          // «Надворі» перейменували на «Двір» — мітки лишаються «надворі»
          t
            ..group = n
            ..kind = kindOfGroup(n).isNotEmpty ? kindOfGroup(n) : (t.kind.isNotEmpty ? t.kind : kindOfGroup(from)),
    ]);
  }

  /// Видалити кімнату: її мітки стають «без кімнати».
  static Future<void> removeGroup(String g) async {
    await setGroupOrder(groups(withEmpty: true).where((x) => x != g).toList());
    await _save([
      for (final t in snapshot())
        if (t.group != g)
          t
        else
          t
            ..group = ''
            ..kind = t.kind.isNotEmpty ? t.kind : kindOfGroup(g),
    ]);
  }

  static Future<void> toggleCollapsed(String g) async {
    final s = Set.of(collapsed.value);
    if (!s.remove(g)) s.add(g);
    collapsed.value = s;
    if (inDemo) return;
    await (await SharedPreferences.getInstance()).setStringList('tags_collapsed', s.toList());
  }

  /// Мітки станції потрапляють у список самі, щоб їх можна було назвати й згрупувати.
  /// Станція v7.01+ зберігає кімнату й призначення (room / kind у state.ext) — тоді вона головна: так однаково
  /// на всіх телефонах, на сайті й на її екрані. Один раз, коли станція вперше показала ці поля, вибране раніше
  /// на телефоні переїжджає на станцію (якщо там ще типове «без кімнати»).
  static Future<void> syncFromStation(Station st) => syncFromExt(st.state?['ext'], station: st);

  /// Мітки, для яких уже звели кімнату телефона й станції (MAC).
  static Set<String> _synced = {};

  /// Мітки, змінені на телефоні, поки станція не чула (офлайн, помилка): своє головніше, доки не дійде.
  static Set<String> _dirty = {};

  /// Що показувала станція, коли місце змінили на телефоні («кімната|тип»; '' — невідомо).
  /// Станція відтоді показує інше — значить, його змінили там (сайт, інший телефон, екран станції),
  /// і тоді головна станція: давня зміна з телефона її не перепише.
  static Map<String, String> _base = {};

  /// Чому зміна ще не дійшла: not_bound, bad_pin, timeout… (немає — станції не було на зв'язку).
  static final Map<String, String> _why = {};

  /// Щойно прийняте станцією («кімната|тип», коли): стан, зібраний до зміни, ще трохи буде старим.
  static final Map<String, (String, DateTime)> _sent = {};
  static final Set<String> _sending = {};

  static Future<void> _saveSets() async {
    if (inDemo) return;
    final p = await SharedPreferences.getInstance();
    await p.setStringList('tags_synced', _synced.toList());
    await p.setStringList('tags_dirty', _dirty.toList());
    await p.setString('tags_dirty_base', jsonEncode(_base));
  }

  static Future<void> syncFromExt(Object? ext, {Station? station}) async {
    if (ext is! List) return;
    var changed = false, sets = false;
    final live = station != null && _live(station);
    final l = snapshot();
    final now = DateTime.now();
    final seen = <String>{};
    for (final e in ext) {
      if (e is! Map || e['mac'] == null) continue;
      final mac = '${e['mac']}'.toUpperCase();
      seen.add(mac);
      final knows = e.containsKey('kind');
      final kind = '${e['kind'] ?? ''}';
      final room = '${e['room'] ?? ''}';
      // кімната на телефоні: порожня кімната станції — група за типом («Надворі», «З собою»)
      final g = room.isNotEmpty ? room : groupForKind(kind.isNotEmpty ? kind : (e['outdoor'] == true ? 'outdoor' : ''));
      final i = l.indexWhere((t) => t.mac == mac);
      if (i < 0) {
        // назву не копіюємо: показуємо ту, що на самій мітці, доки людина не дасть свою
        l.add(TagMeta(mac, group: g, kind: kind));
        changed = true;
        if (knows && _synced.add(mac)) sets = true;
        continue;
      }
      final t = l[i];
      if (!knows) continue; // стара станція: кімнати лише на телефоні
      final cur = _cur(e);
      final mine = _metaFor(t, e);
      final same = '${mine.$1}|${mine.$2}' == cur;
      final typical =
          (kind == 'room' && room.isEmpty) || (e['outdoor'] == true && kind == 'outdoor' && room == kOutdoorGroup);
      if (!_dirty.contains(mac) && !_synced.contains(mac)) {
        // уперше бачимо станцію 7.01: на ній ще типове, а на телефоні вибрано — переносимо на станцію
        if (typical && !same && (t.group.isNotEmpty || t.kind.isNotEmpty)) {
          _markDirty(mac, cur);
        } else {
          _synced.add(mac);
        }
        sets = true;
      }
      if (_dirty.contains(mac)) {
        if (same) {
          _clearDirty(mac); // на станції вже те саме
          _synced.add(mac);
          sets = true;
          continue;
        }
        final base = _base[mac] ?? '';
        // на станції змінили вже після телефона (сайт, інший телефон, екран станції) — тоді головна станція
        final theirs = base.isEmpty ? !typical : base != cur;
        if (!theirs) {
          if (_why[mac] == 'not_bound') _why.remove(mac); // мітка вже прив'язана
          if (live) _deliver(station, mac, mine);
          continue; // своє, доки не дійде до станції
        }
        _clearDirty(mac);
        _synced.add(mac);
        sets = true;
      }
      final js = _sent[mac];
      if (js != null) {
        // стан станції, зібраний ще до зміни: не повертаємо старе місце
        if (js.$1 != cur && now.difference(js.$2).inSeconds < 30) continue;
        _sent.remove(mac);
      }
      if (t.kind != kind || t.group != g) {
        t
          ..kind = kind
          ..group = g;
        changed = true;
      }
    }
    // зміна чекає, а мітки на станції вже немає (відв'язали) — чекає прив'язки
    for (final mac in _dirty) {
      if (!seen.contains(mac)) _why[mac] = 'not_bound';
    }
    if (sets) await _saveSets();
    if (changed) await _save(l, push: false);
    if (sets && !changed) _notify();
  }

  static String _extSig = '';

  /// Справжній список на час демо-режиму (демо показує свої мітки, а ваші — не чіпає).
  static List<TagMeta>? _real;
  static List<String> _realOrder = [];
  static Set<String> _realCollapsed = {}, _realSynced = {}, _realDirty = {};
  static Map<String, String> _realBase = {};
  static bool _demoFilled = false;
  static bool get inDemo => _real != null;

  static void _enterDemo(Station st) {
    if (!inDemo) {
      _real = tags.value;
      _realOrder = groupOrder.value;
      _realCollapsed = collapsed.value;
      _realSynced = _synced;
      _realDirty = _dirty;
      _realBase = _base;
      _demoFilled = false;
      tags.value = [];
      groupOrder.value = [];
      collapsed.value = {};
      _synced = {};
      _dirty = {};
      _base = {};
    }
    // Заповнюємо, коли демо вже віддало свій стан: під час підключення state ще може бути старий, справжній.
    if (!_demoFilled && st.connected) {
      _demoFilled = true;
      demo(st);
    }
  }

  static void _leaveDemo() {
    final r = _real;
    if (r == null) return;
    _real = null;
    _demoFilled = false;
    tags.value = r;
    groupOrder.value = _realOrder;
    collapsed.value = _realCollapsed;
    _synced = _realSynced;
    _dirty = _realDirty;
    _base = _realBase;
    _found.clear();
    heard.value = {};
  }

  /// Стежити за станцією: нові прив'язані мітки одразу з'являються в списку.
  static void attach(Station st) {
    _st = st;
    void check() {
      if (st.isDemo) {
        _enterDemo(st);
        return;
      }
      if (inDemo) {
        _leaveDemo();
        _extSig = '';
      }
      final ext = st.state?['ext'];
      // і коли станція щойно підключилась: тоді вже можна переносити на неї кімнати з телефона
      final sig = ext is List
          ? '${_live(st)}:${[for (final e in ext)
              if (e is Map) '${e['mac']}|${e['room'] ?? ''}|${e['kind'] ?? ''}'].join(',')}'
          : '';
      if (sig == _extSig) return;
      _extSig = sig;
      syncFromStation(st);
    }

    st.addListener(check);
    check();
    _hookScans();
    if (_life == null) WidgetsBinding.instance.addObserver(_life = _Life());
  }

  /// Прив'язані до станції мітки (state.ext): MAC → запис.
  static Map<String, Map> stationExt(Station st) => {
    if (st.state?['ext'] is List)
      for (final e in st.state!['ext'] as List)
        if (e is Map && e['mac'] != null) '${e['mac']}'.toUpperCase(): e,
  };

  /// Усі мітки для показу: порядок як у списку, дані зі станції або з ефіру (свіжіші).
  static List<TagView> views(Station st, {bool includeHidden = false}) => viewsFrom(
    stationExt(st),
    heard.value,
    tags.value,
    stateTs: st.state?['ts'] as num?,
    stateLag: st.stateRx == null ? null : max(0, DateTime.now().difference(st.stateRx!).inSeconds),
    includeHidden: includeHidden,
    phoneListen: listenAge,
  );

  /// Те саме без станції під рукою (віджет у фоні): записи state.ext, почуте телефоном, список міток.
  /// [stateTs] — коли станція зібрала стан (для архіву: «вік» даних росте, поки стан лежить).
  /// [stateLag] — скільки секунд тому телефон отримав стан (тоді вік — з відліку станції, без годинників).
  static List<TagView> viewsFrom(
    Map<String, Map> ext,
    Map<String, SensorSeen> heardNow,
    List<TagMeta> metas, {
    num? stateTs,
    int? stateLag,
    bool includeHidden = false,
    DateTime? now,
    int? phoneListen,
  }) {
    final t0 = now ?? DateTime.now();
    final nowS = t0.millisecondsSinceEpoch / 1000;
    // скільки секунд стану станції: від часу, коли телефон його отримав (годинники станції й телефона
    // не мусять збігатися, а state.ts — час останнього виміру, не відправки); без цього — за state.ts
    final lag = stateLag ?? (stateTs == null ? 0 : max(0, (nowS - stateTs).round()));
    return [
      for (final t in metas)
        if (includeHidden || !t.hidden)
          () {
            final e = ext[t.mac];
            final h = heardNow[t.mac];
            final last = e?['last'];
            final age0 = (e?['age'] as num?)?.toInt();
            // вік даних станції: її власний відлік + скільки стан їхав до телефона; без нього — за `last`
            final ea = age0 != null && stateLag != null
                ? age0 + stateLag
                : (last is num ? max(0, (nowS - last).round()) : (age0 == null ? null : age0 + lag));
            final ha = h == null ? null : t0.difference(h.seen).inSeconds;
            final useStation = e != null && (ha == null || (ea != null && ea <= ha));
            final hv = h?.vals ?? const <String, dynamic>{};
            // датчик щойно замінили: свіжий самоопис, який чув телефон, головніший за те, що пам'ятає станція
            final fresh = _freshParams(h, t0) != null;
            final sn = (fresh ? hv['sensor'] : null) ?? e?['sensor'] ?? hv['sensor'];
            final sv = (e?['vals'] as Map?)?.cast<String, dynamic>() ?? const <String, dynamic>{};
            final vals = useStation
                ? _trim(Map<String, dynamic>.from(sv), h, t0)
                : {
                    ...hv,
                    if (hv['gas_resistance'] != null)
                      if (ea != null && ea <= _derivedFreshS && sv['gas_resistance'] != null)
                        for (final k in _stationDerived) k: ?sv[k]
                      else
                        ...WithMe.airOf(t.mac, h!.seen.millisecondsSinceEpoch ~/ 1000),
                  };
            // зараз значень немає (станція після перезапуску їх не пам'ятає, телефон не чує) — останні відомі
            // (TagLast), через той самий фільтр самоопису, щоб після заміни датчика старі значення не верталися
            final known = _hasData(vals) ? null : TagLast.of(t.mac);
            final lastVals = known == null ? null : _trim(Map<String, dynamic>.of(known.vals), h, t0);
            final useLast = lastVals != null && _hasData(lastVals);
            return TagView(
              t,
              vals: useLast ? lastVals : vals,
              age: useLast ? max(0, t0.difference(known!.at).inSeconds) : (useStation ? ea : ha),
              rssi: useStation ? (e['rssi'] as num?)?.toInt() : h?.rssi,
              via: useStation ? 'через станцію' : (h != null ? 'телефон поруч' : ''),
              station: e != null,
              outdoor: e?['outdoor'] == true,
              fallbackName: '${e?['name'] ?? h?.name ?? ''}',
              info: {
                'sensor': ?sn,
                if ((e?['fw'] ?? hv['fw']) != null) 'fw': e?['fw'] ?? hv['fw'],
                if (e?['pwr'] != null) 'pwr': e!['pwr'],
                if (e?['batt'] is Map) 'batt': e!['batt'],
                if (e?['cfg'] is Map) 'cfg': e!['cfg'],
              },
              fromStation: useStation,
              stationAge: ea,
              stationPeriod: e == null ? null : _stationPeriod(e),
              // стан станції давній (вона офлайн) — її «на зв'язку» вже нічого не каже, рахуємо за віком
              stationLink: lag > 90 ? null : e?['link']?.toString(),
              stationMiss: lag > 90 ? null : (e?['miss'] as num?)?.toInt(),
              phoneAge: ha,
              phonePeriod: (hv['period'] as num?)?.toDouble(),
              stationRssi: (e?['rssi'] as num?)?.toInt(),
              phoneRssi: h?.rssi,
              phoneListen: phoneListen,
            );
          }(),
    ];
  }

  /// Як часто мітка шле пакет, с — за даними станції.
  static double? _stationPeriod(Map e) {
    final p = e['pkt_s'];
    if (p is num && p > 0) return p.toDouble();
    final adv = (e['cfg'] as Map?)?['adv_interval_ms'];
    if (adv is num && adv > 0) return adv / 1000;
    return null;
  }

  static TagView? view(Station st, String mac) {
    final m = mac.toUpperCase();
    for (final v in views(st, includeHidden: true)) {
      if (v.mac == m) return v;
    }
    return null;
  }

  /// Слухати мітки телефоном, поки відкрита сторінка з ними (кілька сторінок — один пошук).
  /// Пошук тримається сам: зупинився (за хвилину, як задано, чи його зупинили сторінка, з'єднання, станція) —
  /// за кілька секунд іде знову. Поки додаток згорнуто — стоїть.
  static Future<void> listen() async {
    _listeners++;
    if (_listeners > 1 || kIsWeb) return;
    _hookScans();
    _dog ??= Timer.periodic(const Duration(seconds: 15), (_) => _keep());
    await _keep();
  }

  static bool get _wanted => _listeners > 0 && !_paused && !kIsWeb;

  /// За скільки почати пошук знову, коли його зупинили (дати іншому пошуку чи з'єднанню почати своє).
  @visibleForTesting
  static Duration restartAfter = const Duration(seconds: 4);

  /// Коли починався кожен пошук за останні 30 с (чий завгодно). Android дає застосунку 5 стартів за 30 с,
  /// а шостий мовчки не починає: пошук наче йде, а телефон нічого не чує. Собі беремо не більше 4.
  static final List<DateTime> _starts = [];
  static DateTime? _scanFrom, _lastAny, _failAt;

  /// Скільки ще чекати, щоб не перебрати стартів пошуку (null — можна зараз).
  @visibleForTesting
  static Duration? startWait(List<DateTime> starts, DateTime now) {
    starts.removeWhere((t) => now.difference(t) >= const Duration(seconds: 30));
    if (starts.length < 4) return null;
    return starts.first.add(const Duration(seconds: 31)).difference(now);
  }

  /// Пошук наче йде, а за 20 с не почув жодного пристрою: Android міг його мовчки не почати.
  static bool get _deaf {
    final s = _scanFrom, a = _lastAny;
    return s != null && DateTime.now().difference(s).inSeconds >= 20 && (a == null || a.isBefore(s));
  }

  /// Пошук має йти: не йде (чи глухий) — почати, щойно можна.
  static Future<void> _keep() async {
    if (!_wanted || _starting) return;
    if (FlutterBluePlus.isScanningNow && !_deaf) {
      _listenSince ??= DateTime.now();
      return;
    }
    final f = _failAt;
    if (f != null && DateTime.now().difference(f).inSeconds < 30) return; // не вдалось — спробуємо згодом
    // телефон саме з'єднується з міткою — новий пошук цьому заважає
    final wait = AirSensorScanner.busy > 0 ? restartAfter : startWait(_starts, DateTime.now());
    if (wait != null) {
      _kick(wait);
      return;
    }
    await _start();
  }

  static void _kick(Duration d) {
    if (!_wanted) return;
    _kickT?.cancel();
    _kickT = Timer(d, () {
      _kickT = null;
      _keep();
    });
  }

  static Future<void> _start() async {
    if (!_wanted || _starting) return;
    _starting = true;
    try {
      // Bluetooth вимкнено — не просимо ввімкнути щохвилини (це не дія людини), лише показуємо підказку
      final bt = await FlutterBluePlus.adapterState.first.timeout(const Duration(seconds: 3));
      btOff.value = bt == BluetoothAdapterState.off;
      if (bt != BluetoothAdapterState.on || !_wanted) return;
      // тим часом почала сторінка пошуку — слухаємо її пошук, без зайвого старту
      if (!(FlutterBluePlus.isScanningNow && AirSensorScanner.wide && !_deaf)) {
        // почуте йде в [heard] через [noteScan] — разом із тим, що чують інші пошуки
        await AirSensorScanner.scanWide();
      }
      _listenSince ??= DateTime.now();
      _failAt = null;
    } catch (e) {
      _failAt = DateTime.now();
      debugPrint('[tags] scan: $e');
    } finally {
      _starting = false;
    }
  }

  /// Телефону треба слухати мітки, а Bluetooth на ньому вимкнено.
  static final btOff = ValueNotifier<bool>(false);

  /// «Увімкнути» з підказки: Android спитає дозволу, далі пошук іде сам.
  static Future<void> turnOnBt() async {
    try {
      await FlutterBluePlus.turnOn();
    } catch (e) {
      debugPrint('[tags] bt on: $e');
    }
    await _keep();
  }

  /// Скільки секунд телефон уже слухає ефір для міток (null — не слухає).
  static int? get listenAge {
    final t = _listenSince;
    return t == null || _listeners == 0 || _paused ? null : DateTime.now().difference(t).inSeconds;
  }

  /// Чи слухати телефоном, поки мітки на екрані: станції немає на зв'язку або вона якоїсь мітки зараз
  /// не чує (не прив'язана, загубила, брелок не поруч). Коли станція чує всі — батарею телефона бережемо.
  static bool phoneNeeded(Station st, [List<TagView>? list]) {
    final l = list ?? views(st);
    return l.isNotEmpty && (!_live(st) || l.any((v) => !v.stationHears));
  }

  // Усе, що чує будь-який пошук телефона (сторінка пошуку, «Додати мітку», підключення до станції),
  // теж іде в [heard]: інакше картки казали б «ніхто не чує», хоча пошук мітку бачить.
  static final Map<String, SensorSeen> _found = {};
  static StreamSubscription<List<ScanResult>>? _ear;
  static StreamSubscription<bool>? _scanWatch;
  static Timer? _earTick;
  static DateTime? _listenSince;
  static const _bthomeUuid = '0000fcd2-0000-1000-8000-00805f9b34fb';

  static void _hookScans() {
    if (kIsWeb || (_ear != null && _scanWatch != null)) return;
    // сторінка пошуку, що закривається, не гасить пошук, поки мітки на екрані
    AirSensorScanner.keepScan = () => _wanted;
    try {
      _ear ??= FlutterBluePlus.onScanResults.listen(noteScan, onError: (Object e) => debugPrint('[tags] scan: $e'));
      var first = true;
      _scanWatch ??= FlutterBluePlus.isScanning.listen((on) {
        if (first) {
          first = false; // спершу — поточний стан, це не подія
          return;
        }
        scanChanged(on);
      });
    } catch (e) {
      debugPrint('[tags] scan hook: $e');
    }
  }

  /// Пошук (будь-чий) почався чи зупинився: рахуємо старти; зупинився — за кілька секунд почати свій знову.
  @visibleForTesting
  static void scanChanged(bool on, {DateTime? now}) {
    final t = now ?? DateTime.now();
    if (on) {
      _starts.add(t);
      _scanFrom = t;
    } else {
      _scanFrom = null;
      _kick(restartAfter);
    }
  }

  /// Датчик, який телефон востаннє чув у самоописі кожної мітки зі списку (prefs tags_sensor), — щоб помітити
  /// заміну датчика, навіть коли її зробили, поки додаток був закритий.
  static Map<String, String> _sensors = {};

  /// Заміни датчиків, які помітив телефон: MAC → що було, що стало, коли (prefs tags_swaps).
  static final swaps = ValueNotifier<Map<String, SensorSwap>>({});

  static void _noteSensor(String mac, Object? sensor) {
    // «немає» — датчик витягли або він ще не відповів: це не новий датчик, чекаємо, що знайде мітка
    if (sensor is! String || sensor.isEmpty || sensor == sensorModels[0] || byMac(mac) == null) return;
    final was = _sensors[mac];
    if (was == sensor) return;
    _sensors[mac] = sensor;
    if (was != null) swaps.value = {...swaps.value, mac: SensorSwap(was, sensor, DateTime.now())};
    if (inDemo) return;
    unawaited(
      SharedPreferences.getInstance().then((p) async {
        await p.setString('tags_sensor', jsonEncode(_sensors));
        await p.setString(
          'tags_swaps',
          jsonEncode({
            for (final e in swaps.value.entries) e.key: [e.value.from, e.value.to, e.value.at.millisecondsSinceEpoch],
          }),
        );
      }),
    );
  }

  /// Нещодавня (до доби) заміна датчика мітки; null — не було.
  static SensorSwap? swapOf(String mac, {DateTime? now}) {
    final s = swaps.value[mac.toUpperCase()];
    return s == null || (now ?? DateTime.now()).difference(s.at) > const Duration(days: 1) ? null : s;
  }

  /// Самоопис мітки, який телефон чув за останні 15 хв: що міряє датчик зараз (null — не чув або давно).
  static List? _freshParams(SensorSeen? h, DateTime now) {
    final at = h?.descAt, ps = h?.vals['params'];
    if (at == null || now.difference(at) > const Duration(minutes: 15) || ps is! List || ps.isEmpty) return null;
    return ps;
  }

  /// Дані станції без того, чого мітка вже не міряє (датчик замінили, а станція ще пам'ятає старі значення):
  /// звіряємо зі свіжим самоописом, який чув телефон.
  static Map<String, dynamic> trimToTag(String mac, Map<String, dynamic> vals, {DateTime? now}) =>
      _trim(vals, heard.value[mac.toUpperCase()], now ?? DateTime.now());

  static Map<String, dynamic> _trim(Map<String, dynamic> vals, SensorSeen? h, DateTime now) {
    final ps = _freshParams(h, now);
    if (ps == null) return vals;
    return {
      for (final e in vals.entries)
        if (keepParam(e.key, ps)) e.key: e.value,
    };
  }

  /// Який датчик на мітці зараз — за свіжим самоописом, який чув телефон; null — не чув.
  static String? sensorNow(String mac, {DateTime? now}) {
    final h = heard.value[mac.toUpperCase()];
    return _freshParams(h, now ?? DateTime.now()) == null ? null : h!.vals['sensor'] as String?;
  }

  /// Як телефон чує мітку зараз — за тими самими правилами, що й картки (до 3 пропущених пакетів — «поруч»):
  /// (ok | gaps, вік даних с, дБм); null — не чує.
  static (String, int, int?)? phoneHearing(String mac, {DateTime? now}) =>
      hearingOf(heard.value[mac.toUpperCase()], now: now);

  static (String, int, int?)? hearingOf(SensorSeen? h, {DateTime? now}) {
    if (h == null) return null;
    final age = max(0, (now ?? DateTime.now()).difference(h.seen).inSeconds);
    final l = TagView.linkOf(age, TagView.limitsFor((h.vals['period'] as num?)?.toDouble(), station: false));
    return l == 'lost' ? null : (l, age, h.rssi);
  }

  /// Результати пошуку телефона → [heard]: лише мітки (BTHome чи опис AirSensor), час — коли пакет прийшов.
  @visibleForTesting
  static void noteScan(List<ScanResult> results) {
    if (results.isNotEmpty) _lastAny = DateTime.now();
    var changed = false;
    for (final r in results) {
      final mac = r.device.remoteId.str.toUpperCase();
      final old = _found[mac];
      if (old != null && !r.timeStamp.isAfter(old.seen)) continue; // той самий пакет у списку ще раз
      final ad = r.advertisementData;
      List<int>? sd;
      for (final e in ad.serviceData.entries) {
        if (e.key.str128.toLowerCase() == _bthomeUuid) sd = e.value;
      }
      final md = ad.manufacturerData[0xFFFF];
      final isAs = md != null && md.length >= 2 && md[0] == 0x41 && md[1] == 0x53;
      if (sd == null && !isAs) continue;
      final s = _found.putIfAbsent(mac, () => SensorSeen(mac, device: r.device));
      final nm = tagAdvName(ad.advName, mac, isAs);
      if (nm.isNotEmpty) s.name = nm;
      s.rssi = r.rssi;
      s.seen = r.timeStamp;
      s.airsensor |= isAs;
      try {
        mergeTagPacket(
          s,
          sd == null ? null : (parseBthome(sd)..remove('packet')),
          isAs ? parseDescriptor(md) : null,
          at: r.timeStamp,
        );
        if (isAs) _noteSensor(mac, s.vals['sensor']);
      } catch (e) {
        // незрозумілий пакет не має зупиняти решту: інакше картки не дізнаються, що телефон мітку чує
        debugPrint('[tags] пакет $mac: $e');
      }
      PhoneSeen.note(mac, r.rssi);
      changed = true;
    }
    // пакети йдуть часто — картки оновлюємо не частіше ніж раз на пів секунди
    if (changed) {
      _earTick ??= Timer(const Duration(milliseconds: 500), () {
        _earTick = null;
        heard.value = Map.of(_found);
        unawaited(_sendHeard());
      });
    }
  }

  /// Пошукати ще раз (потягнути список вниз): пошук не йде чи глухий — почати знову.
  static Future<void> rescan() => _keep();

  static Future<void> unlisten() async {
    _listeners = max(0, _listeners - 1);
    if (_listeners > 0) return;
    _dog?.cancel();
    _dog = null;
    _kickT?.cancel();
    _kickT = null;
    _listenSince = null;
    btOff.value = false;
    // широкий пошук міток зупиняємо; чужий (підключення до станції чи мітки) хай іде
    if (!kIsWeb && AirSensorScanner.wide) {
      try {
        await FlutterBluePlus.stopScan();
      } catch (_) {}
    }
  }

  /// Додаток згорнули — пошук стоїть; повернулись — іде знову (якщо ще не йде).
  /// inactive — лише втратили фокус (шторка, знімок екрана, діалог Android): додаток видно, пошук іде далі.
  @visibleForTesting
  static void lifecycle(AppLifecycleState s) {
    if (s == AppLifecycleState.inactive) return;
    final bg = s != AppLifecycleState.resumed;
    if (bg == _paused) return;
    _paused = bg;
    if (bg) {
      _listenSince = null; // повернемось — «телефон шукає…» знову з нуля
      _kickT?.cancel();
      _kickT = null;
    } else {
      _keep();
    }
  }

  @visibleForTesting
  static bool get paused => _paused;

  /// Історія значення мітки з сервера (станція шле дані прив'язаних міток: out_<param> / x<4 hex>_<param>).
  /// Порожньо — сервер не налаштовано або даних немає.
  static Future<List<List<double>>> hubHistory(TagView t, String key, {int hours = 24}) async {
    final c0 = await Connector.savedCloud();
    if (c0 == null) return [];
    final c = await Connector.hubAuth(c0);
    final base = hubBase(c);
    if (base == null) return [];
    final k = t.outdoor ? 'out_$key' : 'x${t.shortMac.toLowerCase()}_$key';
    final u = base.replace(
      path: '/api/${c.deviceId}/history',
      queryParameters: {'key': k, 'hours': '$hours', 'points': '240'},
    );
    final r = await http
        .get(
          u,
          headers: {
            if (c.user.isNotEmpty || c.pass.isNotEmpty)
              'Authorization': 'Basic ${base64Encode(utf8.encode('${c.user}:${c.pass}'))}',
          },
        )
        .timeout(const Duration(seconds: 20));
    if (r.statusCode != 200) throw Exception('сервер: HTTP ${r.statusCode}');
    final j = jsonDecode(utf8.decode(r.bodyBytes));
    return [
      for (final p in (j is Map ? j['pts'] as List? : null) ?? const [])
        if (p is List && p.length >= 2 && p[0] is num && p[1] is num)
          [(p[0] as num).toDouble(), (p[1] as num).toDouble()],
    ];
  }

  /// Коли телефон востаннє передав на сервер живі дані мітки: MAC → час переданого пакета.
  static final sent = ValueNotifier<Map<String, DateTime>>({});

  /// Як часто телефон передає на сервер дані кожної мітки, яку чує лише він.
  static const sendEvery = Duration(seconds: 60);
  static bool _uploading = false;
  static DateTime? _upFail;
  static final _keyRe = RegExp(r'^[a-z0-9_]{1,30}$');

  /// Тести: підмінити сервер — (адреса, заголовки, тіло) → HTTP-код.
  @visibleForTesting
  static Future<int> Function(Uri u, Map<String, String> headers, String body)? fakePost;

  /// Що з почутого телефоном пора передати на сервер: (MAC, префікс ключів, запис [seq, ts, {параметр: число}]).
  /// Лише мітки зі списку, які телефон чує, а станція — ні (не прив'язана, далеко, вимкнена), і кожну не частіше
  /// ніж раз на [sendEvery]. Ключі ті самі, що в станції (out_ / x<4 hex>_), тож історія на сервері без дірок.
  /// seq — мінус час пакета: справжні записи журналу мітки мають seq ≥ 0 і з ним не переплутаються, а дані
  /// станції чи іншого телефона за ті самі ±30 с сервер не дублює (POST tag_log, PROTOCOL.md §7).
  @visibleForTesting
  static List<(String, String, List<Object>)> toSend(
    List<TagView> list,
    Map<String, SensorSeen> heardNow,
    Map<String, DateTime> last,
  ) {
    final out = <(String, String, List<Object>)>[];
    for (final v in list) {
      final h = heardNow[v.mac];
      if (h == null || !v.phoneHears || v.stationHears) continue;
      final l = last[v.mac];
      if (l != null && h.seen.difference(l) < sendEvery) continue;
      final vals = <String, num>{
        for (final e in h.vals.entries)
          if (e.value is num && !_metaKeys.contains(e.key) && _keyRe.hasMatch(e.key)) e.key: e.value as num,
      };
      if (vals.isEmpty) continue;
      final ts = h.seen.millisecondsSinceEpoch ~/ 1000;
      // якість повітря рахує не мітка: удома — станція, тут — телефон (без неї історія й звіти брелока її не мали)
      if (vals.containsKey('gas_resistance')) vals.addAll(WithMe.airOf(v.mac, ts));
      out.add((v.mac, v.outdoor ? 'out_' : 'x${v.shortMac.toLowerCase()}_', [-ts, ts, vals]));
    }
    return out;
  }

  /// Передати на сервер те, що чує лише телефон ([toSend]). Сервер не налаштовано чи не відповів —
  /// наступна спроба за 5 хв.
  static Future<void> _sendHeard() async {
    if (_uploading || kIsWeb || inDemo) return;
    final f = _upFail;
    if (f != null && DateTime.now().difference(f) < const Duration(minutes: 5)) return;
    final st = _st;
    final due = toSend(
      st == null ? viewsFrom(const {}, heard.value, tags.value, includeHidden: true) : views(st, includeHidden: true),
      heard.value,
      sent.value,
    );
    if (due.isEmpty) return;
    _uploading = true;
    try {
      final x = await Diary.ctx();
      if (x == null) throw Exception('сервер не налаштовано');
      final u = x.$1.replace(path: '/api/${x.$3}/tag_log');
      for (final (mac, prefix, row) in due) {
        final body = jsonEncode({
          'mac': mac,
          'prefix': prefix,
          'rows': [row],
        });
        final post = fakePost;
        final code = post != null
            ? await post(u, x.$2, body)
            : (await http.post(u, headers: x.$2, body: body).timeout(const Duration(seconds: 20))).statusCode;
        if (code != 200) throw Exception('сервер: HTTP $code');
        sent.value = {...sent.value, mac: DateTime.fromMillisecondsSinceEpoch((row[1] as int) * 1000)};
      }
      _upFail = null;
    } catch (e) {
      _upFail = DateTime.now();
      debugPrint('[tags] на сервер: $e');
    } finally {
      _uploading = false;
    }
  }

  /// Тести: передати зараз, без чекання на пакети й без паузи після невдачі.
  @visibleForTesting
  static Future<void> sendHeardNow() {
    _upFail = null;
    return _sendHeard();
  }

  /// Демо: назви й кімнати для міток демо-станції + одна мітка, яку чує лише телефон.
  static Future<void> demo(Station st) async {
    OutdoorWind.set(12); // вітер для «відчувається як» без запиту прогнозу
    await syncFromStation(st);
    if (tags.value.any((t) => t.name.isNotEmpty)) return;
    const names = {'01': 'Надворі', '22': 'Спальня', '5A': 'Дитяча', '0C': 'Брелок'};
    final l = snapshot();
    for (final t in l) {
      final n = names[t.mac.substring(t.mac.length - 2)];
      if (n != null) {
        t.name = n;
        if (t.group.isEmpty) t.group = n;
      }
    }
    final phone = SensorSeen('D4:8A:FC:12:44:B7')
      ..name = 'AirSensor 44B7'
      ..rssi = -58
      ..airsensor = true
      ..seen = DateTime.now().subtract(const Duration(seconds: 20));
    phone.vals.addAll({'temperature': 27.8, 'humidity': 71, 'battery': 64, 'sensor': 'BME280', 'fw': '1.4'});
    heard.value = {phone.mac: phone};
    l.add(TagMeta(phone.mac, name: 'Теплиця', group: 'Двір', kind: 'outdoor'));
    await setGroupOrder(['Спальня', 'Дитяча', 'Надворі', 'Двір']);
    await _save(l, push: false);
  }
}

class _Life with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) => TagStore.lifecycle(s);
}

/// Заміна датчика на мітці: що було, що стало і коли телефон це помітив.
class SensorSwap {
  const SensorSwap(this.from, this.to, this.at);
  final String from, to;
  final DateTime at;
}
