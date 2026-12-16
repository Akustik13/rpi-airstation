import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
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

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      _a = await widget.station.request('astro');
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
        if ((a['tip'] ?? '').toString().isNotEmpty) _TipCard(text: '${a['tip']}', forecast: '${a['forecast'] ?? ''}', disclaimer: '${a['disclaimer'] ?? ''}'),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _MoonCard(moon: moon)),
          const SizedBox(width: 10),
          Expanded(child: _SunCard(sun: sun)),
        ]),
        const SectionTitle('Магнітні бурі (Kp)'),
        _KpCard(kp: kp, aurora: aur),
        const SectionTitle('Ретроградні планети'),
        if (retro.isEmpty)
          const Card(
            child: ListTile(
              leading: Icon(Icons.check_circle_outline, color: kGood),
              title: Text('Зараз жодна планета не ретроградна'),
            ),
          ),
        for (final r in retro) ...[_RetroCard(r: r.cast<String, dynamic>()), const SizedBox(height: 10)],
        ...astroExtras(context, widget.station, a),
      ]),
    );
  }
}

const _violet = Color(0xFFA78BFA);

class _TipCard extends StatelessWidget {
  const _TipCard({required this.text, required this.forecast, required this.disclaimer});
  final String text, forecast, disclaimer;
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: const LinearGradient(colors: [Color(0xFF2E1F5E), kCard], begin: Alignment.topLeft, end: Alignment.bottomRight),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Row(children: [
            Icon(Icons.auto_awesome, color: _violet),
            SizedBox(width: 8),
            Text('Порада дня', style: TextStyle(color: _violet, fontWeight: FontWeight.w700, fontSize: 16)),
          ]),
          const SizedBox(height: 8),
          Text(text, style: const TextStyle(fontSize: 15, height: 1.35)),
          if (forecast.isNotEmpty && forecast != text) ...[
            const SizedBox(height: 8),
            Text(forecast, style: const TextStyle(color: kMuted, height: 1.35)),
          ],
          if (disclaimer.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(disclaimer, style: const TextStyle(color: kMuted, fontSize: 11, fontStyle: FontStyle.italic)),
          ],
        ]),
      );
}

class _MoonCard extends StatelessWidget {
  const _MoonCard({required this.moon});
  final Map<String, dynamic> moon;
  @override
  Widget build(BuildContext context) {
    final phase = (moon['phase'] as num?)?.toDouble() ?? 0;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(children: [
          SizedBox(width: 72, height: 72, child: CustomPaint(painter: _MoonPainter(phase))),
          const SizedBox(height: 10),
          Text('${moon['name'] ?? 'Місяць'}', textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
          Text('${moon['illum'] ?? '—'}% · ${(moon['age_d'] as num?)?.toStringAsFixed(1) ?? '—'} дн.',
              style: const TextStyle(color: kMuted, fontSize: 12)),
        ]),
      ),
    );
  }
}

/// Місяць: освітлена частина за фазою 0..1 (0 — молодик, 0.5 — повня).
class _MoonPainter extends CustomPainter {
  _MoonPainter(this.phase);
  final double phase;
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2, c = Offset(r, r);
    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF1F2937));
    final lit = Paint()..color = const Color(0xFFE5E7EB);
    final dark = Paint()..color = const Color(0xFF1F2937);
    final waxing = phase < 0.5;
    final k = cos(2 * pi * phase); // 1 — молодик, 0 — чверть, -1 — повня
    final rect = Rect.fromCircle(center: c, radius: r);
    // освітлена половина: справа, коли зростає; зліва, коли спадає
    canvas.drawArc(rect, waxing ? -pi / 2 : pi / 2, pi, true, lit);
    final ell = Rect.fromCenter(center: c, width: 2 * r * k.abs(), height: 2 * r);
    canvas.drawOval(ell, k > 0 ? dark : lit);
    canvas.drawCircle(c, r, Paint()
      ..color = const Color(0x33FFFFFF)
      ..style = PaintingStyle.stroke);
  }

  @override
  bool shouldRepaint(_MoonPainter o) => o.phase != phase;
}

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
  const _KpCard({required this.kp, required this.aurora});
  final Map<String, dynamic> kp, aurora;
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
          if (hist.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text('Остання доба', style: TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 6),
            SizedBox(height: 60, child: _Bars(hist)),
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
        ]),
      ),
    );
  }

  static String _dm(String iso) {
    final p = iso.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}' : iso;
  }
}

class _Bars extends StatelessWidget {
  const _Bars(this.v);
  final List<double> v;
  @override
  Widget build(BuildContext context) => Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (final x in v)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: FractionallySizedBox(
                heightFactor: (x / 9).clamp(0.06, 1.0),
                child: DecoratedBox(
                  decoration: BoxDecoration(color: _kpColor(x), borderRadius: BorderRadius.circular(3)),
                ),
              ),
            ),
          ),
      ]);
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
