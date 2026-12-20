import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/feels.dart';
import '../station.dart';
import 'common.dart';
import 'frame_overlay_page.dart';

/// «Своя розкладка» фоторамки (станція 7.12+, photo_style=grid, photo_grid).
/// Екран рамки — сітка 32×18 клітинок; кожен елемент займає прямокутник сітки,
/// і чим він більший, тим більші на ньому цифри. Розставляють пальцем тут, станція лише малює.
const kGridCols = 32, kGridRows = 18;

class GridItem {
  GridItem(this.k, this.x, this.y, this.w, this.h, {this.v, this.f, this.s, this.a, this.l = true, this.p = false});
  String k; // clock | date | wx | val | alerts
  int x, y, w, h;
  String? v; // val: temperature, humidity, … outdoor, tag_<MAC>
  String? f; // outdoor/мітка: t | feels | hum | p
  String? s; // outdoor/погода: auto | tag | net | icon
  String? a; // l | c | r; null — за місцем
  bool l; // підпис
  bool p; // панель під текстом

  factory GridItem.fromJson(Map m) => GridItem(
    '${m['k']}',
    (m['x'] as num?)?.toInt() ?? 0,
    (m['y'] as num?)?.toInt() ?? 0,
    (m['w'] as num?)?.toInt() ?? 4,
    (m['h'] as num?)?.toInt() ?? 2,
    v: m['v'] as String?,
    f: m['f'] as String?,
    s: m['s'] as String?,
    a: m['a'] as String?,
    l: '${m['l'] ?? 1}' != '0',
    p: '${m['p'] ?? 0}' == '1',
  );

  Map<String, dynamic> toJson() => {
    'k': k,
    'x': x,
    'y': y,
    'w': w,
    'h': h,
    if (k == 'val') 'v': v ?? 'temperature',
    if (k == 'val' && f != null && f != 't') 'f': f,
    if (s != null && (k == 'wx' || v == 'outdoor')) 's': s,
    if (a != null) 'a': a,
    if (k == 'val') 'l': l ? 1 : 0,
    if (p) 'p': 1,
  };

  GridItem copy() => GridItem.fromJson(toJson());

  /// Вирівнювання як на станції: ліва третина — ліворуч, права — праворуч, середина — по центру.
  String get align => a ?? ((x + w / 2) < kGridCols / 3 ? 'l' : ((x + w / 2) > kGridCols * 2 / 3 ? 'r' : 'c'));

  Rect get rect => Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble());

  void clamp() {
    w = w.clamp(1, kGridCols);
    h = h.clamp(1, kGridRows);
    x = x.clamp(0, kGridCols - w);
    y = y.clamp(0, kGridRows - h);
  }
}

/// Такий самий макет, як станція бере, коли photo_grid ще не задано.
const kGridStationDefault =
    '[{"k":"clock","x":1,"y":1,"w":8,"h":3},{"k":"date","x":1,"y":4,"w":5,"h":1},'
    '{"k":"wx","s":"auto","x":6,"y":4,"w":3,"h":1},'
    '{"k":"val","v":"temperature","x":26,"y":15,"w":5,"h":2,"l":1},'
    '{"k":"val","v":"co2","x":20,"y":15,"w":6,"h":2,"l":1},'
    '{"k":"alerts","x":6,"y":15,"w":14,"h":2}]';

List<GridItem> parseGrid(String? raw) {
  final src = (raw == null || raw.trim().isEmpty) ? kGridStationDefault : raw;
  try {
    return [
      for (final m in (jsonDecode(src) as List))
        if (m is Map) GridItem.fromJson(m),
    ];
  } catch (_) {
    return parseGrid(kGridStationDefault);
  }
}

String encodeGrid(List<GridItem> items) => jsonEncode([for (final i in items) i.toJson()]);

/// Що можна поставити на рамку: (k, v, f, назва, іконка).
const gridCatalog = <(String, String?, String?, String, IconData)>[
  ('clock', null, null, 'Годинник', Icons.schedule),
  ('date', null, null, 'Дата', Icons.today),
  ('wx', null, null, 'Погода', Icons.wb_cloudy_outlined),
  ('val', 'outdoor', 't', 'Надворі t°', Icons.park_outlined),
  ('val', 'outdoor', 'feels', 'Відчувається', Icons.air),
  ('val', 'outdoor', 'hum', 'Надворі %', Icons.water_drop_outlined),
  ('val', 'temperature', null, 'Вдома t°', Icons.thermostat),
  ('val', 'humidity', null, 'Вологість', Icons.water_drop),
  ('val', 'pressure', null, 'Тиск', Icons.speed),
  ('val', 'co2', null, 'CO₂', Icons.co2),
  ('val', 'voc_index', null, 'VOC', Icons.science_outlined),
  ('val', 'nox_index', null, 'NOx', Icons.science_outlined),
  ('val', 'pm2_5', null, 'PM2.5', Icons.grain),
  ('val', 'pm10', null, 'PM10', Icons.grain),
  ('alerts', null, null, 'Попередження', Icons.warning_amber_rounded),
];

