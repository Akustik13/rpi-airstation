import 'package:material_ui/material_ui.dart';

import '../services/app_mode.dart';
import '../services/home_layout.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'about_page.dart';
import 'common.dart';
import 'home_layouts.dart';
import 'home_order_page.dart';
import 'rooms_page.dart';
import 'tags_pages.dart';
import 'tags_ui.dart';
import 'updates_page.dart';

/// Вкладка внизу (і пункт бокової панелі).
class DrawerTab {
  const DrawerTab(this.id, this.icon, this.label);
  final String id, label;
  final IconData icon;
}

/// Бокова панель (свайп від лівого краю або ☰): усе, що не влізло в нижнє меню.
/// Вкладки · Станція (графіки, датчики, керування) · Мітки по кімнатах · Налаштування окремо
/// для станції, міток і додатка · оновлення й довідка. Показує лише те, що у вас є.
class AppDrawer extends StatelessWidget {
  const AppDrawer({
    super.key,
    required this.station,
    required this.tabs,
    required this.current,
    required this.onTab,
    this.onChart,
    this.onControl,
    this.onSensors,
    this.onConnectStation,
    this.onEditMenu,
  });
  final Station station;
  final List<DrawerTab> tabs;
  final String current;
  final ValueChanged<String> onTab;
  final VoidCallback? onChart, onControl, onSensors, onConnectStation;

  /// Налаштувати нижнє меню (затиснути вкладку тут чи меню внизу).
  final VoidCallback? onEditMenu;

  @override
  Widget build(BuildContext context) {
    final st = station;
    final nav = Navigator.of(context);
    final only = AppMode.tagsOnly(st);
    final has = AppMode.hasStation(st) && !only;
    final tags = only || AppMode.showTags(st);
    final views = TagStore.views(st, includeHidden: true);
    final rooms = TagStore.groups().where((g) => g.isNotEmpty).toList();
    void go(VoidCallback f) {
      nav.pop();
      f();
    }

    void page(Widget Function() b) => go(() => nav.push(MaterialPageRoute(builder: (_) => b())));
    return Drawer(
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            _header(),
            for (final t in tabs)
              _item(
                t.icon,
                t.label,
                selected: t.id == current,
                onTap: () => go(() => onTab(t.id)),
                onLongPress: onEditMenu == null ? null : () => go(onEditMenu!),
              ),
            if (has || tags)
              _item(Icons.meeting_room_outlined, 'Кімнати дому', onTap: () => page(() => RoomsPage(station: st))),
            if (has && (onChart != null || onSensors != null || onControl != null)) ...[
              _label('Станція'),
              // те, що вже є вкладкою вгорі списку, не дублюємо
              if (onChart != null && !tabs.any((t) => t.id == 'charts'))
                _item(Icons.show_chart, 'Графіки', onTap: () => go(onChart!)),
              if (onSensors != null) _item(Icons.dashboard_outlined, 'Усі датчики', onTap: () => go(onSensors!)),
              if (onControl != null && !tabs.any((t) => t.id == 'control'))
                _item(Icons.tune, 'Керування екраном', onTap: () => go(onControl!)),
            ],
            if (tags) ...[
              _label('Мітки'),
              _item(Icons.bluetooth_searching, 'Шукати мітки', onTap: () => go(() => openTagsSearch(nav.context, st))),
              _item(
                Icons.grid_view,
                'Усі мітки',
                trailing: views.isEmpty ? null : '${views.length}',
                onTap: () => page(() => TagsAllPage(station: st)),
              ),
              for (final g in rooms)
                _item(
                  roomIcon(g),
                  g,
                  dense: true,
                  trailing: '${views.where((v) => v.group == g).length}',
                  onTap: () => page(() => TagsAllPage(station: st, room: g)),
                ),
            ],
            _label('Налаштування'),
            ValueListenableBuilder(
              valueListenable: AppMode.simple,
              builder: (_, on, _) => SwitchListTile(
                dense: true,
                value: on,
                onChanged: AppMode.setSimple,
                secondary: const Icon(Icons.auto_awesome_outlined),
                title: const Text('Простий режим'),
                subtitle: const Text('Повітря · Кімнати · Погода · Ще', style: TextStyle(color: kMuted, fontSize: 12)),
              ),
            ),
            if (has)
              _item(Icons.router_outlined, 'Станція', onTap: () => go(() => nav.push(settingsRoute(st, 'station')))),
            if (tags) _item(Icons.sensors, 'Мітки', onTap: () => go(() => nav.push(settingsRoute(st, 'tags')))),
            _item(Icons.smartphone, 'Додаток', onTap: () => go(() => nav.push(settingsRoute(st, 'app')))),
            if (onEditMenu != null) _item(Icons.call_to_action_outlined, 'Нижнє меню', onTap: () => go(onEditMenu!)),
            _item(
              Icons.view_quilt_outlined,
              'Вигляд Головної',
              trailing: HomeLayout.names[HomeLayout.layout.value]?.toLowerCase(),
              onTap: () => page(() => HomeLookPage(station: st)),
            ),
            _item(Icons.swap_vert, 'Картки Головної', onTap: () => go(() => showHomeOrderEditor(nav.context))),
            _item(
              Icons.dashboard_customize_outlined,
              'Режим роботи',
              trailing: AppMode.mode.value == 'auto' ? 'авто' : null,
              onTap: () => page(() => AppModePage(station: st)),
            ),
            if (onConnectStation != null)
              AppMode.hasStation(st)
                  ? _item(Icons.dashboard_outlined, 'Показати й станцію', onTap: () => go(onConnectStation!))
                  : _item(Icons.link, 'Підключити станцію', onTap: () => go(onConnectStation!)),
            const Divider(height: 24, indent: 16, endIndent: 16),
            _item(Icons.system_update_alt, 'Оновлення', onTap: () => page(() => UpdatesPage(station: st))),
            _item(Icons.info_outline, 'Про додаток і довідка', onTap: () => page(() => const AboutPage())),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final st = station;
    final only = AppMode.tagsOnly(st);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.asset(
              'assets/logo.png',
              width: 44,
              height: 44,
              errorBuilder: (_, _, _) => const Icon(Icons.air, size: 40, color: kAccent),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  only ? 'Мої мітки' : (st.state?['name']?.toString() ?? 'AirStation'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
                Text(
                  only
                      ? 'Без станції: телефон читає мітки поруч'
                      : (st.offline ? 'Немає зв\'язку — збережені дані' : st.label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 14, 16, 4),
    child: Text(
      t.toUpperCase(),
      style: const TextStyle(color: kMuted, fontSize: 11.5, letterSpacing: 1.2, fontWeight: FontWeight.w600),
    ),
  );

  Widget _item(
    IconData i,
    String t, {
    bool selected = false,
    bool dense = false,
    String? trailing,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 10),
    child: ListTile(
      dense: dense,
      visualDensity: dense ? VisualDensity.compact : null,
      shape: const StadiumBorder(),
      selected: selected,
      selectedColor: kAccent,
      selectedTileColor: kAccent.withValues(alpha: 0.14),
      leading: Icon(i, size: dense ? 20 : 24),
      title: Text(t, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: trailing == null ? null : Text(trailing, style: const TextStyle(color: kMuted, fontSize: 12)),
      onTap: onTap,
      onLongPress: onLongPress,
    ),
  );
}
