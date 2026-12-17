import 'dart:async';

import '../services/presence.dart';
import 'transport.dart';

class CloudConfig {
  CloudConfig({required this.host, this.port = 8883, this.tls = true, this.user = '', this.pass = '', required this.deviceId});
  final String host, user, pass, deviceId;
  final int port;
  final bool tls;
}

class CloudTransport implements Transport {
  CloudTransport(this.cfg, {this.presence});
  final CloudConfig cfg;
  final PhoneId? presence;
  bool brokerUp = false;
  String? peerStatus;
  num? lastStateTs;
  static Future<bool> hostResolves(String host) async => true;
  @override
  String get label => 'Хмара · ${cfg.deviceId}';
  @override
  Stream<Map<String, dynamic>> get messages => const Stream.empty();
  @override
  Stream<bool> get alive => const Stream.empty();
  @override
  Future<void> open() async => throw UnsupportedError('Хмара недоступна в цій збірці');
  @override
  Future<void> close() async {}
  @override
  Future<void> send(Map<String, dynamic> msg) async {}
}
