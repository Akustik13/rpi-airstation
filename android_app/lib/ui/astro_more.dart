import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/widget_charts.dart' show nowPos;
import '../station.dart';
import '../services/astro_loc.dart';
import '../services/storm_outlook.dart';
import 'astro_page.dart';
import 'common.dart';
import 'location_picker.dart';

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
          tooltip: 'Довідка',
          icon: const Icon(Icons.help_outline),
          onPressed: () =>
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => AstroHelpPage(help: astroHelp(const {})))),
        ),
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
    if (bodies.isNotEmpty) ...[
      const SectionTitle('Небо зараз · сузір\'я'),
      SkyCard(bodies: bodies, onTap: (k) => showPlanetSheet(context, a, k)),
    ],
    if (next.isNotEmpty) ...[
      const SectionTitle('Наступні ретрогради'),
      NextRetroCard(items: next, onTap: (k) => showPlanetSheet(context, a, k)),
    ],
    if (sky['astrology'] == true) ...[const SectionTitle('Астрологія'), AstrologyCard(sky: sky)],
    const SectionTitle('Дані й налаштування'),
    SourcesCard(src: src, astrology: sky['astrology'] == true, onSettings: () => openAstroSettings(context, st)),
  ];
}

/// Сонце, Місяць і планети: у якому сузір'ї, напрям руху.
class SkyCard extends StatelessWidget {
  const SkyCard({super.key, required this.bodies, this.onTap});
  final List<Map<String, dynamic>> bodies;
  final void Function(String key)? onTap;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        children: [
          for (final b in bodies)
            InkWell(
              onTap: onTap == null ? null : () => onTap!('${b['key']}'),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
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
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(14, 6, 14, 6),
            child: Text(
              'Справжні сузір\'я на небі (з Змієносцем), не знаки зодіаку. ℞ — видимий зворотний рух. '
              'Торкніться планети — деталі.',
              style: TextStyle(color: kMuted, fontSize: 11),
            ),
          ),
        ],
      ),
    ),
  );
}

