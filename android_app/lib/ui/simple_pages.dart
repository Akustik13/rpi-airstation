import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/app_mode.dart';
import '../services/feels.dart';
import '../services/tag_store.dart';
import '../services/weather_widget.dart';
import '../station.dart';
import 'common.dart';

/// «Простий режим» (дизайн «Амбієнт», як на станції 7.13): вкладки Повітря · Кімнати · Погода ·
/// Фоторамка · Ще. Колір фону показує стан повітря або погоду; головне — словами, деталі — дотиком.

const _green = Color(0xFF3DDC97), _yellow = Color(0xFFF5C445), _orange = Color(0xFFFF8A3D);
const _white = Color(0xFFEEF2FA);

Color lvlColor(int l) => switch (l) { 0 => _green, 1 => _yellow, _ => _orange };

/// Рівень показника: 0 добре, 1 увага, 2 погано (ті самі межі, що на станції).
int lvlOf(String key, num? v) {
  if (v == null) return 0;
  if (key == 'humidity') return (v < 30 || v > 65) ? 1 : 0;
  const th = {'co2': (800, 1200), 'voc_index': (150, 250), 'pm2_5': (15, 25), 'pm10': (45, 75), 'nox_index': (100, 200)};
  final t = th[key];
  if (t == null) return 0;
  return v < t.$1 ? 0 : (v < t.$2 ? 1 : 2);
}

/// (рівень, заголовок, пояснення, порада) — як вердикт на станції.
(int, String, String, String) airVerdict(Map<String, dynamic> s) {
  num? g(String k) => s[k] as num?;
  final c = <(int, int, String, String, String)>[];
  final co2 = g('co2'), pm = g('pm2_5'), voc = g('voc_index'), hum = g('humidity');
  final lc = lvlOf('co2', co2);
  if (lc > 0) {
    c.add((lc, 3, lc == 2 ? 'Задушливо' : 'Трохи задушливо', 'CO₂ ${co2!.round()} ppm.',
        lc == 2 ? 'Відкрийте вікно на 5–10 хв.' : 'Варто провітрити.'));
  }
  final lp = lvlOf('pm2_5', pm);
  if (lp > 0) c.add((lp, 2, 'Пил у повітрі', 'PM2.5 ${pm!.round()} мкг/м³.', 'Зачиніть вікна, увімкніть очищувач.'));
  final lv = lvlOf('voc_index', voc);
  if (lv > 0) c.add((lv, 1, 'Є запахи', 'Леткі речовини вище норми.', 'Провітріть кімнату.'));
  if (hum != null && hum < 30) c.add((1, 0, 'Сухо', 'Вологість ${hum.round()}%.', 'Увімкніть зволожувач.'));
  if (hum != null && hum > 65) c.add((1, 0, 'Волого', 'Вологість ${hum.round()}%.', 'Провітріть, щоб не було цвілі.'));
  if (c.isEmpty) return (0, 'Повітря чисте', 'Усе в нормі.', '');
  c.sort((a, b) => a.$1 != b.$1 ? b.$1 - a.$1 : b.$2 - a.$2);
  return (c.first.$1, c.first.$3, c.first.$4, c.first.$5);
}

String deg(num? v, {int dig = 1, bool sign = false}) {
  if (v == null) return '—';
  final s = sign && v > 0 ? '+${v.toStringAsFixed(dig)}' : v.toStringAsFixed(dig);
  return '${s.replaceFirst('-', '−')}°';
}

const _mon = ['січня', 'лютого', 'березня', 'квітня', 'травня', 'червня', 'липня', 'серпня', 'вересня', 'жовтня',
  'листопада', 'грудня'];
const _wd = ['Понеділок', 'Вівторок', 'Середа', 'Четвер', 'Пʼятниця', 'Субота', 'Неділя'];
String dateLine(DateTime d) => '${_wd[d.weekday - 1]}, ${d.day} ${_mon[d.month - 1]}';

