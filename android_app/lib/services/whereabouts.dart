import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter/widgets.dart' show AppLifecycleState, ValueNotifier, WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'air_sensor.dart';
import 'alerts.dart';
import 'diary.dart' show Diary;
import 'keep_alive.dart' show KeepService;
import 'rooms.dart';
import 'rooms_widget.dart' show RoomsWidgetSync;
import 'tag_store.dart';
import 'where_log.dart';
import 'where_service.dart';
import 'with_me.dart';

/// «Де я»: телефон час від часу дивиться, що поруч — свій брелок, мітки в кімнатах (спальня окремо), станція,
/// за бажанням — де він сам, — і шле це серверу (`POST /api/<id>/whereabouts`). Щоденник самопочуття тоді бере
/// температуру, вологість, CO₂ і пил там, де людина, а не лише станції. Правила вибору — [decide]
/// (той самий порядок, що в server/hub/whereabouts.py).
///
/// Як часто слухати й чи брати координати — вирішує людина ([WhereCfg], сторінка «Де я»).
///
/// Ті самі перевірки живлять «Зі мною» ([WithMe]): не вдома з брелоком — його дані у віджеті. Для цього телефон
/// слухає мітки у фоні раз на ~15 хв, навіть коли сам «Де я» вимкнено (тоді нічого не шле на сервер).

/// Налаштування «Де я» (prefs `where_*`).
class WhereCfg {
  WhereCfg({
    this.on = false,
    this.preset = 'balanced',
    this.listen = 'bg',
    this.every = 15,
    this.scanS = 12,
    this.geo = 'coarse',
    this.trackM = 0,
    this.send = true,
    this.homeR = 300,
    List<String>? wear,
    this.bed = '',
  }) : wear = wear ?? [];

  /// Визначати, де людина (вимкнено — нічого не слухаємо й не шлемо).
  bool on;

  /// eco | balanced | precise | custom — готовий набір нижчих налаштувань.
  String preset;

  /// Коли слухати мітки: open — лише коли додаток відкритий; bg — ще й у фоні раз на ~15 хв;
  /// fg — постійно у фоні (служба зі сповіщенням), раз на [every] хв.
  String listen;

  /// Хвилин між перевірками, поки додаток відкритий або в режимі fg.
  int every;

  /// Скільки секунд слухати ефір за одну перевірку (мітки шлють пакет раз на 1–10 с).
  int scanS;

  /// Геолокація: off | coarse (приблизно, мережа) | fine (точно, GPS).
  String geo;

  /// Трек: додаткова точка, коли телефон зрушив на стільки метрів (0 — лише під час перевірок). Лише в режимі fg.
  int trackM;

  /// Надсилати на сервер (без цього щоденник не знає, де людина; лише картка на телефоні).
  bool send;

  /// Далі від дому (станції) — «не вдома», м.
  int homeR;

  /// Брелоки людини (MAC). Порожньо — усі мітки з типом «Брелок».
  List<String> wear;

  /// Мітка спальні (MAC). Порожньо — мітка в кімнаті «Спальня», якщо така є; «-» — без спальні.
  String bed;

  static const presets = ['eco', 'balanced', 'precise'];
  static const presetNames = {'eco': 'Ощадливо', 'balanced': 'Збалансовано', 'precise': 'Точно', 'custom': 'Свій'};
  static const presetHints = {
    'eco': 'Лише коли додаток відкритий. Без геолокації. Батарея — майже нічого.',
    'balanced': 'Ще й у фоні раз на ~15 хв, приблизне місце. Батарея — приблизно 1–2 % на добу.',
    'precise': 'Окрема служба зі сповіщенням пише трек і тоді, коли додаток закритий: точка раз на 2 хв, а в дорозі — '
        'кожні 50 м (на швидкості що 5 с), і мітки слухає щохвилини. Місце точне. У дорозі GPS працює постійно, '
        'тож батарея сідає помітно швидше.',
    'custom': 'Свої налаштування — нижче, у «Детально».',
  };
  static const listenNames = {
    'open': 'Лише коли додаток відкритий',
    'bg': 'І у фоні, раз на ~15 хв',
    'fg': 'Постійно у фоні (зі сповіщенням)',
  };
  static const geoNames = {'off': 'Не визначати', 'coarse': 'Приблизно (район)', 'fine': 'Точно (GPS)'};

  /// Застосувати готовий набір.
  void applyPreset(String p) {
    preset = p;
    switch (p) {
      case 'eco':
        listen = 'open';
        every = 10;
        scanS = 10;
        geo = 'off';
        trackM = 0;
      case 'balanced':
        listen = 'bg';
        every = 15;
        scanS = 12;
        geo = 'coarse';
        trackM = 0;
      case 'precise':
        listen = 'fg';
        every = 2;
        scanS = 12;
        geo = 'fine';
        trackM = 50;
    }
  }

  /// Який набір відповідає поточним значенням (або custom).
  String get matchingPreset {
    for (final p in presets) {
      final c = WhereCfg()..applyPreset(p);
      if (c.listen == listen && c.every == every && c.scanS == scanS && c.geo == geo && c.trackM == trackM) return p;
    }
    return 'custom';
  }

  Map<String, dynamic> toJson() => {
    'on': on,
    'preset': preset,
    'listen': listen,
    'every': every,
    'scan_s': scanS,
    'geo': geo,
    'track_m': trackM,
    'send': send,
    'home_r': homeR,
    'wear': wear,
    'bed': bed,
  };

  static WhereCfg fromJson(Map<String, dynamic> j) {
    int i(Object? v, int d) => v is num ? v.toInt() : d;
    String s(Object? v, String d, Iterable<String> ok) => ok.contains(v) ? '$v' : d;
    return WhereCfg(
      on: j['on'] == true,
      preset: s(j['preset'], 'balanced', presetNames.keys),
      listen: s(j['listen'], 'bg', listenNames.keys),
      every: i(j['every'], 15).clamp(1, 60),
      scanS: i(j['scan_s'], 12).clamp(4, 30),
      geo: s(j['geo'], 'coarse', geoNames.keys),
      trackM: i(j['track_m'], 0).clamp(0, 5000),
      send: j['send'] != false,
      homeR: i(j['home_r'], 300).clamp(50, 5000),
      wear: [for (final m in (j['wear'] as List?) ?? const []) '$m'.toUpperCase()],
      bed: '${j['bed'] ?? ''}'.toUpperCase(),
    );
  }

  WhereCfg copy() => fromJson(toJson());

  static const _key = 'where_cfg';

  static Future<WhereCfg> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      return raw == null ? WhereCfg() : fromJson((jsonDecode(raw) as Map).cast<String, dynamic>()).._upgrade();
    } catch (_) {
      return WhereCfg();
    }
  }

  /// «Точно» раніше писав точку кожні 250 м, потім кожні 100 — тепер кожні 50: хто вибрав цей набір, отримує
  /// щільніший трек сам. Свій вибір кроку (набір «Свій») не чіпаємо.
  void _upgrade() {
    if (preset == 'precise' && listen == 'fg' && every == 2 && scanS == 12 && geo == 'fine' && (trackM == 250 || trackM == 100)) {
      trackM = 50;
    }
  }

  Future<void> save() async => (await SharedPreferences.getInstance()).setString(_key, jsonEncode(toJson()));
}

/// Мітка, яку телефон почув під час перевірки.
class WhereHeard {
  WhereHeard(this.mac, {this.rssi, this.kind = '', this.name = '', this.room = '', Map<String, num>? vals, this.sensor = ''})
    : vals = vals ?? {};
  final String mac;
  final int? rssi;

  /// Датчик мітки з її самоопису (BME688, BME280…; '' — не чули). Лише для «Зі мною» (калібрування газу
  /// брелока), на сервер не йде.
  final String sensor;

  /// room | outdoor | carry ('' — не з наших міток).
  final String kind;

  /// Кімната або назва мітки — щоб сервер і картка могли сказати «Кухня».
  final String name;

  /// Кімната мітки (v7.04): якщо це кімната станції — людина біля станції.
  final String room;
  final Map<String, num> vals;

  Map<String, dynamic> toJson() => {
    'r': ?rssi,
    if (kind.isNotEmpty) 'k': kind,
    if (name.isNotEmpty) 'n': name,
    if (room.isNotEmpty) 'g': room,
    if (vals.isNotEmpty) 'v': vals,
  };

  static WhereHeard fromJson(String mac, Map j) => WhereHeard(
    mac,
    rssi: (j['r'] as num?)?.toInt(),
    kind: '${j['k'] ?? ''}',
    name: '${j['n'] ?? ''}',
    room: '${j['g'] ?? ''}',
    vals: {for (final e in ((j['v'] as Map?) ?? const {}).entries) if (e.value is num) '${e.key}': e.value as num},
  );
}

/// Одна перевірка: що телефон чув і де був.
class WhereRow {
  WhereRow(this.ts, {this.tz = 0, this.st = false, this.bt, this.sr = '', this.lat, this.lon, this.acc, Map<String, WhereHeard>? heard})
    : heard = heard ?? {};
  final int ts, tz;

  /// Телефон біля станції (зв'язаний з нею по Bluetooth, чує її або станція чує брелок, який чує телефон).
  final bool st;

  /// Чи міг телефон почути мітки (Bluetooth увімкнено, ефір прослухано). Без цього «нічого не чути» не означає
  /// «не вдома» — звіти про повітря рахують такий час невідомим.
  final bool? bt;

  /// Кімната, де стоїть станція (state.room, станція 7.04; '' — не задано).
  final String sr;
  final double? lat, lon, acc;
  final Map<String, WhereHeard> heard;

