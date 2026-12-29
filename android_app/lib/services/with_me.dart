import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, kIsWeb;
import 'package:network_info_plus/network_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// «Зі мною»: коли людина не вдома, а телефон чує її брелок (мітку «З собою»), віджет і Головна показують дані
/// брелока, тобто повітря там, де людина зараз. Нічого не треба перемикати: «не вдома» видно з того, що телефон
/// чує брелок, але не чує жодної мітки дому, не бачить станції й не в домашньому Wi-Fi, і так уже кілька хвилин.
///
/// Що чує телефон, приносять перевірки «Де я» (whereabouts.dart): поки додаток відкритий — з того, що він і так
/// слухає, у фоні — раз на ~15 хв разом з оновленням віджетів, без постійного сповіщення.

/// Брелок, як його востаннє чув телефон.
class WithMeFob {
  const WithMeFob(
    this.mac, {
    required this.ts,
    this.name = '',
    this.rssi,
    this.vals = const {},
    this.sensor = '',
    this.iaq,
    this.cal,
  });
  final String mac, name;

  /// Коли телефон його чув, с.
  final int ts;
  final int? rssi;

  /// Що він міряє: temperature, humidity, pressure, gas_resistance, battery…
  final Map<String, num> vals;

  /// Датчик на брелоку (BME688, BME280…; '' — самоопису не чули).
  final String sensor;

  /// Якість повітря 0…500, яку телефон оцінив з опору газу ([FobAir]); null — газу немає або датчик ще гріється.
  final int? iaq;

  /// Калібрування оцінки, % (менше 100 — ще вчиться); null — уже відкалібровано або газу немає.
  final int? cal;

  WithMeFob withAir(int? iaq, int? cal, {Map<String, num>? vals}) =>
      WithMeFob(mac, ts: ts, name: name, rssi: rssi, vals: vals ?? this.vals, sensor: sensor, iaq: iaq, cal: cal);

  Map<String, dynamic> toJson() => {
    'mac': mac,
    'ts': ts,
    if (name.isNotEmpty) 'n': name,
    'r': ?rssi,
    'v': vals,
    if (sensor.isNotEmpty) 's': sensor,
    'q': ?iaq,
    'c': ?cal,
  };

  static WithMeFob? fromJson(Object? j) {
    if (j is! Map || j['mac'] is! String || j['ts'] is! num) return null;
    return WithMeFob(
      j['mac'] as String,
      ts: (j['ts'] as num).toInt(),
      name: '${j['n'] ?? ''}',
      rssi: (j['r'] as num?)?.toInt(),
      vals: {
        for (final e in ((j['v'] as Map?) ?? const {}).entries)
          if (e.value is num) '${e.key}': e.value as num,
      },
      sensor: '${j['s'] ?? ''}',
      iaq: (j['q'] as num?)?.toInt(),
      cal: (j['c'] as num?)?.toInt(),
    );
  }
}

/// Якість повітря біля брелока, коли його не чує станція (людина не вдома): та сама оцінка з опору газу BME68x,
/// що й на станції (ext_sensor.iaq_estimate), і базова лінія так само — найбільший опір за 72 год, але з того,
/// що чув сам телефон (prefs `with_me_gas`). Інший датчик на брелоку — калібрування з нуля. Це оцінка, не BSEC.
class FobAir {
  static const hours = 72;

  /// Перші пів години після початку — датчик гріється, оцінки немає.
  static const warmS = 30 * 60;

  /// (якість 0…500, eCO₂ ppm) з опору газу, базової лінії й вологості — формула станції.
  static (int, int) estimate(num gas, num base, num? hum) {
    final gasScore = base > 0 ? sqrt(min(1.0, gas / base)) * 75.0 : 0.0;
    final double humScore;
    if (hum == null || (hum >= 38 && hum <= 42)) {
      humScore = 25;
    } else if (hum < 38) {
      humScore = 25 * max(0, hum) / 40;
    } else {
      humScore = 25 * max(0, 100 - hum) / 60;
    }
    final iaq = ((100 - gasScore - humScore) * 5).clamp(0.0, 500.0);
    return (iaq.round(), eco2Of(iaq));
  }

