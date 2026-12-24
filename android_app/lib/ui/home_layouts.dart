import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/app_mode.dart';
import '../services/home_layout.dart';
import 'home_house.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'chart.dart' show Sparkline;
import 'cloud_link_page.dart' show CloudLinkBanner;
import 'common.dart';
import 'home_page.dart' show DashboardTab;
import 'metric_help.dart';
import 'screens.dart' show screenName;
import 'tags_pages.dart';
import 'tags_ui.dart';

typedef AirVerdict = ({String title, String hint, Color color, IconData icon});

/// Загальна оцінка повітря станції — за найгіршим показником (як «Повітря чисте» на Огляді).
AirVerdict? airVerdict(Map<String, dynamic> s) {
  final ix = airIndex(s);
  if (ix == null) return null;
  final culprit = ix.culprit;
  return switch (ix.level) {
    0 => (title: 'Повітря чисте', hint: _cleanHint(s), color: kGood, icon: Icons.sentiment_satisfied_alt),
    1 => (
      title: 'Повітря помірне',
      hint: 'Варто провітрити: ${culprit.label} підвищений',
      color: kWarn,
      icon: Icons.sentiment_neutral,
    ),
    _ => (
      title: 'Повітря погане',
      hint: 'Провітріть приміщення: ${culprit.label} високий',
      color: kBad,
      icon: Icons.sentiment_dissatisfied,
    ),
  };
}

/// Повітря чисте, але клімат може бути поза комфортом — не пишемо «усі показники в нормі», коли в кімнаті сухо.
String _cleanHint(Map<String, dynamic> s) {
  final off = [
    for (final k in ['temperature', 'humidity'])
      if ((normLevel(k, s[k] as num?) ?? 0) > 0) metricState(k, s[k] as num?)!.$1,
  ];
  return off.isEmpty ? 'Усі показники в нормі' : 'Пил і гази в нормі, але ${off.join(', ')}';
}

const _indexWords = ['добре', 'помірно', 'погано'];

/// Загальний індекс якості повітря за найгіршим показником ([airIndex]): число, слово і шкала 0–200.
/// Торкнутись — графік показника, який визначає індекс.
class AqiLine extends StatelessWidget {
  const AqiLine({super.key, required this.index, this.onTap, this.info, this.center = false});
  final AirIndex index;
  final VoidCallback? onTap;

  /// Значок ⓘ праворуч: пояснення показника, який зіпсував індекс.
  final Widget? info;
  final bool center;

  @override
  Widget build(BuildContext context) {
    final c = normColors[index.level];
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: center ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            children: [
              const TextSpan(text: 'Індекс якості '),
              TextSpan(
                text: '${index.value}',
                style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 15),
              ),
              TextSpan(
                text: ' · ${_indexWords[index.level]}',
                style: TextStyle(color: c),
              ),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: kMuted, fontSize: 13),
        ),
        const SizedBox(height: 5),
        SizedBox(
          width: center ? 220 : double.infinity,
          child: AqiScale(value: index.value),
        ),
      ],
    );
    final line = onTap == null
        ? body
        : InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: body),
          );
    if (info == null) return line;
    return Row(
      mainAxisSize: center ? MainAxisSize.min : MainAxisSize.max,
      children: [center ? Flexible(child: line) : Expanded(child: line), const SizedBox(width: 4), info!],
    );
  }
}

/// ⓘ для показника, який визначив оцінку повітря; повітря чисте — значка немає.
Widget? culpritInfo(AirIndex ix, Map<String, dynamic> s, ValueChanged<String>? onChart) => ix.level == 0
    ? null
    : MetricInfoButton(metric: ix.culprit, value: s[ix.culprit.key] as num?, onChart: onChart);

/// Шкала індексу 0–200: норма / увага / погано (останні дві чверті) і позначка «зараз».
class AqiScale extends StatelessWidget {
  const AqiScale({super.key, required this.value});
  final num value;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth;
      final x = (value.clamp(0, 200) / 200) * w;
      return SizedBox(
        height: 12,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              top: 4,
              bottom: 4,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                // stretch: інакше порожні ColoredBox у рядку мають висоту 0 і шкалу не видно (лише позначку)
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final l in [0, 1, 2, 2])
                      Expanded(child: ColoredBox(color: normColors[l].withValues(alpha: 0.55))),
                  ],
                ),
              ),
            ),
            Positioned(
              left: (x - 2).clamp(0, max(0, w - 4)).toDouble(),
              top: 0,
              bottom: 0,
              child: Container(
                width: 4,
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(2)),
              ),
            ),
          ],
        ),
      );
    },
  );
}

/// Слово і колір стану: «комфорт», «сухо», «норма», «погано»… — як на графіках і віджетах.
(String, Color)? metricState(String key, num? v) {
  if (v == null) return null;
  final b = bandOf(key, v);
  if (b == null) return null;
  final name = bandName(key, b.$3);
  return name.isEmpty ? null : (name, bandColor(b.$3));
}

/// Число спокійне, коли все добре; кольорове — коли варто звернути увагу.
Color? _valueColor(String key, num? v) {
  if (key == 'pressure') return null;
  final l = normLevel(key, v);
  return l == null || l == 0 ? null : normColors[l];
}

String? _trend(Metric m, num? v, List<double>? sp) {
  if (sp == null || sp.length < 4 || v == null) return null;
  final d = v - sp[sp.length ~/ 2];
  final eps = m.digits == 0 ? 1 : 0.1;
  return d.abs() < eps ? '→' : (d > 0 ? '↗' : '↘');
}

