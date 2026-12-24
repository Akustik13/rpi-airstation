import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/air_sensor.dart';
import '../services/app_mode.dart';
import '../services/connector.dart';
import '../services/diary.dart';
import '../services/feels.dart';
import '../services/home_layout.dart';
import '../services/rooms.dart';
import '../services/tag_last.dart';
import '../services/tag_stats.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'app_drawer.dart';
import 'chart.dart';
import 'common.dart';
import 'connect_page.dart';
import 'diary_page.dart';
import 'ext_sensor_page.dart';
import 'home_layouts.dart';
import 'room_cards.dart' show openRooms;
import 'sensor_help_page.dart';
import 'tag_trends.dart';
import 'settings_home.dart';
import 'station_sensor_page.dart';
import 'tags_ui.dart';

void openTag(BuildContext context, Station st, String mac) => Navigator.of(context).push(
  MaterialPageRoute(
    builder: (_) => TagPage(station: st, mac: mac),
  ),
);

void openTagsAdd(BuildContext context, Station st) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TagsAddPage(station: st)));

/// «Шукати нові мітки»: є станція — її пошук і прив'язка (мітку слухатиме станція цілодобово),
/// без станції — телефон сам шукає мітки поруч.
void openTagsSearch(BuildContext context, Station st) {
  if (st.connected && !st.offline && !st.isDemo) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => ExtSensorPage(station: st)));
  } else {
    openTagsAdd(context, st);
  }
}

void openTagsManage(BuildContext context, Station st) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => TagsManagePage(station: st)));

void openTagsAll(BuildContext context, Station st, {String? room}) => Navigator.of(context).push(
  MaterialPageRoute(
    builder: (_) => TagsAllPage(station: st, room: room),
  ),
);

/// Налаштування самої мітки (період, потужність, батарея, журнал): прив'язана до станції — через станцію (вона сама
/// з'єднується з міткою, телефон поруч не потрібен), інакше — сторінка датчиків, де телефон шукає мітки поруч.
void openTagSettings(BuildContext context, Station st, String? mac) {
  final v = mac == null ? null : TagStore.view(st, mac);
  final h = mac == null ? null : TagStore.heard.value[mac.toUpperCase()];
  final phoneHears = h?.device != null && DateTime.now().difference(h!.seen) < const Duration(minutes: 10);
  if (v != null && ((v.station && st.connected && !st.offline && !st.stationOffline) || phoneHears)) {
    ExtSensorPage.openTag(context, st, v.mac);
  } else {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => ExtSensorPage(station: st)));
  }
}

/// Налаштування: вкладки Станція · Мітки · Додаток.
Route<void> settingsRoute(Station st, String? initial) => MaterialPageRoute(
  builder: (_) => Scaffold(
    appBar: AppBar(title: const Text('Налаштування')),
    body: ListenableBuilder(
      listenable: st,
      builder: (_, _) => SettingsHome(station: st, initial: initial),
    ),
  ),
);

void openSettings(BuildContext context, Station st, {String? initial}) =>
    Navigator.of(context).push(settingsRoute(st, initial));

/// Мітки в порядку показу: кімнати за порядком, усередині — як у списку.
List<String> orderedMacs() => [
  for (final g in TagStore.groups(withEmpty: true))
    for (final t in TagStore.tags.value)
      if (t.group == g) t.mac,
];

/// Станція серед датчиків: її сторінка гортається поряд зі сторінками міток.
const kStationSensor = '@station';

/// Кімната станції (як вона сама каже, інакше збережена на телефоні); '' — не задано.
String stationRoomOf(Station st) => st.state?['room'] is String ? st.state!['room'] as String : Rooms.stationRoom.value;

/// Датчики в порядку гортання: мітки — як [orderedMacs], станція — у своїй кімнаті перед її мітками
/// (кімната без міток чи не задана — першою). Лише мітки (станції немає) — самі мітки.
List<String> sensorOrder(Station st) {
  final macs = orderedMacs();
  if (st.state == null || AppMode.tagsOnly(st)) return macs;
  final room = stationRoomOf(st).toLowerCase();
  final groups = {for (final t in TagStore.tags.value) t.mac: t.group.toLowerCase()};
  final i = room.isEmpty ? -1 : macs.indexWhere((m) => groups[m] == room);
  return [...macs]..insert(max(0, i), kStationSensor);
}

/// Службові значення мітки (про сам пристрій, а не про повітря): на її сторінці вони внизу, у «Пристрій».
const tagTechKeys = {'battery', 'voltage', 'iaq_cal', 'iaq_acc', 'gas_resistance'};

/// «Зв'язок і подробиці» на сторінці датчика: розгорнуто чи ні (пам'ятається; демо `&dev=1` — розгорнуто).
class TagDevFold {
  static final open = ValueNotifier<bool>(false);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    if (Uri.base.queryParameters['dev'] == '1') {
      open.value = true;
      return;
    }
    try {
      open.value = (await SharedPreferences.getInstance()).getBool('tag_dev_open') ?? false;
    } catch (_) {}
  }

  static Future<void> set(bool v) async {
    open.value = v;
    try {
      await (await SharedPreferences.getInstance()).setBool('tag_dev_open', v);
    } catch (_) {}
  }
}

/// Показник мітки для графіка. Надворі в температури, «відчувається» й вологості — вуличні зони (ключ `…_out`):
/// кімнатний «комфорт 19–25 °C» і «норма вологості 30–60 %» там нічого не кажуть.
Metric tagMetric(String k, {bool outdoor = false}) {
  final (n, u) = paramName(k);
  final m = metricByKey(k);
  if (outdoor && (k == 'temperature' || k == 'feels' || k == 'humidity' || k == 'dewpoint')) {
    return Metric(
      '${k}_out',
      n,
      u,
      m?.icon ?? Icons.thermostat,
      Group.climate,
      k == 'feels' ? const Color(0xFFF472B6) : (m?.line ?? kAccent),
      digits: m?.digits ?? 1,
    );
  }
  if (k == 'feels') return Metric(k, n, u, Icons.accessibility_new, Group.climate, const Color(0xFFF472B6));
  return m ??
      Metric(k, n, u, Icons.sensors, Group.climate, kAccent, digits: k == 'voltage' ? 2 : (k == 'battery' ? 0 : 1));
}

/// Зона відчуття надворі для температури чи «відчувається»: (рівень, слово); null — не надворі чи не температура.
(int, String)? outdoorZone(TagView v, String k, num? x) {
  if (x == null || v.kind != 'outdoor' || (k != 'temperature' && k != 'feels')) return null;
  final b = bandOf('feels_out', x);
  return b == null ? null : (b.$3, bandName('feels_out', b.$3));
}