  Map<String, dynamic> toJson() => {
    'ts': ts,
    'tz': tz,
    if (st) 'st': 1,
    if (bt != null) 'bt': bt! ? 1 : 0,
    if (sr.isNotEmpty) 'sr': sr,
    if (lat != null && lon != null) ...{'lat': lat, 'lon': lon, 'acc': ?acc},
    'heard': {for (final h in heard.values) h.mac: h.toJson()},
  };

  static WhereRow fromJson(Map j) => WhereRow(
    (j['ts'] as num).toInt(),
    tz: (j['tz'] as num?)?.toInt() ?? 0,
    st: j['st'] == 1 || j['st'] == true,
    bt: j['bt'] == null ? null : j['bt'] == 1,
    sr: '${j['sr'] ?? ''}',
    lat: (j['lat'] as num?)?.toDouble(),
    lon: (j['lon'] as num?)?.toDouble(),
    acc: (j['acc'] as num?)?.toDouble(),
    heard: {
      for (final e in ((j['heard'] as Map?) ?? const {}).entries)
        if (e.value is Map) '${e.key}': WhereHeard.fromJson('${e.key}', e.value as Map),
    },
  );
}

/// Звідки береться «повітря людини» і чому.
class WhereDecision {
  const WhereDecision(this.src, {this.mac, this.name = '', this.why = '', this.extra, this.km, this.room = ''});

  /// bed | station | room | keyfob | away | home.
  final String src;
  final String? mac, extra;
  final String name, why;
  final double? km;

  /// Кімната, де людина (мітки, спальня або кімната станції); '' — невідомо.
  final String room;

  static const titles = {
    'bed': 'Спальня',
    'station': 'Біля станції',
    'room': 'У кімнаті',
    'keyfob': 'З брелоком',
    'away': 'Не вдома',
    'home': 'Вдома',
  };

  /// «Спальня», «Кухня», «З брелоком», «Не вдома · 7.9 км».
  String get title => switch (src) {
    'room' when name.isNotEmpty => name,
    'station' when room.isNotEmpty => '$room · станція',
    'away' when km != null => 'Не вдома · ${km!.toStringAsFixed(km! < 10 ? 1 : 0)} км',
    _ => titles[src] ?? 'Невідомо',
  };

  /// Чиї дані йдуть у щоденник.
  String get dataFrom => switch (src) {
    'bed' || 'room' => 'мітка${name.isNotEmpty ? ' «$name»' : ''}${extra != null ? ' + брелок' : ''}',
    'station' => 'станція (CO₂, пил, клімат)',
    'keyfob' => 'брелок (температура, вологість)',
    'away' => extra != null ? 'брелок + погода там, де ви' : 'погода з інтернету там, де ви',
    _ => 'станція',
  };

  static WhereDecision fromJson(Map j) => WhereDecision(
    '${j['src'] ?? 'home'}',
    mac: j['mac'] as String?,
    name: '${j['name'] ?? ''}',
    why: '${j['why'] ?? ''}',
    extra: j['extra'] as String?,
    km: (j['km'] as num?)?.toDouble(),
    room: '${j['room'] ?? ''}',
  );
}

bool isNight(int ts, int tz) {
  final h = DateTime.fromMillisecondsSinceEpoch((ts + tz * 60) * 1000, isUtc: true).hour;
  return h >= 22 || h < 7;
}

double distM((double, double) a, (double, double) b) {
  double r(double d) => d * pi / 180;
  final h = pow(sin(r(b.$1 - a.$1) / 2), 2) + cos(r(a.$1)) * cos(r(b.$1)) * pow(sin(r(b.$2 - a.$2) / 2), 2);
  return 2 * 6371000 * asin(min(1.0, sqrt(h)));
}

/// Звідки брати мікроклімат людини — ті самі правила, що на сервері (whereabouts.decide):
/// вночі спальня → станція → кімната (найсильніший сигнал; кімната станції — станція) → спальня → брелок →
/// не вдома → станція.
WhereDecision decide(WhereRow? row, {List<String> wear = const [], String bed = '', (double, double)? home, int homeR = 300}) {
  if (row == null) return const WhereDecision('home', why: 'ще не перевіряли — дані станції');
  final heard = row.heard;
  final fobs = [
    ...wear.where(heard.containsKey),
    if (wear.isEmpty) ...heard.values.where((h) => h.kind == 'carry').map((h) => h.mac),
  ];
  int r(String m) => heard[m]?.rssi ?? -200;
  final fob = fobs.isEmpty ? null : fobs.reduce((a, b) => r(a) >= r(b) ? a : b);
  WhereDecision out(String src, String? mac, String why, {double? km, String? room}) => WhereDecision(
    src,
    mac: mac,
    name: mac == null ? '' : heard[mac]?.name ?? '',
    why: why,
    extra: fob != mac ? fob : null,
    km: km,
    room: room ??
        ((mac == null ? '' : heard[mac]?.room ?? '').isNotEmpty
            ? heard[mac]!.room
            : (src == 'bed' ? 'Спальня' : (src == 'station' ? row.sr : ''))),
  );

  if (bed.isNotEmpty && heard.containsKey(bed) && isNight(row.ts, row.tz)) {
    return out('bed', bed, 'вночі телефон чує мітку спальні');
  }
  if (row.st) return out('station', null, 'телефон біля станції${fob != null ? ' з брелоком' : ''}');
  final rooms = [
    for (final h in heard.values)
      if ((h.kind == 'room' || h.mac == bed) && !fobs.contains(h.mac)) h.mac,
  ];
  if (rooms.isNotEmpty) {
    final m = rooms.reduce((a, b) => r(a) >= r(b) ? a : b);
    if (m == bed) return out('bed', m, 'телефон чує мітку спальні');
    final g = heard[m]!.room;
    if (g.isNotEmpty && row.sr.isNotEmpty && g.toLowerCase() == row.sr.toLowerCase()) {
      return out('station', null, 'телефон чує мітку кімнати станції (${row.sr})', room: row.sr);
    }
    return out('room', m, 'телефон чує мітку в кімнаті');
  }
  if (fob != null) return out('keyfob', fob, 'телефон чує брелок, інших міток поруч немає');
  if (home != null && row.lat != null && row.lon != null) {
    final d = distM(home, (row.lat!, row.lon!));
    if (d > homeR) {
      return out('away', null, d >= 1000 ? 'телефон за ${(d / 1000).toStringAsFixed(1)} км від дому' : 'телефон за ${d.round()} м від дому',
          km: (d / 100).round() / 10);
    }
  }
  return out('home', null, 'поруч немає міток — дані станції');
}

/// Чого бракує на карті за вибраний час: перевірки без місця і перерви, коли телефон не перевіряв зовсім.
class TrackGaps {
  const TrackGaps({this.total = 0, this.noPlace = 0, this.gaps = const []});

  /// Перевірок за цей час (з місцем і без).
  final int total;

  /// З них без координат.
  final int noPlace;

  /// Перерви між перевірками, довші за очікувані, найдовші першими: (від, до).
  final List<(DateTime, DateTime)> gaps;

  bool get any => noPlace > 0 || gaps.isNotEmpty;

  /// [rows] — трек сервера (ts, lat, lon); [every] — хвилин між перевірками за налаштуваннями (у фоні ~15).
  /// Перерва — довша за годину (і за три очікувані проміжки): Android і так переносить фон на 20–40 хв.
  static TrackGaps of(List<Map<String, dynamic>> rows, {int every = 15, DateTime? now}) {
    final ts = [for (final r in rows) if (r['ts'] is num) (r['ts'] as num).toInt()]..sort();
    final noPlace = rows.where((r) => r['lat'] is! num || r['lon'] is! num).length;
    final limit = max(60, every * 3) * 60;
    DateTime at(int s) => DateTime.fromMillisecondsSinceEpoch(s * 1000);
    final gaps = <(DateTime, DateTime)>[
      for (var i = 1; i < ts.length; i++)
        if (ts[i] - ts[i - 1] > limit) (at(ts[i - 1]), at(ts[i])),
      if (ts.isNotEmpty && (now ?? DateTime.now()).difference(at(ts.last)).inSeconds > limit) (at(ts.last), now ?? DateTime.now()),
    ]..sort((a, b) => b.$2.difference(b.$1).compareTo(a.$2.difference(a.$1)));
    return TrackGaps(total: rows.length, noPlace: noPlace, gaps: gaps);
  }
}

/// Лічильник перевірок за сьогодні — для сповіщення служби й сторінки «Де я»: видно, що запис живий.
class WhereStat {
  const WhereStat({this.day = '', this.n = 0, this.place = 0, this.last = 0, this.lastPlace = 0, this.why = ''});

  /// День, за який лічимо (РРРР-ММ-ДД за годинником телефона).
  final String day;

  /// Перевірок за день і скільки з них з місцем.
  final int n, place;

  /// Коли остання перевірка і остання з місцем, с.
  final int last, lastPlace;

  /// Чому остання перевірка без місця ([Whereabouts.placeWhy]; '' — з місцем або місце не просили).
  final String why;

  static const key = 'where_stat';

