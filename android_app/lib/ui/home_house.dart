import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/air_sensor.dart' show iaqWord;
import '../services/app_mode.dart';
import '../services/feels.dart';
import '../services/here_weather.dart';
import '../services/house_order.dart';
import '../services/recent_values.dart';
import '../services/rooms.dart';
import '../services/storm_outlook.dart';
import '../services/tag_last.dart';
import '../services/tag_stats.dart';
import '../services/tag_store.dart';
import '../services/weather_widget.dart';
import '../services/with_me.dart';
import '../services/with_me_view.dart';
import '../station.dart';
import 'astro_more.dart' show StormAdviceCard;
import 'common.dart';
import 'home_order_page.dart' show showHomeOrderEditor;
import 'home_with_me.dart';
import 'link_map.dart' show showLinkMapSheet;
import 'metric_help.dart';
import 'room_cards.dart';
import 'simple_pages.dart' show demoForecast, deg;
import 'tags_pages.dart';
import 'tags_ui.dart';
import 'well_card.dart';

/// Головна «Дім»: увесь дім одним екраном, лише головне. Зверху підсумок і попередження (кімната поза
/// нормою, магнітна буря, дощ), далі погода надворі, плитки кімнат (коротко або детально), самопочуття
/// й пристрої. Подробиці кожного датчика — на його сторінці (дотик до плитки).
/// Людина не вдома з брелоком — зверху «Зі мною» (брелок і погода там, де телефон), дім — одним рядком.
class HouseHome extends StatefulWidget {
  const HouseHome({
    super.key,
    required this.station,
    required this.onOpenChart,
    this.onAll,
    this.onWell,
    this.preview = false,
  });
  final Station station;
  final ValueChanged<String> onOpenChart;
  final VoidCallback? onAll, onWell;

  /// Зменшена копія у виборі вигляду: без запитів, підказок і кнопок.
  final bool preview;

  @override
  State<HouseHome> createState() => _HouseHomeState();
}

class _HouseHomeState extends State<HouseHome> {
  Forecast? _fc;
  Map<String, dynamic> _astro = const {};

  @override
  void initState() {
    super.initState();
    if (widget.preview) return;
    // демо: &jump=1 — у спальні щойно різко зросла вологість (знімки)
    if (widget.station.isDemo && Uri.base.queryParameters['jump'] == '1') RecentValues.demoJump();
    WeatherSync.astroVersion.addListener(_loadAstro);
    WithMe.state.addListener(_here);
    _load();
    _here();
  }

  @override
  void dispose() {
    WeatherSync.astroVersion.removeListener(_loadAstro);
    WithMe.state.removeListener(_here);
    super.dispose();
  }

  /// Не вдома — погода там, де телефон (сама не частіше ніж раз на 30 хв на тому ж місці).
  void _here() {
    if (WithMe.state.value.away && !widget.station.isDemo) HereWeather.refresh();
  }

  Future<void> _load() async {
    final demo = widget.station.isDemo;
    try {
      final f = await WeatherSync.forecast() ?? (demo ? demoForecast() : null);
      if (mounted && f != null) setState(() => _fc = f);
    } catch (_) {}
    await _loadAstro();
  }

  Future<void> _loadAstro() async {
    var a = <String, dynamic>{};
    try {
      a = await WeatherSync.astroCached();
    } catch (_) {}
    if (a.isEmpty && widget.station.isDemo) a = _demoAstro;
    if (mounted) setState(() => _astro = a);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      TagLast.version,
      TagStore.tags,
      TagStore.heard,
      Rooms.stationRoom,
      TagStats.day,
      HouseOrder.order,
      HouseOrder.hidden,
      HouseView.full,
      HouseView.hintOff,
      WithMe.state,
      HereWeather.now,
      HereWeather.noPlace,
    ]),
    builder: (context, _) => Theme(data: houseTheme(Theme.of(context)), child: _body(context)),
  );

  Widget _body(BuildContext context) {
    final st = widget.station;
    final preview = widget.preview;
    final rooms = Rooms.build([st]);
    // короткий журнал — щоб помітити різкий стрибок («68% ↑ +34 за 5 хв»); пишемо не частіше ніж раз на 2 хв
    if (!preview) {
      RecentValues.record(rooms);
      unawaited(RecentValues.save());
    }
    final out = _mainOutdoor(rooms);
    final tiles = [
      for (final r in rooms)
        if (!identical(r, out)) r,
    ];
    final now = DateTime.now();
    final off = HouseOrder.hidden.value;
    // не вдома з брелоком: «Зі мною» і дім одним рядком; кімнат і пристроїв звідси однаково не чути
    final me = preview || off.contains('me')
        ? null
        : WithMeView.of(
            WithMe.state.value,
            rooms.where((r) => r.carry).firstOrNull,
            now.millisecondsSinceEpoch ~/ 1000,
          );
    final away = me != null && me.away;
    Widget? card(String id) => switch (id) {
      'me' => away ? WithMeCard(station: st, view: me, now: now) : null,
      'sum' when away => HouseAwayLine(station: st, rooms: rooms),
      'sum' => HouseSummaryCard(
        station: st,
        rooms: rooms,
        forecast: _fc,
        astro: _astro,
        outdoor: out,
        onOpenChart: widget.onOpenChart,
        now: now,
        preview: preview,
      ),
      // погода там, де ви, уже в «Зі мною»; немає її (телефон не дає місця) — хоч надворі вдома
      'out' when away && HereWeather.now.value != null => null,
      'out' => HouseOutdoorCard(station: st, room: out, forecast: _fc, now: now, preview: preview),
      'rooms' when away => null,
      'rooms' =>
        tiles.isEmpty && rooms.isNotEmpty
            ? null
            : HouseRooms(station: st, rooms: tiles, onAll: preview ? null : widget.onAll, preview: preview),
      'well' => preview || widget.onWell == null ? null : WellCard(onTap: widget.onWell!),
      'dev' => preview || away ? null : HouseDevices(station: st),
      _ => null,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rooms.isEmpty && !away)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              child: ListTile(
                leading: const Icon(Icons.meeting_room_outlined),
                title: const Text('Ще немає кімнат'),
                subtitle: const Text('Задайте, де стоїть станція, і додайте мітки'),
                onTap: preview ? null : () => openRooms(context, st),
              ),
            ),
          ),
        for (final id in HouseOrder.order.value)
          if (!off.contains(id))
            if (card(id) case final w?)
              Padding(key: ValueKey('house/$id'), padding: const EdgeInsets.only(bottom: 12), child: w),
        if (!preview)
          Center(
            child: TextButton.icon(
              onPressed: () => showHomeOrderEditor(context),
              icon: const Icon(Icons.swap_vert, size: 18),
              label: const Text('Переставити картки'),
            ),
          ),
      ],
    );
  }
}

/// Демо без інтернету: слабка магнітна буря, щоб було видно попередження.
const _demoAstro = <String, dynamic>{
  'kp': 5.7,
  'days': [],
  'stormx': {
    'level': 'G1',
    'label': 'Слабка магнітна буря',
    'expect': 'Метеочутливі люди можуть відчути втому чи головний біль.',
    'advice': 'Висипайтесь, пийте воду, не плануйте важкого на вечір.',
  },
};

/// Головна вулична «кімната»: «Надворі», а без неї — перша вулична зі свіжими даними.
Room? _mainOutdoor(List<Room> rooms) {
  final o = [
    for (final r in rooms)
      if (r.outdoor) r,
  ];
  return o.where((r) => Rooms.same(r.name, kOutdoorGroup)).firstOrNull ??
      o.where((r) => r.anyFresh).firstOrNull ??
      o.firstOrNull;
}

// ───────────────────────────── Спільне ─────────────────────────────

const _grey = Color(0xFF5E6B80);
const _old = Color(0xFF7F8CA3);

/// Значки «що міряє»: датчик на зв'язку — легка зелена підсвітка, мовчить — сірі,
/// показник узято з прогнозу в інтернеті — голубі.
const _capOn = Color(0xFF6CCFA6), _capOff = Color(0xFF4B5669), _capNet = Color(0xFF7DD3FC);

