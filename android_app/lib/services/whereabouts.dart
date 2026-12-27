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
import 'diary.dart' show Diary;
import 'rooms.dart';
import 'rooms_widget.dart' show RoomsWidgetSync;
import 'tag_store.dart';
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
    'precise': 'Постійно у фоні раз на 2 хв, точне місце й трек. Висить сповіщення. Батарея — приблизно 5–10 % на добу.',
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
        trackM = 250;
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
      return raw == null ? WhereCfg() : fromJson((jsonDecode(raw) as Map).cast<String, dynamic>());
    } catch (_) {
      return WhereCfg();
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

/// Що на телефоні заважає «Де я» записувати місця, коли додаток закритий, — те, що людина може виправити.
class WhereHealth {
  const WhereHealth({this.locOff = false, this.perm, this.battery});

  /// Місце (геолокація) на телефоні вимкнене зовсім.
  final bool locOff;

  /// Дозвіл на місце; null — невідомо.
  final LocationPermission? perm;

  /// Android не обмежує додаток у фоні (економію батареї для нього вимкнено); null — невідомо.
  final bool? battery;

  /// Що заважає за цих налаштувань, найважливіше першим: (код, текст). Коди: geo_off, loc_off, perm, bg_perm,
  /// battery.
  List<(String, String)> issues(WhereCfg c) {
    if (!c.on) return const [];
    final p = perm;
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
      if (c.listen != 'open' && battery == false)
        (
          'battery',
          'Android економить батарею на цьому додатку і пропускає фонові перевірки: звідси години без жодної точки.',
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

  /// Остання проблема: bt_off | no_perm | no_server | old_server | '' (усе гаразд).
  static final problem = ValueNotifier<String>('');

  /// Демо/тести: підмінити сервер (method, path, body) → JSON.
  static Future<Object?> Function(String method, String path, Map<String, dynamic>? body)? fake;

  static Station? _st;
  static Timer? _timer, _liveT;
  static StreamSubscription<Position>? _move;
  static bool _visible = true, _busy = false;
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

  /// Нові налаштування: зберегти, переналаштувати таймер, службу й трек.
  static Future<void> apply(WhereCfg c) async {
    _cfg = c;
    await c.save();
    _timer?.cancel();
    _timer = null;
    await _move?.cancel();
    _move = null;
    final fg = c.on && c.listen == 'fg';
    serviceEvery = c.every;
    serviceLocation = fg && c.geo != 'off' && await _locAllowed(background: false);
    service.value = fg;
    if (!c.on || kIsWeb) return;
    _timer = Timer.periodic(Duration(minutes: c.every), (_) {
      if (fg || _visible) unawaited(check(why: 'timer'));
    });
    if (fg && c.geo != 'off' && c.trackM > 0 && serviceLocation) {
      try {
        _move = Geolocator.getPositionStream(
          locationSettings: LocationSettings(
            accuracy: c.geo == 'fine' ? LocationAccuracy.high : LocationAccuracy.low,
            distanceFilter: c.trackM,
          ),
        ).listen((p) => unawaited(check(why: 'move', pos: p)), onError: (Object e) => debugPrint('[where] трек: $e'));
      } catch (e) {
        debugPrint('[where] трек: $e');
      }
    }
    // перша перевірка — одразу, якщо давно не перевіряли (і фон теж)
    final last = (await _prefs()).getInt(_lastKey) ?? 0;
    if (_nowSec - last > c.every * 60) unawaited(check(why: 'start'));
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
    if (_cfg.on && _nowSec - (p.getInt(_lastKey) ?? 0) > _cfg.every * 60) unawaited(check(why: 'resume'));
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
    final last = (await SharedPreferences.getInstance()).getInt(_lastKey) ?? 0;
    // режим fg перевіряє сам (служба тримає додаток), тут лише страховка, якщо його приспали
    final gap = c.on && c.listen == 'fg' ? max(c.every * 3, 10) : 10;
    final listen = withMe || (c.on && (c.listen == 'bg' || c.listen == 'fg'));
    if (listen && _nowSec - last >= gap * 60) {
      await check(background: true, why: c.on && c.listen != 'open' ? 'bg' : 'withme');
    } else if (c.on) {
      await flush();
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

  /// Одна перевірка: послухати ефір, (за бажанням) взяти місце, вирішити, поставити в чергу й дослати.
  static Future<WhereRow?> check({bool background = false, String why = '', Position? pos, bool manual = false}) async {
    if (kIsWeb || _busy) return null;
    _busy = true;
    try {
      final c = _cfg;
      // «Де я» сам: увімкнено і (у фоні) не «лише з відкритим додатком»; інакше перевірка — лише для «Зі мною»:
      // без геолокації й без сервера
      final where = c.on && !(background && c.listen == 'open');
      final p = await SharedPreferences.getInstance();
      await p.setInt(_lastKey, _nowSec);
      final metas = await _metas();
      final wear = wearOf(c, metas), bed = bedOf(c, metas);
      final heard = await _listen(Duration(seconds: c.scanS), metas, manual: manual);
      final loc = pos ?? (!where || c.geo == 'off' ? null : await _position(c.geo, background: background));
      final station = stationNear(heard.$2, heard.$1, await _stationHears(), wear);
      final home = await _home();
      if (WithMe.on.value && wear.isNotEmpty) {
        _liveAt = _nowSec;
        await WithMe.note(
          seenOf(heard.$1, wear: wear, bed: bed, station: station, geo: geoOf(loc, home, c.homeR)),
          steady: !background && (TagStore.listenAge ?? 0) >= steadyS,
        );
      }
      if (!where) return null;
      final row = WhereRow(
        _nowSec,
        tz: DateTime.now().timeZoneOffset.inMinutes,
        st: station,
        bt: heard.$3,
        sr: await Rooms.saved(),
        lat: loc == null ? null : (loc.latitude * 1e5).round() / 1e5,
        lon: loc == null ? null : (loc.longitude * 1e5).round() / 1e5,
        acc: loc?.accuracy.roundToDouble(),
        heard: heard.$1,
      );
      final d = decide(row, wear: wear, bed: bed, home: home, homeR: c.homeR);
      now.value = (row, d);
      await p.setString(_nowKey, jsonEncode({'row': row.toJson(), 'd': _decJson(d)}));
      debugPrint('[where] $why: ${d.src} ${d.name} (${row.heard.length} міток${row.st ? ', станція' : ''}${loc != null ? ', місце' : ''})');
      if (c.send) {
        await _enqueue(row);
        await flush();
      }
      return row;
    } catch (e) {
      debugPrint('[where] перевірка: $e');
      return null;
    } finally {
      _busy = false;
    }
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
  static Future<(Map<String, WhereHeard>, bool, bool)> _listen(Duration d, List<TagMeta> metas, {bool manual = false}) async {
    final out = <String, WhereHeard>{};
    final byMac = {for (final m in metas) m.mac: m};
    var stationAdv = false;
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

    if (kIsWeb) return (out, stationAdv, false);
    var listened = false;
    try {
      final bt = await FlutterBluePlus.adapterState
          .firstWhere((s) => s != BluetoothAdapterState.unknown)
          .timeout(const Duration(seconds: 3), onTimeout: () => BluetoothAdapterState.unknown);
      if (bt != BluetoothAdapterState.on) {
        problem.value = 'bt_off';
        return (out, stationAdv, false);
      }
      if (AirSensorScanner.busy > 0) return (out, stationAdv, false); // телефон саме з'єднаний з міткою — не заважаємо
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
          );
          started = true;
        }
        await Future<void>.delayed(d);
        listened = true;
      } finally {
        await sub.cancel();
        if (started && !AirSensorScanner.keepScan() && FlutterBluePlus.isScanningNow) {
          try {
            await FlutterBluePlus.stopScan();
          } catch (_) {}
        }
      }
      if (problem.value == 'bt_off') problem.value = '';
    } catch (e) {
      debugPrint('[where] ефір: $e');
    }
    return (out, stationAdv, listened);
  }

  /// Станція чує ці мітки зараз (MAC): зі свіжого стану (додаток відкритий) або запам'ятованого для фону.
  static Future<Set<String>> _stationHears() async {
    final st = _st;
    if (st != null && st.state != null && st.stateRx != null && DateTime.now().difference(st.stateRx!).inSeconds < 120) {
      return {
        for (final e in TagStore.stationExt(st).entries)
          if (const {'ok', 'gaps'}.contains(e.value['link']) || (e.value['link'] == null && ((e.value['age'] as num?) ?? 9999) < 90))
            e.key,
      };
    }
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

  /// Останнє відоме місце годиться як «зараз», якщо йому не більше [fine] — 2 хв, інакше 10 хв.
  @visibleForTesting
  static Position? freshOf(Position? p, String geo, {DateTime? now}) =>
      p != null && (now ?? DateTime.now()).difference(p.timestamp) <= Duration(minutes: geo == 'fine' ? 2 : 10) ? p : null;

  static Future<Position?> _position(String geo, {required bool background}) async {
    Position? last;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      // у фоні без дозволу «Завжди» Android місця не дасть; служба fg має свій тип location
      final fgService = service.value && serviceLocation;
      if (!await _locAllowed(background: background && !fgService)) {
        problem.value = 'no_perm';
        return null;
      }
      if (problem.value == 'no_perm') problem.value = '';
      last = await Geolocator.getLastKnownPosition();
      final ok = freshOf(last, geo);
      if (ok != null) return ok;
      // «приблизно» — квартал за Wi-Fi і вежами (BALANCED, ~100 м), а не «місто» (LOW_POWER, до 10 км)
      return await Geolocator.getCurrentPosition(
        locationSettings: LocationSettings(
          accuracy: geo == 'fine' ? LocationAccuracy.high : LocationAccuracy.medium,
          timeLimit: const Duration(seconds: 30),
        ),
      );
    } catch (e) {
      debugPrint('[where] місце: $e');
      // свіжого місця не дали (у фоні Android це робить неохоче). Старе останнє відоме — лише якщо воно свіже:
      // інакше точка стала б на карті там, де телефон був годину тому (часто вдома), а «Зі мною» вирішив би «вдома»
      try {
        last = await Geolocator.getLastKnownPosition();
      } catch (_) {}
      return freshOf(last, geo);
    }
  }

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
    return WhereHealth(locOff: locOff, perm: perm, battery: battery);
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
  static Future<void> enqueue(WhereRow r) => _enqueue(r);

  static Future<void> _enqueue(WhereRow r) async {
    final p = await _prefs();
    final q = p.getStringList(_queueKey) ?? [];
    q.add(jsonEncode(r.toJson()));
    // без мережі тиждень у режимі «Точно» — до ~5000 записів; лишаємо найсвіжіші
    await p.setStringList(_queueKey, q.length > 3000 ? q.sublist(q.length - 3000) : q);
  }

  static Future<Object?> _req(String method, String path, {Map<String, dynamic>? body, Map<String, String>? q}) async {
    if (fake != null) return fake!(method, path, body);
    final x = await Diary.ctx();
    if (x == null) throw const WhereException('no_server');
    final name = await Diary.myName();
    final u = x.$1.replace(
      path: path.replaceAll('{dev}', x.$3),
      queryParameters: {...?q, if (name.isNotEmpty) 'person': name},
    );
    final rq = http.Request(method, u)..headers.addAll(x.$2);
    if (body != null) rq.body = jsonEncode(body);
    final r = await http.Response.fromStream(await rq.send().timeout(const Duration(seconds: 30)));
    if (r.statusCode == 404 || r.statusCode == 405) throw const WhereException('old_server');
    if (r.statusCode != 200) throw WhereException('HTTP ${r.statusCode}');
    return r.body.isEmpty ? null : jsonDecode(utf8.decode(r.bodyBytes));
  }

  /// Дослати чергу на сервер (по 500). → скільки прийнято.
  static Future<int> flush() async {
    final p = await _prefs();
    var q = p.getStringList(_queueKey) ?? [];
    var sent = 0;
    try {
      final metas = await _metas();
      while (q.isNotEmpty) {
        final part = q.take(500).toList();
        await _req('POST', '/api/{dev}/whereabouts', body: {
          'cfg': {'wear': wearOf(_cfg, metas), 'bed': bedOf(_cfg, metas), 'home_r': _cfg.homeR},
          'rows': [for (final s in part) jsonDecode(s)],
        });
        sent += part.length;
        q = q.sublist(part.length);
        await p.setStringList(_queueKey, q);
      }
      if (problem.value == 'no_server' || problem.value == 'old_server') problem.value = '';
    } on WhereException catch (e) {
      if (e.code == 'no_server' || e.code == 'old_server') problem.value = e.code;
      debugPrint('[where] сервер: ${e.code}');
    } catch (e) {
      debugPrint('[where] сервер: $e');
    }
    return sent;
  }

  /// Скільки перевірок чекає на сервер.
  static Future<int> queued() async => ((await _prefs()).getStringList(_queueKey) ?? []).length;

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
  static Future<List<Map<String, dynamic>>> track({int hours = 24, bool wx = false}) async {
    final j = (await _req('GET', '/api/{dev}/whereabouts', q: {'hours': '$hours', if (wx) 'wx': '1'})) as Map?;
    return [for (final r in (j?['rows'] as List?) ?? const []) (r as Map).cast<String, dynamic>()];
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
