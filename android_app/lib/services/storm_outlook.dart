/// Магнітне збурення, що попереду: з 3-годинного прогнозу Kp (а без нього — з максимуму дня).
/// Одне джерело для «Поради дня», картки бурі й віджета, щоб вони не суперечили одне одному:
/// максимум дня міг бути зранку, а «Kp зараз» нічого не каже про вечір.
class StormAhead {
  const StormAhead({required this.date, required this.max, this.from, this.to, this.info = const {}});

  /// Початок і кінець за часом телефона; null — відома лише дата.
  final DateTime? from, to;
  final DateTime date;
  final double max;

  /// {level, label, expect, advice} від станції, якщо рівень той самий.
  final Map<String, dynamic> info;

  String get level => levelOf(max);
  bool get isStorm => level.startsWith('G');

  static String levelOf(double k) =>
      k < 5 ? 'unsettled' : (k < 6 ? 'G1' : (k < 7 ? 'G2' : (k < 8 ? 'G3' : 'G4')));

  /// «можливе легке збурення», «можлива слабка буря G1».
  String get what => switch (level) {
    'unsettled' => 'можливе легке збурення',
    'G1' => 'можлива слабка буря G1',
    'G2' => 'можлива помірна буря G2',
    'G3' => 'можлива сильна буря G3',
    _ => 'можлива дуже сильна буря G4+',
  };

  String get expect {
    // «Магнітне поле неспокійне.» — це про «зараз», а мова про прогноз
    final e = '${info['expect'] ?? ''}'.replaceFirst('Магнітне поле неспокійне. ', '');
    if (e.isNotEmpty || isStorm) return e;
    return 'Метеочутливі люди можуть відчути легку втому чи головний біль.';
  }

  String get advice {
    final e = '${info['advice'] ?? ''}';
    if (e.isNotEmpty || isStorm) return e;
    return 'Висипайтесь, пийте воду, не перевантажуйтесь.';
  }

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// «19:00–01:00» або порожньо.
  String get hours => from == null || to == null ? '' : '${_two(from!.hour)}:00–${_two(to!.hour)}:00';

  /// «сьогодні ввечері», «цієї ночі», «завтра вранці», «23.12 вдень».
  String when(DateTime now) {
    final f = from;
    if (f != null && !f.isAfter(now)) return 'найближчі години';
    final d = f ?? date;
    final n = DateTime.utc(d.year, d.month, d.day).difference(DateTime.utc(now.year, now.month, now.day)).inDays;
    final day = n <= 0 ? 'сьогодні' : (n == 1 ? 'завтра' : '${_two(d.day)}.${_two(d.month)}');
    if (f == null) return day;
    if (f.hour < 5) return n <= 0 || (n == 1 && now.hour >= 12) ? 'цієї ночі' : '$day вночі';
    if (f.hour >= 23) return n <= 0 ? 'цієї ночі' : '$day вночі';
    return '$day ${f.hour < 11 ? 'вранці' : (f.hour < 17 ? 'вдень' : 'ввечері')}';
  }

  /// Періоди з Kp ≥ 4, що ще не минули, за часом. [days] — kp.days з op astro.
  static List<StormAhead> list(Object? days, {DateTime? at}) {
    final now = at ?? DateTime.now();
    final infos = <String, Map<String, dynamic>>{};
    final slots = <(DateTime, double)>[];
    final out = <StormAhead>[];
    final all = [for (final d in (days as List?) ?? const []) if (d is Map) d];
    for (final d in all) {
      if (d['storm'] is Map) infos['${d['storm']['level']}'] = (d['storm'] as Map).cast<String, dynamic>();
    }
    for (final d in all) {
      final sl = [
        for (final s in (d['slots'] as List?) ?? const [])
          if (s is Map && s['ts'] is num && s['kp'] is num)
            (DateTime.fromMillisecondsSinceEpoch(((s['ts'] as num) * 1000).round()), (s['kp'] as num).toDouble()),
      ];
      if (sl.isNotEmpty) {
        slots.addAll(sl);
        continue;
      }
      // стара станція: лише максимум дня
      final date = DateTime.tryParse('${d['date']}');
      if (date == null || date.isBefore(DateTime(now.year, now.month, now.day))) continue;
      final storm = (d['storm'] as Map?)?.cast<String, dynamic>();
      final max =
          (d['max'] as num?)?.toDouble() ??
          switch ('${storm?['level']}') {
            'unsettled' => 4.0,
            'G1' => 5.0,
            'G2' => 6.0,
            'G3' => 7.0,
            'G4' => 8.0,
            _ => 0.0,
          };
      if (max >= 4) out.add(StormAhead(date: date, max: max, info: storm ?? const {}));
    }
    slots.sort((a, b) => a.$1.compareTo(b.$1));
    const step = Duration(hours: 3);
    DateTime? from, to;
    var max = 0.0;
    void flush() {
      if (from != null) {
        out.add(StormAhead(date: from!, from: from, to: to, max: max, info: infos[levelOf(max)] ?? const {}));
      }
      from = null;
      max = 0;
    }

    for (final (t, k) in slots) {
      if (k < 4 || !t.add(step).isAfter(now)) continue;
      if (from != null && t.isAfter(to!)) flush();
      from ??= t;
      to = t.add(step);
      if (k > max) max = k;
    }
    flush();
    return out..sort((a, b) => (a.from ?? a.date).compareTo(b.from ?? b.date));
  }

  /// Найближчий період і, якщо далі буде сильніше, — найсильніший з наступних.
  static (StormAhead?, StormAhead?) nearest(Object? days, {DateTime? at}) {
    final l = list(days, at: at);
    if (l.isEmpty) return (null, null);
    StormAhead? worse;
    for (final s in l.skip(1)) {
      if (s.isStorm && s.level != l.first.level && s.max > (worse?.max ?? l.first.max)) worse = s;
    }
    return (l.first, worse);
  }
}