// ───────────────────────────── Мітка: дані ─────────────────────────────

/// Дані одного датчика: мітки або станції ([kStationSensor]). Свайп уліво / вправо чи смужка вгорі — сусідні
/// датчики; на кожній сторінці лише показники цього датчика, а зв'язок, батарея й інше про сам пристрій — унизу.
class TagPage extends StatefulWidget {
  const TagPage({super.key, required this.station, required this.mac});
  final Station station;

  /// З якого датчика почати: MAC мітки або [kStationSensor].
  final String mac;
  @override
  State<TagPage> createState() => _TagPageState();
}

class _TagPageState extends State<TagPage> {
  late String _mac = widget.mac == kStationSensor ? kStationSensor : widget.mac.toUpperCase();
  late final PageController _pc;

  @override
  void initState() {
    super.initState();
    _pc = PageController(initialPage: max(0, sensorOrder(widget.station).indexOf(_mac)));
    TagDevFold.load();
    TagStore.listen();
    OutdoorWind.refresh(); // вітер для «відчувається як» надворі
    TagFw.refresh().then((_) => mounted ? setState(() {}) : null); // новіша прошивка мітки на GitHub
    TagCfgCache.load().then((_) => mounted ? setState(() {}) : null);
  }

  @override
  void dispose() {
    _pc.dispose();
    TagStore.unlisten();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      TagStore.tags,
      TagStore.heard,
      TagStore.sent,
      TagStore.swaps,
      OutdoorWind.now,
      TagLast.version,
      widget.station,
    ]),
    builder: (context, _) {
      final st = widget.station;
      final macs = sensorOrder(st);
      final isSt = _mac == kStationSensor;
      final v = isSt ? null : TagStore.view(st, _mac);
      final i = macs.indexOf(_mac);
      if ((!isSt && v == null) || i < 0) {
        return Scaffold(
          appBar: AppBar(),
          body: Center(
            child: Text(isSt ? 'Станції немає' : 'Мітку прибрано', style: const TextStyle(color: kMuted)),
          ),
        );
      }
      // список змінився (мітку додали, станція з'явилась) — сторінка лишається на тому самому датчику
      if (_pc.hasClients && (_pc.page ?? i).round() != i) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_pc.hasClients && mounted) _pc.jumpToPage(macs.indexOf(_mac).clamp(0, macs.length - 1));
        });
      }
      final room = isSt ? stationRoomOf(st) : v!.group;
      return Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(isSt ? '${st.state?['name'] ?? 'Станція'}' : v!.title),
              Text(
                '${isSt ? (room.isEmpty ? 'станція' : 'станція · $room') : roomName(room)}'
                '${macs.length > 1 ? ' · ${i + 1} з ${macs.length}' : ''}',
                style: const TextStyle(fontSize: 12, color: kMuted),
              ),
            ],
          ),
          actions: isSt
              ? [
                  IconButton(
                    tooltip: 'Кімната станції',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => openRooms(context, st),
                  ),
                  IconButton(
                    tooltip: 'Налаштування станції',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => openSettings(context, st, initial: 'station'),
                  ),
                ]
              : [
                  IconButton(
                    tooltip: 'Назва, кімната, картка',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: () => showTagMenu(context, st, _mac),
                  ),
                  IconButton(
                    tooltip: 'Налаштування мітки',
                    icon: const Icon(Icons.settings_outlined),
                    onPressed: () => openTagSettings(context, st, _mac),
                  ),
                ],
          bottom: macs.length > 1
              ? _SensorStrip(
                  station: st,
                  ids: macs,
                  current: _mac,
                  onPick: (j) => _pc.animateToPage(j, duration: const Duration(milliseconds: 300), curve: Curves.easeOut),
                )
              : null,
        ),
        body: PageView.builder(
          controller: _pc,
          itemCount: macs.length,
          onPageChanged: (i) => setState(() => _mac = macs[i]),
          itemBuilder: (_, i) => macs[i] == kStationSensor
              ? StationSensorBody(key: const ValueKey(kStationSensor), station: st)
              : _TagBody(key: ValueKey(macs[i]), station: st, mac: macs[i]),
        ),
      );
    },
  );
}

/// Смужка датчиків під заголовком: де який стоїть, поточний підсвічено, дотик — перейти.
class _SensorStrip extends StatelessWidget implements PreferredSizeWidget {
  const _SensorStrip({required this.station, required this.ids, required this.current, required this.onPick});
  final Station station;
  final List<String> ids;
  final String current;
  final ValueChanged<int> onPick;

  @override
  Size get preferredSize => const Size.fromHeight(62);

  @override
  Widget build(BuildContext context) {
    final views = {for (final id in ids) id: id == kStationSensor ? null : TagStore.view(station, id)};
    final stRoom = stationRoomOf(station);
    // підпис — кімната; кілька датчиків в одній кімнаті — їхні назви
    String place(String id) {
      if (id == kStationSensor) return stRoom.isEmpty ? 'Станція' : stRoom;
      final v = views[id];
      if (v == null) return '';
      return v.carry ? kCarryGroup : (v.group.isNotEmpty ? v.group : v.title);
    }

    final count = <String, int>{};
    for (final id in ids) {
      count.update(place(id).toLowerCase(), (n) => n + 1, ifAbsent: () => 1);
    }
    String label(String id) {
      if ((count[place(id).toLowerCase()] ?? 0) < 2) return place(id);
      return id == kStationSensor ? 'Станція' : (views[id]?.title ?? '');
    }

    // значок зелений — датчик на зв'язку, сірий — мовчить (як на Головній)
    bool on(String id) => id == kStationSensor
        ? station.connected && !station.stationOffline
        : (views[id] != null && !views[id]!.stale);

    IconData icon(String id) {
      if (id == kStationSensor) return stRoom.isEmpty ? Icons.router_outlined : roomIcon(stRoom);
      final v = views[id];
      return v == null ? Icons.sensors : (v.carry ? Icons.key_outlined : roomIcon(v.group.isEmpty ? v.place : v.group));
    }

    return SizedBox(
      height: 62,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
        children: [
          for (final (j, id) in ids.indexed)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Material(
                color: id == current ? kAccent.withValues(alpha: 0.14) : Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: id == current ? kAccent : Colors.transparent, width: 1.2),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onPick(j),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 56),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            icon(id),
                            size: 20,
                            color: on(id) ? kGood : const Color(0xFF5E6B80),
                            semanticLabel: on(id) ? 'на зв’язку' : 'мовчить',
                          ),
                          const SizedBox(height: 3),
                          Text(
                            label(id),
                            style: TextStyle(fontSize: 11, color: id == current ? Colors.white : kMuted),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TagBody extends StatefulWidget {
  const _TagBody({super.key, required this.station, required this.mac});
  final Station station;
  final String mac;
  @override
  State<_TagBody> createState() => _TagBodyState();
}

class _TagBodyState extends State<_TagBody> {
  String? _key;
  final _histKey = GlobalKey(); // плитка «Зараз» торкнута — прокрутити до її графіка
  final _devKey = GlobalKey(); // дотик по верхньому рядку — розгорнути «Зв'язок і подробиці»
  int _hours = 24;
  List<List<double>>? _pts;
  bool _loading = false, _noServer = false;
  String? _err;

  Station get st => widget.station;
  bool get _demo => st.isDemo;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final v = TagStore.view(st, widget.mac);
      if (v != null) TagLast.want(v, params: _params);
      _load();
    });
  }

