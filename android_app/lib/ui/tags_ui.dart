import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/tag_store.dart';
import '../station.dart';
import 'common.dart';
import 'ext_sensor_page.dart';
import 'tags_pages.dart';

/// Значок кімнати / групи за назвою.
IconData roomIcon(String g) => switch (g.toLowerCase()) {
  '' => Icons.inbox_outlined,
  'надворі' || 'вулиця' => Icons.park_outlined,
  'спальня' => Icons.bed_outlined,
  'дитяча' => Icons.child_care_outlined,
  'кухня' => Icons.kitchen_outlined,
  'ванна' || 'ванна кімната' => Icons.bathtub_outlined,
  'вітальня' => Icons.weekend_outlined,
  'кабінет' || 'офіс' => Icons.desk,
  'балкон' => Icons.balcony,
  'теплиця' => Icons.local_florist_outlined,
  'гараж' => Icons.garage_outlined,
  'підвал' || 'погріб' => Icons.stairs_outlined,
  'дача' => Icons.cottage_outlined,
  'двір' || 'сад' => Icons.yard_outlined,
  'з собою' => Icons.key_outlined,
  _ => Icons.meeting_room_outlined,
};

String roomName(String g) => g.isEmpty ? 'Без кімнати' : g;

/// Значок призначення мітки.
IconData kindIcon(String kind) => switch (kind) {
  'outdoor' => Icons.park_outlined,
  'carry' => Icons.key_outlined,
  _ => Icons.meeting_room_outlined,
};

/// Де мітка, словами: «Спальня», «Балкон · надворі», «Брелок, з собою», «Без кімнати».
String placeText(TagView v) => v.place.isEmpty ? roomName('') : v.place;

/// Як показати зв'язок мітки: значок (хто її чує — станція чи телефон), колір, текст і чи пригасити дані.
/// Брелок, якого немає поруч, — спокійно сірим; мітка в кімнаті, що пропала, — помаранчевим.
({IconData icon, Color color, String text, bool dim}) linkLook(TagView v) {
  final src = v.fromStation ? Icons.router_outlined : (v.via.isEmpty ? Icons.bluetooth_disabled : Icons.smartphone);
  if (v.age == null) return (icon: Icons.bluetooth_disabled, color: kMuted, text: v.linkText, dim: true);
  return switch (v.link) {
    'lost' when v.carry => (icon: Icons.directions_walk, color: kMuted, text: v.linkText, dim: true),
    'lost' => (icon: Icons.link_off, color: kLost, text: v.linkText, dim: true),
    'gaps' => (icon: src, color: kWarn, text: v.linkText, dim: false),
    _ when v.stationLost && !v.carry => (icon: Icons.smartphone, color: kWarn, text: v.linkText, dim: false),
    _ => (icon: src, color: kMuted, text: v.linkText, dim: false),
  };
}

/// Колір «немає зв'язку» — помаранчевий, як на екрані станції (жовтий — пропуски).
const kLost = Color(0xFFFB923C);

/// Кольорова крапка стану зв'язку.
Color linkColor(String? state, {bool carry = false}) => switch (state) {
  'ok' => kGood,
  'gaps' => kWarn,
  'lost' => carry ? kMuted : kLost,
  _ => kMuted,
};

const _titleStyle = TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600);

/// Висота картки мітки в сітці.
const kTagCardH = 124.0;

/// Картка мітки: назва, головне значення великим, ще 1–2 дрібно, звідки й коли дані.
class TagCard extends StatelessWidget {
  const TagCard({super.key, required this.view, this.onTap, this.highlight = false, this.showRoom = false});
  final TagView view;
  final VoidCallback? onTap;
  final bool highlight;

  /// Підписати кімнату під назвою (коли кімнати не розділені заголовками).
  final bool showRoom;