const _valNames = {
  'temperature': 'Вдома t°',
  'humidity': 'Вологість',
  'pressure': 'Тиск',
  'co2': 'CO₂',
  'voc_index': 'VOC',
  'nox_index': 'NOx',
  'pm2_5': 'PM2.5',
  'pm10': 'PM10',
  'outdoor': 'Надворі',
};

String gridItemName(GridItem it, List<Map<String, dynamic>> tags) {
  switch (it.k) {
    case 'clock':
      return 'Годинник';
    case 'date':
      return 'Дата';
    case 'wx':
      return it.s == 'icon' ? 'Погода (значок)' : 'Погода';
    case 'alerts':
      return 'Попередження';
  }
  final v = it.v ?? 'temperature';
  var n = _valNames[v] ?? (tags.where((e) => frameTagKey('${e['mac']}') == v).map(frameTagName).firstOrNull ?? 'Мітка');
  if (v == 'outdoor' || v.startsWith('tag_')) {
    n += switch (it.f) {
      'feels' => ' · відчувається',
      'hum' => ' · вологість',
      'p' => ' · тиск',
      _ => v == 'outdoor' ? '' : ' · t°',
    };
    if (v == 'outdoor' && n == 'Надворі') n = 'Надворі t°';
  }
  return n;
}

Size _defSize(String k) => switch (k) {
  'clock' => const Size(8, 3),
  'date' => const Size(5, 1),
  'wx' => const Size(3, 1),
  'alerts' => const Size(14, 2),
  _ => const Size(5, 2),
};

GridItem newGridItem(String k, {String? v, String? f, List<GridItem> existing = const []}) {
  final sz = _defSize(k);
  final it = GridItem(
    k,
    0,
    0,
    sz.width.toInt(),
    sz.height.toInt(),
    v: v,
    f: f,
    s: (k == 'wx' || v == 'outdoor') ? 'auto' : null,
  );
  // перше вільне місце (зверху вниз, зліва направо), інакше — посередині
  for (var y = 1; y <= kGridRows - it.h - 1; y++) {
    for (var x = 1; x <= kGridCols - it.w - 1; x++) {
      final r = Rect.fromLTWH(x.toDouble(), y.toDouble(), it.w.toDouble(), it.h.toDouble());
      if (existing.every((e) => !e.rect.inflate(0.5).overlaps(r))) {
        it
          ..x = x
          ..y = y;
        return it;
      }
    }
  }
  it
    ..x = (kGridCols - it.w) ~/ 2
    ..y = (kGridRows - it.h) ~/ 2;
  return it;
}

/// Розкладка з налаштувань звичайного стилю — щоб, перейшовши на «Свою», нічого не загубити.
List<GridItem> gridFromSettings(Map<String, String> s) {
  final out = <GridItem>[];
  final info = s['photo_info'] ?? '1';
  final cpos = s['photo_info_pos'] ?? 'bl';
  final top = cpos[0] == 't', right = cpos[1] == 'r';
  final (cw, ch) = switch (s['photo_clock_size']) {
    's' => (6, 2),
    'l' => (10, 4),
    _ => (8, 3),
  };
  if (info != '0' && s['photo_clock'] != '0') {
    final cx = right ? kGridCols - 1 - cw : 1;
    final cy = top ? 1 : kGridRows - 1 - ch - 1;
    out.add(GridItem('clock', cx, cy, cw, ch));
    final wxOn = s['photo_wx'] != '0';
    final dw = 5, ww = wxOn ? 3 : 0;
    final dx = right ? kGridCols - 1 - dw - ww : 1;
    if (s['photo_date_fmt'] != 'off') out.add(GridItem('date', dx, cy + ch, dw, 1));
    if (wxOn) out.add(GridItem('wx', dx + dw, cy + ch, 3, 1, s: 'auto'));
  }
  if (info == '2') {
    final keys = (s['photo_sensors'] ?? '').split(',').where((e) => e.isNotEmpty).toList();
    final feels = (s['photo_tag_vals'] ?? '').contains('feels');
    final items = <GridItem>[];
    for (final k in keys) {
      items.add(GridItem('val', 0, 0, 5, 2, v: k, s: k == 'outdoor' ? 'auto' : null));
      if (k == 'outdoor' && feels) items.add(GridItem('val', 0, 0, 5, 2, v: k, f: 'feels', s: 'auto'));
    }
    // дані — у протилежному куті того самого краю, від краю всередину, по 5 клітинок
    final dpos = (s['photo_data_pos'] ?? 'auto') == 'auto' ? '${cpos[0]}${right ? 'l' : 'r'}' : s['photo_data_pos']!;
    final dTop = dpos[0] == 't', dRight = dpos[1] == 'r';
    for (var i = 0; i < items.length; i++) {
      final row = i ~/ 3, col = i % 3;
      items[i]
        ..x = dRight ? kGridCols - 1 - 5 * (col + 1) : 1 + 5 * col
        ..y = dTop ? 1 + row * 2 : kGridRows - 1 - 2 * (row + 1);
      out.add(items[i]);
    }
  }
  if (s['photo_alerts'] != '0') {
    out.add(GridItem('alerts', 9, top ? kGridRows - 3 : 1, 14, 2));
  }
  for (final i in out) {
    i.clamp();
  }
  return out;
}

