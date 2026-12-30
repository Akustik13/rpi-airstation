import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui show Path;

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/where_alt.dart';
import '../services/where_places.dart';
import '../services/where_track.dart';
import '../services/whereabouts.dart';
import '../station.dart';
import 'common.dart';
import 'settings_home.dart' show openConnections;
import 'where_health.dart';
import 'whereabouts_page.dart' show whereIcon, WhereaboutsPage;

/// Що можна показати кольором на карті: ключ у точці треку (air.* — повітря людини, wx.* — інтернет).
class MapParam {
  const MapParam(this.key, this.title, this.unit, {this.zone, this.nd = 0});
  final String key, title, unit;

  /// Ключ зон зі спільної шкали (common.zoneBands): тоді колір — «норма / посередньо / погано».
  final String? zone;
  final int nd;
}

const mapParams = [
  MapParam('src', 'Де я був', ''),
  // висота за тиском брелока відносно станції (рахує додаток, див. TrackAlt): над рівнем моря, а коли висота
  // дому невідома — від рівня дому
  MapParam('me.alt', 'Висота', ' м'),
  MapParam('me.up', 'Висота від дому', ' м'),
  MapParam('air.t_in', 'Температура біля мене', '°', zone: 'temperature', nd: 1),
  MapParam('air.h_in', 'Вологість біля мене', ' %', zone: 'humidity'),
  MapParam('air.co2', 'CO₂', ' ppm', zone: 'co2'),
  MapParam('air.pm25_in', 'Пил у приміщенні', ' мкг/м³', zone: 'pm2_5', nd: 1),
  MapParam('air.voc', 'VOC', '', zone: 'voc_index'),
  MapParam('wx.t_out', 'Надворі (інтернет)', '°', nd: 1),
  MapParam('wx.h_out', 'Вологість надворі', ' %', zone: 'humidity'),
  MapParam('wx.pm25_out', 'Пил надворі', ' мкг/м³', zone: 'pm2_5', nd: 1),
  MapParam('wx.pollen', 'Пилок', ' зерен/м³'),
  MapParam('wx.p', 'Тиск', ' гПа'),
  MapParam('wx.wind', 'Вітер', ' км/год'),
];

/// Значення параметра в точці треку (null — немає).
num? mapValue(Map<String, dynamic> r, String key) {
  if (key == 'src') return null;
  final dot = key.indexOf('.');
  final m = r[key.substring(0, dot)];
  if (m is! Map) return null;
  final k = key.substring(dot + 1);
  if (k == 'pollen') {
    final v = [for (final p in const ['pollen_tree', 'pollen_grass', 'pollen_weed']) if (m[p] is num) m[p] as num];
    return v.isEmpty ? null : v.reduce(max);
  }
  return m[k] is num ? m[k] as num : null;
}

const srcColors = {
  'bed': Color(0xFFA78BFA),
  'station': kAccent,
  'room': kGood,
  'keyfob': kWarn,
  'away': Color(0xFF94A3B8),
  'home': Color(0xFF2DD4BF),
};

/// Колір між опорними точками шкали (значення, колір).
Color _ramp(num v, List<(double, Color)> stops) {
  if (v <= stops.first.$1) return stops.first.$2;
  for (var i = 1; i < stops.length; i++) {
    if (v <= stops[i].$1) {
      final a = stops[i - 1], b = stops[i];
      return Color.lerp(a.$2, b.$2, (v - a.$1) / (b.$1 - a.$1))!;
    }
  }
  return stops.last.$2;
}

const _tempStops = [(-10.0, Color(0xFF3B82F6)), (5.0, Color(0xFF22D3EE)), (15.0, kGood), (25.0, kWarn), (33.0, kBad)];
const _pressStops = [(985.0, Color(0xFF60A5FA)), (1013.0, Color(0xFFA78BFA)), (1035.0, Color(0xFFF472B6))];
const _windStops = [(0.0, kGood), (20.0, kWarn), (40.0, kBad)];
const _pollenStops = [(0.0, kGood), (10.0, kWarn), (50.0, Color(0xFFFB923C)), (200.0, kBad)];
// висота — не «добре» чи «погано»: низ бірюзовий, верх помаранчевий
const _altStops = [(0.0, Color(0xFF22D3EE)), (0.5, Color(0xFFFDE047)), (1.0, Color(0xFFF97316))];

/// Чи це висота (над рівнем моря або від рівня дому).
bool isAlt(String key) => key == 'me.alt' || key == 'me.up';

/// Де висота [v] на шкалі кольорів 0..1 серед [range] (найнижче, найвище за проміжок). Шкала не вужча за
/// 20 м: на рівному місці різниця в метр-два — шум датчика, а не гори.
double altShade(num v, (double, double)? range) {
  if (range == null) return 0.5;
  final span = max(range.$2 - range.$1, 20.0), mid = (range.$1 + range.$2) / 2;
  return ((v - mid) / span + 0.5).clamp(0.0, 1.0);
}

/// Колір точки і слово для легенди/підказки. [range] — межі висоти за проміжок (для шкали висоти).
(Color, String) mapColor(Map<String, dynamic> r, MapParam p, {(double, double)? range}) {
  if (p.key == 'src') {
    final s = '${r['src'] ?? 'home'}';
    return (srcColors[s] ?? kMuted, WhereDecision.titles[s] ?? '');
  }
  final v = mapValue(r, p.key);
  if (v == null) return (kMuted, 'немає даних');
  if (p.zone != null) {
    final b = bandOf(p.zone!, v);
    if (b != null) return (bandColor(b.$3), bandName(p.zone!, b.$3));
  }
  return switch (p.key) {
    'wx.t_out' => (_ramp(v, _tempStops), ''),
    'wx.p' => (_ramp(v, _pressStops), ''),
    'wx.wind' => (_ramp(v, _windStops), v < 20 ? 'тихо' : v < 40 ? 'вітряно' : 'сильний вітер'),
    'wx.pollen' => (_ramp(v, _pollenStops), v < 10 ? 'мало' : v < 50 ? 'помірно' : 'багато'),
    'me.alt' || 'me.up' => (_ramp(altShade(v, range), _altStops), ''),
    _ => (kAccent, ''),
  };
}

/// Вигляд карти (підкладка): відкриті джерела без ключів і реєстрацій.
class MapStyle {
  const MapStyle(this.key, this.name, this.url, this.attr, this.attrUrl,
      {this.dark = false, this.maxNative = 19, this.subdomains = const []});
  final String key, name, url, attr, attrUrl;

  /// Темна: та сама OpenStreetMap, перефарбована під темний додаток (точки на ній видно краще).
  final bool dark;
  final int maxNative;
  final List<String> subdomains;
}

const mapStyles = [
  MapStyle('osm', 'Звичайна', 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', '© OpenStreetMap',
      'https://www.openstreetmap.org/copyright'),
  MapStyle('dark', 'Темна', 'https://tile.openstreetmap.org/{z}/{x}/{y}.png', '© OpenStreetMap',
      'https://www.openstreetmap.org/copyright', dark: true),
  MapStyle('topo', 'Рельєф', 'https://{s}.tile.opentopomap.org/{z}/{x}/{y}.png', '© OpenStreetMap · SRTM · OpenTopoMap',
      'https://opentopomap.org/about', maxNative: 17, subdomains: ['a', 'b', 'c']),
  // Знімок Sentinel-2 без хмар (10 м на піксель, найближче — масштаб 14): ліси, поля, місто; вулиць не видно.
  // Безкоштовно для некомерційного використання з підписом (cloudless.eox.at, CC BY-NC-SA 4.0).
  MapStyle('sat', 'Супутник', 'https://tiles.maps.eox.at/wmts/1.0.0/s2cloudless-2024_3857/default/g/{z}/{y}/{x}.jpg',
      'EOxCloudless 2024 by EOX · Copernicus Sentinel data 2024', 'https://cloudless.eox.at', maxNative: 14),
];

String _two(int v) => v.toString().padLeft(2, '0');
String _hm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';
String _num(num n, int nd) => n.toStringAsFixed(nd).replaceAll('.', ',').replaceAll('-', '−');

// ── що на карті видно ────────────────────────────────────────────────────────

/// Частина карти розміром [map], яку нічого не закриває: угорі — кнопка показника, унизу — панель
/// заввишки [panel] з її відступом від краю. Вільною лишається щонайменше третина висоти: на зовсім
/// низькому екрані (чи з дуже високою панеллю) щось таки опиниться під панеллю.
@visibleForTesting
Rect mapFree(Size map, double panel) {
  final top = min(52.0, map.height * 0.2);
  final least = max(96.0, map.height * 0.3);
  final bottom = max(map.height - panel - 16, min(map.height, top + least));
  return Rect.fromLTRB(0, top, map.width, bottom);
}

/// Кнопки «увесь трек» і «остання точка» праворуч угорі карти (дві по 48, за 8 від краю, з 36 згори) з
/// невеликим запасом: смуга завширшки [_btnW] від правого краю й заввишки [_btnH] згори.
const _btnW = 60.0, _btnH = 144.0;

/// З боків трек не підходить до краю ближче: там ще підписи зупинок.
double _sidePad(Size map) => min(64.0, map.width * 0.18);

/// Чи ляже під кнопки праворуч угорі намальоване в точці екрана [p] — значок зупинки: коло й підпис під
/// ним, на [half] у кожен бік.
@visibleForTesting
bool underButtons(Offset p, Size map, {double half = 18}) =>
    p.dx + half > map.width - _btnW && p.dx - half < map.width && p.dy > -10 && p.dy - 22 < _btnH;

/// Поля для наведення карти на трек: усе, що малюється, — лінія, точки, значки зупинок з підписами під
/// ними — має лягти у вільну частину ([mapFree]).
@visibleForTesting
EdgeInsets fitPad(Size map, double panel) {
  final free = mapFree(map, panel);
  // запас на значок (угору — пів кола) і підпис під ним — скільки дозволяє висота
  final spare = max(0.0, free.height - 80);
  final up = min(24.0, spare * 0.3), down = min(64.0, spare * 0.7);
  final side = _sidePad(map);
  return EdgeInsets.fromLTRB(side, free.top + up, side, map.height - free.bottom + down);
}

