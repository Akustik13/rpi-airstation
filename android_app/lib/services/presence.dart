import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:shared_preferences/shared_preferences.dart';

/// Хто цей телефон для сервера і станції: постійний id + зрозуміла назва.
/// Публікується retained у `airstation/<id>/app/<phone_id>` з LWT (docs/PROTOCOL.md §5.3) —
/// так станція й веб-панель бачать, що телефон на сервері, і малюють схему з'єднань.
class PhoneId {
  const PhoneId(this.id, this.name);
  final String id, name;

  static PhoneId? _me;

  /// Уже відомий id (після першого [me]) — щоб не показувати себе серед «інших телефонів».
  static PhoneId? get cached => _me;

  static Future<PhoneId> me() async {
    if (_me != null) return _me!;
    final p = await SharedPreferences.getInstance();
    var id = p.getString('phone_id');
    if (id == null || id.isEmpty) {
      final r = Random.secure();
      id = 'ph-${List.generate(8, (_) => r.nextInt(36).toRadixString(36)).join()}';
      await p.setString('phone_id', id);
    }
    var name = p.getString('phone_name') ?? '';
    if (name.isEmpty) name = await _model();
    return _me = PhoneId(id, name.isEmpty ? 'Телефон' : name);
  }

  static Future<String> _model() async {
    if (kIsWeb) return 'Браузер';
    try {
      final a = await DeviceInfoPlugin().androidInfo;
      final brand = a.manufacturer.isEmpty ? '' : '${a.manufacturer[0].toUpperCase()}${a.manufacturer.substring(1)} ';
      return '$brand${a.model}'.trim();
    } catch (e) {
      debugPrint('[conn] назва телефона: $e');
      return '';
    }
  }

  /// Тіло повідомлення присутності.
  Map<String, dynamic> payload({required bool on, bool ble = false}) => {
        'on': on ? 1 : 0,
        'name': name,
        'ble': ble ? 1 : 0,
        'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      };
}
