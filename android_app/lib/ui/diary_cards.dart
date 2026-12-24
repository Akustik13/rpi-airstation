import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../services/diary.dart';
import 'common.dart';

/// Картки вкладки «Самопочуття»: прогноз «Сьогодні» і «Ваша чутливість».
/// Мало суцільного тексту: рівень — кольором і плашкою, симптоми — чипами, порада — окремим рядком.

const _levelColor = [kGood, kCyan, kWarn, kBad];
const _levelWord = ['', 'можливо', 'імовірно', 'дуже імовірно'];
const _dayWord = ['Спокійний день', 'Невеликий ризик', 'Помірний ризик', 'Високий ризик'];

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// (назва, емодзі) симптому чи шкали.
(String, String) _sym(String k) {
  for (final s in diarySymptoms) {
    if (s.$1 == k) return (s.$2, s.$3);
  }
  final sc = diaryScale(k);
  return (sc.$1, sc.$2);
}

Widget _pill(String text, Color c, {double size = 12}) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(20)),
      child: Text(text, style: TextStyle(color: c, fontSize: size, fontWeight: FontWeight.w600)),
    );

Widget _symChip(String k) {
  final (name, emoji) = _sym(k);
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    decoration: BoxDecoration(
      color: Colors.white.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text('$emoji $name', style: const TextStyle(fontSize: 12.5)),
  );
}

Widget _caption(String t) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(t.toUpperCase(),
          style: const TextStyle(color: kMuted, fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.8)),
    );

/// «Сьогодні»: загальний рівень дня, на що прислухатися, ризики плитками, і що з відстежуваного може порушитися.
class DiaryTodayCard extends StatefulWidget {
  const DiaryTodayCard(this.d, {super.key});
  final DiaryToday d;
  @override
  State<DiaryTodayCard> createState() => _DiaryTodayCardState();
}

class _DiaryTodayCardState extends State<DiaryTodayCard> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    final top = d.top.clamp(0, 3);
    final risks = _all ? d.risks : d.risks.take(3).toList();
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(child: Text('Сьогодні', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            _pill(_dayWord[top], _levelColor[top]),
          ]),
          if (d.body.isNotEmpty) ...[
            const SizedBox(height: 12),
            _caption('Браслет: як ви відпочили'),
            Row(children: [
              for (final b in d.body)
                Expanded(
                  child: Container(
                    margin: const EdgeInsets.only(right: 6),
                    padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .5),
                      borderRadius: BorderRadius.circular(10),
                      border: Border(top: BorderSide(color: _bodyZone(b.zone), width: 3)),
                    ),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text('${b.emoji} ${b.label}', maxLines: 2, style: const TextStyle(fontSize: 11, color: kMuted)),
                      Text(b.text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                      Text(b.note.isNotEmpty && b.note != 'як зазвичай' ? b.note : b.norm,
                          maxLines: 2, style: TextStyle(fontSize: 11, color: b.zone == 'good' ? kMuted : _bodyZone(b.zone))),
                    ]),
                  ),
                ),
            ]),
          ],
          if (d.risks.isEmpty) ...[
            const SizedBox(height: 10),
            Row(children: [
              const Icon(Icons.check_circle_outline, color: kGood, size: 20),
              const SizedBox(width: 8),
              const Expanded(
                  child: Text('Погода, тиск і повітря спокійні — нічого особливого.', style: TextStyle(fontSize: 14))),
            ]),
          ],
          if (d.watch.isNotEmpty) ...[
            const SizedBox(height: 12),
            _caption('Прислухайтеся'),
            Wrap(spacing: 6, runSpacing: 6, children: [for (final k in d.watch) _symChip(k)]),
          ],
          if (risks.isNotEmpty) ...[
            const SizedBox(height: 14),
            _caption('Що може вплинути'),
            for (final r in risks) _RiskTile(r),
          ],
          if (d.risks.length > 3)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => setState(() => _all = !_all),
                child: Text(_all ? 'Згорнути' : 'Ще ${d.risks.length - 3}'),
              ),
            ),
          if (d.focus.isNotEmpty) ...[
            const SizedBox(height: 10),
            _caption('Що ви відстежуєте'),
            for (final (name, causes, _) in d.focus)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Icon(causes.isEmpty ? Icons.check_circle_outline : Icons.error_outline,
                      size: 18, color: causes.isEmpty ? kGood : kWarn),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text.rich(TextSpan(children: [
                      TextSpan(text: name, style: const TextStyle(fontWeight: FontWeight.w600)),
                      TextSpan(
                          text: causes.isEmpty ? ' — спокійно' : ' — ${causes.join(', ')}',
                          style: const TextStyle(color: kMuted)),
                    ])),
                  ),
                ]),
              ),
          ],
        ]),
      ),
    );
  }
}

