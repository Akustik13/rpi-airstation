import 'dart:math';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../services/feels.dart';
import '../station.dart';
import 'albums_page.dart';
import 'common.dart';
import 'frame_grid.dart';

/// Готові набори «що показувати поверх фото» — від найпростішого.
const framePresets = <(String, String, IconData, Map<String, String>)>[
  (
    'photo',
    'Лише фото',
    Icons.image_outlined,
    {'photo_info': '0', 'photo_alerts': '0', 'photo_caption': '0', 'photo_wx': '0'},
  ),
  (
    'clock',
    'Фото + годинник',
    Icons.schedule,
    {'photo_info': '1', 'photo_clock': '1', 'photo_alerts': '0', 'photo_caption': '0', 'photo_wx': '0'},
  ),
  (
    'temp',
    'Годинник + t°',
    Icons.thermostat,
    {
      'photo_info': '2',
      'photo_clock': '1',
      'photo_sensors': 'temperature',
      'photo_layout': 'row',
      'photo_alerts': '0',
      'photo_caption': '0',
      'photo_wx': '0',
    },
  ),
  (
    'all',
    'Усе',
    Icons.dashboard_outlined,
    {
      'photo_info': '2',
      'photo_clock': '1',
      'photo_sensors': 'temperature,humidity,co2',
      'photo_layout': 'big',
      'photo_alerts': '1',
      'photo_caption': '1',
      'photo_wx': '1',
    },
  ),
];

/// Який набір зараз діє (або null — налаштовано вручну).
String? currentPreset(Map<String, String> s) {
  if (s['photo_style'] == 'grid') return 'grid';
  for (final (id, _, _, m) in framePresets) {
    if (m.entries.every((e) => (s[e.key] ?? _def[e.key]) == e.value)) return id;
  }
  return null;
}

const _def = {
  'photo_clock': '1',
  'photo_time_fmt': '24',
  'photo_date_fmt': 'full',
  'photo_clock_size': 'm',
  'photo_caption_pos': 'tc',
  'photo_info': '1',
  'photo_alerts': '1',
  'photo_caption': '1',
  'photo_wx': '1',
  'photo_layout': 'big',
  'photo_sensors': 'temperature,humidity,co2',
  'photo_tag_vals': 'temperature,feels',
  'photo_style': 'classic',
  'photo_info_pos': 'bl',
  'photo_data_pos': 'auto',
  'photo_alert_pos': 'auto',
  'photo_alert_style': 'compact',
};

/// Мітка на рамці (станція 7.03+): ключ у photo_sensors.
String frameTagKey(String mac) => 'tag_${mac.toUpperCase().replaceAll(':', '')}';

/// Назва мітки, як її підписує станція: кімната, «Надворі», назва або «Мітка 1A2B».
String frameTagName(Map e) {
  final room = '${e['room'] ?? ''}'.trim();
  if (room.isNotEmpty) return room;
  if (e['kind'] == 'outdoor') return 'Надворі';
  final n = '${e['name'] ?? ''}'.trim();
  if (n.isNotEmpty) return n;
  final m = '${e['mac'] ?? ''}'.replaceAll(':', '');
  return 'Мітка ${m.length >= 4 ? m.substring(m.length - 4) : m}';
}

/// Прив'язані мітки станції (state.ext).
List<Map<String, dynamic>> frameTags(Station st) => [
  for (final e in (st.state?['ext'] as List?) ?? const []) if (e is Map) e.cast<String, dynamic>(),
];

const frameTagVals = [('temperature', 't°'), ('feels', 'Відчувається'), ('humidity', 'Вологість'), ('pressure', 'Тиск')];

/// Короткий підсумок для плитки «Що на рамці».
String frameSummary(Map<String, String> s) {
  final p = currentPreset(s);
  if (p == 'grid') return s['photo_info'] == '0' ? 'Лише фото' : 'Своя розкладка';
  if (p != null) return framePresets.firstWhere((e) => e.$1 == p).$2;
  final v = {..._def, ...s};
  return [
    switch (v['photo_info']) {
      '0' => 'без годинника',
      '2' => 'годинник і дані',
      _ => 'годинник',
    },
    if (v['photo_alerts'] != '0') 'попередження',
    if (v['photo_caption'] != '0') 'підписи',
  ].join(' · ');
}