  /// eCO₂ (оцінка), ppm, з якості повітря — формула станції.
  static int eco2Of(num iaq) => ((400 + 3.2 * iaq + 0.012 * iaq * iaq) / 10).round() * 10;

  /// Додати опір [gas] о [now] (с) до запису брелока [e] — {s: датчик, t0: початок, h: [[година, найбільший
  /// опір]]} — і повернути новий запис. Інший [sensor] — запис з нуля.
  static Map<String, dynamic> learn(Map<String, dynamic>? e, String sensor, num gas, int now) {
    final hr = now ~/ 3600;
    final was = '${e?['s'] ?? ''}';
    final restart = e == null || (sensor.isNotEmpty && was.isNotEmpty && was != sensor);
    final h = <List<num>>[
      if (!restart)
        for (final x in (e['h'] as List?) ?? const [])
          if (x is List && x.length == 2 && x[0] is num && x[1] is num && (x[0] as num) > hr - hours)
            [x[0] as num, x[1] as num],
    ];
    if (h.isNotEmpty && h.last[0] == hr) {
      h.last[1] = max(h.last[1], gas);
    } else {
      h.add([hr, gas]);
    }
    return {
      's': sensor.isNotEmpty ? sensor : (restart ? '' : was),
      't0': restart ? now : ((e['t0'] as num?)?.toInt() ?? now),
      'h': h,
    };
  }

  /// (якість, калібрування %) з запису [e] і опору зараз: якість null — датчик ще гріється, калібрування
  /// null — уже 72 год.
  static (int?, int?) judge(Map<String, dynamic> e, num gas, num? hum, int now) {
    final run = max(0, now - ((e['t0'] as num?)?.toInt() ?? now));
    final pct = min(100, run * 100 ~/ (hours * 3600));
    final cal = pct < 100 ? pct : null;
    final h = (e['h'] as List?) ?? const [];
    if (run < warmS || h.isEmpty) return (null, cal);
    final base = h.map((x) => (x as List)[1] as num).reduce(max);
    return (estimate(gas, base, hum).$1, cal);
  }
}

/// Що видно з однієї перевірки: ознаки дому і брелок.
class WithMeSeen {
  const WithMeSeen({this.homeTags = const [], this.station = false, this.homeWifi = '', this.geo = '', this.fob});

  /// Мітки дому, які телефон чує зараз (кімнати, спальня, «Надворі»), їхні назви.
  final List<String> homeTags;

  /// Телефон біля станції: на зв'язку з нею по Bluetooth, чує її, або станція теж чує цей брелок.
  final bool station;

  /// Назва домашнього Wi-Fi, у якому зараз телефон ('' — не в ньому або назви не видно).
  final String homeWifi;

  /// За геолокацією: home — удома, away — далеко від дому, '' — невідомо.
  final String geo;

  /// Брелок, який телефон чує зараз (з найсильнішим сигналом).
  final WithMeFob? fob;

  bool get home => homeTags.isNotEmpty || station || homeWifi.isNotEmpty || geo == 'home';
  bool get away => !home && (fob != null || geo == 'away');

  /// Чому так вирішили, коротко.
  String get why {
    if (homeTags.isNotEmpty) return 'чути ${homeTags.take(2).map((n) => '«$n»').join(', ')}';
    if (station) return 'телефон біля станції';
    if (homeWifi.isNotEmpty) return 'домашній Wi-Fi «$homeWifi»';
    if (geo == 'home') return 'за геолокацією вдома';
    if (geo == 'away') return 'за геолокацією далеко від дому';
    if (fob != null) return 'брелок поруч, а міток дому й станції не чути';
    return 'нічого не чути';
  }

  WithMeSeen withWifi(String ssid) => WithMeSeen(homeTags: homeTags, station: station, homeWifi: ssid, geo: geo, fob: fob);
}