/// Фон: градієнт згори вниз і м'яке світіння праворуч угорі.
class AmbBackground extends StatelessWidget {
  const AmbBackground({super.key, required this.top, required this.bottom, required this.glow, required this.child});
  final Color top, bottom, glow;
  final Widget child;
  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 600),
        decoration: BoxDecoration(
          gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomCenter, colors: [top, bottom]),
        ),
        child: Stack(children: [
          Positioned(
            right: -140,
            top: -120,
            child: Container(
              width: 420,
              height: 420,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [glow.withValues(alpha: 0.25), glow.withValues(alpha: 0)]),
              ),
            ),
          ),
          Positioned.fill(child: child),
        ]),
      );
}

/// Напівпрозора «скляна» картка.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.padding = const EdgeInsets.all(14), this.color, this.onTap});
  final Widget child;
  final EdgeInsets padding;
  final Color? color;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: color ?? Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
      );
}

class _Chip extends StatelessWidget {
  const _Chip(this.label, this.value, {this.color, this.onTap});
  final String label, value;
  final Color? color;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Material(
        color: Colors.white.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: '$label ', style: const TextStyle(color: Color(0xCCFFFFFF))),
              TextSpan(text: value, style: TextStyle(fontWeight: FontWeight.w600, color: color ?? _white)),
            ]), style: const TextStyle(fontSize: 13.5)),
          ),
        ),
      );
}

Widget _lab(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(2, 18, 2, 8),
      child: Text(t.toUpperCase(),
          style: const TextStyle(fontSize: 12, letterSpacing: 1, color: Color(0x88FFFFFF))),
    );

/// Мітка «Надворі» з телефона/станції (або null).
TagView? outdoorTag(Station st) {
  for (final v in TagStore.views(st)) {
    if ((v.outdoor || v.kind == 'outdoor') && v.vals['temperature'] != null && !v.stale) return v;
  }
  return null;
}

/// Кімнатні мітки (без «Надворі» й брелоків).
List<TagView> roomTags(Station st) =>
    [for (final v in TagStore.views(st)) if (!v.outdoor && !v.carry && v.kind == 'room' && v.group != 'З собою') v];

String roomName(TagView v) => v.group.isNotEmpty ? v.group : v.title;

/// Примітка для кімнати: (текст, колір) або ('', null).
(String, Color?) roomNote(TagView v) {
  if (v.stale) return ('немає зв\'язку', kMuted);
  final co2 = v.vals['co2'] as num?, h = v.vals['humidity'] as num?;
  if (lvlOf('co2', co2) > 0) return ('задушливо', lvlColor(lvlOf('co2', co2)));
  if (h != null && h < 30) return ('сухо', _yellow);
  if (h != null && h > 65) return ('волого', _yellow);
  return ('', null);
}

/// Рівні повітря за добу (24 погодинні клітинки) зі station.day; null — немає даних.
List<int?> dayLevels(Station st) {
  final now = DateTime.now().millisecondsSinceEpoch / 1000, t0 = now - 24 * 3600;
  final out = List<int?>.filled(24, null);
  for (final k in ['co2', 'pm2_5', 'voc_index']) {
    for (final p in st.day[k] ?? const <List<double>>[]) {
      if (p.length < 2) continue;
      final i = ((p[0] - t0) / 3600).floor();
      if (i < 0 || i > 23) continue;
      final l = lvlOf(k, p[1]);
      out[i] = out[i] == null ? l : max(out[i]!, l);
    }
  }
  return out;
}

// ═══════════════════════════════ Повітря ═══════════════════════════════
class SimpleAirPage extends StatelessWidget {
  const SimpleAirPage({super.key, required this.station, required this.onChart, required this.onRooms});
  final Station station;
  final ValueChanged<String> onChart;
  final VoidCallback onRooms;