String _updated(dynamic ts) {
  if (ts is! num) return '';
  final d = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
  String two(int v) => v.toString().padLeft(2, '0');
  return 'Оновлено ${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

String _brightMode(String? m) => switch (m) {
  'schedule' => 'за розкладом',
  'daynight' => 'день і ніч',
  _ => 'постійна',
};

void _noLink(BuildContext context) =>
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Немає зв\'язку зі станцією, керування зараз недоступне')));

/// Увімкнути/вимкнути фоторамку (одразу показуємо, при помилці повертаємо як було).
Future<void> _setFrame(Station st, bool on) async {
  final was = st.settings['photo_frame'];
  st.settings['photo_frame'] = on ? '1' : '0';
  if (!await st.command('photo_show', {'frame': on})) st.settings['photo_frame'] = was ?? '0';
}

bool _live(Station st) => st.connected && !st.stationOffline;

/// Головна у вибраному вигляді, крім «Огляду» (він — у DashboardTab).
class HomeBody extends StatelessWidget {
  const HomeBody({
    super.key,
    required this.station,
    required this.layout,
    required this.onOpenChart,
    this.onAll,
    this.onWell,
    this.onControl,
    this.preview = false,
  });
  final Station station;
  final String layout;
  final ValueChanged<String> onOpenChart;
  final VoidCallback? onAll, onWell, onControl;

  /// Зменшена копія у виборі вигляду: без гортання, плашок і підказок.
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final st = station;
    final s = (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final tags = AppMode.showTags(st) && TagStore.tags.value.any((t) => !t.hidden);
    final tagsFirst = tags && AppMode.homeFirst.value == 'tags';
    final list = ListView(
      physics: preview ? const NeverScrollableScrollPhysics() : null,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        if (!preview) CloudLinkBanner(station: st),
        ...switch (layout) {
          'tiles' => _tiles(s, tags, tagsFirst),
          'list' => _list(s, tags, tagsFirst),
          'rooms' => [HouseHome(station: st, onOpenChart: onOpenChart, onAll: onAll, onWell: onWell, preview: preview)],
          _ => _big(s, tags),
        },
        if (!preview && st.state?['ts'] != null) ...[
          const SizedBox(height: 12),
          Text(
            _updated(st.state?['ts']),
            textAlign: TextAlign.center,
            style: const TextStyle(color: kMuted, fontSize: 12),
          ),
        ],
      ],
    );
    if (preview) return list;
    return RefreshIndicator(
      onRefresh: () async {
        await st.refreshAll().catchError((_) {});
        await st.loadSparks();
      },
      child: list,
    );
  }

  // ---------- «Плитки»: простий контроль картками ----------
  List<Widget> _tiles(Map<String, dynamic> s, bool tags, bool tagsFirst) => [
    if (tagsFirst) ...[TagsSection(station: station), const SizedBox(height: 8)],
    _VerdictBar(sensors: s, onChart: onOpenChart, onTap: onAll),
    const SizedBox(height: 10),
    _StationTiles(
      station: station,
      sensors: s,
      onOpenChart: onOpenChart,
      onWell: onWell,
      onControl: onControl,
      preview: preview,
    ),
    if (tags && !tagsFirst) ...[const SizedBox(height: 8), TagsSection(station: station)],
  ];

  // ---------- «Список»: усе коротко рядками ----------
  List<Widget> _list(Map<String, dynamic> s, bool tags, bool tagsFirst) {
    final st = station;
    List<Widget> group(String title, Iterable<Metric> ms) {
      final rows = [
        for (final m in ms)
          if (s[m.key] != null)
            _MetricRow(m: m, v: s[m.key] as num?, spark: st.sparks[m.key], onTap: () => onOpenChart(m.key)),
      ];
      return rows.isEmpty ? const [] : [SectionTitle(title), _Group(rows)];
    }

    return [
      _VerdictBar(sensors: s, onChart: onOpenChart, onTap: onAll),
      if (tagsFirst) TagsList(station: st),
      ...group('Якість повітря', metrics.where((m) => m.group != Group.climate)),
      ...group('Клімат', metrics.where((m) => m.group == Group.climate)),
      if (tags && !tagsFirst) TagsList(station: st),
      if (st.connected) ...[const SectionTitle('Пульт станції'), _ControlGroup(station: st, onControl: onControl)],
    ];
  }

  // ---------- «Великі цифри»: лише головне ----------
  List<Widget> _big(Map<String, dynamic> s, bool tags) {
    final v = airVerdict(s), ix = airIndex(s);
    final t = s['temperature'] as num?, h = s['humidity'] as num?, p = s['pressure'] as num?;
    final two = [
      for (final k in ['co2', 'pm2_5', 'voc_index', 'pm10'])
        if (s[k] != null && metricByKey(k) != null) k,
    ].take(2).toList();
    final out = (station.state?['outdoor'] as Map?)?.cast<String, dynamic>();
    final outT = out?['temperature'] as num?;
    return [
      if (v != null)
        InkWell(
          onTap: onAll,
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              children: [
                Icon(v.icon, size: 72, color: v.color),
                const SizedBox(height: 4),
                Text(
                  v.title,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: v.color),
                ),
                Text(
                  v.hint,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 16, color: kMuted),
                ),
                if (ix != null) ...[
                  const SizedBox(height: 8),
                  AqiLine(
                    index: ix,
                    center: true,
                    onTap: () => onOpenChart(ix.culprit.key),
                    info: culpritInfo(ix, s, onOpenChart),
                  ),
                ],
              ],
            ),
          ),
        ),
      if (t != null) ...[
        const SizedBox(height: 12),
        Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => onOpenChart('temperature'),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
              child: Column(
                children: [
                  const Text('У кімнаті', style: TextStyle(fontSize: 16, color: kMuted)),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${t.toStringAsFixed(1)}°',
                      style: TextStyle(
                        fontSize: 84,
                        height: 1.1,
                        fontWeight: FontWeight.w600,
                        color: _valueColor('temperature', t),
                      ),
                    ),
                  ),
                  Text(
                    [if (h != null) 'вологість ${h.round()} %', if (p != null) '${p.round()} гПа'].join(' · '),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 20, color: kMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
      if (two.isNotEmpty) ...[
        const SizedBox(height: 12),
        Row(
          children: [
            for (final (i, k) in two.indexed) ...[
              if (i > 0) const SizedBox(width: 12),
              Expanded(
                child: _BigBox(m: metricByKey(k)!, v: s[k] as num?, onTap: () => onOpenChart(k)),
              ),
            ],
          ],
        ),
      ],
      if (!tags && outT != null) ...[
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
            child: Row(
              children: [
                const Icon(Icons.park_outlined, size: 34, color: kGood),
                const SizedBox(width: 12),
                const Expanded(child: Text('Надворі', style: TextStyle(fontSize: 20))),
                Text('${outT.toStringAsFixed(1)}°', style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ],
      if (tags) ...[const SizedBox(height: 8), TagsList(station: station, big: true)],
    ];
  }
}

/// Плашка загальної оцінки повітря — тонка, для «Плиток» і «Списку».
class _VerdictBar extends StatelessWidget {
  const _VerdictBar({required this.sensors, required this.onChart, this.onTap});
  final Map<String, dynamic> sensors;
  final ValueChanged<String> onChart;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final v = airVerdict(sensors), ix = airIndex(sensors);
    if (v == null || ix == null) return const SizedBox.shrink();
    return Material(
      color: Color.alphaBlend(v.color.withValues(alpha: 0.16), kCard),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
          child: Row(
            children: [
              Icon(v.icon, size: 30, color: v.color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      v.title,
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: v.color),
                    ),
                    Text(
                      v.hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMuted, fontSize: 12.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _IndexBadge(index: ix),
              ?culpritInfo(ix, sensors, onChart),
              if (onTap != null) const Icon(Icons.chevron_right, color: kMuted),
            ],
          ),
        ),
      ),
    );
  }
}