/// Стан «Зі мною» (prefs `with_me`): удома чи ні, відколи і що востаннє чули від брелока.
class WithMeState {
  const WithMeState({this.away = false, this.since = 0, this.homeAt = 0, this.awayAt = 0, this.checked = 0, this.why = '', this.fob});

  /// Людина не вдома: кілька хвилин немає ознак дому, а брелок поруч (чи геолокація далеко від дому).
  final bool away;

  /// Відколи так, с (0 — ще не перевіряли).
  final int since;

  /// Остання ознака дому, с.
  final int homeAt;

  /// Перша ознака «не вдома» підряд, с (0 — немає): через [WithMe.awayAfterS] після неї стає «не вдома».
  final int awayAt;

  /// Остання перевірка, с.
  final int checked;

  /// Чому так, коротко: «чути «Спальня»», «брелок поруч, а міток дому й станції не чути».
  final String why;

  /// Останнє, що телефон чув від брелока.
  final WithMeFob? fob;

  /// Схоже, людина виходить: ознаки «не вдома» вже є, але ще не кілька хвилин.
  bool get leaving => !away && awayAt > 0;

  WithMeState withFob(WithMeFob? f) =>
      WithMeState(away: away, since: since, homeAt: homeAt, awayAt: awayAt, checked: checked, why: why, fob: f);

  /// Показувати брелок «Зі мною»: людина не вдома, і брелок чули нещодавно.
  bool showAt(int now) => away && fob != null && now - fob!.ts <= WithMe.fobFreshS;

  Map<String, dynamic> toJson() => {
    'away': away,
    'since': since,
    'home_at': homeAt,
    if (awayAt > 0) 'away_at': awayAt,
    'checked': checked,
    if (why.isNotEmpty) 'why': why,
    'fob': ?fob?.toJson(),
  };

  static WithMeState fromJson(Map j) {
    int i(Object? v) => v is num ? v.toInt() : 0;
    return WithMeState(
      away: j['away'] == true,
      since: i(j['since']),
      homeAt: i(j['home_at']),
      awayAt: i(j['away_at']),
      checked: i(j['checked']),
      why: '${j['why'] ?? ''}',
      fob: WithMeFob.fromJson(j['fob']),
    );
  }
}

class WithMe {
  /// Якість повітря, яку телефон сам оцінив для брелока [mac], у тих самих полях, що дає станція: iaq, eco2,
  /// iaq_cal. [ts] — час вимірів, с: оцінка, далі ніж на 20 хв від нього, не про них. Порожньо — оцінки немає.
  static Map<String, num> airOf(String mac, int ts) {
    final f = state.value.fob;
    if (!on.value || f == null || f.mac != mac || (ts - f.ts).abs() > 20 * 60) return const {};
    final q = f.iaq;
    return {if (q != null) ...{'iaq': q, 'eco2': FobAir.eco2Of(q)}, 'iaq_cal': ?f.cal};
  }

  /// Стільки, с, ознаки «не вдома» мають триматися, щоб перемкнути: біля дверей мітки дому то чути, то ні.
  static const awayAfterS = 4 * 60;

  /// Останню ознаку дому бачили так давно, с, — брелок без ознак дому перемикає з першої ж перевірки. Android
  /// часом не запускає фонову перевірку годину-дві, і чекати ще одну — це ще година «вдома», коли людини там нема.
  static const homeQuietS = 30 * 60;

  /// Дані брелока свіжі стільки, с: у фоні телефон читає його раз на ~15 хв, а Android буває пропускає раз-другий.
  static const fobFreshS = 45 * 60;

  /// Скільки домашніх мереж пам'ятати (2,4 і 5 ГГц, гостьова, у батьків — ні, лише там, де мітки дому).
  static const maxWifi = 6;

  static final state = ValueNotifier<WithMeState>(const WithMeState());

  /// Увімкнено (prefs `with_me_on`, типово так): без брелока все одно нічого не робить.
  static final on = ValueNotifier<bool>(true);

  /// Тести й демо: підмінити назву Wi-Fi, у якому телефон (null — не в Wi-Fi чи назви не видно).
  static Future<String?> Function()? wifiProbe;