/// На скільки пікселів треба зсунути вміст карти, щоб точку екрана [p] було видно: не під панеллю, не за
/// краєм і не під кнопками. Нуль — її й так видно. Навколо точки намальовано більше, ніж вона сама: [below]
/// — скільки місця треба під нею (підпис зупинки), [half] — з боків. [center] — якщо вже зсувати, то так,
/// щоб вона стала посеред вільної частини: повзунок веде мітку далі, і видно, куди.
@visibleForTesting
Offset revealShift(Offset p, Size map, double panel, {double below = 0, double half = 4, bool center = false}) {
  const edge = 22.0;
  final free = mapFree(map, panel);
  final top = free.top + edge, bottom = max(top, free.bottom - max(edge, below));
  final side = min(_sidePad(map), max(edge, half + 4));
  var x = p.dx.clamp(side, map.width - side).toDouble(), y = p.dy.clamp(top, bottom).toDouble();
  // правий верхній кут — під кнопками: вийти з-під них нижче або лівіше, куди ближче
  final left = map.width - _btnW - half, under = _btnH + edge;
  if (x > left && y < under) {
    if (under <= bottom && under - y < x - left) {
      y = under;
    } else {
      x = left;
    }
  }
  final d = Offset(x - p.dx, y - p.dy);
  if (!center || d.distance < 2) return d;
  return Offset(map.width / 2, (top + bottom) / 2) - p;
}

/// Карта треку «Де я»: де був телефон за вибраний день (чи кілька). Зупинки — значками з тривалістю, дороги —
/// лінією; колір — за вибраним параметром (де я був, повітря біля людини, погода й пил з інтернету). Знизу —
/// шкала часу: потягнув — карта показує, де був у цю хвилину. Підкладка — OpenStreetMap.
class WhereMapPage extends StatefulWidget {
  const WhereMapPage({super.key, this.param = 'src', this.station, this.days = 1, this.day, this.select, this.point});

  /// Що показати кольором спершу (ключ з [mapParams]).
  final String param;

  /// Є — у меню «Налаштування «Де я»», а порожня карта пояснює, що ввімкнути, і веде туди.
  /// Немає (відкрили з самих «Де я») — без цього, щоб не ходити по колу.
  final Station? station;

  /// Скільки діб показати спершу (1, 3, 7 або 30) і який день останній (типово — сьогодні).
  final int days;
  final DateTime? day;

  /// Одразу показати частину треку з таким номером (зупинку чи дорогу) або точку з таким номером.
  final int? select, point;

  @override
  State<WhereMapPage> createState() => _WhereMapPageState();
}

/// Місце на карті: одна чи кілька зупинок у тому самому місці (дім зранку й увечері — один значок).
class _Place {
  _Place(this.lat, this.lon, this.name);
  final double lat, lon;

  /// Власна назва місця («Зал»); null — не назване.
  final String? name;

  /// Номери зупинок у [TrackView.parts], за часом.
  final parts = <int>[];
  Duration total = Duration.zero;

  /// На цьому масштабі поруч є довша зупинка: значок маленький, без підпису.
  bool small = false;
}

class _WhereMapPageState extends State<WhereMapPage> with SingleTickerProviderStateMixin {
  static const _styleKey = 'where_map_style';
  late TrackSpan span = TrackSpan(
    widget.day ?? DateTime.now(),
    days: TrackSpan.periodNames.containsKey(widget.days) ? widget.days : 1,
  );
  MapStyle style = mapStyles.first;
  late String param = widget.param;

  /// Трек за вибраний проміжок (null — ще вантажиться).
  TrackView? view;

  /// Вибрана точка ([TrackView.pts]) і частина треку ([TrackView.parts]), яку показує картка й шкала часу.
  int? sel, focus;
  String? err, errCode;
  WhereCfg? cfg;

  /// Чого бракує за цей час (перевірки без місця, перерви) і що на телефоні цьому причиною.
  TrackGaps? gaps;
  WhereHealth health = const WhereHealth();

  /// Висота за тиском: що вийшло порахувати, і найнижче й найвище за проміжок (для шкали кольорів).
  AltInfo alt = const AltInfo();
  (double, double)? _altRange;
  final ctl = MapController();

  /// Карта вже на екрані: поки вантажиться інший день, вона лишається (без миготіння), зникає лише трек.
  bool _mapUp = false, _first = true;

  /// З чого починає щойно збудована карта: рамка треку, а якщо її немає — центр і масштаб.
  CameraFit? _startFit;
  LatLng _center = const LatLng(50.45, 30.52);
  double _startZoom = 13;

  /// Те, що малюється з треку й вибраного параметра: кольори точок, лінії, точки доріг, місця зупинок.
  List<Color> _colors = const [];
  List<Polyline> _lines = const [];
  List<int> _road = const [], _dots = const [];
  List<_Place> _places = const [];
  Map<int, _Place> _placeOf = const {};
  double _zoom = 13;

  /// Трек із сервера (з запасом: сусідні дні гортаються без нового запиту) і власні назви місць.
  final _loader = TrackLoader();
  List<WherePlace> _named = const [];

  @override
  void initState() {
    super.initState();
    _glide = AnimationController(vsync: this, duration: const Duration(milliseconds: 260))
      ..addListener(_glideTick)
      ..addStatusListener((st) {
        if (st == AnimationStatus.completed) _goal = null;
      });
    SharedPreferences.getInstance().then((p) {
      final k = p.getString(_styleKey);
      if (mounted && k != null) setState(() => style = mapStyles.firstWhere((m) => m.key == k, orElse: () => mapStyles.first));
    });
    _load();
  }

  @override
  void dispose() {
    _glide.dispose();
    super.dispose();
  }

  Future<void> _setStyle(MapStyle m) async {
    setState(() => style = m);
    await (await SharedPreferences.getInstance()).setString(_styleKey, m.key);
  }

  MapParam get _cur {
    final v = view;
    return mapParams.firstWhere(
      (p) => p.key == param && (p.key == 'src' || (v?.pts ?? const []).any((x) => mapValue(x, p.key) != null)),
      orElse: () => mapParams.first,
    );
  }

  Future<void> _load({bool force = false}) async {
    final want = span;
    setState(() {
      view = null;
      sel = null;
      focus = null;
      err = null;
      errCode = null;
      gaps = null;
      alt = const AltInfo();
    });
    WhereCfg? c;
    try {
      c = await WhereCfg.load(); // щоб порожня карта одразу сказала, чого бракує
      if (mounted) setState(() => cfg = c);
    } catch (_) {}
    unawaited(_health());
    try {
      final named = await WherePlaces.load();
      final rows = await _loader.rows(want, force: force);
      if (!mounted || want != span) return;
      final now = DateTime.now();
      final v = TrackView.of(rows);
      setState(() {
        view = v;
        _named = named;
        gaps = TrackGaps.of(
          rows,
          every: c != null && c.listen == 'fg' ? c.every : 15,
          now: want.to.isAfter(now) ? now : want.to,
        );
        // що просили показати одразу — лише для першого треку, далі людина гортає сама
        final s = _first ? widget.select : null, p = _first ? widget.point : null;
        _first = false;
        if (p != null && p >= 0 && p < v.pts.length) {
          sel = p;
          focus = v.partOf(p);
        } else if (s != null && s >= 0 && s < v.parts.length) {
          focus = s;
        }
        _paint();
        // карти ще немає на екрані — вона збудується одразу наведеною на трек, щойно виміряємо панель
        if (!_mapUp && v.pts.isNotEmpty) _startDue = true;
      });
      if (_mapUp) _fit(part: focus);
      unawaited(_altitude(want, rows, force));
    } catch (e) {
      if (mounted && want == span) {
        setState(() {
          view = TrackView.of(const []);
          errCode = e is WhereException ? e.code : null;
          err = e is WhereException && e.code == 'old_server'
              ? 'Сервер ще не вміє «Де я» — оновіть його: Налаштування › Додаток › Оновлення'
              : e is WhereException && e.code == 'no_server'
              ? 'Карта працює через сервер — підключіть його: Налаштування › Додаток › Підключення'
              : 'Не вдалось завантажити трек: $e';
        });
      }
    }
  }

  /// Висота за тиском брелока. Рахується, коли трек уже на екрані: потрібен ще тиск станції із сервера, і
  /// карта на нього не чекає.
  Future<void> _altitude(TrackSpan want, List<Map<String, dynamic>> rows, bool force) async {
    try {
      final info = await _loader.altitude(rows, want, force: force);
      if (!mounted || want != span) return;
      setState(() {
        alt = info;
        _paint();
      });
    } catch (e) {
      debugPrint('[where] висота: $e');
    }
  }

  /// Дозвіл на місце, економія батареї: перечитати (і після повернення з налаштувань Android).
  Future<void> _health() async {
    final h = await Whereabouts.health();
    if (mounted) setState(() => health = h);
  }

  void _go(TrackSpan s) {
    if (s.day == span.day && s.days == span.days) return;
    span = s;
    _load();
  }