/// Загальний індекс коротко для тонкої плашки: число кольором оцінки і підпис.
class _IndexBadge extends StatelessWidget {
  const _IndexBadge({required this.index});
  final AirIndex index;

  @override
  Widget build(BuildContext context) {
    final c = normColors[index.level];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '${index.value}',
          style: TextStyle(color: c, fontSize: 18, fontWeight: FontWeight.w700, height: 1.1),
        ),
        const Text('індекс', style: TextStyle(color: kMuted, fontSize: 10.5)),
      ],
    );
  }
}

/// Опис плитки: що написати і що робить дотик.
class _Spec {
  const _Spec(
    this.id, {
    required this.title,
    required this.icon,
    required this.iconColor,
    required this.value,
    this.unit = '',
    this.word = false,
    this.valueColor,
    this.state,
    this.stateColor,
    this.spark,
    this.trend,
    this.active = false,
    this.enabled = true,
    this.onTap,
    this.open,
  });
  final String id, title, value, unit;
  final IconData icon;
  final Color iconColor;

  /// Значення — слово («Увімкнено»), а не число: дрібніший шрифт.
  final bool word;
  final Color? valueColor, stateColor;
  final String? state, trend;
  final List<double>? spark;

  /// Кнопка увімкнена (екран, фоторамка) — плитка світиться.
  final bool active;

  /// Немає зв'язку зі станцією — кнопка бліда.
  final bool enabled;
  final VoidCallback? onTap;

  /// «Відкрити» в меню плитки (графік чи сторінка керування).
  final VoidCallback? open;
}

class _TileDrag {
  const _TileDrag(this.id);
  final String id;
}

/// Плитки станції: показники й кнопки однаковими картками (як у міток), порядок — перетягуванням.
class _StationTiles extends StatelessWidget {
  const _StationTiles({
    required this.station,
    required this.sensors,
    required this.onOpenChart,
    this.onWell,
    this.onControl,
    this.preview = false,
  });
  final Station station;
  final Map<String, dynamic> sensors;
  final ValueChanged<String> onOpenChart;
  final VoidCallback? onWell, onControl;
  final bool preview;

