import 'package:material_ui/material_ui.dart';

import '../services/app_mode.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'about_page.dart';
import 'air_report_page.dart';
import 'allergy_page.dart';
import 'astro_more.dart' show AstroPage;
import 'common.dart';
import 'diary_page.dart';
import 'notifications_page.dart';
import 'photos_page.dart';
import 'room_cards.dart';
import 'tags_pages.dart';
import 'tags_ui.dart' show roomIcon;
import 'where_map_page.dart';

/// Пункт меню: значок, назва, коротко що там, дія.
class MenuEntry {
  const MenuEntry(this.icon, this.title, this.hint, this.onTap, {this.trailing, this.dense = false});
  final IconData icon;
  final String title, hint;
  final String? trailing;
  final VoidCallback onTap;

  /// Рядок-підпункт (кімнати під «Усі мітки») — лише в боковій панелі.
  final bool dense;
}

class MenuSection {
  const MenuSection(this.title, this.items);
  final String title;
  final List<MenuEntry> items;
}

/// Одне меню на весь додаток: те саме в боковій панелі (повний вигляд) і на вкладці «Ще» (простий вигляд).
///
/// Правило: меню — це «куди піти» (сторінки з даними). Усе, що щось змінює, живе лише в «Налаштуваннях»
/// (три пункти внизу: Станція · Мітки · Додаток), тож одне й те саме не повторюється в різних місцях.
/// Що вже є вкладкою внизу ([tabs]), у меню не дублюється. Показано лише те, що у вас є.
List<MenuSection> appMenu(
  BuildContext context,
  Station st, {
  required Set<String> tabs,
  VoidCallback? onChart,
  VoidCallback? onSensors,
  VoidCallback? onPult,
  VoidCallback? onConnectStation,
  bool roomRows = false,
}) {
  final nav = Navigator.of(context);
  void page(Widget Function() b) => nav.push(MaterialPageRoute(builder: (_) => b()));
  final only = AppMode.tagsOnly(st);
  final has = AppMode.hasStation(st) && !only;
  final tagsOn = only || AppMode.mode.value != 'station';
  final views = TagStore.views(st, includeHidden: true);
  final rooms = TagStore.groups().where((g) => g.isNotEmpty).toList();

  final station = <MenuEntry>[
    if (has && onChart != null && !tabs.contains('charts'))
      MenuEntry(Icons.show_chart, 'Графіки', 'історія всіх даних станції', onChart),
    if (has && onSensors != null)
      MenuEntry(Icons.dashboard_outlined, 'Усі датчики', 'кожне значення окремо', onSensors),
    if (has && onPult != null && !tabs.contains('control'))
      MenuEntry(
        Icons.settings_remote_outlined,
        'Пульт станції',
        'увімкнути екран, яскравість, перемкнути екран',
        onPult,
      ),
    if (AppMode.showFrame(st) && !tabs.contains('photo'))
      MenuEntry(
        Icons.photo_library_outlined,
        'Фоторамка',
        'фото, альбоми, що зараз на рамці',
        () => page(() => PhotosPage(station: st)),
      ),
  ];

  final home = <MenuEntry>[
    if ((has || tagsOn) && !tabs.contains('rooms'))
      MenuEntry(
        Icons.meeting_room_outlined,
        'Кімнати дому',
        'що де стоїть і яке там повітря',
        () => openRooms(context, st),
      ),
    if (tagsOn && views.isNotEmpty && !tabs.contains('tags'))
      MenuEntry(
        Icons.sensors,
        'Усі мітки',
        'по кімнатах, разом зі схованими',
        () => page(() => TagsAllPage(station: st)),
        trailing: '${views.length}',
      ),
    if (roomRows && tagsOn && views.isNotEmpty)
      for (final g in rooms)
        MenuEntry(
          roomIcon(g),
          g,
          '',
          () => page(() => TagsAllPage(station: st, room: g)),
          trailing: '${views.where((v) => v.group == g).length}',
          dense: true,
        ),
  ];

  // «Для мене»: усе про людину, а не про станцію. Карта — першою: її шукають найчастіше і раніше не знаходили.
  final you = <MenuEntry>[
    MenuEntry(
      Icons.map_outlined,
      'Карта: де я був',
      'де ви ходили і яке там було повітря',
      () => page(() => WhereMapPage(station: st)),
    ),
    MenuEntry(
      Icons.assessment_outlined,
      'Звіти про повітря',
      'скільки часу і в якому повітрі ви були',
      () => page(() => AirReportPage(station: st)),
    ),
    if (!tabs.contains('well'))
      MenuEntry(
        Icons.favorite_outline,
        'Самопочуття',
        'щоденник: як ви почуваєтесь і чому',
        () => page(() => const DiaryPage()),
      ),
    MenuEntry(
      Icons.local_florist_outlined,
      'Пилок і алергія',
      'що цвіте зараз і що буде',
      () => page(() => AllergyPage(station: st)),
    ),
    if (has && !tabs.contains('astro'))
      MenuEntry(
        Icons.nightlight_outlined,
        'Астро',
        'небо, Місяць, магнітні бурі',
        () => page(() => AstroPage(station: st)),
      ),
  ];

  return [
    if (station.isNotEmpty) MenuSection('Станція', station),
    MenuSection('Для мене', you),
    if (home.isNotEmpty) MenuSection(has ? 'Дім і мітки' : 'Мітки', home),
    MenuSection('Налаштування', [
      MenuEntry(
        Icons.notifications_none,
        'Сповіщення',
        'про що повідомляти, о котрій звіти, що приходило',
        () => openNotifications(context, st),
      ),
      if (has)
        MenuEntry(
          Icons.router_outlined,
          'Станція',
          'екран, фоторамка, місце, Wi-Fi, оновлення',
          () => openSettings(context, st, initial: 'station'),
        ),
      if (tagsOn)
        MenuEntry(
          Icons.sensors,
          'Мітки',
          'додати, де стоять, як їх показує станція',
          () => openSettings(context, st, initial: 'tags'),
        ),
      MenuEntry(
        Icons.smartphone,
        'Додаток',
        'простий чи повний вигляд, меню, віджети, акаунт',
        () => openSettings(context, st, initial: 'app'),
      ),
    ]),
    MenuSection('', [
      if (onConnectStation != null)
        AppMode.hasStation(st)
            ? MenuEntry(
                Icons.dashboard_outlined,
                'Показати й станцію',
                'повернути Головну з датчиками',
                onConnectStation,
              )
            : MenuEntry(Icons.link, 'Підключити станцію', 'мітки збиратимуть історію цілодобово', onConnectStation),
      MenuEntry(
        Icons.help_outline,
        'Довідка і про додаток',
        'як користуватися, версія',
        () => page(() => const AboutPage()),
      ),
    ]),
  ];
}

/// Меню карточками — вкладка «Ще» в простому вигляді.
class MenuCards extends StatelessWidget {
  const MenuCards({super.key, required this.sections});
  final List<MenuSection> sections;

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
    children: [
      for (final s in sections)
        if (s.items.any((e) => !e.dense)) ...[
          if (s.title.isEmpty) const SizedBox(height: 16) else SectionTitle(s.title),
          Card(
            child: Column(
              children: [
                for (final (i, e) in s.items.where((e) => !e.dense).indexed) ...[
                  if (i > 0) const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: Icon(e.icon, color: kAccent),
                    title: Text(e.title),
                    subtitle: Text(e.hint, style: const TextStyle(color: kMuted, fontSize: 12)),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (e.trailing != null) Text(e.trailing!, style: const TextStyle(color: kMuted, fontSize: 12)),
                        const Icon(Icons.chevron_right),
                      ],
                    ),
                    onTap: e.onTap,
                  ),
                ],
              ],
            ),
          ),
        ],
    ],
  );
}
