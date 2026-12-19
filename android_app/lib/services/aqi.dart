import 'dart:math';

/// Індекс якості повітря (US EPA AQI) з пилу — так само, як станція (wx.aqi_from_pm): більший із
/// під-індексів PM2.5 і PM10. 0–50 добре, 51–100 помірно, 101–150 шкідливо чутливим, далі — шкідливо.
int? aqiFromPm(num? pm25, num? pm10) {
  final a = _sub(pm25, _pm25), b = _sub(pm10, _pm10);
  if (a == null) return b;
  if (b == null) return a;
  return max(a, b);
}

const _pm25 = [
  [0.0, 12.0, 0, 50],
  [12.1, 35.4, 51, 100],
  [35.5, 55.4, 101, 150],
  [55.5, 150.4, 151, 200],
  [150.5, 250.4, 201, 300],
  [250.5, 500.4, 301, 500],
];
const _pm10 = [
  [0, 54, 0, 50],
  [55, 154, 51, 100],
  [155, 254, 101, 150],
  [255, 354, 151, 200],
  [355, 424, 201, 300],
  [425, 604, 301, 500],
];

int? _sub(num? cp, List<List<num>> bp) {
  if (cp == null) return null;
  for (final b in bp) {
    if (cp <= b[1]) {
      final c = max(cp, b[0]);
      return ((b[3] - b[2]) / (b[1] - b[0]) * (c - b[0]) + b[2]).round();
    }
  }
  return 500;
}

/// Слово для AQI.
String aqiWord(num v) => v <= 50
    ? 'добре'
    : v <= 100
    ? 'помірно'
    : v <= 150
    ? 'шкідливо чутливим'
    : v <= 200
    ? 'шкідливо'
    : v <= 300
    ? 'дуже шкідливо'
    : 'небезпечно';

/// Історія AQI з історій PM2.5 і PM10 ([[ts, v], …]). Станція AQI не зберігає — рахує з пилу на льоту,
/// тож графік рахуємо так само. До кожної точки PM2.5 береться найближча в часі точка PM10 (не далі [step] с);
/// немає PM2.5 — лише PM10.
List<List<double>> aqiSeries(List<List<double>> pm25, List<List<double>> pm10, double step) {
  if (pm25.isEmpty) {
    return [
      for (final p in pm10) [p[0], aqiFromPm(null, p[1])!.toDouble()],
    ];
  }
  final out = <List<double>>[];
  var j = 0;
  for (final p in pm25) {
    while (j + 1 < pm10.length && (pm10[j + 1][0] - p[0]).abs() <= (pm10[j][0] - p[0]).abs()) {
      j++;
    }
    final q = pm10.isNotEmpty && (pm10[j][0] - p[0]).abs() <= step ? pm10[j][1] : null;
    out.add([p[0], aqiFromPm(p[1], q)!.toDouble()]);
  }
  return out;
}
