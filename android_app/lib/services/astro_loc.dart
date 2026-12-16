import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Для якого місця рахувати астро (схід/захід, аврора, асцендент): станції (типово) чи телефону.
/// Станція 6.83+ приймає в op `astro` args {lat, lon, name, tz}; старіша їх ігнорує — тоді все для місця станції.
class AstroLoc {
  static final mode = ValueNotifier<String>('station'); // station | phone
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

  /// Аргументи для op astro: null — місце станції.
  static Future<Map<String, dynamic>?> args({bool ask = true}) async {
    if (mode.value != 'phone') {
      final p = await SharedPreferences.getInstance();
      if ((p.getString(_k) ?? 'station') != 'phone') return null; // фон: ValueNotifier ще не прочитано
    }
    final c = await phone(ask: ask);
    if (c == null) return null;
    return argsFor(c.$1, c.$2, DateTime.now().timeZoneOffset);
  }

  static Map<String, dynamic> argsFor(double lat, double lon, Duration tz) => {
    'lat': double.parse(lat.toStringAsFixed(3)),
    'lon': double.parse(lon.toStringAsFixed(3)),
    'name': 'Телефон',
    'tz': tz.inMinutes / 60,
  };

  /// Підпис місця з відповіді станції: «📍 Київ · станція» / «📍 50.45, 30.52 · телефон».
  static String label(Map<String, dynamic> a, {bool askedPhone = false}) {
    final l = (a['location'] as Map?)?.cast<String, dynamic>();
    if (l == null) {
      return askedPhone ? '📍 Місце станції (для місця телефону оновіть станцію до 6.83)' : '📍 Місце станції';
    }
    final phone = l['source'] == 'args';
    final name = '${l['name'] ?? ''}'.trim();
    final coords = l['lat'] is num && l['lon'] is num
        ? '${(l['lat'] as num).toStringAsFixed(2)}, ${(l['lon'] as num).toStringAsFixed(2)}'
        : '';
    final shown = phone ? (coords.isEmpty ? 'телефон' : coords) : (name.isEmpty ? coords : name);
    return '📍 $shown · ${phone ? 'місце телефону' : 'місце станції'}';
  }
}
