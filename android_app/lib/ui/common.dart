import 'dart:math';

import 'package:material_ui/material_ui.dart';

const kBg = Color(0xFF0B1220);
const kCard = Color(0xFF131C2E);
const kAccent = Color(0xFF38BDF8);
const kMuted = Color(0xFF8A97AD);
const kGood = Color(0xFF34D399);
const kWarn = Color(0xFFFBBF24);
const kBad = Color(0xFFF87171);

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: kAccent, brightness: Brightness.dark, surface: kBg);
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    cardTheme: const CardThemeData(color: kCard, margin: EdgeInsets.zero),
    appBarTheme: const AppBarTheme(backgroundColor: kBg, centerTitle: false),
  );
}

/// Групи показників на огляді.
enum Group { climate, air, dust }

const kCyan = Color(0xFF22D3EE);
const zoneColors = [kGood, kWarn, Color(0xFFFB923C), kBad];
const zoneNames = ['Добре', 'Помірно', 'Погано', 'Небезпечно'];

const groupTitles = {Group.climate: 'Клімат', Group.air: 'Якість повітря', Group.dust: 'Пил (частинки)'};

/// Опис сенсора: назва, одиниця, колір лінії, межі "добре / середньо / погано".
class Metric {
  const Metric(this.key, this.title, this.unit, this.icon, this.group, this.line,
      {this.digits = 1, this.levels, this.short, this.scale, this.zones, this.grad});
  final String key, title, unit;
  final String? short;
  final IconData icon;
  final Group group;
  final Color line;
  final int digits;
  final List<double>? levels;

  /// Фіксована шкала стрілки [мін, макс]; null — автомасштаб за історією.
  final List<double>? scale;

  /// Межі кольорових зон (зелена→жовта→помаранчева→червона), як на станції.
  final List<double>? zones;

  /// «Спокійний» градієнт дуги для величин без зон (тиск, температура, вологість).
  final List<Color>? grad;

  String get label => short ?? title;

  /// 0 — добре, 1 — помірно, 2 — погано, null — без оцінки.
  int? level(num? v) {
    final z = zones;
    if (v != null && z != null) return v <= z[0] ? 0 : (v <= z[1] ? 1 : 2);
    final l = levels;
    if (v == null || l == null) return null;
    return v < l[0] ? 0 : (v < l[1] ? 1 : 2);
  }

  /// Номер зони 0..3 (як на станції), null — без зон.
  int? zone(num? v) {
    final z = zones;
    if (v == null || z == null) return null;
    for (var i = 0; i < z.length; i++) {
      if (v <= z[i]) return i;
    }
    return z.length;
  }

  Color color(num? v) {
    final zi = zone(v);
    if (zi != null) return zoneColors[zi];
    return switch (level(v)) { 0 => kGood, 1 => kWarn, 2 => kBad, _ => kAccent };
  }

  String fmt(num? v) => v == null ? '—' : v.toStringAsFixed(digits);
}

const metrics = <Metric>[
  Metric('temperature', 'Температура', '°C', Icons.thermostat, Group.climate, Color(0xFFFB923C),
      grad: [Color(0xFF60A5FA), Color(0xFF34D399), Color(0xFFFACC15), Color(0xFFF87171)]),
  Metric('humidity', 'Вологість', '%', Icons.water_drop_outlined, Group.climate, Color(0xFF38BDF8), digits: 0, scale: [0, 100],
      grad: [Color(0xFFFB923C), Color(0xFF34D399), Color(0xFF60A5FA)]),
  Metric('pressure', 'Тиск', 'гПа', Icons.speed, Group.climate, Color(0xFFA78BFA), digits: 0,
      grad: [Color(0xFF60A5FA), Color(0xFFA78BFA), Color(0xFFEC4899)]),
  Metric('co2', 'CO₂', 'ppm', Icons.co2, Group.air, Color(0xFF34D399), digits: 0, levels: [800, 1200], scale: [400, 2400], zones: [800, 1200, 2000]),
  Metric('voc_index', 'Леткі речовини (VOC)', '', Icons.air, Group.air, Color(0xFFF472B6), digits: 0, levels: [150, 250], short: 'VOC', scale: [0, 500], zones: [150, 250, 400]),
  Metric('nox_index', 'Оксиди азоту (NOx)', '', Icons.factory_outlined, Group.air, Color(0xFFFBBF24), digits: 0, levels: [20, 150], short: 'NOx', scale: [0, 500], zones: [20, 150, 300]),
  Metric('aqi', 'Індекс пилу (AQI)', '', Icons.health_and_safety_outlined, Group.air, Color(0xFF2DD4BF), digits: 0, levels: [50, 100], short: 'AQI (пил)', scale: [0, 200], zones: [50, 100, 150]),
  Metric('pm1_0', 'PM1.0', 'мкг/м³', Icons.scatter_plot_outlined, Group.dust, Color(0xFF93C5FD), levels: [10, 25]),
  Metric('pm2_5', 'PM2.5', 'мкг/м³', Icons.grain, Group.dust, Color(0xFF60A5FA), levels: [12, 35], scale: [0, 100], zones: [12, 35, 55]),
  Metric('pm4_0', 'PM4.0', 'мкг/м³', Icons.grain, Group.dust, Color(0xFF818CF8), levels: [20, 45]),
  Metric('pm10', 'PM10', 'мкг/м³', Icons.blur_on, Group.dust, Color(0xFFC084FC), levels: [45, 75], scale: [0, 200], zones: [45, 75, 150]),
];

