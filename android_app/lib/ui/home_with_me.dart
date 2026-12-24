import 'package:material_ui/material_ui.dart';

import '../services/here_weather.dart';
import '../services/rooms.dart';
import '../services/tag_store.dart';
import '../services/whereabouts.dart' show Whereabouts;
import '../services/with_me_view.dart';
import '../station.dart';
import 'common.dart';
import 'home_house.dart' show CapsRow, WxPicture, capsOf, houseWorst, roomIn;
import 'metric_help.dart';
import 'room_cards.dart' show openRooms;
import 'simple_pages.dart' show deg;
import 'tags_pages.dart' show openTag;

/// Головна, коли людина не вдома з брелоком: зверху «Зі мною» — брелок великим (температура, висновок про
/// повітря, вологість, тиск), під ним погода там, де телефон, і дім одним рядком (тап — усі кімнати).

const _grey = Color(0xFF5E6B80);
const _old = Color(0xFF7F8CA3);

String _two(int v) => v.toString().padLeft(2, '0');

/// «11:00» сьогодні, інакше «23.12 11:00».
String _hm(int ts, DateTime now) {
  final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
  final hm = '${_two(d.hour)}:${_two(d.minute)}';
  return d.year == now.year && d.month == now.month && d.day == now.day ? hm : '${_two(d.day)}.${_two(d.month)} $hm';
}

/// Брелок «Зі мною» великою карткою.
class WithMeCard extends StatelessWidget {
  const WithMeCard({super.key, required this.station, required this.view, required this.now});
  final Station station;
  final WithMeView view;
  final DateTime now;

  static IconData airIcon(String key) => switch (key) {
    'co2' => Icons.co2,
    'pm2_5' => Icons.grain,
    'voc_index' => Icons.air,
    _ => Icons.eco_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final m = view;
    final fresh = m.freshAt(now.millisecondsSinceEpoch ~/ 1000);
    final v = m.vals;
    final t = v['temperature'], h = v['humidity'], p = v['pressure'];
    final a = m.air;
    final c = a == null ? kMuted : normColors[a.level.clamp(0, 2)];
    final caps = capsOf(v.keys);
    final known = TagStore.tags.value.any((x) => x.mac == m.mac);
    final big = t != null ? deg(t) : (h != null ? '${h.round()}%' : (p != null ? '${p.round()}' : '—'));
    final metric = a == null ? null : metricByKey(a.key);
    final details = [
      if (m.iaq != null) 'якість ${m.iaq}',
      if (m.estimate) 'оцінка телефона',
      if (m.cal != null && m.iaq != null) 'калібрування ${m.cal}%',
    ];
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: kGood.withValues(alpha: fresh ? 0.45 : 0.15)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: known ? () => openTag(context, station, m.mac) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.key, size: 17, color: fresh ? kGood : _grey, semanticLabel: 'брелок'),
                  const SizedBox(width: 6),
                  const Text('Зі мною', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  const SizedBox(width: 8),
                  // у фоні телефон читає брелок раз на ~15 хв — тому час, а не «щойно»
                  Expanded(
                    child: Text(
                      fresh ? 'оновлено ${_hm(m.ts, now)}' : 'дані о ${_hm(m.ts, now)}',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: fresh ? kMuted : kWarn, fontSize: 12),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                children: [
                  Text(big, style: TextStyle(fontSize: 42, height: 1.1, color: fresh ? null : _old)),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (a != null)
                          Row(
                            children: [
                              Icon(airIcon(a.key), size: 18, color: fresh ? c : _old),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  a.text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: fresh ? c : _old,
                                  ),
                                ),
                              ),
                              if (metric != null && a.level > 0)
                                InkResponse(
                                  onTap: () => showMetricInfo(context, metric, a.v),
                                  radius: 18,
                                  child: Padding(
                                    padding: const EdgeInsets.all(4),
                                    child: Icon(Icons.info_outline, size: 16, color: c),
                                  ),
                                ),
                            ],
                          )
                        else if (m.warming)
                          const Text('Повітря: датчик гріється', style: TextStyle(color: kMuted, fontSize: 13)),
                        if (details.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              details.join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: kMuted, fontSize: 12),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              DefaultTextStyle.merge(
                style: TextStyle(color: fresh ? kMuted : _old, fontSize: 13),
                child: Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (h != null && t != null) _iconText(Icons.water_drop_outlined, '${h.round()}%'),
                    if (p != null && (t != null || h != null)) _iconText(Icons.speed, '${p.round()} гПа'),
                    if (m.name.isNotEmpty) _iconText(Icons.sell_outlined, m.name),
                    if (caps.isNotEmpty) CapsRow(caps, on: fresh),
                  ],
                ),
              ),
              const _HereLine(),
            ],
          ),
        ),
      ),
    );
  }

  static Widget _iconText(IconData i, String t) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(i, size: 14, color: kMuted),
      const SizedBox(width: 4),
      Text(t),
    ],
  );
}