  @override
  Widget build(BuildContext context) {
    final st = station;
    final s = (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final (lvl, head, l1, l2) = airVerdict(s);
    final (top, glow) = switch (lvl) {
      0 => (const Color(0xFF11493B), _green),
      1 => (const Color(0xFF4A3F14), _yellow),
      _ => (const Color(0xFF4A2412), _orange),
    };
    final sub = lvl == 0 ? const Color(0xFFCFE7DF) : const Color(0xFFE6D3C4);
    final t = s['temperature'] as num?, h = s['humidity'] as num?;
    final room = st.settings['station_room']?.trim().isNotEmpty == true ? st.settings['station_room']! : 'Вдома';
    final out = outdoorTag(st);
    final so = (st.state?['outdoor'] as Map?)?.cast<String, dynamic>();
    final ot = out?.vals['temperature'] as num? ?? so?['temperature'] as num?;
    final oh = out?.vals['humidity'] as num? ?? so?['humidity'] as num?;
    final of = feelsLike(ot, oh, windKmh: OutdoorWind.now.value);
    final rooms = roomTags(st);
    final lv = dayLevels(st);
    num? g(String k) => s[k] as num?;
    Color? c(String k) => lvlOf(k, g(k)) > 0 ? lvlColor(lvlOf(k, g(k))) : null;
    return AmbBackground(
      top: top,
      bottom: const Color(0xFF0A1620),
      glow: glow,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Row(children: [
            Text(room, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17)),
            const Spacer(),
            Text(dateLine(DateTime.now()), style: TextStyle(color: sub.withValues(alpha: 0.8))),
          ]),
          const SizedBox(height: 22),
          Text(head, style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w700, height: 1.1)),
          InkWell(
            onTap: () => onChart('temperature'),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(deg(t), style: const TextStyle(fontSize: 82, fontWeight: FontWeight.w200, height: 1.05, letterSpacing: -3)),
              const SizedBox(width: 12),
              Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Text(h == null ? '' : 'вологість ${h.round()}%', style: TextStyle(color: sub, height: 1.4)),
              ),
            ]),
          ),
          Text([l1, l2].where((e) => e.isNotEmpty).join(' '), style: TextStyle(color: sub, fontSize: 15, height: 1.45)),
          const SizedBox(height: 14),
          Wrap(spacing: 6, runSpacing: 6, children: [
            _Chip('CO₂', g('co2')?.round().toString() ?? '—', color: c('co2'), onTap: () => onChart('co2')),
            _Chip('Пил', g('pm2_5')?.round().toString() ?? '—', color: c('pm2_5'), onTap: () => onChart('pm2_5')),
            _Chip('VOC', g('voc_index')?.round().toString() ?? '—', color: c('voc_index'), onTap: () => onChart('voc_index')),
            if (g('pressure') != null) _Chip('Тиск', g('pressure')!.round().toString(), onTap: () => onChart('pressure')),
          ]),
          if (ot != null) ...[
            _lab(out != null ? 'Надворі · мітка «${out.title}»' : 'Надворі'),
            Glass(
              child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(deg(ot), style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w300)),
                const SizedBox(width: 12),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text([if (oh != null) '${oh.round()}%', if (of != null) 'відчувається як ${deg(of, dig: 0)}'].join(' · '),
                      style: TextStyle(color: sub)),
                ),
              ]),
            ),
          ],
          _lab('За добу'),
          Glass(
            onTap: () => onChart('co2'),
            child: Column(children: [
              SizedBox(
                height: 10,
                child: Row(children: [
                  for (var i = 0; i < lv.length; i++)
                    Expanded(
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 1),
                        decoration: BoxDecoration(
                            color: lv[i] == null ? Colors.white12 : lvlColor(lv[i]!), borderRadius: BorderRadius.circular(2)),
                      ),
                    ),
                ]),
              ),
              const SizedBox(height: 6),
              Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                for (final k in [24, 18, 12, 6])
                  Text('${DateTime.now().subtract(Duration(hours: k)).hour.toString().padLeft(2, '0')}:00',
                      style: const TextStyle(fontSize: 11, color: Color(0x99FFFFFF))),
                const Text('зараз', style: TextStyle(fontSize: 11, color: Color(0x99FFFFFF))),
              ]),
            ]),
          ),
          if (rooms.isNotEmpty) ...[
            _lab('Кімнати'),
            Glass(
              onTap: onRooms,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Column(children: [
                for (final (i, v) in rooms.take(5).indexed)
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    decoration: BoxDecoration(
                        border: i == 0 ? null : const Border(top: BorderSide(color: Color(0x14FFFFFF)))),
                    child: Row(children: [
                      Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(shape: BoxShape.circle, color: roomNote(v).$2 ?? _green)),
                      const SizedBox(width: 10),
                      Expanded(child: Text(roomName(v), style: const TextStyle(fontSize: 15))),
                      Text(roomNote(v).$1, style: TextStyle(fontSize: 13, color: roomNote(v).$2 ?? kMuted)),
                      SizedBox(
                        width: 64,
                        child: Text(deg(v.vals['temperature'] as num?),
                            textAlign: TextAlign.right, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                      ),
                    ]),
                  ),
              ]),
            ),
          ],
        ],
      ),
    );
  }
}

