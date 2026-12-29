import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import '../ui/common.dart';
import 'alerts.dart';
import 'tag_last.dart';
import 'tag_store.dart';

/// Дім з кімнатами: станція — одне з джерел, як мітка («Станція: вітальня», «Мітка: спальня»,
/// «Мітка: надворі»). Картка кімнати бере найточніше з усього, що в ній є: CO₂, VOC і пил — зі станції,
/// температуру й вологість — зі станції, а без неї — з найсвіжішої мітки.
///
/// Станцій може бути кілька: кожна — ще одне джерело у своїй кімнаті. Зараз додаток тримає одну,
/// тому [build] уже приймає список станцій, а [RoomSource.id] відрізняє їх за назвою.

/// Одне джерело даних у кімнаті.
class RoomSource {
  RoomSource.station(this.id, this.title, this.values, {this.age, this.fresh = true}) : tag = null;
  RoomSource.tag(TagView t)
    : tag = t,
      id = t.mac,
      title = t.title,
      values = t.values,
      age = t.age,
      fresh = !t.stale;

  final String id, title;
  final Map<String, num> values;
  final int? age;

  /// Дані живі: станція на зв'язку / мітку чують.
  final bool fresh;
  final TagView? tag;
  bool get isStation => tag == null;
}

/// Кімната з джерелами і найкращими значеннями.
class Room {
  Room(this.name, {this.outdoor = false, this.carry = false});

  /// '' — кімнату не задано.
  final String name;
  final bool outdoor, carry;
  final List<RoomSource> sources = [];

  /// Показник → (значення, звідки).
  final Map<String, (num, RoomSource)> best = {};

  bool get hasStation => sources.any((s) => s.isStation);
  bool get anyFresh => sources.any((s) => s.fresh);

  /// Лише одна мітка й нічого більше — картка веде одразу на сторінку мітки (з історією й графіками).
  TagView? get onlyTag => sources.length == 1 && !sources.first.isStation ? sources.first.tag : null;

  /// Скільки секунд тому найсвіжіші з показаних значень (коли жодне джерело зараз не на зв'язку).
  int? get lastAge {
    int? a;
    for (final b in best.values) {
      final x = b.$2.age;
      if (x != null && (a == null || x < a)) a = x;
    }
    return a;
  }
  String get title => name.isNotEmpty ? name : (carry ? kCarryGroup : 'Без кімнати');

  /// Що оцінюємо: надворі клімат — не «норма кімнати», тож лише пил.
  List<String> get judged => outdoor ? const ['pm2_5', 'pm10'] : Rooms.keys;

  /// Найгірший показник: (рівень 0..2, ключ) або null, коли оцінювати нічого.
  (int, String)? get worst {
    (int, String)? w;
    for (final k in judged) {
      final b = best[k];
      if (b == null || !b.$2.fresh) continue;
      final l = normLevel(k, b.$1);
      if (l != null && (w == null || l > w.$1)) w = (l, k);
    }
    return w;
  }
}

class Rooms {
  /// Готові кімнати: вибрати одним дотиком (своя назва — теж можна).
  static const presets = [
    'Вітальня',
    'Спальня',
    'Дитяча',
    'Кухня',
    'Кабінет',
    'Ванна',
    'Коридор',
    'Балкон',
    'Надворі',
    'Теплиця',
    'Гараж',
    'Підвал',
    'Дача',
  ];

  /// Готові кімнати, яких ще немає серед [taken] (без різниці у великих літерах).
  static List<String> freePresets(Iterable<String> taken, {bool indoorOnly = false}) => [
    for (final p in presets)
      if (!taken.any((t) => same(t, p)) && !(indoorOnly && p == kOutdoorGroup)) p,
  ];

  /// Головні показники кімнати в порядку показу.
  static const keys = ['temperature', 'humidity', 'co2', 'pm2_5', 'voc_index'];

  /// Повітря (не клімат): у станції точніше, ніж у мітки.
  static const _air = {'co2', 'voc_index', 'nox_index', 'pm1_0', 'pm2_5', 'pm4_0', 'pm10', 'aqi'};

  /// Кімната станції, як вона її повідомляє (state.room, станція 7.04). Пам'ятається й без зв'язку —
  /// для «Де я» у фоні.
  static final stationRoom = ValueNotifier<String>('');
  static const _key = 'station_room';
  static Station? _st;

  static Future<void> load() async {
    try {
      stationRoom.value = (await SharedPreferences.getInstance()).getString(_key) ?? '';
    } catch (_) {}
  }

  /// Збережена кімната станції (з фону, де [stationRoom] ще не завантажено).
  static Future<String> saved() async {
    if (stationRoom.value.isNotEmpty) return stationRoom.value;
    try {
      return (await SharedPreferences.getInstance()).getString(_key) ?? '';
    } catch (_) {
      return '';
    }
  }