/// Картки Головної трохи світліші за тло й мають тонкий контур — щоб не зливались із темним тлом.
/// Рамка плитки поза нормою (жовта / червона) — товща й яскравіша, тож виділяється найбільше.
const kHouseCard = Color(0xFF172238), kHouseEdge = Color(0xFF2B3A56);
const _blue = Color(0xFF60A5FA);

String _two(int v) => v.toString().padLeft(2, '0');

String _plural(int n, String one, String few, String many) {
  final d = n % 10, h = n % 100;
  if (d == 1 && h != 11) return one;
  if (d >= 2 && d <= 4 && (h < 12 || h > 14)) return few;
  return many;
}

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// Картки на Головній «Дім»: світліший фон і тонкий контур.
ThemeData houseTheme(ThemeData t) => t.copyWith(
  cardTheme: t.cardTheme.copyWith(
    color: kHouseCard,
    surfaceTintColor: Colors.transparent,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: const BorderSide(color: kHouseEdge),
    ),
  ),
);

/// Що вміє міряти датчик — значок і назва; значки ті самі, що в показників.
const houseCaps = <String, (IconData, String)>{
  't': (Icons.thermostat, 'температура'),
  'h': (Icons.water_drop_outlined, 'вологість'),
  'p': (Icons.speed, 'тиск'),
  'co2': (Icons.co2, 'CO₂'),
  'pm': (Icons.grain, 'пил'),
  'gas': (Icons.air, 'гази'),
};

String? _capOf(String key) => switch (key) {
  'temperature' => 't',
  'humidity' => 'h',
  'pressure' => 'p',
  'co2' => 'co2',
  'pm1_0' || 'pm2_5' || 'pm4_0' || 'pm10' => 'pm',
  'voc_index' || 'nox_index' || 'iaq' || 'eco2' || 'tvoc' || 'gas_resistance' => 'gas',
  _ => null,
};

/// Що міряють датчики (з того, що вони справді надсилають): датчики бувають різні.
List<String> capsOf(Iterable<String> keys) {
  final s = {for (final k in keys) ?_capOf(k)};
  return [
    for (final c in houseCaps.keys)
      if (s.contains(c)) c,
  ];
}

List<String> roomCaps(Room r) => capsOf([for (final s in r.sources) ...s.values.keys]);

/// Рядок дрібних значків «що міряє».
class CapsRow extends StatelessWidget {
  const CapsRow(this.caps, {super.key, this.on = true, this.net = false});
  final List<String> caps;
  final bool on;

  /// Числа на картці — з прогнозу в інтернеті, а не з датчика.
  final bool net;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 7,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final c in caps)
        Tooltip(
          message: net
              ? 'З прогнозу в інтернеті: ${houseCaps[c]!.$2}'
              : 'Міряє: ${houseCaps[c]!.$2}${on ? '' : ' (зараз мовчить)'}',
          child: Icon(
            houseCaps[c]!.$1,
            size: c == 'co2' ? 18 : 13,
            color: net ? _capNet : (on ? _capOn : _capOff),
            semanticLabel: houseCaps[c]!.$2,
          ),
        ),
    ],
  );
}

/// «у вітальні», «на кухні»; невідома назва — «· Горище».
String roomIn(Room r) {
  if (r.carry) return 'біля вас';
  return switch (r.title.toLowerCase()) {
    'вітальня' => 'у вітальні',
    'спальня' => 'у спальні',
    'дитяча' => 'у дитячій',
    'кухня' => 'на кухні',
    'кабінет' || 'офіс' => 'у кабінеті',
    'ванна' || 'ванна кімната' => 'у ванній',
    'коридор' => 'у коридорі',
    'передпокій' => 'у передпокої',
    'балкон' => 'на балконі',
    'теплиця' => 'у теплиці',
    'гараж' => 'у гаражі',
    'підвал' || 'погріб' => 'у підвалі',
    'дача' => 'на дачі',
    'комора' => 'у коморі',
    'майстерня' => 'у майстерні',
    'надворі' => 'надворі',
    _ => '· ${r.title}',
  };
}

/// Якість повітря з газового датчика мітки (оцінка) — лише коли калібрування вже закінчилось.
bool _iaqReady(Map<String, num> v) {
  final c = v['iaq_cal'];
  return c == null || c >= 100;
}

int _iaqLevel(num v) => v <= 50 ? 0 : (v <= 150 ? 1 : 2);

/// Найгірше в кімнаті: (рівень 0..2, ключ). Брелок — лише повітря (клімат у кишені нічого не каже),
/// газ мітки — коли немає VOC станції.
(int, String)? houseWorst(Room r) {
  (int, String)? w;
  final keys = r.carry ? const ['co2', 'pm2_5', 'voc_index'] : r.judged;
  for (final k in keys) {
    final b = r.best[k];
    if (b == null || !b.$2.fresh) continue;
    final l = normLevel(k, b.$1);
    if (l != null && (w == null || l > w.$1)) w = (l, k);
  }
  final iq = r.best['iaq'];
  if (!r.outdoor && iq != null && iq.$2.fresh && !r.best.containsKey('voc_index') && _iaqReady(iq.$2.values)) {
    final l = _iaqLevel(iq.$1);
    if (w == null || l > w.$1) w = (l, 'iaq');
  }
  return w;
}

String _ago(int age) => age < 3600
    ? '${max(1, age ~/ 60)} хв'
    : age < 172800
    ? '${age ~/ 3600} год'
    : '${age ~/ 86400} дн';

String quietText(int? age) => age == null ? 'мовчить' : 'мовчить ${_ago(age)}';

/// Стан кімнати одним рядком: рівень (null — мовчить), значок, текст.
({int? level, IconData icon, String text}) roomState(Room r) {
  if (!r.anyFresh) {
    // брелок не чути — його просто взяли з собою, це не поломка
    if (r.carry) {
      final a = r.lastAge;
      return (level: null, icon: Icons.directions_walk, text: a == null ? 'не поруч' : 'не поруч · ${_ago(a)} тому');
    }
    return (level: null, icon: Icons.schedule, text: quietText(r.lastAge));
  }
  final w = houseWorst(r);
  if (w == null || w.$1 == 0) {
    final climate = !r.carry && !r.outdoor && (r.best.containsKey('temperature') || r.best.containsKey('humidity'));
    return (level: 0, icon: Icons.sentiment_satisfied_alt, text: climate ? 'комфорт' : 'усе в нормі');
  }
  final v = r.best[w.$2]!.$1;
  return switch (w.$2) {
    'humidity' when v < 30 => (level: w.$1, icon: Icons.format_color_reset, text: 'сухо — зволожте'),
    'humidity' => (level: w.$1, icon: Icons.water_drop, text: 'волого — провітріть'),
    'temperature' when v < 19 => (level: w.$1, icon: Icons.thermostat, text: 'прохолодно'),
    'temperature' => (level: w.$1, icon: Icons.thermostat, text: 'жарко — провітріть'),
    'co2' => (level: w.$1, icon: Icons.co2, text: 'задушливо — провітріть'),
    'voc_index' => (level: w.$1, icon: Icons.air, text: 'запахи — провітріть'),
    'iaq' => (
      level: w.$1,
      icon: Icons.eco_outlined,
      text: w.$1 == 1 ? 'повітря помірне' : 'повітря погане — провітріть',
    ),
    'pm2_5' || 'pm10' => (level: w.$1, icon: Icons.grain, text: r.outdoor ? 'пил — зачиніть вікна' : 'пил — очищувач'),
    _ => (level: w.$1, icon: Icons.error_outline, text: 'поза нормою'),
  };
}

Color _levelColor(int? l) => l == null ? _grey : normColors[l.clamp(0, 2)];

/// Сідає батарея котрогось датчика кімнати: (так/ні, відсоток).
(bool, num?) _battery(Room r) {
  for (final s in r.sources) {
    final t = s.tag;
    if (t != null && t.lowBattery) return (true, t.values['battery']);
  }
  return (false, null);
}