  /// Що мітка міряє — з її опису на станції (state.ext[].params).
  List<String>? get _params =>
      (TagStore.stationExt(st)[widget.mac.toUpperCase()]?['params'] as List?)?.map((e) => '$e').toList();

  List<String> _keys(TagView v) {
    // зараз і раніше нічого не відомо (мітку не чути) — історію все одно можна взяти з сервера
    final vals = v.values.isNotEmpty ? v.values.keys.toList() : TagLast.keysFor(v, params: _params);
    final l = [...tagPriority.where(vals.contains), ...vals.where((k) => !tagPriority.contains(k))];
    // надворі — ще «відчувається як» (з температури, вологості й вітру), одразу за температурою
    if (v.feels != null) l.insert(l.contains('temperature') ? l.indexOf('temperature') + 1 : 0, 'feels');
    return l;
  }

  /// Значення для плитки: «відчувається» рахуємо, решта — як прийшло.
  num? _val(TagView v, String k) => k == 'feels' ? v.feels : v.values[k];

  Future<void> _load() async {
    final v = TagStore.view(st, widget.mac);
    if (v == null || !mounted) return;
    final keys = _keys(v);
    final meas = keys.where((k) => !tagTechKeys.contains(k)).toList();
    if (_key == null || !keys.contains(_key)) _key = meas.isNotEmpty ? meas.first : (keys.isEmpty ? null : keys.first);
    if (_key == null) return;
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final k = _key!;
      final now = DateTime.now();
      final pts = _demo
          ? _demoPts(v, k)
          : (k == 'feels'
                ? [
                    for (final r in await TagStats.rows(v, k, now.subtract(Duration(hours: _hours)), now, 240))
                      [r[0], r[1]],
                  ]
                : await TagStore.hubHistory(v, k, hours: _hours));
      _noServer = !_demo && await Connector.savedCloud() == null;
      if (mounted) setState(() => _pts = pts);
    } catch (e) {
      if (mounted) {
        setState(() {
          _pts = [];
          _err = '$e'.replaceFirst('Exception: ', '');
        });
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  List<List<double>> _demoPts(TagView v, String k) {
    final now = DateTime.now().millisecondsSinceEpoch / 1000;
    final base = (_val(v, k) ?? 20).toDouble();
    final amp = switch (k) {
      'temperature' || 'feels' => 2.5,
      'humidity' => 7.0,
      _ => max(1.0, base * 0.04),
    };
    return [
      for (var i = 0; i < 96; i++)
        [now - (95 - i) * _hours * 3600 / 96, base + amp * sin(i / 9 - 1.2) - amp * 0.3 * cos(i / 3.7)],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final v = TagStore.view(st, widget.mac);
    if (v == null) return const SizedBox.shrink();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _top(v),
        SectionTitle(v.stale && v.values.isNotEmpty ? 'Останні дані · ${ageText(v.age)}' : 'Зараз'),
        // немає зв'язку — значення давні: пригашені, як сірі значення на екрані станції
        Opacity(opacity: v.stale ? 0.55 : 1, child: _values(v)),
        SectionTitle('Історія', key: _histKey),
        _history(v),
        if (_key != null) ...[SectionTitle('Підсумки · ${paramName(_key!).$1}'), TagTrends(view: v, paramKey: _key!)],
        // про сам пристрій — окремо, під даними: батарея, хто чує, датчик, прошивка
        SectionTitle('Пристрій', key: _devKey),
        _battery(v),
        const SizedBox(height: 10),
        _device(context, v),
      ],
    );
  }

  /// Вибрати показник для графіка й прокрутити до нього (плитки «Зараз», службові рядки в «Пристрій»).
  void _show(String k) {
    setState(() => _key = k);
    _load();
    final c = _histKey.currentContext;
    if (c != null) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
  }

  /// Розгорнути «Зв'язок і подробиці» й прокрутити до них.
  void _openDevice() {
    TagDevFold.set(true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _devKey.currentContext;
      if (c != null) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 350), curve: Curves.easeOut);
    });
  }

  /// Хто чує, одним рядком: «на зв'язку · чує станція · щойно», «ніхто не чує · 40 хв», «не поруч · 2 год».
  String _stateText(TagView v) {
    final s = v.stationHears, p = v.phoneHears;
    if (!s && !p) return v.whoText;
    return 'на зв\'язку · ${s && p ? 'чують' : 'чує'} ${v.whoText}';
  }

  /// Коротко про батарею для верхнього рядка: «≈ 18 міс.» або «99%».
  String? _battShort(TagView v) {
    final e = _battEst(v);
    if (e.days >= 0) return BattInfo.daysText(e.days);
    final p = v.values['battery'];
    return p == null ? null : '${p.round()}%';
  }

  /// Верх сторінки: чи свіжі дані і що з цим робити. Подробиці зв'язку — внизу, у «Пристрій» (дотик — туди).
  Widget _top(TagView v) {
    final advice = v.linkAdvice;
    final wait = TagStore.isPending(v.mac);
    final live = st.connected && !st.offline && !st.stationOffline;
    final swap = TagStore.swapOf(v.mac);
    final batt = _battShort(v);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: _openDevice,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 9,
                    height: 9,
                    decoration: BoxDecoration(color: linkColor(v.link, carry: v.carry), shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 9),
                  Expanded(child: Text(_stateText(v), style: const TextStyle(fontSize: 13))),
                  if (batt != null) ...[
                    const SizedBox(width: 8),
                    Icon(
                      v.lowBattery ? Icons.battery_alert : Icons.battery_std,
                      size: 16,
                      color: v.lowBattery ? kBad : kMuted,
                    ),
                    const SizedBox(width: 2),
                    Text(batt, style: TextStyle(color: v.lowBattery ? kBad : kMuted, fontSize: 12)),
                  ],
                ],
              ),
              if (wait) ...[
                const SizedBox(height: 8),
                _note(
                  Icons.schedule_send,
                  kWarn,
                  live
                      ? 'Нове місце ${TagStore.pendingText(v.mac)}: збережено на телефоні, станція його ще не прийняла. '
                            'Передам сам, або натисніть «Надіслати».'
                      : 'Нове місце ${TagStore.pendingText(v.mac)}: збережено на телефоні. Станції зараз немає на '
                            'зв\'язку — передам, щойно з\'явиться.',
                ),
                if (live)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () async {
                        final m = ScaffoldMessenger.of(context);
                        final err = await TagStore.retryPending(st, only: v.mac);
                        m.showSnackBar(
                          SnackBar(
                            content: Text(
                              err == null
                                  ? 'Станція прийняла: ${placeText(v)}'
                                  : (err == 'not_bound'
                                        ? 'Станція не знає цю мітку — прив\'яжіть її, і місце передам'
                                        : 'Станція не відповіла — спробую ще, коли вона буде на зв\'язку'),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.send, size: 18),
                      label: const Text('Надіслати'),
                    ),
                  ),
              ],
              // датчик на мітці замінили — телефон це помітив і прибрав старі значення
              if (swap != null) ...[
                const SizedBox(height: 8),
                _note(
                  Icons.swap_horiz,
                  kAccent,
                  'Датчик замінено (${sinceText(swap.at)}): ${swap.from} → ${swap.to}. '
                  'Показую лише те, що міряє новий датчик.',
                ),
              ],
              // дані давні чи з пропусками — сказати одразу, бо від цього залежить, чи вірити цифрам нижче
              if (advice.isNotEmpty && v.link != 'ok') ...[
                const SizedBox(height: 8),
                _note(
                  v.carry ? Icons.directions_walk : (v.stale ? Icons.link_off : Icons.info_outline),
                  v.carry ? kMuted : (v.stale ? kLost : kWarn),
                  advice,
                ),
              ],
              if (v.lowBattery) ...[
                const SizedBox(height: 8),
                _note(Icons.battery_alert, kBad, 'Батарея сідає — варто замінити батарейку.'),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Хто чує мітку: станція й телефон окремо, і хто передає її дані на сервер.
  List<Widget> _whoRows(TagView v) {
    final advice = v.linkAdvice;
    final live = st.connected && !st.offline && !st.stationOffline;
    // станція вміє мітки (є state.ext), а ця мітка до неї не прив'язана
    final unbound = !v.station && st.state?['ext'] is List;
    final seen = PhoneSeen.of(v.mac);
    final sent = TagStore.sent.value[v.mac];
    return [
      const Text('Хто чує мітку', style: TextStyle(color: kMuted, fontSize: 12)),
      const SizedBox(height: 2),
      // станція рахує свій зв'язок, телефон — свій; кожен може чути або ні
      if (v.station)
        _linkRow(
          Icons.router_outlined,
          'Станція',
          v.stationState ?? 'lost',
          [
            TagView.stateLine(v.stationState ?? 'lost', v.stationAge, carry: v.carry, miss: v.stationMiss),
            if (v.stationHears && v.stationRssi != null) signalText(v.stationRssi),
          ].join(' · '),
          v.carry,
        )
      else if (unbound)
        _linkRow(
          Icons.router_outlined,
          'Станція',
          'none',
          'не прив\'язана — збирає дані лише телефон, поки він поруч',
          v.carry,
          action: live ? ('Прив\'язати', () => openTagsSearch(context, st)) : null,
        ),
      _linkRow(
        Icons.smartphone,
        'Телефон',
        v.phoneHears ? v.phoneState! : 'none',
        v.phoneHears
            ? ['чує зараз', if (v.phoneRssi != null) signalText(v.phoneRssi)].join(' · ')
            : v.phoneSearching
            ? 'шукає мітку поруч…'
            : (seen != null
                  ? 'не чує · востаннє ${sinceText(DateTime.fromMillisecondsSinceEpoch(seen.$1 * 1000))}'
                  : 'не чує'),
        v.carry,
      ),
      // станція мітку не чує, а телефон чує — він сам передає її дані на сервер (історія без дірок)
      if (sent != null && DateTime.now().difference(sent).inMinutes < 10)
        _linkRow(
          Icons.cloud_upload_outlined,
          'Сервер',
          'ok',
          'дані передає телефон · ${ageText(max(0, DateTime.now().difference(sent).inSeconds))}',
          v.carry,
        ),
      // дані свіжі, але є що пояснити (станція не чує, а телефон чує) — давні дані пояснює верхній рядок
      if (advice.isNotEmpty && v.link == 'ok') ...[
        const SizedBox(height: 8),
        _note(v.carry ? Icons.directions_walk : Icons.info_outline, v.carry ? kMuted : kWarn, advice),
      ],
    ];
  }

  Widget _linkRow(IconData icon, String who, String state, String text, bool carry, {(String, VoidCallback)? action}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: linkColor(state, carry: carry),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Icon(icon, size: 15, color: kMuted),
            const SizedBox(width: 6),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: '$who: ',
                      style: const TextStyle(color: kMuted),
                    ),
                    TextSpan(text: text),
                  ],
                ),
                style: const TextStyle(fontSize: 13),
              ),
            ),
            if (action != null)
              TextButton(
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                onPressed: action.$2,
                child: Text(action.$1),
              ),
          ],
        ),
      );

  Widget _note(IconData i, Color c, String t) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(i, size: 18, color: c),
      const SizedBox(width: 8),
      Expanded(child: Text(t, style: const TextStyle(fontSize: 13))),
    ],
  );

  Widget _values(TagView v) {
    // лише вимірювання: батарея, напруга, калібрування — про сам пристрій, вони внизу
    final keys = v.values.isEmpty ? const <String>[] : _keys(v).where((k) => !tagTechKeys.contains(k)).toList();
    if (keys.isEmpty) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('Даних ще немає', style: TextStyle(color: kMuted)),
        ),
      );
    }
    final indoor = v.kind == 'room'; // зони комфорту — лише для кімнат
    return LayoutBuilder(
      builder: (context, c) {
        final w = (c.maxWidth - 10) / 2;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final k in keys)
              SizedBox(
                width: w,
                child: Card(
                  margin: EdgeInsets.zero,
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _show(k),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  paramName(k).$1,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(color: kMuted, fontSize: 12),
                                ),
                              ),
                              // торкніться — графік цього значення нижче
                              Icon(Icons.show_chart, size: 14, color: _key == k ? kAccent : kMuted),
                            ],
                          ),
                          const SizedBox(height: 2),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(
                              fmtParam(k, _val(v, k)),
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w600,
                                color: () {
                                  final z = outdoorZone(v, k, _val(v, k));
                                  if (z != null) return z.$1 == 0 ? null : bandColor(z.$1);
                                  final l = indoor ? normLevel(k, v.values[k]) : null;
                                  return l == null || l == 0 ? null : normColors[l];
                                }(),
                              ),
                            ),
                          ),
                          // надворі: як це відчувається (зони UTCI), а для «відчувається» — ще й вітер
                          if (outdoorZone(v, k, _val(v, k)) case final z?)
                            Text(
                              k == 'feels'
                                  ? '${z.$2} · ${OutdoorWind.now.value == null ? 'без вітру' : 'вітер ${OutdoorWind.now.value!.round()} км/год'}'
                                  : z.$2,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: z.$1 == 0 ? kMuted : bandColor(z.$1), fontSize: 11.5),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  /// Прогноз батарейки: на скільки вистачить при теперішніх налаштуваннях, або чого для прогнозу бракує.
  BattEstimate _battEst(TagView v) {
    final batt = v.info['batt'] is Map ? v.info['batt'] as Map : null;
    final cfg = v.info['cfg'] is Map ? v.info['cfg'] as Map : TagCfgCache.of(v.mac);
    final volts = v.values['voltage'];
    return BattEstimate.of(
      batt: batt,
      cfg: cfg,
      sensor: v.info['sensor']?.toString(),
      fw: v.info['fw'] == null ? null : fwNum('${v.info['fw']}'),
      pct: v.values['battery'],
      mv: volts is num ? (volts < 10 ? volts * 1000 : volts) : null,
    );
  }

  /// Батарейка: на скільки вистачить, або чого для прогнозу бракує (дотик — налаштування мітки).
  Widget _battery(TagView v) {
    final e = _battEst(v);
    return Card(
      child: ListTile(
        leading: Icon(e.days >= 0 ? Icons.battery_std : Icons.battery_unknown, color: kAccent),
        title: Text(e.line, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(e.note, style: const TextStyle(color: kMuted, fontSize: 12)),
        trailing: e.needType || e.needCfg ? const Icon(Icons.chevron_right) : null,
        onTap: () => openTagSettings(context, st, v.mac),
      ),
    );
  }

  Widget _history(TagView v) {
    // вимірювання; службове значення — лише коли його вибрали в «Пристрій»
    final keys = _keys(v).where((x) => !tagTechKeys.contains(x) || x == _key).toList();
    final pts = _pts;
    final k = _key;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 40,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final x in keys)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(paramName(x).$1),
                        selected: x == k,
                        onSelected: (_) {
                          setState(() => _key = x);
                          _load();
                        },
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            SegmentedButton<int>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 24, label: Text('Доба')),
                ButtonSegment(value: 168, label: Text('Тиждень')),
              ],
              selected: {_hours},
              onSelectionChanged: (s) {
                setState(() => _hours = s.first);
                _load();
              },
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 200,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : (k == null || pts == null || pts.length < 2)
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          _noHistory(v),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: kMuted),
                        ),
                      ),
                    )
                  : () {
                      final m = tagMetric(k, outdoor: v.kind == 'outdoor');
                      return LineChart(series: [Series(m, pts, m.line)]);
                    }(),
            ),
          ],
        ),
      ),
    );
  }

  String _noHistory(TagView v) {
    if (_err != null) return 'Не вдалося взяти історію: $_err';
    if (_noServer) return 'Історія зберігається на сервері — підключіть його: Налаштування → Додаток → Підключення.';
    if (!v.station) {
      return 'Історії ще немає. Поки телефон поруч, він сам передає дані мітки на сервер. Цілодобово їх '
          'збирає станція — прив\'яжіть мітку в «Налаштування мітки».';
    }
    return 'Історії ще немає. Вона збирається на сервері, поки станція в інтернеті (або телефон поруч із міткою).';
  }

  /// Назва службового значення в «Пристрій».
  static String _techName(String k) => switch (k) {
    'battery' => 'Батарея',
    'voltage' => 'Напруга',
    'gas_resistance' => 'Газ (опір датчика)',
    'iaq_cal' => 'Калібрування якості повітря',
    'iaq_acc' => 'Точність оцінки якості',
    _ => paramName(k).$1,
  };

  /// «Зв'язок і подробиці» (згорнуто, пам'ятається): хто чує, службові значення (дотик — їхній графік вище),
  /// датчик, прошивка, адреса, де стоїть, налаштування мітки.
  Widget _device(BuildContext context, TagView v) {
    final fw = v.info['fw'];
    final newFw = fw != null && fwNum('$fw') >= tagFwOtaMin && fwNum(TagFw.latest.value) > fwNum('$fw');
    const techOrder = ['battery', 'voltage', 'gas_resistance', 'iaq_cal', 'iaq_acc'];
    final tech = [
      for (final k in techOrder)
        if (v.values[k] != null) k,
    ];
    final sub = newFw
        ? 'є нова прошивка ${TagFw.latest.value} — оновити'
        : [v.whoText, if (v.info['sensor'] != null) '${v.info['sensor']}', if (fw != null) 'прошивка $fw'].join(' · ');
    return ValueListenableBuilder<bool>(
      valueListenable: TagDevFold.open,
      builder: (context, open, _) => Card(
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              leading: const Icon(Icons.sensors, color: kAccent),
              title: const Text('Зв\'язок і подробиці'),
              subtitle: Text(
                sub,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: newFw ? kAccent : kMuted, fontSize: 12),
              ),
              trailing: Icon(open ? Icons.expand_less : Icons.expand_more),
              onTap: () => TagDevFold.set(!open),
            ),
            if (open) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _whoRows(v)),
              ),
              const Divider(height: 1),
              for (final k in tech)
                ListTile(
                  dense: true,
                  title: Text(_techName(k), style: const TextStyle(color: kMuted)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(fmtParam(k, v.values[k]), style: const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(width: 6),
                      Icon(Icons.show_chart, size: 16, color: _key == k ? kAccent : kMuted),
                    ],
                  ),
                  onTap: () => _show(k),
                ),
              ..._aboutRows(context, v),
              ListTile(
                dense: true,
                title: const Text('Де стоїть', style: TextStyle(color: kMuted)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(placeText(v), style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(width: 4),
                    const Icon(Icons.edit_location_alt_outlined, size: 18, color: kAccent),
                  ],
                ),
                onTap: () => editTagPlace(context, widget.station, v),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.settings_outlined, color: kAccent),
                title: const Text('Налаштування мітки'),
                subtitle: const Text(
                  'Як часто міряти, потужність, батарея, прив\'язка до станції',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => openTagSettings(context, st, v.mac),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Датчик, прошивка, адреса, звідки дані.
  List<Widget> _aboutRows(BuildContext context, TagView v) => [
    ListTile(
      dense: true,
      title: const Text('Датчик', style: TextStyle(color: kMuted)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${v.info['sensor'] ?? '—'}', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(width: 4),
          const Icon(Icons.help_outline, size: 18, color: kAccent),
        ],
      ),
      // довідка «Сенсори»: що вимірює цей датчик і що вміють інші
      onTap: () => Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => SensorHelpPage(current: '${v.info['sensor'] ?? ''}'))),
    ),
    if (v.info['fw'] != null && fwNum('${v.info['fw']}') >= tagFwOtaMin && fwNum(TagFw.latest.value) > fwNum('${v.info['fw']}'))
      ListTile(
        dense: true,
        title: const Text('Прошивка', style: TextStyle(color: kMuted)),
        subtitle: Text('є нова ${TagFw.latest.value} — оновити', style: const TextStyle(color: kAccent)),
        trailing: Text('${v.info['fw']}', style: const TextStyle(fontWeight: FontWeight.w600)),
        onTap: () => openTagSettings(context, widget.station, v.mac),
      )
    else
      _row('Прошивка', '${v.info['fw'] ?? '—'}'),
    _row('Адреса', v.mac),
    _row(
      'Звідки дані',
      v.station
          ? 'станція (цілодобово)${TagStore.heard.value.containsKey(v.mac) ? ' і телефон' : ''}'
          : 'телефон, коли поруч',
    ),
  ];

  Widget _row(String a, String b) => ListTile(
    dense: true,
    title: Text(a, style: const TextStyle(color: kMuted)),
    trailing: Text(b, style: const TextStyle(fontWeight: FontWeight.w600)),
  );
}