class NextRetroCard extends StatelessWidget {
  const NextRetroCard({super.key, required this.items, this.onTap});
  final List<Map<String, dynamic>> items;
  final void Function(String key)? onTap;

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
            onTap: onTap == null ? null : () => onTap!('${r['key']}'),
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

// ───────────── b40: локація, магнітні бурі, деталі по тапу, довідка ─────────────

/// Що таке кожне світило: (астрономія, що з ним пов'язує астрологія).
const planetInfo = <String, (String, String)>{
  'sun': ('Наша зоря. Видимий шлях Сонця небом за рік — екліптика.', 'Особистість, енергія, воля.'),
  'moon': ('Супутник Землі, обходить небо за ~27 днів, фаза повторюється кожні 29,5 дня.', 'Емоції, настрій, дім.'),
  'mercury': (
    'Найближча до Сонця планета, рік — 88 днів. Ретроград ~3 рази на рік.',
    'Мислення, розмови, документи, дороги.',
  ),
  'venus': ('Найяскравіша «зірка» вечора чи ранку, рік — 225 днів.', 'Любов, краса, гроші, стосунки.'),
  'mars': ('Червона планета, рік — 687 днів. Ретроград раз на ~2 роки.', 'Дія, сміливість, суперечки, спорт.'),
  'jupiter': ('Найбільша планета, обходить небо за ~12 років.', 'Зростання, навчання, подорожі, удача.'),
  'saturn': ('Планета з кільцями, обходить небо за ~29 років.', 'Обов\'язки, дисципліна, межі, терпіння.'),
  'uranus': ('Крижаний гігант, ледь видно неозброєним оком, період ~84 роки.', 'Зміни, несподіванки, технології.'),
  'neptune': ('Найдальша планета, видно лише в телескоп, період ~165 років.', 'Мрії, інтуїція, ілюзії.'),
  'pluto': ('Карликова планета, період ~248 років.', 'Глибокі перетворення.'),
};

/// Запасна довідка, якщо станція її не надіслала (до 6.83).
const _helpFallback = [
  {
    'key': 'kp',
    'title': 'Магнітні бурі (Kp)',
    'text':
        'Kp — наскільки збурене магнітне поле Землі, від 0 до 9, рахують кожні 3 години. '
        'До 3 — спокійно, 4 — неспокійно, від 5 — буря (G1 слабка … G5 екстремальна). '
        'Метеочутливі люди в бурю можуть відчувати головний біль чи втому; за сильної бурі видно полярне сяйво далеко на південь.',
  },
  {
    'key': 'retro',
    'title': 'Ретроградна планета',
    'text':
        'Земля й планета рухаються з різною швидкістю, тож кілька тижнів здається, що планета на небі йде назад. '
        'Це лише оптичний ефект. В астрології такі періоди радять для перегляду й завершення справ, а не для нових починань.',
  },
  {
    'key': 'constellation',
    'title': 'Сузір\'я і знаки зодіаку',
    'text':
        'Сузір\'я — справжні ділянки неба, де зараз видно планету (13 уздовж екліптики, разом зі Змієносцем). '
        'Знаки — астрологічна шкала з 12 рівних частин по 30°, вони не збігаються із сузір\'ями.',
  },
  {
    'key': 'asc',
    'title': 'Асцендент і MC',
    'text':
        'Асцендент — знак, що саме сходить на сході для вашого місця; MC — найвища точка екліптики. '
        'Обидва залежать від місця й часу, тому для телефону й станції можуть різнитися.',
  },
  {
    'key': 'aspects',
    'title': 'Аспекти',
    'text':
        'Кути між планетами. З\'єднання 0° — злиття, секстиль 60° і тригон 120° — гармонія (зелені), '
        'квадрат 90° і опозиція 180° — напруга (червоні). Орб — допустиме відхилення від точного кута.',
  },
  {
    'key': 'note',
    'title': 'Важливо',
    'text': 'Положення планет, фази й Kp — точні розрахунки й вимірювання. Астрологічні тлумачення — для настрою, не наукова чи медична порада.',
  },
];

List<Map<String, dynamic>> astroHelp(Map<String, dynamic> a) {
  final h = _maps(a['help']);
  return h.isNotEmpty ? h : [for (final e in _helpFallback) Map<String, dynamic>.from(e)];
}

String? helpText(Map<String, dynamic> a, String key) {
  for (final h in astroHelp(a)) {
    if (h['key'] == key) return '${h['text']}';
  }
  return null;
}

/// Нижня шторка з деталями.
Future<void> showAstroSheet(BuildContext context, {required String title, String? glyph, required List<Widget> body}) =>
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.55,
        maxChildSize: 0.92,
        builder: (_, sc) => ListView(
          controller: sc,
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          children: [
            Row(
              children: [
                if (glyph != null) ...[
                  Text(glyph, style: const TextStyle(fontSize: 30, color: _gold)),
                  const SizedBox(width: 12),
                ],
                Expanded(
                  child: Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...body,
          ],
        ),
      ),
    );

Widget _para(String head, String text, {Color? color}) => Padding(
  padding: const EdgeInsets.only(bottom: 12),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        head,
        style: TextStyle(color: color ?? kMuted, fontSize: 12, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 3),
      Text(text, style: const TextStyle(height: 1.35)),
    ],
  ),
);