/// Мін і макс температури за добу: станція — з її доби, мітка — з сервера.
(num, num)? _dayRange(Room r, Station st) {
  final b = r.best['temperature'];
  if (b == null) return null;
  final s = b.$2;
  if (s.isStation) {
    final vs = [
      for (final p in st.day['temperature'] ?? const <List<double>>[])
        if (p.length > 1) p[1],
    ];
    return vs.isEmpty ? null : (vs.reduce(min), vs.reduce(max));
  }
  final t = s.tag!;
  TagStats.wantKey(t, 'temperature');
  final d = TagStats.day.value['${t.mac}|temperature'];
  return d == null ? null : (d.min, d.max);
}

/// Маленький ⓘ біля значення поза нормою — пояснення й норма, як в іншому додатку.
class _Info extends StatelessWidget {
  const _Info({required this.k, required this.v, this.onChart});
  final String k;
  final num v;
  final ValueChanged<String>? onChart;

  @override
  Widget build(BuildContext context) {
    final m = metricByKey(k);
    final lv = normLevel(k, v) ?? 0;
    if (m == null) return const SizedBox.shrink();
    return Semantics(
      button: true,
      label: 'Що це: ${m.label}',
      child: InkResponse(
        onTap: () => showMetricInfo(context, m, v, onChart: onChart),
        radius: 18,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Icon(Icons.info_outline, size: 16, color: lv == 0 ? kMuted : normColors[lv]),
        ),
      ),
    );
  }
}

// ───────────────────────────── Підсумок ─────────────────────────────

typedef _Bad = ({String k, num v, int l, RoomSource src});

class _Warn {
  const _Warn(
    this.level,
    this.icon,
    this.color,
    this.head,
    this.rest, {
    this.room,
    this.k,
    this.v,
    this.jump,
    this.onTap,
  });

  /// 2 — погано, 1 — увага, 0 — до відома (погода).
  final int level;
  final IconData icon;
  final Color color;
  final String head, rest;
  final Room? room;
  final String? k;
  final num? v;

  /// Різко змінилось щойно — «↗ +34% за 5 хв».
  final Jump? jump;
  final VoidCallback? onTap;
}

/// Підсумок дому: чи все добре, головні попередження (по рядку), діапазони по кімнатах і повітря станції.
class HouseSummaryCard extends StatelessWidget {
  const HouseSummaryCard({
    super.key,
    required this.station,
    required this.rooms,
    required this.forecast,
    required this.astro,
    required this.outdoor,
    required this.onOpenChart,
    required this.now,
    this.preview = false,
  });
  final Station station;
  final List<Room> rooms;
  final Forecast? forecast;
  final Map<String, dynamic> astro;
  final Room? outdoor;
  final ValueChanged<String> onOpenChart;
  final DateTime now;
  final bool preview;

  static const _maxLines = 4;

  /// По рядку на кімнату: одна біда — з нормою, кілька — переліком («Погане повітря у вітальні · CO₂ 1480 · пил 41»).
  List<_Warn> _roomWarns(BuildContext context) {
    final out = <_Warn>[];
    for (final r in rooms) {
      if (r.outdoor || !r.anyFresh) continue;
      final keys = r.carry ? const ['co2', 'pm2_5', 'voc_index'] : r.judged;
      final bad = <_Bad>[];
      for (final k in keys) {
        final b = r.best[k];
        if (b == null || !b.$2.fresh) continue;
        final l = normLevel(k, b.$1) ?? 0;
        if (l > 0) bad.add((k: k, v: b.$1, l: l, src: b.$2));
      }
      final iq = r.best['iaq'];
      if (iq != null &&
          iq.$2.fresh &&
          !r.best.containsKey('voc_index') &&
          _iaqReady(iq.$2.values) &&
          _iaqLevel(iq.$1) == 2) {
        bad.add((k: 'iaq', v: iq.$1, l: 2, src: iq.$2));
      }
      if (bad.isEmpty) continue;
      // найгірше; за рівного рівня — у порядку важливості (CO₂ перед пилом)
      final w = bad.reduce((a, b) => b.l > a.l ? b : a);
      out.add(bad.length == 1 ? _roomWarn(context, r, w.k, w.v, w.l, w.src) : _roomGroup(context, r, bad, w));
    }
    out.sort((a, b) => b.level.compareTo(a.level));
    return out;
  }

  _Warn _roomGroup(BuildContext context, Room r, List<_Bad> bad, _Bad w) {
    const air = {'co2', 'voc_index', 'pm2_5', 'iaq'};
    final one = _roomWarn(context, r, w.k, w.v, w.l, w.src);
    String part(_Bad e) {
      final base = switch (e.k) {
        'co2' => 'CO₂ ${e.v.round()}',
        'voc_index' => 'VOC ${e.v.round()}',
        'pm2_5' => 'пил ${e.v.round()}',
        'iaq' => 'якість ${e.v.round()}',
        'humidity' => 'вологість ${e.v.round()}%',
        'temperature' => deg(e.v),
        _ => '${metricByKey(e.k)?.label ?? e.k} ${fmtParam(e.k, e.v)}',
      };
      final j = RecentValues.of(r, e.k);
      return j == null ? base : '$base ${j.up ? '↑' : '↓'}${RecentValues.deltaText(e.k, j.delta)}';
    }

    final head = bad.every((e) => air.contains(e.k))
        ? (w.l >= 2 ? 'Погане повітря ${roomIn(r)}' : 'Повітря гірше норми ${roomIn(r)}')
        : one.head;
    return _Warn(
      w.l,
      one.icon,
      normColors[w.l],
      head,
      '· ${bad.map(part).join(' · ')}',
      room: r,
      k: w.k,
      v: w.v,
      onTap: one.onTap,
    );
  }

  _Warn _roomWarn(BuildContext context, Room r, String k, num v, int l, RoomSource src) {
    final at = roomIn(r);
    final m = metricByKey(k);
    final lim = m?.zones?.first ?? m?.levels?.first;
    String n(num x) => x.round().toString();
    final upTo = lim == null ? '' : ', норма до ${n(lim)}';
    final (IconData icon, String head, String val, String norm) = switch (k) {
      'humidity' when v < 30 => (Icons.format_color_reset, 'Сухо $at', '${n(v)}%', ', норма від 30%'),
      'humidity' => (Icons.water_drop, 'Волого $at', '${n(v)}%', ', норма до 60%'),
      'temperature' when v < 19 => (Icons.thermostat, 'Прохолодно $at', fmtParam(k, v), ''),
      'temperature' => (Icons.thermostat, 'Жарко $at', fmtParam(k, v), ''),
      'co2' => (Icons.co2, 'Задушливо $at', 'CO₂ ${n(v)} ppm', upTo),
      'voc_index' => (Icons.air, 'Запахи $at', 'VOC ${n(v)}', upTo),
      'pm2_5' => (Icons.grain, 'Пил $at', 'PM2.5 ${n(v)} мкг/м³', upTo),
      'iaq' => (Icons.eco_outlined, 'Погане повітря $at', 'якість ${n(v)}', ', ${iaqWord(v)}'),
      _ => (Icons.error_outline, '${m?.label ?? k} $at', fmtParam(k, v), ''),
    };
    // щойно різко змінилось — це важливіше за норму (вона — під ⓘ), рядок лишається коротким
    final j = RecentValues.of(r, k);
    return _Warn(
      l,
      icon,
      normColors[l],
      head,
      j == null ? '· $val$norm' : '· $val',
      room: r,
      k: k,
      v: v,
      jump: j,
      onTap: preview ? null : () => _openSource(context, station, src),
    );
  }

  _Warn? _storm(BuildContext context) {
    if (astro.isEmpty) return null;
    final kp = (astro['kp'] as num?)?.toDouble();
    final x = (astro['stormx'] as Map?)?.cast<String, dynamic>();
    final (next, _) = StormAhead.nearest(astro['days'], at: now);
    final stormNow = (x != null && '${x['level']}'.startsWith('G')) || (kp != null && kp >= 5);
    VoidCallback? info() => preview ? null : () => _showStorm(context, astro, now);
    if (stormNow) {
      final to = next != null && next.isStorm && next.from != null && !next.from!.isAfter(now) ? next.to : null;
      return _Warn(
        1,
        Icons.bolt,
        kWarn,
        'Магнітна буря',
        '· ${kp == null ? '' : 'Kp ${kp.toStringAsFixed(1)}'}${to == null ? '' : ', до ${_two(to.hour)}:00'}',
        onTap: info(),
      );
    }
    if (next != null && next.isStorm && (next.from ?? next.date).difference(now).inHours < 18) {
      return _Warn(1, Icons.bolt, kWarn, 'Магнітне поле', '· ${next.when(now)} ${next.what}', onTap: info());
    }
    return null;
  }

