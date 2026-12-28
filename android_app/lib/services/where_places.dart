import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'whereabouts.dart' show distM;

/// Місце з власною назвою («Зал», «Робота»): карта «Де я» підписує ним зупинки поруч.
class WherePlace {
  const WherePlace(this.name, this.lat, this.lon);
  final String name;
  final double lat, lon;

  Map<String, dynamic> toJson() => {'n': name, 'lat': lat, 'lon': lon};

  static WherePlace? fromJson(Object? j) =>
      j is Map && j['n'] is String && j['lat'] is num && j['lon'] is num && (j['n'] as String).isNotEmpty
      ? WherePlace(j['n'] as String, (j['lat'] as num).toDouble(), (j['lon'] as num).toDouble())
      : null;
}

/// Назви місць живуть на телефоні (налаштування `where_places`), на сервер не йдуть.
class WherePlaces {
  static const key = 'where_places';

  /// Назва діє на зупинки не далі ніж за стільки метрів від місця, де її дали.
  static const near = 120.0;
  static const maxName = 24;

  static Future<List<WherePlace>> load() async {
    try {
      final s = (await SharedPreferences.getInstance()).getString(key);
      if (s == null) return [];
      return [for (final j in jsonDecode(s) as List) ?WherePlace.fromJson(j)];
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<WherePlace> all) async =>
      (await SharedPreferences.getInstance()).setString(key, jsonEncode([for (final p in all) p.toJson()]));

  /// Назване місце біля точки: найближче в межах [near]; null — такого немає.
  static WherePlace? at(List<WherePlace> all, double lat, double lon) {
    WherePlace? best;
    var bestM = near;
    for (final p in all) {
      final m = distM((p.lat, p.lon), (lat, lon));
      if (m <= bestM) {
        best = p;
        bestM = m;
      }
    }
    return best;
  }

  /// Список після того, як місце біля точки назвали [name]: стара назва тут замінюється, '' — прибирається.
  static List<WherePlace> named(List<WherePlace> all, String name, double lat, double lon) {
    final old = at(all, lat, lon);
    final n = name.trim();
    return [
      for (final p in all)
        if (!identical(p, old)) p,
      if (n.isNotEmpty) WherePlace(n.length > maxName ? n.substring(0, maxName) : n, lat, lon),
    ];
  }
}
