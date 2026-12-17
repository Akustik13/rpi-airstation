import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../transport/cloud_transport.dart';
import 'connector.dart';
import 'photo_send.dart' show hubBase;

/// Версія сервера (хаба) і його оновлення: GET /api/hub/version[?force=1], POST /api/hub/update.
/// Логін — той самий, що для фото через сервер (hub_user/hub_pass, з одним паролем — будь-який).
class HubVersion {
  HubVersion(this.j);
  final Map<String, dynamic> j;

  String get sha => '${j['sha'] ?? ''}';
  String get short => sha.length > 7 ? sha.substring(0, 7) : sha;
  String get built => '${j['built'] ?? ''}';
  bool get updater => j['updater'] == true;
  bool get available => j['available'] == true;
  bool get building => j['building'] == true;
  String get state => '${(j['update'] as Map?)?['state'] ?? 'idle'}';
  String? get updateError => (j['update'] as Map?)?['error']?.toString();
  Map<String, dynamic> get latest => ((j['latest'] as Map?) ?? {}).cast<String, dynamic>();
  String? get error => j['error']?.toString();

  /// «a1b2c3d · 2026-12-17» (дата без часу).
  static String label(String sha, String date) {
    final s = sha.length > 7 ? sha.substring(0, 7) : sha;
    final d = date.length >= 10 ? date.substring(0, 10) : date;
    return [s, d].where((e) => e.isNotEmpty).join(' · ');
  }
}

class HubUpdate {
  /// Адреса й логін сервера з налаштувань хмари; null — сервер не налаштовано (або не https/http-адреса).
  static Future<(Uri, Map<String, String>)?> _ctx() async {
    final c0 = await Connector.savedCloud();
    if (c0 == null) return null;
    final CloudConfig c = await Connector.hubAuth(c0);
    final base = hubBase(c);
    if (base == null) return null;
    final h = <String, String>{
      if (c.user.isNotEmpty || c.pass.isNotEmpty)
        'Authorization': 'Basic ${base64Encode(utf8.encode('${c.user}:${c.pass}'))}',
    };
    return (base, h);
  }

  static Future<bool> configured() async => await _ctx() != null;

  static Future<HubVersion> version({bool force = false}) async {
    final x = await _ctx();
    if (x == null) throw Exception('сервер не налаштовано (Керування → Інтернет)');
    final u = x.$1.replace(path: '/api/hub/version', queryParameters: force ? {'force': '1'} : null);
    final r = await http.get(u, headers: x.$2).timeout(const Duration(seconds: 20));
    if (r.statusCode == 404) throw Exception('сервер ще старий — оновіть його один раз вручну на NAS');
    if (r.statusCode == 401 || r.statusCode == 403) throw Exception('сервер не прийняв пароль');
    if (r.statusCode != 200) throw Exception('HTTP ${r.statusCode}');
    return HubVersion((jsonDecode(r.body) as Map).cast<String, dynamic>());
  }

  /// Запустити оновлення. Повертає null — запущено, або пояснення, чому ні.
  static Future<String?> start() async {
    final x = await _ctx();
    if (x == null) return 'сервер не налаштовано';
    final r = await http
        .post(x.$1.replace(path: '/api/hub/update'), headers: x.$2)
        .timeout(const Duration(seconds: 20));
    if (r.statusCode == 200) return null;
    try {
      final j = jsonDecode(r.body);
      if (j is Map && (j['error'] ?? j['detail']) != null) return '${j['error'] ?? j['detail']}';
    } catch (_) {}
    return 'HTTP ${r.statusCode}';
  }

  /// Чекати результату: кожні 5 с до 5 хв. Сервер перезапускається — до хвилини мережеві помилки норма.
  /// Повертає текст результату.
  static Stream<String> follow(String oldSha) async* {
    final end = DateTime.now().add(const Duration(minutes: 5));
    var fails = 0;
    while (DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(seconds: 5));
      try {
        final v = await version();
        fails = 0;
        if (v.sha.isNotEmpty && v.sha != oldSha) {
          yield '✓ Сервер оновлено: ${HubVersion.label(v.sha, v.built)}';
          return;
        }
        if (v.state == 'done') {
          yield '✓ Нових образів не було — сервер уже найновіший';
          return;
        }
        if (v.state == 'error') {
          yield '✗ Помилка оновлення: ${v.updateError ?? '?'}';
          return;
        }
        yield 'Оновлюється…';
      } catch (_) {
        fails++;
        yield fails > 12 ? 'Сервер довго не відповідає…' : 'Сервер перезапускається…';
      }
    }
    yield 'Не дочекався результату за 5 хв — перевірте пізніше';
  }
}