  _Spec? _spec(BuildContext context, String id) {
    final st = station;
    if (id.startsWith('m:')) {
      final m = metricByKey(id.substring(2));
      if (m == null || sensors[m.key] == null) return null;
      final v = sensors[m.key] as num?;
      final ms = metricState(m.key, v);
      final sp = st.sparks[m.key];
      return _Spec(
        id,
        title: m.label,
        icon: m.icon,
        iconColor: m.line,
        value: m.fmt(v),
        unit: m.unit,
        valueColor: _valueColor(m.key, v),
        state: ms?.$1,
        stateColor: ms?.$2,
        spark: sp,
        trend: _trend(m, v, sp),
        onTap: () => onOpenChart(m.key),
        open: () => onOpenChart(m.key),
      );
    }
    final live = _live(st);
    void tap(VoidCallback f) => live ? f() : _noLink(context);
    switch (id) {
      case 'c:display':
        final on = st.state?['display_on'] != false;
        return _Spec(
          id,
          title: 'Екран станції',
          icon: on ? Icons.monitor : Icons.desktop_access_disabled,
          iconColor: kMuted,
          value: on ? 'Увімкнено' : 'Вимкнено',
          word: true,
          state: on ? 'дотик — вимкнути' : 'дотик — увімкнути',
          active: on,
          enabled: live,
          onTap: () => tap(() => st.command('display', {'on': !on})),
          open: onControl,
        );
      case 'c:bright':
        final b = (st.state?['brightness'] as num?)?.round();
        return _Spec(
          id,
          title: 'Яскравість',
          icon: Icons.brightness_6,
          iconColor: kAccent,
          value: b == null ? '—' : '$b',
          unit: b == null ? '' : '%',
          state: _brightMode(st.settings['bright_mode']),
          enabled: live,
          onTap: () => tap(() => showBrightness(context, st)),
          open: onControl,
        );
      case 'c:screen':
        final cur = st.state?['screen']?.toString();
        return _Spec(
          id,
          title: 'На екрані',
          icon: Icons.view_carousel_outlined,
          iconColor: kAccent,
          value: cur == null ? '—' : screenName(cur),
          word: true,
          state: 'дотик — наступний',
          enabled: live,
          onTap: () => tap(() => st.command('screen', {'to': 'next'})),
          open: onControl,
        );
      case 'c:frame':
        if (!AppMode.showFrame(st)) return null;
        final on = st.settings['photo_frame'] == '1';
        return _Spec(
          id,
          title: 'Фоторамка',
          icon: on ? Icons.photo : Icons.photo_outlined,
          iconColor: kMuted,
          value: on ? 'Показує фото' : 'Вимкнена',
          word: true,
          state: on ? 'дотик — вимкнути' : 'дотик — увімкнути',
          active: on,
          enabled: live,
          onTap: () => tap(() => _setFrame(st, !on)),
        );
      case 'c:well':
        if (onWell == null) return null;
        return _Spec(
          id,
          title: 'Самопочуття',
          icon: Icons.favorite_outline,
          iconColor: const Color(0xFFF472B6),
          value: 'Як ви?',
          word: true,
          state: 'записати за хвилину',
          onTap: onWell,
        );
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<List<String>>(
    valueListenable: HomeLayout.tiles,
    builder: (context, ids, _) {
      final specs = ids.map((id) => _spec(context, id)).whereType<_Spec>().toList();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TileGrid(
            children: [
              for (final s in specs)
                preview ? _Tile(spec: s) : _DragTile(key: ValueKey(s.id), spec: s, onMenu: () => _menu(context, s)),
              if (!preview) _AddTile(onTap: () => _addSheet(context)),
            ],
          ),
          if (!preview)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Дотик — відкрити або перемкнути · затисніть — перенести чи прибрати',
                textAlign: TextAlign.center,
                style: TextStyle(color: kMuted, fontSize: 11),
              ),
            ),
        ],
      );
    },
  );

  void _menu(BuildContext context, _Spec s) {
    final nav = Navigator.of(context);
    Widget item(IconData i, String t, VoidCallback f) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(i, color: kAccent),
      title: Text(t),
      onTap: () {
        nav.pop();
        f();
      },
    );
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(s.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              const Text(
                'Порада: затисніть плитку і ведіть — так змінюється порядок.',
                style: TextStyle(color: kMuted, fontSize: 11.5),
              ),
              const SizedBox(height: 4),
              if (s.open != null) item(Icons.open_in_new, s.id.startsWith('m:') ? 'Графік' : 'Пульт станції', s.open!),
              item(Icons.remove_circle_outline, 'Прибрати з Головної', () => HomeLayout.remove(s.id)),
              item(Icons.add, 'Додати плитку', () => _addSheet(context)),
              item(Icons.restart_alt, 'Плитки як спочатку', HomeLayout.reset),
              item(
                Icons.view_quilt_outlined,
                'Інший вигляд Головної',
                () => nav.push(MaterialPageRoute(builder: (_) => HomeLookPage(station: station))),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _addSheet(BuildContext context) {
    final have = HomeLayout.tiles.value.toSet();
    final ms = [
      for (final m in metrics)
        if (sensors[m.key] != null && !have.contains('m:${m.key}')) m,
    ];
    final cs = [
      for (final e in HomeLayout.controls.entries)
        if (!have.contains(e.key) && _spec(context, e.key) != null) e,
    ];
    final nav = Navigator.of(context);
    Widget chip(IconData i, String l, String id) => ActionChip(
      avatar: Icon(i, size: 18),
      label: Text(l),
      onPressed: () {
        nav.pop();
        HomeLayout.add(id);
      },
    );
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Додати плитку', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              if (ms.isNotEmpty) ...[
                const SectionTitle('Показники станції'),
                Wrap(spacing: 8, runSpacing: 8, children: [for (final m in ms) chip(m.icon, m.label, 'm:${m.key}')]),
              ],
              if (cs.isNotEmpty) ...[
                const SectionTitle('Кнопки'),
                Wrap(spacing: 8, runSpacing: 8, children: [for (final e in cs) chip(e.value.$2, e.value.$1, e.key)]),
              ],
              if (ms.isEmpty && cs.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text('Усе вже на Головній', style: TextStyle(color: kMuted)),
                ),
              const SectionTitle('Мітки'),
              const Text(
                'Мітки мають свій розділ нижче: там їх можна переставляти, ділити на кімнати й ховати.',
                style: TextStyle(color: kMuted, fontSize: 13),
              ),
              TextButton.icon(
                icon: const Icon(Icons.bluetooth_searching),
                label: const Text('Знайти мітки поруч'),
                onPressed: () {
                  nav.pop();
                  openTagsSearch(context, station);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Сітка плиток тієї ж висоти, що й картки міток: 2 колонки, на планшеті — 3.
class TileGrid extends StatelessWidget {
  const TileGrid({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final h = kTagCardH * max(1.0, MediaQuery.textScalerOf(context).scale(14) / 14);
      return GridView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: c.maxWidth >= 600 ? 3 : 2,
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          mainAxisExtent: h,
        ),
        children: children,
      );
    },
  );
}

class _Tile extends StatelessWidget {
  const _Tile({required this.spec, this.highlight = false, this.onTap});
  final _Spec spec;
  final bool highlight;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = spec;
    final sp = s.spark;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      color: s.active ? Color.alphaBlend(kAccent.withValues(alpha: 0.16), kCard) : kCard,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: highlight ? const BorderSide(color: kAccent, width: 2) : BorderSide.none,
      ),
      child: InkWell(
        onTap: onTap,
        child: Opacity(
          opacity: s.enabled ? 1 : 0.5,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(s.icon, size: 18, color: s.active ? kAccent : s.iconColor),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        s.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: kMuted, fontSize: 13, height: 1.3),
                      ),
                    ),
                    if (s.trend != null)
                      Text(s.trend!, style: const TextStyle(color: kMuted, fontSize: 13, height: 1.3)),
                  ],
                ),
                const Spacer(),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: s.value,
                          style: TextStyle(
                            fontSize: s.word ? 19 : 26,
                            height: 1.15,
                            fontWeight: FontWeight.w600,
                            color: s.active ? kAccent : s.valueColor,
                          ),
                        ),
                        if (s.unit.isNotEmpty)
                          TextSpan(
                            text: ' ${s.unit}',
                            style: const TextStyle(fontSize: 12, color: kMuted),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    if (s.state != null)
                      Flexible(
                        child: Text(
                          s.state!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, height: 1.3, color: s.stateColor ?? kMuted),
                        ),
                      ),
                    if (sp != null && sp.length > 1) ...[
                      const SizedBox(width: 8),
                      Expanded(
                        child: SizedBox(height: 16, child: Sparkline(sp, color: s.iconColor)),
                      ),
                    ],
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