  static String dayOf(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  /// Ще одна перевірка (або [times] однакових): [place] — з місцем; [why] — чому без нього.
  WhereStat plus({required bool place, String why = '', DateTime? now, int times = 1}) {
    final t = now ?? DateTime.now(), d = dayOf(t), ts = t.millisecondsSinceEpoch ~/ 1000;
    final b = d == day ? this : const WhereStat();
    return WhereStat(
      day: d,
      n: b.n + times,
      place: b.place + (place ? times : 0),
      last: max(ts, b.last),
      lastPlace: place ? max(ts, b.lastPlace) : b.lastPlace,
      why: place ? '' : why,
    );
  }

  Map<String, dynamic> toJson() => {'d': day, 'n': n, 'p': place, 'last': last, 'last_p': lastPlace, 'why': why};

  static WhereStat fromJson(Map j) {
    int i(Object? v) => v is num ? v.toInt() : 0;
    return WhereStat(
      day: '${j['d'] ?? ''}',
      n: i(j['n']),
      place: i(j['p']),
      last: i(j['last']),
      lastPlace: i(j['last_p']),
      why: '${j['why'] ?? ''}',
    );
  }

  /// З телефона. [fresh] — перечитавши prefs: лічать і додаток, і служба, і фон — кожен у своєму рушії.
  static Future<WhereStat> load({bool fresh = true}) async {
    try {
      final p = await SharedPreferences.getInstance();
      try {
        if (fresh) await p.reload();
      } catch (_) {}
      final raw = p.getString(key);
      return raw == null ? const WhereStat() : fromJson(jsonDecode(raw) as Map);
    } catch (_) {
      return const WhereStat();
    }
  }

  static Future<void> bump({required bool place, String why = '', int times = 1, DateTime? at}) async {
    try {
      final s = (await load()).plus(place: place, why: why, times: times, now: at);
      await (await SharedPreferences.getInstance()).setString(key, jsonEncode(s.toJson()));
    } catch (_) {}
  }
}

/// Що на телефоні заважає «Де я» записувати місця, коли додаток закритий, — те, що людина може виправити.
class WhereHealth {
  const WhereHealth({this.locOff = false, this.perm, this.battery, this.service, this.serviceLoc});

  /// Місце (геолокація) на телефоні вимкнене зовсім.
  final bool locOff;

  /// Дозвіл на місце; null — невідомо.
  final LocationPermission? perm;

  /// Android не обмежує додаток у фоні (економію батареї для нього вимкнено); null — невідомо.
  final bool? battery;

  /// Фонова служба запису («Точно») зараз працює; null — невідомо.
  final bool? service;

  /// Служба має право на місце (запущена з типом location); null — невідомо.
  final bool? serviceLoc;

  /// Коди з [issues], які лише порада: запис і без них іде.
  static const tips = {'always_fg'};

  /// Є що виправляти (поради не рахуються).
  bool bad(WhereCfg c) => issues(c).any((i) => !tips.contains(i.$1));

  /// Що заважає за цих налаштувань, найважливіше першим: (код, текст). Коди: geo_off, loc_off, perm, bg_perm,
  /// svc_off, svc_noloc, battery, always_fg (порада, не причина).
  List<(String, String)> issues(WhereCfg c) {
    if (!c.on) return const [];
    final p = perm;
    final fg = c.listen == 'fg';
    final hasPerm = p == LocationPermission.always || p == LocationPermission.whileInUse;
    return [
      if (c.geo == 'off')
        ('geo_off', 'Геолокацію в «Де я» вимкнено: перевірки йдуть без місця, на карту нічого не потрапляє.')
      else if (locOff)
        ('loc_off', 'Місце на телефоні вимкнене: перевірки йдуть без координат.')
      else if (p == LocationPermission.denied || p == LocationPermission.deniedForever)
        ('perm', 'Немає дозволу на місце: перевірки йдуть без координат.')
      else if (c.listen == 'bg' && p != null && p != LocationPermission.always)
        (
          'bg_perm',
          'Коли додаток закритий, Android дає місце лише з дозволом «Дозволити завжди». Без нього на карті лише '
              'ті місця, де ви відкривали додаток.',
        ),
      if (fg && service == false)
        ('svc_off', 'Служба запису зараз не працює, тож із закритим додатком точки не пишуться.')
      else if (fg && c.geo != 'off' && !locOff && hasPerm && service == true && serviceLoc == false)
        (
          'svc_noloc',
          'Службу запису Android перезапустив у фоні, і місця вона не отримує. Перезапустіть її звідси, з '
              'відкритого додатка.',
        ),
      if (c.listen != 'open' && battery == false)
        (
          'battery',
          fg
              ? 'Android економить батарею на цьому додатку: може приспати службу запису і не дасть їй запуститись '
                  'знову самій.'
              : 'Android економить батарею на цьому додатку і пропускає фонові перевірки: звідси години без жодної '
                  'точки.',
        ),
      if (fg && c.geo != 'off' && !locOff && p == LocationPermission.whileInUse)
        (
          'always_fg',
          'Порада: з дозволом «Дозволити завжди» служба запису підніметься з місцем сама, якщо Android її '
              'зупинить (оновлення додатка, перезавантаження телефона). Зараз для цього треба відкрити додаток.',
        ),
    ];
  }
}

/// Відрізок дня: з … до … людина була там-то (з треку сервера).
class WhereSeg {
  WhereSeg(this.from, this.to, this.d, {this.t, this.h});
  final DateTime from;
  DateTime to;
  final WhereDecision d;
  num? t, h;
}

class Whereabouts {
  /// Остання перевірка цього телефона і що з неї вийшло.
  static final now = ValueNotifier<(WhereRow, WhereDecision)?>(null);

  /// Тримати фонову службу (режим fg) — її запускає BleKeeper разом зі зв'язком зі станцією.
  static final service = ValueNotifier<bool>(false);

  /// Служба має право на місце (тип location): є дозвіл і геолокація увімкнена.
  static bool serviceLocation = false;

  /// Хвилин між перевірками в режимі fg — для тексту сповіщення.
  static int serviceEvery = 2;

  /// Щось про службу змінилось, хоч [service] той самий (дозвіл на місце, її зупинив Android): BleKeeper
  /// звіряє ще раз.
  static final serviceRev = ValueNotifier<int>(0);

  /// Саме йде перевірка (слухає мітки, бере місце).
  static bool get checking => _busy;

  /// Налаштування для рушія, який їх сам не застосовував (фонова служба).
  static void useCfg(WhereCfg c) => _cfg = c;

  /// Ключ prefs: коли почалась остання перевірка, с (його дивляться всі три рушії, щоб не перевіряти двічі).
  static const lastKey = _lastKey;

  /// Остання проблема: bt_off | no_perm | no_server | old_server | '' (усе гаразд).
  static final problem = ValueNotifier<String>('');

  /// Демо/тести: підмінити сервер (method, path, body) → JSON.
  static Future<Object?> Function(String method, String path, Map<String, dynamic>? body)? fake;

  static Station? _st;
  static Timer? _timer, _liveT;
  static bool _visible = true, _busy = false, _flushing = false, _applied = false;

  /// Сервер недоступний (для журналу: писати лише зміну, а не кожну спробу).
  static bool _srvDown = false;
  static int _liveAt = 0;
  static _WhereLife? _life;
  static WhereCfg _cfg = WhereCfg();
  static WhereCfg get cfg => _cfg;

  static const _queueKey = 'where_queue', _lastKey = 'where_last', _nowKey = 'where_now';

  /// Старт додатка: прочитати налаштування й запустити перевірки за розкладом.
  static Future<void> attach(Station st) async {
    if (kIsWeb) return;
    _st = st;
    if (_life == null) WidgetsBinding.instance.addObserver(_life = _WhereLife());
    await _restoreNow();
    await WithMe.load();
    await apply(await WhereCfg.load());
    // «Зі мною», поки додаток відкритий: щохвилини з того, що телефон і так чує (без окремого пошуку)
    _liveT ??= Timer.periodic(const Duration(minutes: 1), (_) => unawaited(live()));
    _liveSoon();
  }

  /// Щойно відкрили: за 20 с телефон почує мітки поруч, а за ~55 с слухає вже досить довго ([steadyS]), щоб
  /// «лише брелок» перемкнуло «Зі мною» одразу, а не за 4 хв.
  static void _liveSoon() {
    Timer(const Duration(seconds: 20), () => unawaited(live()));
    Timer(const Duration(seconds: 55), () => unawaited(live()));
  }

  /// Нові налаштування: зберегти, переналаштувати таймер і службу.
  ///
  /// У режимі «постійно у фоні» (fg) перевірки й трек веде фонова служба ([WhereService]) — вона працює і без
  /// вікна додатка. Додаток їй лише підказує, що чує сам, і підстраховує, якщо служба мовчить.
  static Future<void> apply(WhereCfg c) async {
    final was = _applied ? _cfg : null;
    _applied = true;
    _cfg = c;
    await c.save();
    _timer?.cancel();
    _timer = null;
    final fg = c.on && c.listen == 'fg';
    serviceEvery = c.every;
    serviceLocation = fg && c.geo != 'off' && await _locAllowed(background: false);
    service.value = fg;
    serviceRev.value++;
    if (kIsWeb) return;
    if (was != null && fg != (was.on && was.listen == 'fg')) {
      unawaited(WhereLog.add('app', fg ? 'увімкнено запис «постійно у фоні»' : 'запис «постійно у фоні» вимкнено'));
    }
    if (fg) {
      try {
        FlutterForegroundTask.sendDataToTask('cfg'); // служба вже працює — хай перечитає налаштування
      } catch (_) {}
    }
    if (!c.on) return;
    _timer = Timer.periodic(Duration(minutes: c.every), (_) => unawaited(_onTimer()));
    // перша перевірка — одразу, якщо давно не перевіряли (у режимі fg її зробить служба, щойно запуститься)
    final last = (await _prefs()).getInt(_lastKey) ?? 0;
    if (!fg && _nowSec - last > c.every * 60) unawaited(check(why: 'start'));
  }

  /// Таймер додатка: з відкритим додатком — перевірка. У режимі fg перевіряє служба; тут лише страховка, якщо
  /// вона пропустила свій час більш ніж на хвилину (не запустилась, Android її зупинив).
  static Future<void> _onTimer() async {
    final c = _cfg;
    if (!(c.on && c.listen == 'fg')) {
      if (_visible) await check(why: 'timer');
      return;
    }
    final last = (await _prefs()).getInt(_lastKey) ?? 0;
    if (_nowSec - last <= c.every * 60 + 60) return;
    serviceRev.value++;
    await check(why: 'timer', background: !_visible, service: await KeepService.hasLocation());
  }