  static const _key = 'with_me', _onKey = 'with_me_on', _wifiKey = 'with_me_wifi', _gasKey = 'with_me_gas';
  static bool _loaded = false;

  static int get _nowSec => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Прочитати стан, якщо ще не читали (фон: віджет пишеться раніше за перевірку брелока).
  static Future<void> ensureLoaded() async {
    if (!_loaded) await load();
  }

  /// Прочитати стан і перемикач. [fresh] — спершу перечитати prefs: фонова перевірка (окремий рушій Flutter)
  /// пише свій стан у той самий файл, а кеш prefs цього рушія про це не знає, поки його не перечитати. Без цього
  /// відкритий додаток рахував «не вдома» від свого старого стану і затирав те, що вже вирішив фон.
  static Future<void> load({bool fresh = false}) async {
    final p = await SharedPreferences.getInstance();
    if (fresh) {
      try {
        await p.reload();
      } catch (_) {}
    }
    on.value = p.getBool(_onKey) ?? true;
    try {
      final raw = p.getString(_key);
      if (raw != null) state.value = WithMeState.fromJson(jsonDecode(raw) as Map);
    } catch (_) {}
    _loaded = true;
  }

  /// Увімкнути чи вимкнути. Вимкнено — стан забувається, щоб віджет не показав старого брелока.
  static Future<void> setOn(bool v) async {
    final p = await SharedPreferences.getInstance();
    on.value = v;
    await p.setBool(_onKey, v);
    if (!v) {
      state.value = const WithMeState();
      await p.remove(_key);
    }
  }

  /// Наступний стан за тим, що видно зараз ([now], с). Ознака дому перемикає одразу; «не вдома» — коли
  /// ознаки дому зникли й не повертались [awayAfterS] (геолокація далеко від дому — одразу). Нічого не видно —
  /// лишається як було.
  ///
  /// Теж одразу: [steady] — телефон уже з хвилину безперервно слухає ефір (додаток відкритий) і за весь цей час
  /// не почув жодної мітки дому, лише брелок; або ознак дому не було вже [homeQuietS] (фон, який Android
  /// запускає рідко). Чекати ще 4 хв тоді нема чого: людина дивиться на телефон зараз.
  static WithMeState next(WithMeState s, WithMeSeen seen, int now, {bool steady = false}) {
    final fob = seen.fob ?? s.fob;
    final since = s.since == 0 ? now : s.since;
    if (seen.home) {
      return WithMeState(since: s.away ? now : since, homeAt: now, checked: now, why: seen.why, fob: fob);
    }
    if (seen.away) {
      if (s.away) return WithMeState(away: true, since: since, homeAt: s.homeAt, checked: now, why: seen.why, fob: fob);
      final first = s.awayAt > 0 ? s.awayAt : now;
      final quiet = s.homeAt > 0 && now - s.homeAt >= homeQuietS;
      if (seen.geo == 'away' || steady || quiet || now - first >= awayAfterS) {
        return WithMeState(away: true, since: now, homeAt: s.homeAt, checked: now, why: seen.why, fob: fob);
      }
      return WithMeState(since: since, homeAt: s.homeAt, awayAt: first, checked: now, why: seen.why, fob: fob);
    }
    return WithMeState(
      away: s.away,
      since: since,
      homeAt: s.homeAt,
      awayAt: s.awayAt,
      checked: now,
      why: s.away ? 'брелок зараз не чути' : seen.why,
      fob: fob,
    );
  }