class _RiskTile extends StatelessWidget {
  const _RiskTile(this.r);
  final DiaryRisk r;

  @override
  Widget build(BuildContext context) {
    final lvl = r.level.clamp(1, 3);
    final c = _levelColor[lvl];
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: c.withValues(alpha: 0.15), shape: BoxShape.circle),
            child: Text(r.emoji, style: const TextStyle(fontSize: 20)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_cap(r.what), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.25)),
              const SizedBox(height: 4),
              Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                _pill(_levelWord[lvl], c, size: 11),
                if (r.personal)
                  _pill(r.sens != null ? 'ваша чутливість ${r.sens} %' : 'стосується вас', kAccent, size: 11),
              ]),
            ]),
          ),
        ]),
        if (r.gauge != null) ...[
          const SizedBox(height: 12),
          DiaryZoneGauge(r.gauge!),
        ],
        if (r.symptoms.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [for (final k in r.symptoms.take(4)) _symChip(k)]),
        ],
        if (r.tip.isNotEmpty) ...[
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Icon(Icons.lightbulb_outline, size: 16, color: kAccent),
            const SizedBox(width: 6),
            Expanded(child: Text(_cap(r.tip), style: const TextStyle(fontSize: 13, color: Color(0xFFCBD5E1)))),
          ]),
        ],
      ]),
    );
  }
}

/// «Ваша чутливість»: для з'ясованих умов — відсоток і смужка, для решти — плитки з прогресом збору даних.
class DiarySensCard extends StatelessWidget {
  const DiarySensCard(this.sv, {super.key});
  final List<DiarySens> sv;

  static const _verdict = {'yes': 'впливає', 'maybe': 'ще не ясно', 'no': 'не впливає'};
  static const _vColor = {'yes': kBad, 'maybe': kWarn, 'no': kGood};

  @override
  Widget build(BuildContext context) {
    final known = sv.where((x) => x.verdict != 'unknown').toList();
    final unk = sv.where((x) => x.verdict == 'unknown').toList()..sort((a, b) => b.nIn.compareTo(a.nIn));
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _caption('Розширений звіт'),
          const Text('Ваша чутливість', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          const Text('Наскільки частіше вам погано під час кожної умови, ніж зазвичай',
              style: TextStyle(color: kMuted, fontSize: 12.5)),
          const SizedBox(height: 12),
          if (known.isEmpty)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: kAccent.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12)),
              child: const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.hourglass_bottom, size: 18, color: kAccent),
                SizedBox(width: 8),
                Expanded(
                    child: Text(
                        'Висновків ще немає. Щойно назбирається по 6 записів під час умови, тут з\'явиться відсоток.',
                        style: TextStyle(fontSize: 13))),
              ]),
            ),
          for (final x in known) _knownRow(x),
          if (unk.isNotEmpty) ...[
            const SizedBox(height: 12),
            _caption('Ще з\'ясовуємо'),
            LayoutBuilder(builder: (_, c) {
              final w = (c.maxWidth - 8) / 2;
              return Wrap(spacing: 8, runSpacing: 8, children: [
                for (final x in unk) SizedBox(width: w, child: _unknownTile(x)),
              ]);
            }),
          ],
          const SizedBox(height: 12),
          const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.info_outline, size: 15, color: kMuted),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                  'Що не впливає — прибрано з прогнозу й питань. Про невияснене щоденник ще питатиме.',
                  style: TextStyle(color: kMuted, fontSize: 12)),
            ),
          ]),
        ]),
      ),
    );
  }

  Widget _knownRow(DiarySens x) {
    final c = _vColor[x.verdict] ?? kMuted;
    final pct = x.sens ?? 0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(x.emoji, style: const TextStyle(fontSize: 20)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(x.name, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              _pill(_verdict[x.verdict] ?? '', c, size: 11),
            ]),
          ),
          Text('$pct %', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: c)),
        ]),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
            value: (pct / 100).clamp(0.015, 1.0),
            minHeight: 10,
            color: c,
            backgroundColor: Colors.white.withValues(alpha: 0.07),
          ),
        ),
        if (x.pIn != null && x.pOut != null) ...[
          const SizedBox(height: 4),
          Text('Погано в ${x.pIn} % таких днів · зазвичай ${x.pOut} %',
              style: const TextStyle(color: kMuted, fontSize: 12)),
        ],
      ]),
    );
  }

  Widget _unknownTile(DiarySens x) {
    final p = x.need == 0 ? 0.0 : (x.nIn / x.need).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(x.emoji, style: const TextStyle(fontSize: 16)),
          const SizedBox(width: 6),
          Expanded(
            child: Text(x.name,
                maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5, height: 1.2)),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: p,
                minHeight: 5,
                color: kAccent,
                backgroundColor: Colors.white.withValues(alpha: 0.08),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text('${x.nIn}/${x.need}', style: const TextStyle(color: kMuted, fontSize: 11)),
        ]),
      ]),
    );
  }
}

