import 'dart:math';

import 'where_alt.dart';
import 'whereabouts.dart' show WhereDecision, Whereabouts, distM;

/// Частина треку: зупинка (телефон був на місці) або дорога між зупинками.
class TrackPart {
  const TrackPart({
    required this.stop,
    required this.from,
    required this.to,
    required this.start,
    required this.end,
    this.lat = 0,
    this.lon = 0,
    this.meters = 0,
    this.rough = false,
    this.src = '',
    this.title = '',
  });

  final bool stop;

  /// Індекси точок у [TrackView.pts], включно. Дорога починається останньою точкою попередньої зупинки й
  /// кінчається першою точкою наступної — щоб лінія на карті не рвалась.
  final int from, to;
  final DateTime start, end;

  /// Зупинка: її центр.
  final double lat, lon;

  /// Дорога: довжина, м — від центру зупинки до центру зупинки. [rough] — усередині була перерва без
  /// перевірок: там шлях невідомий, пораховано навпростець.
  final double meters;
  final bool rough;

  /// Зупинка: де це було — найчастіше рішення (bed | station | room | keyfob | away | home) і назва: усі
  /// помітні рішення за цей час, від найчастішого («Спальня · Біля станції»).
  final String src, title;

  Duration get span => end.difference(start);
}

/// Трек, розкладений на зупинки й дороги: карта малює зупинку одним значком з тривалістю, а дорогу — лінією.
/// Без цього доба в режимі «Точно» — це сотні точок одна на одній удома і кілька десятків у дорозі.
class TrackView {
  TrackView._(this.pts, this.parts, this.gap, this.stopOf, this.meters);

  /// Точки з місцем за часом (записи треку сервера: ts, lat, lon, acc, src, air, wx…).
  final List<Map<String, dynamic>> pts;

  /// Зупинки й дороги за часом.
  final List<TrackPart> parts;

  /// gap[i] — між точками i та i+1 понад [gapMin] хв без перевірок: шлях між ними невідомий, лінія пунктиром.
  final List<bool> gap;

  /// Для кожної точки — номер її зупинки в [parts]; -1 — точка в дорозі.
  final List<int> stopOf;

  /// Скільки пройдено й проїхано, м; [rough] — десь шлях невідомий (перерва), там пораховано навпростець.
  final double meters;
  bool get rough => parts.any((p) => p.rough);

  Iterable<TrackPart> get stops => parts.where((p) => p.stop);
  Iterable<TrackPart> get moves => parts.where((p) => !p.stop);

  /// Зупинка — у радіусі [stopR] м щонайменше [stopMin] хв; перерва — понад [gapMin] хв між точками.
  static const stopR = 80.0, stopMin = 5, gapMin = 20;

