import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, kIsWeb;
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'connector.dart';
import 'pairing.dart';
import 'presence.dart';

/// Особистий акаунт на нашому сервері (кілька людей на одній станції).
///
/// Вхід і реєстрація — одна форма: email + пароль (`POST /api/auth/enter`; новий email —
/// новий акаунт). Сервер дає токен; ним телефон ходить і в REST (Basic `token:<токен>`),
/// і в MQTT (логін `token`, пароль = токен) — пароль ніде не зберігається.
/// Доступ до станції: `POST /api/<id>/join` з запрошенням (одразу), з паролем станції з її QR
/// (якщо в станції ще немає власника — стаєш власником) або просто запит → власник дозволяє.
class Account {
  Account._();

  /// Змінюється після входу/виходу і зміни статусу на станції (для UI).
  static final changed = ValueNotifier<int>(0);

  static Future<SharedPreferences> get _p => SharedPreferences.getInstance();

  static Future<String?> token() async => (await _p).getString('acc_token');
  static Future<String> email() async => (await _p).getString('acc_email') ?? '';
  static Future<String> name() async => (await _p).getString('acc_name') ?? '';

  /// Статус на поточній станції: active | pending | denied | '' (не знаємо).
  static Future<String> stationStatus() async => (await _p).getString('acc_st_status') ?? '';
  static Future<String> stationRole() async => (await _p).getString('acc_st_role') ?? '';

  /// Токен для підключення — лише якщо доступ до станції вже дозволено.
  static Future<String?> activeToken() async {
    final p = await _p;
    final t = p.getString('acc_token');
    if (t == null || t.isEmpty) return null;
    return p.getString('acc_st_status') == 'active' ? t : null;
  }

  /// Стабільний ID цього телефона — той самий, що в присутності `airstation/<id>/app/<phone_id>`
  /// (сервер показує власнику «з яких телефонів заходили»).
  static Future<String> clientId() async => (await PhoneId.me()).id;

  /// Назва телефона для списку пристроїв (напр. «Samsung SM-S918B»).
  static Future<String> phoneName() async => (await PhoneId.me()).name;

  /// Заголовки HTTP — лише ASCII, тому назву кодуємо (сервер розкодовує).
  static Future<Map<String, String>> clientHeaders() async {
    String ver = '';
    try {
      final i = await PackageInfo.fromPlatform();
      ver = 'b${i.buildNumber}';
    } catch (_) {}
    return {
      'X-Client-Id': await clientId(),
      'X-Client-Name': Uri.encodeComponent(await phoneName()),
      'X-Client-Platform': kIsWeb ? 'web' : 'android',
      'X-Client-Ver': ver,
    };
  }

  static Future<String> host() async {
    final p = await _p;
    final h = p.getString('cloud_host') ?? '';
    return h.startsWith('http') ? h : kDefaultCloudHost;
  }

  static Future<String> deviceId() async => (await _p).getString('cloud_device_id') ?? kDefaultDeviceId;

