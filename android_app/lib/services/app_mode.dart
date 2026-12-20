import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'tag_store.dart';

/// Режим роботи додатка: що в нього є і що показувати.
/// Проєкт має кілька вузлів (станція, мітки, сервер, фоторамка) — у людини може бути лише частина.
/// «Авто» сам визначає: є станція → її меню; є мітки → розділ міток; лише мітки → додаток міток без станції.
class AppMode {
  /// auto | full | station | tags
  static final mode = ValueNotifier<String>('auto');

  /// Чи користується людина фоторамкою (вкладка «Фото» і розділ налаштувань рамки).
  static final frame = ValueNotifier<bool>(true);

  /// Що показувати першим на Головній, коли є і станція, і мітки: station | tags.
  static final homeFirst = ValueNotifier<String>('station');

  /// «Простий» вигляд: вкладки Повітря · Кімнати · Погода (+ Фото) · Ще, усе інше в «Ще».
  /// Новий додаток стартує простим, у кого вже були налаштування — лишається повний.
  static final simple = ValueNotifier<bool>(false);

  static const names = {
    'auto': 'Авто — визначити самому',
    'full': 'Станція і мітки',
    'station': 'Лише станція',
    'tags': 'Лише мітки (без станції)',
  };
  static const hints = {
    'auto': 'Показую те, що знайдено: станцію, мітки, фоторамку',
    'full': 'Усе разом: станція, її екран і фоторамка, мітки в кімнатах',
    'station': 'Без розділу міток',
    'tags': 'Телефон сам читає мітки по Bluetooth. Станція, фоторамка й сервер не потрібні',
  };

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    simple.value = p.getBool('app_simple') ?? p.getKeys().isEmpty;
    mode.value = p.getString('app_mode') ?? 'auto';
    frame.value = p.getBool('app_frame') ?? true;
    homeFirst.value = p.getString('home_first') ?? 'station';
  }

  static Future<void> setMode(String m) async {
    mode.value = m;
    await (await SharedPreferences.getInstance()).setString('app_mode', m);
  }

  static Future<void> setSimple(bool v) async {
    simple.value = v;
    await (await SharedPreferences.getInstance()).setBool('app_simple', v);
  }

  static Future<void> setFrame(bool v) async {
    frame.value = v;
    await (await SharedPreferences.getInstance()).setBool('app_frame', v);
  }

  static Future<void> setHomeFirst(String v) async {
    homeFirst.value = v;
    await (await SharedPreferences.getInstance()).setString('home_first', v);
  }

  static bool hasStation(Station st) => st.connected || st.offline;

  /// Станція прив'язала мітки (state.ext).
  static bool stationTags(Station st) => st.state?['ext'] is List && (st.state!['ext'] as List).isNotEmpty;

  /// Працюємо лише з мітками: так вибрано, або «Авто», станції немає, а мітки додано.
  static bool tagsOnly(Station st) =>
      mode.value == 'tags' || (mode.value == 'auto' && !hasStation(st) && TagStore.tags.value.isNotEmpty);

  /// Показувати розділ міток.
  static bool showTags(Station st) =>
      mode.value != 'station' && (mode.value != 'auto' || TagStore.tags.value.isNotEmpty || stationTags(st));

  /// Станція вміє фоторамку (має налаштування photo_*). Поки налаштувань немає — вважаємо, що вміє.
  static bool frameCapable(Station st) => st.settings.isEmpty || st.settings.keys.any((k) => k.startsWith('photo_'));

  /// Показувати фоторамку (вкладка «Фото», налаштування рамки).
  static bool showFrame(Station st) => !tagsOnly(st) && hasStation(st) && frame.value && frameCapable(st);

  /// Короткий опис того, що зараз показано (для налаштувань).
  static String summary(Station st) {
    if (tagsOnly(st)) return 'Лише мітки: телефон сам читає мітки поруч';
    return [if (hasStation(st)) 'станція', if (showTags(st)) 'мітки', if (showFrame(st)) 'фоторамка'].join(' · ');
  }
}
