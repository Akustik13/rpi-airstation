import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'air_sensor.dart';
import 'connector.dart';
import 'photo_send.dart' show hubBase;

/// Як мітка показується в додатку (зберігається на телефоні): назва, кімната/група, порядок,
/// які значення на картці, чи схована з Головної.
class TagMeta {
  TagMeta(this.mac, {this.name = '', this.group = '', this.kind = '', this.hidden = false, List<String>? show})
    : show = show ?? [];
  final String mac;
  String name, group;

  /// Призначення: room — у кімнаті, outdoor — надворі, carry — брелок (носять із собою); '' — само
  /// (надворі, якщо це мітка «Надворі» станції).
  String kind;
  bool hidden;

  /// Ключі значень на картці в порядку важливості (порожньо — автоматично).
  List<String> show;

  TagMeta copy() => TagMeta(mac, name: name, group: group, kind: kind, hidden: hidden, show: List.of(show));

  Map<String, dynamic> toJson() => {
    'mac': mac,
    'name': name,
    'group': group,
    if (kind.isNotEmpty) 'kind': kind,
    'hidden': hidden,
    'show': show,
  };
  static TagMeta fromJson(Map<String, dynamic> j) => TagMeta(
    '${j['mac']}'.toUpperCase(),
    name: '${j['name'] ?? ''}',
    group: '${j['group'] ?? ''}',
    kind: '${j['kind'] ?? ''}',
    hidden: j['hidden'] == true,
    show: [for (final e in (j['show'] as List?) ?? const []) '$e'],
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
const _metaKeys = {'params', 'parts', 'period', 'fw', 'sensor', 'packet', 'rssi', 'count'};

/// Типовий порядок важливості значень на картці.
const tagPriority = [
  'temperature',
  'humidity',
  'co2',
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

  String get mac => meta.mac;
  String get shortMac {
    final m = mac.replaceAll(':', '');
    return m.substring(max(0, m.length - 4));
  }

  String get title => meta.name.isNotEmpty
      ? meta.name
      : (fallbackName.isNotEmpty && fallbackName != mac ? fallbackName : 'Мітка $shortMac');
  String get group => meta.group;

  /// Призначення: вибране людиною чи станцією, інакше «надворі» для мітки «Надворі», решта — кімната.
  String get kind {
    if (meta.kind.isNotEmpty) return meta.kind;
    if (outdoor) return 'outdoor';
    final k = kindOfGroup(meta.group);
    return k.isNotEmpty ? k : 'room';
  }

  /// Брелок: його носять із собою, тож зникнення — не тривога, а «не поруч».
  bool get carry => kind == 'carry';

  /// Де мітка, словами: «Спальня», «Балкон · надворі», «Брелок, з собою»; '' — кімнату не вибрано.
  String get place {
    final g = group;
    return switch (kind) {
      'carry' => g.isEmpty || g == kCarryGroup ? 'Брелок, з собою' : '$g · брелок',
      'outdoor' => g.isEmpty || g == kOutdoorGroup ? 'Надворі' : '$g · надворі',
      _ => g,
    };
  }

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
  List<String> get shown {
    final v = values;
    if (meta.show.isNotEmpty) {
      final l = meta.show.where(v.containsKey).toList();
      if (l.isNotEmpty) return l;
    }
    final l = tagPriority.where(v.containsKey).take(2).toList();
    return l.isNotEmpty ? l : v.keys.take(2).toList();
  }
}

/// Назва й одиниця параметра мітки.
(String, String) paramName(String key) {
  for (final (_, k, n, u) in capParams) {
    if (k == key) return (n, u);
  }
  return (key, '');
}

String fmtParam(String key, Object? v) {
  if (v is! num) return v == null ? '—' : '$v';
  if (key == 'gas_resistance') return '${(v / 1000).toStringAsFixed(v < 10000 ? 1 : 0)} кОм';
  final (_, u) = paramName(key);
  final d = switch (key) {
    'temperature' || 'dewpoint' => 1,
    'voltage' => 2,
    _ => 0,
  };
  final s = v.toStringAsFixed(d);
  if (key == 'temperature' || key == 'dewpoint') return '$s°';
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
  static AirSensorScanner? _scan;
  static int _listeners = 0;
  static Timer? _rescan;
  static bool _paused = false;

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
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
    var g = t.group.trim();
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
      marked |= _dirty.add(t.mac);
      if (st.connected) _deliver(st, t.mac, _metaFor(t, e));
    }
    if (marked) _saveSets();
  }