/// «Що показувати на рамці»: набори одним дотиком + прев'ю 16:9 + детальні налаштування
/// годинника, даних, попереджень і підписів (станція 6.74+, ключі photo_*).
class FrameOverlayPage extends StatefulWidget {
  const FrameOverlayPage({super.key, required this.station});
  final Station station;
  @override
  State<FrameOverlayPage> createState() => _FrameOverlayPageState();
}

class _FrameOverlayPageState extends State<FrameOverlayPage> {
  Station get st => widget.station;
  Uint8List? _bg;

  // ?demo=1&page=frame&scroll=700 — налаштування вже прогорнуті (скріншоти демо)
  final _sc = ScrollController(initialScrollOffset: double.tryParse(Uri.base.queryParameters['scroll'] ?? '') ?? 0);

  @override
  void dispose() {
    _sc.dispose();
    super.dispose();
  }

  Map<String, String> get s => {..._def, ...st.settings};

  @override
  void initState() {
    super.initState();
    // поточне фото рамки — як тло прев'ю
    st
        .request('photo_list', null, const Duration(seconds: 15))
        .then((r) async {
          final cur = '${r['current'] ?? ''}';
          final b = cur.isEmpty ? null : await Thumbs.get(st, cur);
          if (mounted && b != null) setState(() => _bg = b);
        })
        .catchError((_) {});
  }

  Future<void> _set(Map<String, String> m) async {
    await st.saveSettings(m);
    if (mounted) setState(() {});
  }

  /// Станція 7.12+ уміє «Свою розкладку» (photo_grid).
  bool get _gridOk => st.settings.containsKey('photo_grid');