/// Плитка з перетягуванням: затиснути і вести — порядок; затиснути й відпустити — меню.
class _DragTile extends StatefulWidget {
  const _DragTile({super.key, required this.spec, required this.onMenu});
  final _Spec spec;
  final VoidCallback onMenu;

  @override
  State<_DragTile> createState() => _DragTileState();
}

class _DragTileState extends State<_DragTile> {
  Offset? _origin;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, c) {
      final s = widget.spec;
      return DragTarget<_TileDrag>(
        onWillAcceptWithDetails: (d) => d.data.id != s.id,
        onAcceptWithDetails: (d) => HomeLayout.moveTo(d.data.id, s.id),
        builder: (context, cand, _) => LongPressDraggable<_TileDrag>(
          data: _TileDrag(s.id),
          feedback: Material(
            color: Colors.transparent,
            child: SizedBox(
              width: c.maxWidth,
              height: c.maxHeight,
              child: Transform.scale(scale: 1.05, child: _Tile(spec: s, highlight: true)),
            ),
          ),
          childWhenDragging: Opacity(opacity: 0.25, child: _Tile(spec: s)),
          onDragStarted: () {
            final box = context.findRenderObject() as RenderBox?;
            _origin = box?.localToGlobal(Offset.zero);
          },
          onDragEnd: (d) {
            final o = _origin;
            if (!d.wasAccepted && o != null && (d.offset - o).distance < 24) widget.onMenu();
          },
          child: _Tile(spec: s, onTap: s.onTap, highlight: cand.isNotEmpty),
        ),
      );
    },
  );
}

class _AddTile extends StatelessWidget {
  const _AddTile({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    color: Colors.transparent,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
    ),
    child: InkWell(
      onTap: onTap,
      child: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_circle_outline, size: 28, color: kMuted),
            SizedBox(height: 6),
            Text('Додати плитку', style: TextStyle(color: kMuted)),
          ],
        ),
      ),
    ),
  );
}

/// Рядки в одній картці з тонкими розділювачами.
class _Group extends StatelessWidget {
  const _Group(this.rows);
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (i, r) in rows.indexed) ...[if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16), r],
      ],
    ),
  );
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({required this.m, required this.v, this.spark, this.onTap});
  final Metric m;
  final num? v;
  final List<double>? spark;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ms = metricState(m.key, v);
    final sp = spark;
    final wide = MediaQuery.sizeOf(context).width >= 360;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Row(
          children: [
            Icon(m.icon, size: 20, color: m.line),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14.5)),
                  if (ms != null) Text(ms.$1, style: TextStyle(fontSize: 11.5, color: ms.$2)),
                ],
              ),
            ),
            if (wide && sp != null && sp.length > 1) ...[
              SizedBox(width: 56, height: 22, child: Sparkline(sp, color: m.line)),
              const SizedBox(width: 12),
            ],
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: m.fmt(v),
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: _valueColor(m.key, v)),
                  ),
                  if (m.unit.isNotEmpty)
                    TextSpan(
                      text: ' ${m.unit}',
                      style: const TextStyle(fontSize: 11, color: kMuted),
                    ),
                ],
              ),
            ),
            if ((normLevel(m.key, v) ?? 0) > 0) MetricInfoButton(metric: m, value: v),
          ],
        ),
      ),
    );
  }
}

