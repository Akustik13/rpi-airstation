import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
import '../services/astro_loc.dart';
import '../services/kp_phone.dart';
import '../services/widget_charts.dart' show moonImage;
import 'astro_more.dart';
import 'common.dart';

/// Астро: місяць, сонце, магнітні бурі (Kp), аврора, ретроградні планети, порада дня.
/// Дані — op `astro` станції (docs/PROTOCOL.md §2).
class AstroTab extends StatefulWidget {
  const AstroTab({super.key, required this.station});
  final Station station;
  @override
  State<AstroTab> createState() => _AstroTabState();
}

class _AstroTabState extends State<AstroTab> {
  Map<String, dynamic>? _a;
  String? _err;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    widget.station.addListener(_onStation);
    AstroFold.load();
    _load();
  }

  @override
  void dispose() {
    widget.station.removeListener(_onStation);
    super.dispose();
  }

  /// Відкрили з віджета до підключення — завантажити, щойно станція на зв'язку.
  void _onStation() {
    final st = widget.station;
    if (_a == null && !_busy && st.connected && !st.offline) _load();
  }

  bool _askedPhone = false;

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final args = await AstroLoc.args();
      _askedPhone = args != null;
      var a = await widget.station.request('astro', args, const Duration(seconds: 25));
      if ('${a['error'] ?? ''}' == 'bad_latlon' && args != null) {
        a = await widget.station.request('astro', null, const Duration(seconds: 25));
      }
      // станція без Kp (немає інтернету / стара) — беремо NOAA напряму з телефону
      final kp = (a['kp'] as Map?) ?? {};
      if (kp['now'] == null && ((kp['hist'] as List?) ?? []).isEmpty) {
        final ph = await KpPhone.fetch();
        if (ph != null) a = {...a, 'kp': ph};
      }
      _a = a;
    } catch (e) {
      _err = '$e'.contains('unknown_op') ? 'Оновіть станцію до v6.43+, щоб бачити астродані' : '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    if (a == null) {
      return Center(
        child: _busy
            ? const CircularProgressIndicator()
            : Padding(
                padding: const EdgeInsets.all(24),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(_err ?? '', textAlign: TextAlign.center, style: const TextStyle(color: kMuted)),
                  const SizedBox(height: 12),
                  OutlinedButton(onPressed: _load, child: const Text('Спробувати ще')),
                ]),
              ),
      );
    }
    final moon = ((a['moon'] as Map?) ?? {}).cast<String, dynamic>();
    final sun = ((a['sun'] as Map?) ?? {}).cast<String, dynamic>();
    final kp = ((a['kp'] as Map?) ?? {}).cast<String, dynamic>();
    final aur = ((a['aurora'] as Map?) ?? {}).cast<String, dynamic>();
    final retro = ((a['retro'] as List?) ?? []).cast<Map>();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        ValueListenableBuilder<String>(
          valueListenable: AstroLoc.mode,
          builder: (_, m, _) => AstroLocationBar(
            label: AstroLoc.label(a, askedPhone: _askedPhone),
            phone: m == 'phone',
            onMode: (v) async {
              await AstroLoc.setMode(v);
              _load();
            },
          ),
        ),
        const SizedBox(height: 8),
        if ((a['tip'] ?? '').toString().isNotEmpty || stormTip(a).isNotEmpty)
          _TipCard(
              text: [if ('${a['tip'] ?? ''}'.isNotEmpty) '${a['tip']}', if (stormTip(a).isNotEmpty) stormTip(a)].join('\n\n'),
              forecast: '${a['forecast'] ?? ''}',
              disclaimer: '${a['disclaimer'] ?? ''}'),
        const SectionTitle('Магнітні бурі (Kp)'),
        StormAdviceCard(a: a),
        GestureDetector(
          onTap: () => showKpSheet(context, a),
          child: _KpCard(kp: kp, aurora: aur, source: kpSourceLabel(a)),
        ),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _MoonCard(moon: moon)),
          const SizedBox(width: 10),
          Expanded(child: _SunCard(sun: sun)),
        ]),
        const SectionTitle('Ретроградні планети'),
        if (retro.isEmpty)
          const Card(
            child: ListTile(
              leading: Icon(Icons.check_circle_outline, color: kGood),
              title: Text('Зараз жодна планета не ретроградна'),
            ),
          ),
        for (final r in retro) ...[
          GestureDetector(
            onTap: () => showPlanetSheet(context, a, planetKey('${r['planet']}') ?? ''),
            child: _RetroCard(r: r.cast<String, dynamic>()),
          ),
          const SizedBox(height: 10),
        ],
        ...astroExtras(context, widget.station, a),
        const SizedBox(height: 8),
        Card(
          child: ListTile(
            leading: const Icon(Icons.help_outline, color: kAccent),
            title: const Text('Довідка: що це і для чого'),
            subtitle: const Text('Kp і бурі, ретрогради, сузір\'я і знаки, асцендент, аспекти, планети'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => AstroHelpPage(help: astroHelp(a)))),
          ),
        ),
      ]),
    );
  }
}