  /// Фонова служба щось записала: оновити картку «Де я» й «Зі мною» у відкритому додатку.
  static void onServiceEvent(String evt) {
    if (evt != 'checked') return;
    unawaited(() async {
      await _prefs();
      await WithMe.load();
      await _restoreNow();
    }());
  }

  /// Що відкритий додаток знає зараз, — для фонової служби (вона в іншому рушії й сама цього не бачить):
  /// чи є Bluetooth зі станцією, які мітки чує телефон, які — станція.
  static Map<String, dynamic> snapshot() {
    final st = _st;
    final heard = <String, dynamic>{};
    for (final m in TagStore.tags.value) {
      final h = TagStore.heard.value[m.mac];
      if (h == null || TagStore.phoneHearing(m.mac) == null) continue;
      heard[m.mac] = {
        'r': h.rssi,
        'at': h.seen.millisecondsSinceEpoch ~/ 1000,
        'v': {
          for (final e in h.vals.entries)
            if (e.value is num || e.value is String || e.value is bool) e.key: e.value,
        },
      };
    }
    final fresh = st != null && st.state != null && st.stateRx != null && DateTime.now().difference(st.stateRx!).inSeconds < 120;
    return {
      'vis': _visible,
      'ble': st != null && st.connected && !st.offline && st.label.startsWith('BLE'),
      'busy': AirSensorScanner.busy > 0,
      'heard': heard,
      if (fresh) 'st': _stationHearsNow(st).toList(),
    };
  }

  static void _lifecycle(AppLifecycleState s) {
    if (s == AppLifecycleState.inactive) return; // шторка, діалог — додаток усе ще видно
    _visible = s == AppLifecycleState.resumed;
    if (_visible) unawaited(_resumed());
  }

  /// Повернулись у додаток. Поки він висів у пам'яті, фонова перевірка могла записати своє («не вдома»,
  /// останню перевірку, чергу): спершу перечитати prefs, щоб картка й «Зі мною» одразу були такі, як вирішив фон.
  static Future<void> _resumed() async {
    final p = await _prefs();
    await WithMe.load();
    await _restoreNow();
    // дозвіл на місце могли дати чи забрати в налаштуваннях Android: служба запису має стати такою ж
    if (_cfg.on && _cfg.listen == 'fg') {
      final loc = _cfg.geo != 'off' && await _locAllowed(background: false);
      if (loc != serviceLocation) {
        serviceLocation = loc;
        serviceRev.value++;
      }
    }
    // у режимі fg перевіряє служба; якщо вона мовчить — страховка в [_onTimer]
    if (_cfg.on && _nowSec - (p.getInt(_lastKey) ?? 0) > _cfg.every * 60) {
      unawaited(_cfg.listen == 'fg' ? _onTimer() : check(why: 'resume'));
    }
    // за кілька секунд телефон почує мітки поруч — тоді й «Зі мною»
    _liveSoon();
  }

  /// Prefs, перечитані з диска: фонова задача — окремий рушій Flutter, і кеш prefs цього рушія про її записи
  /// не знає. Без цього черга точок, записана фоном (сервер був недоступний), затиралася старим списком.
  static Future<SharedPreferences> _prefs() async {
    final p = await SharedPreferences.getInstance();
    try {
      await p.reload();
    } catch (_) {}
    return p;
  }

  static int get _nowSec => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Скільки секунд телефон має безперервно слухати ефір (додаток відкритий), щоб «лише брелок, жодної мітки
  /// дому» вважати певним і перемкнути «Зі мною» одразу: мітки дому шлють пакет раз на 1–10 с.
  static const steadyS = 45;

  /// Фон (Workmanager, раз на ~15 хв): у режимі bg — перевірити; в усіх — дослати чергу. «Зі мною» з брелоком
  /// перевіряє тут же, навіть коли «Де я» вимкнено чи слухає лише з відкритим додатком.
  static Future<void> background() async {
    if (kIsWeb) return;
    final c = await WhereCfg.load();
    _cfg = c;
    final withMe = await withMeWanted();
    if (!c.on && !withMe) return;
    final fg = c.on && c.listen == 'fg';
    // режим fg веде фонова служба. Якщо Android її зупинив (оновлення додатка, перезавантаження телефона, брак
    // пам'яті) — запустити знову; не вийде — ця рідка перевірка лишається страховкою
    final svcLoc = fg && await KeepService.revive(c);
    final last = (await _prefs()).getInt(_lastKey) ?? 0;
    final gap = fg ? max(c.every * 3, 10) : 10;
    final listen = withMe || (c.on && (c.listen == 'bg' || c.listen == 'fg'));
    if (listen && _nowSec - last >= gap * 60) {
      await check(background: true, why: c.on && c.listen != 'open' ? 'bg' : 'withme', who: 'bg', service: svcLoc);
    } else if (c.on) {
      await flush(who: 'bg');
    }
    // віджети «Кімнати» й «Одна кімната» записано ще до цієї перевірки — «Зі мною» в них оновити зараз
    if (withMe) await RoomsWidgetSync.pushMe();
  }

  /// «Зі мною» має що робити: увімкнено і є брелок (вибраний чи мітка з типом «Брелок»).
  static Future<bool> withMeWanted() async {
    await WithMe.load();
    return WithMe.on.value && wearOf(_cfg, await _metas()).isNotEmpty;
  }

  /// «Зі мною», поки додаток відкритий: з того, що телефон уже чує ([TagStore]), без окремого пошуку.
  /// Щойно була перевірка «Де я» — її досить.
  static Future<void> live() async {
    if (kIsWeb || _busy || !_visible || !WithMe.on.value || _nowSec - _liveAt < 30) return;
    final metas = await _metas();
    final wear = wearOf(_cfg, metas);
    if (wear.isEmpty) return;
    final heard = <String, WhereHeard>{}, at = <String, int>{};
    for (final m in metas) {
      final h = TagStore.heard.value[m.mac];
      if (h == null || TagStore.phoneHearing(m.mac) == null) continue;
      heard[m.mac] = heardOf(m, h.rssi, h.vals);
      at[m.mac] = h.seen.millisecondsSinceEpoch ~/ 1000;
    }
    final st = _st;
    final stationLink = st != null && st.connected && !st.offline && st.label.startsWith('BLE');
    _liveAt = _nowSec;
    await WithMe.note(
      seenOf(
        heard,
        wear: wear,
        bed: bedOf(_cfg, metas),
        station: stationNear(stationLink, heard, await _stationHears(), wear),
        at: at,
      ),
      steady: (TagStore.listenAge ?? 0) >= steadyS,
    );
    await _fobAlert();
  }

  /// Ознаки дому і брелок для «Зі мною» з того, що почув телефон: мітки кімнат, спальні й «Надворі» — дім;
  /// брелок — найсильніший з брелоків людини. [at] — коли телефон чув мітку, с (інакше — зараз).
  static WithMeSeen seenOf(
    Map<String, WhereHeard> heard, {
    required List<String> wear,
    String bed = '',
    bool station = false,
    String geo = '',
    Map<String, int> at = const {},
    int? now,
  }) {
    final fobs = [for (final m in wear) ?heard[m]]..sort((a, b) => (b.rssi ?? -200).compareTo(a.rssi ?? -200));
    final f = fobs.firstOrNull;
    return WithMeSeen(
      homeTags: [
        for (final h in heard.values)
          if (!wear.contains(h.mac) && (h.kind == 'room' || h.kind == 'outdoor' || h.mac == bed)) h.name.isNotEmpty ? h.name : h.mac,
      ],
      station: station,
      geo: geo,
      fob: f == null
          ? null
          : WithMeFob(f.mac, ts: at[f.mac] ?? now ?? _nowSec, name: f.name, rssi: f.rssi, vals: f.vals, sensor: f.sensor),
    );
  }

  /// Геолокація для «Зі мною»: home — у радіусі дому, away — точно далі (з запасом на похибку), '' — невідомо.
  /// Місце старше [geoFresh] нічого не каже: Android віддає останнє відоме, хоч воно й з дому годину тому.
  static String geoOf(Position? loc, (double, double)? home, int homeR, {DateTime? now}) {
    if (loc == null || home == null) return '';
    if ((now ?? DateTime.now()).difference(loc.timestamp) > geoFresh) return '';
    final d = distM(home, (loc.latitude, loc.longitude));
    if (d - loc.accuracy > homeR) return 'away';
    if (d <= homeR && loc.accuracy <= 2 * homeR) return 'home';
    return '';
  }

  /// Як назвати причину перевірки в журналі.
  static const _whyNames = {
    'timer': 'таймер',
    'move': 'рух',
    'start': 'старт',
    'resume': 'відкрили додаток',
    'manual': 'вручну',
    'bg': 'фон',
  };

  /// Чому остання спроба не дала місця: '' — дала; off, perm, bg_perm, timeout, settings або текст помилки.
  static String placeWhy = '';

  /// Чому мітки останнього разу не слухали: '' — слухали; bt_off, busy (додаток з'єднаний з міткою) або помилка.
  static String listenWhy = '';

  /// Останнє прослуховування міток: що почули, коли (с) і де. Точки «за рухом» самі міток не слухають (це
  /// 12 с пошуку на кожну — трек був би рідкий, а батарея сідала б): беруть почуте під час останньої перевірки
  /// за розкладом. Мітки, що стоять на місці (кімнати, станція), лишаються там, де їх чули, — далі за
  /// [_heardNearM] від того місця з людиною їде лише брелок.
  static (Map<String, WhereHeard>, bool, bool)? _heard;
  static int _heardAt = 0;
  static (double, double)? _heardPos;
  static const _heardNearM = 60;