  Future<void> _openGrid() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => FrameGridPage(station: st, bg: _bg)));
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final v = s;
    final info = v['photo_info']!;
    // станція 6.80+: годинник окремо від даних (photo_clock)
    final sep = st.settings.containsKey('photo_clock');
    final clockOn = info != '0' && (!sep || v['photo_clock'] != '0');
    final preset = currentPreset(st.settings);
    final grid = v['photo_style'] == 'grid';
    return Scaffold(
      appBar: AppBar(title: const Text('Що показувати на рамці')),
      body: ListenableBuilder(
        listenable: st,
        builder: (context, _) => _pinned(
          context,
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FrameOverlayPreview(
                settings: v,
                sensors: (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {},
                tags: frameTags(st),
                bg: _bg,
              ),
              const SizedBox(height: 4),
              const Text(
                'Так виглядатиме поверх фото (попередження — приклад)',
                textAlign: TextAlign.center,
                style: TextStyle(color: kMuted, fontSize: 11),
              ),
            ],
          ),
          ListView(
            controller: _sc,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              Row(
                children: [
                  for (final (id, label, icon, m) in framePresets)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: _PresetTile(
                          label: label,
                          icon: icon,
                          selected: preset == id,
                          // зі «Своєї» набір повертає стиль «Фоторамка»; розкладка лишається на потім
                          onTap: () => _set({...m, if (grid) 'photo_style': 'mini'}),
                        ),
                      ),
                    ),
                  if (_gridOk)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: _PresetTile(
                          label: 'Своя',
                          icon: Icons.grid_view_rounded,
                          selected: grid,
                          onTap: _openGrid,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (grid) ...[
                Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.grid_view_rounded, color: kAccent),
                            SizedBox(width: 12),
                            Expanded(child: Text('Своя розкладка', style: TextStyle(fontSize: 16))),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          info == '0'
                              ? 'Зараз на рамці лише фото.'
                              : '${parseGrid(v['photo_grid']).length} елементів. Кожен можна перетягнути, '
                                    'збільшити чи зменшити і вибрати, звідки брати дані — з мітки чи з інтернету.',
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.icon(
                          onPressed: _openGrid,
                          icon: const Icon(Icons.open_with),
                          label: const Text('Розставити на рамці'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              // ── Годинник ──
              if (!grid) _Section(
                icon: Icons.schedule,
                title: 'Годинник і дата',
                on: clockOn,
                onChanged: (x) => _set(
                  sep
                      ? (x
                            ? {'photo_clock': '1', if (info == '0') 'photo_info': '1'}
                            : (info == '2' ? {'photo_clock': '0'} : {'photo_info': '0'}))
                      : {'photo_info': x ? '1' : '0'},
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (st.settings.containsKey('photo_style')) ...[
                      _label('Стиль'),
                      _Choice(
                        value: v['photo_style']!,
                        options: [('classic', 'Звичайний'), ('mini', 'Фоторамка'), if (_gridOk) ('grid', 'Своя')],
                        onChanged: (x) => x == 'grid' ? _openGrid() : _set({'photo_style': x}),
                      ),
                      if (v['photo_style'] == 'mini')
                        const Padding(
                          padding: EdgeInsets.only(top: 6, bottom: 4),
                          child: Text(
                            'Великий годинник, під ним дата, погода й t° надворі (з мітки або з інтернету), без панелей. '
                            'Дані датчиків — тихим рядком нижче.',
                            style: TextStyle(color: kMuted, fontSize: 11),
                          ),
                        ),
                      _label('Де'),
                    ],
                    _PosPicker(
                      value: v['photo_info_pos']!,
                      options: const ['tl', 'tr', 'bl', 'br'],
                      onChanged: (p) => _set({'photo_info_pos': p}),
                    ),
                    if (st.settings.containsKey('photo_clock_size')) ...[
                      _label('Розмір'),
                      _Choice(
                        value: v['photo_clock_size']!,
                        options: const [('s', 'Малий'), ('m', 'Середній'), ('l', 'Великий')],
                        onChanged: (x) => _set({'photo_clock_size': x}),
                      ),
                    ],
                    if (st.settings.containsKey('photo_time_fmt')) ...[
                      _label('Час'),
                      _Choice(
                        value: v['photo_time_fmt']!,
                        options: const [('24', '14:05'), ('12', '2:05')],
                        onChanged: (x) => _set({'photo_time_fmt': x}),
                      ),
                    ],
                    if (st.settings.containsKey('photo_date_fmt')) ...[
                      _label('Дата'),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final (k, l) in const [
                            ('full', 'Середа, 16.12.2026'),
                            ('short', 'Ср, 16.12'),
                            ('date', '16.12.2026'),
                            ('off', 'Без дати'),
                          ])
                            ChoiceChip(
                              label: Text(l),
                              selected: v['photo_date_fmt'] == k,
                              onSelected: (_) => _set({'photo_date_fmt': k}),
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              // ── Дані ──
              if (!grid) _Section(
                icon: Icons.thermostat,
                title: 'Дані датчиків',
                on: info == '2',
                enabled: sep || info != '0',
                hint: !sep && info == '0' ? 'Спершу увімкніть годинник' : null,
                onChanged: (x) => _set(
                  sep
                      ? (x
                            ? {'photo_info': '2', if (info == '0') 'photo_clock': '0'}
                            : {'photo_info': clockOn ? '1' : '0'})
                      : {'photo_info': x ? '2' : '1'},
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Що саме'),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final (k, l) in const [
                          ('temperature', 'Температура'),
                          ('humidity', 'Вологість'),
                          ('pressure', 'Тиск'),
                          ('co2', 'CO₂'),
                          ('voc_index', 'VOC'),
                          ('nox_index', 'NOx'),
                          ('pm2_5', 'PM2.5'),
                          ('pm10', 'PM10'),
                          ('outdoor', 'Надворі'),
                        ])
                          FilterChip(
                            label: Text(l),
                            selected: _sensors(v).contains(k),
                            onSelected: (on) {
                              final n = [..._sensors(v)]..remove(k);
                              if (on) n.add(k);
                              _set({'photo_sensors': n.join(',')});
                            },
                          ),
                      ],
                    ),
                    ..._tagChips(v),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: v['photo_wx'] != '0',
                      onChanged: (x) => _set({'photo_wx': x ? '1' : '0'}),
                      title: const Text('Погода з інтернету (іконка + t°)'),
                    ),
                    _label('Вигляд'),
                    _Choice(
                      value: v['photo_layout']!,
                      options: const [
                        ('big', 'Велика t°'),
                        ('row', 'Рядок'),
                        ('col', 'Стовпчик'),
                        ('card', 'На панелі'),
                      ],
                      onChanged: (x) => _set({'photo_layout': x}),
                    ),
                    _label('Де'),
                    _PosPicker(
                      value: v['photo_data_pos']!,
                      options: const ['auto', 'tl', 'tr', 'bl', 'br'],
                      onChanged: (p) => _set({'photo_data_pos': p}),
                    ),
                  ],
                ),
              ),
              // ── Попередження ──
              if (!grid) _Section(
                icon: Icons.warning_amber_rounded,
                title: 'Попередження',
                subtitle: 'Лише коли щось не в нормі: CO₂, пил, VOC, вологість, t°',
                on: v['photo_alerts'] != '0',
                onChanged: (x) => _set({'photo_alerts': x ? '1' : '0'}),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _label('Вигляд'),
                    _Choice(
                      value: v['photo_alert_style']!,
                      options: const [
                        ('compact', 'Коротко'),
                        ('full', 'З порадою'),
                        ('stack', 'Стовпчиком'),
                        ('dots', 'Крапки'),
                      ],
                      onChanged: (x) => _set({'photo_alert_style': x}),
                    ),
                    _label('Де'),
                    _PosPicker(
                      value: v['photo_alert_pos']!,
                      options: const ['auto', 'tl', 'tc', 'tr', 'bl', 'bc', 'br'],
                      onChanged: (p) => _set({'photo_alert_pos': p}),
                    ),
                  ],
                ),
              ),
              // ── Підписи ──
              _Section(
                icon: Icons.subtitles_outlined,
                title: 'Підпис: дата й місце зйомки',
                subtitle: 'Коли зроблено фото і де (GPS); назви тем і спогадів — теж тут',
                on: v['photo_caption'] != '0',
                onChanged: (x) => _set({'photo_caption': x ? '1' : '0'}),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: st.settings['photo_geo'] != '0',
                      onChanged: (x) => _set({'photo_geo': x ? '1' : '0'}),
                      title: const Text('Місце зйомки (назва за GPS)'),
                    ),
                    _label('Де'),
                    if (st.settings.containsKey('photo_caption_pos'))
                      _PosPicker(
                        value: st.settings['photo_caption_pos'] ?? 'tc',
                        options: const ['tl', 'tc', 'tr', 'bl', 'bc', 'br'],
                        onChanged: (p) => _set({'photo_caption_pos': p}),
                      )
                    else
                      const Text(
                        'Вгорі по центру. Щоб вибрати інше місце — оновіть станцію.',
                        style: TextStyle(color: kMuted, fontSize: 12),
                      ),
                  ],
                ),
              ),
              // ── Показ ──
              const SectionTitle('Показ'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _label('Змінювати фото кожні'),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final x in const [10, 20, 30, 60, 300, 900, 3600])
                            ChoiceChip(
                              label: Text(x < 60 ? '$x с' : (x < 3600 ? '${x ~/ 60} хв' : '1 год')),
                              selected: '$x' == (st.settings['photo_sec'] ?? '20'),
                              onSelected: (_) => _set({'photo_sec': '$x'}),
                            ),
                        ],
                      ),
                      _label('Як вписувати фото'),
                      _Choice(
                        value: st.settings['photo_fit'] ?? 'auto',
                        options: const [('auto', 'Окремо'), ('cover', 'На весь екран'), ('fit', 'Повністю')],
                        onChanged: (x) => _set({'photo_fit': x}),
                      ),
                      if ((st.settings['photo_fit'] ?? 'auto') == 'auto')
                        const Padding(
                          padding: EdgeInsets.only(top: 4),
                          child: Text(
                            'Горизонтальні — на весь екран, вертикальні — повністю з розмитим тлом',
                            style: TextStyle(color: kMuted, fontSize: 11),
                          ),
                        ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: st.settings['photo_order'] == 'shuffle',
                        onChanged: (x) => _set({'photo_order': x ? 'shuffle' : 'seq'}),
                        title: const Text('Випадковий порядок'),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: st.settings['photo_fx'] != 'none',
                        onChanged: (x) => _set({'photo_fx': x ? 'fade' : 'none'}),
                        title: const Text('Плавний перехід'),
                      ),
                      if (st.settings.containsKey('photo_occasion'))
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          value: st.settings['photo_occasion'] != '0',
                          onChanged: (x) => _set({'photo_occasion': x ? '1' : '0'}),
                          title: const Text('Особливі дні — їхня підбірка'),
                        ),
                      if (st.settings.containsKey('photo_theme_every')) ...[
                        _label('Вставляти фото тем'),
                        _Choice(
                          value: st.settings['photo_theme_every'] ?? '20',
                          options: const [('0', 'Ні'), ('10', 'Кожні 10'), ('20', 'Кожні 20'), ('50', 'Кожні 50')],
                          onChanged: (x) => _set({'photo_theme_every': x}),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Прев'ю стоїть на місці — зверху, а коли телефон лежить, ліворуч; налаштування гортаються окремо,
  /// тож видно, як рамка змінюється від кожного перемикача.
  Widget _pinned(BuildContext context, Widget preview, Widget settings) => LayoutBuilder(
    builder: (context, c) {
      final bg = Theme.of(context).scaffoldBackgroundColor;
      // налаштування пропливають «під» прев'ю: легке затінення згори показує межу
      final list = Stack(
        fit: StackFit.expand,
        children: [
          settings,
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 12,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [bg, bg.withValues(alpha: 0)],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
      if (c.maxWidth >= 560 && c.maxWidth > c.maxHeight * 1.3) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: min(c.maxWidth * 0.45, 520),
              child: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 8, 4, 8), child: preview),
            ),
            Expanded(child: list),
          ],
        );
      }
      // не вище ~45 % екрана (низьке вікно, розділений екран) — тоді вужче, по центру
      final w = min(c.maxWidth - 32, c.maxHeight * 0.45 * 16 / 9);
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Center(
              child: SizedBox(width: max(0, w), child: preview),
            ),
          ),
          Expanded(child: list),
        ],
      );
    },
  );

  /// Станція 7.03+: інші мітки (мітку «Надворі» показує «Надворі») і що з них показувати.
  List<Widget> _tagChips(Map<String, String> v) {
    if (!st.settings.containsKey('photo_tag_vals')) return const [];
    final others = [for (final e in frameTags(st)) if (e['outdoor'] != true) e];
    final vals = (v['photo_tag_vals'] ?? '').split(',');
    return [
      if (others.isNotEmpty) ...[
        _label('Мітки'),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final e in others)
              FilterChip(
                avatar: Icon(e['kind'] == 'outdoor' ? Icons.park_outlined : Icons.sensors, size: 16),
                label: Text(frameTagName(e)),
                selected: _sensors(v).contains(frameTagKey('${e['mac']}')),
                onSelected: (on) {
                  final k = frameTagKey('${e['mac']}');
                  final n = [..._sensors(v)]..remove(k);
                  if (on) n.add(k);
                  _set({'photo_sensors': n.join(',')});
                },
              ),
          ],
        ),
      ],
      _label('З міток і «Надворі» показувати'),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final (k, l) in frameTagVals)
            FilterChip(
              label: Text(l),
              selected: vals.contains(k),
              onSelected: (on) {
                final n = {...vals}..remove(k);
                if (on) n.add(k);
                _set({'photo_tag_vals': [for (final (x, _) in frameTagVals) if (n.contains(x)) x].join(',')});
              },
            ),
        ],
      ),
      if (vals.contains('feels'))
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            '«Відчувається» — лише для міток надворі: температура, вологість і вітер з прогнозу погоди',
            style: TextStyle(color: kMuted, fontSize: 11),
          ),
        ),
    ];
  }

  List<String> _sensors(Map<String, String> v) => v['photo_sensors']!.split(',').where((e) => e.isNotEmpty).toList();

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 6),
    child: Text(t, style: const TextStyle(color: kMuted, fontSize: 12)),
  );
}

