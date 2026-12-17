import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import 'transport.dart';

class CloudConfig {
  CloudConfig({required this.host, this.port = 8883, this.tls = true, this.user = '', this.pass = '', required this.deviceId});
  final String host, user, pass, deviceId;
  final int port;
  final bool tls;
}

/// Сервер за HTTPS-проксі: `https://домен` → `wss://домен/mqtt` (MQTT через WebSocket, порт 443).
/// Повертає null для звичайного хоста брокера.
String? wsUrl(String host) {
  final h = host.trim();
  final u = Uri.tryParse(h);
  if (u == null || !const {'https', 'wss', 'http', 'ws'}.contains(u.scheme) || u.host.isEmpty) return null;
  final scheme = (u.scheme == 'http' || u.scheme == 'ws') ? 'ws' : 'wss';
  final path = (u.path.isEmpty || u.path == '/') ? '/mqtt' : u.path;
  return '$scheme://${u.host}${u.hasPort ? ':${u.port}' : ''}$path';
}

/// Порт для WebSocket: mqtt_client підставляє його в URL замість порту з адреси,
/// тож беремо порт із самої адреси (https://домен:567 → 567), інакше 443/80.
/// Поле «Порт» (8883/443 зі станції) для https-адреси не використовується.
int wsPort(String host) {
  final u = Uri.parse(wsUrl(host)!);
  if (u.hasPort && u.port > 0) return u.port;
  return u.scheme == 'ws' ? 80 : 443;
}

/// Телефон пише в `airstation/{id}/cmd`, читає `/resp`, `/state` (retained), `/status`.
class CloudTransport implements Transport {
  CloudTransport(this.cfg);

  final CloudConfig cfg;
  final _msgs = StreamController<Map<String, dynamic>>.broadcast();
  final _alive = StreamController<bool>.broadcast();
  MqttServerClient? _c;

  /// Для діагностики, чому не вдалося: чи підключився сервер, що в retained `/status`, `ts` останнього стану.
  bool brokerUp = false;
  String? peerStatus;
  num? lastStateTs;

  /// Чи резолвиться адреса сервера (відрізняє «немає інтернету» від «сервер не відповідає»).
  static Future<bool> hostResolves(String host) async {
    final h = Uri.tryParse(host.contains('://') ? host : 'x://$host')?.host ?? host;
    try {
      return (await InternetAddress.lookup(h).timeout(const Duration(seconds: 4))).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  String _t(String part) => 'airstation/${cfg.deviceId}/$part';

  @override
  String get label => 'Хмара · ${cfg.deviceId}';

  @override
  Stream<Map<String, dynamic>> get messages => _msgs.stream;

  @override
  Stream<bool> get alive => _alive.stream;

  @override
  Future<void> open() async {
    final cid = 'as-app-${Random().nextInt(1 << 30)}';
    final ws = wsUrl(cfg.host);
    final c = (ws != null
        ? (MqttServerClient.withPort(ws, cid, wsPort(cfg.host))
          ..useWebSocket = true
          ..websocketProtocols = MqttClientConstants.protocolsSingleDefault)
        : (MqttServerClient.withPort(cfg.host, cid, cfg.port)..secure = cfg.tls))
      ..keepAlivePeriod = 30
      ..autoReconnect = true
      ..logging(on: false)
      ..onDisconnected = (() => _alive.add(false));
    c.connectionMessage = MqttConnectMessage().withClientIdentifier(cid).startClean();
    _c = c;
    debugPrint('[conn] MQTT ${ws != null ? 'WebSocket $ws (порт ${wsPort(cfg.host)})' : '${cfg.host}:${cfg.port} tls=${cfg.tls}'} '
        'user=${cfg.user.isEmpty ? '-' : cfg.user} id=${cfg.deviceId}');
    try {
      await c.connect(cfg.user.isEmpty ? null : cfg.user, cfg.pass.isEmpty ? null : cfg.pass);
    } catch (e) {
      debugPrint('[conn] MQTT помилка: $e (${c.connectionStatus})');
      rethrow;
    }
    if (c.connectionStatus?.state != MqttConnectionState.connected) {
      debugPrint('[conn] MQTT відмова: ${c.connectionStatus}');
      final rc = c.connectionStatus?.returnCode;
      throw Exception(rc == MqttConnectReturnCode.badUsernameOrPassword || rc == MqttConnectReturnCode.notAuthorized
          ? 'сервер не прийняв логін/пароль'
          : 'Брокер не прийняв з\'єднання: ${c.connectionStatus}');
    }
    debugPrint('[conn] MQTT підключено');
    brokerUp = true;
    c.updates!.listen((events) {
      for (final e in events) {
        final p = e.payload as MqttPublishMessage;
        final text = utf8.decode(p.payload.message, allowMalformed: true);
        if (e.topic.endsWith('/status')) {
          peerStatus = text;
          _alive.add(text == 'online');
          _msgs.add({'ev': 'peer', 'status': text});
          continue;
        }
        try {
          final m = jsonDecode(text);
          if (m is Map<String, dynamic>) {
            if (m['ev'] == 'state' && m['data'] is Map && (m['data'] as Map)['ts'] is num) {
              lastStateTs = (m['data'] as Map)['ts'] as num;
            }
            _msgs.add(m);
          }
        } catch (_) {}
      }
    });
    c.subscribe(_t('resp'), MqttQos.atLeastOnce);
    c.subscribe(_t('state'), MqttQos.atMostOnce);
    c.subscribe(_t('status'), MqttQos.atLeastOnce);
  }

  @override
  Future<void> send(Map<String, dynamic> msg) async {
    final c = _c;
    if (c == null) throw Exception('Хмара не підключена');
    final b = MqttClientPayloadBuilder()..addUTF8String(jsonEncode(msg));
    c.publishMessage(_t('cmd'), MqttQos.atLeastOnce, b.payload!);
  }

  @override
  Future<void> close() async {
    _c?.disconnect();
    _c = null;
  }
}
