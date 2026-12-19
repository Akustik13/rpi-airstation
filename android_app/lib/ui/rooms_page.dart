import 'package:material_ui/material_ui.dart';

import '../services/rooms.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'common.dart';
import 'room_cards.dart' show homeRoomIcon;

/// Що перетягують: станція або мітка.
class _Item {
  const _Item.station(this.title) : mac = null, kind = '';
  const _Item.tag(String this.mac, this.title, this.kind);
  final String? mac;
  final String title, kind;
  bool get isStation => mac == null;
}

/// «Кімнати дому»: де стоїть станція і кожна мітка. Затиснути значок і перетягнути в іншу кімнату
/// (або торкнутися — вибрати кімнату зі списку). Затиснути назву кімнати — перейменувати.
/// Кімната станції зберігається на станції (7.04+), місце мітки — як і раніше (телефон + станція).
class RoomsPage extends StatefulWidget {
  const RoomsPage({super.key, required this.station});
  final Station station;

  @override
  State<RoomsPage> createState() => _RoomsPageState();
}

class _RoomsPageState extends State<RoomsPage> {
  String? _hover;
  bool _busy = false;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    // демо для скріншотів: ?demo=1&page=rooms&add=1 — одразу «Нова кімната»
    if (st.isDemo && Uri.base.queryParameters['add'] == '1') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(milliseconds: 600), _addRoom));
    }
  }

  /// Кімната станції: з її стану, а без зв'язку — запам'ятована.
  String get _stRoom => st.state?['room'] is String ? st.state!['room'] as String : Rooms.stationRoom.value;

  String _placeOf(TagView v) => v.kind == 'carry'
      ? kCarryGroup
      : (v.kind == 'outdoor' && (v.group.isEmpty || v.group == kOutdoorGroup) ? kOutdoorGroup : v.group);

  List<String> _names(List<TagView> views) {
    final out = <String>[];
    void add(String g) {
      if (!out.any((e) => e.toLowerCase() == g.toLowerCase())) out.add(g);
    }

    if (_stRoom.isNotEmpty) add(_stRoom);
    for (final g in TagStore.groups(withEmpty: true)) {
      if (g.isNotEmpty && g != kCarryGroup) add(g);
    }
    for (final v in views) {
      final p = _placeOf(v);
      if (p.isNotEmpty && p != kCarryGroup) add(p);
    }
    add(kOutdoorGroup);
    if (views.any((v) => v.kind == 'carry')) add(kCarryGroup);
    if (_stRoom.isEmpty || views.any((v) => _placeOf(v).isEmpty)) add('');
    return out;
  }

  Future<void> _move(_Item it, String room) async {
    if (_busy) return;
    final msg = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      if (it.isStation) {
        if (room == kOutdoorGroup || room == kCarryGroup) {
          msg.showSnackBar(const SnackBar(content: Text('Станція стоїть у кімнаті — виберіть кімнату')));
          return;
        }
        final err = await Rooms.setStationRoom(st, room);
        msg.showSnackBar(SnackBar(content: Text(err ?? (room.isEmpty ? 'Кімнату станції знято' : 'Станція: $room'))));
      } else {
        final kind = kindAfterMove(room, it.kind);
        final saved = await TagStore.setPlace(st, it.mac!, group: room == kCarryGroup ? kCarryGroup : room, kind: kind);
        msg.showSnackBar(SnackBar(content: Text(saved.text(placeName(room, kind)))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Назва кімнати: нова — з готових одним дотиком або своя; перейменування — лише своя.
  Future<String?> _askName(String cur, {Iterable<String> taken = const [], bool indoorOnly = false}) async {
    final c = TextEditingController(text: cur);
    final free = cur.isEmpty ? Rooms.freePresets(taken, indoorOnly: indoorOnly) : const <String>[];
    final s = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(cur.isEmpty ? 'Нова кімната' : 'Назва кімнати'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (free.isNotEmpty) ...[
                PresetRooms(names: free, onPick: (n) => Navigator.pop(ctx, n)),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: c,
                autofocus: free.isEmpty,
                maxLength: 24,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: free.isEmpty ? 'Наприклад: Кухня, Дитяча, Кабінет' : 'Або своя назва',
                ),
                onSubmitted: (x) => Navigator.pop(ctx, x),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
    final t = s?.trim().split(RegExp(r'\s+')).join(' ');
    return t == null || t.isEmpty ? null : t;
  }

  Future<void> _addRoom([String? name]) async {
    final n = name ?? await _askName('', taken: _names(TagStore.views(st)));
    if (n != null) await TagStore.addGroup(n);
  }

  Future<void> _rename(String from) async {
    if (from.isEmpty || from == kOutdoorGroup || from == kCarryGroup) return;
    final to = await _askName(from);
    if (to == null || to == from) return;
    await TagStore.renameGroup(from, to);
    if (Rooms.same(_stRoom, from)) await _move(const _Item.station(''), to);
  }

  Future<void> _pick(_Item it, List<String> names) async {
    final room = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Де ${it.isStation ? 'станція' : 'мітка'} «${it.title}»?',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            for (final n in names)
              if (!(it.isStation && (n == kOutdoorGroup || n == kCarryGroup)))
                ListTile(
                  leading: Icon(n == kCarryGroup ? Icons.key_outlined : homeRoomIcon(n)),
                  title: Text(n.isEmpty ? (it.isStation ? 'Не задано' : 'Без кімнати') : n),
                  onTap: () => Navigator.pop(ctx, n),
                ),
            if (Rooms.freePresets(names, indoorOnly: it.isStation) case final free when free.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: PresetRooms(names: free, onPick: (n) => Navigator.pop(ctx, n)),
              ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Своя назва…'),
              onTap: () async {
                final n = await _askName('', taken: names, indoorOnly: it.isStation);
                if (ctx.mounted) Navigator.pop(ctx, n);
              },
            ),
          ],
        ),
      ),
    );
    if (room != null) await _move(it, room);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([st, TagStore.tags, TagStore.groupOrder, Rooms.stationRoom]),
    builder: (context, _) {
      final views = TagStore.views(st);
      final names = _names(views);
      final hasStation = st.state != null;
      final canRoom = Rooms.supported(st);
      return Scaffold(
        appBar: AppBar(
          title: const Text('Кімнати дому'),
          actions: [IconButton(tooltip: 'Нова кімната', icon: const Icon(Icons.add), onPressed: _addRoom)],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            const Text(
              'Станція — одне з джерел дому, як мітка. Затисніть значок і перетягніть в іншу кімнату '
              'або торкніться, щоб вибрати. Затисніть назву кімнати — перейменувати.',
              style: TextStyle(color: kMuted, fontSize: 13),
            ),
            if (hasStation && !canRoom) ...[
              const SizedBox(height: 8),
              Card(
                color: kWarn.withValues(alpha: 0.12),
                child: const ListTile(
                  leading: Icon(Icons.system_update_alt, color: kWarn),
                  title: Text('Оновіть станцію до 7.04'),
                  subtitle: Text('Тоді їй можна задати кімнату. Мітки переносити можна вже зараз.'),
                ),
              ),
            ],
            const SizedBox(height: 8),
            for (final n in names) _room(n, names, views, hasStation),
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            if (Rooms.freePresets(names) case final free when free.isNotEmpty) ...[
              const SectionTitle('Додати кімнату'),
              PresetRooms(names: free, onPick: _addRoom, custom: () => _addRoom()),
            ],
          ],
        ),
      );
    },
  );

  Widget _room(String name, List<String> names, List<TagView> views, bool hasStation) {
    final items = [
      if (hasStation && (name.isEmpty ? _stRoom.isEmpty : Rooms.same(_stRoom, name)))
        _Item.station('${st.state?['name'] ?? 'Станція'}'),
      for (final v in views)
        if (_placeOf(v).toLowerCase() == name.toLowerCase()) _Item.tag(v.mac, v.title, v.kind),
    ];
    final title = name.isEmpty ? 'Без кімнати' : name;
    final hot = _hover == name;
    return DragTarget<_Item>(
      onWillAcceptWithDetails: (d) {
        final ok = !(d.data.isStation && (name == kOutdoorGroup || name == kCarryGroup));
        if (ok) setState(() => _hover = name);
        return ok;
      },
      onLeave: (_) => setState(() => _hover = null),
      onAcceptWithDetails: (d) {
        setState(() => _hover = null);
        _move(d.data, name);
      },
      builder: (context, _, _) => Card(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: hot ? kAccent : Colors.transparent, width: 2),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onLongPress: () => _rename(name),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(name == kCarryGroup ? Icons.key_outlined : homeRoomIcon(name), size: 20, color: kAccent),
                      const SizedBox(width: 8),
                      Expanded(child: Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                      if (items.isEmpty) const Text('порожньо', style: TextStyle(color: kMuted, fontSize: 12)),
                    ],
                  ),
                ),
              ),
              if (items.isEmpty)
                Text(hot ? 'Відпустіть тут' : 'Перетягніть сюди станцію чи мітку',
                    style: const TextStyle(color: kMuted, fontSize: 12))
              else
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [for (final it in items) _chip(it, names)],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(_Item it, List<String> names) {
    final pending = !it.isStation && TagStore.isPending(it.mac!);
    final icon = it.isStation
        ? Icons.router_outlined
        : switch (it.kind) {
            'carry' => Icons.key_outlined,
            'outdoor' => Icons.park_outlined,
            _ => Icons.sensors,
          };
    final label = '${it.isStation ? 'Станція' : 'Мітка'}: ${it.title}${pending ? ' · чекає' : ''}';
    Widget chip({bool ghost = false}) => Opacity(
      opacity: ghost ? 0.35 : 1,
      child: ActionChip(
        avatar: Icon(icon, size: 18, color: it.isStation ? kCyan : kGood),
        label: Text(label),
        onPressed: () => _pick(it, names),
      ),
    );
    return LongPressDraggable<_Item>(
      data: it,
      delay: const Duration(milliseconds: 250),
      feedback: Material(color: Colors.transparent, child: chip()),
      childWhenDragging: chip(ghost: true),
      child: chip(),
    );
  }
}

/// Готові кімнати значками: дотик — вибрати; [custom] — ще й «Своя…».
class PresetRooms extends StatelessWidget {
  const PresetRooms({super.key, required this.names, required this.onPick, this.custom});
  final List<String> names;
  final ValueChanged<String> onPick;
  final VoidCallback? custom;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final n in names)
        ActionChip(
          avatar: Icon(homeRoomIcon(n), size: 18, color: kAccent),
          label: Text(n),
          onPressed: () => onPick(n),
        ),
      if (custom != null)
        ActionChip(avatar: const Icon(Icons.edit_outlined, size: 18), label: const Text('Своя…'), onPressed: custom),
    ],
  );
}