  static int tsOf(Map<String, dynamic> r) => (r['ts'] as num).toInt();
  static (double, double) at(Map<String, dynamic> r) => ((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble());
  static DateTime timeOf(Map<String, dynamic> r) => DateTime.fromMillisecondsSinceEpoch(tsOf(r) * 1000);
  static double _acc(Map<String, dynamic> r) => r['acc'] is num ? (r['acc'] as num).toDouble() : 30;

  /// [rows] — трек сервера; точки без місця пропускаються.
  static TrackView of(List<Map<String, dynamic>> rows) {
    final pts = [
      for (final r in rows)
        if (r['ts'] is num && r['lat'] is num && r['lon'] is num) r,
    ]..sort((a, b) => tsOf(a).compareTo(tsOf(b)));
    final n = pts.length;
    final gap = [for (var i = 0; i + 1 < n; i++) tsOf(pts[i + 1]) - tsOf(pts[i]) > gapMin * 60];

    // зупинки: точки підряд, що тримаються біля свого центру
    final found = <(int, int, double, double)>[];
    final centre = List<(double, double)?>.filled(n, null);
    var i = 0;
    while (i < n) {
      final s = _stopAt(pts, i);
      if (s == null) {
        i++;
        continue;
      }
      found.add((i, s.$1, s.$2, s.$3));
      for (var k = i; k <= s.$1; k++) {
        centre[k] = (s.$2, s.$3);
      }
      i = s.$1 + 1;
    }

    // дорога міряється так, як малюється: від центру зупинки, а не від її крайньої точки
    (double, double) pos(int k) => centre[k] ?? at(pts[k]);
    TrackPart move(int a, int b) {
      var m = 0.0, rough = false;
      for (var k = a; k < b; k++) {
        m += distM(pos(k), pos(k + 1));
        rough = rough || gap[k];
      }
      return TrackPart(stop: false, from: a, to: b, start: timeOf(pts[a]), end: timeOf(pts[b]), meters: m, rough: rough);
    }

    final parts = <TrackPart>[];
    final stopOf = List.filled(n, -1);
    var done = 0; // остання точка, якою закінчилась попередня частина
    for (final (a, b, lat, lon) in found) {
      if (a > done || (parts.isNotEmpty && a >= done)) parts.add(move(done, a));
      // де це було: рішення перевірок зупинки, від найчастішого (вдома за ніч і ранок — «Спальня · Біля станції»)
      final votes = <String, int>{};
      final rep = <String, Map<String, dynamic>>{};
      for (var k = a; k <= b; k++) {
        final key = '${pts[k]['src'] ?? 'home'}|${pts[k]['name'] ?? ''}';
        votes[key] = (votes[key] ?? 0) + 1;
        rep[key] = pts[k];
      }
      final order = votes.keys.toList()..sort((x, y) => votes[y]!.compareTo(votes[x]!));
      final d = WhereDecision.fromJson(rep[order.first]!);
      // «Не вдома · 7.9 км» для зупинки — просто «Не вдома»: відстань у неї не одна
      String name(String key) {
        final x = WhereDecision.fromJson(rep[key]!);
        return x.src == 'away' ? (WhereDecision.titles['away'] ?? '') : x.title;
      }

      final names = <String>[];
      for (final key in order) {
        // рідкісне (менш як десята частина перевірок) у назву не йде
        if (names.length < 3 && votes[key]! * 10 >= b - a + 1 && !names.contains(name(key))) names.add(name(key));
      }
      for (var k = a; k <= b; k++) {
        stopOf[k] = parts.length;
      }
      parts.add(TrackPart(
        stop: true,
        from: a,
        to: b,
        start: timeOf(pts[a]),
        end: timeOf(pts[b]),
        lat: lat,
        lon: lon,
        src: d.src,
        title: names.join(' · '),
      ));
      done = b;
    }
    if (n > 0 && done < n - 1) parts.add(move(done, n - 1));
    final meters = parts.fold(0.0, (m, p) => m + p.meters);
    return TrackView._(pts, parts, gap, stopOf, meters);
  }

  /// Зупинка, що починається точкою [i]: (остання її точка, центр); null — тут не зупинка.
  ///
  /// Місце в приміщенні «стрибає», тож одна-дві точки вбік зупинку не рвуть, а груба точка рахується в межах
  /// своєї похибки. Але таких точок має бути небагато, і перша мусить лежати біля центру: інакше груба точка
  /// «зшиває» в зупинку кінець дороги.
  static (int, double, double)? _stopAt(List<Map<String, dynamic>> pts, int i) {
    var gLat = 0.0, gLon = 0.0, g = 0; // точні точки (до 100 м) — центр рахуємо за ними
    var aLat = 0.0, aLon = 0.0, a = 0; // усі точки зупинки — якщо точних немає
    void take(int k) {
      final p = at(pts[k]);
      aLat += p.$1;
      aLon += p.$2;
      a++;
      if (_acc(pts[k]) <= 100) {
        gLat += p.$1;
        gLon += p.$2;
        g++;
      }
    }

    (double, double) centre() => g > 0 ? (gLat / g, gLon / g) : (aLat / a, aLon / a);
    bool near(int k) => distM(centre(), at(pts[k])) <= stopR + min(_acc(pts[k]), 250);
    take(i);
    var last = i, miss = 0;
    for (var j = i + 1; j < pts.length; j++) {
      if (near(j)) {
        take(j);
        last = j;
        miss = 0;
      } else if (++miss > 2) {
        break;
      }
    }
    if (last == i || tsOf(pts[last]) - tsOf(pts[i]) < stopMin * 60) return null;
    if (a * 10 < (last - i + 1) * 7 || !near(i)) return null;
    final c = centre();
    return (last, c.$1, c.$2);
  }

  /// Точка, найближча за часом до [ts] (с); -1 — точок немає.
  int nearest(int ts) {
    if (pts.isEmpty) return -1;
    var lo = 0, hi = pts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (tsOf(pts[mid]) < ts) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo > 0 && ts - tsOf(pts[lo - 1]) <= tsOf(pts[lo]) - ts ? lo - 1 : lo;
  }

  /// Частина треку, до якої належить точка [i] (зупинка, а для точки в дорозі — її дорога); -1 — немає.
  int partOf(int i) {
    if (i < 0 || i >= pts.length) return -1;
    if (stopOf[i] >= 0) return stopOf[i];
    for (var k = 0; k < parts.length; k++) {
      if (!parts[k].stop && i >= parts[k].from && i <= parts[k].to) return k;
    }
    return -1;
  }
}

/// «850 м», «5,2 км», «48 км».
String trackDist(double m) => m < 950
    ? '${(m / 10).round() * 10} м'
    : (m < 20000 ? '${(m / 1000).toStringAsFixed(1).replaceAll('.', ',')} км' : '${(m / 1000).round()} км');

/// Який проміжок показує карта: [days] діб, остання з них — [day] (північ за годинником телефона).
class TrackSpan {
  TrackSpan(DateTime day, {this.days = 1}) : day = DateTime(day.year, day.month, day.day);
  final DateTime day;
  final int days;