  /// Вибрати день: календар останніх тижнів (майбутнє й давніше, ніж віддає сервер, — недоступні).
  Future<void> _pickDay() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final first = DateTime(today.year, today.month, today.day - TrackLoader.backDays);
    final start = DateTime(first.year, first.month, first.day - (first.weekday - 1)); // понеділок
    final weeks = (today.difference(start).inHours / 24).round() ~/ 7 + 1;
    final d = await showModalBottomSheet<DateTime>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 0, 4, 2),
              child: Text('Який день показати', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 0, 4, 10),
              child: Text('Трек зберігається на сервері, карта показує останні 30 діб.', style: TextStyle(fontSize: 12, color: kMuted)),
            ),
            Row(children: [
              for (final w in TrackSpan.wd)
                Expanded(child: Center(child: Text(w, style: const TextStyle(fontSize: 12, color: kMuted)))),
            ]),
            const SizedBox(height: 4),
            for (var w = 0; w < weeks; w++)
              Row(children: [
                for (var k = 0; k < 7; k++)
                  Expanded(child: _dayCell(ctx, DateTime(start.year, start.month, start.day + w * 7 + k), first, today)),
              ]),
          ]),
        ),
      ),
    );
    if (d != null) _go(TrackSpan(d, days: span.days));
  }

  Widget _dayCell(BuildContext ctx, DateTime d, DateTime first, DateTime today) {
    final ok = !d.isBefore(first) && !d.isAfter(today);
    final inSpan = !d.isBefore(span.from) && d.isBefore(span.to);
    final isToday = TrackSpan.sameDay(d, today);
    // назва місяця — під першим числом і на початку календаря
    final mon = d.day == 1 || TrackSpan.sameDay(d, first) ? TrackSpan.monShort[d.month - 1] : (isToday ? 'сьогодні' : '');
    return Padding(
      padding: const EdgeInsets.all(2),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: ok ? () => Navigator.pop(ctx, d) : null,
        child: Container(
          height: 46,
          decoration: BoxDecoration(
            color: inSpan && ok ? kAccent.withValues(alpha: TrackSpan.sameDay(d, span.day) ? 0.9 : 0.3) : null,
            borderRadius: BorderRadius.circular(12),
            border: isToday ? Border.all(color: kAccent) : null,
          ),
          alignment: Alignment.center,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(
              '${d.day}',
              style: TextStyle(
                fontSize: 15,
                fontWeight: inSpan && ok ? FontWeight.w700 : FontWeight.w400,
                color: !ok ? kMuted.withValues(alpha: 0.35) : (TrackSpan.sameDay(d, span.day) ? Colors.black : null),
              ),
            ),
            if (mon.isNotEmpty && ok)
              Text(
                mon,
                style: TextStyle(fontSize: 9, height: 1, color: TrackSpan.sameDay(d, span.day) ? Colors.black87 : kMuted),
              ),
          ]),
        ),
      ),
    );
  }

  // ── що малювати ────────────────────────────────────────────────────────────

  static LatLng _ll(Map<String, dynamic> r) => LatLng((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble());

  /// Плавна шкала (температура надворі, тиск) дає в кожній точці свій відтінок: округлюємо, щоб сусідні
  /// відрізки дороги зливались в одну лінію, а не малювались тисячами окремих.
  static Color _snap(Color c) =>
      Color.from(alpha: 1, red: (c.r * 12).round() / 12, green: (c.g * 12).round() / 12, blue: (c.b * 12).round() / 12);

  /// Перерахувати кольори, місця й лінії (після завантаження і коли змінили параметр чи назву місця).
  void _paint() {
    final v = view;
    if (v == null) return;
    double? lo, hi;
    for (final r in v.pts) {
      final h = TrackAlt.of(r);
      if (h == null) continue;
      lo = lo == null ? h : min(lo, h);
      hi = hi == null ? h : max(hi, h);
    }
    _altRange = lo == null ? null : (lo, hi!);
    final cur = _cur;
    final smooth = cur.zone == null && cur.key != 'src';
    _colors = [
      for (final r in v.pts)
        smooth ? _snap(mapColor(r, cur, range: _altRange).$1) : mapColor(r, cur, range: _altRange).$1,
    ];

    // місця: зупинки поруч одна з одною — один значок
    final places = <_Place>[];
    final placeOf = <int, _Place>{};
    for (final (k, part) in v.parts.indexed) {
      if (!part.stop) continue;
      var pl = places.where((x) => distM((x.lat, x.lon), (part.lat, part.lon)) < TrackView.stopR).firstOrNull;
      if (pl == null) places.add(pl = _Place(part.lat, part.lon, WherePlaces.at(_named, part.lat, part.lon)?.name));
      pl.parts.add(k);
      pl.total += part.span;
      placeOf[k] = pl;
    }
    _places = places;
    _placeOf = placeOf;
    _draw();
  }

  /// Лінії доріг і їхні точки. Дорога кольором точок, перерва без перевірок — пунктиром, кінці — у значках
  /// зупинок. Коли вибрано одну дорогу, решта блякнуть і лишаються без точок: видно, про яку мова.
  void _draw() {
    final v = view;
    if (v == null) return;
    LatLng at(int i) {
      final pl = _placeOf[v.stopOf[i]];
      return pl == null ? _ll(v.pts[i]) : LatLng(pl.lat, pl.lon);
    }

    final f = focus;
    final one = f != null && !v.parts[f].stop ? f : -1;
    final casing = <Polyline>[], solid = <Polyline>[], dashed = <Polyline>[];
    final road = <int>[];
    for (final (n, m) in v.parts.indexed) {
      if (m.stop) continue;
      final dim = one >= 0 && n != one;
      var run = <LatLng>[], whole = <LatLng>[];
      Color? runColor;
      void close() {
        if (run.length > 1) {
          solid.add(Polyline(points: run, strokeWidth: dim ? 3 : 4.5, color: runColor!.withValues(alpha: dim ? 0.45 : 1)));
        }
        run = [];
        runColor = null;
      }

      void closeWhole() {
        if (whole.length > 1 && !dim) {
          casing.add(Polyline(points: whole, strokeWidth: 8, color: Colors.black.withValues(alpha: 0.55)));
        }
        whole = [];
      }

      for (var k = m.from; k < m.to; k++) {
        final a = at(k), b = at(k + 1);
        if (v.gap[k]) {
          close();
          closeWhole();
          dashed.add(Polyline(
            points: [a, b],
            strokeWidth: 2.5,
            color: Colors.white.withValues(alpha: dim ? 0.4 : 0.85),
            borderStrokeWidth: 1.5,
            borderColor: Colors.black.withValues(alpha: dim ? 0.2 : 0.55),
            pattern: StrokePattern.dashed(segments: const [8, 8]),
          ));
          continue;
        }
        // відрізок — кольором точки, з якої він виходить; перший, від зупинки, — кольором першої точки дороги
        final c = _colors[v.stopOf[k] >= 0 && k + 1 < m.to ? k + 1 : k];
        if (runColor != null && runColor != c) close();
        if (run.isEmpty) run.add(a);
        runColor = c;
        run.add(b);
        if (whole.isEmpty) whole.add(a);
        whole.add(b);
      }
      close();
      closeWhole();
      if (dim) continue;
      for (var k = m.from; k <= m.to; k++) {
        if (v.stopOf[k] < 0) road.add(k);
      }
    }
    _lines = [...casing, ...solid, ...dashed];
    // одна-єдина точка за день — ні зупинка, ні дорога, але на карті вона має бути
    _road = v.parts.isEmpty ? [for (var k = 0; k < v.pts.length; k++) k] : road;
    _declutter();
  }

  /// Що видно на цьому масштабі. Точки дороги: сусідні ближче ніж за ~22 пікселі зливаються в одну, інакше
  /// здалеку дорога — суцільна низка кружечків, під якою не видно лінії. Зупинки: де значки з підписами
  /// налізли б один на одного, повний лишається в довшої зупинки, решта — маленькі без підпису.
  void _declutter() {
    final v = view;
    if (v == null) return;
    double mpp(double lat) => 156543.03392 * cos(lat * pi / 180) / pow(2, _zoom); // метрів у пікселі
    final out = <int>[];
    (double, double)? last;
    for (final i in _road) {
      final p = TrackView.at(v.pts[i]);
      if (last == null || distM(last, p) >= 22 * mpp(p.$1)) {
        out.add(i);
        last = p;
      }
    }
    final step = (out.length / 1200).ceil().clamp(1, 1 << 20);
    _dots = [for (var i = 0; i < out.length; i += step) out[i]];

    final full = <_Place>[];
    for (final pl in [..._places]..sort((a, b) => b.total.compareTo(a.total))) {
      final m = mpp(pl.lat);
      pl.small = full.any((x) =>
          distM((pl.lat, pl.lon), (pl.lat, x.lon)) < 96 * m && distM((pl.lat, pl.lon), (x.lat, pl.lon)) < 54 * m);
      if (!pl.small) full.add(pl);
    }
  }

  void _zoomed(double z) {
    final b = (z * 2).round() / 2;
    if (b == _zoom) return;
    // подія може прийти посеред побудови кадру (карта щойно стала на місце)
    Future.microtask(() {
      if (!mounted || b == _zoom) return;
      setState(() {
        _zoom = b;
        _declutter();
      });
    });
  }

  // ── камера ─────────────────────────────────────────────────────────────────

  static const _nearZoom = 16.5;

  /// Нижня панель і розмір карти: від них залежить, яка частина карти вільна. Висоту панелі міряємо після
  /// кожного кадру — картка точки чи дороги вдвічі вища за підсумок дня.
  final _panelKey = GlobalKey();
  double _panelH = 170;
  Size? _mapSize;

  /// Карта стоїть там, куди її навели ми — на весь трек чи на частину [_fitPart], — і людина її відтоді не
  /// рухала. Поки так, усе вибране й так на видноті; а виросте панель (відкрилась картка, дорахувалась
  /// висота) — наводимо ще раз, уже на вищу панель ([_fitPanel] — на яку наводили востаннє).
  bool _auto = false;
  int? _fitPart;
  double _fitPanel = 0;

  /// Трек уже є, а карти на екрані ще немає: спершу кадр із самою панеллю — її справжня висота скаже, де
  /// вільна частина, — і вже тоді карта будується одразу наведеною на трек, без стрибка на очах.
  bool _startDue = false;

  /// Плавний рух камери: звідки й куди, і якою вона стане наприкінці (поки їде — рахуємо від кінцевої).
  late final AnimationController _glide;
  LatLng? _glideFrom, _glideTo;
  double _glideZ0 = 0, _glideZ1 = 0;
  MapCamera? _goal;

  MapCamera get _cam => _goal ?? ctl.camera;

  Size get _size => _mapSize ?? const Size(400, 640);

  void _after(VoidCallback go) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) go();
  });

  /// Перечитати висоту панелі; true — змінилась.
  bool _readPanel() {
    final h = _panelKey.currentContext?.size?.height;
    if (h == null || (h - _panelH).abs() < 1) return false;
    _panelH = h;
    return true;
  }

  /// Перевести камеру в [c] на масштабі [z]: плавно, а дрібний зсув (і коли анімації вимкнено) — одразу.
  /// Поки карта ще їде, нова ціль її не смикає: рух триває далі, вже туди.
  void _moveTo(LatLng c, double z) {
    try {
      final cam = ctl.camera;
      final going = _glide.isAnimating;
      _glide.stop();
      _goal = null;
      final px = (cam.latLngToScreenOffset(c) - cam.nonRotatedSize.center(Offset.zero)).distance;
      final near = px <= 48 && (z - cam.zoom).abs() < 0.01;
      if ((near && !going) || (MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
        ctl.move(c, z);
        return;
      }
      _glideFrom = cam.center;
      _glideZ0 = cam.zoom;
      _glideTo = c;
      _glideZ1 = z;
      _goal = cam.withPosition(center: c, zoom: z);
      _glide.forward(from: 0);
    } catch (_) {}
  }

  void _glideTick() {
    final a = _glideFrom, b = _glideTo;
    if (a == null || b == null) return;
    final t = Curves.easeOutCubic.transform(_glide.value);
    try {
      ctl.move(
        LatLng(a.latitude + (b.latitude - a.latitude) * t, a.longitude + (b.longitude - a.longitude) * t),
        _glideZ0 + (_glideZ1 - _glideZ0) * t,
      );
    } catch (_) {}
  }

  /// Людина повела карту сама: наш рух спиняється, і далі без потреби карту не чіпаємо.
  void _touched() {
    _glide.stop();
    _goal = null;
    _auto = false;
  }

  /// Як навести карту на весь трек чи одну його частину так, щоб усе лягло у вільну від панелі й кнопок
  /// частину; null — точок немає. Усе в одному місці (день удома, одна зупинка) — це місце зблизька.
  CameraFit? _fitOf(TrackView? v, int? part) {
    if (v == null || v.pts.isEmpty) return null;
    final one = part != null && part >= 0 && part < v.parts.length ? v.parts[part] : null;
    final pl = one == null ? null : _placeOf[part];
    final box = LatLngBounds.fromPoints([
      if (one == null)
        for (final r in v.pts) _ll(r)
      else
        for (var i = one.from; i <= one.to; i++) _ll(v.pts[i]),
      // значок зупинки стоїть там, де була перша зупинка в цьому місці, — до 80 м від цієї
      if (pl != null) LatLng(pl.lat, pl.lon),
    ]);
    final size = _size, pad = fitPad(size, _panelH);
    CameraFit by(EdgeInsets pad) => CameraFit.bounds(bounds: box, padding: pad, maxZoom: _nearZoom);
    final plain = by(pad);
    try {
      // значок зупинки з підписом у правому верхньому куті ліг би під кнопки: відступаємо від них лівіше
      // або нижче — як трек вийде більшим
      final cam = MapCamera(crs: const Epsg3857(), center: box.center, zoom: 12, rotation: 0, nonRotatedSize: size);
      bool hidden(CameraFit f) {
        final to = f.fit(cam);
        return _places.any(
          (p) => underButtons(to.latLngToScreenOffset(LatLng(p.lat, p.lon)), size, half: _labelHalf(p)),
        );
      }

      if (!hidden(plain)) return plain;
      final wide = _places.fold(18.0, (w, p) => max(w, _labelHalf(p)));
      CameraFit? best;
      for (final f in [
        by(pad.copyWith(right: _btnW + wide + 2)),
        if (mapFree(size, _panelH).bottom - _btnH > 200) by(pad.copyWith(top: _btnH + 24)),
      ]) {
        if (!hidden(f) && (best == null || f.fit(cam).zoom > best.fit(cam).zoom)) best = f;
      }
      return best ?? plain;
    } catch (_) {
      return plain;
    }
  }

  /// Пів ширини значка зупинки з підписом — оцінка за довжиною тексту (шрифт підпису — 11 точок).
  static double _labelHalf(_Place pl) {
    final sub = _spanShort(pl.total).length + (pl.parts.length > 1 ? 5 : 0);
    return min(_stopW / 2, max((pl.name?.length ?? 0) * 6.9, sub * 6.0) / 2 + 8);
  }

  /// Показати на карті весь трек або одну його частину. Наводимо після кадру: панель до того часу вже
  /// має нову висоту (картка дороги вища за підсумок дня).
  void _fit({int? part}) {
    _auto = true;
    _fitPart = part;
    _after(_fitNow);
  }

  void _fitNow() {
    try {
      _readPanel();
      final fit = _fitOf(view, _fitPart);
      if (fit == null) return;
      _fitPanel = _panelH;
      final to = fit.fit(_cam);
      _moveTo(to.center, to.zoom);
    } catch (_) {}
  }

  /// Показати точку посеред вільної частини карти. [minZoom] — якщо карта дрібніша, наблизити до такого масштабу.
  void _show(LatLng at, {double minZoom = 0}) {
    _auto = false;
    _after(() {
      try {
        _readPanel();
        final z = max(_cam.zoom, minZoom);
        final to = CameraFit.bounds(
          bounds: LatLngBounds.fromPoints([at]),
          padding: fitPad(_size, _panelH),
          maxZoom: z,
          minZoom: z,
        ).fit(_cam);
        _moveTo(to.center, to.zoom);
      } catch (_) {}
    });
  }

  /// Де на карті те, що вибрано, і скільки місця треба під ним і з боків: точка дороги — вона сама; точка
  /// зупинки чи вибрана зупинка — значок місця з підписом. null — вибрано дорогу цілком або нічого.
  ({LatLng at, double below, double half})? _selAt() {
    final v = view;
    if (v == null) return null;
    final s = sel, f = focus;
    final stop = s != null ? v.stopOf[s] : (f != null && v.parts[f].stop ? f : -1);
    final pl = stop < 0 ? null : _placeOf[stop];
    if (pl != null) {
      final below = (pl.name == null ? _stopH : _namedH) - _stopD / 2 + 4;
      return (at: LatLng(pl.lat, pl.lon), below: below, half: _labelHalf(pl));
    }
    return s == null ? null : (at: _ll(v.pts[s]), below: 0.0, half: 4.0);
  }

  /// Де на карті вибране (для перевірки в тестах).
  @visibleForTesting
  LatLng? get selectedAt => _selAt()?.at;

  /// Вибране опинилось під панеллю, під кнопками чи за краєм — підсунути карту, щоб його було видно:
  /// рівно настільки, а з [center] — так, щоб воно стало посеред вільної частини. [seen] — лише якщо воно
  /// зараз на екрані (панель виросла й накрила його), а не там, звідки людина сама відвела карту.
  void _reveal({bool seen = false, bool center = false}) {
    try {
      final s = _selAt();
      if (s == null) return;
      final cam = _cam, size = cam.nonRotatedSize;
      final p = cam.latLngToScreenOffset(s.at);
      if (seen && !(Offset.zero & size).contains(p)) return;
      final d = revealShift(p, size, _panelH, below: s.below, half: s.half, center: center);
      if (d.distance < 2) return;
      _auto = false;
      _moveTo(cam.screenOffsetToLatLng(size.center(Offset.zero) - d), cam.zoom);
    } catch (_) {}
  }

  /// Після кадру, в якому змінилась панель чи вибране. Карта, яку вели ми, наводиться ще раз — на вищу
  /// панель; інакше вибране, якщо його не видно, виїжджає на видноту ([center] — на середину).
  void _settle({bool seen = false, bool center = false}) {
    _readPanel();
    if (_auto && _panelH > _fitPanel + 2) {
      _fitNow();
    } else {
      _reveal(seen: seen, center: center);
    }
  }

  /// Після кожного кадру. Панель уже виміряна — можна будувати карту ([_startDue]); змінила висоту — трек
  /// чи вибране могло опинитись під нею.
  void _afterFrame() {
    if (_panelKey.currentContext == null) return;
    final changed = _readPanel();
    if (!_startDue) {
      if (changed) _settle(seen: true);
      return;
    }
    final v = view, fit = _fitOf(v, focus);
    setState(() {
      _startDue = false;
      if (v == null || fit == null) return;
      _startFit = fit;
      // масштаб визначить рамка; до того карта не тягне плитки найдрібнішого рівня дарма
      _startZoom = 12;
      _center = _ll(v.pts.last);
      _auto = true;
      _fitPart = focus;
      _fitPanel = _panelH;
    });
  }

  /// Вибрати точку. [scope] — тапнули її на карті: шкала часу переходить на її дорогу чи зупинку.
  /// [move] — вибрали шкалою чи стрілками: якщо точки не видно (за краєм, під панеллю), карта їде до неї.
  void _select(int i, {bool move = true, bool scope = false}) {
    final v = view;
    if (v == null || i < 0 || i >= v.pts.length) return;
    setState(() {
      sel = i;
      final f = focus;
      if (scope || (f != null && (i < v.parts[f].from || i > v.parts[f].to))) {
        final k = v.partOf(i);
        focus = k < 0 ? null : k;
        if (focus != f) _draw();
      }
    });
    if (move) _after(() => _settle(center: true));
  }

  /// Показати одну зупинку чи дорогу: картка й шкала часу — про неї; [fit] — ще й підсунути карту.
  void _focusOn(int part, {bool fit = true}) {
    final v = view;
    if (v == null || part < 0 || part >= v.parts.length) return;
    setState(() {
      focus = part;
      sel = null;
      _draw();
    });
    if (fit) {
      _fit(part: part);
    } else {
      _after(_settle);
    }
  }

  void _clear() {
    if (sel == null && focus == null) return;
    setState(() {
      sel = null;
      focus = null;
      _draw();
    });
  }

  @override
  Widget build(BuildContext context) {
    final v = view;
    final now = DateTime.now();
    final map = v == null ? _mapUp : v.pts.isNotEmpty;
    _mapUp = map;
    _after(_afterFrame);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Карта'),
        actions: [
          PopupMenuButton<MapStyle>(
            tooltip: 'Вигляд карти',
            icon: const Icon(Icons.layers_outlined),
            onSelected: _setStyle,
            itemBuilder: (_) => [
              for (final m in mapStyles)
                CheckedPopupMenuItem(value: m, checked: m.key == style.key, child: Text(m.name)),
            ],
          ),
          PopupMenuButton<String>(
            tooltip: 'Ще',
            onSelected: (k) => switch (k) {
              'refresh' => _load(force: true),
              'setup' => _setup(),
              _ => showWhereLog(context),
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'refresh', child: ListTile(leading: Icon(Icons.refresh), title: Text('Оновити'))),
              if (widget.station != null)
                const PopupMenuItem(
                  value: 'setup',
                  child: ListTile(leading: Icon(Icons.tune), title: Text('Налаштування «Де я»')),
                ),
              const PopupMenuItem(
                value: 'log',
                child: ListTile(leading: Icon(Icons.receipt_long_outlined), title: Text('Журнал запису')),
              ),
            ],
          ),
        ],
      ),
      body: Column(children: [
        _dayBar(now),
        Expanded(
          child: !map
              ? (v == null ? const Center(child: CircularProgressIndicator()) : _empty())
              : Stack(children: [
                  // розмір карти — для полів наведення; сам нічого не малює
                  Positioned.fill(
                    child: LayoutBuilder(builder: (_, box) {
                      _mapSize = box.biggest;
                      return const SizedBox.shrink();
                    }),
                  ),
                  Container(color: const Color(0xFF1B2638)), // поки не підвантажилась підкладка
                  if (!_startDue) // спершу кадр із самою панеллю: її висота скаже, куди наводити карту
                    FlutterMap(
                      mapController: ctl,
                      options: MapOptions(
                        initialCenter: _center,
                        initialZoom: _startZoom,
                        initialCameraFit: _startFit,
                        onTap: (_, _) => _clear(),
                        onPositionChanged: (cam, gesture) {
                          if (gesture) _touched();
                          _zoomed(cam.zoom);
                        },
                      ),
                      children: [
                        TileLayer(
                          key: ValueKey(style.key),
                          urlTemplate: style.url,
                          subdomains: style.subdomains,
                          maxNativeZoom: style.maxNative,
                          tileBuilder: style.dark ? darkModeTileBuilder : null,
                          userAgentPackageName: 'com.akustik13.airstation_app',
                        ),
                        if (v != null) PolylineLayer(polylines: _lines),
                        if (v != null) MarkerLayer(markers: _markers(v, now)),
                        SimpleAttributionLayer.singleLink(
                          text: style.attr,
                          alignment: Alignment.topRight,
                          onTap: () => launchUrl(Uri.parse(style.attrUrl)),
                        ),
                      ],
                    ),
                  if (v == null)
                    const Positioned(left: 0, right: 0, top: 0, child: LinearProgressIndicator(minHeight: 3))
                  else ...[
                    Positioned(left: 8, top: 8, child: _paramPill(v)),
                    Positioned(
                      right: 8,
                      top: 36,
                      child: Column(children: [
                        _mapButton(Icons.zoom_out_map, 'Увесь трек', () {
                          _clear();
                          _fit();
                        }),
                        const SizedBox(height: 8),
                        _mapButton(Icons.my_location, 'Остання точка', () {
                          final last = v.pts.length - 1;
                          _select(last, move: false, scope: true);
                          _show(_ll(v.pts[last]), minZoom: 15);
                        }),
                      ]),
                    ),
                    Positioned(left: 8, right: 8, bottom: 8, child: KeyedSubtree(key: _panelKey, child: _panel(v))),
                  ],
                ]),
        ),
      ]),
    );
  }

  // ── день ───────────────────────────────────────────────────────────────────

  /// Який день на карті: стрілки гортають, тап по даті — календар, праворуч — скільки діб показати.
  Widget _dayBar(DateTime now) {
    final sub = span.subtitle(now);
    final oldest = DateTime(now.year, now.month, now.day - TrackLoader.backDays);
    return Material(
      color: kCard,
      child: SizedBox(
        height: 52,
        child: Padding(
          padding: const EdgeInsets.only(left: 4, right: 8),
          child: Row(children: [
            IconButton(
              tooltip: span.days == 1 ? 'Попередній день' : 'Раніше',
              icon: const Icon(Icons.chevron_left),
              onPressed: span.from.isAfter(oldest) ? () => _go(span.shift(-1, now)) : null,
            ),
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: _pickDay,
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                      child: Text(
                        span.title(now),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Icon(Icons.calendar_today_outlined, size: 14, color: kMuted),
                  ]),
                  if (sub.isNotEmpty) Text(sub, style: const TextStyle(fontSize: 12, color: kMuted)),
                ]),
              ),
            ),
            IconButton(
              tooltip: span.days == 1 ? 'Наступний день' : 'Пізніше',
              icon: const Icon(Icons.chevron_right),
              onPressed: span.endsToday(now) ? null : () => _go(span.shift(1, now)),
            ),
            PopupMenuButton<int>(
              tooltip: 'Скільки діб показати',
              onSelected: (d) => _go(TrackSpan(span.day, days: d)),
              itemBuilder: (_) => [
                for (final e in TrackSpan.periodNames.entries)
                  CheckedPopupMenuItem(value: e.key, checked: e.key == span.days, child: Text(e.value)),
              ],
              child: Container(
                padding: const EdgeInsets.fromLTRB(12, 7, 6, 7),
                decoration: BoxDecoration(
                  border: Border.all(color: kMuted.withValues(alpha: 0.5)),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text(TrackSpan.periodNames[span.days] ?? '', style: const TextStyle(fontSize: 13)),
                  const Icon(Icons.arrow_drop_down, size: 18),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }

  // ── значки на карті ────────────────────────────────────────────────────────

  List<Marker> _markers(TrackView v, DateTime now) {
    final s = sel, f = focus;
    final lastI = v.pts.length - 1;
    // «ви тут»: остання точка свіжа (до пів години) і проміжок кінчається сьогодні
    final live = span.endsToday(now) && now.difference(TrackView.timeOf(v.pts[lastI])).inMinutes < 30;
    final hot = s != null ? v.stopOf[s] : (f != null && v.parts[f].stop ? f : -1);
    return [
      // точки дороги: маленькі, але тапати зручно (поле 28 × 28)
      for (final i in _dots)
        Marker(
          point: _ll(v.pts[i]),
          width: 28,
          height: 28,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _select(i, move: false, scope: true),
            child: Center(
              child: Container(
                width: 11,
                height: 11,
                decoration: BoxDecoration(
                  color: _colors[i],
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.5),
                  boxShadow: const [BoxShadow(color: Colors.black45, blurRadius: 2)],
                ),
              ),
            ),
          ),
        ),
      // зупинки: значок місця і скільки там пробули; повні — поверх маленьких, вибрана — поверх усіх
      for (final pass in const [0, 1, 2])
        for (final pl in _places)
          if ((pl.parts.contains(hot) ? 2 : (pl.small ? 0 : 1)) == pass)
            _placeMarker(v, pl, selected: pl.parts.contains(hot), live: live && pl.parts.contains(v.stopOf[lastI])),
      // остання точка в дорозі — «ви тут»
      if (live && v.stopOf[lastI] < 0)
        Marker(
          point: _ll(v.pts[lastI]),
          width: 30,
          height: 30,
          child: IgnorePointer(
            child: Container(
              decoration: BoxDecoration(shape: BoxShape.circle, color: kAccent.withValues(alpha: 0.25)),
              alignment: Alignment.center,
              child: Container(
                width: 15,
                height: 15,
                decoration: BoxDecoration(
                  color: kAccent,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 2.5),
                ),
              ),
            ),
          ),
        ),
      // вибрана точка дороги
      if (s != null && v.stopOf[s] < 0)
        Marker(
          point: _ll(v.pts[s]),
          width: 30,
          height: 30,
          child: IgnorePointer(
            child: Container(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _colors[s],
                border: Border.all(color: Colors.white, width: 3),
                boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 6)],
              ),
            ),
          ),
        ),
    ];
  }

  static const _stopW = 132.0, _stopH = 60.0, _namedH = 74.0, _stopD = 36.0, _smallD = 24.0;

  /// Підпис значка: «41 хв», «7 год 49 хв», а довге — «105 год».
  static String _spanShort(Duration d) => d.inHours >= 10 ? '${(d.inMinutes / 60).round()} год' : whereSpan(d);

  Marker _placeMarker(TrackView v, _Place pl, {required bool selected, required bool live}) {
    final lastPart = v.parts[pl.parts.last];
    // колір — найчастіший серед точок останньої зупинки в цьому місці
    final votes = <Color, int>{};
    for (var i = lastPart.from; i <= lastPart.to; i++) {
      votes[_colors[i]] = (votes[_colors[i]] ?? 0) + 1;
    }
    final color = votes.entries.reduce((a, b) => b.value > a.value ? b : a).key;
    final dark = color.computeLuminance() > 0.5;
    final small = pl.small && !selected;
    final d = small ? _smallD : _stopD;
    void tap() {
      // кілька зупинок в одному місці: тап гортає їх від останньої до першої
      final at = focus == null ? -1 : pl.parts.indexOf(focus!);
      _focusOn(pl.parts[at <= 0 ? pl.parts.length - 1 : at - 1], fit: false);
    }

    final circle = Container(
      width: d,
      height: d,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: selected ? Colors.white : Colors.white70, width: selected ? 3.5 : (small ? 1.5 : 2)),
        boxShadow: [
          if (selected) const BoxShadow(color: kAccent, spreadRadius: 3),
          if (live && !selected) BoxShadow(color: kAccent.withValues(alpha: 0.9), blurRadius: 12, spreadRadius: 2),
          const BoxShadow(color: Colors.black54, blurRadius: 5),
        ],
      ),
      child: Icon(whereIcon(lastPart.src), size: small ? 13 : 19, color: dark ? Colors.black87 : Colors.white),
    );
    if (small) {
      return Marker(
        point: LatLng(pl.lat, pl.lon),
        width: 32,
        height: 32,
        child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: tap, child: Center(child: circle)),
      );
    }
    final name = pl.name;
    final h = name == null ? _stopH : _namedH;
    return Marker(
      point: LatLng(pl.lat, pl.lon),
      width: _stopW,
      height: h,
      // у точці — центр кола, підпис — під ним
      alignment: Alignment(0, (h - _stopD) / h),
      child: Align(
        alignment: Alignment.topCenter,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: tap,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            circle,
            const SizedBox(height: 3),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(color: kBg.withValues(alpha: 0.88), borderRadius: BorderRadius.circular(8)),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                if (name != null)
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, height: 1.2, fontWeight: FontWeight.w700, color: Colors.white),
                  ),
                Text(
                  '${_spanShort(pl.total)}${pl.parts.length > 1 ? ' · ${pl.parts.length}×' : ''}',
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: name == null ? 11 : 10.5,
                    height: 1.2,
                    fontWeight: FontWeight.w600,
                    color: name == null ? Colors.white : Colors.white70,
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _mapButton(IconData icon, String tip, VoidCallback go) => Material(
    color: kCard.withValues(alpha: 0.95),
    shape: const CircleBorder(),
    elevation: 2,
    // розмір сталий (на телефоні він такий і є): від нього рахуємо, що на карті під кнопками
    child: IconButton(
      tooltip: tip,
      constraints: const BoxConstraints.tightFor(width: 48, height: 48),
      icon: Icon(icon, size: 20),
      onPressed: go,
    ),
  );

  // ── що показати кольором ───────────────────────────────────────────────────

  List<MapParam> _avail(TrackView v) => [
    for (final p in mapParams)
      if (p.key == 'src' || v.pts.any((x) => mapValue(x, p.key) != null)) p,
  ];

  Widget _paramPill(TrackView v) {
    final cur = _cur;
    return Material(
      color: kCard.withValues(alpha: 0.95),
      shape: const StadiumBorder(),
      elevation: 2,
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: () => _pickParam(v),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.palette_outlined, size: 17, color: kAccent),
            const SizedBox(width: 7),
            Text(cur.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const Icon(Icons.arrow_drop_down, size: 20),
          ]),
        ),
      ),
    );
  }

  /// Що показати кольором: лише те, що за цей час справді є, одразу з межами значень.
  Future<void> _pickParam(TrackView v) async {
    final cur = _cur;
    final k = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.75),
          child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 12), children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Що показати кольором', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            for (final p in _avail(v))
              ListTile(
                dense: true,
                leading: Icon(
                  p.key == cur.key ? Icons.radio_button_checked : Icons.radio_button_off,
                  color: p.key == cur.key ? kAccent : kMuted,
                ),
                title: Text(p.title, style: const TextStyle(fontSize: 15)),
                subtitle: p.key == 'src'
                    ? const Text('спальня, станція, брелок, не вдома', style: TextStyle(color: kMuted, fontSize: 12))
                    : Text(
                        '${_range(v.pts, p) ?? ''}${isAlt(p.key) ? ' · за тиском брелока' : ''}',
                        style: const TextStyle(color: kMuted, fontSize: 12),
                      ),
                onTap: () => Navigator.pop(ctx, p.key),
              ),
            // брелок тиск міряв, а порівняти нема з чим: скажемо, чому висоти в списку немає
            if (alt.noRef)
              const ListTile(
                dense: true,
                enabled: false,
                leading: Icon(Icons.terrain_outlined, color: kMuted),
                title: Text('Висота', style: TextStyle(fontSize: 15)),
                subtitle: Text(
                  'Рахується за тиском брелока відносно станції, а тиску станції за цей час на сервері немає',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
              ),
          ]),
        ),
      ),
    );
    if (k == null || !mounted) return;
    setState(() {
      param = k;
      _paint();
    });
  }

  /// «від 19,2 до 23,4°» для параметра серед [rows]; null — даних немає.
  static String? _range(Iterable<Map<String, dynamic>> rows, MapParam p) {
    num? lo, hi;
    for (final x in rows) {
      final n = mapValue(x, p.key);
      if (n == null) continue;
      lo = lo == null ? n : min(lo, n);
      hi = hi == null ? n : max(hi, n);
    }
    if (lo == null) return null;
    final a = _num(lo, p.nd), b = _num(hi!, p.nd);
    return a == b ? '$a${p.unit}' : 'від $a до $b${p.unit}';
  }

  // ── панель унизу ───────────────────────────────────────────────────────────

  Widget _panel(TrackView v) => Card(
    margin: EdgeInsets.zero,
    color: kCard.withValues(alpha: 0.97),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (sel != null) _pointCard(v, sel!) else if (focus != null) _partCard(v, focus!) else _summary(v),
        _timeline(v),
      ]),
    ),
  );

  /// Коротко про весь проміжок: дорога, зупинки, легенда кольорів, чого бракує.
  Widget _summary(TrackView v) {
    final cur = _cur;
    final seen = <String, Color>{};
    for (final (i, x) in v.pts.indexed) {
      final w = mapColor(x, cur).$2;
      if (w.isNotEmpty) seen[w] = _colors[i];
    }
    final g = gaps, c = cfg;
    final line = g == null ? null : gapsLine(g);
    final range = _range(v.pts, cur);
    // плавна шкала (висота, температура надворі) слів не має — лише «немає даних» там, де значення немає:
    // тоді показуємо межі значень, а сіре пояснюємо поруч
    const none = 'немає даних';
    final plain = range != null && seen.keys.every((w) => w == none);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Row(children: [
        Expanded(
          child: Text(
            [
              if (v.meters >= 50) 'Шлях ${_dist(v.meters, v.rough)}',
              'зупинок: ${v.stops.length}',
              'точок: ${v.pts.length}',
            ].join(' · '),
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
        ),
        TextButton.icon(
          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          onPressed: () => _list(v),
          icon: const Icon(Icons.format_list_bulleted, size: 18),
          label: const Text('Список'),
        ),
      ]),
      if (seen.isNotEmpty && !plain)
        Padding(
          padding: const EdgeInsets.only(right: 6),
          child: Wrap(spacing: 10, runSpacing: 2, children: [
            for (final e in seen.entries)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Container(width: 10, height: 10, decoration: BoxDecoration(color: e.value, shape: BoxShape.circle)),
                const SizedBox(width: 4),
                Text(e.key, style: const TextStyle(fontSize: 11.5, color: kMuted)),
              ]),
          ]),
        )
      else if (range != null)
        Text(
          '${cur.title}: $range${cur.key == 'wx.t_out' ? ' · синє — холодніше, червоне — тепліше' : ''}'
          '${isAlt(cur.key) ? ' · ${_altNote(v)}' : ''}${seen.containsKey(none) ? ' · сіре — немає даних' : ''}',
          style: const TextStyle(fontSize: 11.5, color: kMuted),
        ),
      if (line != null && c != null)
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => showTrackGaps(
            context,
            gaps: g!,
            cfg: c,
            health: health,
            onSetup: widget.station == null ? null : _setup,
            onFixed: _health,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 6, 6, 2),
            child: Row(children: [
              Icon(Icons.info_outline, size: 15, color: health.bad(c) ? kWarn : kMuted),
              const SizedBox(width: 6),
              Expanded(child: Text(line, style: const TextStyle(fontSize: 11.5, color: kMuted))),
              const Text('Чому ›', style: TextStyle(fontSize: 12, color: kAccent)),
            ]),
          ),
        ),
    ]);
  }

  /// Набір і спуск дороги за висотою її точок, м; null — висоти немає.
  static (double, double)? _climb(TrackView v, TrackPart p) {
    if (p.stop) return null;
    final hs = TrackAlt.span(v.pts, p.from, p.to);
    return hs.length < 2 ? null : TrackAlt.climb(hs);
  }

  /// «набір 48 м · спуск 12 м»; рівна дорога — «без підйомів».
  static String _climbText((double, double) c) {
    final up = c.$1.round(), down = c.$2.round();
    return up == 0 && down == 0 ? 'без підйомів' : [if (up > 0) 'набір $up м', if (down > 0) 'спуск $down м'].join(' · ');
  }

  /// Пояснення до висоти в підсумку: скільки набрано в дорогах за проміжок і звідки числа.
  String _altNote(TrackView v) {
    var up = 0.0, down = 0.0;
    for (final p in v.moves) {
      final c = _climb(v, p);
      if (c == null) continue;
      up += c.$1;
      down += c.$2;
    }
    return [
      if (up >= 1 || down >= 1) 'у дорозі ${_climbText((up, down))}',
      alt.levelled ? 'за тиском брелока' : 'за тиском брелока, рівень ще не звірено з домом',
    ].join(' · ');
  }

  String _when(DateTime a) => span.days > 1 ? '${_two(a.day)}.${_two(a.month)} ${_hm(a)}' : _hm(a);

  /// «17:40–18:00» (у кількох добах — з датою; якщо кінець іншого дня — теж з датою).
  String _fromTo(TrackPart p) =>
      '${_when(p.start)}–${TrackSpan.sameDay(p.start, p.end) ? _hm(p.end) : _when(p.end)}';

  /// «≈ 21 км/год» для дороги без перерв; null — не порахувати. Рахуємо між першою й останньою точками самої
  /// дороги: коли саме людина вийшла із зупинки, невідомо (остання перевірка там могла бути за кілька хвилин до того).
  static String? _speed(TrackView v, TrackPart p) {
    if (p.stop || p.rough || p.to - p.from < 4) return null;
    final a = p.from + 1, b = p.to - 1;
    final s = TrackView.tsOf(v.pts[b]) - TrackView.tsOf(v.pts[a]);
    var m = 0.0;
    for (var k = a; k < b; k++) {
      m += distM(TrackView.at(v.pts[k]), TrackView.at(v.pts[k + 1]));
    }
    if (s < 60 || m < 100) return null;
    final kmh = m / s * 3.6;
    return '≈ ${kmh < 10 ? _num(kmh, 1) : kmh.round()} км/год';
  }

  /// «1,9 км», а якщо частину шляху не записано — «≈ 8,8 км».
  static String _dist(double m, bool rough) => '${rough ? '≈ ' : ''}${trackDist(m)}';

  /// Власна назва місця зупинки («Зал»); null — не назване.
  String? _nameOf(TrackPart p) => p.stop ? WherePlaces.at(_named, p.lat, p.lon)?.name : null;

  /// Як зупинка зветься в списку й картках: власна назва, а без неї — що вирішив «Де я» («З брелоком»).
  String _titleOf(TrackPart p) => _nameOf(p) ?? p.title;

  /// Назвати місце зупинки («Зал», «Робота»): зупинки поруч з ним відтепер підписуються так.
  Future<void> _rename(TrackPart part) async {
    final old = _nameOf(part);
    final name = await showDialog<String>(context: context, builder: (_) => _PlaceNameDialog(old: old));
    if (name == null || !mounted) return;
    final all = WherePlaces.named(_named, name, part.lat, part.lon);
    await WherePlaces.save(all);
    if (!mounted) return;
    setState(() {
      _named = all;
      _paint();
    });
  }

  Widget _cardHead({
    required IconData icon,
    required Color color,
    required String title,
    required String sub,
    String? note,
    Widget? more,
    required VoidCallback? prev,
    required VoidCallback? next,
    required String prevTip,
    required String nextTip,
  }) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Padding(padding: const EdgeInsets.only(top: 2, right: 10), child: Icon(icon, color: color, size: 26)),
    Expanded(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
        Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
        if (note != null && note.isNotEmpty)
          Text(note, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 11.5)),
        ?more,
      ]),
    ),
    IconButton(visualDensity: VisualDensity.compact, tooltip: prevTip, icon: const Icon(Icons.chevron_left), onPressed: prev),
    IconButton(visualDensity: VisualDensity.compact, tooltip: nextTip, icon: const Icon(Icons.chevron_right), onPressed: next),
    IconButton(
      visualDensity: VisualDensity.compact,
      tooltip: 'Закрити',
      icon: const Icon(Icons.close, size: 18),
      onPressed: _clear,
    ),
  ]);

  /// Значення параметрів плитками; [approx] — це середні за зупинку чи дорогу.
  Widget _chips(List<(MapParam, num)> vals, {Map<String, dynamic>? row, bool approx = false}) => Padding(
    padding: const EdgeInsets.only(top: 5, right: 6),
    child: Wrap(spacing: 6, runSpacing: 4, children: [
      for (final (p, n) in vals)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: p.key == _cur.key && row != null
                ? mapColor(row, p, range: _altRange).$1.withValues(alpha: 0.24)
                : Colors.white.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text.rich(TextSpan(children: [
            TextSpan(text: '${_short[p.key] ?? p.title} ', style: const TextStyle(color: kMuted, fontSize: 11.5)),
            TextSpan(
              text: '${approx ? '≈ ' : ''}${_num(n, p.nd)}${p.unit}',
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ])),
        ),
    ]),
  );

  /// Подробиці вибраної точки: коли, де, що було довкола; стрілки — сусідні точки.
  Widget _pointCard(TrackView v, int i) {
    final x = v.pts[i];
    final d = WhereDecision.fromJson(x);
    final k = v.partOf(i);
    final part = k < 0 ? null : v.parts[k];
    final vals = [
      for (final p in mapParams.skip(1))
        if (mapValue(x, p.key) != null) (p, mapValue(x, p.key)!),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      _cardHead(
        icon: whereIcon(d.src),
        color: srcColors[d.src] ?? kAccent,
        title: '${_when(TrackView.timeOf(x))} · ${d.title}',
        sub: part == null
            ? ''
            : part.stop
            ? '${_nameOf(part) ?? 'Зупинка'} ${_fromTo(part)} · ${whereSpan(part.span)}'
            : 'Дорога ${_fromTo(part)} · ${_dist(part.meters, part.rough)}',
        note: d.why,
        prev: i > 0 ? () => _select(i - 1) : null,
        next: i < v.pts.length - 1 ? () => _select(i + 1) : null,
        prevTip: 'Попередня точка',
        nextTip: 'Наступна точка',
      ),
      if (vals.isNotEmpty) _chips(vals, row: x),
    ]);
  }

  /// Зупинка чи дорога цілком: коли, скільки, середнє повітря й погода; стрілки — сусідні частини дня.
  Widget _partCard(TrackView v, int k) {
    final part = v.parts[k];
    // у дороги крайні точки — це ще зупинки (повітря там кімнатне): середнє рахуємо без них
    final a = part.stop || part.to - part.from < 2 ? part.from : part.from + 1;
    final b = part.stop || part.to - part.from < 2 ? part.to : part.to - 1;
    final vals = <(MapParam, num)>[];
    for (final p in mapParams.skip(1)) {
      // середня висота дороги нічого не каже — у неї свій рядок: звідки, куди, скільки набрано
      if (!part.stop && isAlt(p.key)) continue;
      var sum = 0.0, n = 0;
      for (var i = a; i <= b; i++) {
        final x = mapValue(v.pts[i], p.key);
        if (x != null) {
          sum += x;
          n++;
        }
      }
      if (n > 0) vals.add((p, sum / n));
    }
    final speed = _speed(v, part);
    final name = _nameOf(part);
    final hs = part.stop ? const <double>[] : TrackAlt.span(v.pts, part.from, part.to);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      _cardHead(
        icon: part.stop ? whereIcon(part.src) : Icons.route_outlined,
        color: part.stop ? (srcColors[part.src] ?? kAccent) : Colors.white,
        title: part.stop ? (name ?? part.title) : 'Дорога · ${_dist(part.meters, part.rough)}',
        sub: '${_fromTo(part)} · ${whereSpan(part.span)}${speed == null ? '' : ' · $speed'}',
        note: part.rough
            ? 'Пунктир — перерва без перевірок: шлях там невідомий, відстань навпростець'
            : (name != null ? part.title : null),
        // зупинці можна дати свою назву: «Зал», «Робота»
        more: !part.stop
            ? null
            : InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () => _rename(part),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.edit_outlined, size: 14, color: kAccent),
                    const SizedBox(width: 5),
                    Text(
                      name == null ? 'Назвати це місце' : 'Змінити назву',
                      style: const TextStyle(fontSize: 12, color: kAccent),
                    ),
                  ]),
                ),
              ),
        prev: k > 0 ? () => _focusOn(k - 1) : null,
        next: k < v.parts.length - 1 ? () => _focusOn(k + 1) : null,
        prevTip: 'Що було перед цим',
        nextTip: 'Що було далі',
      ),
      // у дороги — висота: звідки, куди, скільки набрано й скинуто
      if (hs.length > 1)
        Padding(
          padding: const EdgeInsets.only(top: 3, right: 6),
          child: Row(children: [
            const Icon(Icons.terrain_outlined, size: 15, color: kMuted),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                'Висота ${_num(hs.first, 0)} → ${_num(hs.last, 0)} м · ${_climbText(TrackAlt.climb(hs))}',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
          ]),
        ),
      if (vals.isNotEmpty) _chips(vals, approx: true),
    ]);
  }

  /// Короткі підписи значень у картках.
  static const _short = {
    'me.alt': 'Висота',
    'me.up': 'Від дому',
    'air.t_in': 'Біля мене',
    'air.h_in': 'Вологість',
    'air.co2': 'CO₂',
    'air.pm25_in': 'Пил',
    'air.voc': 'VOC',
    'wx.t_out': 'Надворі',
    'wx.h_out': 'Вологість надворі',
    'wx.pm25_out': 'Пил надворі',
    'wx.pollen': 'Пилок',
    'wx.p': 'Тиск',
    'wx.wind': 'Вітер',
  };

  /// Шкала часу: смужка кольором точок (що було коли) і повзунок — потягнув, карта показує точку цієї хвилини.
  /// Коли вибрано одну дорогу чи зупинку, шкала — лише її: 15 хв дороги на шкалі цілої доби пальцем не впіймати.
  Widget _timeline(TrackView v) {
    final part = focus == null ? null : v.parts[focus!];
    final a = part?.from ?? 0, b = part?.to ?? v.pts.length - 1;
    final t0 = TrackView.tsOf(v.pts[a]), t1 = TrackView.tsOf(v.pts[b]);
    if (t1 <= t0) return const SizedBox(height: 2);
    final s = sel;
    final cur = s == null ? null : TrackView.tsOf(v.pts[s]).clamp(t0, t1);
    DateTime at(int ts) => DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    // у кількох добах краї шкали — дати, а не години
    String edge(int ts) => span.days > 1 && part == null ? '${_two(at(ts).day)}.${_two(at(ts).month)}' : _hm(at(ts));
    // вибрано висоту — над шкалою часу її профіль: та сама вісь часу, повзунок показує й точку на ньому
    final profile = isAlt(_cur.key) && TrackAlt.span(v.pts, a, b).length > 1;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      if (profile)
        Padding(
          padding: const EdgeInsets.only(left: 8, right: 14, top: 6),
          child: SizedBox(
            height: 46,
            width: double.infinity,
            child: CustomPaint(painter: _AltPainter(v, _colors, a, b, s != null && s >= a && s <= b ? s : null)),
          ),
        ),
      SizedBox(
        height: 30,
        child: Padding(
          padding: const EdgeInsets.only(left: 8, right: 14),
          child: Stack(alignment: Alignment.center, children: [
            SizedBox(height: 8, width: double.infinity, child: CustomPaint(painter: _StripPainter(v, _colors, a, b))),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 8,
                activeTrackColor: Colors.transparent,
                inactiveTrackColor: Colors.transparent,
                overlayShape: SliderComponentShape.noOverlay,
                thumbColor: cur == null ? Colors.white54 : Colors.white,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8, elevation: 3),
                trackShape: const _FullTrack(), // на всю ширину — рівно як смужка під нею
              ),
              child: Slider(
                min: t0.toDouble(),
                max: t1.toDouble(),
                value: (cur ?? t1).toDouble(),
                onChanged: (x) {
                  final i = v.nearest(x.round()).clamp(a, b);
                  if (i != sel) _select(i);
                },
              ),
            ),
          ]),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(left: 8, right: 14),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(edge(t0), style: const TextStyle(fontSize: 10.5, color: kMuted)),
          Flexible(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                cur == null ? 'потягніть, щоб побачити, де були' : _when(at(cur)),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: cur == null ? kMuted : Colors.white),
              ),
            ),
          ),
          Text(edge(t1), style: const TextStyle(fontSize: 10.5, color: kMuted)),
        ]),
      ),
    ]);
  }

  /// Список зупинок і доріг за проміжок: тап — показати на карті.
  Future<void> _list(TrackView v) async {
    final many = span.days > 1;
    final k = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        builder: (_, sc) => ListView.builder(
          controller: sc,
          padding: const EdgeInsets.only(bottom: 24),
          itemCount: v.parts.length + 1,
          itemBuilder: (_, n) {
            if (n == 0) {
              return Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(span.title(DateTime.now()), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  Text(
                    [
                      if (v.meters >= 50) 'шлях ${_dist(v.meters, v.rough)}',
                      'зупинок: ${v.stops.length}',
                      'тап — показати на карті',
                    ].join(' · '),
                    style: const TextStyle(fontSize: 12, color: kMuted),
                  ),
                ]),
              );
            }
            final i = n - 1, part = v.parts[i];
            final newDay = many && (i == 0 || !TrackSpan.sameDay(v.parts[i - 1].start, part.start));
            final color = part.stop ? (srcColors[part.src] ?? kAccent) : kMuted;
            final speed = _speed(v, part);
            final climb = _climb(v, part);
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              if (newDay)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
                  child: Text(
                    TrackSpan.dayName(part.start),
                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kMuted),
                  ),
                ),
              ListTile(
                dense: true,
                leading: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(color: color.withValues(alpha: part.stop ? 0.22 : 0.12), shape: BoxShape.circle),
                  child: Icon(part.stop ? whereIcon(part.src) : Icons.route_outlined, size: 19, color: color),
                ),
                title: Text(
                  part.stop ? _titleOf(part) : 'Дорога · ${_dist(part.meters, part.rough)}${part.rough ? ' · з перервою' : ''}',
                  style: const TextStyle(fontSize: 14.5),
                ),
                subtitle: Text(
                  [
                    '${_hm(part.start)}–${_hm(part.end)}',
                    whereSpan(part.span),
                    ?speed,
                    if (climb != null && (climb.$1 >= 1 || climb.$2 >= 1)) _climbText(climb),
                    if (_nameOf(part) != null) part.title,
                  ].join(' · '),
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right, size: 18, color: kMuted),
                onTap: () => Navigator.pop(ctx, i),
              ),
            ]);
          },
        ),
      ),
    );
    if (k != null && mounted) _focusOn(k);
  }

  /// Відкрити «Де я» (там вмикається запис місць і геолокація), а повернувшись — перечитати трек.
  Future<void> _setup() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => WhereaboutsPage(station: widget.station!)));
    if (mounted) _load(force: true);
  }

  /// Порожня карта: чому порожньо простими словами і кнопка, що це виправляє.
  Widget _empty() {
    final st = widget.station, c = cfg;
    final now = DateTime.now();
    final today = span.days == 1 && span.endsToday(now);
    final (String text, String? btn, VoidCallback? go) = switch (errCode) {
      'no_server' when st != null => (err!, 'Підключити сервер', () => openConnections(context, st)),
      _ when err != null => (err!, null, null),
      // перевірки були, але без координат: чому — нижче, з кнопкою
      _ when c != null && c.on && (gaps?.total ?? 0) > 0 => (
          'За цей час перевірок: ${gaps!.total}, але жодної з місцем, тому карта порожня.',
          st != null ? 'Налаштування «Де я»' : null,
          st != null ? _setup : null,
        ),
      _ when st == null || c == null =>
        ('Немає точок з координатами за цей час.\nУвімкніть геолокацію в «Де я» (Детально → Геолокація).', null, null),
      _ when !c.on => (
          'Тут буде видно, де ви були з телефоном і яке там було повітря.\n'
              'Щоб карта заповнювалась, увімкніть «Де я».',
          'Увімкнути «Де я»',
          _setup,
        ),
      _ when c.geo == 'off' => (
          '«Де я» знає лише, біля якої мітки ви були, — місць на карті без геолокації немає.\n'
              'Увімкніть її в «Де я» → Детально → Геолокація.',
          'Налаштування «Де я»',
          _setup,
        ),
      _ when !c.send => (
          'Карта будується на сервері, а «Де я» зараз нічого туди не надсилає.\n'
              'Увімкніть «Надсилати на сервер» у «Де я» → Детально.',
          'Налаштування «Де я»',
          _setup,
        ),
      _ => (
          today
              ? 'Сьогодні точок ще немає.\nНова точка додається під час кожної перевірки «Де я».'
              : 'За ${span.days == 1 ? 'цей день' : 'цей час'} точок немає.',
          today ? 'Показати вчора' : (span.days < 7 ? 'Показати тиждень' : null),
          today ? () => _go(span.shift(-1, now)) : (span.days < 7 ? () => _go(TrackSpan(span.day, days: 7)) : null),
        ),
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.map_outlined, size: 48, color: kMuted),
          const SizedBox(height: 12),
          Text(text, textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
          if (c != null && err == null && (gaps?.total ?? 0) > 0)
            WhereIssues(issues: health.issues(c), onSetup: st == null ? null : _setup, onFixed: _health),
          if (btn != null && go != null) ...[
            const SizedBox(height: 16),
            FilledButton(onPressed: go, child: Text(btn)),
          ],
        ]),
      ),
    );
  }
}