// ───────────────────────────── Порядок і кімнати ─────────────────────────────

/// Усі мітки списком по кімнатах: тягнути за ≡ (і в іншу кімнату), кімнати вище/нижче, перейменувати.
class TagsManagePage extends StatelessWidget {
  const TagsManagePage({super.key, required this.station});
  final Station station;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Порядок і кімнати'),
      actions: [
        IconButton(
          tooltip: 'Нова кімната',
          icon: const Icon(Icons.create_new_folder_outlined),
          onPressed: () => _roomName(context, '').then((n) => n == null ? null : TagStore.addGroup(n)),
        ),
      ],
    ),
    body: ListenableBuilder(
      listenable: Listenable.merge([TagStore.tags, TagStore.groupOrder, TagStore.heard]),
      builder: (context, _) {
        final groups = TagStore.groups(withEmpty: true);
        final views = {for (final v in TagStore.views(station, includeHidden: true)) v.mac: v};
        final entries = <(String?, TagView?)>[
          for (final g in groups) ...[
            (g, null),
            for (final t in TagStore.tags.value)
              if (t.group == g && views[t.mac] != null) (null, views[t.mac]),
          ],
        ];
        return ReorderableListView.builder(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          buildDefaultDragHandles: false,
          header: const Padding(
            padding: EdgeInsets.fromLTRB(4, 0, 4, 4),
            child: Text(
              'Тягніть мітку за ручку зліва — порядок і кімната. Око — показувати на Головній. '
              'Стрілки біля кімнати — її місце серед інших.',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
          ),
          itemCount: entries.length,
          onReorderItem: (o, n) => _reorder(entries, groups, o, n),
          itemBuilder: (context, i) {
            final (g, v) = entries[i];
            return g != null ? _groupRow(context, g, groups, ValueKey('g:$g')) : _tagRow(context, v!, i);
          },
        );
      },
    ),
  );

  void _reorder(List<(String?, TagView?)> e, List<String> groups, int o, int n) {
    if (e[o].$1 != null) return; // заголовки кімнат не тягнуться (для них — стрілки)
    final l = List.of(e);
    l.insert(n, l.removeAt(o));
    var cur = groups.first;
    final out = <TagMeta>[];
    for (final (g, v) in l) {
      if (g != null) {
        cur = g;
      } else {
        out.add(v!.meta.copy()..group = cur);
      }
    }
    TagStore.setAll(out);
  }

  Widget _groupRow(BuildContext context, String g, List<String> groups, Key key) {
    final named = groups.where((x) => x.isNotEmpty).toList();
    final i = named.indexOf(g);
    return Padding(
      key: key,
      padding: const EdgeInsets.only(top: 12, bottom: 2),
      child: Row(
        children: [
          const SizedBox(width: 8),
          Icon(roomIcon(g), size: 18, color: kAccent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(roomName(g), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ),
          if (g.isNotEmpty) ...[
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Вище',
              icon: const Icon(Icons.arrow_upward, size: 18),
              onPressed: i > 0 ? () => TagStore.moveGroup(g, -1) : null,
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Нижче',
              icon: const Icon(Icons.arrow_downward, size: 18),
              onPressed: i < named.length - 1 ? () => TagStore.moveGroup(g, 1) : null,
            ),
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert, size: 18),
              onSelected: (v) async {
                if (v == 'rename') {
                  final n = await _roomName(context, g);
                  if (n != null) await TagStore.renameGroup(g, n);
                } else {
                  await TagStore.removeGroup(g);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'rename', child: Text('Перейменувати')),
                PopupMenuItem(value: 'remove', child: Text('Прибрати кімнату (мітки лишаться)')),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _tagRow(BuildContext context, TagView v, int i) => Card(
    key: ValueKey('t:${v.mac}'),
    margin: const EdgeInsets.only(bottom: 6),
    child: ListTile(
      contentPadding: const EdgeInsets.only(left: 0, right: 4),
      leading: ReorderableDragStartListener(
        index: i,
        child: const Padding(
          padding: EdgeInsets.all(12),
          child: Icon(Icons.drag_handle, color: kMuted),
        ),
      ),
      title: Text(
        v.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: v.meta.hidden ? kMuted : null),
      ),
      subtitle: Text(
        [
          v.shown.map((k) => fmtParam(k, v.values[k])).join(' · '),
          if (v.link != 'ok' || v.stationLost) v.linkText,
          if (v.carry) 'брелок',
          if (v.station) 'станція',
        ].where((e) => e.isNotEmpty).join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: kMuted, fontSize: 12),
      ),
      trailing: IconButton(
        tooltip: v.meta.hidden ? 'Показати на Головній' : 'Сховати з Головної',
        icon: Icon(
          v.meta.hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          color: v.meta.hidden ? kMuted : kAccent,
        ),
        onPressed: () => TagStore.update(v.meta.copy()..hidden = !v.meta.hidden),
      ),
      onTap: () => showTagMenu(context, station, v.mac),
    ),
  );

  static Future<String?> _roomName(BuildContext context, String cur) async {
    final c = TextEditingController(text: cur);
    final s = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(cur.isEmpty ? 'Нова кімната' : 'Назва кімнати'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Наприклад: Кухня, Дача, Теплиця'),
          onSubmitted: (x) => Navigator.pop(ctx, x),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('OK')),
        ],
      ),
    );
    return s == null || s.trim().isEmpty ? null : s.trim();
  }
}