/// «Погода тут: 4°, відчувається як 1°» — там, де телефон. Без дозволу на місце — кнопка дозволити.
class _HereLine extends StatelessWidget {
  const _HereLine();

  @override
  Widget build(BuildContext context) {
    final w = HereWeather.now.value;
    if (w == null) {
      if (!HereWeather.noPlace.value) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () async {
            await Whereabouts.askLocation();
            await HereWeather.refresh();
          },
          child: const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Icon(Icons.location_off_outlined, size: 16, color: kMuted),
                SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'Погода тут — дозвольте доступ до місця',
                    style: TextStyle(color: kAccent, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final f = w.feels;
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.only(top: 8),
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: Color(0x14FFFFFF)))),
      child: Row(
        children: [
          WxPicture(code: w.code, night: w.night, size: 30),
          const SizedBox(width: 10),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  const TextSpan(text: 'Погода тут: ', style: TextStyle(fontWeight: FontWeight.w600)),
                  // цілими: −0.3 не має стати «−0°»
                  TextSpan(text: deg(w.t.round(), dig: 0)),
                  if (f != null)
                    TextSpan(
                      text: ', відчувається як ${deg(f.round(), dig: 0)}',
                      style: TextStyle(color: f < 9 ? const Color(0xFF60A5FA) : kMuted),
                    ),
                ],
              ),
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// Дім одним рядком, поки людина не вдома: найважливіше — кімната поза нормою — або «усе добре».
/// Тап — усі кімнати.
class HouseAwayLine extends StatelessWidget {
  const HouseAwayLine({super.key, required this.station, required this.rooms});
  final Station station;
  final List<Room> rooms;

  /// (рівень 0…2, null — даних немає; що сказати).
  static (int?, String) summary(List<Room> rooms) {
    final home = [
      for (final r in rooms)
        if (!r.carry) r,
    ];
    if (home.isEmpty) return (null, 'кімнат ще немає');
    final live = home.where((r) => r.anyFresh).toList();
    if (live.isEmpty) return (null, 'датчики зараз не на зв’язку');
    final bad = <(int, Room, String)>[
      for (final r in live)
        if (houseWorst(r) case final w? when w.$1 > 0) (w.$1, r, w.$2),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    if (bad.isEmpty) {
      final ts = [
        for (final r in live)
          if (!r.outdoor && r.best['temperature'] != null) r.best['temperature']!.$1,
      ];
      if (ts.isEmpty) return (0, 'усе добре');
      ts.sort();
      final a = ts.first.round(), b = ts.last.round();
      return (0, 'усе добре · ${a == b ? '$a°' : '$a–$b°'}');
    }
    final (l, r, k) = bad.first;
    return (l, '${what(r, k)}${bad.length > 1 ? ' · і ще ${bad.length - 1}' : ''}');
  }

  /// «у спальні сухо, 28%», «на кухні задушливо, CO₂ 1450».
  static String what(Room r, String k) {
    final v = r.best[k]!.$1;
    final at = roomIn(r);
    return switch (k) {
      'humidity' when v < 30 => '$at сухо, ${v.round()}%',
      'humidity' => '$at волого, ${v.round()}%',
      'temperature' when v < 19 => '$at прохолодно, ${deg(v)}',
      'temperature' => '$at жарко, ${deg(v)}',
      'co2' => '$at задушливо, CO₂ ${v.round()}',
      'voc_index' => '$at запахи, VOC ${v.round()}',
      'pm2_5' || 'pm10' => '$at пил, ${v.round()} мкг/м³',
      'iaq' => '$at погане повітря',
      _ => '$at ${metricByKey(k)?.label.toLowerCase() ?? k} поза нормою',
    };
  }

  @override
  Widget build(BuildContext context) {
    final (l, text) = summary(rooms);
    final c = l == null ? kMuted : normColors[l.clamp(0, 2)];
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => openRooms(context, station),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
          child: Row(
            children: [
              Icon(Icons.home_outlined, color: l == null ? _grey : c),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'Вдома: ', style: TextStyle(fontWeight: FontWeight.w600)),
                      TextSpan(
                        text: text,
                        style: TextStyle(color: (l ?? 0) > 0 ? c : kMuted, fontWeight: (l ?? 0) > 0 ? FontWeight.w500 : null),
                      ),
                    ],
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
              ),
              const Icon(Icons.chevron_right, color: kMuted),
            ],
          ),
        ),
      ),
    );
  }
}
