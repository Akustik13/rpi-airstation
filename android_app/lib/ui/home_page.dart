import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'common.dart';
import 'all_settings_page.dart';
import 'app_settings.dart';
import 'astro_page.dart';
import 'diag_page.dart';
import 'gauge.dart';
import 'charts_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.station});
  final Station station;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = int.tryParse(Uri.base.queryParameters['tab'] ?? '') ?? 0;
  String _chartKey = 'co2';
  int _chartGen = 0;

  void _openChart(String k) => setState(() {
        _chartKey = k;
        _chartGen++;
        _tab = 2;
      });

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) {
        final pages = [
          DashboardTab(station: st, onOpenChart: _openChart, onAll: () => setState(() => _tab = 1)),
          DashboardTab(station: st, onOpenChart: _openChart, full: true),
          ChartsView(key: ValueKey('$_chartKey/$_chartGen'), station: st, initial: _chartKey),
          AstroTab(station: st),
          ControlTab(station: st),
        ];
        return Scaffold(
          appBar: AppBar(
            title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(st.state?['name']?.toString() ?? 'AirStation'),
              Text(
                '${st.label}${st.state?['ver'] != null ? ' · v${st.state!['ver']}' : ''}',
                style: const TextStyle(fontSize: 12, color: kMuted),
              ),
            ]),
            actions: [
              if (st.lost)
                const Padding(padding: EdgeInsets.only(right: 8), child: Icon(Icons.link_off, color: kBad)),
              IconButton(tooltip: 'Оновити', onPressed: () => st.refreshAll().catchError((_) {}), icon: const Icon(Icons.refresh)),
              IconButton(
                tooltip: 'Налаштування',
                icon: const Icon(Icons.settings_outlined),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: AppBar(title: const Text('Налаштування')),
                    body: ListenableBuilder(listenable: st, builder: (_, _) => SettingsTab(station: st)),
                  ),
                )),
              ),
            ],
          ),
          body: Column(children: [
            if (st.error != null)
              MaterialBanner(
                backgroundColor: const Color(0xFF3B1D24),
                content: Text(st.error!),
                actions: [TextButton(onPressed: st.clearError, child: const Text('OK'))],
              ),
            Expanded(child: pages[_tab]),
          ]),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: (i) => setState(() => _tab = i),
            destinations: const [
              NavigationDestination(icon: Icon(Icons.home_outlined), label: 'Головна'),
              NavigationDestination(icon: Icon(Icons.sensors), label: 'Датчики'),
              NavigationDestination(icon: Icon(Icons.show_chart), label: 'Графіки'),
              NavigationDestination(icon: Icon(Icons.nightlight_outlined), label: 'Астро'),
              NavigationDestination(icon: Icon(Icons.tune), label: 'Керування'),
            ],
          ),
        );
      },
    );
  }
}

// ─────────────────────────────── Огляд ───────────────────────────────
class DashboardTab extends StatelessWidget {
  const DashboardTab({super.key, required this.station, required this.onOpenChart, this.full = false, this.onAll});
  final Station station;
  final ValueChanged<String> onOpenChart;

  /// false — головна (лише ключові показники), true — вкладка «Датчики» (усе за групами).
  final bool full;
  final VoidCallback? onAll;

  static const keyMetrics = ['temperature', 'humidity', 'co2', 'pm2_5'];

  Widget _tile(Metric m, Map<String, dynamic> s) => _MetricTile(
        m: m,
        v: s[m.key] as num?,
        spark: station.sparks[m.key],
        fixed: m.key == 'pressure' ? _pressureScale(station.settings) : null,
        style: gaugeStyleOf(station.settings['gauge_style']),
        band: m.key == 'pressure' ? station.pressureBand : null,
        bandLabel: m.key == 'pressure' && station.pressureBand != null
            ? '${station.pressureBand!.$1.toStringAsFixed(0)}–${station.pressureBand!.$2.toStringAsFixed(0)} / ${_spanName(station.pressureSpan)}'
            : null,
        ranges: station.scanRanges(m.key),
        onTap: () => onOpenChart(m.key),
      );

  Widget _grid(List<Widget> children) => GridView.count(
        crossAxisCount: 2,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: 0.98,
        children: children,
      );

  @override
  Widget build(BuildContext context) {
    final s = (station.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final out = (station.state?['outdoor'] as Map?)?.cast<String, dynamic>();
    return RefreshIndicator(
      onRefresh: () async {
        await station.refreshAll().catchError((_) {});
        await station.loadSparks();
      },
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: full ? _full(s) : _home(s, out)),
    );
  }

