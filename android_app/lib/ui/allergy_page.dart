import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/allergy.dart';
import '../station.dart';
import 'chart.dart';
import 'common.dart';

/// «Пил і алергія»: ризик для алергіків, порада, пил у кімнаті (станція), якість повітря й пилок надворі.
class AllergyPage extends StatefulWidget {
  const AllergyPage({super.key, required this.station, this.outdoor});
  final Station station;

  /// Для тестів/демо: готові дані надворі (інакше — з Open-Meteo через AllergySync).
  final OutdoorAir? outdoor;
  @override
  State<AllergyPage> createState() => _AllergyPageState();
}

class _AllergyPageState extends State<AllergyPage> {
  OutdoorAir? _out;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    setState(() => _busy = true);
    _out = widget.outdoor ?? await AllergySync.outdoor(force: force);
    if (mounted) setState(() => _busy = false);
  }

  static const _lvlColors = [kMuted, kGood, kWarn, Color(0xFFFB923C), kBad];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Пил і алергія')),
      body: ListenableBuilder(
        listenable: widget.station,
        builder: (context, _) {
          final s = ((widget.station.state?['sensors'] as Map?) ?? {}).cast<String, dynamic>();
          final out = _out;
          final r = AllergySync.risk(s, out);
          final pts = widget.station.day['pm2_5'] ?? const <List<double>>[];
          final m = metricByKey('pm2_5');
          return RefreshIndicator(
            onRefresh: () => _load(force: true),
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Card(
                  color: _lvlColors[max(1, r)].withValues(alpha: 0.14),
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(const ['😌', '😌', '🙂', '🤧', '😷'][r], style: const TextStyle(fontSize: 30)),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'Ризик для алергіків: ${riskNames[r]}',
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w700,
                                  color: _lvlColors[max(1, r)],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(AllergySync.advice(s, out), style: const TextStyle(height: 1.35)),
                      ],
                    ),
                  ),
                ),
                const SectionTitle('Пил у кімнаті (станція)'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            for (final (k, l) in const [
                              ('pm1_0', 'PM1'),
                              ('pm2_5', 'PM2.5'),
                              ('pm4_0', 'PM4'),
                              ('pm10', 'PM10'),
                            ])
                              Expanded(
                                child: Column(
                                  children: [
                                    Text(l, style: const TextStyle(color: kMuted, fontSize: 12)),
                                    Text(
                                      s[k] is num ? (s[k] as num).toStringAsFixed((s[k] as num) < 10 ? 1 : 0) : '—',
                                      style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                        color: s[k] is num
                                            ? normColors[(normLevel(k, s[k] as num) ?? 0).clamp(0, 2)]
                                            : kMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        if (pts.length >= 2 && m != null) ...[
                          const SizedBox(height: 12),
                          SizedBox(height: 150, child: LineChart(series: [Series(m, pts, m.line)])),
                        ],
                        const SizedBox(height: 6),
                        const Text(
                          'мкг/м³. PM2.5 — найдрібніший пил, що проникає глибоко в легені; норма до 12, погано від 35.',
                          style: TextStyle(color: kMuted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
                const SectionTitle('Надворі'),
                if (_busy && out == null)
                  const Center(
                    child: Padding(padding: EdgeInsets.all(20), child: CircularProgressIndicator()),
                  )
                else if (out == null)
                  const Card(
                    child: ListTile(
                      leading: Icon(Icons.cloud_off, color: kMuted),
                      title: Text('Немає даних'),
                      subtitle: Text('Потрібен інтернет і координати станції (Меню → Погода).'),
                    ),
                  )
                else ...[
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.air, color: kAccent),
                      title: Text(
                        out.aqi == null
                            ? 'Якість повітря: немає даних'
                            : 'Якість повітря: ${OutdoorAir.aqiNames[OutdoorAir.aqiLevel(out.aqi!)]}',
                      ),
                      subtitle: Text(
                        [
                          if (out.aqi != null) 'Європейський індекс ${out.aqi!.round()}',
                          if (out.pm25 != null) 'PM2.5 ${out.pm25!.toStringAsFixed(0)}',
                          if (out.pm10 != null) 'PM10 ${out.pm10!.toStringAsFixed(0)}',
                          if (out.dust != null && out.dust! > 5) 'пил пустель ${out.dust!.round()}',
                        ].join(' · '),
                      ),
                    ),
                  ),
                  const SectionTitle('Пилок (зерен/м³, зараз → пік за добу)'),
                  if (!out.hasPollen)
                    const Card(
                      child: ListTile(
                        title: Text('Немає даних про пилок'),
                        subtitle: Text('Прогноз пилку (CAMS) є лише для Європи.'),
                      ),
                    )
                  else
                    Card(
                      child: Column(
                        children: [
                          for (final p in [
                            ...out.pollen,
                          ]..sort((a, b) => max(b.value, b.peak ?? 0).compareTo(max(a.value, a.peak ?? 0))))
                            ListTile(
                              dense: true,
                              leading: Text(p.icon, style: const TextStyle(fontSize: 22)),
                              title: Text(p.name),
                              subtitle: ClipRRect(
                                borderRadius: BorderRadius.circular(3),
                                child: LinearProgressIndicator(
                                  value: p.peakLevel / 4,
                                  minHeight: 5,
                                  color: _lvlColors[p.peakLevel],
                                  backgroundColor: const Color(0x22FFFFFF),
                                ),
                              ),
                              trailing: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    pollenLevelNames[p.peakLevel],
                                    style: TextStyle(color: _lvlColors[p.peakLevel], fontWeight: FontWeight.w600),
                                  ),
                                  Text(
                                    '${p.value.round()}${p.peak != null ? ' → ${p.peak!.round()}' : ''}',
                                    style: const TextStyle(color: kMuted, fontSize: 11),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
                const SizedBox(height: 12),
                const Text(
                  'Пил у кімнаті — з датчика станції. Надворі — Open-Meteo (модель CAMS) для координат станції, '
                  'оновлення щогодини. Рівні пилку: дерева й трави 10 / 50 / 200 зерен/м³, полин і амброзія — 5 / 20 / 50. '
                  'Це орієнтир, не медична порада.',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
