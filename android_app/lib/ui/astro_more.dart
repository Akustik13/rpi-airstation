import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'astro_page.dart';
import 'common.dart';

/// Розширення сторінки «Астро» (станція 6.82+): небо зараз (планети в справжніх сузір'ях),
/// наступні ретрогради, астрологія (якщо ввімкнена), джерела даних і налаштування.
const _violet = Color(0xFFA78BFA);
const _gold = Color(0xFFFBBF24);

List<Map<String, dynamic>> _maps(Object? v) => [for (final e in (v as List?) ?? []) (e as Map).cast<String, dynamic>()];

/// Окрема сторінка «Астро» (відкривається тапом по віджету): та сама вкладка + налаштування.
class AstroPage extends StatelessWidget {
  const AstroPage({super.key, required this.station});
  final Station station;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Астро'),
      actions: [
        IconButton(
          tooltip: 'Налаштування Астро',
          icon: const Icon(Icons.tune),
          onPressed: () => openAstroSettings(context, station),
        ),
      ],
    ),
    body: AstroTab(station: station),
  );
}

void openAstroSettings(BuildContext context, Station st) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => AstroSettingsPage(station: st)));

/// Усі нові блоки під старими картками.
List<Widget> astroExtras(BuildContext context, Station st, Map<String, dynamic> a) {
  final sky = ((a['sky'] as Map?) ?? {}).cast<String, dynamic>();
  final bodies = _maps(sky['bodies']);
  final next = _maps(sky['next_retro']);
  final src = ((a['sources'] as Map?) ?? {}).cast<String, dynamic>();
  return [
    if (bodies.isNotEmpty) ...[const SectionTitle('Небо зараз · сузір\'я'), SkyCard(bodies: bodies)],
    if (next.isNotEmpty) ...[const SectionTitle('Наступні ретрогради'), NextRetroCard(items: next)],
    if (sky['astrology'] == true) ...[const SectionTitle('Астрологія'), AstrologyCard(sky: sky)],
    const SectionTitle('Дані й налаштування'),
    SourcesCard(src: src, astrology: sky['astrology'] == true, onSettings: () => openAstroSettings(context, st)),
  ];
}

/// Сонце, Місяць і планети: у якому сузір'ї, напрям руху.
class SkyCard extends StatelessWidget {
  const SkyCard({super.key, required this.bodies});
  final List<Map<String, dynamic>> bodies;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        children: [
          for (final b in bodies)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
              child: Row(
                children: [
                  SizedBox(
                    width: 30,
                    child: Text(
                      '${b['glyph'] ?? ''}',
                      style: TextStyle(fontSize: 20, color: b['retro'] == true ? _violet : _gold),
                    ),
                  ),
                  Expanded(
                    child: Text('${b['name'] ?? b['key']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                  Flexible(
                    child: Text(
                      '${b['constellation'] ?? ''}',
                      textAlign: TextAlign.end,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMuted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 26,
                    child: Text(
                      b['retro'] == true ? '℞' : '→',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: b['retro'] == true ? _violet : kMuted, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(14, 6, 14, 6),
            child: Text(
              'Справжні сузір\'я на небі (з Змієносцем), не знаки зодіаку. ℞ — видимий зворотний рух.',
              style: TextStyle(color: kMuted, fontSize: 11),
            ),
          ),
        ],
      ),
    ),
  );
}

class NextRetroCard extends StatelessWidget {
  const NextRetroCard({super.key, required this.items});
  final List<Map<String, dynamic>> items;

  static String date(String iso) {
    final p = iso.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}.${p[0]}' : iso;
  }

  @override
  Widget build(BuildContext context) => Card(
    child: Column(
      children: [
        for (final r in items)
          ListTile(
            dense: true,
            leading: CircleAvatar(
              radius: 16,
              backgroundColor: _violet.withValues(alpha: 0.15),
              child: Text('${r['glyph'] ?? '℞'}', style: const TextStyle(color: _violet, fontSize: 16)),
            ),
            title: Text('${r['planet']} ℞'),
            subtitle: Text('з ${date('${r['start_date'] ?? ''}')}'),
            trailing: Text(
              'за ${r['in_days']} дн.',
              style: const TextStyle(color: _violet, fontWeight: FontWeight.w700),
            ),
          ),
      ],
    ),
  );
}

/// Знаки Сонця й Місяця, асцендент, MC, місячний день, стихії, планети в знаках, аспекти.
class AstrologyCard extends StatelessWidget {
  const AstrologyCard({super.key, required this.sky});
  final Map<String, dynamic> sky;

