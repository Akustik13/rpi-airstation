import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/home_layout.dart';
import '../services/app_mode.dart';
import '../services/feels.dart';
import '../services/tag_stats.dart';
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

/// «Спальня · станція · щойно»; місце пропускаємо, якщо воно повторює назву мітки.
String placeWhoText(TagView v) => v.place == v.title ? v.whoText : '${placeText(v)} · ${v.whoText}';

/// Як показати зв'язок мітки: значок (хто її чує — станція чи телефон), колір, текст «хто чує · коли»
/// і чи пригасити дані. Брелок, якого немає поруч, — спокійно сірим; мітка в кімнаті, що пропала, — помаранчевим.
({IconData icon, Color color, String text, bool dim}) linkLook(TagView v) {
  final src = v.fromStation ? Icons.router_outlined : (v.via.isEmpty ? Icons.bluetooth_disabled : Icons.smartphone);
  if (v.age == null) return (icon: Icons.bluetooth_disabled, color: kMuted, text: v.whoText, dim: true);
  return switch (v.link) {
    'lost' when v.carry => (icon: Icons.directions_walk, color: kMuted, text: v.whoText, dim: true),
    'lost' => (icon: Icons.link_off, color: kLost, text: v.whoText, dim: true),
    'gaps' => (icon: src, color: kWarn, text: v.whoText, dim: false),
    _ when v.stationLost && !v.carry => (icon: Icons.smartphone, color: kWarn, text: v.whoText, dim: false),
    _ => (icon: src, color: kMuted, text: v.whoText, dim: false),
  };
}

/// Колір значка «хто чує»: зелений — чує зараз, жовтий — з пропусками, сірий — не чує;
/// помаранчевий — той, хто мав би чути (станція для прив'язаної мітки), загубив її.
Color whoColor(TagView v, {required bool station}) {
  if (!station && v.phoneSearching) return kAccent; // телефон щойно почав шукати
  final hears = station ? v.stationHears : v.phoneHears;
  final state = station ? v.stationState : v.phoneState;
  if (hears) return state == 'gaps' ? kWarn : kGood;
  final main = station || !v.station; // мітку без станції слухає лише телефон
  return main && !v.carry && v.age != null ? kLost : kMuted;
}

/// Хто чує мітку — двома значками: станція (лише коли мітка до неї прив'язана) і телефон.
class TagWho extends StatelessWidget {
  const TagWho(this.v, {super.key, this.size = 12});
  final TagView v;
  final double size;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (v.station) Icon(Icons.router_outlined, size: size, color: whoColor(v, station: true)),
      Icon(Icons.smartphone, size: size, color: whoColor(v, station: false)),
    ],
  );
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

/// Кольори «↑ макс» і «↓ мін» на картці мітки.
const kMaxColor = Color(0xFFFB923C), kMinColor = Color(0xFF60A5FA);

/// Значок параметра мітки для другорядних значень на картці.
IconData paramIcon(String key) => switch (key) {
  'temperature' || 'dewpoint' => Icons.thermostat,
  'humidity' => Icons.water_drop_outlined,
  'pressure' => Icons.speed,
  'battery' => Icons.battery_std,
  'voltage' => Icons.bolt,
  'co2' => Icons.co2,
  'tvoc' || 'gas_resistance' || 'eco2' => Icons.air,
  'iaq' => Icons.eco_outlined,
  'iaq_cal' => Icons.hourglass_bottom,
  'pm2_5' || 'pm10' => Icons.grain,
  'illuminance' => Icons.light_mode_outlined,
  'feels' => Icons.accessibility_new,
  _ => Icons.circle_outlined,
};

/// Значок місця мітки: кімната (ліжко, кухня…), надворі чи брелок.
IconData placeIcon(TagView v) => v.kind == 'room' ? roomIcon(v.group) : kindIcon(v.kind);

