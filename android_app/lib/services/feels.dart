import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint;

import 'weather_widget.dart';

/// «Відчувається як» надворі — уявна температура Стедмана, як її рахує Бюро метеорології Австралії:
/// AT = Ta + 0.33·e − 0.70·v − 4.00, де e — тиск водяної пари (гПа) з температури й вологості,
/// v — вітер на висоті 10 м (м/с). Тепло й волого — відчувається тепліше, вітер — холодніше.
/// Без вологості — null; без вітру — як у безвітря.
double? feelsLike(num? t, num? rh, {num? windKmh}) {
  if (t == null || rh == null) return null;
  final e = rh.clamp(0, 100) / 100 * 6.105 * exp(17.27 * t / (237.7 + t));
  final v = max(0, windKmh ?? 0) / 3.6;
  return t + 0.33 * e - 0.70 * v - 4.0;
}

/// Вітер надворі з прогнозу погоди (Open-Meteo, місце станції або вибране в «Астро»): зараз і по годинах.
class OutdoorWind {
  /// Вітер зараз, км/год (null — прогнозу немає).
  static final now = ValueNotifier<double?>(null);
  static Forecast? _fc;
  static DateTime? _at;
  static bool _busy = false;

  /// Вітер (км/год) у ту годину; null — невідомо.
  static double? at(DateTime t) => _fc?.windAt(t);

  /// Узяти свіжий (прогноз кешується на 30 хв, тож частіше — без запитів).
  static Future<void> refresh() async {
    final a = _at;
    if (_busy || (a != null && DateTime.now().difference(a) < const Duration(minutes: 10))) return;
    _busy = true;
    try {
      final fc = await WeatherSync.forecast();
      _at = DateTime.now();
      if (fc == null) return;
      _fc = fc;
      now.value = fc.windAt(DateTime.now()) ?? fc.wind;
    } catch (e) {
      debugPrint('[feels] вітер: $e');
    } finally {
      _busy = false;
    }
  }

  /// Тести й демо: задати вітер.
  static void set(double? kmh, {List<(DateTime, double)> hours = const []}) {
    _fc = Forecast(wind: kmh, winds: hours, at: DateTime.now());
    _at = DateTime.now();
    now.value = kmh;
  }
}
