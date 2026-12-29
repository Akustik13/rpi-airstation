import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'whereabouts.dart' show distM;

/// Рівень дому: на скільки метрів показ брелока [mac] розходиться зі станцією, коли вони поруч (датчики тиску
/// мають сталий зсув один від одного). Запам'ятовується, щоб день без жодної хвилини вдома теж мав висоту.
class AltLevel {
  const AltLevel(this.mac, this.bias, this.ts);
  final String mac;
  final double bias;
  final int ts;

  static const _key = 'where_alt_level';

  static Future<AltLevel?> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw == null) return null;
      final j = jsonDecode(raw) as Map;
      return AltLevel('${j['mac']}', (j['bias'] as num).toDouble(), (j['ts'] as num).toInt());
    } catch (_) {
      return null;
    }
  }

  Future<void> save() async => (await SharedPreferences.getInstance())
      .setString(_key, jsonEncode({'mac': mac, 'bias': double.parse(bias.toStringAsFixed(2)), 'ts': ts}));
}

/// Що вийшло з висотою за проміжок.
class AltInfo {
  const AltInfo({this.n = 0, this.mac = '', this.home, this.levelled = false, this.noRef = false, this.level});

  /// Скільки записів треку отримали висоту.
  final int n;

  /// Брелок, за тиском якого вона порахована.
  final String mac;

  /// Висота дому (станції) над рівнем моря, м; null — невідома: тоді висота рахується від рівня дому.
  final double? home;

  /// Рівень звірено з домом: за цей проміжок брелок був удома або звіряли раніше.
  final bool levelled;

  /// Брелок тиск міряв, а тиску станції за цей час на сервері немає — висоту порахувати нема з чим.
  final bool noRef;

  /// Свіжий рівень дому з цього проміжку — запам'ятати ([AltLevel.save]); null — удома не були.
  final AltLevel? level;

  bool get any => n > 0;
}

class _Smp {
  _Smp(this.ts, this.p, this.row);
  final int ts;
  final double p;
  final Map<String, dynamic> row;

  /// На скільки метрів вище за станцію (ще без звірки рівня), потім — уже звірене.
  double h = 0;
}

class _Home {
  _Home(this.t0, this.t1, this.b0, this.b1, this.n);
  final int t0, t1, n;
  final double b0, b1;
}

/// Висота за тиском для треку «Де я».
///
/// Брелок з людиною міряє тиск. Станція вдома теж міряє тиск і стоїть на відомій висоті. Що вище, то тиск
/// менший — приблизно на 1 гПа кожні 8 м, — тож різниця тисків брелока й станції тієї самої хвилини — це
/// різниця висот. Погода при цьому скорочується: вона міняє обидва тиски однаково.
///
/// Два датчики показують трохи різне й на одному столі (до кількох гПа, це десятки метрів), тому рівень
/// звіряємо вдома: коли телефон чує брелок біля станції чи мітки спальні, брелок — на рівні дому. Поки людина
/// десь ходить, зсув береться між тим, що було перед виходом, і тим, що стало після повернення.
class TrackAlt {
  /// Газова стала сухого повітря, поділена на прискорення вільного падіння, м/К.
  static const _rg = 29.2717;

  /// На скільки метрів точка з тиском [p] (гПа) вища за місце з тиском [ref]; [tC] — температура надворі.
  /// Гіпсометрична формула; повітря з висотою холоднішає на 6,5° на кілометр — беремо середнє для шару.
  static double above(double ref, double p, {double tC = 10}) {
    var h = 0.0;
    for (var i = 0; i < 3; i++) {
      h = _rg * (tC + 273.15 + 0.00325 * h) * log(ref / p);
    }
    return h;
  }

  /// Станцію вважаємо свіжою, якщо виміри з обох боків не далі ніж за [refGapS] с, або один — за [refNearS] с.
  static const refGapS = 900, refNearS = 600;

  /// Між сусідніми вимірами брелока висоту рахуємо лінійно, якщо між ними не більше [joinS] с; інакше точка
  /// бере найближчий вимір не далі ніж за [nearS] с.
  static const joinS = 390, nearS = 170;