/// Колір смужки стану на картці: зелена — на зв'язку, жовта — пропуски або станція не чує, помаранчева —
/// ніхто не чує, сіра — брелок не поруч чи ще немає даних, блакитна — телефон щойно почав шукати.
Color tagStateColor(TagView v) {
  if (v.phoneSearching) return kAccent;
  if (v.age == null) return kMuted;
  return switch (v.link) {
    'lost' => v.carry ? kMuted : kLost,
    'gaps' => kWarn,
    _ => v.stationLost && !v.carry ? kWarn : kGood,
  };
}

/// Сигнал мітки стовпчиками, як у телефоні: чотири риски, яскраві — скільки є (тап — дБм).
class SignalBars extends StatelessWidget {
  const SignalBars(this.rssi, {super.key, this.color = kGood, this.height = 12});
  final int? rssi;
  final Color color;
  final double height;

  @override
  Widget build(BuildContext context) {
    final lv = signalLevel(rssi);
    return Tooltip(
      message: signalText(rssi),
      child: SizedBox(
        height: height,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            for (var i = 0; i < 4; i++)
              Container(
                width: 3,
                height: height * (i + 1) / 4,
                margin: const EdgeInsets.only(left: 1.5),
                decoration: BoxDecoration(
                  color: i < lv ? color : kMuted.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Картка мітки: смужка стану ліворуч; значок місця, назва й сигнал; головне значення великим (колір зони
/// комфорту), ще 1–2 зі значками; хто чує й коли. Давні дані — сірим (видно, але зрозуміло, що старі).
class TagCard extends StatelessWidget {
  const TagCard({
    super.key,
    required this.view,
    this.onTap,
    this.highlight = false,
    this.showRoom = false,
    this.wide = false,
  });
  final TagView view;
  final VoidCallback? onTap;
  final bool highlight;

  /// Підписати кімнату під назвою (коли кімнати не розділені заголовками).
  final bool showRoom;

  /// На всю ширину (мітка одна в ряду): поруч із головним — ще до трьох значень.
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final v = view;
    final vals = v.values;
    final keys = wide ? v.shownUpTo(4) : v.shown;
    final main = keys.isEmpty ? null : keys.first;
    final lk = linkLook(v);
    final old = lk.dim;
    // зони комфорту — лише для приміщень і свіжих даних
    final lvl = old || main == null || v.kind != 'room' ? null : normLevel(main, vals[main]);
    final room = showRoom && v.group.isNotEmpty && v.group != v.title;
    final wait = TagStore.isPending(v.mac);
    final rssi = v.hearRssi;
    final valColor = old ? kMuted : null;
    // біля головного значення: макс / мін / середнє за 24 год (з сервера); надворі — «відчувається як»
    final ex = v.meta.extras;
    final day = main == null ? null : TagStats.day.value['${v.mac}|$main'];
    final hi = day != null && ex.contains('max'), lo = day != null && ex.contains('min');
    final avg = day != null && ex.contains('avg');
    final feels = ex.contains('feels') ? v.feels : null;
    final more = [if (feels != null) 'feels', ...keys.skip(1)];
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: highlight ? const BorderSide(color: kAccent, width: 2) : BorderSide.none,
      ),
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            Positioned(left: 0, top: 0, bottom: 0, width: 4, child: ColoredBox(color: tagStateColor(v))),
            Padding(
              padding: const EdgeInsets.fromLTRB(13, 10, 10, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(placeIcon(v), size: 15, color: kMuted),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          v.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (wait)
                        Tooltip(
                          message: 'Нове місце ${TagStore.pendingText(v.mac)}',
                          child: const Padding(
                            padding: EdgeInsets.only(left: 4),
                            child: Icon(Icons.schedule_send, size: 15, color: kWarn),
                          ),
                        ),
                      if (v.lowBattery)
                        const Padding(
                          padding: EdgeInsets.only(left: 4),
                          child: Icon(Icons.battery_alert, size: 15, color: kBad),
                        ),
                      if (TagStore.swapOf(v.mac) case final sw?)
                        Tooltip(
                          message: 'Датчик замінено: ${sw.from} → ${sw.to}',
                          child: const Padding(
                            padding: EdgeInsets.only(left: 4),
                            child: Icon(Icons.swap_horiz, size: 15, color: kAccent),
                          ),
                        ),
                      if (rssi != null)
                        Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: SignalBars(rssi, color: v.link == 'gaps' ? kWarn : kGood),
                        ),
                    ],
                  ),
                  if (room)
                    Padding(
                      padding: const EdgeInsets.only(left: 20),
                      child: Text(
                        wait ? '${v.group} · ${TagStore.pendingText(v.mac)}' : v.group,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: wait ? kWarn : kMuted, fontSize: 11, height: 1.3),
                      ),
                    ),
                  const Spacer(),
                  Row(
                    children: [
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            main == null ? '—' : fmtParam(main, vals[main]),
                            style: TextStyle(
                              fontSize: 28,
                              height: 1.12,
                              fontWeight: FontWeight.w600,
                              color: lvl == null || lvl == 0 ? valColor : normColors[lvl],
                            ),
                          ),
                        ),
                      ),
                      if (hi || lo || avg) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (hi || lo)
                                  Text.rich(
                                    TextSpan(
                                      children: [
                                        if (hi)
                                          TextSpan(
                                            text: '↑${fmtParam(main!, day.max)}',
                                            style: TextStyle(color: old ? kMuted : kMaxColor),
                                          ),
                                        if (hi && lo) const TextSpan(text: '  '),
                                        if (lo)
                                          TextSpan(
                                            text: '↓${fmtParam(main!, day.min)}',
                                            style: TextStyle(color: old ? kMuted : kMinColor),
                                          ),
                                      ],
                                    ),
                                    style: const TextStyle(fontSize: 11.5, height: 1.25),
                                  ),
                                if (avg)
                                  Text(
                                    '⌀${fmtParam(main!, day.mean)}',
                                    style: const TextStyle(fontSize: 11.5, height: 1.25, color: kMuted),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (more.isNotEmpty)
                    Text.rich(
                      TextSpan(
                        children: [
                          for (final (i, k) in more.indexed) ...[
                            if (i > 0) const TextSpan(text: '   '),
                            WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 2),
                                child: Icon(paramIcon(k), size: 12, color: kMuted),
                              ),
                            ),
                            TextSpan(text: k == 'feels' ? 'відчув. ${fmtParam(k, feels)}' : fmtParam(k, vals[k])),
                          ],
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, height: 1.3, color: valColor),
                    ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      TagWho(v),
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
          ],
        ),
      ),
    );
  }
}