  static void attach(Station st) {
    if (identical(_st, st)) return;
    _st = st;
    st.addListener(() => _follow(st));
    _follow(st);
  }

  static DateTime _airAt = DateTime(0);

  /// Мітки, у яких оцінка повітря вже відкалібрована й свіжа: (MAC, де, якість). Надворі не рахуємо; де VOC міряє
  /// станція — вона точніша, про неї каже [Alerts.check].
  static List<(String, String, num)> tagAir(List<Room> rooms) => [
    for (final r in rooms)
      if (!r.outdoor && !r.best.containsKey('voc_index'))
        for (final s in r.sources)
          if (!s.isStation && s.fresh && s.values['iaq'] != null && (s.values['iaq_cal'] ?? 100) >= 100)
            (s.id, r.carry ? 'Біля вас' : (r.name.isNotEmpty ? r.name : s.title), s.values['iaq']!),
  ];

  static void _tagAlerts(Station st) {
    if (kIsWeb || st.isDemo || st.state == null || DateTime.now().difference(_airAt).inSeconds < 60) return;
    _airAt = DateTime.now();
    for (final (mac, where, iaq) in tagAir(build([st]))) {
      unawaited(Alerts.checkTagAir(mac, where, iaq));
    }
  }

  static void _follow(Station st) {
    _tagAlerts(st);
    final r = st.state?['room'];
    if (r is! String || r == stationRoom.value) return;
    stationRoom.value = r;
    SharedPreferences.getInstance().then((p) => p.setString(_key, r)).catchError((_) => true);
  }

  /// Станція вміє кімнату (7.04+): у її стані є поле room.
  static bool supported(Station st) => st.state?.containsKey('room') == true;

  /// Поставити станцію в кімнату [room] ('' — зняти). → null або текст помилки.
  static Future<String?> setStationRoom(Station st, String room) async {
    final r = room.split(RegExp(r'\s+')).where((e) => e.isNotEmpty).join(' ');
    if (r.length > 24) return 'Назва кімнати — до 24 символів';
    if (!supported(st)) return 'Оновіть станцію до 7.04, щоб задати їй кімнату';
    final ok = await st.saveSettings({'station_room': r});
    if (!ok) return st.error ?? 'Станція не прийняла';
    st.state?['room'] = r;
    _follow(st);
    return null;
  }

  static bool same(String a, String b) => a.isNotEmpty && a.toLowerCase() == b.toLowerCase();

  static bool _stationLive(Station st) => st.connected && !st.stationOffline && st.state != null;

  /// Кімнати дому з джерелами: станції у своїх кімнатах, мітки — у своїх (брелоки — окремо, «З собою»).
  /// Порядок — як кімнати міток ([TagStore.groups]), кімната станції без міток — першою.
  static List<Room> build(List<Station> stations, {List<TagView>? tags}) {
    final rooms = <String, Room>{};
    Room at(String name, {bool outdoor = false, bool carry = false}) {
      final k = name.toLowerCase();
      return rooms[k] ??= Room(name, outdoor: outdoor, carry: carry);
    }

    for (final st in stations) {
      if (st.state == null) continue;
      final s = (st.state?['sensors'] as Map?) ?? const {};
      final name = '${st.state?['name'] ?? 'Станція'}';
      final room = st.state?['room'] is String ? st.state!['room'] as String : (identical(st, _st) ? stationRoom.value : '');
      final vals = <String, num>{
        for (final e in s.entries)
          if (e.value is num) '${e.key}': e.value as num,
      };
      at(room).sources.add(RoomSource.station(name, name, vals, fresh: _stationLive(st)));
    }
    final views = tags ?? (stations.isEmpty ? <TagView>[] : TagStore.views(stations.first));
    final ext = stations.isEmpty ? const <String, Map>{} : TagStore.stationExt(stations.first);
    for (final t in views) {
      // нічого не відомо (мітку не чути, станція після перезапуску значень не пам'ятає) — спитати сервер
      if (t.values.isEmpty) TagLast.want(t, params: (ext[t.mac]?['params'] as List?)?.map((e) => '$e').toList());
      final (g, outdoor, carry) = _placeOf(t);
      at(g, outdoor: outdoor, carry: carry).sources.add(RoomSource.tag(t));
    }
    return _finish(rooms.values.toList(), TagStore.groups());
  }

