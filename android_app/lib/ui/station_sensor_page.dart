import 'package:material_ui/material_ui.dart';

import '../services/app_mode.dart';
import '../services/tag_store.dart' show ageText;
import '../station.dart';
import 'astro_more.dart' show AstroPage;
import 'block_section.dart';
import 'block_views.dart' show BlockSrc;
import 'chart.dart';
import 'common.dart';
import 'home_layouts.dart' show airVerdict;
import 'home_page.dart' show ControlTab;
import 'link_map.dart' show showLinkMapSheet;
import 'photos_page.dart';
import 'room_cards.dart' show openRooms;
import 'tags_pages.dart' show kStationSensor, openSettings, sensorKeys, stationRoomOf;
import 'updates_page.dart';

/// Показники станції на її сторінці: спершу повітря (те, чого мітки не міряють), далі клімат і решта пилу.
const stationKeyOrder = [
  'co2',
  'pm2_5',
  'voc_index',
  'nox_index',
  'temperature',
  'humidity',
  'pressure',
  'pm10',
  'pm1_0',
  'pm4_0',
];

/// Станція як один із датчиків дому: сторінка в тому самому гортанні, що й мітки.
/// Лише її показники (повітря її кімнати); зв'язок, версія й інше про сам пристрій — унизу, у «Пристрій»,
/// а пульт, фоторамка й астро — окремим блоком «Що ще вміє станція».
class StationSensorBody extends StatefulWidget {
  const StationSensorBody({super.key, required this.station});
  final Station station;
  @override
  State<StationSensorBody> createState() => _StationSensorBodyState();
}

