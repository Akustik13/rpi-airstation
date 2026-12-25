import 'package:material_ui/material_ui.dart';

import '../services/app_mode.dart';
import '../station.dart';
import 'app_menu.dart';
import 'common.dart';

/// Вкладка внизу (і пункт бокової панелі).
class DrawerTab {
  const DrawerTab(this.id, this.icon, this.label);
  final String id, label;
  final IconData icon;
}

/// Бокова панель (свайп від лівого краю або ☰) у повному вигляді: вкладки, а нижче — те саме меню,
/// що й на вкладці «Ще» в простому вигляді (app_menu.dart): Станція · Для мене (карта «де я був», звіти,
/// самопочуття…) · Дім і мітки · Налаштування (Сповіщення, Станція, Мітки, Додаток) · Довідка.
/// Те, що вже є вкладкою внизу, не повторюється.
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
    final nav = Navigator.of(context);
    // пункт закриває панель, потім відкриває своє (з контексту сторінки під панеллю)
    VoidCallback? closeThen(VoidCallback? f) => f == null
        ? null
        : () {
            nav.pop();
            f();
          };
    final sections = appMenu(
      nav.context,
      station,
      tabs: {for (final t in tabs) t.id},
      onChart: onChart,
      onSensors: onSensors,
      onPult: onControl,
      onConnectStation: onConnectStation,
      roomRows: true,
    );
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
                onTap: closeThen(() => onTab(t.id)),
                onLongPress: closeThen(onEditMenu),
              ),
            for (final s in sections)
              if (s.items.isNotEmpty) ...[
                if (s.title.isEmpty) const Divider(height: 24, indent: 16, endIndent: 16) else _label(s.title),
                for (final e in s.items)
                  _item(e.icon, e.title, dense: e.dense, trailing: e.trailing, onTap: closeThen(e.onTap)),
              ],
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