// ═══════════════════════════════ Кімнати ═══════════════════════════════
class SimpleRoomsPage extends StatelessWidget {
  const SimpleRoomsPage({super.key, required this.station, required this.onTag, required this.onChart});
  final Station station;
  final ValueChanged<TagView> onTag;
  final ValueChanged<String> onChart;

  @override
  Widget build(BuildContext context) {
    final st = station;
    final s = (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final tiles = <Widget>[];
    final notes = <(String, String, Color)>[];
    if (AppMode.hasStation(st) && s['temperature'] != null) {
      final (lvl, head, _, tip) = airVerdict(s);
      final nm = st.settings['station_room']?.trim().isNotEmpty == true ? st.settings['station_room']! : 'Станція';
      if (lvl > 0) notes.add((nm, tip.isEmpty ? head : tip, lvlColor(lvl)));
      tiles.add(_RoomTile(nm, 'станція', s['temperature'] as num?, s['humidity'] as num?,
          lvl == 0 ? 'Усе добре' : head, lvl == 0 ? null : lvlColor(lvl), false, () => onChart('temperature')));
    }
    for (final v in TagStore.views(st)) {
      if (v.outdoor || v.kind == 'outdoor' || v.carry || v.kind == 'carry' || v.group == 'З собою') continue;
      final (n, c) = roomNote(v);
      if (n.isNotEmpty && !v.stale) {
        notes.add((roomName(v), n == 'сухо' ? 'сухо, увімкніть зволожувач' : (n == 'задушливо' ? 'відкрийте вікно' : n), c!));
      }
      tiles.add(_RoomTile(roomName(v), v.carry ? 'з собою' : 'мітка', v.vals['temperature'] as num?,
          v.vals['humidity'] as num?, n.isEmpty ? 'Усе добре' : n, c, v.stale, () => onTag(v)));
    }
    return AmbBackground(
      top: const Color(0xFF24303A),
      bottom: const Color(0xFF0B1119),
      glow: const Color(0xFF8FA8C0),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text(notes.isEmpty ? 'Усе добре в усіх кімнатах' : '${notes.length} ${notes.length == 1 ? 'кімната потребує' : 'кімнати потребують'} уваги',
              style: const TextStyle(color: Color(0xAAFFFFFF))),
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            Glass(
              color: _orange.withValues(alpha: 0.14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                for (final (r, n, c) in notes)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Text.rich(TextSpan(children: [
                      TextSpan(text: '$r: ', style: TextStyle(color: c, fontWeight: FontWeight.w700)),
                      TextSpan(text: n),
                    ])),
                  ),
              ]),
            ),
          ],
          const SizedBox(height: 12),
          if (tiles.isEmpty)
            const Glass(child: Text('Кімнат ще немає: додайте мітку в «Ще» → «Мітки».'))
          else
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.15,
              children: tiles,
            ),
        ],
      ),
    );
  }
}