// ───────────────────────────── Додати мітку ─────────────────────────────

class TagsAddPage extends StatefulWidget {
  const TagsAddPage({super.key, required this.station});
  final Station station;
  @override
  State<TagsAddPage> createState() => _TagsAddPageState();
}

class _TagsAddPageState extends State<TagsAddPage> {
  bool _long = false;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    TagStore.listen();
    _t = Timer(const Duration(seconds: 20), () => mounted ? setState(() => _long = true) : null);
  }

  @override
  void dispose() {
    _t?.cancel();
    TagStore.unlisten();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    return Scaffold(
      appBar: AppBar(title: const Text('Додати мітку')),
      body: ListenableBuilder(
        listenable: Listenable.merge([TagStore.heard, TagStore.tags, st]),
        builder: (context, _) {
          final found = TagStore.heard.value.values.toList()
            ..sort((a, b) {
              if (a.airsensor != b.airsensor) return a.airsensor ? -1 : 1;
              return (b.rssi ?? -200) - (a.rssi ?? -200);
            });
          return RefreshIndicator(
            onRefresh: TagStore.rescan,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.bluetooth_searching, color: kAccent),
                    title: const Text('Телефон слухає мітки поруч'),
                    subtitle: Text(
                      kIsWeb
                          ? 'У браузері Bluetooth недоступний — відкрийте додаток на телефоні.'
                          : 'Піднесіть телефон до мітки — вона з\'явиться нижче. '
                                'Мітки самі шлють дані, підключатися не треба.',
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ),
                ),
                if (st.connected && !st.offline)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.router_outlined, color: kAccent),
                      title: const Text('Прив\'язати мітку до станції'),
                      subtitle: const Text(
                        'Станція збиратиме дані цілодобово, навіть коли телефона немає вдома, і зберігатиме історію',
                        style: TextStyle(color: kMuted, fontSize: 12),
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => openTagSettings(context, st, null),
                    ),
                  ),
                const SectionTitle('Знайдені поруч'),
                if (found.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        if (!_long) const CircularProgressIndicator(),
                        const SizedBox(height: 12),
                        Text(
                          _long
                              ? 'Нічого не чути. Перевірте, що мітка увімкнена (батарейка) і Bluetooth телефона ввімкнено.'
                              : 'Шукаю…',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: kMuted),
                        ),
                      ],
                    ),
                  ),
                for (final s in found) _row(s),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _row(SensorSeen s) {
    final have = TagStore.byMac(s.mac) != null;
    final v = TagView(TagStore.byMac(s.mac) ?? TagMeta(s.mac), vals: s.vals, fallbackName: s.name);
    return Card(
      child: ListTile(
        leading: Icon(s.airsensor ? Icons.sensors : Icons.bluetooth, color: kAccent),
        title: Text(v.title),
        subtitle: Text(
          [
            v.shown.map((k) => fmtParam(k, v.values[k])).join(' · '),
            if (s.rssi != null) signalText(s.rssi),
          ].where((e) => e.isNotEmpty).join('\n'),
          style: const TextStyle(color: kMuted, fontSize: 12),
        ),
        trailing: have
            ? const Icon(Icons.check_circle, color: kGood)
            : FilledButton.tonal(onPressed: () => _add(s, v.title), child: const Text('Додати')),
      ),
    );
  }

  Future<void> _add(SensorSeen s, String fallback) async {
    final r = await showDialog<(String, String)>(
      context: context,
      builder: (_) => _AddDialog(fallback: fallback),
    );
    if (r == null) return;
    await TagStore.add(s.mac, name: r.$1, group: r.$2);
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('«${r.$1.isEmpty ? fallback : r.$1}» — тепер на Головній')));
    }
  }
}