/// «Як назвати це місце?» → назва ('' — прибрати), null — скасовано.
class _PlaceNameDialog extends StatefulWidget {
  const _PlaceNameDialog({this.old});
  final String? old;

  @override
  State<_PlaceNameDialog> createState() => _PlaceNameDialogState();
}

class _PlaceNameDialogState extends State<_PlaceNameDialog> {
  late final ctl = TextEditingController(text: widget.old ?? '');

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Як назвати це місце?'),
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextField(
        controller: ctl,
        autofocus: true,
        maxLength: WherePlaces.maxName,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(hintText: 'Зал, Робота, Батьки…'),
        onSubmitted: (s) => Navigator.pop(context, s.trim()),
      ),
      const Text(
        'Так карта підписуватиме всі зупинки тут. Назва лишається на цьому телефоні.',
        style: TextStyle(fontSize: 12, color: kMuted),
      ),
    ]),
    actions: [
      if (widget.old != null) TextButton(onPressed: () => Navigator.pop(context, ''), child: const Text('Прибрати назву')),
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Скасувати')),
      FilledButton(onPressed: () => Navigator.pop(context, ctl.text.trim()), child: const Text('Зберегти')),
    ],
  );
}

/// Доріжка повзунка на всю ширину (без типових відступів під великий «ореол» — його тут немає).
class _FullTrack extends RoundedRectSliderTrackShape {
  const _FullTrack();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final h = sliderTheme.trackHeight ?? 8;
    return Rect.fromLTWH(offset.dx, offset.dy + (parentBox.size.height - h) / 2, parentBox.size.width, h);
  }
}