  List<Widget> _home(Map<String, dynamic> s, Map<String, dynamic>? out) {
    var keys = keyMetrics.where((k) => s[k] != null).toList();
    if (keys.length < 4 && s['pressure'] != null) keys.add('pressure');
    keys = keys.take(4).toList();
    return [
      _StatusRow(station: station),
      const SizedBox(height: 12),
      _SummaryCard(sensors: s),
      const SizedBox(height: 10),
      _NormStrip(sensors: s, onTap: onOpenChart),
      const SizedBox(height: 12),
      _grid([for (final k in keys) _tile(metricByKey(k)!, s)]),
      if (station.co2Day.length > 3) ...[
        const SizedBox(height: 12),
        _Co2DayCard(pts: station.co2Day, onTap: () => onOpenChart('co2')),
      ],
      const SizedBox(height: 12),
      _OutdoorCard(out: out),
      const SizedBox(height: 8),
      if (onAll != null)
        TextButton.icon(onPressed: onAll, icon: const Icon(Icons.sensors), label: const Text('Усі датчики')),
      Text(_ago(station.state?['ts']), style: const TextStyle(color: kMuted, fontSize: 12), textAlign: TextAlign.center),
    ];
  }

  List<Widget> _full(Map<String, dynamic> s) => [
        for (final g in Group.values)
          if (metrics.any((m) => m.group == g && s[m.key] != null)) ...[
            SectionTitle(groupTitles[g]!),
            if (g == Group.dust)
              _DustCard(sensors: s, onTap: onOpenChart)
            else
              _grid([for (final m in metrics.where((m) => m.group == g && s[m.key] != null)) _tile(m, s)]),
          ],
        const SizedBox(height: 14),
        Text(_ago(station.state?['ts']), style: const TextStyle(color: kMuted, fontSize: 12), textAlign: TextAlign.center),
      ];

  static String _spanName(int h) => switch (h) { 1 => 'год', 48 => '2 доби', _ => 'доба' };

  static (double, double)? _pressureScale(Map<String, String> st) {
    if (st['gauge_p_mode'] != 'manual') return null;
    final lo = double.tryParse(st['gauge_p_min'] ?? ''), hi = double.tryParse(st['gauge_p_max'] ?? '');
    return (lo != null && hi != null && hi > lo) ? (lo, hi) : null;
  }

  static String _ago(dynamic ts) {
    if (ts is! num) return '';
    final d = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Оновлено ${two(d.hour)}:${two(d.minute)}:${two(d.second)} · торкніться показника — графік';
  }
}

/// Значки: як підключено, стан Bluetooth і хмари на станції, екран.
class _StatusRow extends StatelessWidget {
  const _StatusRow({required this.station});
  final Station station;
  @override
  Widget build(BuildContext context) {
    final st = station.moduleStatus;
    final viaBle = station.label.startsWith('BLE');
    final viaCloud = station.label.startsWith('Хмара');
    final chips = <Widget>[];
    if (station.lost) {
      chips.add(const StatusChip(text: 'Зв\'язок втрачено', color: kBad, icon: Icons.link_off));
    } else {
      chips.add(StatusChip(
        text: viaBle ? 'Телефон: Bluetooth' : viaCloud ? 'Телефон: хмара' : 'Демо',
        color: kGood,
        icon: viaBle ? Icons.bluetooth_connected : viaCloud ? Icons.cloud_done_outlined : Icons.play_circle_outline,
      ));
    }
    for (final mod in ['ble', 'cloud']) {
      if (!st.containsKey(mod)) continue;
      // якщо ми зараз по BLE — станційний BLE точно підключений
      final v = (mod == 'ble' && viaBle && !station.lost) ? 'connected' : st[mod];
      final (text, color, icon) = moduleBadge(mod, v);
      chips.add(StatusChip(
        text: text,
        color: color,
        icon: icon,
        onTap: (st[mod] ?? '').startsWith('error')
            ? () => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(st[mod]!)))
            : null,
      ));
    }
    final on = station.state?['display_on'] != false;
    final br = station.state?['brightness'];
    chips.add(StatusChip(
      text: on ? 'Екран${br != null ? ' $br%' : ''}' : 'Екран вимкнено',
      color: on ? kAccent : kMuted,
      icon: on ? Icons.monitor : Icons.desktop_access_disabled,
    ));
    return Wrap(spacing: 8, runSpacing: 8, children: chips);
  }
}