  static Color kindColor(String k) => switch (k) {
    'soft' => kGood,
    'hard' => kBad,
    _ => _gold,
  };

  @override
  Widget build(BuildContext context) {
    Map<String, dynamic> m(String k) => ((sky[k] as Map?) ?? {}).cast<String, dynamic>();
    final sun = m('sun_sign'), moon = m('moon_sign'), asc = m('asc'), mc = m('mc');
    final el = ((sky['elements'] as Map?) ?? {}).cast<String, dynamic>();
    final planets = _maps(sky['planets']);
    final aspects = _maps(sky['aspects']);
    Widget sign(String label, Map<String, dynamic> s) => s.isEmpty
        ? const SizedBox.shrink()
        : Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(color: _violet.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(12)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(label, style: const TextStyle(color: kMuted, fontSize: 11)),
                Text(
                  '${s['glyph'] ?? ''} ${s['sign'] ?? ''}',
                  style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                ),
                if ('${s['deg'] ?? ''}'.isNotEmpty)
                  Text('${s['deg']}', style: const TextStyle(color: kMuted, fontSize: 11)),
              ],
            ),
          );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                sign('Сонце', sun),
                sign('Місяць', moon),
                sign('Асцендент', asc),
                sign('MC', mc),
                if (sky['lunar_day'] != null) sign('Місячний день', {'glyph': '☾', 'sign': '${sky['lunar_day']}'}),
              ],
            ),
            if ('${moon['text'] ?? ''}'.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('Місяць у знаку ${moon['sign']}: ${moon['text']}', style: const TextStyle(height: 1.3)),
            ],
            if (el.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final e in el.entries)
                    Chip(visualDensity: VisualDensity.compact, label: Text('${e.key}: ${e.value}')),
                ],
              ),
            ],
            if (planets.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text('Планети в знаках', style: TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 4),
              for (final p in planets)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 26,
                        child: Text('${p['glyph'] ?? ''}', style: const TextStyle(color: _gold)),
                      ),
                      Expanded(child: Text('${p['name'] ?? p['key']}')),
                      Flexible(
                        child: Text(
                          '${p['sign_glyph'] ?? ''} ${p['sign'] ?? ''} ${p['deg'] ?? ''}',
                          textAlign: TextAlign.end,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: kMuted),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (aspects.isNotEmpty) ...[
              const SizedBox(height: 12),
              const Text('Аспекти дня', style: TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 4),
              for (final x in aspects)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 4,
                        height: 34,
                        margin: const EdgeInsets.only(right: 10, top: 2),
                        decoration: BoxDecoration(
                          color: kindColor('${x['kind']}'),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${x['a_name']} ${x['glyph'] ?? ''} ${x['b_name']} · ${x['name']} (орб ${x['orb']}°)',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            if ('${x['text'] ?? ''}'.isNotEmpty)
                              Text('${x['text']}', style: const TextStyle(color: kMuted, height: 1.3)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 8),
            const Text('Для настрою, не наукова порада.', style: TextStyle(color: kMuted, fontSize: 11)),
          ],
        ),
      ),
    );
  }
}

/// Звідки дані + кнопка налаштувань.
class SourcesCard extends StatelessWidget {
  const SourcesCard({super.key, required this.src, required this.astrology, required this.onSettings});
  final Map<String, dynamic> src;
  final bool astrology;
  final VoidCallback onSettings;

  static String kpName(String k) => switch (k) {
    'gfz' => 'GFZ Потсдам',
    'noaa' => 'NOAA SWPC',
    _ => k,
  };