/// Оцінка «в нормі чи ні» для будь-якого показника: 0 добре, 1 помірно, 2 погано.
/// Для клімату — зони комфорту, для решти — зони станції.
int? normLevel(String key, num? v) {
  if (v == null) return null;
  switch (key) {
    case 'temperature':
      return (v >= 19 && v <= 25) ? 0 : ((v >= 16 && v <= 28) ? 1 : 2);
    case 'humidity':
      return (v >= 30 && v <= 60) ? 0 : ((v >= 20 && v <= 70) ? 1 : 2);
    case 'pressure':
      return 0;
  }
  final m = metricByKey(key);
  final z = m?.zone(v);
  if (z == null) return m?.level(v);
  return min(z, 2);
}

const normColors = [kGood, kWarn, kBad];

/// Показник на спільній шкалі якості повітря: до 50 — норма, до 100 — увага, вище — погано.
/// Межі ті самі, що в [Metric.level], тож індекс не може розійтися з кольором показника. null — без оцінки.
double? airSubIndex(Metric m, num? v) {
  final lvl = m.level(v);
  if (v == null || lvl == null) return null;
  if (m.key == 'aqi') return v.toDouble(); // AQI вже на цій шкалі
  final z = m.zones ?? m.levels!;
  final lo = m.scale?.first ?? 0;
  final top = z.length > 2 ? z[2] : z[1] * 1.6;
  final x = v <= z[0]
      ? (v - lo) / (z[0] - lo) * 50
      : v <= z[1]
      ? 50 + (v - z[0]) / (z[1] - z[0]) * 50
      : v <= top
      ? 100 + (v - z[1]) / (top - z[1]) * 50
      : 150 + (v - top) / top * 50;
  // межа рівня: показане ціле число завжди в тій самій зоні, що й рівень
  return switch (lvl) { 0 => x.clamp(0.0, 50.0), 1 => x.clamp(51.0, 100.0), _ => x.clamp(101.0, 500.0) };
}

typedef AirIndex = ({int value, int level, Metric culprit});

/// Загальний індекс якості повітря — за найгіршим показником: CO₂, VOC, NOx, пил.
/// AQI рахується з PM2.5 і PM10, тому винуватцем називаємо сам пил, а AQI — лише коли пилу в даних немає.
AirIndex? airIndex(Map<String, dynamic> s) {
  final hasDust = s['pm2_5'] is num || s['pm10'] is num;
  AirIndex? worst;
  var top = -1.0;
  for (final m in metrics) {
    if (m.key == 'aqi' && hasDust) continue;
    final v = s[m.key];
    final x = v is num ? airSubIndex(m, v) : null;
    if (x != null && x > top) {
      top = x;
      worst = (value: x.round(), level: m.level(v as num)!, culprit: m);
    }
  }
  return worst;
}

Metric? metricByKey(String k) {
  for (final m in metrics) {
    if (m.key == k) return m;
  }
  return null;
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Text(text.toUpperCase(),
            style: const TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600)),
      );
}

Future<TimeOfDay?> pickHHMM(BuildContext context, String hhmm) {
  final p = hhmm.split(':');
  final t = TimeOfDay(hour: int.tryParse(p.first) ?? 0, minute: int.tryParse(p.length > 1 ? p[1] : '0') ?? 0);
  return showTimePicker(
    context: context,
    initialTime: t,
    builder: (c, w) => MediaQuery(data: MediaQuery.of(c).copyWith(alwaysUse24HourFormat: true), child: w!),
  );
}

