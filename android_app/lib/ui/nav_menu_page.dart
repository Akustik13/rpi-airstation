import 'package:material_ui/material_ui.dart';

import '../services/app_mode.dart';
import '../services/nav_menu.dart';
import '../station.dart';
import 'common.dart';

/// Значок, назва і що це — для кожної можливої вкладки внизу.
const navItems = <String, (IconData, String, String)>{
  'home': (Icons.home_outlined, 'Головна', 'датчики станції й мітки'),
  'photo': (Icons.photo_library_outlined, 'Фото', 'фоторамка: фото й альбоми'),
  'astro': (Icons.nightlight_outlined, 'Астро', 'небо, Місяць, магнітні бурі'),
  'well': (Icons.favorite_outline, 'Самопочуття', 'щоденник самопочуття'),
  'tags': (Icons.sensors, 'Мітки', 'усі мітки по кімнатах і пошук нових'),
  'charts': (Icons.show_chart, 'Графіки', 'історія даних станції'),
  'control': (Icons.settings_remote_outlined, 'Пульт', 'увімкнути екран станції, яскравість, перемкнути екран'),
};

/// Чи може вкладка бути зараз (фото — коли є фоторамка, мітки — коли вони є, графіки й керування — зі станцією).
bool navAvailable(String id, Station st) => switch (id) {
  'photo' => AppMode.showFrame(st),
  'tags' => AppMode.showTags(st),
  'charts' || 'control' => AppMode.hasStation(st) && !AppMode.tagsOnly(st),
  _ => true,
};

/// Чому вкладки зараз не видно.
String _whyHidden(String id) => switch (id) {
  'photo' => 'зараз не видно: фоторамку вимкнено або станція її не вміє',
  'tags' => 'зараз не видно: міток ще немає',
  _ => 'зараз не видно: станція не на зв\'язку',
};

/// Налаштувати нижнє меню: перетягнути — інший порядок, «−» — прибрати (буде в боковій панелі), «+» — додати.
Future<void> showNavMenuEditor(BuildContext context, Station st) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (sheet) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.88),
    child: _NavEditor(station: st),
  ),
);

class _NavEditor extends StatefulWidget {
  const _NavEditor({required this.station});
  final Station station;
  @override
  State<_NavEditor> createState() => _NavEditorState();
}

class _NavEditorState extends State<_NavEditor> {
  late List<String> _on = List.of(NavMenu.ids.value);

  void _save(List<String> l) {
    setState(() => _on = l);
    NavMenu.set(l); // одразу видно в меню позаду
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final rest = NavMenu.all.where((id) => !_on.contains(id)).toList();
    final full = _on.length >= NavMenu.maxTabs;
    return SafeArea(
      child: ReorderableListView(
        shrinkWrap: true,
        buildDefaultDragHandles: false,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        header: const Padding(
          padding: EdgeInsets.only(bottom: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Нижнє меню', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              SizedBox(height: 2),
              Text(
                'Тягніть за смужки праворуч, щоб переставити. До 5 вкладок; те, що прибрали, лишається в боковій '
                'панелі (кнопка меню вгорі ліворуч).',
                style: TextStyle(color: kMuted, fontSize: 12.5),
              ),
            ],
          ),
        ),
        footer: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (rest.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
                child: Text(
                  full ? 'Можна додати — спершу приберіть одну з вкладок' : 'Можна додати',
                  style: const TextStyle(color: kMuted, fontWeight: FontWeight.w600),
                ),
              ),
            for (final id in rest)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: Icon(navItems[id]!.$1, color: kMuted),
                title: Text(navItems[id]!.$2),
                subtitle: Text(
                  navAvailable(id, st) ? navItems[id]!.$3 : _whyHidden(id),
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
                trailing: IconButton(
                  tooltip: 'Додати вниз',
                  icon: Icon(Icons.add_circle_outline, color: full ? kMuted : kGood),
                  onPressed: full ? null : () => _save([..._on, id]),
                ),
              ),
            const SizedBox(height: 8),
            if (NavMenu.custom)
              TextButton.icon(
                onPressed: () => _save(List.of(NavMenu.defaults)),
                icon: const Icon(Icons.restart_alt, size: 18),
                label: const Text('Як було'),
              ),
          ],
        ),
        onReorderItem: (a, b) {
          final l = List.of(_on);
          l.insert(b, l.removeAt(a));
          _save(l);
        },
        children: [
          for (final (i, id) in _on.indexed)
            Card(
              key: ValueKey(id),
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                contentPadding: const EdgeInsets.only(left: 12, right: 4),
                leading: Icon(navItems[id]!.$1, color: kAccent),
                title: Text(navItems[id]!.$2),
                subtitle: navAvailable(id, st)
                    ? null
                    : Text(_whyHidden(id), style: const TextStyle(color: kMuted, fontSize: 12)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (id != 'home')
                      IconButton(
                        tooltip: 'Прибрати з меню',
                        icon: const Icon(Icons.remove_circle_outline, color: kMuted),
                        onPressed: () => _save([..._on]..remove(id)),
                      ),
                    ReorderableDragStartListener(
                      index: i,
                      child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_handle)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