  /// Періоди вдома розділяє перерва понад [homeGapS] с; рівень на краях періоду — за [edgeN] вимірами.
  static const homeGapS = 1800, edgeN = 15;

  /// Запис «біля дому за місцем»: не далі ніж [homeM] м від дому й не грубіший за [homeAccM] м. Запасний
  /// доказ для рівня — коли вдома телефон чує лише брелок (станція далеко, міток кімнат немає).
  static const homeM = 120.0, homeAccM = 100.0;

  /// Підйом чи спуск менший за це, м, — шум датчика, у набір висоти не йде.
  static const climbEps = 3.0;

  static int _ts(Map<String, dynamic> r) => (r['ts'] as num).toInt();

  static Map? _vals(Map<String, dynamic> r, String mac) {
    final h = r['heard'];
    final e = h is Map ? h[mac] : null;
    final v = e is Map ? e['v'] : null;
    return v is Map ? v : null;
  }

  static double? _pressure(Map<String, dynamic> r, String mac) {
    final p = _vals(r, mac)?['pressure'];
    return p is num && p > 300 && p < 1100 ? p.toDouble() : null;
  }

  /// Брелок, за тиском якого рахувати висоту: той, що за цей час найчастіше був з людиною і міряв тиск.
  /// Кілька брелоків не змішуємо — у кожного датчика свій зсув.
  static String? fob(Iterable<Map<String, dynamic>> rows) {
    final n = <String, int>{};
    for (final r in rows) {
      final h = r['heard'];
      if (h is! Map) continue;
      for (final e in h.entries) {
        final x = e.value, mac = '${e.key}';
        if (x is! Map) continue;
        final worn = x['k'] == 'carry' || (r['src'] == 'keyfob' && r['mac'] == mac);
        if (worn && _pressure(r, mac) != null) n[mac] = (n[mac] ?? 0) + 1;
      }
    }
    if (n.isEmpty) return null;
    final macs = n.keys.toList()..sort((a, b) => n[b] != n[a] ? n[b]!.compareTo(n[a]!) : a.compareTo(b));
    return macs.first;
  }

  /// Тиск станції в момент [ts]: між сусідніми вимірами — лінійно; null — станція тоді мовчала.
  static double? refAt(List<(int, double)> st, int ts) {
    var lo = 0, hi = st.length; // перший вимір, пізніший за ts
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (st[mid].$1 <= ts) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final a = lo > 0 ? st[lo - 1] : null, b = lo < st.length ? st[lo] : null;
    if (a != null && b != null && ts - a.$1 <= refGapS && b.$1 - ts <= refGapS) {
      return b.$1 == a.$1 ? a.$2 : a.$2 + (b.$2 - a.$2) * (ts - a.$1) / (b.$1 - a.$1);
    }
    if (a != null && ts - a.$1 <= refNearS) return a.$2;
    if (b != null && b.$1 - ts <= refNearS) return b.$2;
    return null;
  }

  static double _median(Iterable<double> xs) {
    final s = xs.toList()..sort();
    return s.length.isOdd ? s[s.length ~/ 2] : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
  }

  static double _lerp(int t0, double v0, int t1, double v1, int t) =>
      t1 <= t0 ? v0 : v0 + (v1 - v0) * ((t - t0) / (t1 - t0)).clamp(0.0, 1.0);

  static bool _located(Map<String, dynamic> r) => r['lat'] is num && r['lon'] is num;

  /// Телефон між цими двома записами зрушив (обидва з місцем, далі ніж за 15 м; точки «за рухом» — не ближче 25).
  static bool _apart(Map<String, dynamic> a, Map<String, dynamic> b) =>
      _located(a) &&
      _located(b) &&
      distM(((a['lat'] as num).toDouble(), (a['lon'] as num).toDouble()),
              ((b['lat'] as num).toDouble(), (b['lon'] as num).toDouble())) >
          15;

  /// Точка «за рухом» несе показники останньої перевірки щонайбільше стільки секунд (у режимі «Точно» — до
  /// 2 хв 45 с): пізніший запис з тими самими числами — уже новий вимір (уночі вдома вони не міняються годинами).
  static const copyS = 170;