class _RoomTile extends StatelessWidget {
  const _RoomTile(this.name, this.kind, this.t, this.h, this.note, this.color, this.stale, this.onTap);
  final String name, kind, note;
  final num? t, h;
  final Color? color;
  final bool stale;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final bad = color == _orange;
    return Opacity(
      opacity: stale ? 0.5 : 1,
      child: Material(
        color: color != null && !stale ? color!.withValues(alpha: 0.15) : Colors.white.withValues(alpha: 0.07),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: bad ? BorderSide(color: color!.withValues(alpha: 0.7), width: 1.5) : BorderSide.none),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(shape: BoxShape.circle, color: stale ? kMuted : (color ?? _green))),
                const SizedBox(width: 7),
                Expanded(
                    child: Text(name,
                        maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
              ]),
              Padding(
                padding: const EdgeInsets.only(left: 15),
                child: Text(kind, style: const TextStyle(fontSize: 11, color: Color(0x66FFFFFF))),
              ),
              const Spacer(),
              Text.rich(TextSpan(children: [
                TextSpan(text: deg(t), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w300)),
                if (h != null) TextSpan(text: '  ${h!.round()}%', style: const TextStyle(fontSize: 14, color: Color(0x99FFFFFF))),
              ])),
              Text(stale ? 'немає зв\'язку' : note,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: stale ? kMuted : (color ?? const Color(0x99FFFFFF)))),
            ]),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════ Погода ═══════════════════════════════
class SimpleWeatherPage extends StatefulWidget {
  const SimpleWeatherPage({super.key, required this.station});
  final Station station;
  @override
  State<SimpleWeatherPage> createState() => _SimpleWeatherPageState();
}

/// Прогноз для демо (без інтернету) — щоб було видно, як виглядає сторінка.
Forecast _demoForecast() {
  final now = DateTime.now(), h0 = DateTime(now.year, now.month, now.day, now.hour);
  final d0 = DateTime(now.year, now.month, now.day);
  return Forecast(
    t: -2.6,
    h: 81,
    code: 3,
    wind: 14,
    sunrise: d0.add(const Duration(hours: 8, minutes: 17)),
    sunset: d0.add(const Duration(hours: 16, minutes: 28)),
    hours: [for (var i = 0; i < 27; i++) (h0.add(Duration(hours: i)), -2.6 + 2.4 * sin((i - 2) / 24 * 2 * pi) - i * 0.05, i > 14 ? 40 : 5)],
    days: const [(3, -5.0, -1.0, 10), (71, -4.0, 0.0, 60), (2, -6.0, 1.0, 5), (61, 1.0, 5.0, 70), (0, -3.0, 3.0, 0)],
    dates: [for (var i = 0; i < 5; i++) d0.add(Duration(days: i))],
    at: now,
  );
}