/// Колір оцінки 1–5 (1 — погано, 5 — добре).
Color diaryRateColor(int? v) => switch (v) {
      1 => kBad,
      2 => const Color(0xFFFB923C),
      3 => kWarn,
      4 => const Color(0xFFA3E635),
      5 => kGood,
      _ => kMuted,
    };

/// Оцінка повзунком: тягнете — мордочка й слово міняються на ходу, колір доріжки — від червоного до зеленого.
/// Поки не відмічено — сіра мордочка «торкніться»; тап по мордочці знімає оцінку.
class DiaryRateSlider extends StatelessWidget {
  const DiaryRateSlider({super.key, required this.title, required this.value, required this.onChanged, this.words = diaryWords});
  final String title;
  final int? value;
  final ValueChanged<int?> onChanged;
  final List<String> words;

  @override
  Widget build(BuildContext context) {
    final v = value;
    final c = diaryRateColor(v);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(children: [
        GestureDetector(
          onTap: v == null ? () => onChanged(3) : () => onChanged(null),
          child: SizedBox(
            width: 48,
            height: 48,
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                transitionBuilder: (w, a) => ScaleTransition(scale: Tween(begin: 0.6, end: 1.0).animate(a), child: w),
                child: v == null
                    ? const Opacity(
                        key: ValueKey(0), opacity: 0.35, child: Text('😐', style: TextStyle(fontSize: 30)))
                    : Text(diaryFaces[v], key: ValueKey(v), style: const TextStyle(fontSize: 36)),
              ),
            ),
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                  child: Text(title,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 13))),
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 180),
                style: TextStyle(color: c, fontSize: 14, fontWeight: FontWeight.w700),
                child: Text(v == null ? 'потягніть' : words[v]),
              ),
            ]),
            SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 6,
                activeTrackColor: v == null ? Colors.white24 : c,
                inactiveTrackColor: Colors.white.withValues(alpha: 0.08),
                thumbColor: v == null ? Colors.white38 : c,
                overlayColor: c.withValues(alpha: 0.15),
                activeTickMarkColor: Colors.black26,
                inactiveTickMarkColor: Colors.white24,
                showValueIndicator: ShowValueIndicator.never,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              child: Slider(
                min: 1,
                max: 5,
                divisions: 4,
                value: (v ?? 3).toDouble(),
                onChanged: (x) {
                  final n = x.round();
                  if (n != v) {
                    HapticFeedback.selectionClick();
                    onChanged(n);
                  }
                },
              ),
            ),
          ]),
        ),
      ]),
    );
  }
}

const _zoneColor = {'good': kGood, 'warn': kWarn, 'bad': kBad};

/// Шкала норми: кольорові зони (норма / помірно / погано), маркер «зараз» зі значенням,
/// під шкалою — межі норми і наскільки показник поза нею.
class DiaryZoneGauge extends StatelessWidget {
  const DiaryZoneGauge(this.g, {super.key});
  final DiaryGauge g;