  DateTime get from => DateTime(day.year, day.month, day.day - (days - 1));
  DateTime get to => DateTime(day.year, day.month, day.day + 1);

  /// На [n] проміжків назад (−) чи вперед (+), але не далі за сьогодні.
  TrackSpan shift(int n, DateTime now) {
    final d = DateTime(day.year, day.month, day.day + n * days);
    final t = DateTime(now.year, now.month, now.day);
    return TrackSpan(d.isAfter(t) ? t : d, days: days);
  }

  static bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
  bool endsToday(DateTime now) => sameDay(day, now);

  /// Скільки діб тому був [day] (0 — сьогодні).
  int ago(DateTime now) => (DateTime(now.year, now.month, now.day).difference(day).inHours / 24).round();

  static const wd = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'];
  static const _mon = ['січня', 'лютого', 'березня', 'квітня', 'травня', 'червня', 'липня', 'серпня', 'вересня',
    'жовтня', 'листопада', 'грудня'];
  static const monShort = ['січ', 'лют', 'бер', 'кві', 'тра', 'чер', 'лип', 'сер', 'вер', 'жов', 'лис', 'гру'];
  static const periodNames = {1: 'День', 3: '3 дні', 7: 'Тиждень', 30: 'Місяць'};

  static String dayName(DateTime d) => '${wd[d.weekday - 1]}, ${d.day} ${_mon[d.month - 1]}';

  /// «Сьогодні», «Вчора», «Пт, 26 грудня»; для кількох діб — «22 – 28 грудня», «29 лис – 5 гру».
  String title(DateTime now) {
    if (days == 1) {
      return switch (ago(now)) { 0 => 'Сьогодні', 1 => 'Вчора', _ => dayName(day) };
    }
    final a = from;
    return a.month == day.month
        ? '${a.day} – ${day.day} ${_mon[day.month - 1]}'
        : '${a.day} ${monShort[a.month - 1]} – ${day.day} ${monShort[day.month - 1]}';
  }

  /// Другий рядок для одного дня: «Пн, 28 грудня» під «Сьогодні», «3 дні тому» під датою.
  String subtitle(DateTime now) {
    if (days > 1) return '';
    final n = ago(now);
    if (n < 2) return dayName(day);
    final d10 = n % 10, d100 = n % 100;
    final w = d10 == 1 && d100 != 11 ? 'день' : (d10 >= 2 && d10 <= 4 && (d100 < 12 || d100 > 14) ? 'дні' : 'днів');
    return '$n $w тому';
  }

  @override
  bool operator ==(Object other) => other is TrackSpan && other.day == day && other.days == days;