/// Деталі планети: де на небі, чи ретроград, знак (з астрологією), що означає.
void showPlanetSheet(BuildContext context, Map<String, dynamic> a, String key) {
  final sky = ((a['sky'] as Map?) ?? {}).cast<String, dynamic>();
  Map<String, dynamic>? find(Object? list) {
    for (final e in _maps(list)) {
      if (e['key'] == key) return e;
    }
    return null;
  }

  final b = find(sky['bodies']) ?? {};
  final p = find(sky['planets']);
  final nr = find(sky['next_retro']);
  final name = '${b['name'] ?? p?['name'] ?? key}';
  Map<String, dynamic>? retro;
  for (final r in _maps(a['retro'])) {
    if (r['planet'] == name) retro = r;
  }
  final info = planetInfo[key];
  final aspects = [
    for (final x in _maps(sky['aspects']))
      if (x['a'] == key || x['b'] == key || x['a_name'] == name || x['b_name'] == name) x,
  ];
  showAstroSheet(
    context,
    title: name,
    glyph: '${b['glyph'] ?? p?['glyph'] ?? ''}',
    body: [
      if (b['constellation'] != null)
        _para(
          'На небі',
          'У сузір\'ї ${b['constellation']}'
              '${b['speed'] is num && key != 'sun' && key != 'moon' ? ' · ${(b['speed'] as num).abs().toStringAsFixed(2)}°/добу' : ''}'
              '${b['retro'] == true ? ' · рухається назад (ретроград)' : ''}.',
        ),
      if (retro != null)
        _para(
          'Ретроград',
          '${retro['from']} – ${retro['to']}, ${retro['phase'] ?? ''}, лишилось ${retro['days_left']} дн.'
              '${'${retro['area'] ?? ''}'.isNotEmpty ? '\nСфери: ${retro['area']}' : ''}'
              '${'${retro['advice'] ?? ''}'.isNotEmpty ? '\nПорада: ${retro['advice']}' : ''}',
          color: _violet,
        ),
      if (nr != null)
        _para('Наступний ретроград', 'з ${NextRetroCard.date('${nr['start_date']}')} (за ${nr['in_days']} дн.)'),
      if (p != null) _para('Знак зодіаку', '${p['sign_glyph'] ?? ''} ${p['sign'] ?? ''} ${p['deg'] ?? ''}'),
      if (aspects.isNotEmpty)
        _para(
          'Аспекти сьогодні',
          [
            for (final x in aspects)
              '${x['a_name']} ${x['glyph'] ?? ''} ${x['b_name']} — ${x['name']}: ${x['text'] ?? ''}',
          ].join('\n'),
        ),
      if (info != null) ...[_para('Що це', info.$1), _para('В астрології', info.$2)],
      if (b['retro'] == true || retro != null) _para('Що таке ретроград', helpText(a, 'retro') ?? '', color: kMuted),
    ],
  );
}

/// Деталі магнітних бур: шкала, прогноз по 3 години, що робити.
void showKpSheet(BuildContext context, Map<String, dynamic> a) {
  final kp = ((a['kp'] as Map?) ?? {}).cast<String, dynamic>();
  final storm = (a['storm'] as Map?)?.cast<String, dynamic>();
  final days = _maps(kp['days']);
  String hm(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
    return '${d.hour.toString().padLeft(2, '0')}:00';
  }

  showAstroSheet(
    context,
    title: 'Магнітні бурі',
    glyph: '🧲',
    body: [
      _para(
        'Зараз',
        'Kp ${(kp['now'] as num?)?.toStringAsFixed(1) ?? '—'} — ${kp['status'] ?? 'немає даних'}'
            '${kp['source'] == 'phone' ? ' (дані NOAA напряму з телефону)' : ''}.',
      ),
      if (storm != null) ...[
        if ('${storm['expect'] ?? ''}'.isNotEmpty) _para('Чого чекати', '${storm['expect']}', color: kWarn),
        if ('${storm['advice'] ?? ''}'.isNotEmpty) _para('Що робити', '${storm['advice']}', color: kGood),
      ],
      for (final d in days)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${NextRetroCard.date('${d['date']}')} · макс. Kp ${((d['max'] as num?) ?? 0).toStringAsFixed(1)}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              if (_maps(d['slots']).isNotEmpty) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 54,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (final s in _maps(d['slots']))
                        Expanded(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Flexible(
                                child: FractionallySizedBox(
                                  heightFactor: (((s['kp'] as num?) ?? 0) / 9).clamp(0.08, 1.0).toDouble(),
                                  widthFactor: 0.7,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      color: kpColor(((s['kp'] as num?) ?? 0).toDouble()),
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                                ),
                              ),
                              Text(
                                s['ts'] is num ? hm((s['ts'] as num).toInt()) : '',
                                style: const TextStyle(color: kMuted, fontSize: 9),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
              if (d['storm'] is Map && '${(d['storm'] as Map)['advice'] ?? ''}'.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '⚠️ ${(d['storm'] as Map)['label'] ?? ''}: ${(d['storm'] as Map)['advice']}',
                    style: const TextStyle(color: kWarn, height: 1.3),
                  ),
                ),
            ],
          ),
        ),
      _para('Шкала', helpText(a, 'kp') ?? ''),
      const Text(
        'Kp однаковий для всієї Землі, від місця залежить лише, чи видно полярне сяйво.',
        style: TextStyle(color: kMuted, fontSize: 12),
      ),
    ],
  );
}