class _AddDialog extends StatefulWidget {
  const _AddDialog({required this.fallback});
  final String fallback;
  @override
  State<_AddDialog> createState() => _AddDialogState();
}

class _AddDialogState extends State<_AddDialog> {
  final _name = TextEditingController();
  String _group = '';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rooms = [
      ...TagStore.groups(withEmpty: true).where((g) => g.isNotEmpty),
      ...kRoomSuggestions.where((g) => !TagStore.groups(withEmpty: true).contains(g)),
    ];
    return AlertDialog(
      title: const Text('Нова мітка'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(labelText: 'Назва', hintText: widget.fallback),
            ),
            const SizedBox(height: 14),
            const Text('Кімната', style: TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final g in rooms.take(14))
                  ChoiceChip(
                    label: Text(g),
                    selected: _group == g,
                    onSelected: (on) => setState(() => _group = on ? g : ''),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Скасувати')),
        FilledButton(onPressed: () => Navigator.pop(context, (_name.text.trim(), _group)), child: const Text('Додати')),
      ],
    );
  }
}

// ───────────────────────────── Усі мітки ─────────────────────────────

class TagsAllPage extends StatelessWidget {
  const TagsAllPage({super.key, required this.station, this.room});
  final Station station;
  final String? room;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(room == null ? 'Мітки' : roomName(room!)),
      actions: [
        IconButton(
          tooltip: 'Порядок і кімнати',
          icon: const Icon(Icons.swap_vert),
          onPressed: () => openTagsManage(context, station),
        ),
      ],
    ),
    // пошук нових міток — завжди на видноті
    floatingActionButton: FloatingActionButton.extended(
      heroTag: null,
      onPressed: () => openTagsSearch(context, station),
      icon: const Icon(Icons.bluetooth_searching),
      label: const Text('Шукати мітки'),
    ),
    body: RefreshIndicator(
      onRefresh: TagStore.rescan,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
        children: [TagsSection(station: station, page: true, all: true, room: room)],
      ),
    ),
  );
}

