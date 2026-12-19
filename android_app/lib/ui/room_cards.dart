import 'package:material_ui/material_ui.dart';

import '../services/rooms.dart';
import '../services/tag_last.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'common.dart';
import 'rooms_page.dart';
import 'tags_pages.dart';
import 'tags_ui.dart';

/// Головна у вигляді «Кімнати»: підсумок дому (за найгіршою кімнатою), далі картка кожної кімнати.
/// Кімната бере найточніше з усього, що в ній є (станція + мітки). Торкнутися — що в кімнаті,
/// затиснути — «Кімнати дому» (що де стоїть, перетягування).
List<Widget> roomsHome(BuildContext context, Station st, {bool preview = false}) => [
  // перебудувати, коли з сервера прийшли останні значення мітки, яку зараз не чути
  ListenableBuilder(
    listenable: Listenable.merge([TagLast.version, TagStore.tags, TagStore.heard, Rooms.stationRoom]),
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: _roomsHome(context, st, preview: preview),
    ),
  ),
];

List<Widget> _roomsHome(BuildContext context, Station st, {bool preview = false}) {
  final rooms = Rooms.build([st]);
  return [
    HomeSummaryCard(rooms: rooms, onTap: preview ? null : () => openRooms(context, st)),
    const SizedBox(height: 8),
    if (rooms.isEmpty)
      Card(
        child: ListTile(
          leading: const Icon(Icons.meeting_room_outlined),
          title: const Text('Ще немає кімнат'),
          subtitle: const Text('Задайте, де стоїть станція, і додайте мітки'),
          onTap: preview ? null : () => openRooms(context, st),
        ),
      ),
    for (final r in rooms)
      RoomCard(
        key: ValueKey('room/${r.title}'),
        room: r,
        // одна мітка в кімнаті — одразу її сторінка (значення, історія, графіки); інакше — що в кімнаті
        onTap: preview
            ? null
            : () => r.onlyTag != null ? openTag(context, st, r.onlyTag!.mac) : openRoom(context, st, r.title),
        onLongPress: preview ? null : () => openRooms(context, st),
      ),
    if (!preview)
      Align(
        child: TextButton.icon(
          onPressed: () => openRooms(context, st),
          icon: const Icon(Icons.edit_location_alt_outlined, size: 18),
          label: const Text('Що в якій кімнаті'),
        ),
      ),
  ];
}

Future<void> openRooms(BuildContext context, Station st) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => RoomsPage(station: st)));

Future<void> openRoom(BuildContext context, Station st, String title) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => RoomPage(station: st, title: title)));

IconData roomIconOf(Room r) => r.carry ? Icons.key_outlined : homeRoomIcon(r.name);

/// Значок кімнати (ті самі, що в мітках, і ще кілька для готових кімнат).
IconData homeRoomIcon(String name) => switch (name.toLowerCase()) {
  'коридор' || 'передпокій' => Icons.door_front_door_outlined,
  'комора' => Icons.inventory_2_outlined,
  'майстерня' => Icons.handyman_outlined,
  _ => roomIcon(name),
};

/// «Дім»: найгірша кімната каже, що робити.
class HomeSummaryCard extends StatelessWidget {
  const HomeSummaryCard({super.key, required this.rooms, this.onTap});
  final List<Room> rooms;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final w = Rooms.worst(rooms);
    final lvl = w?.$1;
    final c = lvl == null ? kMuted : normColors[lvl];
    final title = switch (lvl) {
      null => 'Дім: даних ще немає',
      0 => 'Дім: усе в нормі',
      1 => 'Дім: є на що звернути увагу',
      _ => 'Дім: потрібна дія',
    };
    final n = rooms.where((r) => !r.carry && r.anyFresh).length;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: c.withValues(alpha: 0.18), shape: BoxShape.circle),
                child: Icon(lvl == null || lvl == 0 ? Icons.home_outlined : Icons.priority_high, color: c),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: lvl == null ? null : c)),
                    const SizedBox(height: 2),
                    Text(
                      w == null || w.$1 == 0 ? 'Кімнат на зв\'язку: $n' : Rooms.advice(w.$1, w.$2, w.$3),
                      style: const TextStyle(color: kMuted, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Картка кімнати: назва, звідки дані (станція / мітки), головні показники кольором норми.
class RoomCard extends StatelessWidget {
  const RoomCard({super.key, required this.room, this.onTap, this.onLongPress});
  final Room room;
  final VoidCallback? onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final r = room;
    final w = r.worst;
    final edge = w == null || w.$1 == 0 ? null : normColors[w.$1];
    final keys = [
      for (final k in Rooms.keys)
        if (r.best.containsKey(k)) k,
    ];
    final stale = !r.anyFresh;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: edge == null ? BorderSide.none : BorderSide(color: edge.withValues(alpha: 0.6)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(roomIconOf(r), size: 20, color: stale ? kMuted : kAccent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      r.title,
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: stale ? kMuted : null),
                    ),
                  ),
                  ...[for (final s in r.sources.take(4)) SourceDot(source: s)],
                  if (r.sources.length > 4) Text(' +${r.sources.length - 4}', style: const TextStyle(color: kMuted, fontSize: 12)),
                ],
              ),
              const SizedBox(height: 6),
              if (keys.isEmpty)
                Text(
                  r.sources.any((s) => !s.isStation) ? 'немає даних — мітку зараз не чути' : 'немає даних',
                  style: const TextStyle(color: kMuted),
                )
              else
                // один рядок: до п'яти показників рівними стовпчиками
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final k in keys) Expanded(child: _Val(k: k, v: r.best[k]!, judge: r.judged.contains(k))),
                    for (var i = keys.length; i < 4; i++) const Spacer(),
                  ],
                ),
              // зараз ніхто не чує: показані останні відомі значення — коли вони були
              if (stale && keys.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('останні дані ${ageText(r.lastAge)}', style: const TextStyle(color: kMuted, fontSize: 12)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Val extends StatelessWidget {
  const _Val({required this.k, required this.v, required this.judge});
  final String k;
  final (num, RoomSource) v;
  final bool judge;

  @override
  Widget build(BuildContext context) {
    final fresh = v.$2.fresh;
    final lvl = judge && fresh ? normLevel(k, v.$1) : null;
    final c = !fresh ? kMuted : (lvl == null || lvl == 0 ? null : normColors[lvl]);
    final m = metricByKey(k);
    final climate = k == 'temperature' || k == 'humidity';
    // клімат — з одиницею у значенні (21.9°, 41%), решта — одиниця в підписі (CO₂ ppm)
    final val = climate ? fmtParam(k, v.$1) : (m?.fmt(v.$1) ?? '${v.$1}');
    final label = switch (k) {
      'temperature' => 'темп.',
      'humidity' => 'вологість',
      'pm2_5' => 'PM2.5 мкг',
      _ => '${m?.label ?? paramName(k).$1}${m == null || m.unit.isEmpty ? '' : ' ${m.unit}'}',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(val, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, color: c)),
        ),
        Text(label, maxLines: 1, overflow: TextOverflow.fade, softWrap: false, style: const TextStyle(color: kMuted, fontSize: 11)),
      ],
    );
  }
}