  @override
  Widget build(BuildContext context) {
    final c = _zoneColor[g.zone] ?? kMuted;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Text(g.label, style: const TextStyle(color: kMuted, fontSize: 12.5))),
        Text(g.text, style: TextStyle(color: c, fontSize: 15, fontWeight: FontWeight.w700)),
      ]),
      const SizedBox(height: 6),
      SizedBox(height: 36, width: double.infinity, child: CustomPaint(painter: _ZonePainter(g))),
      const SizedBox(height: 4),
      Row(children: [
        Icon(g.zone == 'good' ? Icons.check_circle_outline : Icons.trending_flat, size: 14, color: c),
        const SizedBox(width: 4),
        Expanded(
          child: Text.rich(TextSpan(children: [
            TextSpan(text: g.dev, style: TextStyle(color: c, fontWeight: FontWeight.w600)),
            TextSpan(text: ' · ${g.normText}', style: const TextStyle(color: kMuted)),
          ]), style: const TextStyle(fontSize: 12)),
        ),
      ]),
    ]);
  }
}

class _ZonePainter extends CustomPainter {
  _ZonePainter(this.g);
  final DiaryGauge g;

  @override
  void paint(Canvas canvas, Size size) {
    const barH = 10.0, top = 6.0;
    final span = (g.max - g.min).abs() < 1e-9 ? 1.0 : g.max - g.min;
    double x(double v) => ((v - g.min) / span).clamp(0.0, 1.0) * size.width;
    final bar = RRect.fromRectAndRadius(Rect.fromLTWH(0, top, size.width, barH), const Radius.circular(5));
    canvas.save();
    canvas.clipRRect(bar);
    for (final (a, b, z) in g.zones) {
      final col = (_zoneColor[z] ?? kMuted).withValues(alpha: z == g.zone ? 0.75 : 0.32);
      canvas.drawRect(Rect.fromLTRB(x(a), top, x(b), top + barH), Paint()..color = col);
    }
    // межі зон тонкими лініями
    for (final (a, _, _) in g.zones.skip(1)) {
      canvas.drawLine(Offset(x(a), top), Offset(x(a), top + barH), Paint()
        ..color = const Color(0xFF0B1220)
        ..strokeWidth = 1.5);
    }
    canvas.restore();
    // підписи зон під шкалою (якщо вміщаються)
    const names = {'good': 'норма', 'warn': 'помірно', 'bad': 'погано'};
    for (final (a, b, z) in g.zones) {
      final tp = TextPainter(
        text: TextSpan(
            text: names[z] ?? '',
            style: TextStyle(color: (_zoneColor[z] ?? kMuted).withValues(alpha: 0.9), fontSize: 10)),
        textDirection: TextDirection.ltr,
      )..layout();
      final w = x(b) - x(a);
      if (tp.width + 4 <= w) tp.paint(canvas, Offset(x(a) + (w - tp.width) / 2, top + barH + 6));
    }
    // маркер «зараз»: біла риска з тінню
    final mx = x(g.value);
    final shadow = Paint()
      ..color = Colors.black54
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(mx, 1), Offset(mx, top + barH + 5), shadow);
    canvas.drawLine(Offset(mx, 1), Offset(mx, top + barH + 5), Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_ZonePainter old) => old.g.j != g.j;
}

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
const _monthsUk = [
  'Січень', 'Лютий', 'Березень', 'Квітень', 'Травень', 'Червень',
  'Липень', 'Серпень', 'Вересень', 'Жовтень', 'Листопад', 'Грудень',
];
const _monthsGen = [
  'січня', 'лютого', 'березня', 'квітня', 'травня', 'червня',
  'липня', 'серпня', 'вересня', 'жовтня', 'листопада', 'грудня',
];
const _kPeriod = Color(0xFFF472B6);

/// Календар місячних (лише для жінок): торкніться днів місячних — щоденник порахує цикл,
/// покаже прогноз наступних і дні овуляції, а фазу циклу додасть до пошуку закономірностей.
class DiaryCycleCard extends StatefulWidget {
  const DiaryCycleCard({super.key, required this.profile, required this.onSave});
  final DiaryProfile profile;
  final Future<void> Function(List<String> days) onSave;
  @override
  State<DiaryCycleCard> createState() => _DiaryCycleCardState();
}

class _DiaryCycleCardState extends State<DiaryCycleCard> {
  late DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  late final Set<String> _days = {...widget.profile.cycle};
  bool _saving = false;

