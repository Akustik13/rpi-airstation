import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/tag_store.dart';
import '../station.dart';
import 'common.dart';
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
  _ => Icons.meeting_room_outlined,
};

String roomName(String g) => g.isEmpty ? 'Без кімнати' : g;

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
    final lvl = main == null || v.outdoor || v.group == 'Надворі' ? null : normLevel(main, vals[main]);
    final rest = keys.skip(1).map((k) => fmtParam(k, vals[k])).join(' · ');
    final room = showRoom && v.group.isNotEmpty && v.group != v.title;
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
          opacity: v.stale ? 0.6 : 1,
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
                    Icon(
                      v.station ? Icons.router_outlined : (v.via.isEmpty ? Icons.bluetooth_disabled : Icons.smartphone),
                      size: 12,
                      color: kMuted,
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        ageText(v.age),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, height: 1.3, color: v.stale ? kWarn : kMuted),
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
    padding: const EdgeInsets.fromLTRB(4, 8, 0, 2),
    child: Row(
      children: [
        Text(widget.page ? 'УСІ МІТКИ' : 'МІТКИ', style: _titleStyle),
        if (n > 0) Text('  $n', style: const TextStyle(color: kMuted, fontSize: 12)),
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
            tooltip: 'Додати мітку',
            icon: const Icon(Icons.add, size: 22),
            onPressed: () => openTagsAdd(context, st),
          ),
        PopupMenuButton<String>(
          tooltip: 'Ще',
          icon: const Icon(Icons.more_vert, size: 20),
          onSelected: (v) => switch (v) {
            'order' => openTagsManage(context, st),
            'all' => openTagsAll(context, st),
            'add' => openTagsAdd(context, st),
            _ => openSettings(context, st, initial: 'tags'),
          },
          itemBuilder: (_) => [
            if (widget.page)
              const PopupMenuItem(
                value: 'add',
                child: ListTile(leading: Icon(Icons.add), title: Text('Додати мітку')),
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
            onPressed: () => openTagsAdd(context, st),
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
                [roomName(v.group), if (v.via.isNotEmpty) v.via, ageText(v.age)].join(' · '),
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
                leading: Icon(roomIcon(m.group), color: kAccent),
                title: const Text('Кімната / група'),
                subtitle: Text(m.group.isEmpty ? 'не вибрано' : m.group),
                onTap: () async {
                  final g = await pickGroup(context, m.group);
                  final cur = TagStore.byMac(mac);
                  if (g != null && cur != null) await TagStore.update(cur.copy()..group = g);
                },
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

/// Вибір кімнати / групи: ваші, підказки, своя назва або «без кімнати». null — скасовано.
Future<String?> pickGroup(BuildContext context, String current) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _GroupPicker(current: current),
);

class _GroupPicker extends StatefulWidget {
  const _GroupPicker({required this.current});
  final String current;
  @override
  State<_GroupPicker> createState() => _GroupPickerState();
}

class _GroupPickerState extends State<_GroupPicker> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Widget _chip(String g) => ChoiceChip(
    avatar: Icon(roomIcon(g), size: 16),
    label: Text(g),
    selected: g == widget.current,
    onSelected: (_) => Navigator.pop(context, g),
  );

  @override
  Widget build(BuildContext context) {
    final mine = TagStore.groups(withEmpty: true).where((g) => g.isNotEmpty).toList();
    final hints = kRoomSuggestions.where((g) => !mine.contains(g)).toList();
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Кімната або група', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text(
              'Де стоїть мітка. Мітки однієї кімнати на Головній — разом.',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
            if (mine.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text('Ваші', style: TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final g in mine) _chip(g)]),
            ],
            const SizedBox(height: 12),
            const Text('Підказки', style: TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [for (final g in hints) _chip(g)]),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _c,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: const InputDecoration(hintText: 'Своя назва', isDense: true),
                    onSubmitted: (s) => s.trim().isEmpty ? null : Navigator.pop(context, s.trim()),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _c.text.trim().isEmpty ? null : Navigator.pop(context, _c.text.trim()),
                  child: const Text('OK'),
                ),
              ],
            ),
            if (widget.current.isNotEmpty)
              TextButton.icon(
                onPressed: () => Navigator.pop(context, ''),
                icon: const Icon(Icons.clear),
                label: const Text('Без кімнати'),
              ),
          ],
        ),
      ),
    );
  }
}