  @override
  Widget build(BuildContext context) {
    final v = view;
    final vals = v.values;
    final keys = v.shown;
    final main = keys.isEmpty ? null : keys.first;
    // зони комфорту — лише для приміщень
    final lvl = main == null || v.kind != 'room' ? null : normLevel(main, vals[main]);
    final rest = keys.skip(1).map((k) => fmtParam(k, vals[k])).join(' · ');
    final room = showRoom && v.group.isNotEmpty && v.group != v.title;
    final lk = linkLook(v);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: highlight ? const BorderSide(color: kAccent, width: 2) : BorderSide.none,
      ),
      child: InkWell(
        onTap: onTap,
        child: Opacity(
          opacity: lk.dim ? 0.6 : 1,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        v.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (v.lowBattery)
                      const Padding(
                        padding: EdgeInsets.only(left: 4),
                        child: Icon(Icons.battery_alert, size: 16, color: kBad),
                      ),
                  ],
                ),
                if (room)
                  Row(
                    children: [
                      Icon(roomIcon(v.group), size: 12, color: kMuted),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          v.group,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: kMuted, fontSize: 11, height: 1.3),
                        ),
                      ),
                    ],
                  ),
                const Spacer(),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    main == null ? '—' : fmtParam(main, vals[main]),
                    style: TextStyle(
                      fontSize: 26,
                      height: 1.15,
                      fontWeight: FontWeight.w600,
                      color: lvl == null || lvl == 0 ? null : normColors[lvl],
                    ),
                  ),
                ),
                if (rest.isNotEmpty)
                  Text(
                    rest,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, height: 1.3),
                  ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(lk.icon, size: 12, color: lk.color),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        lk.text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, height: 1.3, color: lk.color),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Мітки по кімнатах: на Головній, на сторінці «Мітки» і в режимі «лише мітки».
/// Тап — дані мітки. Затиснути й вести — інше місце чи кімната (можна кинути на назву кімнати).
/// Затиснути й відпустити — меню: назва, кімната, що на картці, сховати, налаштування.
class TagsSection extends StatefulWidget {
  const TagsSection({super.key, required this.station, this.page = false, this.all = false, this.room});
  final Station station;

  /// Окрема сторінка: телефон завжди слухає ефір.
  final bool page;

  /// Разом зі схованими з Головної.
  final bool all;

  /// Показати лише цю кімнату (з бокової панелі).
  final String? room;

  @override
  State<TagsSection> createState() => _TagsSectionState();
}