const _violet = Color(0xFFA78BFA);

/// «Порада дня»: спершу одне речення (щоб головні картки було видно одразу), тап — уся порада.
class _TipCard extends StatelessWidget {
  const _TipCard({required this.text, required this.forecast, required this.disclaimer});
  final String text, forecast, disclaimer;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
        valueListenable: AstroFold.tip,
        builder: (context, open, _) => Material(
          type: MaterialType.transparency,
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: const LinearGradient(colors: [Color(0xFF2E1F5E), kCard], begin: Alignment.topLeft, end: Alignment.bottomRight),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: () => AstroFold.toggle(AstroFold.tip),
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                alignment: Alignment.topCenter,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      const Icon(Icons.auto_awesome, color: _violet, size: 20),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text('Порада дня', style: TextStyle(color: _violet, fontWeight: FontWeight.w700, fontSize: 16)),
                      ),
                      Icon(open ? Icons.expand_less : Icons.expand_more, color: _violet),
                    ]),
                    const SizedBox(height: 6),
                    if (!open)
                      Text(firstSentence(text), maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, height: 1.35))
                    else ...[
                      Text(text, style: const TextStyle(fontSize: 15, height: 1.35)),
                      if (forecast.isNotEmpty && forecast != text) ...[
                        const SizedBox(height: 8),
                        Text(forecast, style: const TextStyle(color: kMuted, height: 1.35)),
                      ],
                      if (disclaimer.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(disclaimer, style: const TextStyle(color: kMuted, fontSize: 11, fontStyle: FontStyle.italic)),
                      ],
                    ],
                  ]),
                ),
              ),
            ),
          ),
        ),
      );
}

class _MoonCard extends StatelessWidget {
  const _MoonCard({required this.moon});
  final Map<String, dynamic> moon;
  @override
  Widget build(BuildContext context) {
    final phase = (moon['phase'] as num?)?.toDouble() ?? 0;
    final waxing = moon['waxing'] is bool ? moon['waxing'] as bool : phase < 0.5;
    final full = phase > 0.47 && phase < 0.53, nw = phase < 0.03 || phase > 0.97;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(children: [
          SizedBox(width: 92, height: 92, child: Image.memory(_moonPng(phase), gaplessPlayback: true)),
          const SizedBox(height: 8),
          Text('${moon['name'] ?? 'Місяць'}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: (waxing ? kGood : kWarn).withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              full ? 'повня' : nw ? 'молодик' : (waxing ? 'росте ↑' : 'спадає ↓'),
              style: TextStyle(color: waxing ? kGood : kWarn, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 4),
          Text('${moon['illum'] ?? '—'}% · ${(moon['age_d'] as num?)?.toStringAsFixed(1) ?? '—'} дн.',
              style: const TextStyle(color: kMuted, fontSize: 12)),
        ]),
      ),
    );
  }
}

/// Картинка Місяця з кратерами (кеш за фазою з кроком 1/200).
final _moonCache = <int, Uint8List>{};
Uint8List _moonPng(double phase) => _moonCache.putIfAbsent((phase * 200).round(), () => moonImage(phase, size: 220));

class _SunCard extends StatelessWidget {
  const _SunCard({required this.sun});
  final Map<String, dynamic> sun;
  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(children: [
            const Icon(Icons.wb_twilight, size: 40, color: Color(0xFFFBBF24)),
            const SizedBox(height: 12),
            _row(Icons.north_east, 'Схід', '${sun['rise'] ?? '—'}'),
            const SizedBox(height: 6),
            _row(Icons.south_east, 'Захід', '${sun['set'] ?? '—'}'),
          ]),
        ),
      );

  Widget _row(IconData i, String l, String v) => Row(children: [
        Icon(i, size: 16, color: kMuted),
        const SizedBox(width: 6),
        Expanded(child: Text(l, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted))),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(v, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
          ),
        ),
      ]);
}