/// Профіль висоти над шкалою часу: лінія кольором точок, під нею заливка; ліворуч — найвище й найнижче.
/// Де висоти немає (брелока не чули) або в дорозі була перерва без перевірок — лінія рветься.
class _AltPainter extends CustomPainter {
  _AltPainter(this.v, this.colors, this.a, this.b, this.sel);
  final TrackView v;
  final List<Color> colors;
  final int a, b;
  final int? sel;

  @override
  void paint(Canvas canvas, Size size) {
    final t0 = TrackView.tsOf(v.pts[a]), t1 = TrackView.tsOf(v.pts[b]);
    final hs = TrackAlt.span(v.pts, a, b);
    if (t1 <= t0 || hs.length < 2) return;
    final lo = hs.reduce(min), hi = hs.reduce(max);
    // вісь не вужча за 20 м (як і шкала кольорів): на рівному метр-два шуму не мають виглядати горами
    final mid = (lo + hi) / 2, half = max(hi - lo, 20.0) / 2;
    const top = 3.0, bottom = 2.0;
    double x(int i) => (TrackView.tsOf(v.pts[i]) - t0) / (t1 - t0) * size.width;
    double y(double h) => top + (1 - (h - (mid - half)) / (2 * half)) * (size.height - top - bottom);

    final r = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4));
    canvas.drawRRect(r, Paint()..color = Colors.white.withValues(alpha: 0.05));
    canvas.save();
    canvas.clipRRect(r);
    final fill = Paint()..color = Colors.white.withValues(alpha: 0.10);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    int? prev;
    for (var i = a; i <= b; i++) {
      final h = TrackAlt.of(v.pts[i]);
      if (h == null) continue;
      final p = prev;
      prev = i;
      if (p == null) continue;
      // між цими точками шлях невідомий (перерва в дорозі) — профіль там не домальовуємо
      var broken = false;
      for (var k = p; k < i; k++) {
        if (v.gap[k] && (v.stopOf[k] < 0 || v.stopOf[k] != v.stopOf[k + 1])) broken = true;
      }
      if (broken) continue;
      final x0 = x(p), x1 = x(i), y0 = y(TrackAlt.of(v.pts[p])!), y1 = y(h);
      canvas.drawPath(
        ui.Path() // Path без префікса тут — шлях на карті з latlong2
          ..moveTo(x0, size.height)
          ..lineTo(x0, y0)
          ..lineTo(x1, y1)
          ..lineTo(x1, size.height)
          ..close(),
        fill,
      );
      canvas.drawLine(Offset(x0, y0), Offset(x1, y1), line..color = colors[i]);
    }
    final s = sel;
    if (s != null) {
      final sx = x(s), sh = TrackAlt.of(v.pts[s]);
      canvas.drawLine(Offset(sx, 0), Offset(sx, size.height), Paint()..color = Colors.white.withValues(alpha: 0.55));
      if (sh != null) {
        canvas.drawCircle(Offset(sx, y(sh)), 4.5, Paint()..color = Colors.black.withValues(alpha: 0.6));
        canvas.drawCircle(Offset(sx, y(sh)), 3.2, Paint()..color = Colors.white);
      }
    }
    canvas.restore();
    void label(String text, double dy) {
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: const TextStyle(fontSize: 9.5, color: Colors.white70, shadows: [Shadow(blurRadius: 3)]),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      final at = Offset(5, dy < 0 ? size.height - tp.height - 2 : dy);
      // підкладка: напис лягає й на саму лінію (удома вона йде верхом)
      canvas.drawRRect(
        RRect.fromRectAndRadius((at & tp.size).inflate(2), const Radius.circular(4)),
        Paint()..color = const Color(0xFF111827).withValues(alpha: 0.72),
      );
      tp.paint(canvas, at);
    }

    label('${_num(hi, 0)} м', 2);
    if (hi.round() != lo.round()) label('${_num(lo, 0)} м', -1);
  }

  @override
  bool shouldRepaint(_AltPainter old) =>
      old.v != v || old.colors != colors || old.a != a || old.b != b || old.sel != sel;
}

