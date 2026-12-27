import 'dart:async';
import 'dart:math';

import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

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

/// Колір точки і слово для легенди/підказки.
(Color, String) mapColor(Map<String, dynamic> r, MapParam p) {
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

/// Карта треку «Де я»: точки, де був телефон, кольором за вибраним параметром (повітря біля людини, погода
/// й пил з інтернету, де я був). Тап по точці — час, місце й усі значення. Карта — OpenStreetMap.
class WhereMapPage extends StatefulWidget {
  const WhereMapPage({super.key, this.param = 'src', this.station});

  /// Що показати кольором спершу (ключ з [mapParams]).
  final String param;

  /// Є — у шапці шестерня «Налаштування «Де я»», а порожня карта пояснює, що ввімкнути, і веде туди.
  /// Немає (відкрили з самих «Де я») — без цього, щоб не ходити по колу.
  final Station? station;

  @override
  State<WhereMapPage> createState() => _WhereMapPageState();
}

class _WhereMapPageState extends State<WhereMapPage> {
  static const _styleKey = 'where_map_style';
  int hours = 24;
  MapStyle style = mapStyles.first;
  late String param = widget.param;
  List<Map<String, dynamic>>? rows;
  Map<String, dynamic>? sel;
  String? err, errCode;
  WhereCfg? cfg;

  /// Чого бракує за цей час (перевірки без місця, перерви) і що на телефоні цьому причиною.
  TrackGaps? gaps;
  WhereHealth health = const WhereHealth();
  final ctl = MapController();

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      final k = p.getString(_styleKey);
      if (mounted && k != null) setState(() => style = mapStyles.firstWhere((m) => m.key == k, orElse: () => mapStyles.first));
    });
    _load();
  }

  Future<void> _setStyle(MapStyle m) async {
    setState(() => style = m);
    await (await SharedPreferences.getInstance()).setString(_styleKey, m.key);
  }

  Future<void> _load() async {
    setState(() {
      rows = null;
      sel = null;
      err = null;
      errCode = null;
      gaps = null;
    });
    WhereCfg? c;
    try {
      c = await WhereCfg.load(); // щоб порожня карта одразу сказала, чого бракує
      if (mounted) setState(() => cfg = c);
    } catch (_) {}
    unawaited(_health());
    try {
      final r = await Whereabouts.track(hours: hours, wx: true);
      if (!mounted) return;
      setState(() {
        rows = [for (final x in r) if (x['lat'] is num && x['lon'] is num) x];
        gaps = TrackGaps.of(r, every: c != null && c.listen == 'fg' ? c.every : 15);
      });
      _fit();
    } catch (e) {
      if (mounted) {
        setState(() {
          rows = [];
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

  /// Дозвіл на місце, економія батареї: перечитати (і після повернення з налаштувань Android).
  Future<void> _health() async {
    final h = await Whereabouts.health();
    if (mounted) setState(() => health = h);
  }

  /// Угорі карти: чого бракує одним рядком, тап — чому і кнопка, що це виправляє.
  Widget? _gapsBanner() {
    final g = gaps, c = cfg;
    final line = g == null ? null : gapsLine(g);
    if (g == null || c == null || line == null) return null;
    final bad = health.issues(c).isNotEmpty;
    // карта під ним світла: фон непрозорий, як у легенди, увага — рамкою й значком
    return Material(
      color: kCard.withValues(alpha: 0.95),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: bad ? BorderSide(color: kWarn.withValues(alpha: 0.8)) : BorderSide.none,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => showTrackGaps(
          context,
          gaps: g,
          cfg: c,
          health: health,
          onSetup: widget.station == null ? null : _setup,
          onFixed: _health,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(children: [
            Icon(Icons.info_outline, size: 18, color: bad ? kWarn : kMuted),
            const SizedBox(width: 8),
            Expanded(child: Text(line, style: const TextStyle(fontSize: 12))),
            const Text('Чому ›', style: TextStyle(fontSize: 12, color: kAccent)),
          ]),
        ),
      ),
    );
  }

  List<LatLng> get _pts => [for (final r in rows ?? const <Map<String, dynamic>>[]) LatLng((r['lat'] as num).toDouble(), (r['lon'] as num).toDouble())];

  void _fit() {
    final p = _pts;
    if (p.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      try {
        ctl.fitCamera(CameraFit.bounds(bounds: LatLngBounds.fromPoints(p), padding: const EdgeInsets.all(48), maxZoom: 16));
      } catch (_) {}
    });
  }

  @override
  Widget build(BuildContext context) {
    final r = rows;
    final avail = [
      for (final p in mapParams)
        if (p.key == 'src' || (r ?? const []).any((x) => mapValue(x, p.key) != null)) p,
    ];
    final cur = avail.firstWhere((p) => p.key == param, orElse: () => mapParams.first);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Карта: де я був'),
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
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: 'Оновити'),
          if (widget.station != null)
            IconButton(onPressed: _setup, icon: const Icon(Icons.tune), tooltip: 'Налаштування «Де я»'),
        ],
      ),
      body: Column(children: [
        SizedBox(
          height: 48,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6), children: [
            for (final (h, l) in const [(24, 'Доба'), (72, '3 дні'), (168, 'Тиждень'), (720, 'Місяць')])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(l),
                  selected: hours == h,
                  onSelected: (_) {
                    hours = h;
                    _load();
                  },
                ),
              ),
          ]),
        ),
        SizedBox(
          height: 44,
          child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 12), children: [
            for (final p in avail)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: Text(p.title, style: const TextStyle(fontSize: 12)),
                  selected: p.key == cur.key,
                  onSelected: (_) => setState(() => param = p.key),
                ),
              ),
          ]),
        ),
        Expanded(
          child: r == null
              ? const Center(child: CircularProgressIndicator())
              : r.isEmpty
              ? _empty()
              : Stack(children: [
                  Container(color: const Color(0xFF1B2638)), // поки не підвантажилась карта
                  FlutterMap(
                    mapController: ctl,
                    options: MapOptions(
                      initialCenter: _pts.last,
                      initialZoom: 13,
                      onTap: (_, _) => setState(() => sel = null),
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
                      PolylineLayer(polylines: [Polyline(points: _pts, strokeWidth: 2.5, color: Colors.white.withValues(alpha: 0.55))]),
                      MarkerLayer(markers: [
                        for (final (i, x) in r.indexed)
                          Marker(
                            point: _pts[i],
                            width: x == sel ? 26 : (i == r.length - 1 ? 22 : 16),
                            height: x == sel ? 26 : (i == r.length - 1 ? 22 : 16),
                            child: GestureDetector(
                              onTap: () => setState(() => sel = x),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: mapColor(x, cur).$1,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: x == sel || i == r.length - 1 ? Colors.white : Colors.black54, width: 2),
                                ),
                              ),
                            ),
                          ),
                      ]),
                      SimpleAttributionLayer.singleLink(
                        text: style.attr,
                        alignment: Alignment.topRight,
                        onTap: () => launchUrl(Uri.parse(style.attrUrl)),
                      ),
                    ],
                  ),
                  Positioned(
                    left: 8,
                    right: 8,
                    bottom: 8,
                    child: sel == null
                        ? Column(mainAxisSize: MainAxisSize.min, children: [
                            if (_gapsBanner() case final b?) Padding(padding: const EdgeInsets.only(bottom: 4), child: b),
                            _legend(r, cur),
                          ])
                        : _point(sel!),
                  ),
                ]),
        ),
      ]),
    );
  }

  /// Відкрити «Де я» (там вмикається запис місць і геолокація), а повернувшись — перечитати трек.
  Future<void> _setup() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => WhereaboutsPage(station: widget.station!)));
    if (mounted) _load();
  }

  /// Порожня карта: чому порожньо простими словами і кнопка, що це виправляє.
  Widget _empty() {
    final st = widget.station, c = cfg;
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
          'За цей час точок немає. Спробуйте «Тиждень» або «Місяць».\n'
              'Нова точка додається під час кожної перевірки «Де я».',
          'Налаштування «Де я»',
          _setup,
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
            FilledButton.icon(onPressed: go, icon: const Icon(Icons.my_location), label: Text(btn)),
          ],
        ]),
      ),
    );
  }

  /// Легенда: які кольори є на карті для вибраного параметра (і скільки точок).
  Widget _legend(List<Map<String, dynamic>> r, MapParam p) {
    final seen = <String, (Color, int)>{};
    num? lo, hi;
    for (final x in r) {
      final (c, w) = mapColor(x, p);
      final v = mapValue(x, p.key);
      if (v != null) {
        lo = lo == null ? v : min(lo, v);
        hi = hi == null ? v : max(hi, v);
      }
      if (w.isEmpty) continue;
      final o = seen[w];
      seen[w] = (c, (o?.$2 ?? 0) + 1);
    }
    String f(num v) => v.toStringAsFixed(p.nd);
    return Card(
      color: kCard.withValues(alpha: 0.92),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(
            '${p.title}${lo != null ? ' · ${f(lo)}…${f(hi!)}${p.unit}' : ''} · точок: ${r.length}',
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          if (seen.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(spacing: 10, runSpacing: 4, children: [
              for (final e in seen.entries)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(width: 10, height: 10, decoration: BoxDecoration(color: e.value.$1, shape: BoxShape.circle)),
                  const SizedBox(width: 4),
                  Text('${e.key} (${e.value.$2})', style: const TextStyle(fontSize: 11, color: kMuted)),
                ]),
            ]),
          ] else if (p.key == 'wx.t_out' || p.key == 'wx.p')
            const Text('синє — холодніше / нижче, червоне — тепліше / вище', style: TextStyle(fontSize: 11, color: kMuted)),
          const SizedBox(height: 2),
          const Text('Тап по точці — подробиці', style: TextStyle(fontSize: 11, color: kMuted)),
        ]),
      ),
    );
  }

  /// Подробиці точки: коли, де, що було.
  Widget _point(Map<String, dynamic> x) {
    final t = DateTime.fromMillisecondsSinceEpoch((x['ts'] as num).toInt() * 1000);
    final d = WhereDecision.fromJson(x);
    String hm(DateTime t) =>
        '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final vals = [
      for (final p in mapParams.skip(1))
        if (mapValue(x, p.key) != null) '${p.title}: ${mapValue(x, p.key)!.toStringAsFixed(p.nd)}${p.unit}',
    ];
    return Card(
      color: kCard.withValues(alpha: 0.95),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(whereIcon(d.src), color: srcColors[d.src] ?? kAccent),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${hm(t)} · ${d.title}', style: const TextStyle(fontWeight: FontWeight.w600)),
              if (d.why.isNotEmpty) Text(d.why, style: const TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 4),
              Text(vals.isEmpty ? 'Значень немає' : vals.join('\n'), style: const TextStyle(fontSize: 12, height: 1.35)),
            ]),
          ),
          IconButton(icon: const Icon(Icons.close, size: 18), onPressed: () => setState(() => sel = null)),
        ]),
      ),
    );
  }
}