  /// Записати, що видно зараз (перевірка «Де я», фон чи відкритий додаток). Домашній Wi-Fi упізнаємо за
  /// назвою; коли телефон точно вдома (чує мітки дому чи станцію), назву мережі запам'ятовуємо.
  /// [steady] — див. [next]. Стан щоразу перечитується з prefs: фон міг уже вирішити «не вдома».
  static Future<WithMeState> note(WithMeSeen seen, {int? now, bool steady = false}) async {
    await load(fresh: true);
    final t = now ?? _nowSec;
    var s = seen;
    final ssid = await wifiName();
    if (ssid != null) {
      if ((await homeWifi()).contains(ssid)) {
        s = seen.withWifi(ssid);
      } else if (seen.homeTags.isNotEmpty || seen.station) {
        await _learn(ssid, t);
      }
    }
    final old = state.value;
    var n = next(old, s, t, steady: steady);
    final f = seen.fob;
    if (f != null) n = n.withFob(await _air(f, old.fob, t));
    state.value = n;
    try {
      await (await SharedPreferences.getInstance()).setString(_key, jsonEncode(n.toJson()));
    } catch (_) {}
    if (n.away != old.away) debugPrint('[withme] ${n.away ? 'не вдома' : 'вдома'}: ${n.why}');
    return n;
  }

  /// Оцінка повітря для щойно почутого брелока [f] ([FobAir]). Пакет без опору газу (самопис приходить не з
  /// кожним) — беремо минулу оцінку, якщо їй до 20 хв.
  static Future<WithMeFob> _air(WithMeFob f, WithMeFob? was, int now) async {
    final gas = f.vals['gas_resistance'];
    if (gas == null || gas <= 0) {
      final keep = was != null && was.mac == f.mac && was.iaq != null && now - was.ts <= 20 * 60;
      return keep ? f.withAir(was.iaq, was.cal) : f;
    }
    try {
      final p = await SharedPreferences.getInstance();
      final all = <String, dynamic>{};
      try {
        all.addAll((jsonDecode(p.getString(_gasKey) ?? '{}') as Map).cast<String, dynamic>());
      } catch (_) {}
      final e = FobAir.learn((all[f.mac] as Map?)?.cast<String, dynamic>(), f.sensor, gas, now);
      all[f.mac] = e;
      await p.setString(_gasKey, jsonEncode(all));
      final (iaq, cal) = FobAir.judge(e, gas, f.vals['humidity'], now);
      return f.withAir(iaq, cal);
    } catch (e) {
      debugPrint('[withme] газ: $e');
      return f;
    }
  }

  // ── домашній Wi-Fi ─────────────────────────────────────────────────────────

  /// Назва Wi-Fi, у якому телефон; null — не в Wi-Fi або Android її не показує (без дозволу на місце, а у фоні —
  /// без дозволу «Завжди»). Тоді вирішують мітки і станція.
  static Future<String?> wifiName() async {
    if (kIsWeb) return null;
    try {
      final raw = await (wifiProbe ?? () => NetworkInfo().getWifiName())().timeout(const Duration(seconds: 3));
      var n = (raw ?? '').trim();
      if (n.length >= 2 && n.startsWith('"') && n.endsWith('"')) n = n.substring(1, n.length - 1);
      return n.isEmpty || n == '<unknown ssid>' ? null : n;
    } catch (_) {
      return null;
    }
  }

  /// Запам'ятовані домашні мережі (найновіші першими).
  static Future<List<String>> homeWifi() async => [for (final e in await _wifi()) e.$1];

  static Future<List<(String, int)>> _wifi() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_wifiKey);
      if (raw == null) return [];
      return [
        for (final e in jsonDecode(raw) as List)
          if (e is Map && e['s'] is String) ('${e['s']}', (e['t'] as num?)?.toInt() ?? 0),
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _learn(String ssid, int t) async {
    final l = [(ssid, t), for (final e in await _wifi()) if (e.$1 != ssid) e];
    await (await SharedPreferences.getInstance()).setString(
      _wifiKey,
      jsonEncode([for (final e in l.take(maxWifi)) {'s': e.$1, 't': e.$2}]),
    );
    debugPrint('[withme] домашній Wi-Fi: «$ssid»');
  }

  /// Запам'ятати мережу як домашню вручну (демо; кнопка «це мій дім», якщо знадобиться).
  static Future<void> rememberWifi(String ssid) => _learn(ssid, _nowSec);

  /// Забути домашні мережі (запам'ятаються знову, коли телефон буде вдома).
  static Future<void> forgetWifi() async => (await SharedPreferences.getInstance()).remove(_wifiKey);
}