class _TagsSectionState extends State<TagsSection> {
  bool _listening = false, _search = false;
  String _q = '';
  String? _room;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    _room = widget.room;
  }

  @override
  void dispose() {
    if (_listening) TagStore.unlisten();
    super.dispose();
  }

  /// Телефон слухає ефір, лише коли є мітки, яких не чує станція (або це окрема сторінка міток).
  void _syncListen(List<TagView> views) {
    final need = widget.page || views.any((v) => !v.station);
    if (need == _listening) return;
    _listening = need;
    need ? TagStore.listen() : TagStore.unlisten();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([TagStore.tags, TagStore.heard, TagStore.groupOrder, TagStore.collapsed]),
    builder: (context, _) {
      final all = TagStore.views(st, includeHidden: widget.all);
      _syncListen(all);
      return _body(context, all);
    },
  );

  Widget _body(BuildContext context, List<TagView> all) {
    final q = _q.trim().toLowerCase();
    final rooms = TagStore.groups().where((g) => all.any((v) => v.group == g)).toList();
    if (_room != null && !rooms.contains(_room)) _room = null;
    final views = all
        .where((v) => _room == null || v.group == _room)
        .where((v) => q.isEmpty || v.title.toLowerCase().contains(q) || v.group.toLowerCase().contains(q))
        .toList();
    final chips = rooms.length >= 3 || (widget.page && rooms.length >= 2);
    // заголовки кімнат — коли в кімнатах по кілька міток; інакше одна сітка, кімната підписана на картці
    final headers = _room == null && rooms.any((g) => g.isNotEmpty) && views.length >= rooms.length * 2;
    final shownRooms = rooms.where((g) => views.any((v) => v.group == g)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(context, all.length),
        if (_search)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextField(
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Назва або кімната',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (s) => setState(() => _q = s),
            ),
          ),
        if (chips && all.isNotEmpty) _roomChips(context, all, rooms),
        if (all.isEmpty)
          _empty(context)
        else if (views.isEmpty)
          const Padding(
            padding: EdgeInsets.all(20),
            child: Text(
              'Нічого не знайдено',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted),
            ),
          )
        else if (!headers)
          _grid(views, showRoom: _room == null)
        else
          for (final g in shownRooms) ...[
            _roomHeader(context, g, views.where((v) => v.group == g).length),
            if (!TagStore.collapsed.value.contains(g) || q.isNotEmpty) _grid(views.where((v) => v.group == g).toList()),
          ],
        if (all.isNotEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Торкніться — дані · затисніть — перенести, назва, кімната',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, fontSize: 11),
            ),
          ),
      ],
    );
  }

  Widget _header(BuildContext context, int n) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 8, 0, 2),
    child: Row(
      children: [
        // тап по заголовку — де стоять мітки (кімнати) і швидкий пошук нових
        TagsTitle(title: widget.page ? 'УСІ МІТКИ' : 'МІТКИ', n: n, onTap: () => showTagsSetup(context, st)),
        const Spacer(),
        if (n > 6)
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Пошук',
            icon: Icon(_search ? Icons.search_off : Icons.search, size: 20),
            onPressed: () => setState(() {
              _search = !_search;
              _q = '';
            }),
          ),
        // на окремій сторінці «＋» — у шапці сторінки
        if (!widget.page)
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'Шукати нові мітки',
            icon: const Icon(Icons.add, size: 22),
            onPressed: () => openTagsSearch(context, st),
          ),
        PopupMenuButton<String>(
          tooltip: 'Ще',
          icon: const Icon(Icons.more_vert, size: 20),
          onSelected: (v) => switch (v) {
            'setup' => showTagsSetup(context, st),
            'order' => openTagsManage(context, st),
            'all' => openTagsAll(context, st),
            'add' => openTagsSearch(context, st),
            _ => openSettings(context, st, initial: 'tags'),
          },
          itemBuilder: (_) => [
            if (widget.page)
              const PopupMenuItem(
                value: 'add',
                child: ListTile(leading: Icon(Icons.add), title: Text('Шукати нові мітки')),
              ),
            const PopupMenuItem(
              value: 'setup',
              child: ListTile(leading: Icon(Icons.place_outlined), title: Text('Де стоять мітки')),
            ),
            const PopupMenuItem(
              value: 'order',
              child: ListTile(leading: Icon(Icons.swap_vert), title: Text('Порядок і кімнати')),
            ),
            if (!widget.all)
              const PopupMenuItem(
                value: 'all',
                child: ListTile(leading: Icon(Icons.grid_view), title: Text('Усі мітки, і сховані')),
              ),
            const PopupMenuItem(
              value: 'settings',
              child: ListTile(leading: Icon(Icons.settings_outlined), title: Text('Налаштування міток')),
            ),
          ],
        ),
      ],
    ),
  );

  /// Кімнати в рядок, гортаються вбік. Тап — лише ця кімната. Картку можна кинути на кімнату.
  Widget _roomChips(BuildContext context, List<TagView> all, List<String> rooms) => SizedBox(
    height: 44,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(bottom: 6),
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ChoiceChip(
            label: Text('Усі · ${all.length}'),
            selected: _room == null,
            onSelected: (_) => setState(() => _room = null),
          ),
        ),
        for (final g in rooms)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: DragTarget<String>(
              onWillAcceptWithDetails: (d) => TagStore.byMac(d.data)?.group != g,
              onAcceptWithDetails: (d) => _moveToGroup(d.data, g),
              builder: (context, cand, _) => ChoiceChip(
                avatar: Icon(roomIcon(g), size: 16),
                label: Text('${roomName(g)} · ${all.where((v) => v.group == g).length}'),
                selected: _room == g || cand.isNotEmpty,
                onSelected: (_) => setState(() => _room = _room == g ? null : g),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _roomHeader(BuildContext context, String g, int n) {
    final closed = TagStore.collapsed.value.contains(g);
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => TagStore.byMac(d.data)?.group != g,
      onAcceptWithDetails: (d) => _moveToGroup(d.data, g),
      builder: (context, cand, _) => InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => TagStore.toggleCollapsed(g),
        child: Container(
          padding: const EdgeInsets.fromLTRB(6, 12, 6, 8),
          decoration: cand.isEmpty
              ? null
              : BoxDecoration(color: kAccent.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
          child: Row(
            children: [
              Icon(roomIcon(g), size: 16, color: kMuted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(roomName(g), style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              Text('$n', style: const TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(width: 4),
              Icon(closed ? Icons.expand_more : Icons.expand_less, size: 18, color: kMuted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _grid(List<TagView> items, {bool showRoom = false}) => LayoutBuilder(
    builder: (context, c) {
      final w = (c.maxWidth - 10) / 2;
      // більший шрифт у телефоні — вища картка
      final h = kTagCardH * max(1.0, MediaQuery.textScalerOf(context).scale(14) / 14);
      return GridView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          mainAxisExtent: h,
        ),
        children: [
          for (final v in items)
            _DragTag(
              key: ValueKey(v.mac),
              view: v,
              showRoom: showRoom,
              size: Size(w, h),
              onTap: () => openTag(context, st, v.mac),
              onMenu: () => showTagMenu(context, st, v.mac),
              onDrop: (from) => _moveTo(from, v),
            ),
        ],
      );
    },
  );

  Widget _empty(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.sensors, size: 30, color: kAccent),
              SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Ще немає міток', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    SizedBox(height: 2),
                    Text(
                      'Мітка — маленький датчик на батарейці. Поставте її в кімнаті, надворі чи в теплиці — '
                      'і її дані будуть тут.',
                      style: TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => openTagsSearch(context, st),
            icon: const Icon(Icons.bluetooth_searching),
            label: const Text('Знайти мітки поруч'),
          ),
        ],
      ),
    ),
  );

  Future<void> _moveTo(String mac, TagView target) async {
    final before = TagStore.snapshot();
    final old = TagStore.byMac(mac)?.group;
    await TagStore.moveTo(mac, target.mac);
    if (old != null && old != target.group) _undo(before, mac, target.group);
  }

  Future<void> _moveToGroup(String mac, String g) async {
    final before = TagStore.snapshot();
    await TagStore.moveToGroup(mac, g);
    _undo(before, mac, g);
  }

  void _undo(List<TagMeta> before, String mac, String g) {
    if (!mounted) return;
    final name = TagStore.view(st, mac)?.title ?? 'Мітка';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('$name → ${g.isEmpty ? 'без кімнати' : g}'),
          action: SnackBarAction(label: 'Скасувати', onPressed: () => TagStore.setAll(before)),
        ),
      );
  }
}

/// Картка, яку можна затиснути й перенести; відпустили на місці — меню.
class _DragTag extends StatefulWidget {
  const _DragTag({
    super.key,
    required this.view,
    required this.size,
    this.showRoom = false,
    required this.onTap,
    required this.onMenu,
    required this.onDrop,
  });
  final TagView view;
  final Size size;
  final bool showRoom;
  final VoidCallback onTap, onMenu;
  final ValueChanged<String> onDrop;

  @override
  State<_DragTag> createState() => _DragTagState();
}

class _DragTagState extends State<_DragTag> {
  Offset? _origin;

  @override
  Widget build(BuildContext context) {
    final v = widget.view;
    return DragTarget<String>(
      onWillAcceptWithDetails: (d) => d.data != v.mac,
      onAcceptWithDetails: (d) => widget.onDrop(d.data),
      builder: (context, cand, _) => LongPressDraggable<String>(
        data: v.mac,
        feedback: Material(
          color: Colors.transparent,
          child: SizedBox.fromSize(
            size: widget.size,
            child: Transform.scale(
              scale: 1.05,
              child: TagCard(view: v, highlight: true, showRoom: widget.showRoom),
            ),
          ),
        ),
        childWhenDragging: Opacity(
          opacity: 0.25,
          child: TagCard(view: v, showRoom: widget.showRoom),
        ),
        onDragStarted: () {
          final box = context.findRenderObject() as RenderBox?;
          _origin = box?.localToGlobal(Offset.zero);
        },
        onDragEnd: (d) {
          final o = _origin;
          if (!d.wasAccepted && o != null && (d.offset - o).distance < 24) widget.onMenu();
        },
        child: TagCard(view: v, onTap: widget.onTap, highlight: cand.isNotEmpty, showRoom: widget.showRoom),
      ),
    );
  }
}

/// Меню мітки (затиснути картку): назва, кімната, Головна, що на картці, порядок, налаштування.
Future<void> showTagMenu(BuildContext context, Station st, String mac) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _TagMenu(station: st, mac: mac.toUpperCase()),
);

class _TagMenu extends StatelessWidget {
  const _TagMenu({required this.station, required this.mac});
  final Station station;
  final String mac;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([TagStore.tags, TagStore.heard]),
    builder: (context, _) {
      final v = TagStore.view(station, mac);
      if (v == null) return const SizedBox(height: 80);
      final m = v.meta;
      final keys = v.values.keys.toList()
        ..sort((a, b) {
          int i(String k) => tagPriority.contains(k) ? tagPriority.indexOf(k) : 99;
          return i(a) - i(b);
        });
      final nav = Navigator.of(context);
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(v.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              Text(
                [placeText(v), if (v.via.isNotEmpty) v.via, v.linkText].join(' · '),
                style: const TextStyle(color: kMuted, fontSize: 12),
              ),
              const SizedBox(height: 6),
              const Text(
                'Порада: затисніть картку і ведіть — так змінюється порядок і кімната.',
                style: TextStyle(color: kMuted, fontSize: 11.5),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.edit_outlined, color: kAccent),
                title: const Text('Назва'),
                subtitle: Text(m.name.isEmpty ? 'не задано — «${v.title}»' : m.name),
                onTap: () => renameTag(context, v),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(v.carry ? Icons.key_outlined : roomIcon(m.group), color: kAccent),
                title: const Text('Де мітка'),
                subtitle: Text(
                  m.group.isEmpty && m.kind.isEmpty ? 'не вибрано — кімната, надворі чи брелок' : placeText(v),
                ),
                onTap: () => editTagPlace(context, station, v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: const Icon(Icons.home_outlined, color: kAccent),
                title: const Text('Показувати на Головній'),
                subtitle: m.hidden ? const Text('Схована — видно в «Усі мітки»') : null,
                value: !m.hidden,
                onChanged: (on) => TagStore.update(m.copy()..hidden = !on),
              ),
              const SizedBox(height: 4),
              const Text('Що на картці — до 3 значень, перше великим', style: TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ChoiceChip(
                    label: const Text('Авто'),
                    selected: m.show.isEmpty,
                    onSelected: (_) => TagStore.update(m.copy()..show = []),
                  ),
                  for (final k in keys)
                    FilterChip(
                      label: Text(
                        m.show.contains(k) ? '${m.show.indexOf(k) + 1}. ${paramName(k).$1}' : paramName(k).$1,
                      ),
                      selected: m.show.contains(k),
                      onSelected: (on) {
                        final l = List.of(m.show)..remove(k);
                        if (on) {
                          l.add(k);
                          if (l.length > 3) l.removeAt(0);
                        }
                        TagStore.update(m.copy()..show = l);
                      },
                    ),
                ],
              ),
              const Divider(height: 24),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.swap_vert, color: kAccent),
                title: const Text('Порядок і кімнати'),
                subtitle: const Text('Усі мітки списком: перетягнути, кімнати'),
                onTap: () {
                  nav.pop();
                  nav.push(MaterialPageRoute(builder: (_) => TagsManagePage(station: station)));
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.settings_outlined, color: kAccent),
                title: const Text('Налаштування мітки'),
                subtitle: Text('Як часто міряти, потужність, батарея${v.station ? '' : ', прив\'язати до станції'}'),
                onTap: () {
                  nav.pop();
                  openTagSettings(nav.context, station, mac);
                },
              ),
              if (!v.station)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.delete_outline, color: kBad),
                  title: const Text('Прибрати з додатка'),
                  subtitle: const Text('Саму мітку не змінює — її можна додати знову'),
                  onTap: () async {
                    final ok = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text('Прибрати «${v.title}»?'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ні')),
                          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Прибрати')),
                        ],
                      ),
                    );
                    if (ok == true) {
                      nav.pop();
                      await TagStore.remove(mac);
                    }
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Назва мітки (лише на цьому телефоні).
Future<void> renameTag(BuildContext context, TagView v) async {
  final c = TextEditingController(text: v.meta.name);
  final s = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Назва мітки'),
      content: TextField(
        controller: c,
        autofocus: true,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(hintText: v.title, helperText: 'Наприклад: Спальня, Балкон, Холодильник'),
        onSubmitted: (x) => Navigator.pop(ctx, x),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
        FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Зберегти')),
      ],
    ),
  );
  final cur = TagStore.byMac(v.mac);
  if (s != null && cur != null) await TagStore.update(cur.copy()..name = s.trim());
}