/// Загальна оцінка повітря за найгіршим показником.
class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.sensors});
  final Map<String, dynamic> sensors;
  @override
  Widget build(BuildContext context) {
    int worst = -1;
    Metric? culprit;
    for (final m in metrics) {
      final l = m.level(sensors[m.key] as num?);
      if (l != null && l > worst) {
        worst = l;
        culprit = m;
      }
    }
    if (worst < 0) return const SizedBox.shrink();
    final (title, color, icon, hint) = switch (worst) {
      0 => ('Повітря чисте', kGood, Icons.sentiment_satisfied_alt, 'Усі показники в нормі'),
      1 => ('Повітря помірне', kWarn, Icons.sentiment_neutral, 'Варто провітрити: ${culprit!.label} підвищений'),
      _ => ('Повітря погане', kBad, Icons.sentiment_dissatisfied, 'Провітріть приміщення: ${culprit!.label} високий'),
    };
    final t = sensors['temperature'] as num?, h = sensors['humidity'] as num?;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(colors: [color.withValues(alpha: 0.28), kCard], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Row(children: [
        Icon(icon, size: 46, color: color),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color)),
            const SizedBox(height: 2),
            Text(hint, style: const TextStyle(color: kMuted)),
          ]),
        ),
        if (t != null)
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${t.toStringAsFixed(1)}°', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
            if (h != null) Text('${h.toStringAsFixed(0)} %', style: const TextStyle(color: kMuted)),
          ]),
      ]),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.m,
    required this.v,
    required this.spark,
    required this.onTap,
    this.fixed,
    this.style = GaugeStyle.scan,
    this.band,
    this.bandLabel,
    this.ranges,
  });
  final Metric m;
  final List<(double, double, int)>? ranges;
  final (double, double)? fixed;
  final GaugeStyle style;
  final (double, double)? band;
  final String? bandLabel;
  final num? v;
  final List<double>? spark;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
        final sp = spark;
    String? trend;
    if (sp != null && sp.length > 3 && v != null) {
      final d = v! - sp[sp.length ~/ 2];
      final eps = m.digits == 0 ? 1 : 0.1;
      trend = d.abs() < eps ? '→' : (d > 0 ? '↗' : '↘');
    }
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(children: [
            Row(children: [
              Icon(m.icon, size: 16, color: m.line),
              const SizedBox(width: 6),
              Expanded(child: Text(m.label, style: const TextStyle(color: kMuted, fontSize: 13), overflow: TextOverflow.ellipsis)),
              if (trend != null) Text(trend, style: const TextStyle(color: kMuted)),
            ]),
            const SizedBox(height: 4),
            Expanded(child: ArcGauge(m: m, value: v, history: sp, fixed: fixed, style: style, band: band, bandLabel: bandLabel, ranges: ranges)),
          ]),
        ),
      ),
    );
  }
}

/// Усі показники одним поглядом: крапка-світлофор + значення.
class _NormStrip extends StatelessWidget {
  const _NormStrip({required this.sensors, required this.onTap});
  final Map<String, dynamic> sensors;
  final ValueChanged<String> onTap;
  @override
  Widget build(BuildContext context) {
    final ms = metrics.where((m) => sensors[m.key] != null && m.key != 'pm1_0' && m.key != 'pm4_0').toList();
    final bad = ms.where((m) => (normLevel(m.key, sensors[m.key] as num?) ?? 0) > 0).length;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(bad == 0 ? Icons.verified_outlined : Icons.info_outline, size: 18, color: bad == 0 ? kGood : kWarn),
            const SizedBox(width: 6),
            Text(bad == 0 ? 'Усе в нормі' : 'Поза нормою: $bad з ${ms.length}',
                style: TextStyle(fontWeight: FontWeight.w600, color: bad == 0 ? kGood : kWarn)),
          ]),
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in ms)
              () {
                final lv = normLevel(m.key, sensors[m.key] as num?) ?? 0;
                final c = normColors[lv];
                return InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => onTap(m.key),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                    decoration: BoxDecoration(
                      color: c.withValues(alpha: lv == 0 ? 0.08 : 0.16),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: c.withValues(alpha: lv == 0 ? 0.25 : 0.6)),
                    ),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      Text('${m.label} ', style: const TextStyle(color: kMuted, fontSize: 12)),
                      Text(m.fmt(sensors[m.key] as num?), style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
                    ]),
                  ),
                );
              }(),
          ]),
        ]),
      ),
    );
  }
}

/// CO₂ по годинах за добу + частка часу «в нормі».
class _Co2DayCard extends StatelessWidget {
  const _Co2DayCard({required this.pts, required this.onTap});
  final List<List<double>> pts;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final m = metricByKey('co2')!;
    final vals = pts.map((p) => p[1]).toList();
    final good = vals.where((v) => v <= m.zones![0]).length;
    final pct = (good * 100 / vals.length).round();
    final hi = vals.reduce(max);
    final peak = pts[vals.indexOf(hi)][0];
    final pk = DateTime.fromMillisecondsSinceEpoch((peak * 1000).round());
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.bar_chart, size: 18, color: kAccent),
              const SizedBox(width: 6),
              const Expanded(child: Text('CO₂ за добу', style: TextStyle(fontWeight: FontWeight.w600))),
              Text('$pct% часу в нормі', style: TextStyle(color: pct >= 80 ? kGood : (pct >= 50 ? kWarn : kBad), fontWeight: FontWeight.w600)),
            ]),
            const SizedBox(height: 10),
            SizedBox(
              height: 70,
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final v in vals)
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 1.5),
                      child: FractionallySizedBox(
                        heightFactor: ((v - 350) / max(hi - 350, 1)).clamp(0.05, 1.0),
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: m.color(v), borderRadius: BorderRadius.circular(2)),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
            const SizedBox(height: 6),
            Text('Пік ${hi.round()} ppm о ${pk.hour.toString().padLeft(2, '0')}:00 · зелене — до ${m.zones![0].round()} ppm',
                style: const TextStyle(color: kMuted, fontSize: 12)),
          ]),
        ),
      ),
    );
  }
}