  /// Коли востаннє досилали чергу після перевірки, с (точки «за рухом» ідуть пачкою раз на хвилину).
  static int _sentAt = 0;

  /// Точки «за рухом», ще не дописані в лічильник дня й журнал: скільки, коли остання (с), хто і яким рядком.
  /// Їх у дорозі кілька на хвилину, а кожен запис у prefs — це перезапис усього файла налаштувань, тож
  /// дописуємо пачкою раз на [_lazyS] с; сама точка лягає в чергу на сервер одразу.
  static int _lazy = 0, _lazyTs = 0, _lazyFirst = 0, _lazyAt = 0;
  static String _lazyWho = 'svc', _lazyText = '';
  static const _lazyS = 60;

  /// Відкладені точки «за рухом» — для сповіщення служби, поки їх ще немає в лічильнику дня: (скільки, коли остання).
  static (int, int) get pendingMoves => (_lazy, _lazyTs);

  /// Дописати відкладене: точки «за рухом» — у чергу на сервер, їхню кількість — у лічильник дня й журнал.
  static Future<void> settle() async {
    await _unhold();
    final n = _lazy;
    if (n == 0) return;
    _lazy = 0;
    final at = DateTime.fromMillisecondsSinceEpoch(_lazyTs * 1000);
    await WhereStat.bump(place: true, times: n, at: at);
    await WhereLog.add(_lazyWho, _lazyText, times: n, first: _lazyFirst, now: _lazyTs);
  }

  /// Причина без місця словами (після «без місця: …»).
  static String placeWhyText(String code) => switch (code) {
    '' => 'невідомо чому',
    'off' => 'місце на телефоні вимкнене',
    'perm' => 'немає дозволу на місце',
    'bg_perm' => 'із закритим додатком потрібен дозвіл «Дозволити завжди»',
    'timeout' => 'Android не дав його вчасно',
    'settings' => 'служба місця відмовила (перевірте «Точність місцезнаходження» в налаштуваннях місця)',
    _ => code,
  };

  /// Наскільки точне місце, одним словом.
  static String accWord(double acc) => acc <= 30 ? 'точне' : (acc <= 200 ? 'приблизне' : 'грубе');

  /// Помилка одним коротким рядком (для журналу).
  static String short(Object e) {
    final t = '$e'.replaceAll('\n', ' ').trim();
    return t.length > 90 ? '${t.substring(0, 90)}…' : t;
  }

  /// Одна перевірка: послухати ефір, (за бажанням) взяти місце, вирішити, поставити в чергу й дослати.
  ///
  /// [who] — хто перевіряє (app — відкритий додаток, svc — фонова служба, bg — фонова перевірка раз на ~15 хв);
  /// [service] — перевіряє служба з правом на місце або поки така працює: місце дають і закритому додатку;
  /// [main] — що чує відкритий додаток ([snapshot]), коли питає служба; [awaitSend] — чекати, поки точка
  /// дійде до сервера (фонова перевірка мусить: її рушій одразу зупинять).
  static Future<WhereRow?> check({
    bool background = false,
    String why = '',
    Position? pos,
    bool manual = false,
    String who = 'app',
    bool service = false,
    bool? awaitSend,
    Map<String, dynamic>? main,
  }) async {
    if (kIsWeb || _busy) return null;
    _busy = true;
    // страховка: що б не зависло всередині (Bluetooth, місце), наступні перевірки не чекають вічно
    final guard = Timer(const Duration(seconds: 150), () => _busy = false);
    WhereRow? row;
    try {
      final c = _cfg;
      // «Де я» сам: увімкнено і (у фоні) не «лише з відкритим додатком»; інакше перевірка — лише для «Зі мною»:
      // без геолокації й без сервера
      final where = c.on && !(background && c.listen == 'open');
      final p = await SharedPreferences.getInstance();
      final metas = await _metas();
      final wear = wearOf(c, metas), bed = bedOf(c, metas);
      // точка «за рухом» бере почуте під час останньої перевірки (поки розклад його оновлює)
      final reuse = why == 'move' && pos != null && _heard != null && _nowSec - _heardAt <= c.every * 60 + 45;
      if (!reuse) await p.setInt(_lastKey, _nowSec); // розклад рахує від справжніх перевірок, а не від точок треку
      var heard = reuse ? _heard! : await _listen(Duration(seconds: c.scanS), metas, manual: manual, main: main);
      placeWhy = '';
      final loc = pos ?? (!where || c.geo == 'off' ? null : await _position(c.geo, background: background, service: service));
      var fixed = true; // мітки кімнат і станція з почутого — справді поруч
      if (reuse) {
        fixed = _heardPos != null && distM(_heardPos!, (pos.latitude, pos.longitude)) < _heardNearM;
        if (!fixed) {
          heard = ({
            for (final e in heard.$1.entries)
              if (wear.contains(e.key)) e.key: e.value,
          }, false, heard.$3);
        }
      } else {
        _heard = heard;
        _heardAt = _nowSec;
        _heardPos = loc == null ? null : (loc.latitude, loc.longitude);
      }
      final station = fixed && stationNear(heard.$2, heard.$1, await _stationHears(main: main), wear);
      final home = await _home();
      final geo = geoOf(loc, home, c.homeR);
      // «Зі мною»: точка «за рухом» нового про мітки не каже — лише місце, і то коли воно змінює висновок
      // (далеко від дому, а було «вдома», чи навпаки)
      final flips = geo.isNotEmpty && (geo == 'away') != WithMe.state.value.away;
      if (WithMe.on.value && wear.isNotEmpty && (!reuse || flips)) {
        _liveAt = _nowSec;
        try {
          await WithMe.note(
            seenOf(
              heard.$1,
              wear: wear,
              bed: bed,
              station: station,
              geo: geo,
              at: reuse ? {for (final m in heard.$1.keys) m: _heardAt} : const {},
            ),
            steady: !background && (TagStore.listenAge ?? 0) >= steadyS,
          ).timeout(const Duration(seconds: 20));
          await _fobAlert();
        } catch (e) {
          debugPrint('[where] «Зі мною»: $e');
        }
      }
      if (!where) return null;
      // точка «за рухом» — там і тоді, де телефон був, коли зрушив, а не через ~12 с прослуховування міток
      final at = pos != null && why == 'move' ? max(_nowSec - 120, pos.timestamp.millisecondsSinceEpoch ~/ 1000) : _nowSec;
      row = WhereRow(
        min(at, _nowSec),
        tz: DateTime.now().timeZoneOffset.inMinutes,
        st: station,
        bt: heard.$3,
        sr: await Rooms.saved(),
        lat: loc == null ? null : (loc.latitude * 1e5).round() / 1e5,
        lon: loc == null ? null : (loc.longitude * 1e5).round() / 1e5,
        acc: loc?.accuracy.roundToDouble(),
        heard: station ? heard.$1 : withFobAir(heard.$1, reuse ? _heardAt : _nowSec),
      );
      final d = decide(row, wear: wear, bed: bed, home: home, homeR: c.homeR);
      final was = now.value?.$2;
      now.value = (row, d);
      // точка «за рухом» з тим самим висновком картку «Де я» не міняє — зайвий раз prefs не пишемо
      if (!reuse || was == null || was.src != d.src || was.mac != d.mac) {
        await p.setString(_nowKey, jsonEncode({'row': row.toJson(), 'd': _decJson(d)}));
      }
      debugPrint('[where] $why: ${d.src} ${d.name} (${row.heard.length} міток${row.st ? ', станція' : ''}${loc != null ? ', місце' : ''})');
      final text =
          'запис (${_whyNames[why] ?? why}): '
          '${loc != null ? 'місце ${accWord(loc.accuracy)}' : (c.geo == 'off' ? 'місце не просили' : 'без місця: ${placeWhyText(placeWhy)}')}'
          ', міток ${row.heard.length}${row.st ? ', станція поруч' : ''}'
          '${reuse || heard.$3 || listenWhy.isEmpty ? '' : ' (мітки не слухали: ${switch (listenWhy) {
                'bt_off' => 'Bluetooth вимкнено',
                'busy' => 'додаток з\'єднаний з міткою',
                _ => listenWhy,
              }})'}';
      // спершу в чергу на сервер: точка не має загубитись, хоч би що сталося далі (точки «за рухом» — пачкою)
      if (c.send) await _enqueue(row, hold: why == 'move');
      if (reuse) {
        if (_lazy > 0 && (text != _lazyText || who != _lazyWho)) await settle();
        if (_lazy++ == 0) _lazyFirst = row.ts;
        _lazyTs = row.ts;
        _lazyWho = who;
        _lazyText = text;
        if (_nowSec - _lazyAt >= _lazyS) {
          _lazyAt = _nowSec;
          await settle();
        }
      } else {
        await settle();
        await WhereStat.bump(place: loc != null, why: loc == null && c.geo != 'off' ? placeWhy : '');
        await WhereLog.add(who, text);
      }
    } catch (e) {
      debugPrint('[where] перевірка: $e');
      await WhereLog.add(who, 'перевірка не вдалась: ${short(e)}');
    } finally {
      guard.cancel();
      _busy = false;
    }
    // надсилання — вже не частина перевірки: у дорозі мережа буває висне, і наступні точки не мають на неї чекати
    if (row != null && _cfg.send) {
      // точки «за рухом» ідуть одна за одною: на сервер — пачкою раз на хвилину (і з кожною перевіркою за
      // розкладом), щоб не тримати мобільну мережу ввімкненою всю дорогу
      if (why == 'move' && _nowSec - _sentAt < 60) return row;
      _sentAt = _nowSec;
      if (awaitSend ?? background) {
        await flush(who: who);
      } else {
        unawaited(flush(who: who));
      }
    }
    return row;
  }