/// Готові розкладки — з них зручно почати.
final gridTemplates = <(String, IconData, List<GridItem> Function())>[
  ('Лише фото', Icons.image_outlined, () => []),
  ('Годинник', Icons.schedule, () => [GridItem('clock', 1, 1, 8, 3), GridItem('date', 1, 4, 6, 1)]),
  (
    'Годинник + t°',
    Icons.thermostat,
    () => [GridItem('clock', 1, 1, 8, 3), GridItem('date', 1, 4, 5, 1), GridItem('wx', 6, 4, 3, 1, s: 'auto')],
  ),
  (
    'Великі цифри',
    Icons.format_size,
    () => [
      GridItem('clock', 20, 1, 11, 4),
      GridItem('date', 22, 5, 9, 1),
      GridItem('wx', 1, 1, 5, 3, s: 'icon'),
      GridItem('val', 1, 4, 7, 3, v: 'outdoor', s: 'auto'),
      GridItem('val', 1, 7, 7, 1, v: 'outdoor', f: 'feels', s: 'auto'),
      GridItem('val', 1, 14, 7, 3, v: 'temperature', p: true),
      GridItem('val', 25, 15, 6, 2, v: 'co2'),
    ],
  ),
  ('Усе', Icons.dashboard_outlined, () => parseGrid(kGridStationDefault)),
];

/// Дані для прев'ю: справжні зі станції, а де їх нема — приклад.
class GridData {
  GridData({required this.settings, this.sensors = const {}, this.tags = const []});
  final Map<String, String> settings;
  final Map<String, dynamic> sensors;
  final List<Map<String, dynamic>> tags;

  static String deg(num x, int d) => '${x.toStringAsFixed(d).replaceFirst('-', '−')}°';

  Color _zone(String key, num v) {
    final b = bandOf(key, v);
    return b == null ? Colors.white : bandColor(b.$3);
  }

  String time(DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    return settings['photo_time_fmt'] == '12'
        ? '${(now.hour + 11) % 12 + 1}:${two(now.minute)}'
        : '${two(now.hour)}:${two(now.minute)}';
  }

  String date(DateTime now) {
    const mon = ['січ.', 'лют.', 'бер.', 'квіт.', 'трав.', 'черв.', 'лип.', 'серп.', 'вер.', 'жовт.', 'лист.', 'груд.'];
    const ab = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'];
    String two(int v) => v.toString().padLeft(2, '0');
    return switch (settings['photo_date_fmt']) {
      'date' => '${two(now.day)}.${two(now.month)}.${now.year}',
      'short' => '${now.day} ${mon[now.month - 1]}',
      _ => '${ab[now.weekday - 1]}, ${now.day} ${mon[now.month - 1]}',
    };
  }

  Map<String, dynamic>? _tag(String key) => key == 'outdoor'
      ? tags.where((e) => e['outdoor'] == true).firstOrNull
      : tags.where((e) => frameTagKey('${e['mac']}') == key).firstOrNull;

  /// t, h, p надворі: з мітки або (приклад) з інтернету.
  (num?, num?, num?) _outdoor(String src) {
    final t = _tag('outdoor');
    final v = (t?['vals'] as Map?) ?? const {};
    if (src != 'net' && src != 'icon' && v['temperature'] != null) {
      return (v['temperature'] as num?, v['humidity'] as num?, v['pressure'] as num?);
    }
    if (src == 'tag') return (null, null, null);
    return (3, 81, 1012); // погода з інтернету — приклад
  }

