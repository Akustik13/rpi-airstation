import 'dart:async';

/// "Труба" до станції: BLE, хмара (MQTT) або демо. Протокол однаковий — docs/PROTOCOL.md.
abstract class Transport {
  /// Підпис для UI, напр. "BLE · AirStation" або "Хмара · airstation-pi5".
  String get label;

  /// Вхідні повідомлення від станції (відповіді з id та події ev).
  Stream<Map<String, dynamic>> get messages;

  /// false — зв'язок втрачено.
  Stream<bool> get alive;

  Future<void> open();
  Future<void> close();
  Future<void> send(Map<String, dynamic> msg);
}