Color kpColor(double kp) => kp < 4 ? kGood : (kp < 5 ? kWarn : (kp < 7 ? const Color(0xFFFB923C) : kBad));

/// Поради на випадок бурі (зараз чи в прогнозі) — помітна картка над Kp.
/// Що на «Астро» розгорнуто. «Порада дня» і попередження про бурю спершу коротко, щоб головні картки
/// (Kp, Місяць, Сонце) було видно одразу; розгорнули — так і лишається, доки не згорнете.
class AstroFold {
  static final tip = ValueNotifier<bool>(false);
  static final storm = ValueNotifier<bool>(false);
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      tip.value = p.getBool('astro_open_tip') ?? false;
      storm.value = p.getBool('astro_open_storm') ?? false;
    } catch (_) {}
  }

  static Future<void> toggle(ValueNotifier<bool> n) async {
    n.value = !n.value;
    try {
      await (await SharedPreferences.getInstance()).setBool(n == tip ? 'astro_open_tip' : 'astro_open_storm', n.value);
    } catch (_) {}
  }
}

/// Перше речення — для згорнутої поради.
String firstSentence(String t) {
  final m = RegExp(r'^.+?[.!?…](?=\s|$)', dotAll: true).firstMatch(t.trim());
  return (m?.group(0) ?? t).trim();
}

class StormAdviceCard extends StatelessWidget {
  const StormAdviceCard({super.key, required this.a, this.at});
  final Map<String, dynamic> a;