  /// (підпис, значення, колір) або null.
  (String, String, Color)? value(GridItem it) {
    final v = it.v ?? 'temperature';
    if (v == 'outdoor' || v.startsWith('tag_')) {
      num? t, h, p;
      String name;
      bool out;
      if (v == 'outdoor') {
        (t, h, p) = _outdoor(it.s ?? 'auto');
        name = 'Надворі';
        out = true;
      } else {
        final e = _tag(v);
        final vals = (e?['vals'] as Map?) ?? const {};
        t = vals['temperature'] as num? ?? 20.5;
        h = vals['humidity'] as num? ?? 45;
        p = vals['pressure'] as num?;
        name = e == null ? 'Мітка' : frameTagName(e);
        out = e?['kind'] == 'outdoor';
      }
      switch (it.f) {
        case 'feels':
          final fe = out ? feelsLike(t, h, windKmh: OutdoorWind.now.value) : null;
          if (fe == null) return null;
          return (
            v == 'outdoor' ? 'Відчувається' : '$name · відчув.',
            deg(fe, 0),
            bandColor(bandOf('feels_out', fe)?.$3 ?? 0),
          );
        case 'hum':
          return h == null ? null : ('$name · вологість', '${h.round()}%', kCyan);
        case 'p':
          return p == null ? null : ('$name · тиск', '${p.round()} гПа', const Color(0xFF60A5FA));
      }
      if (t == null) return null;
      return (name, '${t.toStringAsFixed(1)}°C', out ? const Color(0xFFFB923C) : Colors.white);
    }
    final n = sensors[v] as num?;
    return switch (v) {
      'temperature' => ('Вдома', '${(n ?? 21.8).toStringAsFixed(1)}°C', Colors.white),
      'humidity' => ('Вологість', '${(n ?? 44).round()}%', kCyan),
      'pressure' => ('Тиск', '${(n ?? 1013).round()} гПа', const Color(0xFF60A5FA)),
      'co2' => ('CO₂', '${(n ?? 640).round()}', _zone('co2', n ?? 640)),
      'voc_index' => ('VOC', '${(n ?? 100).round()}', _zone('voc_index', n ?? 100)),
      'nox_index' => ('NOx', '${(n ?? 1).round()}', _zone('nox_index', n ?? 1)),
      'pm2_5' => ('PM2.5', '${(n ?? 5).round()} µg/m³', _zone('pm2_5', n ?? 5)),
      'pm10' => ('PM10', '${(n ?? 7).round()} µg/m³', _zone('pm10', n ?? 7)),
      _ => null,
    };
  }

  String? wxTemp(GridItem it) {
    if (it.s == 'icon') return null;
    final (t, _, _) = _outdoor(it.s ?? 'auto');
    return t == null ? null : deg(t, 0);
  }
}

const _sh = [Shadow(blurRadius: 10, color: Colors.black54, offset: Offset(0, 1))];

/// Вміст одного елемента: текст вписується в його прямокутник, як на станції.
class GridItemView extends StatelessWidget {
  const GridItemView({super.key, required this.item, required this.data, required this.now, this.example = true});
  final GridItem item;
  final GridData data;
  final DateTime now;
  final bool example;

  Alignment get _al => switch (item.align) {
    'l' => Alignment.centerLeft,
    'r' => Alignment.centerRight,
    _ => Alignment.center,
  };

  Widget _fit(Widget w) => FittedBox(fit: BoxFit.contain, alignment: _al, child: w);

  TextStyle _st(Color c, {bool bold = true, double size = 100}) => TextStyle(
    color: c,
    fontSize: size,
    fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
    height: 1.1,
    shadows: _sh,
  );

  @override
  Widget build(BuildContext context) {
    final it = item;
    Widget child;
    switch (it.k) {
      case 'clock':
        child = _fit(Text(data.time(now), style: _st(Colors.white)));
      case 'date':
        child = _fit(Text(data.date(now), style: _st(Colors.white)));
      case 'wx':
        final t = data.wxTemp(it);
        child = _fit(
          Text.rich(
            TextSpan(
              children: [
                const TextSpan(text: '⛅'),
                if (t != null) TextSpan(text: ' $t'),
              ],
            ),
            style: _st(Colors.white),
          ),
        );
      case 'alerts':
        if (!example) return const SizedBox();
        child = _fit(
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 14),
            decoration: BoxDecoration(
              color: const Color(0xBE0A0C14),
              borderRadius: BorderRadius.circular(60),
              border: Border.all(color: kWarn, width: 6),
            ),
            child: Text('● CO₂ 1350 ppm — провітріть', style: _st(Colors.white, size: 60)),
          ),
        );
      default:
        final v = data.value(it);
        if (v == null) {
          child = _fit(Text('—', style: _st(Colors.white54)));
          break;
        }
        final (lab, val, col) = v;
        if (it.l && it.h >= 3) {
          final cross = switch (it.align) {
            'l' => CrossAxisAlignment.start,
            'r' => CrossAxisAlignment.end,
            _ => CrossAxisAlignment.center,
          };
          child = Column(
            crossAxisAlignment: cross,
            children: [
              Expanded(flex: 28, child: _fit(Text(lab, style: _st(const Color(0xFFE2E8F0), bold: false)))),
              Expanded(flex: 72, child: _fit(Text(val, style: _st(col)))),
            ],
          );
        } else if (it.l) {
          child = _fit(
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: '$lab  ', style: _st(const Color(0xFFE2E8F0), bold: false, size: 62)),
                  TextSpan(text: val, style: _st(col)),
                ],
              ),
            ),
          );
        } else {
          child = _fit(Text(val, style: _st(col)));
        }
    }
    final body = Padding(padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 0.5), child: child);
    if (!it.p) return body;
    return DecoratedBox(
      decoration: BoxDecoration(color: const Color(0x96080C16), borderRadius: BorderRadius.circular(6)),
      child: body,
    );
  }
}