/// Пил: усі фракції однією карткою зі шкалами.
class _DustCard extends StatelessWidget {
  const _DustCard({required this.sensors, required this.onTap});
  final Map<String, dynamic> sensors;
  final ValueChanged<String> onTap;
  @override
  Widget build(BuildContext context) {
    final ms = metrics.where((m) => m.group == Group.dust && sensors[m.key] != null).toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(children: [
          for (final m in ms)
            InkWell(
              onTap: () => onTap(m.key),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(children: [
                  SizedBox(width: 56, child: Text(m.label, style: const TextStyle(color: kMuted))),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: (((sensors[m.key] as num).toDouble()) / (m.levels![1] * 1.4)).clamp(0.02, 1.0),
                        minHeight: 8,
                        color: m.color(sensors[m.key] as num),
                        backgroundColor: const Color(0x22FFFFFF),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 96,
                    child: Text('${m.fmt(sensors[m.key] as num)} ${m.unit}',
                        textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}

class _OutdoorCard extends StatelessWidget {
  const _OutdoorCard({required this.out});
  final Map<String, dynamic>? out;
  @override
  Widget build(BuildContext context) {
    final o = out;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(children: [
          Icon(Icons.park_outlined, size: 34, color: o == null ? kMuted : kGood),
          const SizedBox(width: 14),
          Expanded(
            child: o == null
                ? const Text('Надворі: зовнішній датчик ще не підключено', style: TextStyle(color: kMuted))
                : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Text('Надворі', style: TextStyle(color: kMuted)),
                    Text(
                      '${(o['temperature'] as num?)?.toStringAsFixed(1) ?? '—'} °C   '
                      '${(o['humidity'] as num?)?.toStringAsFixed(0) ?? '—'} %',
                      style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
                    ),
                    Text(
                      [
                        if (o['pressure'] != null) '${(o['pressure'] as num).toStringAsFixed(0)} гПа',
                        if (o['battery'] != null) 'батарея ${o['battery']}%',
                        if (o['rssi'] != null) '${o['rssi']} dBm',
                        if (o['age'] != null) '${o['age']} с тому',
                      ].join(' · '),
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ]),
          ),
        ]),
      ),
    );
  }
}

// ─────────────────────────────── Керування ───────────────────────────────
const _screenNames = {
  'air': 'Повітря', 'wx1': 'Метео 1', 'wx2': 'Метео 2', 'wx4': 'Метео 4', 'wx': 'Метео',
  'grid:air_grid': 'Повітря (сітка)', 'grid:wx4_grid': 'Метео (сітка)', 'grid:astro_grid': 'Астро',
};
String screenName(String id) => _screenNames[id] ?? id.replaceFirst('grid:', '');

class ControlTab extends StatefulWidget {
  const ControlTab({super.key, required this.station});
  final Station station;
  @override
  State<ControlTab> createState() => _ControlTabState();
}

String _schedSummary(Map<String, String> s) {
  final b = switch (s['bright_mode']) {
    'schedule' => 'яскравість ${s['bright_day'] ?? 100}% / ${s['bright_night'] ?? 30}% вночі ${s['bright_from'] ?? '23:00'}–${s['bright_to'] ?? '07:00'}',
    'daynight' => 'яскравість за сходом/заходом',
    _ => 'яскравість постійна',
  };
  final o = s['screen_off'] == '1' ? ', екран вимк. ${s['screen_off_from']}–${s['screen_off_to']}' : '';
  return '$b$o';
}

class _ControlTabState extends State<ControlTab> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final on = st.state?['display_on'] != false;
    final br = (_drag ?? (st.state?['brightness'] as num?)?.toDouble() ?? 80).clamp(5, 100).toDouble();
    final cur = st.state?['screen']?.toString();
    return ListView(padding: const EdgeInsets.all(16), children: [
      const SectionTitle('Екран'),
      Card(
        child: SwitchListTile(
          secondary: Icon(on ? Icons.monitor : Icons.desktop_access_disabled, color: on ? kAccent : kMuted),
          title: Text(on ? 'Екран увімкнено' : 'Екран вимкнено'),
          subtitle: const Text('Розклад продовжить діяти з наступного вікна'),
          value: on,
          onChanged: (v) => st.command('display', {'on': v}),
        ),
      ),
      const SizedBox(height: 10),
      Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.brightness_6, color: kAccent),
              const SizedBox(width: 12),
              const Expanded(child: Text('Яскравість')),
              Text('${br.round()} %', style: const TextStyle(fontWeight: FontWeight.w600)),
            ]),
            Slider(
              value: br,
              min: 5,
              max: 100,
              divisions: 19,
              label: '${br.round()} %',
              onChanged: (v) => setState(() => _drag = v),
              onChangeEnd: (v) async {
                await st.command('brightness', {'v': v.round()});
                if (mounted) setState(() => _drag = null);
              },
            ),
            const Text('Ручне значення вмикає режим «постійна». Розклад — нижче.',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ]),
        ),
      ),
      const SizedBox(height: 10),
      Card(
        child: ListTile(
          leading: const Icon(Icons.schedule, color: kAccent),
          title: const Text('Розклад яскравості та екрана'),
          subtitle: Text(_schedSummary(st.settings), style: const TextStyle(color: kMuted)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => Scaffold(
              appBar: AppBar(title: const Text('Розклад')),
              body: ListenableBuilder(listenable: st, builder: (_, _) => ScheduleTab(station: st)),
            ),
          )),
        ),
      ),
      const SectionTitle('Екрани станції'),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(children: [
            IconButton.filledTonal(onPressed: () => st.command('screen', {'to': 'prev'}), icon: const Icon(Icons.chevron_left)),
            Expanded(
              child: Text(cur == null ? '—' : screenName(cur),
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            IconButton.filledTonal(onPressed: () => st.command('screen', {'to': 'next'}), icon: const Icon(Icons.chevron_right)),
          ]),
        ),
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final s in st.screens)
          ChoiceChip(
            label: Text(screenName(s)),
            selected: s == cur,
            onSelected: (_) => st.command('screen', {'to': s}),
          ),
      ]),
      const SectionTitle('Автопрокрутка'),
      Card(
        child: SwitchListTile(
          secondary: const Icon(Icons.slideshow, color: kAccent),
          title: const Text('Перемикати екрани автоматично'),
          subtitle: Text('кожні ${st.settings['slideshow_sec'] ?? '15'} с'),
          value: st.settings['slideshow'] == '1',
          onChanged: (v) => st.saveSettings({'slideshow': v ? '1' : '0'}),
        ),
      ),
    ]);
  }
}

