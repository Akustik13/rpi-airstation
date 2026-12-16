import 'package:shared_preferences/shared_preferences.dart';

import 'connector.dart';

/// Адреси нашого сервера за замовчуванням (NAS: зовнішня через проксі і в домашній мережі).
const kDefaultCloudHost = 'https://akustik.synology.me:567';
const kDefaultLanHost = 'http://192.168.2.123:8095';
const kDefaultDeviceId = 'airstation-pi5';

/// Дані з QR на станції: `airstation://pair?v=1&name=…&mac=…&pin=…&ip=…&id=…&host=…&port=…&tls=…&user=…&pass=…`
/// (+ необов'язкові appuser/apppass — логін для завантаження фото через сервер).
class PairInfo {
  PairInfo(this.q);
  final Map<String, String> q;

  String _s(String k) => (q[k] ?? '').trim();
  String get name => _s('name');
  String get mac => _s('mac').toUpperCase();
  String get pin => _s('pin');
  String get id => _s('id');
  String get host => _s('host');
  bool get hasCloud => host.isNotEmpty && id.isNotEmpty;
  bool get hasBle => name.isNotEmpty || mac.isNotEmpty;

  static PairInfo? parse(String raw) {
    final u = Uri.tryParse(raw.trim());
    if (u == null || u.scheme.toLowerCase() != 'airstation') return null;
    if (u.host.toLowerCase() != 'pair' && u.path.replaceAll('/', '').toLowerCase() != 'pair') return null;
    final info = PairInfo(u.queryParameters);
    if (!info.hasBle && !info.hasCloud) return null;
    return info;
  }

  /// Що знайдено — коротко для показу.
  List<String> summary() => [
        if (hasBle) 'Bluetooth: ${name.isNotEmpty ? name : mac}',
        if (q.containsKey('pin')) pin.isEmpty ? 'PIN не потрібен' : 'PIN: збережено',
        if (hasCloud) 'Інтернет: ${Uri.tryParse(host)?.host ?? host} · $id',
      ];

  /// Зберегти все в налаштування телефона (далі Connector підключиться сам).
  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    if (q.containsKey('pin')) {
      if (pin.isEmpty) {
        await p.remove('pin');
      } else {
        await p.setString('pin', pin);
      }
    }
    if (mac.isNotEmpty) await p.setString('last_ble', mac);
    if (name.isNotEmpty) await p.setString('last_ble_name', name);
    if (hasCloud) {
      await p.setString('cloud_host', host);
      await p.setString('cloud_device_id', id);
      if (_s('port').isNotEmpty) await p.setString('cloud_port', _s('port'));
      if (_s('tls').isNotEmpty) await p.setBool('cloud_tls', _s('tls') != '0');
      await p.setString('cloud_user', _s('user'));
      await p.setString('cloud_pass', q['pass'] ?? '');
    }
    if (_s('appuser').isNotEmpty) {
      await p.setString('hub_user', _s('appuser'));
      await p.setString('hub_pass', q['apppass'] ?? '');
    }
    await Connector.refreshPhoneCloud();
  }
}
