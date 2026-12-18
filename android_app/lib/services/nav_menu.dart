import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Нижнє меню Головної під себе: які вкладки і в якому порядку. Налаштовується довгим натисканням на меню
/// (або пунктом «Нижнє меню» в боковій панелі). Головна є завжди; решта, що не внизу, — у боковій панелі.
class NavMenu {
  static const _key = 'nav_tabs';

  /// Усе, що може стояти внизу.
  static const all = ['home', 'photo', 'astro', 'well', 'tags', 'charts', 'control'];

  /// Як було спочатку.
  static const defaults = ['home', 'photo', 'astro', 'well'];

  /// Більше п'яти вкладок унизу не вміщаються по-людськи.
  static const maxTabs = 5;

  static final ids = ValueNotifier<List<String>>(defaults);

  /// Свій порядок (не типовий).
  static bool get custom => !listEquals(ids.value, defaults);

  static List<String> _clean(List<String> l) {
    final out = <String>[];
    for (final e in l) {
      if (all.contains(e) && !out.contains(e)) out.add(e);
    }
    if (!out.contains('home')) out.insert(0, 'home');
    return out.length > maxTabs ? out.sublist(0, maxTabs) : out;
  }

  static Future<void> load() async {
    try {
      final l = (await SharedPreferences.getInstance()).getStringList(_key);
      if (l != null) ids.value = _clean(l);
    } catch (_) {}
  }

  static Future<void> set(List<String> l) async {
    ids.value = _clean(l);
    try {
      await (await SharedPreferences.getInstance()).setStringList(_key, ids.value);
    } catch (_) {}
  }

  static Future<void> reset() => set(defaults);
}