  /// Надіслати кімнату й тип на станцію; вийшло — станція знову головна для цієї мітки.
  static void _deliver(Station st, String mac, (String, String) m) {
    if (!_sending.add(mac)) return;
    _send(st, mac, m).then((ok) {
      _sending.remove(mac);
      if (!ok) return; // лишається в tags_dirty — спробуємо при наступному підключенні
      _dirty.remove(mac);
      _synced.add(mac);
      _saveSets();
    });
  }

  static Future<bool> _send(Station st, String mac, (String, String) m) =>
      st.command('ext_meta', {'mac': mac, 'room': m.$1, 'kind': m.$2});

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
  static final Set<String> _sending = {};

  static Future<void> _saveSets() async {
    if (inDemo) return;
    final p = await SharedPreferences.getInstance();
    await p.setStringList('tags_synced', _synced.toList());
    await p.setStringList('tags_dirty', _dirty.toList());
  }

  static Future<void> syncFromExt(Object? ext, {Station? station}) async {
    if (ext is! List) return;
    var changed = false, sets = false;
    final live = station != null && station.connected;
    final l = snapshot();
    for (final e in ext) {
      if (e is! Map || e['mac'] == null) continue;
      final mac = '${e['mac']}'.toUpperCase();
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
      if (!_dirty.contains(mac) && !_synced.contains(mac)) {
        // уперше бачимо станцію 7.01: на ній ще типове, а на телефоні вибрано — переносимо на станцію
        final typical =
            (kind == 'room' && room.isEmpty) || (e['outdoor'] == true && kind == 'outdoor' && room == kOutdoorGroup);
        final mine = _metaFor(t, e);
        if (typical && (mine.$1 != room || mine.$2 != kind) && (t.group.isNotEmpty || t.kind.isNotEmpty)) {
          _dirty.add(mac);
        } else {
          _synced.add(mac);
        }
        sets = true;
      }
      if (_dirty.contains(mac)) {
        if (live) _deliver(station, mac, _metaFor(t, e));
        continue; // своє, доки не дійде до станції
      }
      if (t.kind != kind || t.group != g) {
        t
          ..kind = kind
          ..group = g;
        changed = true;
      }
    }
    if (sets) await _saveSets();
    if (changed) await _save(l, push: false);
  }

  static String _extSig = '';

  /// Справжній список на час демо-режиму (демо показує свої мітки, а ваші — не чіпає).
  static List<TagMeta>? _real;
  static List<String> _realOrder = [];
  static Set<String> _realCollapsed = {}, _realSynced = {}, _realDirty = {};
  static bool _demoFilled = false;
  static bool get inDemo => _real != null;

