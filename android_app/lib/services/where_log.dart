import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Один рядок журналу запису «Де я»: коли, хто і що сталося. Однакові події підряд стискаються в один рядок
/// («×12, до 14:20»): удома перевірка щодві хвилини годинами каже те саме.
class WhereLogLine {
  const WhereLogLine(this.ts, this.who, this.text, {this.n = 1, this.until = 0});

  /// Коли сталося (перший раз), с.
  final int ts;

  /// app — відкритий додаток; svc — фонова служба («Точно»); bg — фонова перевірка раз на ~15 хв.
  final String who;
  final String text;

  /// Скільки разів підряд і коли востаннє, с (0 — один раз).
  final int n, until;

  static const whoNames = {'app': 'додаток', 'svc': 'служба', 'bg': 'фон'};
  String get whoName => whoNames[who] ?? who;
  DateTime get time => DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  DateTime? get last => until > 0 ? DateTime.fromMillisecondsSinceEpoch(until * 1000) : null;

  String encode() => jsonEncode([ts, who, text, if (n > 1) ...[n, until]]);

  static WhereLogLine? decode(String s) {
    try {
      final j = jsonDecode(s) as List;
      return WhereLogLine(
        (j[0] as num).toInt(),
        '${j[1]}',
        '${j[2]}',
        n: j.length > 3 ? (j[3] as num).toInt() : 1,
        until: j.length > 4 ? (j[4] as num).toInt() : 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Журнал запису «Де я» на телефоні — останні [max] подій. Запис ведуть три місця: відкритий додаток, фонова
/// служба і фонова перевірка; кожне — окремий рушій Flutter, і без журналу не видно, що з них працювало, коли
/// додаток був закритий. Людина бачить його в «Де я» › «Журнал запису» і може скопіювати.
class WhereLog {
  static const key = 'where_log', max = 300;

  /// Дописати подію. Та сама подія від того самого місця підряд — лічильник у попередньому рядку.
  /// Кілька однакових одразу: [times] — скільки, [first] — коли перша, [now] — коли остання, с.
  static Future<void> add(String who, String text, {int? now, int times = 1, int? first}) async {
    try {
      final p = await SharedPreferences.getInstance();
      try {
        await p.reload(); // інший рушій міг дописати своє
      } catch (_) {}
      final l = p.getStringList(key) ?? [];
      final t = now ?? DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final line = text.replaceAll('\n', ' ').trim();
      final prev = l.isEmpty ? null : WhereLogLine.decode(l.last);
      if (prev != null && prev.who == who && prev.text == line) {
        l[l.length - 1] = WhereLogLine(prev.ts, who, line, n: prev.n + times, until: t).encode();
      } else {
        l.add(WhereLogLine(first ?? t, who, line, n: times, until: times > 1 ? t : 0).encode());
      }
      await p.setStringList(key, l.length > max ? l.sublist(l.length - max) : l);
    } catch (_) {}
  }

  /// Журнал, найновіше першим.
  static Future<List<WhereLogLine>> read() async {
    try {
      final p = await SharedPreferences.getInstance();
      try {
        await p.reload();
      } catch (_) {}
      return [for (final s in (p.getStringList(key) ?? const <String>[]).reversed) ?WhereLogLine.decode(s)];
    } catch (_) {
      return [];
    }
  }

  static Future<void> clear() async {
    try {
      await (await SharedPreferences.getInstance()).remove(key);
    } catch (_) {}
  }

  /// Текстом, щоб скопіювати й надіслати: «28.12 18:22 служба: запис (таймер): місце точне, міток 1 ×3 до 18:26».
  static String asText(List<WhereLogLine> lines) {
    String two(int v) => v.toString().padLeft(2, '0');
    String hm(DateTime t) => '${two(t.hour)}:${two(t.minute)}';
    return [
      for (final l in lines)
        '${two(l.time.day)}.${two(l.time.month)} ${hm(l.time)} ${l.whoName}: ${l.text}'
            '${l.n > 1 ? ' ×${l.n} до ${hm(l.last ?? l.time)}' : ''}',
    ].join('\n');
  }
}