  /// «Зараз» для тестів.
  final DateTime? at;
  @override
  Widget build(BuildContext context) {
    final storm = (a['storm'] as Map?)?.cast<String, dynamic>();
    final kp = ((a['kp'] as Map?) ?? {}).cast<String, dynamic>();
    final n = at ?? DateTime.now();
    final (next, worse) = StormAhead.nearest(kp['days'], at: n);
    if (storm == null && next == null) return const SizedBox.shrink();
    final now = (kp['now'] as num?)?.toDouble();
    final what = storm != null ? '${storm['label'] ?? 'Магнітна буря'}' : next!.what;
    final title =
        '${what[0].toUpperCase()}${what.substring(1)} · ${storm != null ? 'зараз' : next!.when(n)}';
    final c = (storm != null ? '${storm['level']}'.startsWith('G') : next!.isStorm) ? kBad : kWarn;
    final expect = storm != null ? '${storm['expect'] ?? ''}' : next!.expect;
    final advice = storm != null ? '${storm['advice'] ?? ''}' : next!.advice;
    // прогноз: спершу «зараз спокійно», тоді коли й наскільки
    final brief = storm != null
        ? ''
        : [
            if (now != null && now < 4) 'Зараз спокійно (Kp ${now.toStringAsFixed(1)}).',
            if (next!.hours.isNotEmpty) '${next.hours} Kp до ${next.max.toStringAsFixed(1)}.',
            if (worse != null) 'Далі, ${worse.when(n)}, ${worse.what}.',
          ].join(' ');
    final more = expect.isNotEmpty || advice.isNotEmpty;
    return ValueListenableBuilder<bool>(
      valueListenable: AstroFold.storm,
      builder: (context, open, _) => Card(
        color: c.withValues(alpha: 0.12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          // тап — розгорнути чи згорнути; графік Kp і подробиці — кнопкою в розгорнутій
          onTap: more ? () => AstroFold.toggle(AstroFold.storm) : () => showKpSheet(context, a),
          child: AnimatedSize(
            duration: const Duration(milliseconds: 200),
            alignment: Alignment.topCenter,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '⚠️ $title',
                          style: TextStyle(color: c, fontWeight: FontWeight.w700),
                        ),
                      ),
                      if (more) Icon(open ? Icons.expand_less : Icons.expand_more, color: c),
                    ],
                  ),
                  if (open && brief.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(brief, style: const TextStyle(height: 1.3)),
                  ],
                  if (!open && (brief.isNotEmpty || expect.isNotEmpty)) ...[
                    const SizedBox(height: 4),
                    Text(
                      brief.isNotEmpty ? brief : expect,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMuted),
                    ),
                  ],
                  if (open) ...[
                    if (expect.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(expect, style: const TextStyle(height: 1.3)),
                    ],
                    if (advice.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text('💡 $advice', style: const TextStyle(height: 1.3)),
                    ],
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => showKpSheet(context, a),
                        child: const Text('Графік Kp і подробиці ›'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Рядок «для якого місця» + перемикач станція / телефон.
class AstroLocationBar extends StatelessWidget {
  const AstroLocationBar({super.key, required this.label, required this.phone, required this.onMode});
  final String label;
  final bool phone;
  final ValueChanged<String> onMode;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      dense: true,
      leading: Icon(switch (AstroLoc.mode.value) {
        'phone' => Icons.smartphone,
        'manual' => Icons.location_city,
        _ => Icons.router_outlined,
      }, color: kAccent),
      title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: const Text('Схід/захід, аврора, погода й пилок — для цього місця'),
      trailing: const Icon(Icons.swap_horiz),
      onTap: () => showLocationSheet(context, onMode),
    ),
  );
}

/// «Що це і для чого»: усі пояснення + що означає кожна планета.
class AstroHelpPage extends StatelessWidget {
  const AstroHelpPage({super.key, required this.help});
  final List<Map<String, dynamic>> help;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Довідка: що це і для чого')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final h in help)
          Card(
            child: ExpansionTile(
              shape: const Border(),
              title: Text('${h['title']}', style: const TextStyle(fontWeight: FontWeight.w600)),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              children: [Text('${h['text']}', style: const TextStyle(height: 1.4))],
            ),
          ),
        const SectionTitle('Планети'),
        Card(
          child: Column(
            children: [
              for (final e in planetInfo.entries)
                ListTile(
                  dense: true,
                  title: Text(_planetName[e.key] ?? e.key, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text('${e.value.$1}\nАстрологія: ${e.value.$2}'),
                  isThreeLine: true,
                ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Торкніться планети, ретрограду чи картки бурі на сторінці «Астро», щоб побачити деталі саме для неї.',
          style: TextStyle(color: kMuted, fontSize: 12),
        ),
      ],
    ),
  );
}

const _planetName = {
  'sun': '☉ Сонце',
  'moon': '☽ Місяць',
  'mercury': '☿ Меркурій',
  'venus': '♀ Венера',
  'mars': '♂ Марс',
  'jupiter': '♃ Юпітер',
  'saturn': '♄ Сатурн',
  'uranus': '♅ Уран',
  'neptune': '♆ Нептун',
  'pluto': '♇ Плутон',
};

/// Ключ планети за українською назвою (у `retro` станція дає лише назву).
String? planetKey(String name) {
  for (final e in _planetName.entries) {
    if (e.value.endsWith(name)) return e.key;
  }
  return null;
}

/// Рядок про магнітне поле для «Поради дня»: зараз і що далі за прогнозом.
String stormTip(Map<String, dynamic> a, {DateTime? at}) {
  final n = at ?? DateTime.now();
  final s = (a['storm'] as Map?)?.cast<String, dynamic>();
  if (s != null && '${s['advice'] ?? ''}'.isNotEmpty) return '🧲 ${s['label'] ?? 'Магнітна буря'}: ${s['advice']}';
  final kp = ((a['kp'] as Map?) ?? {}).cast<String, dynamic>();
  final now = (kp['now'] as num?)?.toDouble();
  final calm = now != null && now < 4;
  final (next, worse) = StormAhead.nearest(kp['days'], at: n);
  if (next == null) return calm ? '🧲 Магнітне поле спокійне.' : '';
  final w = next.when(n);
  return [
    calm
        ? '🧲 Магнітне поле зараз спокійне, але $w ${next.what}.'
        : '🧲 ${w[0].toUpperCase()}${w.substring(1)} ${next.what}.',
    if (worse != null) 'Далі, ${worse.when(n)}, ${worse.what}.',
    if (next.isStorm && next.advice.isNotEmpty) next.advice,
  ].join(' ');
}

/// Звідки Kp: «NOAA SWPC» / «GFZ Потсдам» / «NOAA (з телефону)».
String kpSourceLabel(Map<String, dynamic> a) {
  final kp = ((a['kp'] as Map?) ?? {}).cast<String, dynamic>();
  if (kp['source'] == 'phone') return 'NOAA SWPC (напряму з телефону)';
  if (kp['source'] == 'phone_gfz') return 'GFZ Потсдам (напряму з телефону)';
  final s = ((((a['sources'] as Map?) ?? {})['kp'] as Map?) ?? {}).cast<String, dynamic>();
  final u = '${s['used'] ?? ''}';
  if (u.isEmpty) return 'станція';
  return '${SourcesCard.kpName(u)}${s['selected'] != null && s['selected'] != u ? ' (обране джерело не відповіло)' : ''}';
}

/// Kp: минула доба (суцільні) + прогноз по 3 год (прозорі), лінія «зараз» і межа бурі Kp 5.
class KpTimeline extends StatelessWidget {
  const KpTimeline({super.key, required this.kp, this.height = 96});
  final Map<String, dynamic> kp;
  final double height;