  static Uri _u(String host, String path, [Map<String, String>? q]) {
    final u = Uri.parse(host.trim());
    return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : null, path: path, queryParameters: q);
  }

  static Future<Map<String, String>> _headers({bool auth = true}) async {
    final h = {'Content-Type': 'application/json', ...await clientHeaders()};
    final t = await token();
    if (auth && t != null && t.isNotEmpty) h['Authorization'] = 'Bearer $t';
    return h;
  }

  static Future<dynamic> _call(String method, String path, {Object? body, Map<String, String>? q, bool auth = true, String? hostOverride}) async {
    final h = hostOverride ?? await host();
    final req = http.Request(method, _u(h, path, q))..headers.addAll(await _headers(auth: auth));
    if (body != null) req.body = jsonEncode(body);
    final r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 15)));
    if (r.statusCode == 401 && auth && path != '/api/auth/enter') {
      await _dropToken();
      throw AccountError('Потрібно увійти знову', code: 401);
    }
    if (r.statusCode >= 400) {
      throw AccountError(utf8.decode(r.bodyBytes).trim().isEmpty ? 'HTTP ${r.statusCode}' : utf8.decode(r.bodyBytes).trim(),
          code: r.statusCode);
    }
    final txt = utf8.decode(r.bodyBytes);
    return txt.isEmpty ? null : jsonDecode(txt);
  }

  static Future<void> _dropToken() async {
    final p = await _p;
    await p.remove('acc_token');
    await p.remove('acc_st_status');
    changed.value++;
  }

  /// Чи сервер уміє акаунти (старий образ відповідає 404/405 на /api/auth/enter).
  static Future<bool> serverSupports({String? hostOverride}) async {
    try {
      final j = await _call('POST', '/api/auth/enter', body: {'probe': 1}, auth: false, hostOverride: hostOverride);
      return j is Map && j['accounts'] != null;
    } catch (_) {
      return false;
    }
  }

  /// Паролі, які телефон уже знає зі старого підключення (до акаунтів): пароль сервера
  /// (APP_PASS) і/або пароль станції. Сервер за ними впізнає власника — тоді не треба
  /// ні веб-панелі, ні дозволу: ввів email і пароль у додатку, і доступ одразу.
  static Future<({String admin, String station})> legacyPasses() async {
    final p = await _p;
    final hub = p.getString('hub_pass') ?? '';
    final user = p.getString('cloud_user') ?? '';
    final cloud = user == 'token' ? '' : (p.getString('cloud_pass') ?? '');
    return (admin: hub.isNotEmpty ? hub : cloud, station: cloud);
  }

  static Future<bool> hasLegacyPass() async {
    final l = await legacyPasses();
    return l.admin.isNotEmpty || l.station.isNotEmpty;
  }

  /// Вхід або реєстрація. true — акаунт новий.
  static Future<bool> enter(String email, String password, {String name = ''}) async {
    final ci = await clientHeaders();
    final legacy = await legacyPasses();
    final j = await _call('POST', '/api/auth/enter', auth: false, body: {
      'email': email.trim(),
      'password': password,
      'name': name.trim(),
      if (legacy.admin.isNotEmpty) 'admin_pass': legacy.admin,
      'client_id': ci['X-Client-Id'],
      'client_name': await phoneName(),
      'platform': ci['X-Client-Platform'],
      'app_ver': ci['X-Client-Ver'],
    }) as Map<String, dynamic>;
    final p = await _p;
    await p.setString('acc_token', '${j['token']}');
    final u = (j['user'] as Map?) ?? {};
    await p.setString('acc_email', '${u['email'] ?? email.trim()}');
    await p.setString('acc_name', '${u['name'] ?? ''}');
    await p.setString('acc_uid', '${u['id'] ?? ''}');
    changed.value++;
    debugPrint('[acc] увійшли як ${u['email']}');
    return j['created'] == true;
  }

  static Future<void> logout() async {
    try {
      await _call('POST', '/api/auth/logout');
    } catch (_) {}
    final p = await _p;
    for (final k in ['acc_token', 'acc_email', 'acc_name', 'acc_uid', 'acc_st_status', 'acc_st_role']) {
      await p.remove(k);
    }
    changed.value++;
    await Connector.refreshPhoneCloud();
  }

  /// Запросити доступ до станції. [invite] — код із QR-запрошення, [proof] — пароль станції з її QR.
  /// Повертає статус: active | pending | denied.
  static Future<String> join({String? dev, String invite = '', String proof = '', String note = ''}) async {
    final id = dev ?? await deviceId();
    final legacy = await legacyPasses();
    if (proof.isEmpty) proof = legacy.station;
    final j = await _call('POST', '/api/$id/join', body: {
      if (invite.isNotEmpty) 'invite': invite,
      if (proof.isNotEmpty) 'proof': proof,
      if (legacy.admin.isNotEmpty) 'admin_pass': legacy.admin,
      if (note.isNotEmpty) 'note': note,
    }) as Map<String, dynamic>;
    final st = '${j['status']}';
    await _saveStatus(st, '${j['role'] ?? ''}');
    return st;
  }

  static Future<void> _saveStatus(String st, String role) async {
    final p = await _p;
    final was = p.getString('acc_st_status');
    await p.setString('acc_st_status', st);
    await p.setString('acc_st_role', role);
    if (was != st) {
      changed.value++;
      await Connector.refreshPhoneCloud();
    }
  }

  /// `GET /api/me` → оновити статус на поточній станції. Повертає відповідь сервера.
  static Future<Map<String, dynamic>?> refresh() async {
    if ((await token()) == null) return null;
    final j = await _call('GET', '/api/me') as Map<String, dynamic>;
    final id = await deviceId();
    final st = ((j['stations'] as List?) ?? []).cast<Map>().where((s) => s['id'] == id).toList();
    if (st.isNotEmpty) {
      await _saveStatus('${st.first['status']}', '${st.first['role']}');
    } else {
      await _saveStatus('', '');
    }
    final u = j['user'] as Map?;
    if (u != null) {
      final p = await _p;
      await p.setString('acc_name', '${u['name'] ?? ''}');
    }
    return j;
  }

  static Future<Map<String, dynamic>> members() async =>
      await _call('GET', '/api/${await deviceId()}/members') as Map<String, dynamic>;

  /// action: approve | deny | remove | role (+ role: owner|member)
  static Future<void> memberAction(String uid, String action, {String? role}) async =>
      _call('POST', '/api/${await deviceId()}/members/$uid', body: {'action': action, 'role': ?role});

  static Future<Map<String, dynamic>> newInvite({bool owner = false}) async =>
      await _call('POST', '/api/${await deviceId()}/invites', body: {'role': owner ? 'owner' : 'member'})
          as Map<String, dynamic>;

  static Future<void> setName(String n) async {
    await _call('POST', '/api/me', body: {'name': n.trim()});
    await (await _p).setString('acc_name', n.trim());
    changed.value++;
  }

  static Future<void> changePassword(String oldPw, String newPw) async {
    final j = await _call('POST', '/api/me', body: {'password': oldPw, 'new_password': newPw}) as Map<String, dynamic>;
    if (j['token'] != null) await (await _p).setString('acc_token', '${j['token']}');
  }

  /// Нові запити на доступ, про які ще не сповіщали (для власника).
  static Future<List<Map>> newPending(Map<String, dynamic> me) async {
    final p = await _p;
    final seen = (p.getStringList('acc_pending_seen') ?? []).toSet();
    final pend = ((me['pending'] as List?) ?? []).cast<Map>();
    final fresh = pend.where((m) => !seen.contains('${m['dev']}/${m['id']}')).toList();
    await p.setStringList('acc_pending_seen', pend.map((m) => '${m['dev']}/${m['id']}').toList());
    return fresh;
  }
}

class AccountError implements Exception {
  AccountError(this.message, {this.code = 0});
  final String message;
  final int code;
  @override
  String toString() => message;
}