  _Warn? _weather(num? feels) {
    final fc = forecast;
    if (fc == null) return null;
    String? wet(int? code, int pp, double t) {
      if (code != null) {
        if (code >= 95) return 'гроза';
        if ((code >= 71 && code <= 77) || code == 85 || code == 86) return 'сніг';
        if (code >= 51 && code <= 57) return pp >= 50 ? 'мряка' : null;
        final rain = (code >= 61 && code <= 67) || (code >= 80 && code <= 82);
        return rain && pp >= 40 ? (t <= 0 ? 'сніг' : 'дощ') : null;
      }
      return pp >= 60 ? (t <= 0 ? 'сніг' : 'дощ') : null;
    }

    String when(DateTime t) {
      if (t.difference(now).inMinutes < 120) return 'Найближчими годинами';
      final tomorrow = t.day != now.day;
      final h = t.hour;
      final part = h >= 5 && h < 11
          ? 'зранку'
          : (h >= 11 && h < 17 ? 'вдень' : (h >= 17 && h < 23 ? 'увечері' : 'уночі'));
      if (tomorrow && part != 'уночі') return 'Завтра $part';
      return _cap(part);
    }

    final cold = feels != null && (feels <= 0 || feels >= 28) ? '· відчувається ${deg(feels, dig: 0)}' : '';
    for (final e in fc.hours) {
      if (e.$1.isBefore(now.subtract(const Duration(minutes: 30))) || e.$1.difference(now).inHours > 12) continue;
      final kind = wet(fc.codeAt(e.$1), e.$3 ?? 0, e.$2);
      if (kind == null) continue;
      final icon = switch (kind) {
        'гроза' => Icons.thunderstorm_outlined,
        'сніг' => Icons.ac_unit,
        _ => Icons.umbrella_outlined,
      };
      return _Warn(0, icon, _blue, '${when(e.$1)} $kind', cold.isNotEmpty ? cold : '· імовірність ${e.$3 ?? 0}%');
    }
    if (feels != null && feels <= -10) return _Warn(0, Icons.ac_unit, _blue, 'Мороз надворі', cold);
    if (feels != null && feels >= 32) return _Warn(1, Icons.wb_sunny_outlined, kWarn, 'Спека надворі', cold);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final roomWarns = _roomWarns(context);
    final o = outdoor;
    final so = (station.state?['outdoor'] as Map?)?.cast<String, dynamic>();
    final ot = o?.best['temperature']?.$1 ?? so?['temperature'] as num? ?? forecast?.t;
    final oh = o?.best['humidity']?.$1 ?? so?['humidity'] as num? ?? forecast?.h;
    final feels = feelsLike(ot, oh, windKmh: forecast?.wind ?? OutdoorWind.now.value);
    final warns = [...roomWarns, ?_storm(context), ?_weather(feels)];
    final bad = roomWarns.where((w) => w.level == 2).firstOrNull;
    final top = warns.fold<int>(0, (a, w) => max(a, w.level));
    final indoor = [
      for (final r in rooms)
        if (!r.outdoor && !r.carry && r.anyFresh) r,
    ];
    final c = warns.isEmpty ? kGood : normColors[top.clamp(1, 2)];
    final title = indoor.isEmpty && warns.isEmpty
        ? 'Дім: даних ще немає'
        : bad != null
        ? _badTitle(bad)
        : (warns.isEmpty ? 'Удома все добре' : 'Удома майже все добре');
    final sub = warns.isEmpty
        ? (indoor.isEmpty ? 'Датчики ще не на зв’язку' : 'Усе в нормі · кімнат на зв’язку: ${indoor.length}')
        : '${warns.length} ${_plural(warns.length, 'попередження', 'попередження', 'попереджень')}';
    final shown = warns.take(_maxLines).toList();
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: bad != null
            ? BorderSide(color: kBad.withValues(alpha: 0.85), width: 2)
            : const BorderSide(color: kHouseEdge),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(color: c.withValues(alpha: 0.16), shape: BoxShape.circle),
                  child: Icon(Icons.home_outlined, color: c),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(sub, style: const TextStyle(color: kMuted, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
            if (shown.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final w in shown) _WarnRow(w: w, onOpenChart: preview ? null : onOpenChart),
              if (warns.length > shown.length)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 26),
                  child: Text(
                    warns.skip(shown.length).every((w) => w.room != null)
                        ? 'і ще ${warns.length - shown.length} — на плитках кімнат'
                        : 'і ще ${warns.length - shown.length}',
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
            ],
            ..._ranges(indoor),
            ..._chips(context),
          ],
        ),
      ),
    );
  }

  String _badTitle(_Warn w) {
    final at = _cap(roomIn(w.room!));
    return switch (w.k) {
      'humidity' => (w.v ?? 45) < 30 ? '$at дуже сухо' : '$at дуже волого',
      'temperature' => (w.v ?? 21) < 19 ? '$at холодно' : '$at спекотно',
      _ => '$at погане повітря',
    };
  }

  /// «У кімнатах 22–23°», «Вологість 29–46%» — по всіх кімнатах на зв'язку.
  List<Widget> _ranges(List<Room> indoor) {
    List<num> vals(String k) => [
      for (final r in indoor)
        if (r.best[k] case final b? when b.$2.fresh) b.$1,
    ];
    // «29–68%»: край поза нормою — кольором рівня, щоб було видно, що саме не так
    InlineSpan span(String k, List<num> l, String unit) {
      final a = l.reduce(min), b = l.reduce(max);
      TextSpan one(num v) {
        final lv = normLevel(k, v) ?? 0;
        return TextSpan(
          text: '${v.round()}',
          style: lv > 0 ? TextStyle(color: normColors[lv]) : null,
        );
      }

      return TextSpan(
        children: [
          one(a),
          if (a.round() != b.round()) ...[const TextSpan(text: '–'), one(b)],
          TextSpan(text: unit),
        ],
      );
    }

    final t = vals('temperature'), h = vals('humidity');
    if (t.isEmpty && h.isEmpty) return const [];
    Widget box(IconData icon, String label, InlineSpan value) => Expanded(
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.05), borderRadius: BorderRadius.circular(12)),
        child: Row(
          children: [
            Icon(icon, size: 20, color: kMuted),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: kMuted, fontSize: 11),
                  ),
                  Text.rich(value, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return [
      const SizedBox(height: 10),
      Row(
        children: [
          if (t.isNotEmpty) box(Icons.thermostat, 'У кімнатах', span('temperature', t, '°')),
          if (t.isNotEmpty && h.isNotEmpty) const SizedBox(width: 8),
          if (h.isNotEmpty) box(Icons.water_drop_outlined, 'Вологість', span('humidity', h, '%')),
        ],
      ),
    ];
  }

  /// Повітря в кімнаті станції — чипами кольору норми (тап — графік).
  List<Widget> _chips(BuildContext context) {
    final st = station;
    if (st.state == null || AppMode.tagsOnly(st) || !st.connected || st.stationOffline) return const [];
    final s = (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    const keys = [('co2', 'CO₂'), ('pm2_5', 'пил'), ('voc_index', 'VOC'), ('nox_index', 'NOx')];
    final room = stationRoomOf(st);
    final chips = [
      for (final (k, label) in keys)
        if (s[k] is num) (k, label, s[k] as num),
    ];
    if (chips.isEmpty) return const [];
    return [
      const SizedBox(height: 10),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (room.isNotEmpty)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(homeRoomIcon(room), size: 15, color: kMuted),
                const SizedBox(width: 4),
                Text(room, style: const TextStyle(color: kMuted, fontSize: 12)),
              ],
            ),
          for (final (k, label, v) in chips)
            _Chip(
              icon: metricByKey(k)?.icon,
              // значок CO₂ і так пише «CO₂» — без повтору
              label: k == 'co2' ? '${v.round()}' : '$label ${v.round()}',
              iconSize: k == 'co2' ? 19 : 13,
              level: normLevel(k, v) ?? 0,
              onTap: preview ? null : () => onOpenChart(k),
            ),
        ],
      ),
    ];
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.level, this.icon, this.iconSize = 13, this.onTap});
  final IconData? icon;
  final double iconSize;
  final String label;
  final int level;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = normColors[level.clamp(0, 2)];
    return Material(
      color: c.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[Icon(icon, size: iconSize, color: c), const SizedBox(width: 4)],
              Text(label, style: TextStyle(color: c, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }
}

class _WarnRow extends StatelessWidget {
  const _WarnRow({required this.w, this.onOpenChart});
  final _Warn w;
  final ValueChanged<String>? onOpenChart;

  @override
  Widget build(BuildContext context) {
    final src = w.room != null && w.k != null ? w.room!.best[w.k!]?.$2 : null;
    return InkWell(
      onTap: w.onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0x14FFFFFF))),
        ),
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            Icon(w.icon, size: 17, color: w.color),
            const SizedBox(width: 9),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: w.head,
                      style: TextStyle(color: w.color, fontWeight: FontWeight.w600),
                    ),
                    if (w.rest.isNotEmpty)
                      TextSpan(
                        text: ' ${w.rest}',
                        style: const TextStyle(color: kMuted),
                      ),
                    if (w.jump case final j? when w.k != null) ...[
                      WidgetSpan(
                        alignment: PlaceholderAlignment.middle,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 5, right: 3),
                          child: Icon(j.up ? Icons.trending_up : Icons.trending_down, size: 16, color: w.color),
                        ),
                      ),
                      TextSpan(
                        text: '${RecentValues.deltaText(w.k!, j.delta)} за ${j.minutes} хв',
                        style: TextStyle(color: w.color, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ],
                ),
                style: const TextStyle(fontSize: 13.5),
              ),
            ),
            if (w.k != null && w.v != null && metricByKey(w.k!) != null)
              _Info(k: w.k!, v: w.v!, onChart: src != null && src.isStation ? onOpenChart : null)
            else if (w.onTap != null && w.icon == Icons.bolt)
              const Padding(
                padding: EdgeInsets.all(4),
                child: Icon(Icons.info_outline, size: 16, color: kWarn),
              ),
          ],
        ),
      ),
    );
  }
}