/// Змінити, де мітка: кімната, надворі чи брелок (і назву місця).
/// Прив'язана до станції, що на зв'язку, — аркуш станції «Де ця мітка?» (той самий, що в «Мітки» → мітка; пише
/// ext_meta, станція головна). Лише на телефоні, станція офлайн чи демо — вибір тут: зберігається на телефоні
/// і дійде до станції, щойно вона підключиться.
Future<void> editTagPlace(BuildContext context, Station st, TagView v) async {
  if (v.station && st.connected && !st.offline && !st.isDemo) {
    await ExtSensorPage.editPurpose(context, st, v.mac);
    return;
  }
  final r = await pickPlace(context, group: v.group, kind: v.kind);
  final cur = TagStore.byMac(v.mac);
  if (r == null || cur == null) return;
  await TagStore.update(
    cur.copy()
      ..group = r.$1
      ..kind = r.$2,
  );
}

/// Підказки місць надворі.
const kOutdoorSuggestions = ['Надворі', 'Балкон', 'Теплиця', 'Двір', 'Дача'];

/// Вибір місця мітки: спершу що це — у кімнаті, надворі чи брелок, — потім кімната / місце
/// (ваші, підказки, своя назва). Повертає (кімната, призначення) або null — скасовано.
Future<(String, String)?> pickPlace(BuildContext context, {required String group, required String kind}) =>
    showModalBottomSheet<(String, String)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _PlacePicker(group: group, kind: kind),
    );

