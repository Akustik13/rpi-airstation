import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'chart.dart';
import 'common.dart';
import 'metric_help.dart';

/// Графіки з історії станції: один показник або порівняння двох.
class ChartsView extends StatefulWidget {
  const ChartsView({super.key, required this.station, this.initial = 'co2'});
  final Station station;
  final String initial;
  @override
  State<ChartsView> createState() => _ChartsViewState();
}

class _ChartsViewState extends State<ChartsView> {
  late String _key = widget.initial;
  String? _cmp;
  int _hours = 24;
  final Map<String, List<List<double>>> _data = {};
  bool _loading = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _live = _on;
    widget.station.addListener(_onLink);
    _load();
  }

  @override
  void dispose() {
    widget.station.removeListener(_onLink);
    super.dispose();
  }

  /// Відкрили зі сповіщення, а зв'язку ще не було: щойно станція з'явилась — взяти дані самі.
  bool _live = false;
  bool get _on => widget.station.connected && !widget.station.lost;
  void _onLink() {
    final on = _on;
    if (on == _live) return;
    _live = on;
    if (on && (_err != null || (_data[_key] ?? const []).isEmpty)) _load();
  }

  List<Metric> get _available {
    final s = (widget.station.state?['sensors'] as Map?) ?? {};
    final l = metrics.where((m) => s.containsKey(m.key)).toList();
    return l.isEmpty ? metrics : l;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
      _data.clear();
    });
    try {
      for (final k in [_key, ?_cmp]) {
        _data[k] = await widget.station.history(k, hours: _hours, points: 160);
      }
    } catch (e) {
      _err = '$e';
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    final m = metricByKey(_key)!;
    final cm = _cmp == null ? null : metricByKey(_cmp!);
    final pts = _data[_key] ?? [];
    final vals = pts.map((p) => p[1]).toList();
    return ListView(padding: const EdgeInsets.all(16), children: [
      SizedBox(
        height: 40,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final x in _available)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                avatar: Icon(x.icon, size: 16, color: x.line),
                label: Text(x.label),
                selected: x.key == _key,
                onSelected: (_) {
                  _key = x.key;
                  if (_cmp == _key) _cmp = null;
                  _load();
                },
              ),
            ),
        ]),
      ),
      const SizedBox(height: 12),
      SegmentedButton<int>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: 1, label: Text('1 год')),
          ButtonSegment(value: 6, label: Text('6 год')),
          ButtonSegment(value: 24, label: Text('Доба')),
          ButtonSegment(value: 168, label: Text('7 днів')),
        ],
        selected: {_hours},
        onSelectionChanged: (v) {
          _hours = v.first;
          _load();
        },
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(m.icon, color: m.line, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text('${m.title}${m.unit.isEmpty ? '' : ', ${m.unit}'}',
                  style: const TextStyle(fontWeight: FontWeight.w600))),
              if (cm != null) ...[
                Icon(Icons.circle, size: 10, color: cm.line),
                const SizedBox(width: 4),
                Text(cm.label, style: TextStyle(color: cm.line, fontSize: 12)),
              ],
            ]),
            const SizedBox(height: 10),
            SizedBox(
              height: 260,
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _err != null
                      ? Center(child: Text(_err!, style: const TextStyle(color: kBad)))
                      : pts.length < 2
                          ? const Center(child: Text('Замало даних за цей період', style: TextStyle(color: kMuted)))
                          : LineChart(series: [
                              Series(m, pts, m.line),
                              if (cm != null && (_data[_cmp]?.length ?? 0) > 1) Series(cm, _data[_cmp]!, cm.line),
                            ]),
            ),
            const SizedBox(height: 4),
            const Text('Проведіть пальцем по графіку, щоб побачити значення', style: TextStyle(color: kMuted, fontSize: 11)),
          ]),
        ),
      ),
      if (metricInfo(_key) != null) ...[
        const SizedBox(height: 12),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            key: ValueKey('info_$_key'),
            shape: const Border(),
            leading: const Icon(Icons.info_outline, color: kAccent),
            title: const Text('Що це і яка норма'),
            subtitle: Text(normText(_key), style: const TextStyle(color: kMuted, fontSize: 12)),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            children: [MetricInfoText(metricKey: _key, info: metricInfo(_key, vals.isEmpty ? null : vals.last)!)],
          ),
        ),
      ],
      if (vals.isNotEmpty) ...[
        const SizedBox(height: 12),
        Row(children: [
          _stat('Мінімум', m.fmt(vals.reduce(min)), m),
          const SizedBox(width: 8),
          _stat('Середнє', m.fmt(vals.reduce((a, b) => a + b) / vals.length), m),
          const SizedBox(width: 8),
          _stat('Максимум', m.fmt(vals.reduce(max)), m),
        ]),
      ],
      if (vals.length > 5) ...[
        const SectionTitle('Розподіл значень'),
        Card(child: Padding(padding: const EdgeInsets.all(14), child: _Distribution(vals: vals, m: m))),
      ],
      if (_hours >= 24 && pts.length > 10) ...[
        const SectionTitle('Типова доба (середнє по годинах)'),
        Card(child: Padding(padding: const EdgeInsets.all(14), child: _HourProfile(pts: pts, m: m))),
      ],
      const SectionTitle('Порівняти з'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        ChoiceChip(label: const Text('—'), selected: _cmp == null, onSelected: (_) {
          _cmp = null;
          _load();
        }),
        for (final x in _available.where((x) => x.key != _key))
          ChoiceChip(
            label: Text(x.label),
            selected: _cmp == x.key,
            onSelected: (_) {
              _cmp = x.key;
              _load();
            },
          ),
      ]),
    ]);
  }

  Widget _stat(String l, String v, Metric m) => Expanded(
        child: Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(children: [
              Text(l, style: const TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 2),
              Text('$v ${m.unit}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );
}

/// Окрема сторінка (з плитки огляду).
class ChartsPage extends StatelessWidget {
  const ChartsPage({super.key, required this.station, required this.initial});
  final Station station;
  final String initial;
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Графіки')),
        body: ChartsView(station: station, initial: initial),
      );
}

/// Гістограма: скільки часу показник був у кожному діапазоні.
class _Distribution extends StatelessWidget {
  const _Distribution({required this.vals, required this.m});
  final List<double> vals;
  final Metric m;
  @override
  Widget build(BuildContext context) {
    const n = 10;
    final lo = vals.reduce(min), hi = vals.reduce(max);
    final w = max((hi - lo) / n, 1e-6);
    final bins = List.filled(n, 0);
    for (final v in vals) {
      bins[min(n - 1, ((v - lo) / w).floor())]++;
    }
    final top = bins.reduce(max);
    return Column(children: [
      SizedBox(
        height: 90,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var i = 0; i < n; i++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                  if (bins[i] > 0)
                    Text('${(bins[i] * 100 / vals.length).round()}%', style: const TextStyle(color: kMuted, fontSize: 9)),
                  Container(
                    height: 72 * (bins[i] / max(top, 1)).clamp(0.02, 1.0),
                    decoration: BoxDecoration(
                      color: m.zones != null ? m.color(lo + w * (i + 0.5)) : m.line,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ]),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 4),
      Row(children: [
        Text(m.fmt(lo), style: const TextStyle(color: kMuted, fontSize: 11)),
        const Spacer(),
        Text('частка часу в діапазоні', style: const TextStyle(color: kMuted, fontSize: 11)),
        const Spacer(),
        Text('${m.fmt(hi)} ${m.unit}', style: const TextStyle(color: kMuted, fontSize: 11)),
      ]),
    ]);
  }
}

/// Середнє по годинах доби: коли зазвичай найгірше/найкраще.
class _HourProfile extends StatelessWidget {
  const _HourProfile({required this.pts, required this.m});
  final List<List<double>> pts;
  final Metric m;
  @override
  Widget build(BuildContext context) {
    final sum = List.filled(24, 0.0), cnt = List.filled(24, 0);
    for (final p in pts) {
      final h = DateTime.fromMillisecondsSinceEpoch((p[0] * 1000).round()).hour;
      sum[h] += p[1];
      cnt[h]++;
    }
    final avg = [for (var h = 0; h < 24; h++) cnt[h] == 0 ? null : sum[h] / cnt[h]];
    final have = avg.whereType<double>().toList();
    if (have.isEmpty) return const SizedBox.shrink();
    final lo = have.reduce(min), hi = have.reduce(max);
    final worst = avg.indexOf(hi), best = avg.indexOf(lo);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 80,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var h = 0; h < 24; h++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1),
                child: FractionallySizedBox(
                  heightFactor: avg[h] == null ? 0.02 : (0.15 + 0.85 * (avg[h]! - lo) / max(hi - lo, 1e-6)).clamp(0.02, 1.0),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: avg[h] == null ? const Color(0x22FFFFFF) : (m.zones != null ? m.color(avg[h]) : m.line),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 4),
      const Row(children: [
        Text('0', style: TextStyle(color: kMuted, fontSize: 11)),
        Spacer(),
        Text('6', style: TextStyle(color: kMuted, fontSize: 11)),
        Spacer(),
        Text('12', style: TextStyle(color: kMuted, fontSize: 11)),
        Spacer(),
        Text('18', style: TextStyle(color: kMuted, fontSize: 11)),
        Spacer(),
        Text('24', style: TextStyle(color: kMuted, fontSize: 11)),
      ]),
      const SizedBox(height: 6),
      Text('Найвище зазвичай о $worst:00 (${m.fmt(hi)}), найнижче о $best:00 (${m.fmt(lo)})',
          style: const TextStyle(color: kMuted, fontSize: 12)),
    ]);
  }
}