/// Рамка 16:9 з елементами (без редагування) — для прев'ю на сторінці «Що показувати на рамці».
class FrameGridView extends StatelessWidget {
  const FrameGridView({super.key, required this.items, required this.data});
  final List<GridItem> items;
  final GridData data;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    return LayoutBuilder(
      builder: (context, c) {
        final cw = c.maxWidth / kGridCols, ch = c.maxHeight / kGridRows;
        return Stack(
          children: [
            for (final it in items)
              Positioned(
                left: it.x * cw,
                top: it.y * ch,
                width: it.w * cw,
                height: it.h * ch,
                child: GridItemView(item: it, data: data, now: now),
              ),
          ],
        );
      },
    );
  }
}

/// Редактор: тягнути елемент пальцем, куточок — розмір, торкнутися — що й звідки показувати.
class FrameGridPage extends StatefulWidget {
  const FrameGridPage({super.key, required this.station, this.bg});
  final Station station;
  final Uint8List? bg;
  @override
  State<FrameGridPage> createState() => _FrameGridPageState();
}

class _FrameGridPageState extends State<FrameGridPage> {
  Station get st => widget.station;
  late List<GridItem> _items;
  final _undo = <String>[];
  int? _sel;
  Timer? _save;
  bool _dirty = false, _landscape = false;
  Offset _acc = Offset.zero;
  Rect _start = Rect.zero;

  @override
  void initState() {
    super.initState();
    final raw = st.settings['photo_grid'];
    // ще не було своєї розкладки — беремо те, що зараз налаштовано, щоб нічого не загубити
    _items = (raw == null || raw.isEmpty) && st.settings['photo_style'] != 'grid'
        ? gridFromSettings({...st.settings})
        : parseGrid(raw);
    final sel = int.tryParse(Uri.base.queryParameters['sel'] ?? '');
    if (sel != null && sel < _items.length) _sel = sel;
    if (st.settings['photo_style'] != 'grid') _queueSave(now: true);
  }

  @override
  void dispose() {
    _save?.cancel();
    if (_dirty) _flush();
    if (_landscape) SystemChrome.setPreferredOrientations([]);
    super.dispose();
  }

  void _queueSave({bool now = false}) {
    _dirty = true;
    _save?.cancel();
    _save = Timer(Duration(milliseconds: now ? 0 : 700), _flush);
  }

  Future<void> _flush() async {
    _dirty = false;
    await st.saveSettings({
      'photo_grid': encodeGrid(_items),
      'photo_style': 'grid',
      'photo_info': '2',
      if (_items.any((e) => e.k == 'alerts')) 'photo_alerts': '1',
    });
  }

  void _change(VoidCallback f, {bool undo = true}) {
    if (undo) {
      _undo.add(encodeGrid(_items));
      if (_undo.length > 40) _undo.removeAt(0);
    }
    setState(f);
    _queueSave();
  }

  GridItem? get _cur => _sel == null || _sel! >= _items.length ? null : _items[_sel!];

