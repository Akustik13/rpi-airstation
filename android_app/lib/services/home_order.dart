import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_mode.dart';

/// Картки Головної (вигляд «Огляд») під себе: у якому порядку і які сховати.
/// Налаштовується аркушем «Картки Головної»: кнопка внизу Головної, довге натискання на картку,
/// Налаштування → Додаток. Мітки вгорі чи ні — те саме, що перемикач «Мітки вище за станцію»
/// (AppMode.homeFirst): обидва завжди узгоджені.
class HomeOrder {
  static const _key = 'home_order', _offKey = 'home_off';

  /// Усі картки: мітки (без міток — «Надворі»), повітря, самопочуття, «поза нормою», остання доба, показники.
  static const all = ['tags', 'air', 'well', 'norm', 'day', 'tiles'];

  /// Як було спочатку: станція, а мітки внизу.
  static const _base = ['air', 'well', 'norm', 'day', 'tiles', 'tags'];

  /// Типовий порядок: мітки внизу, або першими, коли вибрано «Мітки вище за станцію».
  static List<String> get defaults =>
      AppMode.homeFirst.value == 'tags' ? ['tags', ..._base.where((e) => e != 'tags')] : _base;

  static final order = ValueNotifier<List<String>>(_base);
  static final hidden = ValueNotifier<Set<String>>(const {});

  /// Порядок збережено людиною (інакше — типовий).
  static bool _saved = false;
  static bool _hooked = false;

  /// Свій порядок або щось сховано.
  static bool get custom => !listEquals(order.value, defaults) || hidden.value.isNotEmpty;

  /// Без невідомих і повторів; нові картки (з'явились після збереження) — на своє типове місце.
  static List<String> _clean(List<String> l) {
    final out = <String>[];
    for (final e in l) {
      if (all.contains(e) && !out.contains(e)) out.add(e);
    }
    for (final (i, e) in _base.indexed) {
      if (!out.contains(e)) out.insert(i.clamp(0, out.length), e);
    }
    return out;
  }

  /// Перемикач «Мітки вище за станцію» пересуває мітки на початок чи в кінець.
  static void _follow() {
    if (!_saved) {
      if (!listEquals(order.value, defaults)) order.value = defaults;
      return;
    }
    final first = AppMode.homeFirst.value == 'tags';
    final l = List.of(order.value);
    if (first == (l.first == 'tags')) return;
    l.remove('tags');
    first ? l.insert(0, 'tags') : l.add('tags');
    order.value = l;
    _store();
  }

  static Future<void> _store() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (_saved) {
        await p.setStringList(_key, order.value);
      } else {
        await p.remove(_key);
      }
      await p.setStringList(_offKey, hidden.value.toList());
    } catch (_) {}
  }

  /// Після AppMode.load(): тоді вже відомо, чи мітки першими.
  static Future<void> load() async {
    if (!_hooked) {
      _hooked = true;
      AppMode.homeFirst.addListener(_follow);
    }
    try {
      final p = await SharedPreferences.getInstance();
      final off = p.getStringList(_offKey);
      if (off != null) hidden.value = off.where(all.contains).toSet();
      final l = p.getStringList(_key);
      if (l != null) {
        _saved = true;
        order.value = _clean(l);
      }
    } catch (_) {}
    _follow();
  }

  /// Новий порядок (з аркуша). Мітки першими — і перемикач «Мітки вище за станцію» теж.
  static Future<void> set(List<String> l) async {
    _saved = true;
    order.value = _clean(l);
    await _store();
    final first = order.value.first == 'tags' ? 'tags' : 'station';
    if (AppMode.homeFirst.value != first) await AppMode.setHomeFirst(first);
  }

  /// Показувати картку чи сховати.
  static Future<void> show(String id, bool on) async {
    final s = {...hidden.value};
    on ? s.remove(id) : s.add(id);
    hidden.value = s;
    await _store();
  }

  /// Як було: типовий порядок, усе видно.
  static Future<void> reset() async {
    _saved = false;
    hidden.value = const {};
    order.value = defaults;
    await _store();
  }
}
