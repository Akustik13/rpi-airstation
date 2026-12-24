import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Головна «Дім»: які картки показувати і в якому порядку. Налаштовується тим самим аркушем
/// «Картки Головної» (кнопка «Переставити картки» внизу Головної).
class HouseOrder {
  static const _key = 'house_order', _offKey = 'house_off';

  /// «Зі мною» (лише коли людина не вдома з брелоком), підсумок із попередженнями, надворі, кімнати,
  /// самопочуття, пристрої.
  static const all = ['me', 'sum', 'out', 'rooms', 'well', 'dev'];

  static final order = ValueNotifier<List<String>>(all);
  static final hidden = ValueNotifier<Set<String>>(const {});

  /// Свій порядок або щось сховано.
  static bool get custom => !listEquals(order.value, all) || hidden.value.isNotEmpty;

  /// Без невідомих і повторів; нові картки — на своє типове місце.
  static List<String> _clean(List<String> l) {
    final out = <String>[];
    for (final e in l) {
      if (all.contains(e) && !out.contains(e)) out.add(e);
    }
    for (final (i, e) in all.indexed) {
      if (!out.contains(e)) out.insert(i.clamp(0, out.length), e);
    }
    return out;
  }

  static Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      final l = p.getStringList(_key);
      if (l != null) order.value = _clean(l);
      final off = p.getStringList(_offKey);
      if (off != null) hidden.value = off.where(all.contains).toSet();
    } catch (_) {}
  }

  static Future<void> _store() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setStringList(_key, order.value);
      await p.setStringList(_offKey, hidden.value.toList());
    } catch (_) {}
  }

  static Future<void> set(List<String> l) async {
    order.value = _clean(l);
    await _store();
  }

  static Future<void> show(String id, bool on) async {
    final s = {...hidden.value};
    on ? s.remove(id) : s.add(id);
    hidden.value = s;
    await _store();
  }

  static Future<void> reset() async {
    order.value = all;
    hidden.value = const {};
    await _store();
  }
}

/// Кімнати на Головній «Дім»: коротко (типово — лише головне) чи детально (як картки міток:
/// мін / макс, сигнал, хто чує), і чи показувати підказку, що означають значки.
class HouseView {
  static final full = ValueNotifier<bool>(false);
  static final hintOff = ValueNotifier<bool>(false);

  static Future<void> load() async {
    // демо: &full=1 — одразу «Детально»
    final q = Uri.base.queryParameters['full'];
    try {
      final p = await SharedPreferences.getInstance();
      full.value = q != null ? q == '1' : (p.getBool('house_full') ?? false);
      hintOff.value = p.getBool('house_hint_off') ?? false;
    } catch (_) {}
  }

  static Future<void> setFull(bool v) async {
    full.value = v;
    try {
      await (await SharedPreferences.getInstance()).setBool('house_full', v);
    } catch (_) {}
  }

  static Future<void> hideHint() async {
    hintOff.value = true;
    try {
      await (await SharedPreferences.getInstance()).setBool('house_hint_off', true);
    } catch (_) {}
  }
}