  @override
  Widget build(BuildContext context) {
    final kp = ((src['kp'] as Map?) ?? {}).cast<String, dynamic>();
    final used = '${kp['used'] ?? kp['selected'] ?? ''}';
    final err = '${kp['error'] ?? ''}';
    Widget row(String l, String v, {Color? c}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Text(l, style: const TextStyle(color: kMuted)),
          ),
          Expanded(
            child: Text(v, style: TextStyle(color: c)),
          ),
        ],
      ),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (src.isEmpty)
              const Text('Оновіть станцію до 6.82, щоб вибирати джерела й астрологію.', style: TextStyle(color: kMuted))
            else ...[
              if (used.isNotEmpty) row('Kp зараз', kpName(used)),
              if (err.isNotEmpty && err != 'null') row('', 'Обране джерело не відповіло: $err', c: kWarn),
              if (src['kp_forecast'] != null) row('Прогноз Kp', '${src['kp_forecast']}'),
              if (src['ephemeris'] != null) row('Положення планет', 'розрахунок на станції (~0.1°)'),
              if (src['retro'] != null) row('Ретрогради', src['retro'] == 'table' ? 'таблиця' : 'розрахунок'),
              row('Астрологія', astrology ? 'увімкнена' : 'вимкнена'),
            ],
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: onSettings,
                icon: const Icon(Icons.tune, size: 18),
                label: const Text('Налаштування'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Налаштування «Астро» на станції (6.82): джерело Kp, астрологія, зодіак, аспекти, орб, ретрогради.
class AstroSettingsPage extends StatefulWidget {
  const AstroSettingsPage({super.key, required this.station});
  final Station station;
  @override
  State<AstroSettingsPage> createState() => _AstroSettingsPageState();
}

class _AstroSettingsPageState extends State<AstroSettingsPage> {
  static const defaults = {
    'kp_source': 'noaa',
    'astro_astrology': '0',
    'astro_zodiac': 'tropical',
    'astro_aspects': '1',
    'astro_orb': '6',
    'astro_retro_src': 'calc',
  };
  Station get st => widget.station;
  String v(String k) => st.settings[k] ?? defaults[k]!;
  bool get supported => st.settings.containsKey('kp_source') || st.settings.containsKey('astro_astrology');

  Future<void> _set(String k, String val) async {
    final ok = await st.saveSettings({k: val});
    if (!mounted) return;
    setState(() {});
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(st.error ?? 'Не вдалося зберегти')));
    }
  }

  Widget _choice(String title, String k, Map<String, String> opts, {String? hint}) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        if (hint != null) Text(hint, style: const TextStyle(color: kMuted, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final e in opts.entries)
              ChoiceChip(label: Text(e.value), selected: v(k) == e.key, onSelected: (_) => _set(k, e.key)),
          ],
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final astro = v('astro_astrology') == '1';
    return Scaffold(
      appBar: AppBar(title: const Text('Налаштування Астро')),
      body: ListenableBuilder(
        listenable: st,
        builder: (_, _) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!supported)
              const Card(
                child: ListTile(
                  leading: Icon(Icons.info_outline, color: kWarn),
                  title: Text('Потрібна станція 6.82+'),
                  subtitle: Text('Оновіть станцію — тоді тут можна вибрати джерела даних і астрологію.'),
                ),
              ),
            const SectionTitle('Джерела даних'),
            _choice('Магнітні бурі (Kp зараз)', 'kp_source', const {
              'noaa': 'NOAA SWPC (США)',
              'gfz': 'GFZ Потсдам',
            }, hint: 'Якщо обране не відповідає — станція бере NOAA. Прогноз на 3 дні — завжди NOAA.'),
            _choice('Ретроградні планети', 'astro_retro_src', const {
              'calc': 'Розрахунок на станції',
              'table': 'Таблиця дат',
            }, hint: 'Розрахунок працює на будь-який рік без інтернету.'),
            const SectionTitle('Астрологія'),
            SwitchListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              title: const Text('Показувати астрологію'),
              subtitle: const Text('Знаки Сонця й Місяця, асцендент, аспекти, поради до ретроградів'),
              value: astro,
              onChanged: (b) => _set('astro_astrology', b ? '1' : '0'),
            ),
            if (astro) ...[
              _choice('Зодіак', 'astro_zodiac', const {
                'tropical': 'Тропічний (західний)',
                'sidereal': 'Сидеричний (ведичний)',
              }),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: const Text('Аспекти між планетами'),
                value: v('astro_aspects') == '1',
                onChanged: (b) => _set('astro_aspects', b ? '1' : '0'),
              ),
              if (v('astro_aspects') == '1')
                _choice('Орб аспектів', 'astro_orb', const {
                  '4': '4° — лише точні',
                  '6': '6°',
                  '8': '8° — більше аспектів',
                }),
            ],
            const SizedBox(height: 12),
            const Text(
              'Небо (сузір\'я, ретрогради) рахується на самій станції без інтернету. Астрологія — для настрою.',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
