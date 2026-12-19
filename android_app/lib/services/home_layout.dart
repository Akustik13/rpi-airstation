import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Вигляд Головної: ті самі дані, але по-різному — оглядом, плитками, списком чи великими цифрами.
class HomeLayout {
  static const ids = ['overview', 'rooms', 'tiles', 'list', 'big'];
  static const names = {'overview': 'Огляд', 'rooms': 'Кімнати', 'tiles': 'Плитки', 'list': 'Список', 'big': 'Великі цифри'};
  static const hints = {
    'overview': 'Підсумок, доба стовпчиками, шкали зі стрілками і мітки. Найбільше інформації',
    'rooms': 'Дім по кімнатах: підсумок за найгіршою кімнатою, далі картка кожної — станція й мітки разом',
    'tiles': 'Простий контроль картками: показники, мітки й кнопки станції однаковими плитками',
    'list': 'Усе коротко, рядками з лінією тренду. Зручно, коли датчиків і міток багато',
    'big': 'Лише головне, дуже великим шрифтом. Видно здалеку, наприклад з планшета на стіні',
  };
  static const icons = {
    'overview': Icons.dashboard_outlined,
    'rooms': Icons.meeting_room_outlined,
    'tiles': Icons.grid_view_rounded,
    'list': Icons.view_list_rounded,
    'big': Icons.format_size_rounded,
  };

  static final layout = ValueNotifier<String>('overview');

  /// Плитки станції у вигляді «Плитки»: `m:<показник>` або `c:<кнопка>`. Мітки йдуть своїм розділом.
  static const defaultTiles = ['m:temperature', 'm:humidity', 'm:co2', 'm:pm2_5', 'c:display', 'c:frame', 'c:well'];
  static final tiles = ValueNotifier<List<String>>(List.of(defaultTiles));

  /// Кнопки, які можна поставити плиткою.
  static const controls = {
    'c:display': ('Екран станції', Icons.monitor),
    'c:bright': ('Яскравість', Icons.brightness_6),
    'c:screen': ('Що на екрані', Icons.view_carousel_outlined),
    'c:frame': ('Фоторамка', Icons.photo_outlined),
    'c:well': ('Самопочуття', Icons.favorite_outline),
  };

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final l = p.getString('home_layout');
    if (l != null && ids.contains(l)) layout.value = l;
    final t = p.getStringList('home_tiles');
    if (t != null) tiles.value = t;
  }

  static Future<void> setLayout(String id) async {
    if (!ids.contains(id)) return;
    layout.value = id;
    await (await SharedPreferences.getInstance()).setString('home_layout', id);
  }

  static Future<void> setTiles(List<String> l) async {
    tiles.value = List.of(l);
    await (await SharedPreferences.getInstance()).setStringList('home_tiles', tiles.value);
  }

  static Future<void> add(String id) => setTiles([...tiles.value.where((e) => e != id), id]);
  static Future<void> remove(String id) => setTiles([...tiles.value.where((e) => e != id)]);
  static Future<void> reset() => setTiles(defaultTiles);

  /// Плитку [id] кинули на [target]: уперед — стає після цілі, назад — перед нею.
  static Future<void> moveTo(String id, String target) async {
    final l = List.of(tiles.value);
    final from = l.indexOf(id), to = l.indexOf(target);
    if (from < 0 || to < 0 || from == to) return;
    l.removeAt(from);
    final t = l.indexOf(target);
    l.insert(from < to ? t + 1 : t, id);
    await setTiles(l);
  }
}