  /// Порахувати висоту й дописати її в записи треку: `r['me'] = {'alt': м над рівнем моря}`, а коли висота
  /// дому невідома — `{'up': м від рівня дому}`.
  ///
  /// [rows] — трек сервера за проміжок (з місцем і без); [station] — тиск станції за той самий час
  /// [(час, гПа)]; [home] — висота станції над рівнем моря; [saved] — рівень дому, звірений раніше;
  /// [place] — де дім (місце станції), якщо відомо.
  static AltInfo attach(
    List<Map<String, dynamic>> rows, {
    required List<(int, double)> station,
    double? home,
    AltLevel? saved,
    (double, double)? place,
  }) {
    for (final r in rows) {
      final me = r['me'];
      if (me is Map) {
        me
          ..remove('alt')
          ..remove('up');
      }
    }
    final order = [
      for (final r in rows)
        if (r['ts'] is num) r,
    ]..sort((a, b) => _ts(a).compareTo(_ts(b)));
    final mac = fob(order);
    if (mac == null) return AltInfo(home: home);

    // виміри тиску брелока. Точка «за рухом» мітки не слухає — несе те, що чули на останній перевірці: той
    // самий вимір, а телефон уже деінде. Такі копії — не виміри: їхня висота береться між сусідніми.
    final smp = <_Smp>[];
    String? sig;
    Map<String, dynamic>? last; // запис останнього виміру
    double? tOut;
    for (final r in order) {
      final wx = r['wx'];
      if (wx is Map && wx['t_out'] is num) tOut = (wx['t_out'] as num).toDouble();
      final p = _pressure(r, mac);
      if (p == null) continue;
      final v = _vals(r, mac)!;
      final g = (v.entries.map((e) => '${e.key}=${e.value}').toList()..sort()).join(',');
      if (g == sig && _apart(last!, r) && _ts(r) - _ts(last) <= copyS) continue;
      sig = g;
      last = r;
      final ref = refAt(station, _ts(r));
      if (ref == null) continue;
      final h = above(ref, p, tC: tOut ?? 10);
      if (h.abs() > 9000) continue;
      smp.add(_Smp(_ts(r), p, r)..h = h);
    }
    if (smp.isEmpty) return AltInfo(mac: mac, home: home, noRef: true);

    // рівень дому: брелок поруч зі станцією чи міткою спальні. Якщо таких записів обмаль (станція далеко від
    // кімнат, спальні немає) — годяться й мітки кімнат. А коли вдома телефон чує сам лише брелок — записи, що
    // за місцем лягли на дім: вулиця під вікнами теж потрапить, але рівень — це медіана, а вдома людина довше
    bool near(Map<String, dynamic> r) => r['src'] == 'bed' || r['src'] == 'station' || r['st'] == 1 || r['st'] == true;
    bool room(Map<String, dynamic> r) => near(r) || r['src'] == 'room';
    bool spot(Map<String, dynamic> r) =>
        _located(r) &&
        (r['acc'] is! num || (r['acc'] as num) <= homeAccM) &&
        distM(place!, ((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble())) <= homeM;
    var anchors = [for (final s in smp) if (near(s.row)) s];
    if (anchors.length < 3) anchors = [for (final s in smp) if (room(s.row)) s];
    if (anchors.length < 3 && place != null) {
      final byPlace = [for (final s in smp) if (room(s.row) || spot(s.row)) s];
      if (byPlace.length >= 3) anchors = byPlace;
    }
    var homes = <_Home>[];
    for (var i = 0; i < anchors.length;) {
      var j = i;
      while (j + 1 < anchors.length && anchors[j + 1].ts - anchors[j].ts <= homeGapS) {
        j++;
      }
      final n = j - i + 1, k = min(edgeN, n);
      homes.add(_Home(
        anchors[i].ts,
        anchors[j].ts,
        _median([for (var x = i; x < i + k; x++) anchors[x].h]),
        _median([for (var x = j - k + 1; x <= j; x++) anchors[x].h]),
        n,
      ));
      i = j + 1;
    }
    // один-два записи «вдома» підряд — замало для рівня (сигнал станції дістає й до сходів чи двору), хіба
    // що інших немає: тоді рівень один на весь проміжок
    if (homes.any((h) => h.n >= 3)) {
      homes = [for (final h in homes) if (h.n >= 3) h];
    } else if (anchors.isNotEmpty) {
      final b = _median(anchors.map((s) => s.h));
      homes = [_Home(anchors.first.ts, anchors.last.ts, b, b, anchors.length)];
    }
    AltLevel? level;
    if (homes.isNotEmpty) {
      level = AltLevel(mac, homes.last.b1, homes.last.t1);
    } else if (saved != null && saved.mac == mac) {
      homes = [_Home(saved.ts, saved.ts, saved.bias, saved.bias, 1)];
    }
    double bias(int ts) {
      if (homes.isEmpty) return 0;
      if (ts <= homes.first.t0) return homes.first.b0;
      for (var i = 0; i < homes.length; i++) {
        final h = homes[i];
        if (ts <= h.t1) return _lerp(h.t0, h.b0, h.t1, h.b1, ts);
        if (i + 1 < homes.length && ts < homes[i + 1].t0) return _lerp(h.t1, h.b1, homes[i + 1].t0, homes[i + 1].b0, ts);
      }
      return homes.last.b1;
    }

    for (final s in smp) {
      s.h -= bias(s.ts);
    }

    // кожному запису — висота: свій вимір, між сусідніми вимірами — лінійно, далеко від вимірів — нічого
    final key = home == null ? 'up' : 'alt';
    var n = 0, k = 0; // smp[k] — перший вимір не раніший за запис
    for (final r in order) {
      final ts = _ts(r);
      while (k < smp.length && smp[k].ts < ts) {
        k++;
      }
      final a = k > 0 ? smp[k - 1] : null, b = k < smp.length ? smp[k] : null;
      double? h;
      if (b != null && b.ts == ts) {
        h = b.h;
      } else if (a != null && b != null && b.ts - a.ts <= joinS) {
        h = _lerp(a.ts, a.h, b.ts, b.h, ts);
      } else if (a != null && ts - a.ts <= nearS && (b == null || ts - a.ts <= b.ts - ts)) {
        h = a.h;
      } else if (b != null && b.ts - ts <= nearS) {
        h = b.h;
      }
      if (h == null) continue;
      final me = r['me'] is Map ? r['me'] as Map : (r['me'] = <String, dynamic>{});
      me[key] = (((home ?? 0) + h) * 10).round() / 10;
      n++;
    }
    return AltInfo(n: n, mac: mac, home: home, levelled: homes.isNotEmpty, level: level);
  }

  /// Висота запису треку, м (над рівнем моря або від рівня дому — що порахував [attach]); null — немає.
  static double? of(Map<String, dynamic> r) {
    final me = r['me'];
    final v = me is Map ? (me['alt'] ?? me['up']) : null;
    return v is num ? v.toDouble() : null;
  }

  /// Набір і спуск, м, уздовж висот за часом: зміни, менші за [eps] м, — шум, їх не рахуємо.
  static (double, double) climb(Iterable<double> hs, {double eps = climbEps}) {
    double? ref;
    var up = 0.0, down = 0.0;
    for (final h in hs) {
      if (ref == null) {
        ref = h;
      } else if (h - ref >= eps) {
        up += h - ref;
        ref = h;
      } else if (ref - h >= eps) {
        down += ref - h;
        ref = h;
      }
    }
    return (up, down);
  }

  /// Висоти точок [from]..[to] треку (лише ті, де вона є), за часом.
  static List<double> span(List<Map<String, dynamic>> pts, int from, int to) => [
    for (var i = from; i <= to && i < pts.length; i++)
      if (of(pts[i]) != null) of(pts[i])!,
  ];

  /// Висота станції над рівнем моря з її налаштувань («Висота над рівнем моря»), якими їх востаннє бачив
  /// додаток; null — невідома.
  static Future<double?> homeAlt() async {
    if (fakeHome != null) return fakeHome;
    try {
      final raw = (await SharedPreferences.getInstance()).getString('cache_v1');
      if (raw == null) return null;
      final s = ((jsonDecode(raw) as Map)['settings'] as Map?)?['altitude_m'];
      return s == null ? null : double.tryParse('$s');
    } catch (_) {
      return null;
    }
  }

  /// Підміна висоти дому (демо й тести).
  static double? fakeHome;
}