/// Магнітна буря: що очікувати й що робити (те саме, що на вкладці «Астро»).
Future<void> _showStorm(BuildContext context, Map<String, dynamic> a, DateTime now) {
  final raw = <String, dynamic>{
    'storm': a['stormx'],
    'kp': {'now': a['kp'], 'days': a['days'] ?? const []},
  };
  final kp = (a['kp'] as num?)?.toDouble();
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          StormAdviceCard(a: raw, at: now),
          if (a['stormx'] == null && kp != null && kp >= 5)
            Text(
              'Kp ${kp.toStringAsFixed(1)} — магнітна буря. Метеочутливі люди можуть відчути втому чи головний біль. '
              'Висипайтесь, пийте воду, не перевантажуйтесь.',
              style: const TextStyle(fontSize: 14),
            ),
        ],
      ),
    ),
  );
}

/// Сторінка датчика, звідки значення: станції чи мітки.
void _openSource(BuildContext context, Station st, RoomSource s) =>
    openTag(context, st, s.isStation ? kStationSensor : s.tag!.mac);

// ───────────────────────────── Надворі ─────────────────────────────

/// Надворі: температура з мін / макс, картинка погоди, як відчувається й що вдягнути, вологість, вітер,
/// тиск і прогноз на кілька годин. Звідки дані — вулична мітка, датчик станції або прогноз.
class HouseOutdoorCard extends StatelessWidget {
  const HouseOutdoorCard({
    super.key,
    required this.station,
    required this.room,
    required this.forecast,
    required this.now,
    this.preview = false,
  });
  final Station station;
  final Room? room;
  final Forecast? forecast;
  final DateTime now;
  final bool preview;

  static const _advice = {
    -3: 'мороз — тепла куртка, шапка й рукавиці',
    -2: 'холодно, вдягніть шапку',
    -1: 'прохолодно, візьміть куртку',
    0: 'комфортно',
    1: 'жарко, пийте воду',
    2: 'спека, уникайте сонця',
    3: 'небезпечна спека, краще вдома',
  };

  bool _night(DateTime t) {
    final r = forecast?.sunrise, s = forecast?.sunset;
    if (r == null || s == null) return t.hour < 7 || t.hour >= 18;
    final m = t.hour * 60 + t.minute;
    return m < r.hour * 60 + r.minute || m >= s.hour * 60 + s.minute;
  }

  @override
  Widget build(BuildContext context) {
    final st = station;
    final fc = forecast;
    final r = room;
    final tag = r?.sources.where((s) => !s.isStation).map((s) => s.tag!).firstOrNull;
    final so = (st.state?['outdoor'] as Map?)?.cast<String, dynamic>();
    final live = r != null && r.anyFresh;
    // мітка мовчить — краще свіжий прогноз, ніж давнє значення
    final useTag = r != null && (live || fc?.t == null);
    final t = useTag ? r.best['temperature']?.$1 : (so?['temperature'] as num? ?? fc?.t);
    final h = useTag ? r.best['humidity']?.$1 : (so?['humidity'] as num? ?? fc?.h);
    if (t == null && fc == null) return const SizedBox.shrink();
    final wind = fc?.wind ?? OutdoorWind.now.value;
    final feels = feelsLike(t, h, windKmh: wind);
    final zone = feels == null ? null : bandOf('feels_out', feels);
    // мітку часто й звуть «Надворі» — тоді не повторювати назву
    final tagName = tag == null || Rooms.same(tag.title, kOutdoorGroup) ? 'мітка' : tag.title;
    // звідки числа: мітка, датчик станції чи прогноз з інтернету (тоді значки голубі)
    final fromNet = !useTag && so == null;
    // звідки числа — першим (не обріжеться), далі — що з міткою
    final src = [
      if (!useTag) so != null ? 'датчик станції' : 'з інтернету',
      if (tag != null) live ? tagName : '$tagName ${quietText(r?.lastAge)}',
    ].join(' · ');
    final caps = useTag && tag != null
        ? capsOf(tag.values.keys)
        : (so != null ? capsOf(so.keys) : capsOf([if (t != null) 'temperature', if (h != null) 'humidity']));
    if (tag != null) TagStats.wantKey(tag, 'temperature');
    final day = tag == null ? null : TagStats.day.value['${tag.mac}|temperature'];
    final pressure = ((st.state?['sensors'] as Map?)?['pressure']) as num?;
    final night = _night(now);
    final old = useTag && !live;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: preview || tag == null ? null : () => openTag(context, st, tag.mac),
        // затиснути — меню мітки «Надворі»: назва, де мітка, налаштування
        onLongPress: preview || tag == null ? null : () => showTagMenu(context, st, tag.mac),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.park_outlined, size: 16, color: fromNet ? _capNet : (old ? _grey : kGood)),
                  const SizedBox(width: 6),
                  const Text('Надворі', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '· $src',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ),
                  if (caps.isNotEmpty) ...[const SizedBox(width: 8), CapsRow(caps, on: !old, net: fromNet)],
                  const Spacer(),
                  if (tag != null) TagWho(tag, size: 13),
                  if (tag?.hearRssi != null) ...[
                    const SizedBox(width: 4),
                    SignalBars(tag!.hearRssi, color: tag.link == 'gaps' ? kWarn : kGood),
                  ],
                ],
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    t == null ? '—' : deg(t),
                    style: TextStyle(fontSize: 42, height: 1.1, fontWeight: FontWeight.w400, color: old ? _old : null),
                  ),
                  if (day != null) ...[
                    const SizedBox(width: 10),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('↑${deg(day.max)}', style: const TextStyle(fontSize: 12, color: kMaxColor)),
                        Text('↓${deg(day.min)}', style: const TextStyle(fontSize: 12, color: kMinColor)),
                      ],
                    ),
                  ],
                  const Spacer(),
                  if (fc != null) WxPicture(code: fc.code, night: night, size: 60),
                ],
              ),
              if (feels != null)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    children: [
                      Icon(
                        feels < 9 ? Icons.severe_cold : (feels >= 26 ? Icons.wb_sunny_outlined : Icons.thermostat),
                        size: 16,
                        color: feels < 9 ? _blue : (feels >= 26 ? kWarn : kGood),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: 'відчувається ${deg(feels, dig: 0)}',
                                style: TextStyle(color: feels < 9 ? _blue : null, fontWeight: FontWeight.w500),
                              ),
                              if (zone != null)
                                TextSpan(
                                  text: ' · ${_advice[zone.$3] ?? bandName('feels_out', zone.$3)}',
                                  style: const TextStyle(color: kMuted),
                                ),
                            ],
                          ),
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 4),
              DefaultTextStyle.merge(
                style: const TextStyle(color: kMuted, fontSize: 12.5),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (h != null) _iconText(Icons.water_drop_outlined, '${h.round()}%'),
                    if (wind != null) Text('вітер ${wind.round()} км/год'),
                    if (pressure != null) _iconText(Icons.speed, '${pressure.round()} гПа${_trend(st)}'),
                  ],
                ),
              ),
              if (fc != null && fc.hours.isNotEmpty) ...[
                const SizedBox(height: 10),
                _Hours(fc: fc, now: now, night: _night),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static Widget _iconText(IconData i, String t) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(i, size: 13, color: kMuted),
      const SizedBox(width: 3),
      Text(t),
    ],
  );

  /// «, росте» / «, падає» / «, рівний» — за 3 год із доби станції.
  static String _trend(Station st) {
    final l = st.day['pressure'];
    if (l == null || l.length < 2) return '';
    final last = l.last;
    if (last.length < 2) return '';
    final want = last[0] - 3 * 3600;
    List<double>? ago;
    for (final p in l) {
      if (p.length > 1 && p[0] <= want) ago = p;
    }
    if (ago == null) return '';
    final d = last[1] - ago[1];
    return d >= 1 ? ', росте' : (d <= -1 ? ', падає' : ', рівний');
  }
}