  @override
  int get hashCode => Object.hash(day, days);
}

/// Трек за проміжок із сервера, з запасом у пам'яті: сусідні дні гортаються без нового запиту.
///
/// Сервер рахує лише «N годин назад від зараз» і лишає не більше `max` точок, проріджуючи рівномірно. Тому
/// просимо від початку проміжку до «зараз» і зайве відкидаємо тут. Якщо сервер нічого не прорідив, та сама
/// відповідь годиться й пізнішим дням. Сервер, що розуміє `from`/`to`, поверне саме проміжок — тоді в запасі лише він.
class TrackLoader {
  ({DateTime at, DateTime from, DateTime to, bool toNow, List<Map<String, dynamic>> rows})? _kept;

  /// Сервер віддає трек не далі ніж за 31 добу; карта показує 30 повних днів і сьогодні.
  static const backDays = 30;

  /// Запас вважається свіжим стільки хвилин (сьогоднішній трек росте).
  static const freshMin = 3;

  /// Скільки точок просити: день-три — усі, що сервер дає за раз; тиждень і місяць — огляд, йому досить менше.
  static int maxFor(int days) => days <= 3 ? 5000 : 3000;

  /// Записи за [span] (з місцем і без). [force] — питати сервер наново.
  Future<List<Map<String, dynamic>>> rows(TrackSpan span, {bool force = false, DateTime? now}) async {
    final t = now ?? DateTime.now();
    final until = span.to.isAfter(t) ? t : span.to;
    var k = _kept;
    if (force ||
        k == null ||
        t.difference(k.at).inMinutes >= freshMin ||
        k.from.isAfter(span.from) ||
        !(k.toNow || !k.to.isBefore(until))) {
      final hours = (t.difference(span.from).inMinutes ~/ 60 + 2).clamp(1, 744);
      final most = maxFor(span.days);
      final r = await Whereabouts.track(hours: hours, wx: true, max: most, from: span.from, to: span.to);
      final a = _s(span.from);
      // рівно стільки, скільки просили, — сервер прорідив: іншим дням ця відповідь не годиться
      final whole = r.length < most;
      final wide = whole && r.any((x) => x['ts'] is num && (x['ts'] as num) < a - 60);
      k = (at: t, from: span.from, to: until, toNow: wide || span.to.isAfter(t), rows: r);
      if (whole) _kept = k;
    }
    final a = _s(span.from), b = _s(span.to);
    return [
      for (final x in k.rows)
        if (x['ts'] is num && (x['ts'] as num) >= a && (x['ts'] as num) < b) x,
    ];
  }

  static int _s(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

  ({TrackSpan span, DateTime at, List<(int, double)> pts})? _press;

  /// Висота за тиском для записів [rows] проміжку [span]: дописується в самі записи ([TrackAlt.attach]).
  /// Потрібен тиск станції за той самий час — його питаємо в сервера, і лише коли брелок у треку тиск міряв.
  Future<AltInfo> altitude(List<Map<String, dynamic>> rows, TrackSpan span, {bool force = false, DateTime? now}) async {
    if (TrackAlt.fob(rows) == null) return const AltInfo();
    final t = now ?? DateTime.now();
    var k = _press;
    if (force || k == null || k.span != span || (span.to.isAfter(t) && t.difference(k.at).inMinutes >= freshMin)) {
      final from = span.from.subtract(const Duration(minutes: 20));
      final to = (span.to.isAfter(t) ? t : span.to).add(const Duration(minutes: 10));
      // відрізок близько 3 хв (за місяць — до 22 хв): тиск міняється повільно, між відрізками рахуємо лінійно
      final points = (to.difference(from).inMinutes ~/ 3).clamp(60, 2000);
      k = (span: span, at: t, pts: await Whereabouts.history('pressure', from, to, points: points));
      _press = k;
    }
    final saved = await AltLevel.load();
    final info = TrackAlt.attach(
      rows,
      station: k.pts,
      home: await TrackAlt.homeAlt(),
      saved: saved,
      place: await Whereabouts.home(),
    );
    // рівень дому запам'ятовуємо найсвіжіший: старий день на карті новішого не затирає
    final lv = info.level;
    if (lv != null && (saved == null || saved.mac != lv.mac || lv.ts >= saved.ts)) await lv.save();
    return info;
  }
}