  @override
  void didUpdateWidget(DiaryCycleCard old) {
    super.didUpdateWidget(old);
    if (!_saving) {
      _days
        ..clear()
        ..addAll(widget.profile.cycle);
    }
  }

  Future<void> _toggle(DateTime d) async {
    final k = _iso(d);
    setState(() {
      _days.contains(k) ? _days.remove(k) : _days.add(k);
      _saving = true;
    });
    await widget.onSave(_days.toList()..sort());
    if (mounted) setState(() => _saving = false);
  }

  bool _inRange(DateTime d, DateTime? a, DateTime? b) => a != null && b != null && !d.isBefore(a) && !d.isAfter(b);

  @override
  Widget build(BuildContext context) {
    final ci = widget.profile.cycleInfo;
    final today = DateUtils.dateOnly(DateTime.now());
    final first = _month;
    final lead = (first.weekday + 6) % 7; // понеділок — перший
    final inMonth = DateUtils.getDaysInMonth(first.year, first.month);
    final ov = ci.ovul;
    final next = ci.next, nextEnd = ci.nextEnd;
    String nextText() {
      if (widget.profile.cycle.isEmpty) return 'Відмітьте дні останніх місячних — далі прогноз порахується сам.';
      if (next == null) return '';
      final dd = next.difference(today).inDays;
      final when = dd <= 0 ? 'мають бути зараз' : dd == 1 ? 'завтра' : 'через $dd дн.';
      return 'Наступні ≈ ${next.day} ${_monthsGen[next.month - 1]} ($when)';
    }

    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Expanded(
                child: Text('🌸 Календар циклу', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            if (_saving) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          ]),
          const SizedBox(height: 4),
          Text(nextText(), style: const TextStyle(fontSize: 14)),
          if (widget.profile.cycle.isNotEmpty)
            Text(
                ci.known
                    ? 'Цикл ≈ ${ci.len} дн. · місячні ≈ ${ci.period} дн.'
                    : 'Поки беру типовий цикл 28 дн. — точніше після 2–3 відмічених циклів',
                style: const TextStyle(color: kMuted, fontSize: 12)),
          const SizedBox(height: 10),
          Row(children: [
            IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.chevron_left),
                onPressed: () => setState(() => _month = DateTime(_month.year, _month.month - 1))),
            Expanded(
                child: Text('${_monthsUk[first.month - 1]} ${first.year}',
                    textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600))),
            IconButton(
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.chevron_right),
                onPressed: () => setState(() => _month = DateTime(_month.year, _month.month + 1))),
          ]),
          Row(children: [
            for (final w in const ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'])
              Expanded(
                  child: Text(w, textAlign: TextAlign.center, style: const TextStyle(color: kMuted, fontSize: 11))),
          ]),
          const SizedBox(height: 4),
          for (var row = 0; row * 7 < lead + inMonth; row++)
            Row(children: [
              for (var col = 0; col < 7; col++)
                Expanded(child: () {
                  final n = row * 7 + col - lead + 1;
                  if (n < 1 || n > inMonth) return const SizedBox(height: 40);
                  final d = DateTime(first.year, first.month, n);
                  final marked = _days.contains(_iso(d));
                  final predicted = !marked && _inRange(d, next, nextEnd);
                  final fertile = ov.length == 2 && _inRange(d, ov[0], ov[1]);
                  final isToday = d == today;
                  final future = d.isAfter(today);
                  return InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: future ? null : () => _toggle(d),
                    child: SizedBox(
                      height: 40,
                      child: Center(
                        child: Container(
                          width: 34,
                          height: 34,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: marked ? _kPeriod : null,
                            border: predicted
                                ? Border.all(color: _kPeriod, width: 1.5)
                                : isToday
                                    ? Border.all(color: kAccent, width: 1.5)
                                    : null,
                          ),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text('$n',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: marked || isToday ? FontWeight.w700 : FontWeight.w400,
                                  color: marked ? Colors.white : future && !predicted ? kMuted : null,
                                )),
                            if (fertile)
                              Container(
                                  width: 4,
                                  height: 4,
                                  decoration: const BoxDecoration(color: kCyan, shape: BoxShape.circle)),
                          ]),
                        ),
                      ),
                    ),
                  );
                }()),
            ]),
          const SizedBox(height: 8),
          Wrap(spacing: 12, runSpacing: 4, children: [
            _legend(Container(
                width: 10, height: 10, decoration: const BoxDecoration(color: _kPeriod, shape: BoxShape.circle)),
                'місячні'),
            _legend(Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: _kPeriod, width: 1.5))),
                'прогноз'),
            _legend(Container(
                width: 6, height: 6, decoration: const BoxDecoration(color: kCyan, shape: BoxShape.circle)),
                'овуляція (≈)'),
          ]),
          const SizedBox(height: 8),
          const Text(
              'Торкніться дня, щоб відмітити чи зняти. Фазу циклу щоденник додає до пошуку закономірностей — '
              'напр. «перед місячними частіше болить голова». Бачите лише ви. Прогноз приблизний, не для контрацепції.',
              style: TextStyle(color: kMuted, fontSize: 12)),
        ]),
      ),
    );
  }

  Widget _legend(Widget dot, String t) => Row(mainAxisSize: MainAxisSize.min, children: [
        dot,
        const SizedBox(width: 4),
        Text(t, style: const TextStyle(color: kMuted, fontSize: 11.5)),
      ]);
}