  /// Те саме без [Station] під рукою — для віджетів, зокрема у фоні: [state] — стан станції (null — станції
  /// немає), [stationAge] — вік її даних, с. Мітки без кімнати не зливаються в одну «Без кімнати»: у кожної
  /// своя плитка з її назвою. [order] — порядок кімнат, як у додатку.
  static List<Room> fromState(
    Map<String, dynamic>? state,
    List<TagView> views, {
    String room = '',
    int? stationAge,
    bool fresh = true,
    List<String> order = const [],
  }) {
    final rooms = <String, Room>{};
    final loose = <Room>[];
    if (state != null) {
      final vals = <String, num>{
        for (final e in ((state['sensors'] as Map?) ?? const {}).entries)
          if (e.value is num) '${e.key}': e.value as num,
      };
      final name = '${state['name'] ?? 'Станція'}';
      final src = RoomSource.station(name, name, vals, age: stationAge, fresh: fresh);
      if (vals.isNotEmpty) {
        room.isEmpty ? loose.add(Room(name)..sources.add(src)) : (rooms[room.toLowerCase()] = Room(room)..sources.add(src));
      }
    }
    for (final t in views) {
      final (g, outdoor, carry) = _placeOf(t);
      final r = g.isEmpty
          ? (Room(t.title, outdoor: outdoor)..sources.add(RoomSource.tag(t)))
          : ((rooms[g.toLowerCase()] ??= Room(g, outdoor: outdoor, carry: carry))..sources.add(RoomSource.tag(t)));
      if (g.isEmpty) loose.add(r);
    }
    return _finish([...rooms.values, ...loose], order);
  }

  /// Куди ставить мітку її місце: (кімната, надворі, брелок).
  static (String, bool, bool) _placeOf(TagView t) {
    if (t.kind == 'carry') return (kCarryGroup, false, true);
    final outdoor = t.kind == 'outdoor';
    return (outdoor && (t.group.isEmpty || t.group == kOutdoorGroup) ? kOutdoorGroup : t.group, outdoor, false);
  }

  /// Вибрати найкращі значення й поставити кімнати в порядку [groups].
  static List<Room> _finish(List<Room> rooms, List<String> groups) {
    for (final r in rooms) {
      _pick(r);
    }
    final order = [for (final g in groups) g.toLowerCase()];
    int rank(Room r) {
      if (r.carry) return 1 << 20;
      if (r.name.isEmpty) return 1 << 19;
      final i = order.indexOf(r.name.toLowerCase());
      if (i >= 0) return i + 1;
      return r.hasStation ? 0 : 1 << 18;
    }

    // sort не зберігає порядок рівних — тримаємо його самі
    final at = {for (final (i, r) in rooms.indexed) r: i};
    return [...rooms]..sort((a, b) {
      final c = rank(a).compareTo(rank(b));
      return c != 0 ? c : at[a]!.compareTo(at[b]!);
    });
  }

  /// Найкраще значення кожного показника: свіже краще за застаріле; повітря — зі станції;
  /// клімат — зі станції, інакше з найсвіжішої мітки.
  static void _pick(Room r) {
    int score(RoomSource s, String k) {
      var v = s.fresh ? 1000 : 0;
      if (s.isStation) v += 500;
      if (_air.contains(k) && s.isStation) v += 200;
      v -= ((s.age ?? 900).clamp(0, 900) ~/ 10);
      return v;
    }

    for (final s in r.sources) {
      for (final e in s.values.entries) {
        final cur = r.best[e.key];
        if (cur == null || score(s, e.key) > score(cur.$2, e.key)) r.best[e.key] = (e.value, s);
      }
    }
  }

  /// Підсумок дому: найгірша кімната. → (рівень, кімната, ключ) або null.
  static (int, Room, String)? worst(List<Room> rooms) {
    (int, Room, String)? w;
    for (final r in rooms) {
      if (r.carry) continue;
      final x = r.worst;
      if (x != null && (w == null || x.$1 > w.$1)) w = (x.$1, r, x.$2);
    }
    return w;
  }

  /// «Спальня: CO₂ 1350 ppm — провітрити» або «Усе в нормі».
  static String advice(int level, Room r, String key) {
    if (level == 0) return 'Усе в нормі';
    final v = r.best[key]?.$1;
    final m = metricByKey(key);
    final u = m?.unit ?? '';
    final val = v == null ? '' : ' ${m?.fmt(v) ?? v}${u.isEmpty ? '' : (u == '%' || u.startsWith('°') ? u : ' $u')}';
    final what = switch (key) {
      'co2' => 'провітрити',
      'voc_index' => 'провітрити, пошукати джерело запаху',
      'pm2_5' || 'pm10' => r.outdoor ? 'вікна краще зачинити' : 'увімкнути очищувач або прибрати пил',
      'humidity' => (v ?? 45) < 30 ? 'сухо — зволожити' : 'волого — провітрити',
      'temperature' => (v ?? 21) < 19 ? 'прохолодно' : 'жарко',
      _ => 'поза нормою',
    };
    return '${r.title}: ${m?.label ?? key}$val — $what';
  }
}
