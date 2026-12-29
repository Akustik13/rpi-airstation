import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Одне показане сповіщення: повний текст зберігаємо, щоб по тапу його можна було прочитати цілком.
class NotifEntry {
  const NotifEntry({
    required this.key,
    required this.at,
    required this.title,
    required this.body,
    this.channel = '',
    this.target = '',
  });

  /// Унікальний ключ (мікросекунди часу показу).
  final String key;
  final DateTime at;
  final String title, body;

  /// Канал сповіщення (diary, station, people, photo_send, air_alerts…) — для значка й підпису.
  final String channel;

  /// Куди веде кнопка «Відкрити…» (старий payload: 'diary', 'airstation://people'…), '' — нікуди.
  final String target;

  Map<String, dynamic> toJson() => {
    'k': key,
    't': at.millisecondsSinceEpoch,
    'ti': title,
    'b': body,
    if (channel.isNotEmpty) 'c': channel,
    if (target.isNotEmpty) 'g': target,
  };

  static NotifEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final t = j['t'];
    if (t is! num) return null;
    return NotifEntry(
      key: '${j['k'] ?? t}',
      at: DateTime.fromMillisecondsSinceEpoch(t.toInt()),
      title: '${j['ti'] ?? ''}',
      body: '${j['b'] ?? ''}',
      channel: '${j['c'] ?? ''}',
      target: '${j['g'] ?? ''}',
    );
  }
}

/// Журнал сповіщень («Повідомлення»): останні [keep] штук у SharedPreferences.
///
/// Пишуть і фонові задачі (workmanager — окремий isolate), тому перед читанням робимо reload().
/// Тап по сповіщенню несе payload `msg:<key>|<target>` — за ключем знаходимо повний текст.
class NotifLog {
  static const prefKey = 'notif_log';
  static const keep = 60;
  static const _pfx = 'msg:';

  /// Для демо (?demo=1&page=msgs) — список замість prefs.
  static List<NotifEntry>? fake;

  /// Скільки нових з часу, як людина востаннє відкривала «Сповіщення» (крапка на дзвіночку в шапці).
  static final unread = ValueNotifier<int>(0);
  static const seenKey = 'notif_seen';

  /// Перерахувати нові (на старті й коли повертаємось у додаток: фонові задачі теж пишуть у журнал).
  static Future<void> refreshUnread() async {
    try {
      var seen = 0;
      if (fake == null) {
        final p = await SharedPreferences.getInstance();
        final s = p.getInt(seenKey);
        if (s == null) {
          // перший запуск з дзвіночком: усе, що прийшло раніше, вважаємо прочитаним
          await p.setInt(seenKey, DateTime.now().millisecondsSinceEpoch);
          unread.value = 0;
          return;
        }
        seen = s;
        _read = {...?p.getStringList(readKey)};
      }
      unread.value = (await all()).where((e) => e.at.millisecondsSinceEpoch > seen && !_read.contains(e.key)).length;
    } catch (_) {}
  }

  /// Відкрили з шторки саме це сповіщення: воно вже не нове, решта — ще так.
  static const readKey = 'notif_read';
  static Set<String> _read = {};
  static Future<void> markRead(String key) async {
    try {
      if (fake != null) {
        _read = {..._read, key};
      } else {
        final p = await SharedPreferences.getInstance();
        final l = p.getStringList(readKey) ?? const <String>[];
        await p.setStringList(readKey, [key, ...l.where((k) => k != key).take(keep - 1)]);
      }
    } catch (_) {}
    await refreshUnread();
  }

  /// Людина подивилась — крапка зникає.
  static Future<void> markSeen() async {
    unread.value = 0;
    if (fake != null) return;
    try {
      await (await SharedPreferences.getInstance()).setInt(seenKey, DateTime.now().millisecondsSinceEpoch);
    } catch (_) {}
  }

  static Future<NotifEntry> add(String title, String body, {String channel = '', String target = '', DateTime? at}) async {
    final t = at ?? DateTime.now();
    final e = NotifEntry(
      key: '${t.microsecondsSinceEpoch}',
      at: t,
      title: title,
      body: body,
      channel: channel,
      target: target,
    );
    unread.value++;
    if (fake != null) {
      fake!.insert(0, e);
      return e;
    }
    try {
      final p = await SharedPreferences.getInstance();
      await p.reload();
      final raw = p.getStringList(prefKey) ?? const <String>[];
      await p.setStringList(prefKey, [jsonEncode(e.toJson()), ...raw.take(keep - 1)]);
    } catch (_) {}
    return e;
  }

  /// Усі збережені, найновіші першими.
  static Future<List<NotifEntry>> all() async {
    if (fake != null) return List.of(fake!);
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final out = <NotifEntry>[];
    for (final s in p.getStringList(prefKey) ?? const <String>[]) {
      try {
        final e = NotifEntry.fromJson(jsonDecode(s));
        if (e != null) out.add(e);
      } catch (_) {}
    }
    return out;
  }

  static Future<void> clear() async {
    unread.value = 0;
    if (fake != null) {
      fake!.clear();
      return;
    }
    final p = await SharedPreferences.getInstance();
    await p.remove(prefKey);
  }

  /// payload для сповіщення: ключ запису + куди вести далі.
  static String payloadFor(NotifEntry e) => '$_pfx${e.key}|${e.target}';

  /// Розбирає payload тапу: (ключ, target) або null, якщо це не наш формат (старі сповіщення).
  static (String, String)? parse(String? payload) {
    if (payload == null || !payload.startsWith(_pfx)) return null;
    final s = payload.substring(_pfx.length);
    final i = s.indexOf('|');
    return i < 0 ? (s, '') : (s.substring(0, i), s.substring(i + 1));
  }
}
