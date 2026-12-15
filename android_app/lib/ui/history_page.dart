import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'common.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key, required this.station, required this.metric});
  final Station station;
  final Metric metric;
  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  int _hours = 24;
  List<List<double>>? _pts;
  String? _err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _pts = null;
      _err = null;
    });
    try {
      final r = await widget.station.request('history', {'key': widget.metric.key, 'hours': _hours, 'points': 150});
      final pts = ((r['pts'] as List?) ?? [])
          .map((e) => (e as List).map((x) => (x as num).toDouble()).toList())
          .toList();
      if (mounted) setState(() => _pts = pts);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.metric;
    final pts = _pts;
    final vals = pts?.map((p) => p[1]).toList() ?? [];
    return Scaffold(
      appBar: AppBar(title: Text(m.title)),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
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
          const SizedBox(height: 16),
          if (vals.isNotEmpty)
            Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: [
              _stat('мін', m.fmt(vals.reduce(min))),
              _stat('сер', m.fmt(vals.reduce((a, b) => a + b) / vals.length)),
              _stat('макс', m.fmt(vals.reduce(max))),
            ]),
          const SizedBox(height: 16),
          Expanded(
            child: Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 16, 16, 8),
                child: _err != null
                    ? Center(child: Text(_err!, style: const TextStyle(color: kBad)))
                    : pts == null
                        ? const Center(child: CircularProgressIndicator())
                        : pts.length < 2
                            ? const Center(child: Text('Замало даних', style: TextStyle(color: kMuted)))
                            : CustomPaint(painter: _ChartPainter(pts, m), size: Size.infinite),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _stat(String l, String v) => Column(children: [
        Text(l, style: const TextStyle(color: kMuted, fontSize: 12)),
        Text('$v ${widget.metric.unit}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
      ]);
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.pts, this.m);
  final List<List<double>> pts;
  final Metric m;

  @override
  void paint(Canvas canvas, Size size) {
    const left = 44.0, bottom = 22.0;
    final w = size.width - left, h = size.height - bottom;
    final t0 = pts.first[0], t1 = pts.last[0];
    var lo = pts.map((p) => p[1]).reduce(min), hi = pts.map((p) => p[1]).reduce(max);
    final pad = max((hi - lo) * 0.1, 0.5);
    lo -= pad;
    hi += pad;
    Offset at(List<double> p) =>
        Offset(left + (p[0] - t0) / max(t1 - t0, 1) * w, h - (p[1] - lo) / (hi - lo) * h);

    final grid = Paint()..color = const Color(0x22FFFFFF);
    final tp = TextPainter(textDirection: TextDirection.ltr);
    for (var i = 0; i <= 4; i++) {
      final y = h * i / 4;
      canvas.drawLine(Offset(left, y), Offset(size.width, y), grid);
      tp.text = TextSpan(text: (hi - (hi - lo) * i / 4).toStringAsFixed(m.digits == 0 ? 0 : 1),
          style: const TextStyle(color: kMuted, fontSize: 10));
      tp.layout();
      tp.paint(canvas, Offset(left - tp.width - 6, y - tp.height / 2));
    }
    for (var i = 0; i <= 3; i++) {
      final t = t0 + (t1 - t0) * i / 3;
      final d = DateTime.fromMillisecondsSinceEpoch((t * 1000).round());
      final label = (t1 - t0) > 2 * 86400
          ? '${d.day}.${d.month.toString().padLeft(2, '0')}'
          : '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
      tp.text = TextSpan(text: label, style: const TextStyle(color: kMuted, fontSize: 10));
      tp.layout();
      final x = left + w * i / 3;
      tp.paint(canvas, Offset((x - tp.width / 2).clamp(left, size.width - tp.width), h + 6));
    }

    final path = Path()..moveTo(at(pts.first).dx, at(pts.first).dy);
    for (final p in pts.skip(1)) {
      final o = at(p);
      path.lineTo(o.dx, o.dy);
    }
    final fill = Path.from(path)
      ..lineTo(at(pts.last).dx, h)
      ..lineTo(at(pts.first).dx, h)
      ..close();
    canvas.drawPath(
      fill,
      Paint()
        ..shader = const LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter,
                colors: [Color(0x5538BDF8), Color(0x0038BDF8)])
            .createShader(Rect.fromLTWH(left, 0, w, h)),
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = kAccent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_ChartPainter old) => old.pts != pts;
}
