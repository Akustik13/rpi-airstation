import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'chart.dart';
import 'common.dart';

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
    _load();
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
        final r = await widget.station.request('history', {'key': k, 'hours': _hours, 'points': 160});
        _data[k] = ((r['pts'] as List?) ?? [])
            .map((e) => (e as List).map((x) => (x as num).toDouble()).toList())
            .toList();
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
        segments: const [
          ButtonSegment(value: 1, label: Text('1 год')),
          ButtonSegment(value: 6, label: Text('6 год')),
          ButtonSegment(value: 24, label: Text('Доба')),
          ButtonSegment(value: 168, label: Text('Тиждень')),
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