String hhmm(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Стан модуля станції -> (підпис, колір, іконка). Див. docs/PROTOCOL.md (status).
(String, Color, IconData) moduleBadge(String module, String? s) {
  final ble = module == 'ble';
  final name = ble ? 'Bluetooth' : 'Хмара';
  final v = s ?? '';
  if (v == 'connected') return ('$name: підключено', kGood, ble ? Icons.bluetooth_connected : Icons.cloud_done_outlined);
  if (v == 'advertising') return ('$name: чекає підключення', kAccent, Icons.bluetooth_searching);
  if (v == 'running') return ('$name: працює', kGood, ble ? Icons.bluetooth : Icons.cloud_outlined);
  if (v == 'starting' || v == 'connecting') return ('$name: запуск…', kWarn, ble ? Icons.bluetooth : Icons.cloud_sync_outlined);
  if (v == 'no_lib') return ('$name: немає бібліотек', kBad, ble ? Icons.bluetooth_disabled : Icons.cloud_off_outlined);
  if (v.startsWith('error')) return ('$name: помилка', kBad, ble ? Icons.bluetooth_disabled : Icons.cloud_off_outlined);
  return ('$name: вимкнено', kMuted, ble ? Icons.bluetooth_disabled : Icons.cloud_off_outlined);
}

class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.text, required this.color, required this.icon, this.onTap});
  final String text;
  final Color color;
  final IconData icon;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withValues(alpha: 0.45)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(width: 6),
            Text(text, style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600)),
          ]),
        ),
      );
}

/// Кольорова смуга графіка: (від, до, рівень). Рівень 0 — норма, 1 — посередньо, 2 — погано, 3 — дуже погано;
/// −1 / −2 — «холодно / волого» (сині смуги), щоб на графіку було видно, в яку зону зайшло.
typedef Band = (double, double, int);

/// Надворі зони інші, ніж у кімнаті: за шкалою теплового навантаження UTCI (°C) — до −13 сильний холод,
/// −13…0 помірний, 0…9 легкий, 9…26 без навантаження, 26…32 помірна спека, 32…38 сильна, вище — дуже сильна.
const outdoorBands = <Band>[(-60, -13, -3), (-13, 0, -2), (0, 9, -1), (9, 26, 0), (26, 32, 1), (32, 38, 2), (38, 70, 3)];

List<Band> zoneBands(String key) {
  switch (key) {
    case 'temperature_out' || 'feels_out':
      return outdoorBands;
    case 'humidity_out' || 'dewpoint_out':
      return const []; // надворі вологість 80–100 % — звична річ, «норми» немає
    case 'temperature':
      return const [(-60, 16, -2), (16, 19, -1), (19, 25, 0), (25, 28, 1), (28, 70, 2)];
    case 'humidity':
      return const [(0, 20, 2), (20, 30, 1), (30, 60, 0), (60, 70, -1), (70, 100, -2)];
    case 'pressure':
      return const [];
  }
  final m = metricByKey(key);
  final z = m?.zones ?? m?.levels;
  if (z == null) return const [];
  return [for (var i = 0; i <= z.length; i++) (i == 0 ? -1e9 : z[i - 1], i == z.length ? 1e9 : z[i], i)];
}

Color bandColor(int level) => switch (level) {
  -3 => const Color(0xFF6366F1),
  -2 => const Color(0xFF3B82F6),
  -1 => const Color(0xFF7DD3FC),
  0 => kGood,
  1 => kWarn,
  2 => const Color(0xFFFB923C),
  _ => kBad,
};

String bandName(String key, int level) => switch (key) {
  'temperature' => const {-2: 'холодно', -1: 'прохолодно', 0: 'комфорт', 1: 'тепло', 2: 'спекотно'}[level] ?? '',
  'temperature_out' || 'feels_out' => const {
        -3: 'мороз',
        -2: 'холодно',
        -1: 'прохолодно',
        0: 'комфортно',
        1: 'жарко',
        2: 'спека',
        3: 'небезпечна спека',
      }[level] ??
      '',
  'humidity' => const {2: 'дуже сухо', 1: 'сухо', 0: 'норма', -1: 'волого', -2: 'дуже волого'}[level] ?? '',
  'aqi' => const {0: 'добре', 1: 'помірно', 2: 'шкідливо чутливим', 3: 'шкідливо'}[level] ?? '',
  _ => const {0: 'норма', 1: 'посередньо', 2: 'погано', 3: 'дуже погано'}[level] ?? '',
};

/// Смуга, в яку потрапляє значення (null — для показника немає зон).
Band? bandOf(String key, num v) {
  for (final b in zoneBands(key)) {
    if (v <= b.$2) return b;
  }
  final all = zoneBands(key);
  return all.isEmpty ? null : all.last;
}