/// Прогноз на кілька годин: зараз і далі через 3 год — картинка, температура, опади.
class _Hours extends StatelessWidget {
  const _Hours({required this.fc, required this.now, required this.night});
  final Forecast fc;
  final DateTime now;
  final bool Function(DateTime) night;

  @override
  Widget build(BuildContext context) {
    final next = [
      for (final e in fc.hours)
        if (e.$1.isAfter(now)) e,
    ];
    final cells = <(String, int?, double?, int?, DateTime)>[
      ('зараз', fc.code, fc.t, null, now),
      for (var i = 2; i < next.length && i <= 11; i += 3)
        ('${_two(next[i].$1.hour)}:00', fc.codeAt(next[i].$1), next[i].$2, next[i].$3, next[i].$1),
    ];
    if (cells.length < 2) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.04), borderRadius: BorderRadius.circular(12)),
      child: Row(
        children: [
          for (final (label, code, t, pp, at) in cells.take(4))
            Expanded(
              child: Column(
                children: [
                  Text(label, style: const TextStyle(color: kMuted, fontSize: 11.5)),
                  const SizedBox(height: 4),
                  WxPicture(code: _withRain(code, pp), night: night(at), size: 24),
                  const SizedBox(height: 4),
                  Text(
                    '${t == null ? '—' : deg(t, dig: 0)}${(pp ?? 0) >= 50 ? ' ${_wetWord(code, t)}' : ''}',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: (pp ?? 0) >= 50 ? _blue : null),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Коду години немає, а дощ імовірний — показати дощ.
  static int? _withRain(int? code, int? pp) => code == null && (pp ?? 0) >= 50 ? 61 : code;

  static String _wetWord(int? code, double? t) {
    if (code != null && code >= 95) return 'гроза';
    if (code != null && ((code >= 71 && code <= 77) || code == 85 || code == 86)) return 'сніг';
    return (t ?? 5) <= 0 ? 'сніг' : 'дощ';
  }
}

/// Картинка погоди за кодом WMO: сонце, сонце за хмарою, хмара, дощ, сніг, гроза, туман; уночі — місяць.
class WxPicture extends StatelessWidget {
  const WxPicture({super.key, required this.code, this.night = false, this.size = 56});
  final int? code;
  final bool night;
  final double size;

  static const _sun = Color(0xFFFFD36B),
      _moon = Color(0xFFDCE5FF),
      _cloud = Color(0xFFC3D0E2),
      _drop = Color(0xFF7FB2FF);

  @override
  Widget build(BuildContext context) {
    final c = code ?? 3;
    final s = size;
    Widget at(Alignment a, IconData i, double k, Color col) => Align(
      alignment: a,
      child: Icon(i, size: s * k, color: col),
    );
    final sky = night ? Icons.nightlight_round : Icons.wb_sunny;
    final skyColor = night ? _moon : _sun;
    final parts = switch (c) {
      0 => [at(Alignment.center, sky, 0.86, skyColor)],
      1 => [at(Alignment.center, sky, 0.8, skyColor), at(const Alignment(0.9, 0.9), Icons.cloud, 0.42, _cloud)],
      2 => [
        at(const Alignment(-0.9, -0.9), sky, 0.62, skyColor),
        at(const Alignment(0.8, 0.6), Icons.cloud, 0.78, _cloud),
      ],
      45 || 48 => [at(Alignment.center, Icons.foggy, 0.86, _cloud)],
      >= 95 => [at(Alignment.center, Icons.thunderstorm, 0.86, _sun)],
      (>= 71 && <= 77) || 85 || 86 => [
        at(const Alignment(0, -0.6), Icons.cloud, 0.8, _cloud),
        at(const Alignment(0, 1), Icons.ac_unit, 0.36, Colors.white),
      ],
      >= 51 => [
        at(const Alignment(0, -0.7), Icons.cloud, 0.8, _cloud),
        at(const Alignment(-0.45, 1), Icons.water_drop, 0.3, _drop),
        at(const Alignment(0.45, 1), Icons.water_drop, 0.3, _drop),
      ],
      _ => [at(Alignment.center, Icons.cloud, 0.86, _cloud)],
    };
    final (_, desc) = WeatherSync.wmo(code);
    return Semantics(
      label: desc.isEmpty ? null : desc,
      child: SizedBox(
        width: s,
        height: s,
        child: Stack(children: parts),
      ),
    );
  }
}

// ───────────────────────────── Кімнати ─────────────────────────────

/// Плитки кімнат з перемикачем «Коротко / Детально» на весь розділ.
class HouseRooms extends StatelessWidget {
  const HouseRooms({super.key, required this.station, required this.rooms, this.onAll, this.preview = false});
  final Station station;
  final List<Room> rooms;
  final VoidCallback? onAll;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final full = HouseView.full.value;
    final rows = <Widget>[];
    for (var i = 0; i < rooms.length; i += 2) {
      Widget tile(Room r) => RoomTile(
        key: ValueKey('tile/${r.title}'),
        room: r,
        station: station,
        full: full,
        onTap: preview ? null : () => _openRoom(context, station, r),
        onLongPress: preview ? null : () => showRoomTileMenu(context, station, r),
      );
      rows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: tile(rooms[i])),
                const SizedBox(width: 10),
                Expanded(child: i + 1 < rooms.length ? tile(rooms[i + 1]) : const SizedBox.shrink()),
              ],
            ),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 0, 8),
          child: LayoutBuilder(
            builder: (context, box) => Row(
              children: [
                // вузький телефон чи великий шрифт — без підпису: перемикач і так зрозумілий
                if (box.maxWidth >= 340 * MediaQuery.textScalerOf(context).scale(1)) ...[
                  const Text(
                    'КІМНАТИ',
                    style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(width: 10),
                ],
                _Seg(full: full, onChanged: preview ? null : HouseView.setFull),
                const SizedBox(width: 8),
                // вузький екран чи великий шрифт — посилання коротшає, а не вилазить за край
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: onAll == null
                        ? null
                        : InkWell(
                            onTap: onAll,
                            borderRadius: BorderRadius.circular(8),
                            child: const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                              child: Text(
                                'Усі датчики ›',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: kAccent, fontSize: 13),
                              ),
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
        ...rows,
        if (!preview && !HouseView.hintOff.value) const _CapsHint(),
      ],
    );
  }
}

/// Дотик до плитки: одна мітка — її сторінка; є станція — сторінка станції (поруч гортаються мітки кімнати).
void _openRoom(BuildContext context, Station st, Room r) {
  if (r.onlyTag case final t?) return openTag(context, st, t.mac);
  if (r.hasStation) return openTag(context, st, kStationSensor);
  final t = r.sources.where((s) => !s.isStation).firstOrNull?.tag;
  if (t != null) return openTag(context, st, t.mac);
  openRoom(context, st, r.title);
}

/// Затиснути плитку кімнати: одна мітка — її звичне меню (назва, де мітка, показувати на Головній,
/// налаштування); станція чи кілька датчиків — що в кімнаті, кожне зі своїм меню, і «Кімнати дому».
Future<void> showRoomTileMenu(BuildContext context, Station st, Room r) {
  if (r.onlyTag case final t?) return showTagMenu(context, st, t.mac);
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _RoomTileMenu(station: st, room: r),
  );
}

class _RoomTileMenu extends StatelessWidget {
  const _RoomTileMenu({required this.station, required this.room});
  final Station station;
  final Room room;

  @override
  Widget build(BuildContext context) {
    final r = room;
    final nav = Navigator.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(roomIconOf(r), color: r.anyFresh ? kGood : _grey),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(r.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text('У кімнаті: ${RoomTile._device(r)}', style: const TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            for (final s in r.sources)
              s.isStation
                  ? ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.router_outlined, color: s.fresh ? kGood : _grey),
                      title: Text('Станція ${s.title}'),
                      subtitle: const Text('Перенести в іншу кімнату — у «Кімнатах дому»'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        nav.pop();
                        openRooms(nav.context, station);
                      },
                    )
                  : ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(s.tag!.carry ? Icons.key_outlined : Icons.sensors, color: s.fresh ? kGood : _grey),
                      title: Text('${s.tag!.carry ? 'Брелок' : 'Мітка'} ${s.title}'),
                      subtitle: const Text('Назва, де мітка, показувати на Головній, налаштування'),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () {
                        nav.pop();
                        showTagMenu(nav.context, station, s.id);
                      },
                    ),
            const Divider(height: 20),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.edit_location_alt_outlined, color: kAccent),
              title: const Text('Кімнати дому'),
              subtitle: const Text('Що де стоїть, назви й порядок кімнат'),
              onTap: () {
                nav.pop();
                openRooms(nav.context, station);
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// «↗ вологість +34% за 5 хв» — різкий стрибок на плитці.
class _JumpLine extends StatelessWidget {
  const _JumpLine({required this.k, required this.j, required this.color});
  final String k;
  final Jump j;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final what = switch (k) {
      'humidity' => 'вологість ',
      'co2' => 'CO₂ ',
      'pm2_5' => 'пил ',
      'voc_index' => 'VOC ',
      _ => '',
    };
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Row(
        children: [
          Icon(j.up ? Icons.trending_up : Icons.trending_down, size: 15, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              '$what${RecentValues.deltaText(k, j.delta)} за ${j.minutes} хв',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// Перемикач «Коротко / Детально».
class _Seg extends StatelessWidget {
  const _Seg({required this.full, this.onChanged});
  final bool full;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    Widget btn(String label, bool on, bool value) => Semantics(
      button: true,
      selected: on,
      child: InkWell(
        onTap: onChanged == null || on ? null : () => onChanged!(value),
        child: Container(
          height: 28,
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          color: on ? const Color(0xFF1E3A52) : Colors.transparent,
          child: Text(label, style: TextStyle(fontSize: 12, color: on ? const Color(0xFFE8EEF7) : kMuted)),
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: const Color(0xFF2A3954)),
        borderRadius: BorderRadius.circular(14),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(mainAxisSize: MainAxisSize.min, children: [btn('Коротко', !full, false), btn('Детально', full, true)]),
    );
  }
}

/// Що означають значки (поки людина не закриє підказку).
class _CapsHint extends StatelessWidget {
  const _CapsHint();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 2),
    child: Row(
      children: [
        Expanded(
          child: Column(
            children: [
              const Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: 'Значки: '),
                    TextSpan(
                      text: 'зелені',
                      style: TextStyle(color: kGood, fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: ' — датчик на зв’язку, '),
                    TextSpan(
                      text: 'сірі',
                      style: TextStyle(color: _grey, fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: ' — мовчить, '),
                    TextSpan(
                      text: 'голубі',
                      style: TextStyle(color: _capNet, fontWeight: FontWeight.w600),
                    ),
                    TextSpan(text: ' — прогноз з інтернету'),
                  ],
                ),
                textAlign: TextAlign.center,
                style: TextStyle(color: kMuted, fontSize: 11.5),
              ),
              const SizedBox(height: 2),
              const Text(
                'Затисніть плитку — назва, кімната, налаштування',
                textAlign: TextAlign.center,
                style: TextStyle(color: kMuted, fontSize: 11.5),
              ),
              const SizedBox(height: 4),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 9,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('Міряє:', style: TextStyle(color: _capOn, fontSize: 11)),
                  for (final e in houseCaps.entries)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(e.value.$1, size: e.key == 'co2' ? 18 : 12, color: _capOn),
                        if (e.key != 'co2') ...[
                          const SizedBox(width: 3),
                          Text(e.value.$2, style: const TextStyle(color: _capOn, fontSize: 11)),
                        ],
                      ],
                    ),
                ],
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Зрозуміло, сховати підказку',
          onPressed: HouseView.hideHint,
          icon: const Icon(Icons.close, size: 16, color: kMuted),
          style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          constraints: const BoxConstraints.tightFor(width: 36, height: 36),
          padding: EdgeInsets.zero,
        ),
      ],
    ),
  );
}

/// Плитка кімнати. Коротко: значок (зелений — на зв'язку, сірий — мовчить), назва, температура й вологість,
/// стан словами, що міряє. Детально — ще пристрій, хто чує, сигнал, мін / макс за добу й CO₂ чи якість повітря.
/// Поза нормою — рамка кольору рівня; батарея — лише коли сідає.
class RoomTile extends StatelessWidget {
  const RoomTile({
    super.key,
    required this.room,
    required this.station,
    required this.full,
    this.onTap,
    this.onLongPress,
  });
  final Room room;
  final Station station;
  final bool full;
  final VoidCallback? onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final r = room;
    final fresh = r.anyFresh;
    final s = roomState(r);
    final ring = s.level == null || s.level == 0 ? null : normColors[s.level!];
    final t = r.best['temperature'], h = r.best['humidity'];
    // одна мітка в кімнаті й у її меню вибрано, що на картці, — перше великим, друге поруч
    final pick = r.onlyTag?.meta.show.where(r.best.containsKey).toList() ?? const <String>[];
    final mainKey = pick.isNotEmpty
        ? pick.first
        : (t != null ? 'temperature' : (h != null ? 'humidity' : r.best.keys.firstOrNull));
    final second = pick.length > 1
        ? pick[1]
        : (pick.isEmpty && mainKey == 'temperature' && h != null ? 'humidity' : null);
    final main = mainKey == null ? null : r.best[mainKey];
    final valColor = fresh ? null : _old;
    final judgeH = h != null && h.$2.fresh && !r.carry && !r.outdoor;
    final hLvl = judgeH ? normLevel('humidity', h.$1) : null;
    final hCol = !fresh ? _old : (hLvl == null || hLvl == 0 ? kMuted : normColors[hLvl]);
    final (low, batt) = _battery(r);
    final caps = roomCaps(r);
    final single = r.sources.length == 1 ? r.sources.first : null;
    final rssi = single?.tag?.hearRssi;
    final range = full && mainKey == 'temperature' && t != null ? _dayRange(r, station) : null;
    final jump = _tileJump(r);
    return Material(
      color: kHouseCard,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            // поза нормою — товста кольорова рамка, інакше — тонкий контур, щоб плитку було видно
            border: Border.all(color: ring ?? kHouseEdge, width: ring == null ? 1 : 2),
          ),
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 9),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    roomIconOf(r),
                    size: 16,
                    color: fresh ? kGood : _grey,
                    semanticLabel: fresh ? 'на зв’язку' : 'мовчить',
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      r.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: fresh ? null : kMuted),
                    ),
                  ),
                  if (low) _Batt(batt),
                ],
              ),
              // детально: пристрій, хто чує і сигнал — окремим рядком, щоб назва кімнати вміщалась
              if (full)
                Padding(
                  padding: const EdgeInsets.only(left: 21, top: 1),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _device(r),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: kMuted, fontSize: 11),
                        ),
                      ),
                      for (final src in r.sources.take(3))
                        Padding(
                          padding: const EdgeInsets.only(left: 3),
                          child: src.isStation
                              ? Icon(Icons.wifi, size: 13, color: src.fresh ? kGood : _grey, semanticLabel: 'станція')
                              : TagWho(src.tag!, size: 12),
                        ),
                      if (rssi != null) ...[
                        const SizedBox(width: 3),
                        SignalBars(rssi, color: single!.tag!.link == 'gaps' ? kWarn : kGood),
                      ],
                    ],
                  ),
                ),
              const SizedBox(height: 2),
              Row(
                children: [
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        main == null ? '—' : fmtParam(mainKey!, main.$1),
                        style: TextStyle(fontSize: 26, height: 1.15, color: valColor),
                      ),
                    ),
                  ),
                  if (!full && second == 'humidity' && h != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      '${h.$1.round()}%',
                      style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: hCol),
                    ),
                    if ((hLvl ?? 0) > 0) _Info(k: 'humidity', v: h.$1),
                  ] else if (!full && second != null && r.best[second] != null) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        fmtParam(second, r.best[second]!.$1),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: fresh ? kMuted : _old),
                      ),
                    ),
                  ],
                  if (range != null) ...[
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('↑${deg(range.$2)}', style: TextStyle(fontSize: 11.5, color: fresh ? kMaxColor : _old)),
                        Text('↓${deg(range.$1)}', style: TextStyle(fontSize: 11.5, color: fresh ? kMinColor : _old)),
                      ],
                    ),
                  ],
                ],
              ),
              if (full) _detailLine(r, h, hCol, hLvl, fresh),
              const SizedBox(height: 2),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(s.icon, size: 14, color: _levelColor(s.level)),
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      s.text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: _levelColor(s.level)),
                    ),
                  ),
                ],
              ),
              if (jump != null) _JumpLine(k: jump.$1, j: jump.$2, color: _jumpColor(r, jump.$1, jump.$2)),
              const Spacer(),
              if (caps.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: CapsRow(caps, on: fresh),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Детально: вологість (з ⓘ, коли поза нормою) і ще одне — CO₂, якість повітря або пил.
  Widget _detailLine(Room r, (num, RoomSource)? h, Color hCol, int? hLvl, bool fresh) {
    String? extra;
    Color? extraColor;
    if (r.best['co2'] case final c?) {
      extra = 'CO₂ ${c.$1.round()}';
    } else if (r.best['iaq'] case final q?) {
      extra = 'якість ${q.$1.round()}';
      final l = _iaqReady(q.$2.values) ? _iaqLevel(q.$1) : 0;
      if (fresh && l > 0) extraColor = normColors[l];
    } else if (r.best['pm2_5'] case final p?) {
      extra = 'пил ${p.$1.round()}';
    }
    if (h == null && extra == null) return const SizedBox.shrink();
    return Row(
      children: [
        if (h != null) ...[
          Icon(Icons.water_drop_outlined, size: 12, color: hCol),
          const SizedBox(width: 3),
          Text(
            '${h.$1.round()}%',
            style: TextStyle(
              fontSize: 12.5,
              color: (hLvl ?? 0) > 0 ? hCol : (fresh ? null : _old),
              fontWeight: (hLvl ?? 0) > 0 ? FontWeight.w500 : null,
            ),
          ),
          if ((hLvl ?? 0) > 0) _Info(k: 'humidity', v: h.$1),
        ],
        if (extra != null)
          Flexible(
            child: Text(
              '${h != null ? ' · ' : ''}$extra',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: extraColor ?? kMuted),
            ),
          ),
      ],
    );
  }

  /// Найпомітніший різкий стрибок у кімнаті (вологість, температура, CO₂…), відносно порогу.
  static (String, Jump)? _tileJump(Room r) {
    (String, Jump)? best;
    var score = 0.0;
    for (final k in RecentValues.keys) {
      final j = RecentValues.of(r, k);
      if (j == null) continue;
      final sc = j.delta.abs() / RecentValues.minDelta[k]!;
      if (sc > score) (best, score) = ((k, j), sc);
    }
    return best;
  }

  static Color _jumpColor(Room r, String k, Jump j) {
    final b = r.best[k];
    final l = b == null ? null : normLevel(k, b.$1);
    return l != null && l > 0 ? normColors[l] : kAccent;
  }

  static String _device(Room r) {
    if (r.sources.length == 1) {
      final s = r.sources.first;
      if (s.isStation) return 'станція ${s.title}';
      final kind = s.tag!.carry ? 'брелок' : 'мітка';
      // «Брелок», «Мітка в спальні» — слово вже в назві
      return s.title.toLowerCase().startsWith(kind) ? s.title : '$kind ${s.title}';
    }
    final n = r.sources.where((s) => !s.isStation).length;
    return [if (r.hasStation) 'станція', if (n > 0) '$n ${_plural(n, 'мітка', 'мітки', 'міток')}'].join(' і ');
  }
}