  static void _enterDemo(Station st) {
    if (!inDemo) {
      _real = tags.value;
      _realOrder = groupOrder.value;
      _realCollapsed = collapsed.value;
      _realSynced = _synced;
      _realDirty = _dirty;
      _demoFilled = false;
      tags.value = [];
      groupOrder.value = [];
      collapsed.value = {};
      _synced = {};
      _dirty = {};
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
          ? '${st.connected}:${[for (final e in ext)
              if (e is Map) '${e['mac']}|${e['room'] ?? ''}|${e['kind'] ?? ''}'].join(',')}'
          : '';
      if (sig == _extSig) return;
      _extSig = sig;
      syncFromStation(st);
    }

    st.addListener(check);
    check();
    WidgetsBinding.instance.addObserver(_Life());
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
    includeHidden: includeHidden,
  );

  /// Те саме без станції під рукою (віджет у фоні): записи state.ext, почуте телефоном, список міток.
  /// [stateTs] — коли станція зібрала стан (для архіву: «вік» даних росте, поки стан лежить).
  static List<TagView> viewsFrom(
    Map<String, Map> ext,
    Map<String, SensorSeen> heardNow,
    List<TagMeta> metas, {
    num? stateTs,
    bool includeHidden = false,
    DateTime? now,
  }) {
    final t0 = now ?? DateTime.now();
    final nowS = t0.millisecondsSinceEpoch / 1000;
    final lag = stateTs == null ? 0 : max(0, (nowS - stateTs).round());
    return [
      for (final t in metas)
        if (includeHidden || !t.hidden)
          () {
            final e = ext[t.mac];
            final h = heardNow[t.mac];
            final last = e?['last'];
            final ea = last is num
                ? max(0, (nowS - last).round())
                : ((e?['age'] as num?)?.toInt() == null ? null : (e!['age'] as num).toInt() + lag);
            final ha = h == null ? null : t0.difference(h.seen).inSeconds;
            final useStation = e != null && (ha == null || (ea != null && ea <= ha));
            final hv = h?.vals ?? const <String, dynamic>{};
            return TagView(
              t,
              vals: useStation ? Map<String, dynamic>.from((e['vals'] as Map?) ?? {}) : Map.of(hv),
              age: useStation ? ea : ha,
              rssi: useStation ? (e['rssi'] as num?)?.toInt() : h?.rssi,
              via: useStation ? 'через станцію' : (h != null ? 'телефон поруч' : ''),
              station: e != null,
              outdoor: e?['outdoor'] == true,
              fallbackName: '${e?['name'] ?? h?.name ?? ''}',
              info: {
                if ((e?['sensor'] ?? hv['sensor']) != null) 'sensor': e?['sensor'] ?? hv['sensor'],
                if ((e?['fw'] ?? hv['fw']) != null) 'fw': e?['fw'] ?? hv['fw'],
                if (e?['pwr'] != null) 'pwr': e!['pwr'],
              },
              fromStation: useStation,
              stationAge: ea,
              stationPeriod: e == null ? null : _stationPeriod(e),
              // стан станції давній (вона офлайн) — її «на зв'язку» вже нічого не каже, рахуємо за віком
              stationLink: lag > 90 ? null : e?['link']?.toString(),
              stationMiss: lag > 90 ? null : (e?['miss'] as num?)?.toInt(),
              phoneAge: ha,
              phonePeriod: (hv['period'] as num?)?.toDouble(),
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
  /// Пошук сам перезапускається (Android зупиняє його через хвилину) і стоїть, поки додаток згорнуто.
  static Future<void> listen() async {
    _listeners++;
    if (_scan != null || kIsWeb) return;
    _scan = AirSensorScanner();
    _rescan = Timer.periodic(const Duration(seconds: 65), (_) => _start());
    await _start();
  }

  static Future<void> _start() async {
    if (_scan == null || _paused) return;
    try {
      await _scan!.start(() => heard.value = Map.of(_scan?.found ?? {}));
    } catch (e) {
      debugPrint('[tags] scan: $e');
    }
  }

  /// Пошукати ще раз (потягнути список вниз).
  static Future<void> rescan() => _start();

  static Future<void> unlisten() async {
    _listeners = max(0, _listeners - 1);
    if (_listeners > 0) return;
    _rescan?.cancel();
    _rescan = null;
    final s = _scan;
    _scan = null;
    await s?.stop();
  }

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

  /// Демо: назви й кімнати для міток демо-станції + одна мітка, яку чує лише телефон.
  static Future<void> demo(Station st) async {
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
  void didChangeAppLifecycleState(AppLifecycleState s) {
    TagStore._paused = s != AppLifecycleState.resumed;
    if (!TagStore._paused) TagStore._start();
  }
}