Color _bodyZone(String z) => z == 'bad' ? kBad : z == 'warn' ? kWarn : kGood;

/// «Поради»: що робити, з ваших же висновків (поріг — з ваших даних) і чому. Поки висновків немає — загальні.
class DiaryAdviceCard extends StatefulWidget {
  const DiaryAdviceCard(this.items, {super.key, this.onAction});
  final List<DiaryAdvice> items;

  /// Натиснули кнопку під порадою (напр. 'warn' — увімкнути попередження).
  final void Function(String action)? onAction;

  @override
  State<DiaryAdviceCard> createState() => _DiaryAdviceCardState();
}

class _DiaryAdviceCardState extends State<DiaryAdviceCard> {
  final _open = <String>{};

  @override
  Widget build(BuildContext context) {
    final a = widget.items;
    final general = a.isNotEmpty && a.first.general;
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Text('💡', style: TextStyle(fontSize: 20)),
            const SizedBox(width: 8),
            const Expanded(child: Text('Поради', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            _pill(general ? 'загальні' : 'з ваших записів', general ? kMuted : kGood),
          ]),
          if (general)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('Ваших висновків ще немає — поки поради для всіх. Далі будуть саме ваші.',
                  style: TextStyle(fontSize: 12, color: kMuted)),
            ),
          const SizedBox(height: 6),
          for (final x in a)
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: x.why.isEmpty ? null : () => setState(() => _open.contains(x.key) ? _open.remove(x.key) : _open.add(x.key)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 28, child: Text(x.emoji, style: const TextStyle(fontSize: 18))),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(x.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                      const SizedBox(height: 2),
                      Text(x.text, style: const TextStyle(fontSize: 13, height: 1.35)),
                      if (x.why.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 3),
                          child: Text(
                              _open.contains(x.key)
                                  ? 'Чому: ${x.why}${x.strengthText.isEmpty ? '' : ' · ${x.strengthText}'}'
                                  : 'Чому так? ›',
                              style: const TextStyle(fontSize: 12, color: kMuted)),
                        ),
                      if (x.action.isNotEmpty && widget.onAction != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: FilledButton.tonalIcon(
                              onPressed: () => widget.onAction!(x.action),
                              icon: const Icon(Icons.notifications_active_outlined, size: 18),
                              label: Text(x.actionLabel)),
                        ),
                    ]),
                  ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Календар місяця: кожен день — колір середнього самопочуття (як «рік у пікселях» у трекерах настрою).
/// Тап по дню — відкрити його у вкладці «День».
class DiaryMonthCard extends StatefulWidget {
  const DiaryMonthCard({super.key, required this.entries, required this.onDay});
  final List<DiaryEntry> entries;
  final void Function(DateTime day) onDay;

  @override
  State<DiaryMonthCard> createState() => _DiaryMonthCardState();
}

