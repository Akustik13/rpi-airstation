import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import 'transport.dart';

class CloudConfig {
  CloudConfig({required this.host, this.port = 8883, this.tls = true, this.user = '', this.pass = '', required this.deviceId});
  final String host, user, pass, deviceId;
  final int port;
  final bool tls;
}

/// Телефон пише в `airstation/{id}/cmd`, читає `/resp`, `/state` (retained), `/status`.
class CloudTransport implements Transport {
  CloudTransport(this.cfg);

  final CloudConfig cfg;
  final _msgs = StreamController<Map<String, dynamic>>.broadcast();
  final _alive = StreamController<bool>.broadcast();
  MqttServerClient? _c;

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
    final c = MqttServerClient.withPort(cfg.host, cid, cfg.port)
      ..secure = cfg.tls
      ..keepAlivePeriod = 30
      ..autoReconnect = true
      ..logging(on: false)
      ..onDisconnected = (() => _alive.add(false));
    c.connectionMessage = MqttConnectMessage().withClientIdentifier(cid).startClean();
    _c = c;
    await c.connect(cfg.user.isEmpty ? null : cfg.user, cfg.pass.isEmpty ? null : cfg.pass);
    if (c.connectionStatus?.state != MqttConnectionState.connected) {
      throw Exception('Брокер не прийняв з\'єднання: ${c.connectionStatus}');
    }
    c.updates!.listen((events) {
      for (final e in events) {
        final p = e.payload as MqttPublishMessage;
        final text = utf8.decode(p.payload.message, allowMalformed: true);
        if (e.topic.endsWith('/status')) {
          _alive.add(text == 'online');
          continue;
        }
        try {
          final m = jsonDecode(text);
          if (m is Map<String, dynamic>) _msgs.add(m);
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
