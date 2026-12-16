import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'connector.dart';
import 'pairing.dart';

/// Дані для підключення станції до нашого сервера.
class Provision {
  Provision({
    required this.host,
    required this.id,
    required this.user,
    required this.pass,
    this.port = 443,
    this.tls = true,
    this.appUser = '',
  });
  final String host, id, user, pass;

  /// Логін додатку на сервері (новий сервер повертає його, щоб вистачало лише пароля).
  final String appUser;
  final int port;
  final bool tls;

  Map<String, String> toSettings() => {
    'cloud_enabled': '1',
    'cloud_host': host,
    'cloud_port': '$port',
    'cloud_tls': tls ? '1' : '0',
    'cloud_user': user,
    'cloud_pass': pass,
    'cloud_device_id': id,
  };
}

/// Сервер ще не вміє віддавати пароль станції (старий образ) — треба ввести вручну.
class ProvisionUnsupported implements Exception {}

/// Сервер не прийняв пароль. [needLogin] — ми не передавали логін, а старий сервер його вимагає.
class ProvisionAuth implements Exception {
  ProvisionAuth(this.needLogin);
  final bool needLogin;
  @override
  String toString() => needLogin ? 'сервер просить ще й логін' : 'невірний пароль (або логін)';
}

/// Чи станція вже підключена до хмари (за її налаштуваннями).
bool stationCloudReady(Station st) =>
    st.settings['cloud_enabled'] == '1' &&
    (st.settings['cloud_pass'] ?? '').isNotEmpty &&
    (st.settings['cloud_host'] ?? '').isNotEmpty;

Uri _base(String host) {
  final u = Uri.parse(host.trim());
  return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : null);
}

/// `GET /api/<id>/provision` з логіном веб-панелі → логін/пароль станції.
Future<Provision> fetchProvision(String host, String id, String user, String pass) async {
  final r = await http
      .get(
        _base(host).replace(path: '/api/$id/provision'),
        headers: {'Authorization': 'Basic ${base64Encode(utf8.encode('$user:$pass'))}'},
      )
      .timeout(const Duration(seconds: 15));
  if (r.statusCode == 401 || r.statusCode == 403) throw ProvisionAuth(user.isEmpty);
  if (r.statusCode == 404 || r.statusCode == 405) throw ProvisionUnsupported();
  if (r.statusCode != 200) throw Exception('сервер: HTTP ${r.statusCode}');
  final j = jsonDecode(r.body) as Map<String, dynamic>;
  return Provision(
    host: '${j['host'] ?? host}',
    id: '${j['id'] ?? id}',
    user: '${j['user'] ?? id}',
    pass: '${j['pass'] ?? ''}',
    port: int.tryParse('${j['port'] ?? 443}') ?? 443,
    tls: '${j['tls'] ?? 1}' != '0',
    appUser: '${j['app_user'] ?? user}',
  );
}

/// Записати все на станцію (якщо [toStation]) і в телефон. Телефон далі ходить під логіном веб-панелі.
Future<bool> applyProvision(
  Station st,
  Provision p, {
  String appUser = '',
  String appPass = '',
  bool toStation = true,
}) async {
  if (toStation) {
    final ok = await st.saveSettings(p.toSettings());
    if (!ok) return false;
  }
  final sp = await SharedPreferences.getInstance();
  await sp.setString('cloud_host', p.host);
  await sp.setString('cloud_port', '${p.port}');
  await sp.setBool('cloud_tls', p.tls);
  await sp.setString('cloud_device_id', p.id);
  await sp.setString('cloud_user', appUser.isNotEmpty ? appUser : p.user);
  await sp.setString('cloud_pass', appUser.isNotEmpty ? appPass : p.pass);
  if (appUser.isNotEmpty) {
    await sp.setString('hub_user', appUser);
    await sp.setString('hub_pass', appPass);
  }
  await Connector.refreshPhoneCloud();
  debugPrint('[conn] хмара збережена в телефоні: ${p.host} id=${p.id} user=${appUser.isNotEmpty ? appUser : p.user}');
  return true;
}

String defaultHost(Station st) {
  final h = st.settings['cloud_host'] ?? '';
  return h.startsWith('http') ? h : kDefaultCloudHost;
}

String defaultId(Station st) {
  final h = st.settings['cloud_device_id'] ?? '';
  return h.isNotEmpty ? h : kDefaultDeviceId;
}