class _DiaryMonthCardState extends State<DiaryMonthCard> {
  late DateTime _m = DateTime(DateTime.now().year, DateTime.now().month);
  static const _names = ['Січень', 'Лютий', 'Березень', 'Квітень', 'Травень', 'Червень', 'Липень', 'Серпень', 'Вересень',
    'Жовтень', 'Листопад', 'Грудень'];

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final by = <DateTime, List<DiaryEntry>>{};
    for (final e in widget.entries) {
      by.putIfAbsent(DateTime(e.time.year, e.time.month, e.time.day), () => []).add(e);
    }
    final first = DateTime(_m.year, _m.month);
    final days = DateTime(_m.year, _m.month + 1, 0).day;
    final lead = first.weekday - 1;
    final cur = _m.year == now.year && _m.month == now.month;
    final w = [for (final d in by.keys) if (d.year == _m.year && d.month == _m.month) ...by[d]!]
        .where((e) => e.well != null)
        .map((e) => e.well!)
        .toList();
    final marked = by.keys.where((d) => d.year == _m.year && d.month == _m.month).length;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
        child: Column(children: [
          Row(children: [
            IconButton(
                onPressed: () => setState(() => _m = DateTime(_m.year, _m.month - 1)), icon: const Icon(Icons.chevron_left)),
            Expanded(
              child: Column(children: [
                Text('${_names[_m.month - 1]} ${_m.year}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                Text(
                    marked == 0
                        ? 'відміток немає'
                        : 'днів з відмітками: $marked${w.isEmpty ? '' : ' · середнє ${(w.reduce((a, b) => a + b) / w.length).toStringAsFixed(1).replaceAll('.', ',')}'}',
                    style: const TextStyle(fontSize: 12, color: kMuted)),
              ]),
            ),
            IconButton(
                onPressed: cur ? null : () => setState(() => _m = DateTime(_m.year, _m.month + 1)),
                icon: const Icon(Icons.chevron_right)),
          ]),
          Row(children: [
            for (final n in const ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'нд'])
              Expanded(child: Center(child: Text(n, style: const TextStyle(fontSize: 11, color: kMuted)))),
          ]),
          const SizedBox(height: 4),
          for (var r = 0; r < ((lead + days) / 7).ceil(); r++)
            Row(children: [
              for (var c = 0; c < 7; c++)
                Expanded(child: _cell(r * 7 + c - lead + 1, days, by, today)),
            ]),
          const SizedBox(height: 6),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var v = 1; v <= 5; v++) ...[
              Container(width: 12, height: 12, decoration: BoxDecoration(color: diaryRateColor(v), borderRadius: BorderRadius.circular(3))),
              const SizedBox(width: 3),
              Text(diaryFaces[v], style: const TextStyle(fontSize: 11)),
              const SizedBox(width: 8),
            ],
          ]),
        ]),
      ),
    );
  }

  Widget _cell(int day, int days, Map<DateTime, List<DiaryEntry>> by, DateTime today) {
    if (day < 1 || day > days) return const SizedBox(height: 40);
    final d = DateTime(_m.year, _m.month, day);
    final es = by[d] ?? const [];
    final w = [for (final e in es) if (e.well != null) e.well!];
    final avg = w.isEmpty ? null : (w.reduce((a, b) => a + b) / w.length).round().clamp(1, 5);
    final future = d.isAfter(today);
    final sym = es.any((e) => e.tags.any((t) => diarySymptoms.any((s) => s.$1 == t)));
    return Padding(
      padding: const EdgeInsets.all(2),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: future ? null : () => widget.onDay(d),
        child: Container(
          height: 36,
          decoration: BoxDecoration(
            color: avg != null
                ? diaryRateColor(avg).withValues(alpha: .75)
                : es.isNotEmpty
                    ? kMuted.withValues(alpha: .25)
                    : Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: future ? .1 : .35),
            borderRadius: BorderRadius.circular(8),
            border: d == today ? Border.all(color: Theme.of(context).colorScheme.primary, width: 1.5) : null,
          ),
          child: Stack(children: [
            Center(
                child: Text('$day',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: avg != null ? FontWeight.w700 : FontWeight.w400,
                        color: avg != null ? Colors.black87 : (future ? kMuted.withValues(alpha: .4) : null)))),
            if (sym)
              const Positioned(right: 3, top: 2, child: Text('•', style: TextStyle(fontSize: 12, color: Colors.redAccent))),
          ]),
        ),
      ),
    );
  }
}