// ───────────────────────────── Лише мітки ─────────────────────────────

/// Додаток без станції: телефон сам слухає мітки поруч.
class TagsHome extends StatefulWidget {
  const TagsHome({super.key, required this.station});
  final Station station;
  @override
  State<TagsHome> createState() => _TagsHomeState();
}

class _TagsHomeState extends State<TagsHome> {
  final _scaffold = GlobalKey<ScaffoldState>();
  int _tab = 0;
  bool _diary = false;

  @override
  void initState() {
    super.initState();
    Diary.configured().then((v) => mounted ? setState(() => _diary = v) : null).catchError((_) => null);
  }

  void _connectStation() {
    final had = TagStore.tags.value.isNotEmpty;
    AppMode.setMode('auto');
    if (had && !AppMode.hasStation(widget.station)) {
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ConnectPage(station: widget.station, pushed: true)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    return Scaffold(
      key: _scaffold,
      drawer: AppDrawer(
        station: st,
        tabs: [
          const DrawerTab('tags', Icons.sensors, 'Мітки'),
          if (_diary) const DrawerTab('well', Icons.favorite_outline, 'Самопочуття'),
        ],
        current: _tab == 0 ? 'tags' : 'well',
        onTab: (id) => setState(() => _tab = id == 'well' ? 1 : 0),
        onConnectStation: _connectStation,
      ),
      appBar: _tab == 1
          ? null
          : AppBar(
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Мої мітки'),
                  TagsHeaderBadge(station: st),
                ],
              ),
              actions: [
                IconButton(
                  tooltip: 'Налаштування',
                  icon: const Icon(Icons.settings_outlined),
                  onPressed: () => openSettings(context, st, initial: 'tags'),
                ),
              ],
            ),
      floatingActionButton: _tab == 1
          ? null
          : FloatingActionButton.extended(
              heroTag: null,
              onPressed: () => openTagsSearch(context, st),
              icon: const Icon(Icons.bluetooth_searching),
              label: const Text('Шукати мітки'),
            ),
      body: _tab == 1
          ? const DiaryPage()
          : RefreshIndicator(
              onRefresh: TagStore.rescan,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
                children: [
                  // вигляд — як вибрано для Головної: «Список» і «Великі цифри» — рядками, решта — картками
                  ValueListenableBuilder<String>(
                    valueListenable: HomeLayout.layout,
                    builder: (context, l, _) => l == 'list' || l == 'big'
                        ? TagsList(station: st, big: l == 'big', page: true)
                        : TagsSection(station: st, page: true),
                  ),
                  const SizedBox(height: 16),
                  // Станція вже на зв'язку (обрано «лише мітки») — одним дотиком назад до повного режиму.
                  if (AppMode.hasStation(st))
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.dashboard_outlined, color: kMuted),
                        title: const Text('Показати й станцію'),
                        subtitle: const Text(
                          'Станція на зв\'язку — повернути Головну з датчиками, фото й астро',
                          style: TextStyle(color: kMuted, fontSize: 12),
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _connectStation,
                      ),
                    )
                  else
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.router_outlined, color: kMuted),
                        title: const Text('Є станція AirStation?'),
                        subtitle: const Text(
                          'Підключіть — і мітки збиратимуть історію цілодобово',
                          style: TextStyle(color: kMuted, fontSize: 12),
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: _connectStation,
                      ),
                    ),
                ],
              ),
            ),
      bottomNavigationBar: !_diary
          ? null
          : NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (i) => setState(() => _tab = i),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.sensors), label: 'Мітки'),
                NavigationDestination(icon: Icon(Icons.favorite_outline), label: 'Самопочуття'),
              ],
            ),
    );
  }
}

