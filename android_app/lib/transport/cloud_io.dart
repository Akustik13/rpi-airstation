import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import '../services/account.dart';
import '../services/presence.dart';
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
  /// [presence] — лише для «живого» підключення з додатка (не для фонових віджетів):
  /// телефон оголошує себе на сервері, щоб станція й веб-панель бачили, хто онлайн.
  CloudTransport(this.cfg, {this.presence});

  final CloudConfig cfg;
  final PhoneId? presence;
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
    // '<ID телефона>~<випадкове>': сервер показує власнику, з якого телефона зайшли,
    // а різні з'єднання (додаток, віджет у фоні) не витісняють одне одного
    final cid = '${await Account.clientId()}~${Random().nextInt(1 << 30).toRadixString(36)}';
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
    final pr = presence;
    final conn = MqttConnectMessage().withClientIdentifier(cid).startClean();
    if (pr != null) {
      // LWT: якщо телефон зникне без «до побачення» (вбили процес, пропала мережа) —
      // брокер сам опублікує «офлайн» після keepAlive.
      conn
          .withWillTopic(_t('app/${pr.id}'))
          .withWillMessage(jsonEncode(pr.payload(on: false)))
          .withWillQos(MqttQos.atLeastOnce)
          .withWillRetain();
      c.onAutoReconnected = _announce;
    }
    c.connectionMessage = conn;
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
    _announce();
  }

  void _announce({bool on = true}) {
    final c = _c, pr = presence;
    if (c == null || pr == null) return;
    try {
      final b = MqttClientPayloadBuilder()..addUTF8String(jsonEncode(pr.payload(on: on)));
      c.publishMessage(_t('app/${pr.id}'), MqttQos.atLeastOnce, b.payload!, retain: true);
    } catch (e) {
      debugPrint('[conn] присутність: $e');
    }
  }

  @override
  Future<void> send(Map<String, dynamic> msg) async {
    final c = _c;
    if (c == null) throw Exception('Хмара не підключена');
    // хмара саме перепідключається (телефон прокинувся, змінилась мережа) — зачекати кілька секунд,
    // а не віддавати людині англійську помилку mqtt «must be in the Connected state»
    for (var i = 0; i < 24 && c.connectionStatus?.state != MqttConnectionState.connected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (_c != c) throw Exception('Хмара не підключена');
    }
    if (c.connectionStatus?.state != MqttConnectionState.connected) {
      throw Exception('Хмара перепідключається — спробую ще раз');
    }
    final b = MqttClientPayloadBuilder()..addUTF8String(jsonEncode(msg));
    c.publishMessage(_t('cmd'), MqttQos.atLeastOnce, b.payload!);
  }

  @override
  Future<void> close() async {
    if (presence != null && _c?.connectionStatus?.state == MqttConnectionState.connected) {
      _announce(on: false);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    _c?.disconnect();
    _c = null;
  }
}