class _SimpleWeatherPageState extends State<SimpleWeatherPage> {
  Forecast? _fc;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool force = false}) async {
    try {
      final f = await WeatherSync.forecast(force: force) ?? (widget.station.isDemo ? _demoForecast() : null);
      if (mounted) setState(() => _fc = f ?? _fc);
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  bool _night(DateTime t) {
    final r = _fc?.sunrise, s = _fc?.sunset;
    if (r == null || s == null) return t.hour < 7 || t.hour >= 18;
    final m = t.hour * 60 + t.minute;
    return m < r.hour * 60 + r.minute || m >= s.hour * 60 + s.minute;
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final fc = _fc;
    final now = DateTime.now();
    final night = _night(now);
    final code = fc?.code;
    final clear = code == null || code <= 2;
    final (top, bottom, glow) = night
        ? (clear ? (const Color(0xFF22346C), const Color(0xFF0A1024), const Color(0xFF8FA8FF))
            : (const Color(0xFF2A3246), const Color(0xFF0C0F16), const Color(0xFF7884A0)))
        : (clear ? (const Color(0xFF3C7BC8), const Color(0xFF173B6E), const Color(0xFFFFE3A0))
            : (const Color(0xFF4A607C), const Color(0xFF222E40), const Color(0xFFC8D6E8)));
    final tag = outdoorTag(st);
    final so = (st.state?['outdoor'] as Map?)?.cast<String, dynamic>();
    final t = tag?.vals['temperature'] as num? ?? so?['temperature'] as num? ?? fc?.t;
    final h = tag?.vals['humidity'] as num? ?? so?['humidity'] as num? ?? fc?.h;
    final feels = feelsLike(t, h, windKmh: fc?.wind);
    final (_, wtxt) = WeatherSync.wmo(code);
    final s = (st.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final hours = [
      for (final e in fc?.hours ?? const <(DateTime, double, int?)>[])
        if (!e.$1.isBefore(now.subtract(const Duration(minutes: 30)))) e
    ];
    final h3 = [for (var i = 0; i < hours.length && i < 24; i += 3) hours[i]];
    final sub = Colors.white.withValues(alpha: 0.75);
    return AmbBackground(
      top: top,
      bottom: bottom,
      glow: glow,
      child: RefreshIndicator(
        onRefresh: () => _load(force: true),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          children: [
            Text.rich(TextSpan(children: [
              const TextSpan(text: 'Надворі', style: TextStyle(fontWeight: FontWeight.w700)),
              TextSpan(
                  text: tag != null ? ' · мітка «${tag.title}»' : (so != null ? ' · датчик станції' : ' · прогноз'),
                  style: TextStyle(color: sub)),
            ])),
            const SizedBox(height: 18),
            Center(
              child: Column(children: [
                Text(deg(t, sign: true),
                    style: const TextStyle(fontSize: 84, fontWeight: FontWeight.w200, height: 1, letterSpacing: -3)),
                const SizedBox(height: 4),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  _WxIcon(code: code, night: night, size: 28),
                  const SizedBox(width: 8),
                  Text(wtxt.isEmpty ? (_loading ? 'Завантажую прогноз…' : 'Немає прогнозу') : wtxt,
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                ]),
                const SizedBox(height: 4),
                Text(
                    [
                      if (feels != null) 'відчувається як ${deg(feels, dig: 0)}',
                      if (fc != null && fc.days.length > 1 && fc.days[1].$2 != null) 'вночі до ${deg(fc.days[1].$2, dig: 0)}',
                    ].join(' · '),
                    style: TextStyle(color: sub)),
              ]),
            ),
            const SizedBox(height: 14),
            Wrap(alignment: WrapAlignment.center, spacing: 6, runSpacing: 6, children: [
              if (h != null) _Chip('Вологість', '${h.round()}%'),
              if (fc?.wind != null) _Chip('Вітер', '${(fc!.wind! / 3.6).round()} м/с'),
              if (s['pressure'] != null) _Chip('Тиск', '${(s['pressure'] as num).round()}'),
            ]),
            if (s['temperature'] != null) ...[
              _lab('Вдома'),
              Glass(
                child: Row(children: [
                  const Icon(Icons.home_outlined, size: 20, color: Color(0xBBFFFFFF)),
                  const SizedBox(width: 10),
                  Text(deg(s['temperature'] as num?), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w300)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                        [
                          if (s['humidity'] != null) '${(s['humidity'] as num).round()}%',
                          airVerdict(s).$2.toLowerCase(),
                          for (final v in roomTags(st).take(2)) '${roomName(v)} ${deg(v.vals['temperature'] as num?)}',
                        ].join(' · '),
                        style: TextStyle(color: sub)),
                  ),
                ]),
              ),
            ],
            if (h3.isNotEmpty) ...[
              _lab('Погодинно'),
              Glass(
                child: Row(children: [
                  for (final (i, e) in h3.indexed)
                    Expanded(
                      child: Column(children: [
                        Text(i == 0 ? 'зараз' : e.$1.hour.toString().padLeft(2, '0'),
                            style: TextStyle(fontSize: 12, color: sub)),
                        const SizedBox(height: 6),
                        _WxIcon(code: code, night: _night(e.$1), size: 20),
                        const SizedBox(height: 6),
                        Text(deg(e.$2, dig: 0, sign: true), style: const TextStyle(fontWeight: FontWeight.w600)),
                      ]),
                    ),
                ]),
              ),
            ],
            if ((fc?.days.length ?? 0) > 1) ...[
              _lab('Дні'),
              Glass(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Column(children: [
                  for (var i = 0; i < fc!.days.length && i < 5; i++)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(children: [
                        SizedBox(
                            width: 82,
                            child: Text(i == 0
                                ? 'Сьогодні'
                                : (i < fc.dates.length && fc.dates[i] != null
                                    ? _wd[fc.dates[i]!.weekday - 1].substring(0, 2)
                                    : '+$i'))),
                        _WxIcon(code: fc.days[i].$1, night: false, size: 20),
                        const SizedBox(width: 10),
                        SizedBox(
                            width: 36,
                            child: Text(deg(fc.days[i].$2, dig: 0), textAlign: TextAlign.right, style: TextStyle(color: sub))),
                        const SizedBox(width: 10),
                        Expanded(child: _TempBar(fc.days[i].$2, fc.days[i].$3)),
                        const SizedBox(width: 10),
                        SizedBox(width: 36, child: Text(deg(fc.days[i].$3, dig: 0, sign: true))),
                      ]),
                    ),
                ]),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TempBar extends StatelessWidget {
  const _TempBar(this.lo, this.hi);
  final double? lo, hi;
  @override
  Widget build(BuildContext context) {
    double f(double v) => ((v + 20) / 55).clamp(0.0, 1.0);
    return LayoutBuilder(builder: (_, c) {
      final w = c.maxWidth;
      final a = lo == null ? 0.0 : f(lo!) * w, b = hi == null ? w : f(hi!) * w;
      return Stack(children: [
        Container(height: 5, decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(3))),
        Positioned(
          left: a,
          width: max(4.0, b - a),
          child: Container(
            height: 5,
            decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(3),
                gradient: const LinearGradient(colors: [Color(0xFF7FB2FF), Color(0xFFFFD36B)])),
          ),
        ),
      ]);
    });
  }
}

class _WxIcon extends StatelessWidget {
  const _WxIcon({required this.code, required this.night, this.size = 24});
  final int? code;
  final bool night;
  final double size;
  @override
  Widget build(BuildContext context) {
    final c = code ?? 3;
    final (IconData ic, Color col) = switch (c) {
      0 || 1 => night ? (Icons.nightlight_round, const Color(0xFFDCE5FF)) : (Icons.wb_sunny, const Color(0xFFFFD36B)),
      2 => (night ? Icons.nights_stay_outlined : Icons.wb_cloudy_outlined, const Color(0xFFC3D0E2)),
      45 || 48 => (Icons.foggy, const Color(0xFFC3D0E2)),
      >= 71 && <= 77 || 85 || 86 => (Icons.ac_unit, const Color(0xFFE8F0FF)),
      >= 95 => (Icons.thunderstorm_outlined, const Color(0xFFFFD36B)),
      >= 51 => (Icons.water_drop_outlined, const Color(0xFF7FB2FF)),
      _ => (Icons.cloud, const Color(0xFFC3D0E2)),
    };
    return Icon(ic, size: size, color: col);
  }
}

// ═══════════════════════════════ Ще ═══════════════════════════════
/// Усе, що не стоїть унизу в простому режимі, і перемикач у повний режим.
class SimpleMorePage extends StatelessWidget {
  const SimpleMorePage({super.key, required this.items});

  /// (значок, назва, підказка, дія)
  final List<(IconData, String, String, VoidCallback)> items;

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          for (final (ic, t, h, f) in items)
            Card(
              child: ListTile(
                leading: Icon(ic, color: kAccent),
                title: Text(t),
                subtitle: Text(h, style: const TextStyle(color: kMuted)),
                trailing: const Icon(Icons.chevron_right),
                onTap: f,
              ),
            ),
          const SizedBox(height: 8),
          Card(
            child: ValueListenableBuilder(
              valueListenable: AppMode.simple,
              builder: (_, on, _) => SwitchListTile(
                value: on,
                onChanged: AppMode.setSimple,
                secondary: const Icon(Icons.auto_awesome_outlined),
                title: const Text('Простий режим'),
                subtitle: const Text('Вимкніть, щоб бачити все: Головну з картками, Астро, Самопочуття, вкладки на вибір',
                    style: TextStyle(color: kMuted)),
              ),
            ),
          ),
        ],
      );
}
