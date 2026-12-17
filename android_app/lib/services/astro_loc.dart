import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Місто з пошуку (Open-Meteo Geocoding).
typedef Place = ({String name, String region, double lat, double lon});

/// Для якого місця рахувати астро (схід/захід, аврора, асцендент), погоду й пилок у віджетах:
/// станції (типово), телефону чи вибраного міста. Один вибір на весь додаток.
/// Станція 6.83+ приймає в op `astro` args {lat, lon, name, tz}; старіша їх ігнорує — тоді все для місця станції.
class AstroLoc {
  static final mode = ValueNotifier<String>('station'); // station | phone | manual
  static const _k = 'astro_loc';

  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    mode.value = p.getString(_k) ?? 'station';
  }

  static Future<void> setMode(String m) async {
    mode.value = m;
    final p = await SharedPreferences.getInstance();
    await p.setString(_k, m);
  }

  /// Координати телефону: свіжі (до 1 год) з кешу, інакше — запит (приблизне місце).
  /// [ask] = false — лише кеш (фонові задачі не можуть показати запит дозволу).
  static Future<(double, double)?> phone({bool ask = true}) async {
    final p = await SharedPreferences.getInstance();
    final lat = p.getDouble('astro_ph_lat'), lon = p.getDouble('astro_ph_lon');
    final at = DateTime.fromMillisecondsSinceEpoch(p.getInt('astro_ph_at') ?? 0);
    final cached = lat != null && lon != null ? (lat, lon) : null;
    if (!ask || (cached != null && DateTime.now().difference(at) < const Duration(hours: 1))) return cached;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return cached;
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return cached;
      Position? pos = await Geolocator.getLastKnownPosition();
      pos ??= await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.low, timeLimit: Duration(seconds: 12)),
      );
      await p.setDouble('astro_ph_lat', pos.latitude);
      await p.setDouble('astro_ph_lon', pos.longitude);
      await p.setInt('astro_ph_at', DateTime.now().millisecondsSinceEpoch);
      return (pos.latitude, pos.longitude);
    } catch (e) {
      debugPrint('[astro] location: $e');
      return cached;
    }
  }

  /// Поточний вибір з налаштувань (і у фоні, де [mode] ще не прочитано).
  static Future<String> current() async => (await SharedPreferences.getInstance()).getString(_k) ?? 'station';

  /// Вибране вручну місто.
  static Future<Place?> manual() async {
    final p = await SharedPreferences.getInstance();
    final lat = p.getDouble('loc_man_lat'), lon = p.getDouble('loc_man_lon');
    if (lat == null || lon == null) return null;
    return (name: p.getString('loc_man_name') ?? '', region: p.getString('loc_man_region') ?? '', lat: lat, lon: lon);
  }

  static Future<void> setManual(Place pl) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('loc_man_name', pl.name);
    await p.setString('loc_man_region', pl.region);
    await p.setDouble('loc_man_lat', pl.lat);
    await p.setDouble('loc_man_lon', pl.lon);
    await setMode('manual');
  }

  /// Координати й назва місця, якщо вибрано не станцію (null — місце станції або телефон без координат).
  static Future<({double lat, double lon, String name})?> override({bool ask = false}) async {
    switch (await current()) {
      case 'phone':
        final c = await phone(ask: ask);
        return c == null ? null : (lat: c.$1, lon: c.$2, name: 'Біля телефону');
      case 'manual':
        final m = await manual();
        return m == null ? null : (lat: m.lat, lon: m.lon, name: m.name);
    }
    return null;
  }

  /// Аргументи для op astro: null — місце станції.
  static Future<Map<String, dynamic>?> args({bool ask = true}) async {
    final o = await override(ask: ask);
    if (o == null) return null;
    return argsFor(o.lat, o.lon, DateTime.now().timeZoneOffset, name: o.name);
  }

  static Map<String, dynamic> argsFor(double lat, double lon, Duration tz, {String name = 'Телефон'}) => {
    'lat': double.parse(lat.toStringAsFixed(3)),
    'lon': double.parse(lon.toStringAsFixed(3)),
    'name': name,
    'tz': tz.inMinutes / 60,
  };

  /// Пошук міста за назвою (будь-якою мовою).
  static Future<List<Place>> search(String q) async {
    if (q.trim().length < 2) return [];
    final u = Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
      'name': q.trim(),
      'count': '8',
      'language': 'uk',
      'format': 'json',
    });
    final r = await http.get(u).timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    return parsePlaces(jsonDecode(r.body));
  }

  static List<Place> parsePlaces(Object? j) => [
    for (final e in (j is Map && j['results'] is List ? j['results'] as List : const []))
      if (e is Map && e['latitude'] is num && e['longitude'] is num)
        (
          name: '${e['name'] ?? ''}',
          region: [e['admin1'], e['country']].where((x) => x != null && '$x'.isNotEmpty).join(', '),
          lat: (e['latitude'] as num).toDouble(),
          lon: (e['longitude'] as num).toDouble(),
        ),
  ];

  /// Підпис місця з відповіді станції: «📍 Київ · станція» / «📍 50.45, 30.52 · телефон».
  static String label(Map<String, dynamic> a, {bool askedPhone = false}) {
    final l = (a['location'] as Map?)?.cast<String, dynamic>();
    if (l == null) {
      return askedPhone ? '📍 Місце станції (для місця телефону оновіть станцію до 6.83)' : '📍 Місце станції';
    }
    final phone = l['source'] == 'args';
    final name = '${l['name'] ?? ''}'.trim();
    if (phone && mode.value == 'manual' && name.isNotEmpty) return '📍 $name · вибране місто';
    final coords = l['lat'] is num && l['lon'] is num
        ? '${(l['lat'] as num).toStringAsFixed(2)}, ${(l['lon'] as num).toStringAsFixed(2)}'
        : '';
    final shown = phone ? (coords.isEmpty ? 'телефон' : coords) : (name.isEmpty ? coords : name);
    return '📍 $shown · ${phone ? 'місце телефону' : 'місце станції'}';
  }
}