/// Смужка часу: кожен проміжок між точками — кольором точки; перерва без перевірок у дорозі лишається порожньою.
class _StripPainter extends CustomPainter {
  _StripPainter(this.v, this.colors, this.a, this.b);
  final TrackView v;
  final List<Color> colors;
  final int a, b;

  @override
  void paint(Canvas canvas, Size size) {
    final t0 = TrackView.tsOf(v.pts[a]), t1 = TrackView.tsOf(v.pts[b]);
    final r = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(4));
    canvas.drawRRect(r, Paint()..color = Colors.white.withValues(alpha: 0.10));
    if (t1 <= t0) return;
    canvas.save();
    canvas.clipRRect(r);
    double x(int ts) => (ts - t0) / (t1 - t0) * size.width;
    final paint = Paint();
    for (var i = a; i < b; i++) {
      // перерва в дорозі — порожньо (де був, невідомо); між двома перевірками тієї самої зупинки — був там
      if (v.gap[i] && (v.stopOf[i] < 0 || v.stopOf[i] != v.stopOf[i + 1])) continue;
      final x0 = x(TrackView.tsOf(v.pts[i])), x1 = x(TrackView.tsOf(v.pts[i + 1]));
      canvas.drawRect(Rect.fromLTRB(x0, 0, max(x1, x0 + 1), size.height), paint..color = colors[i]);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StripPainter old) => old.v != v || old.colors != colors || old.a != a || old.b != b;
}