// ───────────────────────────── Режим роботи ─────────────────────────────

class AppModePage extends StatelessWidget {
  const AppModePage({super.key, required this.station});
  final Station station;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Що у вас є')),
    body: ListenableBuilder(
      listenable: Listenable.merge([AppMode.mode, AppMode.frame, AppMode.homeFirst, TagStore.tags, station]),
      builder: (context, _) {
        final st = station;
        final has = AppMode.hasStation(st);
        final ext = TagStore.stationExt(st).length;
        final n = TagStore.tags.value.length;
        final canFrame = has && AppMode.frameCapable(st);
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            const Text(
              'Додаток сам бачить, що у вас є, і показує лише потрібне. Тут можна вибрати вручну.',
              style: TextStyle(color: kMuted, fontSize: 13),
            ),
            const SectionTitle('Що знайдено'),
            Card(
              child: Column(
                children: [
                  _found(
                    Icons.router_outlined,
                    'Станція',
                    has
                        ? (st.offline ? 'немає зв\'язку — показано збережені дані' : 'підключено · ${st.label}')
                        : 'не підключено',
                    has,
                  ),
                  const Divider(height: 1, indent: 56),
                  _found(
                    Icons.sensors,
                    'Мітки',
                    n == 0 ? 'ще немає' : '$n${ext > 0 ? ' · $ext збирає станція' : ''}',
                    n > 0,
                  ),
                  const Divider(height: 1, indent: 56),
                  _found(
                    Icons.photo_outlined,
                    'Фоторамка',
                    !has ? 'потрібна станція' : (canFrame ? 'станція вміє' : 'стара версія станції'),
                    canFrame,
                  ),
                ],
              ),
            ),
            const SectionTitle('Режим'),
            Card(
              child: RadioGroup<String>(
                groupValue: AppMode.mode.value,
                onChanged: (m) => m == null ? null : AppMode.setMode(m),
                child: Column(
                  children: [
                    for (final e in AppMode.names.entries)
                      RadioListTile<String>(
                        value: e.key,
                        title: Text(e.value),
                        subtitle: Text(AppMode.hints[e.key]!, style: const TextStyle(color: kMuted, fontSize: 12)),
                      ),
                  ],
                ),
              ),
            ),
            const SectionTitle('Фоторамка'),
            Card(
              child: SwitchListTile(
                secondary: const Icon(Icons.photo_library_outlined, color: kAccent),
                title: const Text('Користуюсь фоторамкою'),
                subtitle: const Text(
                  'Вкладка «Фото» і налаштування рамки. Вимкніть, якщо рамкою не користуєтесь',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
                value: AppMode.frame.value,
                onChanged: canFrame ? AppMode.setFrame : null,
              ),
            ),
          ],
        );
      },
    ),
  );

  Widget _found(IconData i, String t, String sub, bool ok) => ListTile(
    leading: Icon(i, color: ok ? kGood : kMuted),
    title: Text(t),
    subtitle: Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
    trailing: Icon(ok ? Icons.check_circle : Icons.remove_circle_outline, color: ok ? kGood : kMuted, size: 20),
  );
}
