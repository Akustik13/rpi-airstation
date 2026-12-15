import 'dart:async';
import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import 'transport.dart';

/// Nordic UART Service — див. docs/PROTOCOL.md §6.
final Guid nusService = Guid('6e400001-b5a3-f393-e0a9-e50e24dcca9e');
final Guid nusRx = Guid('6e400002-b5a3-f393-e0a9-e50e24dcca9e'); // ми пишемо
final Guid nusTx = Guid('6e400003-b5a3-f393-e0a9-e50e24dcca9e'); // станція нотифікує

class BleTransport implements Transport {
  BleTransport(this.device, {String? name}) : _name = name; // ignore: prefer_initializing_formals

  final BluetoothDevice device;
  final String? _name;
  final _msgs = StreamController<Map<String, dynamic>>.broadcast();
  final _alive = StreamController<bool>.broadcast();
  final List<int> _buf = [];
  BluetoothCharacteristic? _rx;
  StreamSubscription? _notifySub, _connSub;
  Future<void> _writeChain = Future.value();

  @override
  String get label {
    final n = _name ?? device.platformName;
    return 'BLE · ${n.isEmpty ? device.remoteId.str : n}';
  }

  @override
  Stream<Map<String, dynamic>> get messages => _msgs.stream;

  @override
  Stream<bool> get alive => _alive.stream;

  @override
  Future<void> open() async {
    await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 15));
    final services = await device.discoverServices();
    final svc = services.where((s) => s.uuid == nusService).firstOrNull;
    if (svc == null) {
      await device.disconnect();
      throw Exception('На пристрої немає сервісу AirStation (Nordic UART)');
    }
    _rx = svc.characteristics.firstWhere((c) => c.uuid == nusRx);
    final tx = svc.characteristics.firstWhere((c) => c.uuid == nusTx);
    _notifySub = tx.onValueReceived.listen(_onBytes);
    device.cancelWhenDisconnected(_notifySub!);
    await tx.setNotifyValue(true);
    _connSub = device.connectionState.listen((s) {
      if (s == BluetoothConnectionState.disconnected) _alive.add(false);
    });
  }

  void _onBytes(List<int> data) {
    _buf.addAll(data);
    if (_buf.length > 65536) _buf.clear();
    int nl;
    while ((nl = _buf.indexOf(10)) >= 0) {
      final line = utf8.decode(_buf.sublist(0, nl), allowMalformed: true).trim();
      _buf.removeRange(0, nl + 1);
      if (line.isEmpty) continue;
      try {
        final m = jsonDecode(line);
        if (m is Map<String, dynamic>) _msgs.add(m);
      } catch (_) {/* сміття — пропускаємо */}
    }
  }

  @override
  Future<void> send(Map<String, dynamic> msg) {
    // запис послідовно, щоб шматки різних повідомлень не перемішались
    _writeChain = _writeChain.then((_) => _write(msg), onError: (_) => _write(msg));
    return _writeChain;
  }

  Future<void> _write(Map<String, dynamic> msg) async {
    final rx = _rx;
    if (rx == null) throw Exception('BLE не підключено');
    final bytes = utf8.encode('${jsonEncode(msg)}\n');
    final chunk = (device.mtuNow - 3).clamp(20, 509);
    final noResp = rx.properties.writeWithoutResponse;
    for (var i = 0; i < bytes.length; i += chunk) {
      final end = (i + chunk < bytes.length) ? i + chunk : bytes.length;
      await rx.write(bytes.sublist(i, end), withoutResponse: noResp);
    }
  }

  @override
  Future<void> close() async {
    await _connSub?.cancel();
    await _notifySub?.cancel();
    try {
      await device.disconnect();
    } catch (_) {}
  }
}