/// Кнопки станції рядками (вигляд «Список»).
class _ControlGroup extends StatelessWidget {
  const _ControlGroup({required this.station, this.onControl});
  final Station station;
  final VoidCallback? onControl;

  @override
  Widget build(BuildContext context) {
    final st = station;
    final live = _live(st);
    final on = st.state?['display_on'] != false;
    final b = (st.state?['brightness'] as num?)?.round();
    final fOn = st.settings['photo_frame'] == '1';
    return _Group([
      SwitchListTile(
        secondary: Icon(on ? Icons.monitor : Icons.desktop_access_disabled, color: on ? kAccent : kMuted),
        title: const Text('Екран станції'),
        value: on,
        onChanged: live ? (v) => st.command('display', {'on': v}) : null,
      ),
      ListTile(
        leading: const Icon(Icons.brightness_6, color: kAccent),
        title: const Text('Яскравість'),
        subtitle: Text(_brightMode(st.settings['bright_mode']), style: const TextStyle(color: kMuted, fontSize: 12)),
        trailing: Text(b == null ? '—' : '$b %', style: const TextStyle(fontWeight: FontWeight.w600)),
        enabled: live,
        onTap: () => showBrightness(context, st),
      ),
      if (AppMode.showFrame(st))
        SwitchListTile(
          secondary: Icon(fOn ? Icons.photo : Icons.photo_outlined, color: fOn ? kAccent : kMuted),
          title: const Text('Фоторамка'),
          value: fOn,
          onChanged: live ? (v) => _setFrame(st, v) : null,
        ),
      if (onControl != null)
        ListTile(
          leading: const Icon(Icons.settings_remote_outlined, color: kMuted),
          title: const Text('Пульт станції'),
          trailing: const Icon(Icons.chevron_right),
          onTap: onControl,
        ),
    ]);
  }
}

class _BigBox extends StatelessWidget {
  const _BigBox({required this.m, required this.v, this.onTap});
  final Metric m;
  final num? v;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ms = metricState(m.key, v);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
          child: Column(
            children: [
              Text(m.label, style: const TextStyle(fontSize: 17, color: kMuted)),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  m.fmt(v),
                  style: TextStyle(fontSize: 48, height: 1.15, fontWeight: FontWeight.w700, color: ms?.$2),
                ),
              ),
              Text(
                ms?.$1 ?? m.unit,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ms?.$2 ?? kMuted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Екран станції і яскравість — коротким листком знизу.
Future<void> showBrightness(BuildContext context, Station st) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  builder: (_) => _BrightSheet(station: st),
);

class _BrightSheet extends StatefulWidget {
  const _BrightSheet({required this.station});
  final Station station;