class _PlacePicker extends StatefulWidget {
  const _PlacePicker({required this.group, required this.kind});
  final String group, kind;
  @override
  State<_PlacePicker> createState() => _PlacePickerState();
}

class _PlacePickerState extends State<_PlacePicker> {
  final _c = TextEditingController();
  late String _kind = widget.kind == 'outdoor' || widget.kind == 'carry' ? widget.kind : 'room';

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _done(String g) => Navigator.pop(context, (g.trim(), _kind));

  Widget _chip(String g) => ChoiceChip(
    avatar: Icon(roomIcon(g), size: 16),
    label: Text(g),
    selected: g == widget.group && _kind == widget.kind,
    onSelected: (_) => _done(g),
  );

  Widget _kindChip(String k, String label) => ChoiceChip(
    avatar: Icon(kindIcon(k), size: 18),
    label: Text(label),
    selected: _kind == k,
    onSelected: (_) => setState(() => _kind = k),
  );

  @override
  Widget build(BuildContext context) {
    final metas = TagStore.tags.value;
    // ваші місця цього типу: кімнати — де мітки в кімнатах, надворі — де мітки надворі
    bool isOutdoor(String g) =>
        g == kOutdoorGroup || metas.any((t) => t.group == g && (t.kind == 'outdoor' || g == kOutdoorGroup));
    final mine = TagStore.groups(withEmpty: true)
        .where((g) => g.isNotEmpty && g != kCarryGroup && (_kind == 'outdoor') == isOutdoor(g))
        .toList();
    final hints =
        (_kind == 'outdoor' ? kOutdoorSuggestions : kRoomSuggestions.where((g) => !kOutdoorSuggestions.contains(g)))
            .where((g) => !mine.contains(g))
            .toList();
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Де мітка', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text(
              'Від цього залежить, як її показувати: мітки однієї кімнати — разом, '
              'а брелок не тривожить, коли його немає поруч.',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _kindChip('room', 'У кімнаті'),
                _kindChip('outdoor', 'Надворі'),
                _kindChip('carry', 'Брелок, з собою'),
              ],
            ),
            const Divider(height: 24),
            if (_kind == 'carry') ...[
              const Text(
                'Брелок носять із собою: на прогулянку, в машину, на дачу. Він увесь час пише виміри у свою пам\'ять, '
                'а станція чи телефон забирають їх, щойно він поруч. Коли брелока немає поруч — це не тривога, '
                'на картці буде спокійне «не поруч».',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(onPressed: () => _done(kCarryGroup), child: const Text('Готово')),
              ),
            ] else ...[
              if (mine.isNotEmpty) ...[
                const Text('Ваші', style: TextStyle(color: kMuted, fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [for (final g in mine) _chip(g)]),
                const SizedBox(height: 12),
              ],
              const Text('Підказки', style: TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final g in hints) _chip(g)]),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _c,
                      maxLength: 24,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: _kind == 'outdoor' ? 'Своє місце, напр. Город' : 'Своя назва, напр. Комора',
                        isDense: true,
                        counterText: '',
                      ),
                      onSubmitted: (s) => s.trim().isEmpty ? null : _done(s),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => _c.text.trim().isEmpty ? null : _done(_c.text),
                    child: const Text('OK'),
                  ),
                ],
              ),
              if (_kind == 'room' && widget.group.isNotEmpty)
                TextButton.icon(
                  onPressed: () => _done(''),
                  icon: const Icon(Icons.clear),
                  label: const Text('Без кімнати'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Заголовок «МІТКИ 4 ›» — тап відкриває, де стоять мітки, і пошук нових.
class TagsTitle extends StatelessWidget {
  const TagsTitle({super.key, required this.title, required this.n, required this.onTap});
  final String title;
  final int n;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => InkWell(
    borderRadius: BorderRadius.circular(8),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 2, 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(title, style: _titleStyle),
          if (n > 0) Text('  $n', style: const TextStyle(color: kMuted, fontSize: 12)),
          const Icon(Icons.chevron_right, size: 18, color: kMuted),
        ],
      ),
    ),
  );
}

