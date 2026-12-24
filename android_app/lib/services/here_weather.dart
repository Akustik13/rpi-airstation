import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, kIsWeb;
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'feels.dart';

/// Погода там, де зараз телефон, — для «Зі мною», коли людина не вдома.
class HereWx {
  const HereWx({
    required this.t,
    required this.lat,
    required this.lon,
    required this.at,
    this.h,
    this.wind,
    this.code,
    this.night = false,
  });
  final double t;
  final double? h, wind;

  /// Код погоди WMO (для картинки) і чи там зараз ніч (місяць замість сонця).
  final int? code;
  final bool night;
  final double lat, lon;

  /// Коли взяли з Open-Meteo.
  final DateTime at;

  double? get feels => feelsLike(t, h, windKmh: wind);

  Map<String, dynamic> toJson() => {
    't': t,
    'h': ?h,
    'w': ?wind,
    'c': ?code,
    if (night) 'n': true,
    'lat': lat,
    'lon': lon,
    'at': at.millisecondsSinceEpoch,
  };

  static HereWx? fromJson(Object? j) {
    if (j is! Map || j['t'] is! num || j['lat'] is! num || j['lon'] is! num || j['at'] is! num) return null;
    return HereWx(
      t: (j['t'] as num).toDouble(),
      h: (j['h'] as num?)?.toDouble(),
      wind: (j['w'] as num?)?.toDouble(),
      code: (j['c'] as num?)?.toInt(),
      night: j['n'] == true,
      lat: (j['lat'] as num).toDouble(),
      lon: (j['lon'] as num).toDouble(),
      at: DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt()),
    );
  }

  /// Open-Meteo «зараз» (без ключа).
  static HereWx? parse(Map<String, dynamic> j, double lat, double lon, {DateTime? at}) {
    final c = (j['current'] as Map?) ?? const {};
    final t = c['temperature_2m'];
    if (t is! num) return null;
    return HereWx(
      t: t.toDouble(),
      h: (c['relative_humidity_2m'] as num?)?.toDouble(),
      wind: (c['wind_speed_10m'] as num?)?.toDouble(),
      code: (c['weather_code'] as num?)?.toInt(),
      night: c['is_day'] == 0,
      lat: lat,
      lon: lon,
      at: at ?? DateTime.now(),
    );
  }
}

/// Місце — останнє відоме телефону (дозволу тут не просимо: без нього рядка просто немає, а на картці
/// є кнопка), погода — Open-Meteo, кеш 30 хв, поки телефон не відійшов далі ніж на ~3 км.
class HereWeather {
  static final now = ValueNotifier<HereWx?>(null);

  /// Android не дає місця: немає дозволу або вимкнено геолокацію.
  static final noPlace = ValueNotifier<bool>(false);

  static const _key = 'with_me_wx', maxAge = Duration(minutes: 30), moveM = 3000.0;
  static bool _busy = false;

  /// Тести й демо: підмінити місце (null — немає) і відповідь сервера.
  static Future<(double, double)?> Function()? placeProbe;
  static Future<Map<String, dynamic>?> Function(Uri u)? fetchProbe;

  static Uri url(double lat, double lon) => Uri.https('api.open-meteo.com', '/v1/forecast', {
    'latitude': lat.toStringAsFixed(3),
    'longitude': lon.toStringAsFixed(3),
    'current': 'temperature_2m,relative_humidity_2m,weather_code,wind_speed_10m,is_day',
    'timezone': 'auto',
  });

  /// Те саме місце (у межах [moveM]) і свіже — запитувати знову не треба.
  static bool fresh(HereWx w, double lat, double lon, DateTime t) =>
      t.difference(w.at) < maxAge && _distM(w.lat, w.lon, lat, lon) < moveM;

  static Future<HereWx?> refresh() async {
    if (_busy) return now.value;
    _busy = true;
    try {
      final p = await SharedPreferences.getInstance();
      final cached = now.value ?? HereWx.fromJson(_decode(p.getString(_key)));
      final place = await (placeProbe ?? _place)();
      noPlace.value = place == null;
      if (place == null) return now.value = null;
      final t = DateTime.now();
      if (cached != null && fresh(cached, place.$1, place.$2, t)) return now.value = cached;
      final u = url(place.$1, place.$2);
      final j = fetchProbe != null ? await fetchProbe!(u) : await _get(u);
      final w = j == null ? null : HereWx.parse(j, place.$1, place.$2, at: t);
      if (w == null) {
        // без мережі — минула погода, якщо вона для цього ж місця
        return now.value = cached != null && _distM(cached.lat, cached.lon, place.$1, place.$2) < moveM ? cached : null;
      }
      await p.setString(_key, jsonEncode(w.toJson()));
      return now.value = w;
    } catch (e) {
      debugPrint('[here wx] $e');
      return now.value;
    } finally {
      _busy = false;
    }
  }

  static Object? _decode(String? s) {
    try {
      return s == null ? null : jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, dynamic>?> _get(Uri u) async {
    try {
      final r = await http.get(u).timeout(const Duration(seconds: 12));
      if (r.statusCode != 200) return null;
      return (jsonDecode(r.body) as Map).cast<String, dynamic>();
    } catch (e) {
      debugPrint('[here wx] $e');
      return null;
    }
  }

  /// Місце телефона без запиту дозволу: останнє відоме (до 30 хв), інакше — приблизне зараз.
  static Future<(double, double)?> _place() async {
    if (kIsWeb) return null;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      final perm = await Geolocator.checkPermission();
      if (perm != LocationPermission.always && perm != LocationPermission.whileInUse) return null;
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && DateTime.now().difference(last.timestamp) < maxAge) return (last.latitude, last.longitude);
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.low, timeLimit: Duration(seconds: 12)),
      );
      return (pos.latitude, pos.longitude);
    } catch (e) {
      debugPrint('[here wx] місце: $e');
      try {
        final last = await Geolocator.getLastKnownPosition();
        return last == null ? null : (last.latitude, last.longitude);
      } catch (_) {
        return null;
      }
    }
  }

  static double _distM(double a1, double o1, double a2, double o2) {
    const r = 6371000.0;
    double rad(double d) => d * pi / 180;
    final da = rad(a2 - a1), dO = rad(o2 - o1);
    final h = sin(da / 2) * sin(da / 2) + cos(rad(a1)) * cos(rad(a2)) * sin(dO / 2) * sin(dO / 2);
    return 2 * r * asin(sqrt(h));
  }
}