  static Map<String, dynamic> _decJson(WhereDecision d) => {
    'src': d.src,
    'room': d.room,
    'mac': d.mac,
    'name': d.name,
    'why': d.why,
    'extra': d.extra,
    'km': d.km,
  };

  static Future<void> _restoreNow() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_nowKey);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map;
      now.value = (WhereRow.fromJson(j['row'] as Map), WhereDecision.fromJson(j['d'] as Map));
    } catch (_) {}
  }

  // ── мітки людини ───────────────────────────────────────────────────────────

  static Future<List<TagMeta>> _metas() async {
    if (TagStore.tags.value.isNotEmpty) return TagStore.tags.value;
    try {
      final raw = (await SharedPreferences.getInstance()).getString('tags_meta');
      return raw == null ? [] : [for (final e in jsonDecode(raw) as List) TagMeta.fromJson((e as Map).cast<String, dynamic>())];
    } catch (_) {
      return [];
    }
  }

  /// Призначення мітки так, як його бачать картки (room | outdoor | carry).
  static String kindOf(TagMeta m) => TagView(m).kind;

  /// Службове з пакетів мітки, не виміри.
  static const _notVals = {'period', 'packet', 'ver', 'fw', 'parts', 'count', 'rssi', 'battery_low'};

  /// Почута мітка: призначення, назва (кімната, а для брелока — його ім'я) і числа вимірів.
  static WhereHeard heardOf(TagMeta m, int? rssi, Map<String, dynamic> vals) {
    final kind = kindOf(m);
    final name = kind == 'carry' ? (m.name.isNotEmpty ? m.name : 'Брелок') : (m.group.isNotEmpty ? m.group : m.name);
    return WhereHeard(
      m.mac,
      rssi: rssi,
      kind: kind,
      name: name,
      room: kind == 'room' ? m.group : '',
      sensor: vals['sensor'] is String ? vals['sensor'] as String : '',
      vals: {
        for (final e in vals.entries)
          if (e.value is num && !_notVals.contains(e.key)) e.key: e.value as num,
      },
    );
  }

  /// Почуте для сервера: до брелока додається якість повітря, яку оцінив телефон ([WithMe.airOf]) — сам брелок шле
  /// лише опір газу, а звіти й щоденник беруть оцінку. [ts] — коли його чули, с.
  static Map<String, WhereHeard> withFobAir(Map<String, WhereHeard> heard, int ts) => {
    for (final MapEntry(key: mac, value: h) in heard.entries)
      mac: switch (WithMe.airOf(mac, ts)) {
        final a when a.isEmpty => h,
        final a => WhereHeard(
          h.mac,
          rssi: h.rssi,
          kind: h.kind,
          name: h.name,
          room: h.room,
          sensor: h.sensor,
          vals: {...h.vals, ...a},
        ),
      },
  };

  /// Не вдома брелок чує погане повітря — сказати й у фоні (удома про мітки дбає [Rooms]).
  static Future<void> _fobAlert() async {
    final s = WithMe.state.value, f = s.fob;
    final q = f?.iaq;
    if (!s.away || f == null || q == null || f.cal != null || _nowSec - f.ts > 5 * 60 || TagStore.inDemo) return;
    await Alerts.checkTagAir(f.mac, 'Біля вас', q);
  }

  /// Брелоки: вибрані людиною або всі мітки з типом «Брелок».
  static List<String> wearOf(WhereCfg c, List<TagMeta> metas) =>
      c.wear.isNotEmpty ? c.wear : [for (final m in metas) if (kindOf(m) == 'carry') m.mac];

  /// Спальня: вибрана людиною або мітка в кімнаті «Спальня».
  static String bedOf(WhereCfg c, List<TagMeta> metas) {
    if (c.bed == '-') return ''; // людина сказала «без спальні»
    if (c.bed.isNotEmpty) return c.bed;
    for (final m in metas) {
      if (kindOf(m) == 'room' && m.group.toLowerCase().contains('спальн')) return m.mac;
    }
    return '';
  }

  // ── ефір ───────────────────────────────────────────────────────────────────

  static const _bthome = '0000fcd2-0000-1000-8000-00805f9b34fb';
  static const _nus = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';

  /// Що поруч: мітки зі списку (MAC → почуте), чи чути станцію (її Bluetooth-оголошення) і чи вдалося послухати ефір.
  static Future<(Map<String, WhereHeard>, bool, bool)> _listen(
    Duration d,
    List<TagMeta> metas, {
    bool manual = false,
    Map<String, dynamic>? main,
  }) async {
    final out = <String, WhereHeard>{};
    final byMac = {for (final m in metas) m.mac: m};
    var stationAdv = false;
    listenWhy = '';
    final p = await SharedPreferences.getInstance();
    final stMac = (p.getString('last_ble') ?? '').toUpperCase();

    WhereHeard mk(String mac, int? rssi, Map<String, dynamic> vals) => heardOf(byMac[mac]!, rssi, vals);

    // додаток відкритий і мітки вже слухає (TagStore): беремо те, що він чує зараз
    for (final m in metas) {
      final h = TagStore.heard.value[m.mac];
      if (h != null && TagStore.phoneHearing(m.mac) != null && DateTime.now().difference(h.seen).inSeconds < 120) {
        out[m.mac] = mk(m.mac, h.rssi, h.vals);
      }
    }
    final st = _st;
    if (st != null && st.connected && st.label.startsWith('BLE')) stationAdv = true;
    // перевіряє служба, а додаток відкритий: він уже чує мітки й знає, чи є Bluetooth зі станцією
    if (main != null) {
      if (main['ble'] == true) stationAdv = true;
      final hs = main['heard'];
      if (hs is Map) {
        for (final e in hs.entries) {
          final mac = '${e.key}'.toUpperCase(), v = e.value;
          if (!byMac.containsKey(mac) || v is! Map) continue;
          if (_nowSec - ((v['at'] as num?)?.toInt() ?? 0) > 120) continue;
          out[mac] = mk(mac, (v['r'] as num?)?.toInt(), ((v['v'] as Map?) ?? const {}).cast<String, dynamic>());
        }
      }
      if (main['busy'] == true) {
        listenWhy = 'busy'; // додаток саме з'єднаний з міткою — не заважаємо
        return (out, stationAdv, false);
      }
    }

    if (kIsWeb) return (out, stationAdv, false);
    var listened = false;
    try {
      final bt = await FlutterBluePlus.adapterState
          .firstWhere((s) => s != BluetoothAdapterState.unknown)
          .timeout(const Duration(seconds: 3), onTimeout: () => BluetoothAdapterState.unknown);
      if (bt != BluetoothAdapterState.on) {
        problem.value = 'bt_off';
        listenWhy = 'bt_off';
        return (out, stationAdv, false);
      }
      if (AirSensorScanner.busy > 0) {
        listenWhy = 'busy'; // телефон саме з'єднаний з міткою — не заважаємо
        return (out, stationAdv, false);
      }
      final sub = FlutterBluePlus.onScanResults.listen((rs) {
        for (final r in rs) {
          final mac = r.device.remoteId.str.toUpperCase();
          final ad = r.advertisementData;
          if (mac == stMac || ad.serviceUuids.any((u) => u.str128.toLowerCase() == _nus) && ad.advName.toLowerCase().contains('airstation')) {
            if (r.rssi > -92) stationAdv = true;
            continue;
          }
          if (!byMac.containsKey(mac)) continue;
          final vals = <String, dynamic>{};
          for (final e in ad.serviceData.entries) {
            if (e.key.str128.toLowerCase() == _bthome) {
              try {
                vals.addAll(parseBthome(e.value));
              } catch (_) {}
            }
          }
          // самоопис AirSensor (відповідь на пошук): опір газу, якого в BTHome немає
          final md = ad.manufacturerData[0xFFFF];
          if (md != null && md.length >= 14 && md[0] == 0x41 && md[1] == 0x53) {
            try {
              vals.addAll(parseDescriptor(md));
            } catch (_) {}
          }
          out[mac] = mk(mac, r.rssi, {...?out[mac]?.vals, ...vals});
        }
      }, onError: (Object e) => debugPrint('[where] scan: $e'));
      var started = false;
      try {
        if (!FlutterBluePlus.isScanningNow) {
          // з фільтрами: Android при вимкненому екрані глушить пошук без фільтрів
          await FlutterBluePlus.startScan(
            withServiceData: [ServiceDataFilter(Guid(_bthome))],
            withMsd: [MsdFilter(0xFFFF, data: const [0x41, 0x53])],
            withServices: [Guid(_nus)],
            timeout: d,
            continuousUpdates: true,
            androidScanMode: manual ? AndroidScanMode.lowLatency : AndroidScanMode.balanced,
          ).timeout(const Duration(seconds: 8));
          started = true;
        }
        await Future<void>.delayed(d);
        listened = true;
      } finally {
        await sub.cancel();
        if (started && !AirSensorScanner.keepScan() && FlutterBluePlus.isScanningNow) {
          try {
            await FlutterBluePlus.stopScan().timeout(const Duration(seconds: 5));
          } catch (_) {}
        }
      }
      if (problem.value == 'bt_off') problem.value = '';
    } catch (e) {
      debugPrint('[where] ефір: $e');
      if (!listened) listenWhy = short(e);
    }
    return (out, stationAdv, listened);
  }

  /// Станція чує ці мітки зараз (MAC): зі свіжого стану (додаток відкритий) або запам'ятованого для фону.
  static Future<Set<String>> _stationHears({Map<String, dynamic>? main}) async {
    final st = _st;
    if (st != null && st.state != null && st.stateRx != null && DateTime.now().difference(st.stateRx!).inSeconds < 120) {
      return _stationHearsNow(st);
    }
    if (main?['st'] is List) return {for (final m in main!['st'] as List) '$m'.toUpperCase()}; // зі слів додатка
    try {
      // TagSync.remember: [{mac, age, ts}] — що станція чула, коли фон востаннє брав її стан
      final raw = (await SharedPreferences.getInstance()).getString('tag_sync_tags');
      if (raw == null) return {};
      return {
        for (final e in jsonDecode(raw) as List)
          if (e is Map && e['age'] is num && (e['age'] as num) < 90 && _nowSec - ((e['ts'] as num?) ?? 0) < 1200)
            '${e['mac']}'.toUpperCase(),
      };
    } catch (_) {
      return {};
    }
  }

  static Set<String> _stationHearsNow(Station st) => {
    for (final e in TagStore.stationExt(st).entries)
      if (const {'ok', 'gaps'}.contains(e.value['link']) || (e.value['link'] == null && ((e.value['age'] as num?) ?? 9999) < 90))
        e.key,
  };

  /// Біля станції: зв'язаний з нею / чує її, або станція й телефон обидва чують брелок людини.
  @visibleForTesting
  static bool stationNear(bool stationAdv, Map<String, WhereHeard> heard, Set<String> stationHears, List<String> wear) =>
      stationAdv || wear.any((m) => heard.containsKey(m) && stationHears.contains(m));

  // ── місце ──────────────────────────────────────────────────────────────────

  static Future<bool> _locAllowed({required bool background}) async {
    if (kIsWeb) return false;
    try {
      final perm = await Geolocator.checkPermission();
      return background ? perm == LocationPermission.always : (perm == LocationPermission.always || perm == LocationPermission.whileInUse);
    } catch (_) {
      return false;
    }
  }

  /// Місце, старше за це, — не «де телефон зараз» (для «Зі мною»).
  static const geoFresh = Duration(minutes: 15);

  /// Останнє відоме місце годиться як «зараз», якщо йому не більше [max] (типово [fine] — 2 хв, інакше 10 хв).
  @visibleForTesting
  static Position? freshOf(Position? p, String geo, {DateTime? now, Duration? max}) =>
      p != null && (now ?? DateTime.now()).difference(p.timestamp) <= (max ?? Duration(minutes: geo == 'fine' ? 2 : 10)) ? p : null;

  /// Тести: підмінити запит місця в Android ([plain] — напряму в системи, без служби Google).
  @visibleForTesting
  static Future<Position> Function(LocationAccuracy acc, {required bool plain, required Duration limit})? locate;

  static Future<Position> _locate(LocationAccuracy acc, {required bool plain, required Duration limit}) => locate != null
      ? locate!(acc, plain: plain, limit: limit)
      : Geolocator.getCurrentPosition(
          locationSettings: AndroidSettings(accuracy: acc, forceLocationManager: plain, timeLimit: limit),
        );

  @visibleForTesting
  static Future<Position?> position(String geo, {required bool background, bool service = false}) =>
      _position(geo, background: background, service: service);

  /// Де телефон зараз. null — місця немає, чому — у [placeWhy].
  ///
  /// [background] — додаток не на екрані: без дозволу «Завжди» Android місця не дасть; виняток — [service]:
  /// працює служба з типом location (їй досить «під час використання»).
  static Future<Position?> _position(String geo, {required bool background, bool service = false}) async {
    placeWhy = '';
    final fine = geo == 'fine';
    try {
      if (!await Geolocator.isLocationServiceEnabled().timeout(const Duration(seconds: 6))) {
        placeWhy = 'off';
        return null;
      }
      final perm = await Geolocator.checkPermission().timeout(const Duration(seconds: 6));
      final fgs = service || (Whereabouts.service.value && serviceLocation);
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) {
        placeWhy = 'perm';
      } else if (background && !fgs && perm != LocationPermission.always) {
        placeWhy = 'bg_perm';
      }
      if (placeWhy.isNotEmpty) {
        problem.value = 'no_perm';
        return null;
      }
      if (problem.value == 'no_perm') problem.value = '';
    } catch (e) {
      placeWhy = short(e);
      return null;
    }
    // служба «Точно» тримає потік місць: найсвіжіше — з нього (на місці потік питає раз на пів хвилини, тож
    // хвилина з гаком — ще свіже; у русі він іде щокілька секунд)
    final live = freshOf(WhereService.last, geo, max: Duration(seconds: fine ? 75 : 240));
    if (live != null) return live;
    Future<Position?> lastKnown() async {
      try {
        return freshOf(await Geolocator.getLastKnownPosition().timeout(const Duration(seconds: 6)), geo);
      } catch (_) {
        return null;
      }
    }

    final known = await lastKnown();
    if (known != null) return known;
    // «приблизно» — квартал за Wi-Fi і вежами (BALANCED, ~100 м), а не «місто» (LOW_POWER, до 10 км)
    final acc = fine ? LocationAccuracy.high : LocationAccuracy.medium;
    try {
      return await _locate(acc, plain: false, limit: const Duration(seconds: 25));
    } catch (e) {
      debugPrint('[where] місце: $e');
      placeWhy = e is TimeoutException ? 'timeout' : (e is LocationServiceDisabledException ? 'settings' : short(e));
    }
    // служба місця Google мовчить або відмовила: у фоні вона не може показати своє вікно «увімкніть точність
    // місцезнаходження» і просто не відповідає. Питаємо Android напряму (GPS, без неї)
    try {
      final p = await _locate(acc, plain: true, limit: const Duration(seconds: 12));
      placeWhy = '';
      return p;
    } catch (e) {
      debugPrint('[where] місце напряму: $e');
    }
    // свіжого місця так і не дали. Старе останнє відоме — лише якщо воно свіже: інакше точка стала б на карті
    // там, де телефон був годину тому (часто вдома), а «Зі мною» вирішив би «вдома»
    final late = await lastKnown();
    if (late != null) placeWhy = '';
    return late;
  }

  /// Де дім (місце станції), якщо додаток це знає.
  static Future<(double, double)?> home() => _home();

  /// Дім = місце станції (її налаштування lat/lon), щоб відрізнити «не вдома»; або вибране тут.
  static Future<(double, double)?> _home() async {
    final p = await SharedPreferences.getInstance();
    final a = p.getDouble('where_home_lat'), b = p.getDouble('where_home_lon');
    if (a != null && b != null) return (a, b);
    double? d(Object? v) => v == null ? null : double.tryParse('$v');
    final s = _st?.settings;
    var lat = d(s?['lat']), lon = d(s?['lon']);
    if (lat == null || lon == null) {
      try {
        final w = jsonDecode(p.getString('wx_cfg') ?? '{}') as Map; // WeatherSync запам'ятовує місце станції
        lat = d(w['lat']);
        lon = d(w['lon']);
      } catch (_) {}
    }
    return lat != null && lon != null && (lat != 0 || lon != 0) ? (lat, lon) : null;
  }

  /// Зробити це місце домом (кнопка на сторінці, коли станція не знає свого місця).
  static Future<bool> setHomeHere() async {
    final pos = await _position('fine', background: false);
    if (pos == null) return false;
    final p = await SharedPreferences.getInstance();
    await p.setDouble('where_home_lat', pos.latitude);
    await p.setDouble('where_home_lon', pos.longitude);
    return true;
  }

  /// Попросити дозвіл на місце: [always] — і у фоні (Android покаже налаштування).
  static Future<LocationPermission> askLocation({bool always = false}) async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    if (always && perm == LocationPermission.whileInUse) perm = await Geolocator.requestPermission();
    // «назавжди відмовлено» — Android більше не питає, лишаються налаштування додатка
    if (perm == LocationPermission.deniedForever) {
      try {
        await Geolocator.openAppSettings();
      } catch (_) {}
    }
    return perm;
  }

  /// Демо/тести: підмінити те, що каже телефон про дозволи й батарею.
  static Future<WhereHealth> Function()? healthProbe;

  /// Що заважає записувати місця у фоні: місце вимкнене, дозвіл, економія батареї.
  static Future<WhereHealth> health() async {
    if (healthProbe != null) return healthProbe!();
    if (kIsWeb) return const WhereHealth();
    var locOff = false;
    LocationPermission? perm;
    bool? battery;
    try {
      locOff = !await Geolocator.isLocationServiceEnabled();
    } catch (_) {}
    try {
      perm = await Geolocator.checkPermission();
    } catch (_) {}
    try {
      battery = await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    } catch (_) {}
    bool? svc, svcLoc;
    try {
      svc = await FlutterForegroundTask.isRunningService;
      svcLoc = svc && await KeepService.hasLocation();
    } catch (_) {}
    return WhereHealth(locOff: locOff, perm: perm, battery: battery, service: svc, serviceLoc: svcLoc);
  }

  /// Запустити службу запису знову (кнопка в «Чому на карті не все»): з відкритого додатка Android це дозволяє.
  static Future<void> restartService() async {
    serviceLocation = _cfg.on && _cfg.listen == 'fg' && _cfg.geo != 'off' && await _locAllowed(background: false);
    serviceRev.value++;
    await serviceSettled();
  }

  /// Дочекатися (до [limit]), поки BleKeeper запустить службу запису з потрібним правом на місце: щоб одразу
  /// після перемикання не показати «служба не працює».
  static Future<void> serviceSettled({Duration limit = const Duration(seconds: 7)}) async {
    if (kIsWeb || !service.value) return;
    final until = DateTime.now().add(limit);
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      try {
        if (await FlutterForegroundTask.isRunningService && (await KeepService.sig()).endsWith('|true') == serviceLocation) {
          return;
        }
      } catch (_) {
        return;
      }
    }
  }

  /// Попросити Android не обмежувати додаток у фоні (одне вікно «Дозволити»); не вийшло — список у налаштуваннях.
  static Future<void> askBattery() async {
    try {
      if (await FlutterForegroundTask.requestIgnoreBatteryOptimization()) return;
    } catch (_) {}
    try {
      await FlutterForegroundTask.openIgnoreBatteryOptimizationSettings();
    } catch (_) {}
  }

  // ── сервер ─────────────────────────────────────────────────────────────────

  /// Поставити перевірку в чергу на сервер (поверх того, що міг додати фон).
  @visibleForTesting
  static Future<void> enqueue(WhereRow r, {bool hold = false}) => _enqueue(r, hold: hold);

  /// Точки, що ще не лягли в чергу. У русі їх кілька на хвилину (на швидкості — що 5 с), а кожен запис у
  /// prefs — це перечитати й переписати весь файл налаштувань. Тому точки «за рухом» ([hold]) ідуть у чергу
  /// пачкою: перша одразу, наступні — не частіше ніж раз на [_holdS] с, а решту дописує [settle] (такт служби
  /// раз на 30 с, кожна перевірка за розкладом, зупинка служби) і [flush] перед надсиланням.
  static final _held = <WhereRow>[];
  static int _heldAt = 0;
  static const _holdS = 20;

  static Future<void> _enqueue(WhereRow r, {bool hold = false}) async {
    _held.add(r);
    if (hold && _nowSec - _heldAt < _holdS) return;
    await _unhold();
  }

  static Future<void> _unhold() async {
    if (_held.isEmpty) return;
    final rows = [for (final r in _held) jsonEncode(r.toJson())];
    _held.clear();
    _heldAt = _nowSec;
    final p = await _prefs();
    final q = [...p.getStringList(_queueKey) ?? const <String>[], ...rows];
    // без мережі тиждень у режимі «Точно» — тисячі записів; лишаємо найсвіжіші
    await p.setStringList(_queueKey, q.length > 3000 ? q.sublist(q.length - 3000) : q);
  }

  static Future<Object?> _req(String method, String path, {Map<String, dynamic>? body, Map<String, String>? q}) async {
    // підміні параметри запиту йдуть у шляху: «…/whereabouts?hours=24&wx=1»
    if (fake != null) return fake!(method, q == null || q.isEmpty ? path : '$path?${Uri(queryParameters: q).query}', body);
    final x = await Diary.ctx();
    if (x == null) throw const WhereException('no_server');
    final name = await Diary.myName();
    final u = x.$1.replace(
      path: path.replaceAll('{dev}', x.$3),
      queryParameters: {...?q, if (name.isNotEmpty) 'person': name},
    );
    final rq = http.Request(method, u)..headers.addAll(x.$2);
    if (body != null) rq.body = jsonEncode(body);
    // і на саму відповідь: у дорозі з'єднання буває завмирає на півдорозі
    final r = await http.Response.fromStream(await rq.send().timeout(const Duration(seconds: 30)))
        .timeout(const Duration(seconds: 45));
    if (r.statusCode == 404 || r.statusCode == 405) throw const WhereException('old_server');
    if (r.statusCode != 200) throw WhereException('HTTP ${r.statusCode}');
    return r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
  }

  /// Дослати чергу на сервер (по 500). → скільки прийнято. Чергу поповнюють три рушії (додаток, служба, фон),
  /// тож після кожної порції її перечитуємо й прибираємо лише надіслане.
  static Future<int> flush({String who = 'app'}) async {
    if (_flushing) return 0;
    _flushing = true;
    var sent = 0;
    try {
      await _unhold();
      final metas = await _metas();
      while (true) {
        final q = (await _prefs()).getStringList(_queueKey) ?? [];
        if (q.isEmpty) break;
        final part = q.take(500).toList();
        await _req('POST', '/api/{dev}/whereabouts', body: {
          'cfg': {'wear': wearOf(_cfg, metas), 'bed': bedOf(_cfg, metas), 'home_r': _cfg.homeR},
          'rows': [for (final s in part) jsonDecode(s)],
        });
        sent += part.length;
        final p = await _prefs(), gone = part.toSet();
        await p.setStringList(_queueKey, [
          for (final s in p.getStringList(_queueKey) ?? const <String>[])
            if (!gone.contains(s)) s,
        ]);
      }
      if (problem.value == 'no_server' || problem.value == 'old_server') problem.value = '';
      if (_srvDown) {
        _srvDown = false;
        await WhereLog.add(who, 'сервер знову на зв\'язку${sent > 0 ? ', дослано точок: $sent' : ''}');
      }
    } on WhereException catch (e) {
      if (e.code == 'no_server' || e.code == 'old_server') problem.value = e.code;
      debugPrint('[where] сервер: ${e.code}');
      await _serverDown(who, e.code);
    } catch (e) {
      debugPrint('[where] сервер: $e');
      await _serverDown(who, short(e));
    } finally {
      _flushing = false;
    }
    return sent;
  }

  static Future<void> _serverDown(String who, String why) async {
    if (_srvDown) return;
    _srvDown = true;
    final text = switch (why) {
      'no_server' => 'сервер не підключено',
      'old_server' => 'сервер ще не вміє «Де я»',
      _ => why.contains('Timeout') ? 'сервер не відповів' : why,
    };
    await WhereLog.add(who, 'точки чекають у черзі: $text');
  }

  /// Скільки перевірок чекає на сервер.
  static Future<int> queued() async => ((await _prefs()).getStringList(_queueKey) ?? []).length + _held.length;

  /// Що вирішив сервер зараз (з даними мітки чи станції): {src, title, why, vals, bed_guess, …}.
  static Future<Map<String, dynamic>?> serverNow() async {
    try {
      return ((await _req('GET', '/api/{dev}/whereabouts/now')) as Map?)?.cast<String, dynamic>();
    } catch (e) {
      debugPrint('[where] now: $e');
      return null;
    }
  }

  /// Трек із сервера: кожна точка — що чув телефон, рішення (src…), air — повітря людини;
  /// [wx] — ще й погода, пил і пилок з інтернету там, де був телефон (для карти).
  ///
  /// Сервер рахує назад від «зараз» ([hours], до 31 доби) і лишає не більше [max] точок (типово 1500, щонайбільше
  /// 5000), рівномірно. [from]/[to] — потрібне вікно: сервер, який їх уже розуміє, поверне лише його; старіший
  /// їх не помітить, тож зайве відкидає той, хто питав.
  static Future<List<Map<String, dynamic>>> track({int hours = 24, bool wx = false, int? max, DateTime? from, DateTime? to}) async {
    final j = (await _req('GET', '/api/{dev}/whereabouts', q: {
      'hours': '$hours',
      if (max != null) 'max': '$max',
      if (from != null) 'from': '${from.millisecondsSinceEpoch ~/ 1000}',
      if (to != null) 'to': '${to.millisecondsSinceEpoch ~/ 1000}',
      if (wx) 'wx': '1',
    })) as Map?;
    return [for (final r in (j?['rows'] as List?) ?? const []) (r as Map).cast<String, dynamic>()];
  }

  /// Історія показника станції із сервера за проміжок: [(час, с; середнє за відрізок часу)], не більше
  /// [points] відрізків. Для висоти за тиском: `pressure` — тиск там, де стоїть станція.
  static Future<List<(int, double)>> history(String key, DateTime from, DateTime to, {int points = 300}) async {
    final j = (await _req('GET', '/api/{dev}/history', q: {
      'key': key,
      'from': '${from.millisecondsSinceEpoch ~/ 1000}',
      'to': '${to.millisecondsSinceEpoch ~/ 1000}',
      'points': '$points',
    })) as Map?;
    return [
      for (final e in (j?['pts'] as List?) ?? const [])
        if (e is List && e.length > 1 && e[0] is num && e[1] is num) ((e[0] as num).round(), (e[1] as num).toDouble()),
    ];
  }

  /// День відрізками: де людина була і яке там було повітря (з треку на сервері).
  static Future<List<WhereSeg>> day({int hours = 24}) async => segments(await track(hours: hours));

  /// Записи треку → відрізки однакового місця (розрив понад 40 хв — новий відрізок).
  static List<WhereSeg> segments(List<Map<String, dynamic>> rows) {
    final out = <WhereSeg>[];
    for (final r in rows) {
      final t = DateTime.fromMillisecondsSinceEpoch((r['ts'] as num).toInt() * 1000);
      final d = WhereDecision.fromJson(r);
      final mac = d.mac ?? d.extra;
      final v = mac == null ? null : (((r['heard'] as Map?)?[mac] as Map?)?['v'] as Map?);
      final air = r['air'] as Map?; // сервер уже знає повітря людини (і станції)
      final tv = (air?['t_in'] as num?) ?? (v?['temperature'] as num?), hv = (air?['h_in'] as num?) ?? (v?['humidity'] as num?);
      final last = out.isEmpty ? null : out.last;
      if (last != null && last.d.src == d.src && last.d.mac == d.mac && t.difference(last.to).inMinutes <= 40) {
        last.to = t;
        last.t = tv ?? last.t;
        last.h = hv ?? last.h;
      } else {
        out.add(WhereSeg(t, t, d, t: tv, h: hv));
      }
    }
    return out;
  }

  /// Звіт «повітря навколо мене» ([AirReports]): air (день…рік) або morning.
  static Future<Map<String, dynamic>> report(String kind, Map<String, String> q) async =>
      (((await _req('GET', '/api/{dev}/report/$kind', q: q)) as Map?) ?? const {}).cast<String, dynamic>();

  /// Стерти свій трек на сервері.
  static Future<int> forget() async => (((await _req('DELETE', '/api/{dev}/whereabouts')) as Map?)?['deleted'] as num?)?.toInt() ?? 0;
}

class WhereException implements Exception {
  const WhereException(this.code);
  final String code;
  @override
  String toString() => code;
}

class _WhereLife with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) => Whereabouts._lifecycle(s);
}