Color _kpColor(double kp) => kp < 4 ? kGood : (kp < 5 ? kWarn : (kp < 7 ? const Color(0xFFFB923C) : kBad));

class _KpCard extends StatelessWidget {
  const _KpCard({required this.kp, required this.aurora, this.source = ''});
  final Map<String, dynamic> kp, aurora;
  final String source;
  @override
  Widget build(BuildContext context) {
    final now = (kp['now'] as num?)?.toDouble();
    final hist = ((kp['hist'] as List?) ?? []).map((e) => ((e as List)[1] as num).toDouble()).toList();
    final days = ((kp['days'] as List?) ?? []).cast<Map>();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(now == null ? '—' : now.toStringAsFixed(1),
                style: TextStyle(fontSize: 34, fontWeight: FontWeight.w700, color: now == null ? kMuted : _kpColor(now))),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Kp зараз · ${kp['status'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.w600)),
                if (kp['storm'] != null) Text('Буря ${kp['storm']}', style: const TextStyle(color: kBad)),
              ]),
            ),
          ]),
          if (hist.isNotEmpty || KpTimeline.series(kp).isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text('Остання доба і прогноз по 3 год', style: TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            KpTimeline(kp: kp),
          ],
          if (days.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text('Прогноз на 3 дні (макс. Kp)', style: TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            Row(children: [
              for (final d in days)
                Expanded(
                  child: Column(children: [
                    Text(_dm('${d['date']}'), style: const TextStyle(color: kMuted, fontSize: 12)),
                    Text(((d['max'] as num?) ?? 0).toStringAsFixed(1),
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: _kpColor(((d['max'] as num?) ?? 0).toDouble()))),
                  ]),
                ),
            ]),
          ],
          if ((aurora['text'] ?? '').toString().isNotEmpty) ...[
            const Divider(height: 24),
            Row(children: [
              Icon(Icons.auto_awesome_motion, color: aurora['possible'] == true ? kGood : kMuted, size: 18),
              const SizedBox(width: 8),
              Expanded(child: Text('${aurora['text']}', style: const TextStyle(color: kMuted))),
            ]),
          ],
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: Text(source.isEmpty ? '' : 'Джерело: $source',
                  style: const TextStyle(color: kMuted, fontSize: 11)),
            ),
            const Text('деталі ›', style: TextStyle(color: kAccent, fontSize: 12)),
          ]),
        ]),
      ),
    );
  }

  static String _dm(String iso) {
    final p = iso.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}' : iso;
  }
}

class _RetroCard extends StatelessWidget {
  const _RetroCard({required this.r});
  final Map<String, dynamic> r;
  @override
  Widget build(BuildContext context) {
    final prog = ((r['progress'] as num?) ?? 0).toDouble().clamp(0.0, 1.0);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            CircleAvatar(
              backgroundColor: _violet.withValues(alpha: 0.18),
              child: Text('${r['glyph'] ?? '℞'}', style: const TextStyle(fontSize: 20, color: _violet)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${r['planet']} ℞', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
                Text('${r['from'] ?? ''} – ${r['to'] ?? ''} · ${r['phase'] ?? ''}',
                    style: const TextStyle(color: kMuted, fontSize: 12)),
              ]),
            ),
            if (r['days_left'] != null)
              Column(children: [
                Text('${r['days_left']}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: _violet)),
                const Text('днів', style: TextStyle(color: kMuted, fontSize: 11)),
              ]),
          ]),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(value: prog, minHeight: 6, color: _violet, backgroundColor: const Color(0x22FFFFFF)),
          ),
          if ((r['area'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('${r['area']}', style: const TextStyle(color: kMuted)),
          ],
          if ((r['advice'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: 6),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.lightbulb_outline, size: 16, color: kWarn),
              const SizedBox(width: 6),
              Expanded(child: Text('${r['advice']}', style: const TextStyle(height: 1.3))),
            ]),
          ],
        ]),
      ),
    );
  }
}