  static List<(DateTime, double, bool)> series(Map<String, dynamic> kp, {DateTime? now}) {
    final n = now ?? DateTime.now();
    final out = <(DateTime, double, bool)>[];
    for (final e in (kp['hist'] as List?) ?? []) {
      if (e is List && e.length >= 2 && e[0] is num && e[1] is num) {
        out.add((DateTime.fromMillisecondsSinceEpoch(((e[0] as num) * 1000).round()), (e[1] as num).toDouble(), false));
      }
    }
    final past = out.length > 8 ? out.sublist(out.length - 8) : out;
    final last = past.isEmpty ? n.subtract(const Duration(hours: 3)) : past.last.$1;
    final fut = <(DateTime, double, bool)>[];
    for (final d in _maps(kp['days'])) {
      for (final s in _maps(d['slots'])) {
        if (s['ts'] is! num || s['kp'] is! num) continue;
        final t = DateTime.fromMillisecondsSinceEpoch(((s['ts'] as num) * 1000).round());
        if (t.isAfter(last)) fut.add((t, (s['kp'] as num).toDouble(), true));
      }
    }
    fut.sort((a, b) => a.$1.compareTo(b.$1));
    return [...past, ...fut.take(16)];
  }

  @override
  Widget build(BuildContext context) {
    final s = series(kp);
    if (s.isEmpty) return const SizedBox.shrink();
    String hh(DateTime t) => t.hour.toString().padLeft(2, '0');
    final firstFut = s.indexWhere((e) => e.$3);
    final np = nowPos([for (final e in s) e.$1], DateTime.now());
    return SizedBox(
      height: height,
      child: LayoutBuilder(
        builder: (_, c) {
          final bw = c.maxWidth / s.length;
          return Stack(
            children: [
              // межа бурі
              Positioned(
                left: 0,
                right: 0,
                bottom: 14 + (height - 14) * 5 / 9,
                child: Container(height: 1, color: kBad.withValues(alpha: 0.45)),
              ),
              if (np != null)
                Positioned(
                  left: (bw * np - 1).clamp(0, c.maxWidth - 2),
                  top: 0,
                  bottom: 14,
                  child: Container(width: 2, color: Colors.white),
                ),
              if (np != null)
                Positioned(
                  left: (bw * np + 4).clamp(0, c.maxWidth - 40),
                  top: 0,
                  child: const Text('зараз', style: TextStyle(color: Colors.white, fontSize: 9)),
                ),
              if (firstFut > 0 && (np == null || (firstFut - np).abs() > 1.5))
                Positioned(
                  left: bw * firstFut + 3,
                  top: 12,
                  child: const Text('прогноз →', style: TextStyle(color: kMuted, fontSize: 9)),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (final (i, (t, k, fut)) in s.indexed)
                    SizedBox(
                      width: bw,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Container(
                            height: (height - 14) * (k / 9).clamp(0.05, 1.0),
                            margin: EdgeInsets.symmetric(horizontal: bw * 0.15),
                            decoration: BoxDecoration(
                              color: kpColor(k).withValues(alpha: fut ? 0.45 : 1),
                              border: fut ? Border.all(color: kpColor(k)) : null,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          SizedBox(
                            height: 14,
                            child: i % 2 == 0 ? Text(hh(t), style: const TextStyle(color: kMuted, fontSize: 9)) : null,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}