/// Підказка: телефону треба слухати мітки (станція якихось не чує), а Bluetooth на ньому вимкнено.
class TagsBtOffNote extends StatelessWidget {
  const TagsBtOffNote({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: TagStore.btOff,
    builder: (context, off, _) => !off
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                const Icon(Icons.bluetooth_disabled, size: 16, color: kMuted),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'Bluetooth на телефоні вимкнено — мітки поруч з вами телефон не чує',
                    style: TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
                TextButton(onPressed: TagStore.turnOnBt, child: const Text('Увімкнути')),
              ],
            ),
          ),
  );
}

/// Поки Головна на екрані, телефон слухає мітки весь час (навіть коли розділ міток нижче, за краєм екрана):
/// картки показують і те, що чує телефон, а пошук не вмикається-вимикається щоразу, як станція то чує, то ні
/// (Android гальмує часті запуски пошуку). Згорнутий додаток не слухає.
class TagsEar extends StatefulWidget {
  const TagsEar({super.key, required this.station, required this.child});
  final Station station;
  final Widget child;

  @override
  State<TagsEar> createState() => _TagsEarState();
}

class _TagsEarState extends State<TagsEar> {
  bool _on = false;
  late final Listenable _l = Listenable.merge([widget.station, TagStore.tags]);

  @override
  void initState() {
    super.initState();
    _l.addListener(_check);
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  void _check() {
    if (!mounted) return;
    final st = widget.station;
    final need = AppMode.showTags(st) && TagStore.tags.value.any((t) => !t.hidden);
    if (need == _on) return;
    _on = need;
    need ? TagStore.listen() : TagStore.unlisten();
  }

  @override
  void dispose() {
    _l.removeListener(_check);
    if (_on) TagStore.unlisten();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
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

  /// Телефон слухає ефір, коли є мітки, яких станція зараз не чує (або це окрема сторінка міток).
  void _syncListen(List<TagView> views) {
    final need = widget.page || TagStore.phoneNeeded(st, views);
    if (need == _listening) return;
    _listening = need;
    need ? TagStore.listen() : TagStore.unlisten();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      TagStore.tags,
      TagStore.heard,
      TagStore.groupOrder,
      TagStore.collapsed,
      TagStats.day,
      OutdoorWind.now,
    ]),
    builder: (context, _) {
      final all = TagStore.views(st, includeHidden: widget.all);
      _syncListen(all);
      // мін / макс за добу для карток (раз на 10 хв) і вітер для «відчувається» надворі
      TagStats.want(all);
      if (all.any((v) => v.kind == 'outdoor')) OutdoorWind.refresh();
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
        const TagsBtOffNote(),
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
    child: LayoutBuilder(builder: (context, c) => _headerRow(context, n, narrow: c.maxWidth < 320)),
  );

  Widget _headerRow(BuildContext context, int n, {required bool narrow}) => Row(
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
      // пошук нових міток — на видноті, підписаною кнопкою (на окремій сторінці — кнопка внизу)
      if (!widget.page) TagsSearchButton(station: st, narrow: narrow),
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
              child: ListTile(leading: Icon(Icons.bluetooth_searching), title: Text('Шукати нові мітки')),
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
      // 2 колонки, на широкому екрані (планшет, телефон боком) — 3
      final n = c.maxWidth >= 600 ? 3 : 2;
      final w = (c.maxWidth - 10 * (n - 1)) / n;
      // більший шрифт у телефоні — вища картка
      final h = kTagCardH * max(1.0, MediaQuery.textScalerOf(context).scale(14) / 14);
      // мітка сама в останньому ряду (чи взагалі одна) — на всю ширину, без порожнього місця поруч
      final lone = items.length % n == 1 ? items.last : null;
      final grid = lone == null ? items : items.sublist(0, items.length - 1);
      Widget tag(TagView v, Size size) => _DragTag(
        key: ValueKey(v.mac),
        view: v,
        showRoom: showRoom,
        size: size,
        onTap: () => openTag(context, st, v.mac),
        onMenu: () => showTagMenu(context, st, v.mac),
        onDrop: (from) => _moveTo(from, v),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (grid.isNotEmpty)
            GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: n,
                mainAxisSpacing: 10,
                crossAxisSpacing: 10,
                mainAxisExtent: h,
              ),
              children: [for (final v in grid) tag(v, Size(w, h))],
            ),
          if (lone != null) ...[
            if (grid.isNotEmpty) const SizedBox(height: 10),
            SizedBox(height: h, child: tag(lone, Size(c.maxWidth, h))),
          ],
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

  /// Картка на всю ширину (одна в ряду) — більше значень.
  bool get wide => size.width >= 300;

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
              child: TagCard(view: v, highlight: true, showRoom: widget.showRoom, wide: widget.wide),
            ),
          ),
        ),
        childWhenDragging: Opacity(
          opacity: 0.25,
          child: TagCard(view: v, showRoom: widget.showRoom, wide: widget.wide),
        ),
        onDragStarted: () {
          final box = context.findRenderObject() as RenderBox?;
          _origin = box?.localToGlobal(Offset.zero);
        },
        onDragEnd: (d) {
          final o = _origin;
          if (!d.wasAccepted && o != null && (d.offset - o).distance < 24) widget.onMenu();
        },
        child: TagCard(
          view: v,
          onTap: widget.onTap,
          highlight: cand.isNotEmpty,
          showRoom: widget.showRoom,
          wide: widget.wide,
        ),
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
              Row(
                children: [
                  TagWho(v, size: 14),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(placeWhoText(v), style: const TextStyle(color: kMuted, fontSize: 12)),
                  ),
                ],
              ),
              // на Головній «Дім» плитки не перетягуються — порядок і кімнати там у «Кімнатах дому»
              if (HomeLayout.layout.value != 'rooms') ...[
                const SizedBox(height: 6),
                const Text(
                  'Порада: затисніть картку і ведіть — так змінюється порядок і кімната.',
                  style: TextStyle(color: kMuted, fontSize: 11.5),
                ),
              ],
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
                  m.group.isEmpty && m.kind.isEmpty
                      ? 'не вибрано — кімната, надворі чи брелок'
                      : (TagStore.isPending(mac) ? '${placeText(v)} · ${TagStore.pendingText(mac)}' : placeText(v)),
                  style: TagStore.isPending(mac) ? const TextStyle(color: kWarn) : null,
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
              const SizedBox(height: 12),
              const Text(
                'Біля головного значення — за останні 24 год (з історії на сервері)',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (k, t) in [
                    ('max', '↑ макс'),
                    ('min', '↓ мін'),
                    ('avg', '⌀ середнє'),
                    if (v.kind == 'outdoor') ('feels', 'відчувається як'),
                  ])
                    FilterChip(
                      label: Text(t),
                      selected: m.extras.contains(k),
                      onSelected: (on) {
                        final l = List.of(m.extras)..remove(k);
                        if (on) l.add(k);
                        TagStore.update(m.copy()..extra = l);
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

/// «Де ця мітка?»: кімната, надворі чи брелок. Зберігається завжди — на телефоні одразу, а прив'язана мітка ще й
/// на станції (тоді однаково на всіх телефонах, на сайті й на екрані станції). Станції немає на зв'язку чи вона не
/// прийняла — зміна чекає в черзі (на картці «чекає на станцію») і дійде сама. Що сталося — короткою плашкою.
/// true — місце вибрали (і збережено).
Future<bool> editTagPlace(BuildContext context, Station st, TagView v) =>
    editTagPlaceOf(context, st, v.mac, group: v.group, kind: v.kind, title: v.title);

/// Те саме за MAC (сторінка пошуку й прив'язки міток, одразу після прив'язки).
Future<bool> editTagPlaceOf(
  BuildContext context,
  Station st,
  String mac, {
  String? group,
  String? kind,
  String? title,
}) async {
  final m = mac.toUpperCase();
  final v = TagStore.view(st, m);
  final ext = TagStore.stationExt(st)[m];
  final r = await pickPlace(
    context,
    group: group ?? v?.group ?? '',
    kind: kind ?? v?.kind ?? (ext?['kind'] as String? ?? 'room'),
    title: title ?? v?.title ?? (ext?['name'] is String && '${ext!['name']}'.isNotEmpty ? '${ext['name']}' : m),
  );
  if (r == null || !context.mounted) return false;
  final nav = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final res = await TagStore.setPlace(st, m, group: r.$1, kind: r.$2);
  final canBind = res.outcome == PlaceOutcome.notBound && st.connected && !st.offline;
  messenger.showSnackBar(
    SnackBar(
      content: Text(res.text(placeName(r.$1, r.$2))),
      duration: Duration(seconds: res.outcome == PlaceOutcome.station ? 3 : 7),
      action: canBind ? SnackBarAction(label: 'Прив\'язати', onPressed: () => openTagsSearch(nav.context, st)) : null,
    ),
  );
  return true;
}

/// Підказки місць надворі.
const kOutdoorSuggestions = ['Надворі', 'Балкон', 'Теплиця', 'Двір', 'Дача'];

/// Вибір місця мітки: спершу що це — у кімнаті, надворі чи брелок, — потім кімната / місце
/// (ваші, підказки, своя назва). Повертає (кімната, призначення) або null — скасовано.
Future<(String, String)?> pickPlace(
  BuildContext context, {
  required String group,
  required String kind,
  String? title,
}) => showModalBottomSheet<(String, String)>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => _PlacePicker(group: group, kind: kind, title: title),
);

class _PlacePicker extends StatefulWidget {
  const _PlacePicker({required this.group, required this.kind, this.title});
  final String group, kind;

  /// Назва мітки під заголовком.
  final String? title;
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
            const Text('Де ця мітка?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            if (widget.title != null) Text(widget.title!, style: const TextStyle(color: kMuted, fontSize: 12)),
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

/// «Шукати» нові мітки — підписана кнопка в заголовку «МІТКИ»; на вузькому екрані — лише значок.
class TagsSearchButton extends StatelessWidget {
  const TagsSearchButton({super.key, required this.station, this.narrow = false});
  final Station station;
  final bool narrow;

  @override
  Widget build(BuildContext context) => narrow
      ? IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: 'Шукати нові мітки',
          icon: const Icon(Icons.bluetooth_searching, size: 20, color: kAccent),
          onPressed: () => openTagsSearch(context, station),
        )
      : TextButton.icon(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: () => openTagsSearch(context, station),
          icon: const Icon(Icons.bluetooth_searching, size: 18),
          label: const Text('Шукати'),
        );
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
    final wait = TagStore.isPending(v.mac);
    return ListTile(
      leading: Icon(
        v.carry ? Icons.key_outlined : (v.kind == 'outdoor' ? Icons.park_outlined : roomIcon(v.group)),
        color: v.meta.hidden ? kMuted : kAccent,
      ),
      title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Row(
        children: [
          TagWho(v, size: 13),
          const SizedBox(width: 4),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  if (wait)
                    TextSpan(
                      text: '${TagStore.pendingText(v.mac)} · ',
                      style: const TextStyle(color: kWarn),
                    ),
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

/// Мітки в шапці Головної, біля значків зв'язку: кожна — своїм значком місця, як на картці (ліжко, ванна,
/// ялинка, ключ). Зелений — на зв'язку, сірий — зараз ніхто не чує.
/// Перед мітками — хто їх чує: значок станції, далі телефона (ті, що чує лише він); тихі — в кінці.
/// Вузько — без значків станції й телефона; зовсім вузько — числа замість значків.
class TagsHeaderBadge extends StatelessWidget {
  const TagsHeaderBadge({super.key, required this.station, this.maxIcons = 4});
  final Station station;

  /// Скільки значків у групі, далі — «+N».
  final int maxIcons;

  static const _src = 12.0, _tag = 15.0, _gap = 2.0, _groupGap = 6.0, _more = 22.0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([TagStore.tags, TagStore.heard, station]),
    builder: (context, _) => _badge(context),
  );

  Widget _badge(BuildContext context) {
    final all = TagStore.views(station);
    if (all.isEmpty) return const SizedBox.shrink();
    final (s, p, q) = tagGroupsNow(all);
    final groups = [
      if (s.isNotEmpty) (src: Icons.router_outlined, color: kGood, tags: s),
      if (p.isNotEmpty) (src: Icons.smartphone, color: kGood, tags: p),
      if (q.isNotEmpty) (src: null, color: kMuted, tags: q),
    ];
    Widget text(String t, Color c) => Padding(
      padding: const EdgeInsets.only(left: _gap),
      child: Text(
        t,
        style: TextStyle(fontSize: 12, color: c, height: 1, fontWeight: FontWeight.w600),
      ),
    );
    List<Widget> icons(List<TagView> l, Color c) => [
      for (final v in l.take(maxIcons))
        Padding(
          padding: const EdgeInsets.only(left: _gap),
          child: Icon(placeIcon(v), size: _tag, color: c),
        ),
      if (l.length > maxIcons) text('+${l.length - maxIcons}', c),
    ];
    double width({required bool src}) => groups.fold(4.0, (a, g) {
      final n = g.tags.length;
      final head = src && g.src != null ? _src : 0.0;
      return a + head + min(n, maxIcons) * (_tag + _gap) + (n > maxIcons ? _more : 0) + _groupGap;
    });
    return Semantics(
      label: 'Мітки: на зв\'язку ${s.length + p.length} з ${all.length}',
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => showTagsNow(context, station),
        child: LayoutBuilder(
          builder: (context, c) {
            final src = c.maxWidth >= width(src: true);
            final counts = c.maxWidth < width(src: false);
            return FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 3, 0, 3),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final g in groups)
                      Padding(
                        padding: const EdgeInsets.only(right: _groupGap),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (counts) ...[
                              Icon(g.src ?? Icons.sell_outlined, size: 13, color: g.color),
                              text('${g.tags.length}', g.color),
                            ] else ...[
                              if (src && g.src != null) Icon(g.src, size: _src, color: g.color),
                              ...icons(g.tags, g.color),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Мітки за тим, хто їх чує зараз: (чує станція, чує лише телефон, тихо — ніхто не чує).
(List<TagView>, List<TagView>, List<TagView>) tagGroupsNow(List<TagView> all) => (
  [
    for (final v in all)
      if (v.stationHears) v,
  ],
  [
    for (final v in all)
      if (!v.stationHears && v.phoneHears) v,
  ],
  [
    for (final v in all)
      if (!v.stationHears && !v.phoneHears) v,
  ],
);

/// «Мітки зараз»: хто кого чує — станція, лише телефон чи ніхто; тап — мітка. Внизу — пошук нових.
Future<void> showTagsNow(BuildContext context, Station st) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (_) => DraggableScrollableSheet(
    expand: false,
    initialChildSize: 0.6,
    maxChildSize: 0.92,
    builder: (_, c) => _TagsNow(station: st, controller: c),
  ),
);

class _TagsNow extends StatefulWidget {
  const _TagsNow({required this.station, required this.controller});
  final Station station;
  final ScrollController controller;
  @override
  State<_TagsNow> createState() => _TagsNowState();
}

class _TagsNowState extends State<_TagsNow> {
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
    listenable: Listenable.merge([TagStore.tags, TagStore.heard, widget.station]),
    builder: (context, _) {
      final st = widget.station;
      final all = TagStore.views(st, includeHidden: true);
      final (s, p, q) = tagGroupsNow(all);
      final nav = Navigator.of(context);
      Widget title(IconData i, Color c, String t, int n) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 4),
        child: Row(
          children: [
            Icon(i, size: 16, color: c),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                t,
                style: const TextStyle(color: kMuted, fontWeight: FontWeight.w600),
              ),
            ),
            Text('$n', style: const TextStyle(color: kMuted)),
          ],
        ),
      );
      Widget rows(List<TagView> l) => Card(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            for (final v in l)
              ListTile(
                dense: true,
                leading: TagWho(v, size: 16),
                title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  placeWhoText(v),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: linkLook(v).color, fontSize: 12),
                ),
                trailing: TagStore.isPending(v.mac) ? const Icon(Icons.schedule_send, size: 18, color: kWarn) : null,
                onTap: () {
                  nav.pop();
                  openTag(nav.context, st, v.mac);
                },
              ),
          ],
        ),
      );
      return ListView(
        controller: widget.controller,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        children: [
          const Text('Мітки зараз', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(
            all.isEmpty
                ? 'Ще немає міток.'
                : 'На зв\'язку ${s.length + p.length} з ${all.length}. Значки біля мітки — хто її чує: '
                      'станція і телефон (зелений — чує, сірий — ні).',
            style: const TextStyle(color: kMuted, fontSize: 12.5),
          ),
          if (s.isNotEmpty) ...[title(Icons.router_outlined, kGood, 'Чує станція', s.length), rows(s)],
          if (p.isNotEmpty) ...[title(Icons.smartphone, kGood, 'Чує лише телефон', p.length), rows(p)],
          if (q.isNotEmpty) ...[title(Icons.sell_outlined, kMuted, 'Тихо — зараз їх ніхто не чує', q.length), rows(q)],
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () {
              nav.pop();
              openTagsSearch(nav.context, st);
            },
            icon: const Icon(Icons.bluetooth_searching),
            label: const Text('Шукати нові мітки'),
          ),
          TextButton.icon(
            onPressed: () {
              nav.pop();
              openTagsAll(nav.context, st);
            },
            icon: const Icon(Icons.grid_view, size: 18),
            label: const Text('Усі мітки'),
          ),
        ],
      );
    },
  );
}
