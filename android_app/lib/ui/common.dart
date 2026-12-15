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

/// Опис сенсора: назва, одиниця, колір за рівнем.
class Metric {
  const Metric(this.key, this.title, this.unit, this.icon, {this.digits = 1, this.levels});
  final String key, title, unit;
  final IconData icon;
  final int digits;
  final List<double>? levels; // межі "добре / середньо / погано"

  Color color(num? v) {
    final l = levels;
    if (v == null || l == null) return kAccent;
    if (v < l[0]) return kGood;
    if (v < l[1]) return kWarn;
    return kBad;
  }

  String fmt(num? v) => v == null ? '—' : v.toStringAsFixed(digits);
}

const metrics = <Metric>[
  Metric('temperature', 'Температура', '°C', Icons.thermostat),
  Metric('humidity', 'Вологість', '%', Icons.water_drop_outlined, digits: 0),
  Metric('co2', 'CO₂', 'ppm', Icons.co2, digits: 0, levels: [800, 1200]),
  Metric('pressure', 'Тиск', 'гПа', Icons.speed, digits: 0),
  Metric('voc_index', 'VOC індекс', '', Icons.air, digits: 0, levels: [150, 250]),
  Metric('nox_index', 'NOx індекс', '', Icons.factory_outlined, digits: 0, levels: [20, 150]),
  Metric('pm2_5', 'PM2.5', 'мкг/м³', Icons.grain, levels: [12, 35]),
  Metric('pm10', 'PM10', 'мкг/м³', Icons.blur_on, levels: [20, 50]),
  Metric('pm1_0', 'PM1.0', 'мкг/м³', Icons.scatter_plot_outlined, levels: [10, 25]),
];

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