  @override
  State<_BrightSheet> createState() => _BrightSheetState();
}

class _BrightSheetState extends State<_BrightSheet> {
  double? _drag;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.station,
    builder: (context, _) {
      final st = widget.station;
      final on = st.state?['display_on'] != false;
      final br = (_drag ?? (st.state?['brightness'] as num?)?.toDouble() ?? 80).clamp(5, 100).toDouble();
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Екран станції', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(on ? 'Увімкнено' : 'Вимкнено'),
                value: on,
                onChanged: (v) => st.command('display', {'on': v}),
              ),
              Row(
                children: [
                  const Icon(Icons.brightness_6, color: kAccent),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('Яскравість')),
                  Text('${br.round()} %', style: const TextStyle(fontWeight: FontWeight.w600)),
                ],
              ),
              Slider(
                value: br,
                min: 5,
                max: 100,
                divisions: 19,
                label: '${br.round()} %',
                onChanged: (v) => setState(() => _drag = v),
                onChangeEnd: (v) async {
                  await st.command('brightness', {'v': v.round()});
                  if (mounted) setState(() => _drag = null);
                },
              ),
              const Text(
                'Ручне значення вмикає яскравість «постійна». Розклад — у Керуванні.',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Мітки рядками по кімнатах — для «Списку» і «Великих цифр».
class TagsList extends StatefulWidget {
  const TagsList({super.key, required this.station, this.big = false, this.page = false});
  final Station station;

  /// «Великі цифри»: крупно, по одній мітці в рядку.
  final bool big;

  /// Окрема сторінка міток (без станції): завжди слухати ефір, показати порожній стан.
  final bool page;

  @override
  State<TagsList> createState() => _TagsListState();
}

class _TagsListState extends State<TagsList> {
  bool _listening = false;

  Station get st => widget.station;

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
    listenable: Listenable.merge([TagStore.tags, TagStore.heard, TagStore.groupOrder]),
    builder: (context, _) {
      final views = TagStore.views(st);
      _syncListen(views);
      if (views.isEmpty) return widget.page ? TagsSection(station: st, page: true) : const SizedBox.shrink();
      final rooms = TagStore.groups().where((g) => views.any((v) => v.group == g)).toList();
      // заголовки кімнат — лише коли в кімнатах у середньому хоч по дві мітки; інакше кімната — підписом у рядку
      final headers = rooms.length > 1 && views.length >= rooms.length * 2;
      Widget row(TagView v) => _TagRow(
        view: v,
        big: widget.big,
        showRoom: !headers,
        onTap: () => openTag(context, st, v.mac),
        onLongPress: () => showTagMenu(context, st, v.mac),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(context, views.length),
          const TagsBtOffNote(),
          if (!headers)
            _Group([for (final g in rooms) ...views.where((v) => v.group == g).map(row)])
          else
            for (final g in rooms) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
                child: Row(
                  children: [
                    Icon(roomIcon(g), size: 15, color: kMuted),
                    const SizedBox(width: 6),
                    Text(
                      roomName(g),
                      style: const TextStyle(color: kMuted, fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              _Group([...views.where((v) => v.group == g).map(row)]),
            ],
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Торкніться — дані · затисніть — назва, кімната, що показувати',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, fontSize: 11),
            ),
          ),
        ],
      );
    },
  );

  Widget _header(BuildContext context, int n) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 14, 0, 0),
    child: LayoutBuilder(builder: (context, c) => _headerRow(context, n, narrow: c.maxWidth < 320)),
  );

  Widget _headerRow(BuildContext context, int n, {required bool narrow}) => Row(
    children: [
      TagsTitle(title: widget.page ? 'УСІ МІТКИ' : 'МІТКИ', n: n, onTap: () => showTagsSetup(context, st)),
      const Spacer(),
      if (!widget.page) TagsSearchButton(station: st, narrow: narrow),
      PopupMenuButton<String>(
        tooltip: 'Ще',
        icon: const Icon(Icons.more_vert, size: 20),
        onSelected: (v) => switch (v) {
          'setup' => showTagsSetup(context, st),
          'order' => openTagsManage(context, st),
          'all' => openTagsAll(context, st),
          _ => openSettings(context, st, initial: 'tags'),
        },
        itemBuilder: (_) => const [
          PopupMenuItem(
            value: 'setup',
            child: ListTile(leading: Icon(Icons.place_outlined), title: Text('Де стоять мітки')),
          ),
          PopupMenuItem(
            value: 'order',
            child: ListTile(leading: Icon(Icons.swap_vert), title: Text('Порядок і кімнати')),
          ),
          PopupMenuItem(
            value: 'all',
            child: ListTile(leading: Icon(Icons.grid_view), title: Text('Усі мітки, і сховані')),
          ),
          PopupMenuItem(
            value: 'settings',
            child: ListTile(leading: Icon(Icons.settings_outlined), title: Text('Налаштування міток')),
          ),
        ],
      ),
    ],
  );
}

class _TagRow extends StatelessWidget {
  const _TagRow({required this.view, required this.big, this.showRoom = false, this.onTap, this.onLongPress});
  final TagView view;
  final bool big;

  /// Кімната підписом у рядку (коли кімнати не розділені заголовками).
  final bool showRoom;
  final VoidCallback? onTap, onLongPress;