// ─────────────────────────────── Розклад ───────────────────────────────
class ScheduleTab extends StatelessWidget {
  const ScheduleTab({super.key, required this.station});
  final Station station;

  @override
  Widget build(BuildContext context) {
    final s = station.settings;
    final mode = s['bright_mode'] ?? 'const';
    Future<void> time(String key) async {
      final t = await pickHHMM(context, s[key] ?? '00:00');
      if (t != null) await station.saveSettings({key: hhmm(t)});
    }

    return ListView(padding: const EdgeInsets.all(16), children: [
      const SectionTitle('Яскравість'),
      SegmentedButton<String>(
        segments: const [
          ButtonSegment(value: 'const', label: Text('Постійна'), icon: Icon(Icons.horizontal_rule)),
          ButtonSegment(value: 'daynight', label: Text('Схід/захід'), icon: Icon(Icons.wb_twilight)),
          ButtonSegment(value: 'schedule', label: Text('Розклад'), icon: Icon(Icons.schedule)),
        ],
        selected: {mode},
        onSelectionChanged: (v) => station.saveSettings({'bright_mode': v.first}),
      ),
      const SizedBox(height: 10),
      Card(
        child: Column(children: [
          _PercentTile(
            icon: Icons.wb_sunny_outlined,
            title: mode == 'const' ? 'Яскравість' : 'Вдень',
            value: int.tryParse(s['bright_day'] ?? '') ?? 100,
            onChanged: (v) => station.saveSettings(mode == 'const' ? {'bright_day': '$v', 'bright_night': '$v'} : {'bright_day': '$v'}),
          ),
          if (mode != 'const')
            _PercentTile(
              icon: Icons.nightlight_outlined,
              title: 'Вночі',
              value: int.tryParse(s['bright_night'] ?? '') ?? 30,
              onChanged: (v) => station.saveSettings({'bright_night': '$v'}),
            ),
          if (mode == 'schedule') ...[
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('Нічна яскравість з'),
              trailing: Text(s['bright_from'] ?? '23:00', style: const TextStyle(fontSize: 18)),
              onTap: () => time('bright_from'),
            ),
            ListTile(
              leading: const Icon(Icons.alarm),
              title: const Text('до'),
              trailing: Text(s['bright_to'] ?? '07:00', style: const TextStyle(fontSize: 18)),
              onTap: () => time('bright_to'),
            ),
          ],
          if (mode == 'daynight')
            const ListTile(
              dense: true,
              title: Text('Ніч — від заходу до сходу сонця (за координатами станції)', style: TextStyle(color: kMuted)),
            ),
        ]),
      ),
      const SectionTitle('Вимикати екран'),
      Card(
        child: Column(children: [
          SwitchListTile(
            secondary: const Icon(Icons.power_settings_new),
            title: const Text('Вимикати за розкладом'),
            value: s['screen_off'] == '1',
            onChanged: (v) => station.saveSettings({'screen_off': v ? '1' : '0'}),
          ),
          if (s['screen_off'] == '1') ...[
            ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: const Text('Вимкнути о'),
              trailing: Text(s['screen_off_from'] ?? '00:00', style: const TextStyle(fontSize: 18)),
              onTap: () => time('screen_off_from'),
            ),
            ListTile(
              leading: const Icon(Icons.alarm),
              title: const Text('Увімкнути о'),
              trailing: Text(s['screen_off_to'] ?? '06:00', style: const TextStyle(fontSize: 18)),
              onTap: () => time('screen_off_to'),
            ),
            ListTile(
              leading: const Icon(Icons.touch_app_outlined),
              title: const Text('Дотик будить на'),
              trailing: DropdownButton<String>(
                value: const ['15', '30', '60', '120', '300'].contains(s['wake_sec']) ? s['wake_sec'] : '60',
                underline: const SizedBox(),
                items: const [
                  DropdownMenuItem(value: '15', child: Text('15 с')),
                  DropdownMenuItem(value: '30', child: Text('30 с')),
                  DropdownMenuItem(value: '60', child: Text('1 хв')),
                  DropdownMenuItem(value: '120', child: Text('2 хв')),
                  DropdownMenuItem(value: '300', child: Text('5 хв')),
                ],
                onChanged: (v) => station.saveSettings({'wake_sec': v!}),
              ),
            ),
          ],
        ]),
      ),
      const SectionTitle('Автопрокрутка екранів'),
      Card(
        child: Column(children: [
          SwitchListTile(
            secondary: const Icon(Icons.slideshow),
            title: const Text('Увімкнена'),
            value: s['slideshow'] == '1',
            onChanged: (v) => station.saveSettings({'slideshow': v ? '1' : '0'}),
          ),
          ListTile(
            leading: const Icon(Icons.timer_outlined),
            title: const Text('Інтервал'),
            trailing: DropdownButton<String>(
              value: const ['5', '10', '15', '20', '30', '60', '120'].contains(s['slideshow_sec']) ? s['slideshow_sec'] : '15',
              underline: const SizedBox(),
              items: [
                for (final v in const ['5', '10', '15', '20', '30', '60', '120'])
                  DropdownMenuItem(value: v, child: Text('$v с')),
              ],
              onChanged: (v) => station.saveSettings({'slideshow_sec': v!}),
            ),
          ),
        ]),
      ),
    ]);
  }
}