class _PresetTile extends StatelessWidget {
  const _PresetTile({required this.label, required this.icon, required this.selected, required this.onTap});
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? kAccent.withValues(alpha: 0.18) : kCard,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: selected ? kAccent : Colors.transparent),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        child: Column(
          children: [
            Icon(icon, color: selected ? kAccent : kMuted),
            const SizedBox(height: 4),
            Text(label, textAlign: TextAlign.center, maxLines: 2, style: const TextStyle(fontSize: 11)),
          ],
        ),
      ),
    ),
  );
}

class _Section extends StatelessWidget {
  const _Section({
    required this.icon,
    required this.title,
    required this.on,
    required this.onChanged,
    required this.child,
    this.subtitle,
    this.hint,
    this.enabled = true,
  });
  final IconData icon;
  final String title;
  final String? subtitle, hint;
  final bool on, enabled;
  final ValueChanged<bool> onChanged;
  final Widget child;

  @override
  Widget build(BuildContext context) => Card(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          secondary: Icon(icon, color: on ? kAccent : kMuted),
          title: Text(title),
          subtitle: (hint ?? subtitle) == null
              ? null
              : Text((hint ?? subtitle)!, style: const TextStyle(color: kMuted, fontSize: 12)),
          value: on,
          onChanged: enabled ? onChanged : null,
        ),
        if (on) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: child),
      ],
    ),
  );
}