/// Тап по «Мітки» на Головній: де стоїть кожна мітка (тап — змінити), чи на зв'язку, і швидкий пошук нових.
Future<void> showTagsSetup(BuildContext context, Station st) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.75,
    minChildSize: 0.4,
    maxChildSize: 0.95,
    builder: (context, sc) => _TagsSetup(station: st, controller: sc),
  ),
);

class _TagsSetup extends StatefulWidget {
  const _TagsSetup({required this.station, required this.controller});
  final Station station;
  final ScrollController controller;
  @override
  State<_TagsSetup> createState() => _TagsSetupState();
}

class _TagsSetupState extends State<_TagsSetup> {
  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    TagStore.listen(); // поки відкрито — телефон теж слухає мітки поруч
  }

  @override
  void dispose() {
    TagStore.unlisten();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([TagStore.tags, TagStore.heard, TagStore.groupOrder, st]),
    builder: (context, _) {
      final all = TagStore.views(st, includeHidden: true);
      final nav = Navigator.of(context);
      final hasStation = st.connected && !st.offline;
      // за кімнатами, у тому ж порядку, що й на Головній
      final rooms = TagStore.groups().where((g) => all.any((v) => v.group == g)).toList();
      return ListView(
        controller: widget.controller,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          const Text('Мітки', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(
            all.isEmpty
                ? 'Мітка — маленький датчик на батарейці: у кімнаті, надворі чи як брелок.'
                : 'Торкніться мітки, щоб вибрати, де вона: кімната, надворі чи брелок.',
            style: const TextStyle(color: kMuted, fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () {
              nav.pop();
              openTagsSearch(nav.context, st);
            },
            icon: const Icon(Icons.bluetooth_searching),
            label: Text(hasStation ? 'Шукати нові мітки' : 'Шукати мітки поруч'),
          ),
          if (hasStation)
            TextButton.icon(
              onPressed: () {
                nav.pop();
                openTagsAdd(nav.context, st);
              },
              icon: const Icon(Icons.smartphone, size: 18),
              label: const Text('Додати лише на телефон, без станції'),
            ),
          for (final g in rooms) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
              child: Row(
                children: [
                  Icon(roomIcon(g), size: 16, color: kMuted),
                  const SizedBox(width: 8),
                  Text(
                    roomName(g),
                    style: const TextStyle(color: kMuted, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            Card(
              margin: EdgeInsets.zero,
              child: Column(children: [for (final v in all.where((v) => v.group == g)) _row(context, v)]),
            ),
          ],
          const SizedBox(height: 12),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.swap_vert, color: kAccent),
            title: const Text('Порядок і кімнати'),
            subtitle: const Text('Перетягнути, перейменувати кімнату, сховати з Головної'),
            onTap: () {
              nav.pop();
              openTagsManage(nav.context, st);
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.settings_outlined, color: kAccent),
            title: const Text('Налаштування міток'),
            subtitle: const Text('Що на картках, сповіщення, довідка про датчики'),
            onTap: () {
              nav.pop();
              openSettings(nav.context, st, initial: 'tags');
            },
          ),
        ],
      );
    },
  );

  Widget _row(BuildContext context, TagView v) {
    final lk = linkLook(v);
    // кімната вже в заголовку групи — у рядку лише тип (коли не кімната) і зв'язок
    final kind = v.carry && v.group != kCarryGroup
        ? 'брелок'
        : (v.kind == 'outdoor' && v.group != kOutdoorGroup ? 'надворі' : '');
    return ListTile(
      leading: Icon(
        v.carry ? Icons.key_outlined : (v.kind == 'outdoor' ? Icons.park_outlined : roomIcon(v.group)),
        color: v.meta.hidden ? kMuted : kAccent,
      ),
      title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Row(
        children: [
          Icon(lk.icon, size: 13, color: lk.color),
          const SizedBox(width: 4),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  if (kind.isNotEmpty) TextSpan(text: '$kind · '),
                  TextSpan(
                    text: lk.text,
                    style: TextStyle(color: lk.color),
                  ),
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: kMuted),
            ),
          ),
        ],
      ),
      trailing: const Icon(Icons.edit_location_alt_outlined, size: 20, color: kMuted),
      onTap: () => editTagPlace(context, st, v),
    );
  }
}