  @override
  Widget build(BuildContext context) {
    final v = view;
    final keys = v.shown;
    final main = keys.isEmpty ? null : keys.first;
    final lvl = main == null || v.kind != 'room' ? null : normLevel(main, v.values[main]);
    final color = lvl == null || lvl == 0 ? null : normColors[lvl];
    final rest = keys.skip(1).map((k) => fmtParam(k, v.values[k])).join(' · ');
    final value = main == null ? '—' : fmtParam(main, v.values[main]);
    final room = showRoom && v.group.isNotEmpty && v.group != v.title;
    final lk = linkLook(v);
    final fs = big ? 13.0 : 11.5;
    final wait = TagStore.isPending(v.mac);
    // хто чує (значки станції й телефона) · де мітка (сірим) · зв'язок (кольором стану)
    final age = Row(
      children: [
        TagWho(v, size: fs + 1),
        const SizedBox(width: 4),
        Flexible(
          child: Text.rich(
            TextSpan(
              children: [
                if (wait)
                  TextSpan(
                    text: '${TagStore.pendingText(v.mac)} · ',
                    style: const TextStyle(color: kWarn),
                  ),
                if (room) TextSpan(text: '${v.group} · '),
                TextSpan(
                  text: lk.text,
                  style: TextStyle(color: lk.color),
                ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: fs, color: kMuted),
          ),
        ),
      ],
    );
    final title = Row(
      children: [
        Flexible(
          child: Text(
            v.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: big ? 20 : 15, fontWeight: big ? FontWeight.w600 : FontWeight.w500),
          ),
        ),
        if (v.lowBattery)
          const Padding(
            padding: EdgeInsets.only(left: 4),
            child: Icon(Icons.battery_alert, size: 16, color: kBad),
          ),
        if (v.hearRssi != null)
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: SignalBars(v.hearRssi, color: v.link == 'gaps' ? kWarn : kGood, height: big ? 14 : 11),
          ),
      ],
    );
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Opacity(
        opacity: lk.dim ? 0.6 : 1,
        child: Padding(
          padding: big ? const EdgeInsets.fromLTRB(16, 14, 16, 14) : const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    title,
                    if (big && rest.isNotEmpty) Text(rest, style: const TextStyle(fontSize: 17, color: kMuted)),
                    age,
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (big)
                Text(
                  value,
                  style: TextStyle(fontSize: 40, height: 1.1, fontWeight: FontWeight.w600, color: color),
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      value,
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: color),
                    ),
                    if (rest.isNotEmpty) Text(rest, style: const TextStyle(fontSize: 12, color: kMuted)),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Вибір вигляду Головної: гортаєте живі зменшені копії з вашими даними і вибираєте.
class HomeLookPage extends StatefulWidget {
  const HomeLookPage({super.key, required this.station});
  final Station station;

  @override
  State<HomeLookPage> createState() => _HomeLookPageState();
}

class _HomeLookPageState extends State<HomeLookPage> {
  late final List<String> _ids;
  late int _i;
  late final PageController _pc;

  @override
  void initState() {
    super.initState();
    // лише мітки, без станції: «Огляд» і «Плитки» однакові — лишаємо три
    _ids = AppMode.tagsOnly(widget.station) ? HomeLayout.ids.where((e) => e != 'overview').toList() : HomeLayout.ids;
    _i = max(0, _ids.indexOf(_current()));
    _pc = PageController(viewportFraction: 0.7, initialPage: _i);
  }

  String _current() {
    final l = HomeLayout.layout.value;
    return _ids.contains(l) ? l : 'tiles';
  }

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final id = _ids[_i];
    final chosen = id == _current();
    return Scaffold(
      appBar: AppBar(title: const Text('Вигляд Головної')),
      body: Column(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 10),
            child: Text(
              'Гортайте вбік: це ваша Головна з живими даними. Мітки й налаштування від вигляду не змінюються.',
              textAlign: TextAlign.center,
              style: TextStyle(color: kMuted, fontSize: 12.5),
            ),
          ),
          Expanded(
            child: ListenableBuilder(
              listenable: Listenable.merge([st, TagStore.tags, TagStore.heard, HomeLayout.tiles]),
              builder: (context, _) => PageView.builder(
                controller: _pc,
                itemCount: _ids.length,
                onPageChanged: (i) => setState(() => _i = i),
                itemBuilder: (context, i) => _Preview(
                  station: st,
                  id: _ids[i],
                  selected: i == _i,
                  onTap: () =>
                      _pc.animateToPage(i, duration: const Duration(milliseconds: 250), curve: Curves.easeOutCubic),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < _ids.length; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  width: i == _i ? 18 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: i == _i ? kAccent : kMuted.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(HomeLayout.icons[id], color: kAccent),
                const SizedBox(width: 8),
                Text(HomeLayout.names[id]!, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                if (chosen) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(color: kAccent, borderRadius: BorderRadius.circular(10)),
                    child: const Text(
                      'зараз',
                      style: TextStyle(color: kBg, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Text(
                HomeLayout.hints[id]!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kMuted, fontSize: 13),
              ),
            ),
          ),
          SafeArea(
            top: false,
            minimum: const EdgeInsets.fromLTRB(24, 8, 24, 16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: chosen
                    ? null
                    : () async {
                        await HomeLayout.setLayout(id);
                        if (context.mounted) Navigator.of(context).pop();
                      },
                icon: Icon(chosen ? Icons.check : HomeLayout.icons[id]),
                label: Text(chosen ? 'Зараз так' : 'Вибрати «${HomeLayout.names[id]}»'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Зменшена Головна в рамці телефона.
class _Preview extends StatelessWidget {
  const _Preview({required this.station, required this.id, required this.selected, required this.onTap});
  final Station station;
  final String id;
  final bool selected;
  final VoidCallback onTap;

  static const _w = 392.0, _h = 800.0;

  Widget _body() {
    final st = station;
    if (AppMode.tagsOnly(st)) {
      return ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          if (id == 'list' || id == 'big')
            TagsList(station: st, big: id == 'big', page: true)
          else
            TagsSection(station: st, page: true),
        ],
      );
    }
    if (id == 'overview') return DashboardTab(station: st, onOpenChart: (_) {}, layout: 'overview');
    return HomeBody(station: st, layout: id, onOpenChart: (_) {}, preview: true);
  }

  @override
  Widget build(BuildContext context) {
    final only = AppMode.tagsOnly(station);
    final bar = SizedBox(
      height: 56,
      child: Row(
        children: [
          const SizedBox(width: 16),
          const Icon(Icons.menu),
          const SizedBox(width: 20),
          Expanded(
            child: Text(
              only ? 'Мої мітки' : (station.state?['name']?.toString() ?? 'AirStation'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 20),
            ),
          ),
          if (!only) ...[
            const Icon(Icons.show_chart),
            const SizedBox(width: 20),
            const Icon(Icons.settings_remote_outlined),
            const SizedBox(width: 20),
          ],
          const Icon(Icons.settings_outlined),
          const SizedBox(width: 16),
        ],
      ),
    );
    return AnimatedScale(
      scale: selected ? 1 : 0.9,
      duration: const Duration(milliseconds: 200),
      child: GestureDetector(
        onTap: onTap,
        child: Center(
          child: AspectRatio(
            aspectRatio: _w / _h,
            child: Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: kBg, borderRadius: BorderRadius.circular(22)),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: selected ? kAccent : Colors.white24, width: 2),
              ),
              child: FittedBox(
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: _w,
                  height: _h,
                  child: IgnorePointer(
                    child: MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        size: const Size(_w, _h),
                        textScaler: TextScaler.noScaling,
                        padding: EdgeInsets.zero,
                        viewPadding: EdgeInsets.zero,
                      ),
                      child: Material(
                        color: kBg,
                        child: Column(
                          children: [
                            bar,
                            Expanded(child: _body()),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