/// Значок джерела: станція або мітка; сіра — даних зараз немає.
class SourceDot extends StatelessWidget {
  const SourceDot({super.key, required this.source});
  final RoomSource source;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: '${source.isStation ? 'Станція' : 'Мітка'} «${source.title}»${source.fresh ? '' : ' — немає даних'}',
    child: Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Icon(
        source.isStation ? Icons.router_outlined : (source.tag?.carry == true ? Icons.key_outlined : Icons.sensors),
        size: 16,
        color: source.fresh ? (source.isStation ? kCyan : kGood) : kMuted,
      ),
    ),
  );
}

/// Одна кімната: кожне джерело з усіма своїми значеннями.
class RoomPage extends StatelessWidget {
  const RoomPage({super.key, required this.station, required this.title});
  final Station station;
  final String title;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([station, TagStore.tags, TagStore.heard, Rooms.stationRoom, TagLast.version]),
    builder: (context, _) {
      final r = Rooms.build([station]).where((x) => x.title == title).firstOrNull;
      return Scaffold(
        appBar: AppBar(
          title: Text(title),
          actions: [
            IconButton(
              tooltip: 'Що в якій кімнаті',
              icon: const Icon(Icons.edit_location_alt_outlined),
              onPressed: () => openRooms(context, station),
            ),
          ],
        ),
        body: r == null
            ? const Center(child: Text('У цій кімнаті вже нічого немає', style: TextStyle(color: kMuted)))
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  RoomCard(room: r),
                  const SizedBox(height: 8),
                  const SectionTitle('Звідки дані'),
                  for (final s in r.sources) _SourceTile(station: station, room: r, source: s),
                  const SizedBox(height: 8),
                  const Text(
                    'На картці кімнати — найточніше з усього: CO₂, VOC і пил — зі станції, '
                    'температура й вологість — зі станції, а без неї — з найсвіжішої мітки.',
                    style: TextStyle(color: kMuted, fontSize: 12.5),
                  ),
                ],
              ),
      );
    },
  );
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({required this.station, required this.room, required this.source});
  final Station station;
  final Room room;
  final RoomSource source;

  @override
  Widget build(BuildContext context) {
    final s = source;
    final used = [
      for (final e in room.best.entries)
        if (identical(e.value.$2, s) && Rooms.keys.contains(e.key)) metricByKey(e.key)?.label ?? paramName(e.key).$1,
    ];
    final vals = [
      for (final k in [...Rooms.keys, 'pressure', 'pm1_0', 'pm10', 'nox_index', 'battery'])
        if (s.values[k] != null) '${metricByKey(k)?.label ?? paramName(k).$1} ${fmtParam(k, s.values[k])}',
    ];
    return Card(
      child: ListTile(
        leading: Icon(s.isStation ? Icons.router_outlined : Icons.sensors, color: s.fresh ? (s.isStation ? kCyan : kGood) : kMuted),
        title: Text('${s.isStation ? 'Станція' : 'Мітка'} «${s.title}»'),
        subtitle: Text(
          [
            if (!s.fresh) s.isStation ? 'станція не на зв\'язку' : (s.tag?.linkText ?? 'немає даних'),
            if (s.fresh && !s.isStation) ageText(s.age),
            if (vals.isNotEmpty) vals.join(' · '),
            if (used.isNotEmpty) 'на картці: ${used.join(', ')}',
          ].join('\n'),
        ),
        isThreeLine: true,
        onTap: s.tag == null ? null : () => openTag(context, station, s.tag!.mac),
      ),
    );
  }
}