  @override
  Widget build(BuildContext context) {
    final data = GridData(
      settings: {...st.settings},
      sensors: (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {},
      tags: frameTags(st),
    );
    final old = !st.settings.containsKey('photo_grid') && !st.isDemo;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Своя розкладка'),
        actions: [
          IconButton(
            tooltip: 'Скасувати',
            icon: const Icon(Icons.undo),
            onPressed: _undo.isEmpty
                ? null
                : () => _change(() {
                    _items = parseGrid(_undo.removeLast());
                    _sel = null;
                  }, undo: false),
          ),
          IconButton(
            tooltip: _landscape ? 'Вертикально' : 'Горизонтально — більше місця',
            icon: const Icon(Icons.screen_rotation),
            onPressed: () {
              _landscape = !_landscape;
              SystemChrome.setPreferredOrientations(
                _landscape ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight] : [],
              );
              setState(() {});
            },
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth > c.maxHeight * 1.2 && c.maxWidth >= 560;
          final canvas = _canvas(data);
          final panel = ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              if (old)
                const Card(
                  color: Color(0x33FBBF24),
                  child: Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Станція ще не вміє свою розкладку — оновіть її до 7.12 (Налаштування › Станція › Оновлення).'),
                  ),
                ),
              ..._cur == null ? _addPanel() : _itemPanel(_cur!, data),
            ],
          );
          if (wide) {
            final w = min(c.maxWidth * 0.62, (c.maxHeight - 16) * 16 / 9);
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: SizedBox(width: w, child: canvas),
                ),
                Expanded(child: panel),
              ],
            );
          }
          return Column(
            children: [
              Padding(padding: const EdgeInsets.fromLTRB(8, 8, 8, 0), child: canvas),
              Expanded(child: panel),
            ],
          );
        },
      ),
    );
  }

  Widget _canvas(GridData data) => AspectRatio(
    aspectRatio: 16 / 9,
    child: ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: LayoutBuilder(
        builder: (context, c) {
          final cell = c.maxWidth / kGridCols;
          final now = DateTime.now();
          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _sel = null),
            child: Stack(
              children: [
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFF5B86C5), Color(0xFFE8A47C), Color(0xFF2E4636)],
                        stops: [0, 0.55, 0.56],
                      ),
                    ),
                  ),
                ),
                if (widget.bg != null)
                  Positioned.fill(
                    child: Image.memory(widget.bg!, fit: BoxFit.cover, errorBuilder: (_, _, _) => const SizedBox()),
                  ),
                Positioned.fill(child: CustomPaint(painter: _GridPainter())),
                // вибраний — зверху, щоб його завжди можна було схопити
                for (var i = 0; i < _items.length; i++)
                  if (i != _sel) _placed(i, cell, data, now),
                if (_cur != null) _placed(_sel!, cell, data, now),
                if (_cur != null) _handle(_cur!, cell),
              ],
            ),
          );
        },
      ),
    ),
  );

  Widget _placed(int i, double cell, GridData data, DateTime now) {
    final it = _items[i];
    final sel = i == _sel;
    return Positioned(
      left: it.x * cell,
      top: it.y * cell,
      width: it.w * cell,
      height: it.h * cell,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _sel = i),
        onPanStart: (_) {
          _undo.add(encodeGrid(_items));
          _acc = Offset.zero;
          _start = it.rect;
          setState(() => _sel = i);
        },
        onPanUpdate: (d) {
          _acc += d.delta;
          setState(() {
            it
              ..x = (_start.left + (_acc.dx / cell).round()).toInt()
              ..y = (_start.top + (_acc.dy / cell).round()).toInt();
            it.clamp();
          });
        },
        onPanEnd: (_) => _queueSave(),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: Border.all(color: sel ? kAccent : Colors.white38, width: sel ? 2 : 0.7),
            borderRadius: BorderRadius.circular(3),
          ),
          child: GridItemView(item: it, data: data, now: now),
        ),
      ),
    );
  }

  /// Куточок вибраного елемента: тягнути — змінити розмір.
  Widget _handle(GridItem it, double cell) {
    const s = 26.0;
    return Positioned(
      left: (it.x + it.w) * cell - s / 2 - 2,
      top: (it.y + it.h) * cell - s / 2 - 2,
      width: s,
      height: s,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (_) {
          _undo.add(encodeGrid(_items));
          _acc = Offset.zero;
          _start = it.rect;
        },
        onPanUpdate: (d) {
          _acc += d.delta;
          setState(() {
            it
              ..w = max(1, (_start.width + (_acc.dx / cell).round()).toInt()).clamp(1, kGridCols - it.x)
              ..h = max(1, (_start.height + (_acc.dy / cell).round()).toInt()).clamp(1, kGridRows - it.y);
          });
        },
        onPanEnd: (_) => _queueSave(),
        child: Center(
          child: Container(
            width: 16,
            height: 16,
            decoration: BoxDecoration(
              color: kAccent,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
            child: const Icon(Icons.open_in_full, size: 9, color: Colors.black),
          ),
        ),
      ),
    );
  }

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 6),
    child: Text(t, style: const TextStyle(color: kMuted, fontSize: 12)),
  );

  List<Widget> _addPanel() => [
    const Text(
      'Тягніть елемент пальцем, куточок — змінює розмір (більший — більші цифри). Торкніться елемента, '
      'щоб вибрати, що й звідки він показує.',
      style: TextStyle(color: kMuted, fontSize: 12),
    ),
    _label('Додати на рамку'),
    Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (k, v, f, name, icon) in gridCatalog)
          ActionChip(
            avatar: Icon(icon, size: 16),
            label: Text(name),
            onPressed: () => _add(k, v: v, f: f),
          ),
        for (final e in frameTags(st))
          if (e['outdoor'] != true)
            ActionChip(
              avatar: Icon(e['kind'] == 'outdoor' ? Icons.park_outlined : Icons.sensors, size: 16),
              label: Text(frameTagName(e)),
              onPressed: () => _add('val', v: frameTagKey('${e['mac']}'), f: 't'),
            ),
      ],
    ),
    _label('Почати з готової'),
    Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final (name, icon, make) in gridTemplates)
          ActionChip(
            avatar: Icon(icon, size: 16),
            label: Text(name),
            onPressed: () => _change(() {
              _items = make();
              _sel = null;
            }),
          ),
        ActionChip(
          avatar: const Icon(Icons.history, size: 16),
          label: const Text('Як у звичайному стилі'),
          onPressed: () => _change(() {
            _items = gridFromSettings({...st.settings});
            _sel = null;
          }),
        ),
      ],
    ),
    if (_items.isNotEmpty) ...[
      _label('На рамці зараз'),
      for (var i = 0; i < _items.length; i++)
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.drag_indicator, color: kMuted),
          title: Text(gridItemName(_items[i], frameTags(st))),
          subtitle: Text('${_items[i].w}×${_items[i].h} клітинок', style: const TextStyle(color: kMuted, fontSize: 11)),
          onTap: () => setState(() => _sel = i),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _change(() => _items.removeAt(i)),
          ),
        ),
    ],
  ];

  void _add(String k, {String? v, String? f}) {
    _change(() {
      _items.add(newGridItem(k, v: v, f: f, existing: _items));
      _sel = _items.length - 1;
    });
  }

  List<Widget> _itemPanel(GridItem it, GridData data) {
    final tags = frameTags(st);
    final isOut = it.v == 'outdoor';
    final tag = it.k == 'val' && (it.v ?? '').startsWith('tag_')
        ? tags.where((e) => frameTagKey('${e['mac']}') == it.v).firstOrNull
        : null;
    final hasFeels = isOut || tag?['kind'] == 'outdoor';
    void set(VoidCallback f) => _change(f);
    Widget chips(List<(String?, String)> opts, String? cur, ValueChanged<String?> on) => Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [for (final (k, l) in opts) ChoiceChip(label: Text(l), selected: cur == k, onSelected: (_) => on(k))],
    );
    return [
      Row(
        children: [
          Expanded(
            child: Text(gridItemName(it, tags), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          ),
          IconButton(
            tooltip: 'Копія',
            icon: const Icon(Icons.copy_outlined),
            onPressed: () => _change(() {
              final c = it.copy()
                ..x = it.x + 1
                ..y = it.y + 1;
              c.clamp();
              _items.add(c);
              _sel = _items.length - 1;
            }),
          ),
          IconButton(
            tooltip: 'Прибрати з рамки',
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _change(() {
              _items.removeAt(_sel!);
              _sel = null;
            }),
          ),
          IconButton(tooltip: 'Готово', icon: const Icon(Icons.check), onPressed: () => setState(() => _sel = null)),
        ],
      ),
      if (it.k == 'val') ...[
        _label('Що показувати'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final e in _valNames.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: it.v == e.key,
                onSelected: (_) => set(() {
                  it.v = e.key;
                  it.f = e.key == 'outdoor' ? (it.f ?? 't') : null;
                  it.s = e.key == 'outdoor' ? (it.s ?? 'auto') : null;
                }),
              ),
            for (final e in tags)
              if (e['outdoor'] != true)
                ChoiceChip(
                  avatar: const Icon(Icons.sensors, size: 16),
                  label: Text(frameTagName(e)),
                  selected: it.v == frameTagKey('${e['mac']}'),
                  onSelected: (_) => set(() {
                    it.v = frameTagKey('${e['mac']}');
                    it.f ??= 't';
                    it.s = null;
                  }),
                ),
          ],
        ),
        if (isOut || tag != null || (it.v ?? '').startsWith('tag_')) ...[
          _label('Показник'),
          chips(
            [('t', 't°'), if (hasFeels) ('feels', 'Відчувається'), ('hum', 'Вологість'), ('p', 'Тиск')],
            it.f ?? 't',
            (x) => set(() => it.f = x),
          ),
        ],
      ],
      if (it.k == 'wx' || isOut) ...[
        _label('Звідки дані'),
        chips(
          [
            ('auto', 'Мітка, а як нема — інтернет'),
            ('tag', 'Лише з мітки'),
            ('net', 'З інтернету'),
            if (it.k == 'wx') ('icon', 'Лише значок погоди'),
          ],
          it.s ?? 'auto',
          (x) => set(() => it.s = x),
        ),
        if (it.k == 'wx')
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Значок погоди завжди з інтернету; t° — звідки виберете.',
              style: TextStyle(color: kMuted, fontSize: 11),
            ),
          ),
      ],
      if (it.k == 'clock') ...[
        _label('Час'),
        chips([('24', '14:05'), ('12', '2:05')], st.settings['photo_time_fmt'] ?? '24', (x) async {
          await st.saveSettings({'photo_time_fmt': x!});
          if (mounted) setState(() {});
        }),
      ],
      if (it.k == 'date') ...[
        _label('Дата'),
        chips(
          [('full', 'Нд, 20 груд.'), ('short', '20 груд.'), ('date', '20.12.2026')],
          (st.settings['photo_date_fmt'] ?? 'full') == 'off' ? 'full' : st.settings['photo_date_fmt'] ?? 'full',
          (x) async {
            await st.saveSettings({'photo_date_fmt': x!});
            if (mounted) setState(() {});
          },
        ),
      ],
      if (it.k == 'alerts')
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
            'З\'являються лише тоді, коли щось не в нормі (CO₂, пил, VOC, вологість, t°). Тут — приклад.',
            style: TextStyle(color: kMuted, fontSize: 12),
          ),
        ),
      if (it.k == 'val')
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          value: it.l,
          onChanged: (x) => set(() => it.l = x),
          title: const Text('Підпис'),
          subtitle: const Text(
            'Вищий за 3 клітинки — підпис над числом, нижчий — поруч',
            style: TextStyle(fontSize: 11),
          ),
        ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        value: it.p,
        onChanged: (x) => set(() => it.p = x),
        title: const Text('Темна підкладка'),
      ),
      _label('Вирівнювання'),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'auto', label: Text('Авто')),
          ButtonSegment(value: 'l', icon: Icon(Icons.format_align_left)),
          ButtonSegment(value: 'c', icon: Icon(Icons.format_align_center)),
          ButtonSegment(value: 'r', icon: Icon(Icons.format_align_right)),
        ],
        selected: {it.a ?? 'auto'},
        showSelectedIcon: false,
        onSelectionChanged: (x) => set(() => it.a = x.first == 'auto' ? null : x.first),
      ),
      _label('Розмір: ${it.w}×${it.h} клітинок'),
      Row(
        children: [
          IconButton.filledTonal(
            tooltip: 'Менше',
            icon: const Icon(Icons.remove),
            onPressed: () => set(() => _scale(it, 0.8)),
          ),
          const SizedBox(width: 8),
          IconButton.filledTonal(
            tooltip: 'Більше',
            icon: const Icon(Icons.add),
            onPressed: () => set(() => _scale(it, 1.25)),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Text('або тягніть синій куточок', style: TextStyle(color: kMuted, fontSize: 12)),
          ),
        ],
      ),
    ];
  }

  /// Пропорційно змінити розмір навколо центру.
  void _scale(GridItem it, double k) {
    final cx = it.x + it.w / 2, cy = it.y + it.h / 2;
    var w = (it.w * k).round(), h = (it.h * k).round();
    if (k > 1) {
      w = max(w, it.w + 1);
      h = max(h, it.h + (it.h >= 2 ? 1 : 0));
    } else {
      w = min(w, it.w - 1);
      h = min(h, it.h - (it.h > 2 ? 1 : 0));
    }
    it
      ..w = w.clamp(1, kGridCols)
      ..h = h.clamp(1, kGridRows)
      ..x = (cx - w / 2).round()
      ..y = (cy - h / 2).round();
    it.clamp();
  }
}

class _GridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final cw = size.width / kGridCols, ch = size.height / kGridRows;
    final thin = Paint()
      ..color = const Color(0x22FFFFFF)
      ..strokeWidth = 0.5;
    final mid = Paint()
      ..color = const Color(0x44FFFFFF)
      ..strokeWidth = 0.8;
    for (var i = 1; i < kGridCols; i++) {
      canvas.drawLine(Offset(i * cw, 0), Offset(i * cw, size.height), i % 4 == 0 ? mid : thin);
    }
    for (var j = 1; j < kGridRows; j++) {
      canvas.drawLine(Offset(0, j * ch), Offset(size.width, j * ch), j % 3 == 0 ? mid : thin);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter old) => false;
}