class _PercentTile extends StatefulWidget {
  const _PercentTile({required this.icon, required this.title, required this.value, required this.onChanged});
  final IconData icon;
  final String title;
  final int value;
  final ValueChanged<int> onChanged;
  @override
  State<_PercentTile> createState() => _PercentTileState();
}

class _PercentTileState extends State<_PercentTile> {
  double? _v;
  @override
  Widget build(BuildContext context) {
    final v = (_v ?? widget.value.toDouble()).clamp(5, 100).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(children: [
        Icon(widget.icon, color: kAccent),
        const SizedBox(width: 12),
        SizedBox(width: 82, child: Text(widget.title)),
        Expanded(
          child: Slider(
            value: v,
            min: 5,
            max: 100,
            divisions: 19,
            onChanged: (x) => setState(() => _v = x),
            onChangeEnd: (x) {
              widget.onChanged(x.round());
              setState(() => _v = null);
            },
          ),
        ),
        SizedBox(width: 44, child: Text('${v.round()}%', textAlign: TextAlign.right)),
      ]),
    );
  }
}

// ─────────────────────────────── Налаштування ───────────────────────────────
class SettingsTab extends StatelessWidget {
  const SettingsTab({super.key, required this.station});
  final Station station;

  Future<void> _edit(BuildContext context, String key, String title,
      {bool secret = false, TextInputType? kb, String? hint}) async {
    final c = TextEditingController(text: secret ? '' : (station.settings[key] ?? ''));
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: c,
          autofocus: true,
          obscureText: secret,
          keyboardType: kb,
          decoration: InputDecoration(hintText: hint),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Зберегти')),
        ],
      ),
    );
    if (v != null) await station.saveSettings({key: v});
  }

  Widget _tile(BuildContext context, IconData icon, String title, String key,
          {bool secret = false, TextInputType? kb, String? hint}) =>
      ListTile(
        leading: Icon(icon),
        title: Text(title),
        subtitle: Text(
          secret ? ((station.settings[key] ?? '').isEmpty ? 'не задано' : 'задано') : (station.settings[key] ?? '').isEmpty ? '—' : station.settings[key]!,
          style: const TextStyle(color: kMuted),
        ),
        onTap: () => _edit(context, key, title, secret: secret, kb: kb, hint: hint),
      );

  @override
  Widget build(BuildContext context) {
    final s = station.settings;
    return ListView(padding: const EdgeInsets.all(16), children: [
      const SectionTitle('Станція'),
      Card(
        child: ListTile(
          leading: const Icon(Icons.health_and_safety_outlined, color: kAccent),
          title: const Text('Діагностика Bluetooth і хмари'),
          subtitle: const Text('Самоперевірка на станції', style: TextStyle(color: kMuted)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DiagPage(station: station))),
        ),
      ),
      const SizedBox(height: 10),
      Card(
        child: ListTile(
          leading: const Icon(Icons.tune, color: kAccent),
          title: const Text('Усі налаштування станції'),
          subtitle: const Text('Повний список, як у меню станції', style: TextStyle(color: kMuted)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AllSettingsPage(station: station))),
        ),
      ),
      const SectionTitle('Стрілочні індикатори'),
      Card(
        child: Column(children: [
          SwitchListTile(
            secondary: const Icon(Icons.speed),
            title: const Text('Автомасштаб шкали'),
            subtitle: const Text('Шкала підлаштовується під запам\'ятовані мін/макс'),
            value: s['gauge_auto'] != '0',
            onChanged: (v) => station.saveSettings({'gauge_auto': v ? '1' : '0'}),
          ),
          ListTile(
            leading: const Icon(Icons.restart_alt),
            title: const Text('Скинути запам\'ятовані мін/макс'),
            onTap: () async {
              if (await station.command('gauge_reset') && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Мін/макс скинуто')));
              }
            },
          ),
        ]),
      ),
      const SectionTitle('Вигляд шкал'),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'scan', label: Text('Scan'), icon: Icon(Icons.radar)),
              ButtonSegment(value: 'needle', label: Text('Стрілка'), icon: Icon(Icons.speed)),
              ButtonSegment(value: 'arc', label: Text('Дуга'), icon: Icon(Icons.donut_large)),
            ],
            selected: {const {'arc', 'needle'}.contains(s['gauge_style']) ? s['gauge_style']! : 'scan'},
            onSelectionChanged: (v) => station.saveSettings({'gauge_style': v.first}),
          ),
        ),
      ),
      const SectionTitle('Шкала тиску'),
      Card(
        child: Column(children: [
          SwitchListTile(
            secondary: const Icon(Icons.speed),
            title: const Text('Автоматичний діапазон'),
            subtitle: Text(s['gauge_p_mode'] == 'manual'
                ? 'Вручну: ${s['gauge_p_min'] ?? '990'}–${s['gauge_p_max'] ?? '1030'} гПа'
                : 'Шкала за мін/макс тиску'),
            value: s['gauge_p_mode'] != 'manual',
            onChanged: (v) => station.saveSettings({'gauge_p_mode': v ? 'auto' : 'manual'}),
          ),
          if (s['gauge_p_mode'] == 'manual') ...[
            _tile(context, Icons.south, 'Мінімум шкали, гПа', 'gauge_p_min', kb: TextInputType.number, hint: '850…1095'),
            _tile(context, Icons.north, 'Максимум шкали, гПа', 'gauge_p_max', kb: TextInputType.number, hint: '855…1100'),
          ],
          ListTile(
            leading: const Icon(Icons.data_usage),
            title: const Text('Внутрішня дуга: діапазон за'),
            trailing: DropdownButton<String>(
              value: const ['1', '24', '48'].contains(s['gauge_p_span']) ? s['gauge_p_span'] : '24',
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: '1', child: Text('1 год')),
                DropdownMenuItem(value: '24', child: Text('добу')),
                DropdownMenuItem(value: '48', child: Text('2 доби')),
              ],
              onChanged: (v) => station.saveSettings({'gauge_p_span': v!}),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.trending_up),
            title: const Text('Тренд тиску за'),
            trailing: DropdownButton<String>(
              value: const ['1', '2', '3', '6'].contains(s['ptrend_h']) ? s['ptrend_h'] : '3',
              underline: const SizedBox(),
              items: [for (final h in const ['1', '2', '3', '6']) DropdownMenuItem(value: h, child: Text('$h год'))],
              onChanged: (v) => station.saveSettings({'ptrend_h': v!}),
            ),
          ),
        ]),
      ),
      const SectionTitle('Місце та одиниці'),
      Card(
        child: Column(children: [
          _tile(context, Icons.place_outlined, 'Назва місця', 'loc_name'),
          _tile(context, Icons.my_location, 'Широта', 'lat', kb: const TextInputType.numberWithOptions(decimal: true, signed: true)),
          _tile(context, Icons.my_location, 'Довгота', 'lon', kb: const TextInputType.numberWithOptions(decimal: true, signed: true)),
          _tile(context, Icons.terrain, 'Висота над морем, м', 'altitude_m', kb: TextInputType.number),
          ListTile(
            leading: const Icon(Icons.cloud_queue),
            title: const Text('Джерело прогнозу'),
            trailing: DropdownButton<String>(
              value: const ['om_best', 'om_icon', 'om_ecmwf', 'om_gfs', 'metno'].contains(s['wx_provider']) ? s['wx_provider'] : 'om_best',
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 'om_best', child: Text('Open-Meteo (авто)')),
                DropdownMenuItem(value: 'om_icon', child: Text('DWD ICON')),
                DropdownMenuItem(value: 'om_ecmwf', child: Text('ECMWF')),
                DropdownMenuItem(value: 'om_gfs', child: Text('NOAA GFS')),
                DropdownMenuItem(value: 'metno', child: Text('MET Norway')),
              ],
              onChanged: (v) => station.saveSettings({'wx_provider': v!}),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.compress),
            title: const Text('Одиниці тиску'),
            trailing: DropdownButton<String>(
              value: const ['hpa', 'mmhg', 'inhg'].contains((s['pressure_unit'] ?? '').toLowerCase())
                  ? s['pressure_unit']!.toLowerCase()
                  : 'hpa',
              underline: const SizedBox(),
              items: const [
                DropdownMenuItem(value: 'hpa', child: Text('гПа')),
                DropdownMenuItem(value: 'mmhg', child: Text('мм рт. ст.')),
                DropdownMenuItem(value: 'inhg', child: Text('inHg')),
              ],
              onChanged: (v) => station.saveSettings({'pressure_unit': v!}),
            ),
          ),
        ]),
      ),
      const SectionTitle('Хмара (MQTT)'),
      Card(
        child: Column(children: [
          SwitchListTile(
            secondary: const Icon(Icons.cloud_outlined),
            title: const Text('Станція в хмарі'),
            subtitle: const Text('Надсилати дані й приймати команди через брокер'),
            value: s['cloud_enabled'] == '1',
            onChanged: (v) => station.saveSettings({'cloud_enabled': v ? '1' : '0'}),
          ),
          _tile(context, Icons.dns_outlined, 'Сервер', 'cloud_host', hint: 'xxxx.s1.eu.hivemq.cloud'),
          _tile(context, Icons.numbers, 'Порт', 'cloud_port', kb: TextInputType.number),
          _tile(context, Icons.person_outline, 'Логін', 'cloud_user'),
          _tile(context, Icons.key_outlined, 'Пароль', 'cloud_pass', secret: true),
          _tile(context, Icons.badge_outlined, 'ID станції', 'cloud_device_id', hint: 'airstation-pi5'),
        ]),
      ),
      const SectionTitle('Безпека'),
      Card(
        child: Column(children: [
          _tile(context, Icons.pin_outlined, 'PIN станції (4–8 цифр, порожньо — без PIN)', 'remote_pin',
              secret: true, kb: TextInputType.number),
          ListTile(
            leading: const Icon(Icons.phone_android),
            title: const Text('PIN, який пам\'ятає цей телефон'),
            subtitle: Text(station.pin == null ? 'не задано' : 'задано', style: const TextStyle(color: kMuted)),
            onTap: () async {
              final c = TextEditingController();
              final v = await showDialog<String>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('PIN для цього телефона'),
                  content: TextField(controller: c, obscureText: true, keyboardType: TextInputType.number, autofocus: true),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Зберегти')),
                  ],
                ),
              );
              if (v == null) return;
              final p = await SharedPreferences.getInstance();
              await p.setString('pin', v);
              station.pin = v.isEmpty ? null : v;
              if (v.isNotEmpty) await station.request('auth', {'pin': v}).catchError((_) => <String, dynamic>{});
            },
          ),
          _tile(context, Icons.bluetooth, 'Bluetooth-ім\'я станції', 'ble_name'),
        ]),
      ),
      const SectionTitle('Додаток на цьому телефоні'),
      const AppSettingsCard(),
      const SizedBox(height: 24),
      OutlinedButton.icon(
        onPressed: () {
          Navigator.of(context).popUntil((r) => r.isFirst);
          station.disconnect();
        },
        icon: const Icon(Icons.logout),
        label: const Text('Відключитися від станції'),
      ),
    ]);
  }
}
