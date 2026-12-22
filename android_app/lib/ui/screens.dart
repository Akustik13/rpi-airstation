/// Людські назви екранів станції.
const _screenNames = {
  'air': 'Повітря', 'wx1': 'Метео 1', 'wx2': 'Метео 2', 'wx4': 'Метео 4', 'wx': 'Метео',
  'grid:air_grid': 'Повітря (сітка)', 'grid:wx4_grid': 'Метео (сітка)', 'grid:astro_grid': 'Астро',
  'amb_air': 'Повітря (простий)', 'amb_wx': 'Метеостанція (простий)', 'night': 'Нічний годинник',
};
String screenName(String id) => _screenNames[id] ?? id.replaceFirst('grid:', '');
