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
  TagMeta(this.mac, {this.name = '', this.group = '', this.hidden = false, List<String>? show}) : show = show ?? [];
  final String mac;
  String name, group;
  bool hidden;

  /// Ключі значень на картці в порядку важливості (порожньо — автоматично).
  List<String> show;

  TagMeta copy() => TagMeta(mac, name: name, group: group, hidden: hidden, show: List.of(show));

  Map<String, dynamic> toJson() => {'mac': mac, 'name': name, 'group': group, 'hidden': hidden, 'show': show};
  static TagMeta fromJson(Map<String, dynamic> j) => TagMeta(
    '${j['mac']}'.toUpperCase(),
    name: '${j['name'] ?? ''}',
    group: '${j['group'] ?? ''}',
    hidden: j['hidden'] == true,
    show: [for (final e in (j['show'] as List?) ?? const []) '$e'],
  );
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

/// Поточний стан мітки: значення, коли востаннє чули, звідки дані.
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
  });
  final TagMeta meta;
  final Map<String, dynamic> vals;

  /// Скільки секунд тому були дані (null — ще не чули).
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

  String get mac => meta.mac;
  String get shortMac {
    final m = mac.replaceAll(':', '');
    return m.substring(max(0, m.length - 4));
  }

  String get title => meta.name.isNotEmpty
      ? meta.name
      : (fallbackName.isNotEmpty && fallbackName != mac ? fallbackName : 'Мітка $shortMac');
  String get group => meta.group;

  /// Дані давні: понад 15 хв (мітка вимкнена, розрядилась чи далеко).
  bool get stale => age == null || age! > 900;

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
  }

  static Future<void> _save(List<TagMeta> l) async {
    tags.value = List.of(l);
    if (inDemo) return; // демо нічого не записує на телефон
    await (await SharedPreferences.getInstance()).setString(_key, jsonEncode([for (final t in l) t.toJson()]));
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
    final t = l.removeAt(from)..group = l[to > from ? to - 1 : to].group;
    final ti = l.indexWhere((x) => x.mac == target);
    l.insert(from < to ? ti + 1 : ti, t);
    await _save(l);
  }

  /// Перенести мітку в кімнату (у кінець її списку).
  static Future<void> moveToGroup(String mac, String group) async {
    final l = snapshot();
    final i = l.indexWhere((t) => t.mac == mac);
    if (i < 0) return;
    final t = l.removeAt(i)..group = group;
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
    await _save([for (final t in snapshot()) t..group = (t.group == from ? n : t.group)]);
  }

  /// Видалити кімнату: її мітки стають «без кімнати».
  static Future<void> removeGroup(String g) async {
    await setGroupOrder(groups(withEmpty: true).where((x) => x != g).toList());
    await _save([for (final t in snapshot()) t..group = (t.group == g ? '' : t.group)]);
  }

  static Future<void> toggleCollapsed(String g) async {
    final s = Set.of(collapsed.value);
    if (!s.remove(g)) s.add(g);
    collapsed.value = s;
    if (inDemo) return;
    await (await SharedPreferences.getInstance()).setStringList('tags_collapsed', s.toList());
  }

  /// Мітки станції потрапляють у список самі (з назвою зі станції), щоб їх можна було назвати й згрупувати.
  static Future<void> syncFromStation(Station st) async {
    final ext = st.state?['ext'];
    if (ext is! List) return;
    var changed = false;
    final l = List.of(tags.value);
    for (final e in ext) {
      if (e is! Map || e['mac'] == null) continue;
      final mac = '${e['mac']}'.toUpperCase();
      if (l.any((t) => t.mac == mac)) continue;
      // назву не копіюємо: показуємо ту, що на самій мітці, доки людина не дасть свою
      l.add(TagMeta(mac, group: e['outdoor'] == true ? 'Надворі' : ''));
      changed = true;
    }
    if (changed) await _save(l);
  }

  static String _extSig = '';

  /// Справжній список на час демо-режиму (демо показує свої мітки, а ваші — не чіпає).
  static List<TagMeta>? _real;
  static List<String> _realOrder = [];
  static Set<String> _realCollapsed = {};
  static bool _demoFilled = false;
  static bool get inDemo => _real != null;

  static void _enterDemo(Station st) {
    if (!inDemo) {
      _real = tags.value;
      _realOrder = groupOrder.value;
      _realCollapsed = collapsed.value;
      _demoFilled = false;
      tags.value = [];
      groupOrder.value = [];
      collapsed.value = {};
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
    heard.value = {};
  }

  /// Стежити за станцією: нові прив'язані мітки одразу з'являються в списку.
  static void attach(Station st) {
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
      final sig = ext is List
          ? [
              for (final e in ext)
                if (e is Map) '${e['mac']}',
            ].join(',')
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
  static List<TagView> views(Station st, {bool includeHidden = false}) {
    final ext = stationExt(st);
    final now = DateTime.now();
    return [
      for (final t in tags.value)
        if (includeHidden || !t.hidden)
          () {
            final e = ext[t.mac];
            final h = heard.value[t.mac];
            final ea = (e?['age'] as num?)?.toInt();
            final ha = h == null ? null : now.difference(h.seen).inSeconds;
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
            );
          }(),
    ];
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
    const names = {'01': 'Надворі', '22': 'Спальня', '5A': 'Дитяча'};
    final l = snapshot();
    for (final t in l) {
      final n = names[t.mac.substring(t.mac.length - 2)];
      if (n != null) {
        t.name = n;
        t.group = n;
      }
    }
    final phone = SensorSeen('D4:8A:FC:12:44:B7')
      ..name = 'AirSensor 44B7'
      ..rssi = -58
      ..airsensor = true
      ..seen = DateTime.now().subtract(const Duration(seconds: 20));
    phone.vals.addAll({'temperature': 27.8, 'humidity': 71, 'battery': 64, 'sensor': 'BME280', 'fw': '1.4'});
    heard.value = {phone.mac: phone};
    l.add(TagMeta(phone.mac, name: 'Теплиця', group: 'Двір'));
    await setGroupOrder(['Спальня', 'Дитяча', 'Надворі', 'Двір']);
    await _save(l);
  }
}

class _Life with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    TagStore._paused = s != AppLifecycleState.resumed;
    if (!TagStore._paused) TagStore._start();
  }
}