class _StationSensorBodyState extends State<StationSensorBody> {
  Station get st => widget.station;
  Map<String, dynamic> get _s => (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? const {};
  List<String> get _keys => sensorKeys(st, kStationSensor);
  bool get _live => st.connected && !st.offline && !st.stationOffline;
  BlockSrc get _src => BlockSrc(st, kStationSensor);

  @override
  void initState() {
    super.initState();
    st.addListener(_changed);
  }

  @override
  void dispose() {
    st.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final at = st.stateAt;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        _top(),
        SectionTitle(_live || at == null ? 'Зараз' : 'Останні дані · ${ageText(DateTime.now().difference(at).inSeconds)}'),
        Opacity(opacity: _live ? 1 : 0.55, child: _tiles()),
        // свої шкали й графіки станції (типово — CO₂ і пил шкалами, CO₂ за добу, VOC і NOx, вологість лінійкою)
        SensorBlocksSection(src: _src),
        const SectionTitle('Пристрій'),
        _device(context),
        const SectionTitle('Що ще вміє станція'),
        _more(context),
      ],
    );
  }

  /// Як телефон зв'язаний зі станцією.
  String get _via {
    if (st.isDemo) return 'демо';
    return st.label.startsWith('Хмара') ? 'через сервер' : 'через Bluetooth';
  }

  /// Верх: чи на зв'язку і загальна оцінка повітря в кімнаті станції.
  Widget _top() {
    final at = st.stateAt;
    final ver = st.state?['ver'];
    final vd = airVerdict(_s);
    return Card(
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
                  decoration: BoxDecoration(color: _live ? kGood : kMuted, shape: BoxShape.circle),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    _live
                        ? 'на зв\'язку · $_via'
                        : 'немає зв\'язку${at == null ? '' : ' · дані ${ageText(DateTime.now().difference(at).inSeconds)}'}',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
                if (ver != null) Text('v$ver', style: const TextStyle(color: kMuted, fontSize: 12)),
              ],
            ),
            if (vd != null) ...[
              const SizedBox(height: 6),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: vd.title,
                      style: TextStyle(color: vd.color, fontWeight: FontWeight.w600),
                    ),
                    TextSpan(
                      text: ' · ${vd.hint}',
                      style: const TextStyle(color: kMuted),
                    ),
                  ],
                ),
                style: const TextStyle(fontSize: 13.5),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _tiles() {
    final keys = _keys;
    if (keys.isEmpty) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('Даних ще немає', style: TextStyle(color: kMuted)),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final w = (c.maxWidth - 10) / 2;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            for (final k in keys) SizedBox(width: w, child: _tile(metricByKey(k)!, _s[k] as num)),
          ],
        );
      },
    );
  }

  Widget _tile(Metric m, num v) {
    final l = normLevel(m.key, v);
    final spark = st.sparks[m.key];
    final unit = m.unit;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => showMetricSheet(context, _src, m.key),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      m.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ),
                  // торкніться — графік цього значення нижче
                  const Icon(Icons.show_chart, size: 14, color: kMuted),
                ],
              ),
              const SizedBox(height: 2),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: m.key == 'temperature' ? '${m.fmt(v)}°' : m.fmt(v),
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w600,
                          color: l == null || l == 0 ? null : normColors[l],
                        ),
                      ),
                      if (unit.isNotEmpty && m.key != 'temperature')
                        TextSpan(
                          text: unit == '%' ? '%' : ' $unit',
                          style: const TextStyle(fontSize: 12, color: kMuted),
                        ),
                    ],
                  ),
                ),
              ),
              if (spark != null && spark.length > 1) ...[
                const SizedBox(height: 6),
                SizedBox(height: 18, child: Sparkline(spark, color: m.line)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Про саму станцію: версія й оновлення, як зв'язана, кімната, хто з ким з'єднаний, налаштування.
  Widget _device(BuildContext context) {
    final ver = st.state?['ver'];
    final mods = st.moduleStatus;
    final room = stationRoomOf(st);
    Widget row(String a, String b, {VoidCallback? onTap, IconData? icon}) => ListTile(
      dense: true,
      title: Text(a, style: const TextStyle(color: kMuted)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(b, style: const TextStyle(fontWeight: FontWeight.w600)),
          if (icon != null) ...[const SizedBox(width: 4), Icon(icon, size: 18, color: kAccent)],
        ],
      ),
      onTap: onTap,
    );
    final nav = Navigator.of(context);
    return Card(
      child: Column(
        children: [
          row('Версія', ver == null ? '—' : '$ver', icon: Icons.system_update_outlined, onTap: () {
            nav.push(MaterialPageRoute(builder: (_) => UpdatesPage(station: st)));
          }),
          row('Зв\'язок з телефоном', _live ? _via.replaceFirst('через ', '') : 'немає'),
          for (final m in ['ble', 'cloud'])
            if (mods[m] != null) row(m == 'ble' ? 'Bluetooth' : 'Сервер', moduleBadge(m, mods[m]).$1.split(': ').last),
          row('Кімната', room.isEmpty ? 'не задано' : room, icon: Icons.edit_location_alt_outlined, onTap: () {
            openRooms(context, st);
          }),
          row('Хто з ким з\'єднаний', '', icon: Icons.hub_outlined, onTap: () => showLinkMapSheet(context, st)),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.settings_outlined, color: kAccent),
            title: const Text('Налаштування станції'),
            subtitle: const Text(
              'Екран, фоторамка, місце, Wi-Fi, оновлення',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openSettings(context, st, initial: 'station'),
          ),
        ],
      ),
    );
  }

  /// Станція — не лише датчик: пульт екрана, фоторамка, небо.
  Widget _more(BuildContext context) {
    final nav = Navigator.of(context);
    Widget item(IconData i, String t, String sub, Widget Function() page) => ListTile(
      leading: Icon(i, color: kAccent),
      title: Text(t),
      subtitle: Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => nav.push(MaterialPageRoute(builder: (_) => page())),
    );
    return Card(
      child: Column(
        children: [
          item(
            Icons.settings_remote_outlined,
            'Пульт станції',
            'екран, яскравість, автопоказ',
            () => Scaffold(
              appBar: AppBar(title: const Text('Пульт станції')),
              body: ListenableBuilder(listenable: st, builder: (_, _) => ControlTab(station: st)),
            ),
          ),
          if (AppMode.showFrame(st))
            item(Icons.photo_library_outlined, 'Фоторамка', 'фото, підписи, годинник', () => PhotosPage(station: st)),
          item(Icons.nightlight_outlined, 'Астро', 'небо над домом, магнітні бурі', () => AstroPage(station: st)),
        ],
      ),
    );
  }
}