class _Choice extends StatelessWidget {
  const _Choice({required this.value, required this.options, required this.onChanged});
  final String value;
  final List<(String, String)> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<String>(
    segments: [
      for (final (v, l) in options)
        ButtonSegment(
          value: v,
          label: FittedBox(child: Text(l)),
        ),
    ],
    selected: {options.any((o) => o.$1 == value) ? value : options.first.$1},
    showSelectedIcon: false,
    onSelectionChanged: (x) => onChanged(x.first),
  );
}

/// Вибір місця: маленький «екран» 16:9 з точками в кутах/по центру країв + «Авто».
class _PosPicker extends StatelessWidget {
  const _PosPicker({required this.value, required this.options, required this.onChanged});
  final String value;
  final List<String> options;
  final ValueChanged<String> onChanged;

  static Alignment align(String p) => switch (p) {
    'tl' => Alignment.topLeft,
    'tc' => Alignment.topCenter,
    'tr' => Alignment.topRight,
    'bl' => Alignment.bottomLeft,
    'bc' => Alignment.bottomCenter,
    _ => Alignment.bottomRight,
  };

  @override
  Widget build(BuildContext context) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 8,
      children: [
        SizedBox(
          width: 150,
          height: 90,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFF1C2740),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: const Color(0x33FFFFFF)),
            ),
            child: Stack(
              children: [
                for (final p in options.where((o) => o != 'auto'))
                  Align(
                    alignment: align(p),
                    child: InkWell(
                      onTap: () => onChanged(p),
                      customBorder: const CircleBorder(),
                      child: Padding(
                        padding: const EdgeInsets.all(8),
                        child: Container(
                          width: 18,
                          height: 18,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: value == p ? kAccent : Colors.transparent,
                            border: Border.all(color: value == p ? kAccent : kMuted, width: 2),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (options.contains('auto'))
          ChoiceChip(
            label: const Text('Авто'),
            tooltip: 'Навпроти годинника',
            selected: value == 'auto',
            onSelected: (_) => onChanged('auto'),
          ),
      ],
    );
  }
}

/// Мітка в прев'ю, як у станції «Велика t°»: «Надворі −3.2° · відч. −9° · 86%».
String _tagText(Map<String, dynamic>? e, Map<String, String> s, {bool outdoor = false}) {
  final vals = (s['photo_tag_vals'] ?? 'temperature,feels').split(',');
  final v = (e?['vals'] as Map?) ?? const {};
  final t = (v['temperature'] as num?) ?? (e == null && outdoor ? -2 : null);
  final h = (v['humidity'] as num?) ?? (e == null && outdoor ? 80 : null);
  final p = v['pressure'] as num?;
  final out = outdoor || e?['kind'] == 'outdoor';
  final f = out ? feelsLike(t, h, windKmh: OutdoorWind.now.value) : null;
  String deg(num x, int d) => '${x.toStringAsFixed(d).replaceFirst('-', '−')}°';
  return [
    e == null ? 'надворі' : frameTagName(e).toLowerCase(),
    if (vals.contains('temperature') && t != null) deg(t, 1),
    if (vals.contains('feels') && f != null) 'відч. ${deg(f, 0)}',
    if (vals.contains('humidity') && h != null) '${h.round()}%',
    if (vals.contains('pressure') && p != null) '${p.round()} гПа',
  ].join(' ');
}

/// Прев'ю стилю «Фоторамка» (станція 7.06+): великий годинник, під ним «Сб, 19 груд. ⛅ 3°», тихий рядок даних.
Widget _mini(Map<String, String> s, List<String> items, String Function(String) val, DateTime now, bool right) {
  const sh = [Shadow(blurRadius: 8, color: Colors.black54, offset: Offset(0, 1))];
  const mon = ['січ.', 'лют.', 'бер.', 'квіт.', 'трав.', 'черв.', 'лип.', 'серп.', 'вер.', 'жовт.', 'лист.', 'груд.'];
  const ab = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'];
  String two(int v) => v.toString().padLeft(2, '0');
  final big = switch (s['photo_clock_size']) {
    's' => 22.0,
    'l' => 38.0,
    _ => 30.0,
  };
  final date = switch (s['photo_date_fmt']) {
    'off' => '',
    'date' => '${two(now.day)}.${two(now.month)}.${now.year}',
    'short' => '${now.day} ${mon[now.month - 1]}',
    _ => '${ab[now.weekday - 1]}, ${now.day} ${mon[now.month - 1]}',
  };
  final out = val('outdoor').replaceFirst(RegExp(r'^\S+ ?'), '');
  final data = [for (final k in items) if (k != 'outdoor') val(k)].join('   ');
  return Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: right ? CrossAxisAlignment.end : CrossAxisAlignment.start,
    children: [
      if (s['photo_clock'] != '0') ...[
        Text(
          s['photo_time_fmt'] == '12' ? '${(now.hour + 11) % 12 + 1}:${two(now.minute)}' : '${two(now.hour)}:${two(now.minute)}',
          style: TextStyle(color: Colors.white, fontSize: big, fontWeight: FontWeight.w700, height: 1, shadows: sh),
        ),
        Text(
          [date, if (s['photo_wx'] != '0') '⛅', out].where((e) => e.isNotEmpty).join(' '),
          style: TextStyle(color: Colors.white, fontSize: big * 0.36, fontWeight: FontWeight.w600, shadows: sh),
        ),
      ],
      if (s['photo_info'] == '2' && data.isNotEmpty)
        Text(data, style: TextStyle(color: Colors.white, fontSize: big * 0.27, shadows: sh)),
    ],
  );
}

/// Прев'ю 16:9: де опиниться годинник, дані, попередження й підпис (як розставляє станція 6.74+).
class FrameOverlayPreview extends StatelessWidget {
  const FrameOverlayPreview({super.key, required this.settings, this.sensors = const {}, this.tags = const [], this.bg});
  final Map<String, String> settings;
  final Map<String, dynamic> sensors;

  /// Прив'язані мітки (state.ext) — для «Надворі» і tag_… у прев'ю.
  final List<Map<String, dynamic>> tags;
  final Uint8List? bg;

  /// Де фактично будуть дані й попередження (розв'язати «auto»).
  static (String clock, String data, String alert) positions(Map<String, String> s) {
    final c = s['photo_info_pos'] ?? 'bl';
    var d = s['photo_data_pos'] ?? 'auto';
    if (d == 'auto') d = c[0] + (c[1] == 'r' ? 'l' : 'r');
    var a = s['photo_alert_pos'] ?? 'auto';
    if (a == 'auto') a = '${c[0] == 't' ? 'b' : 't'}c';
    return (c, d, a);
  }

  @override
  Widget build(BuildContext context) {
    final s = {..._def, ...settings};
    final info = s['photo_info']!;
    final (cpos, dpos, apos) = positions(s);
    final capPos = s['photo_caption_pos'] ?? 'tc';
    const sh = [Shadow(blurRadius: 6, color: Colors.black87)];
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    const days = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'];
    const fullDays = ['Понеділок', 'Вівторок', 'Середа', 'Четвер', 'Пʼятниця', 'Субота', 'Неділя'];

    String val(String k) {
      final v = sensors[k];
      return switch (k) {
        'temperature' => '${(v as num?)?.toStringAsFixed(1) ?? '21.8'}°',
        'humidity' => '${(v as num?)?.round() ?? 44}%',
        'pressure' => '${(v as num?)?.round() ?? 1013} гПа',
        'co2' => '${(v as num?)?.round() ?? 640} ppm',
        'voc_index' => 'VOC ${(v as num?)?.round() ?? 90}',
        'nox_index' => 'NOx ${(v as num?)?.round() ?? 1}',
        'pm2_5' => 'PM2.5 ${(v as num?)?.round() ?? 5}',
        'pm10' => 'PM10 ${(v as num?)?.round() ?? 7}',
        'outdoor' => _tagText(tags.where((e) => e['outdoor'] == true).firstOrNull, s, outdoor: true),
        _ when k.startsWith('tag_') => _tagText(tags.where((e) => frameTagKey('${e['mac']}') == k).firstOrNull, s),
        _ => k,
      };
    }

    final items = s['photo_sensors']!.split(',').where((e) => e.isNotEmpty).toList();
    final layout = s['photo_layout']!;
    Widget data() {
      final wx = s['photo_wx'] != '0'
          ? const [
              Text(
                '🌧 3°',
                style: TextStyle(color: Colors.white, fontSize: 11, shadows: sh),
              ),
            ]
          : <Widget>[];
      final right = dpos[1] == 'r';
      if (layout == 'col' || layout == 'card') {
        final col = Column(
          crossAxisAlignment: right ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final k in items)
              Text(
                val(k),
                style: const TextStyle(color: Colors.white, fontSize: 11, shadows: sh),
              ),
            ...wx,
          ],
        );
        return layout == 'card'
            ? Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(color: const Color(0x99081018), borderRadius: BorderRadius.circular(8)),
                child: col,
              )
            : col;
      }
      if (layout == 'big' && items.isNotEmpty) {
        return Column(
          crossAxisAlignment: right ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              val(items.first),
              style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600, shadows: sh),
            ),
            if (items.length > 1 || wx.isNotEmpty)
              Text(
                [for (final k in items.skip(1)) val(k), if (wx.isNotEmpty) '🌧 3°'].join('  '),
                style: const TextStyle(color: Colors.white70, fontSize: 10, shadows: sh),
              ),
          ],
        );
      }
      return Text(
        [for (final k in items) val(k), if (wx.isNotEmpty) '🌧 3°'].join('  '),
        style: const TextStyle(color: Colors.white, fontSize: 11, shadows: sh),
      );
    }

    Widget alert() {
      final style = s['photo_alert_style']!;
      Widget pill(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: style == 'dots'
            ? null
            : BoxDecoration(color: const Color(0xCC7A4A05), borderRadius: BorderRadius.circular(10)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (style == 'dots') const Text('● ', style: TextStyle(color: kWarn, fontSize: 10)),
            Text(
              t,
              style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w600, shadows: sh),
            ),
          ],
        ),
      );
      return switch (style) {
        'full' => pill('CO₂ 1350 — провітріть'),
        'stack' => Column(
          mainAxisSize: MainAxisSize.min,
          children: [pill('CO₂ 1350 — провітріть'), const SizedBox(height: 2), pill('Сухо 28% — зволожте')],
        ),
        _ => Row(
          mainAxisSize: MainAxisSize.min,
          children: [pill('CO₂ 1350'), const SizedBox(width: 4), pill('Сухо 28%')],
        ),
      };
    }

    Widget at(String p, Widget w) => Positioned.fill(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Align(alignment: _PosPicker.align(p), child: w),
      ),
    );

    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          fit: StackFit.expand,
          children: [
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF5B86C5), Color(0xFFE8A47C), Color(0xFF2E4636)],
                  stops: [0, 0.55, 0.56],
                ),
              ),
            ),
            if (bg != null)
              Image.memory(bg!, fit: BoxFit.cover, gaplessPlayback: true, errorBuilder: (_, _, _) => const SizedBox()),
            if (s['photo_caption'] != '0' && !(apos == capPos && s['photo_alerts'] != '0'))
              at(
                capPos,
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(color: const Color(0x96081018), borderRadius: BorderRadius.circular(10)),
                  child: Text(
                    s['photo_geo'] == '0' ? '16 груд 2023' : '16 груд 2023 · Яремче',
                    style: const TextStyle(color: Colors.white, fontSize: 10),
                  ),
                ),
              ),
            if (s['photo_style'] == 'grid' && info != '0')
              Positioned.fill(
                child: FrameGridView(
                  items: parseGrid(s['photo_grid']),
                  data: GridData(settings: s, sensors: sensors, tags: tags),
                ),
              )
            else if (s['photo_style'] == 'mini' && info != '0')
              at(cpos, _mini(s, items, val, now, cpos[1] == 'r'))
            else if (info != '0' && s['photo_clock'] != '0' && s['photo_style'] != 'grid')
              at(
                cpos,
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: cpos[1] == 'r' ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                  children: [
                    Text(
                      s['photo_time_fmt'] == '12'
                          ? '${(now.hour + 11) % 12 + 1}:${two(now.minute)}'
                          : '${two(now.hour)}:${two(now.minute)}',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: switch (s['photo_clock_size']) {
                          's' => 16.0,
                          'l' => 30.0,
                          _ => 22.0,
                        },
                        fontWeight: FontWeight.w600,
                        shadows: sh,
                      ),
                    ),
                    if (s['photo_date_fmt'] != 'off')
                      Text(switch (s['photo_date_fmt']) {
                        'short' => '${days[now.weekday - 1]}, ${two(now.day)}.${two(now.month)}',
                        'date' => '${two(now.day)}.${two(now.month)}.${now.year}',
                        _ => '${fullDays[now.weekday - 1]}, ${two(now.day)}.${two(now.month)}.${now.year}',
                      }, style: const TextStyle(color: Colors.white70, fontSize: 10, shadows: sh)),
                  ],
                ),
              ),
            if (s['photo_style'] != 'mini' && s['photo_style'] != 'grid' && info == '2' && (items.isNotEmpty || s['photo_wx'] != '0'))
              at(dpos, data()),
            if (s['photo_alerts'] != '0' && s['photo_style'] != 'grid') at(apos, alert()),
          ],
        ),
      ),
    );
  }
}