class _Batt extends StatelessWidget {
  const _Batt(this.pct);
  final num? pct;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: 4),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.battery_alert, size: 15, color: kBad, semanticLabel: 'батарея сідає'),
        if (pct != null)
          Text(
            '${pct!.round()}%',
            style: const TextStyle(color: kBad, fontSize: 11.5, fontWeight: FontWeight.w500),
          ),
      ],
    ),
  );
}

// ───────────────────────────── Пристрої ─────────────────────────────

/// Пристрої одним рядком: скільки на зв'язку і що не так (хто мовчить, у кого сідає батарея).
class HouseDevices extends StatelessWidget {
  const HouseDevices({super.key, required this.station});
  final Station station;

  @override
  Widget build(BuildContext context) {
    final st = station;
    final hasSt = st.state != null && !AppMode.tagsOnly(st);
    final stLive = hasSt && st.connected && !st.stationOffline;
    final views = AppMode.showTags(st) ? TagStore.views(st) : const <TagView>[];
    final total = (hasSt ? 1 : 0) + views.length;
    if (total == 0) return const SizedBox.shrink();
    final live = (stLive ? 1 : 0) + views.where((v) => !v.stale).length;
    // брелок, якого немає поруч, — не біда: його просто взяли з собою
    String issue(TagView v) {
      final name = '«${v.group.isNotEmpty && v.group != kCarryGroup ? v.group : v.title}»';
      final b = !v.lowBattery
          ? null
          : (v.values['battery'] == null ? 'батарея сідає' : 'батарея ${v.values['battery']!.round()}%');
      if (v.stale && !v.carry) return '$name ${quietText(v.age)}${b == null ? '' : ', $b'}';
      return '$name: $b';
    }

    final issues = <String>[
      if (hasSt && !stLive) 'станція не на зв’язку',
      for (final v in views)
        if ((v.stale && !v.carry) || v.lowBattery) issue(v),
    ];
    final n = views.length;
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => views.isEmpty ? showLinkMapSheet(context, st) : showTagsNow(context, st),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          child: Row(
            children: [
              Icon(Icons.sensors, color: issues.isEmpty ? kAccent : kWarn),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      live == total ? 'Пристрої: усі $total на зв’язку' : 'Пристрої: $live з $total на зв’язку',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      issues.isEmpty
                          ? [if (hasSt) 'станція', if (n > 0) '$n ${_plural(n, 'мітка', 'мітки', 'міток')}'].join(' і ')
                          : issues.take(2).join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: kMuted),
            ],
          ),
        ),
      ),
    );
  }
}
