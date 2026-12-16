import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'demo_schema.dart';
import 'transport.dart';

/// Імітація станції без заліза — щоб подивитися додаток.
class DemoTransport implements Transport {
  final _msgs = StreamController<Map<String, dynamic>>.broadcast();
  final _rnd = Random(7);
  Timer? _sub;
  String _screen = 'air';
  bool _on = true;
  int _bright = 80;
  late final Map<String, dynamic> _set = {
    'bright_mode': 'schedule', 'bright_day': '100', 'bright_night': '25',
    'bright_from': '23:00', 'bright_to': '07:00', 'screen_off': '1',
    'screen_off_from': '01:00', 'screen_off_to': '06:00', 'wake_sec': '60',
    'slideshow': '1', 'slideshow_sec': '20', 'gauge_auto': '1', 'pressure_unit': 'hpa',
    'loc_name': 'Мюнхен', 'lat': '48.14', 'lon': '11.68', 'altitude_m': '520',
    'gauge_p_mode': 'auto', 'gauge_style': Uri.base.queryParameters['style'] ?? 'scan', 'gauge_p_span': '24', 'gauge_p_min': '990', 'gauge_p_max': '1030', 'ptrend_h': '3',
    'cloud_enabled': '0', 'cloud_host': '', 'cloud_port': '8883', 'cloud_tls': '1',
    'cloud_user': '', 'cloud_pass': '', 'cloud_device_id': 'airstation-pi5',
    'remote_pin': '', 'ble_ctl': '1', 'ble_name': 'AirStation', 'carousel': 'air,wx1,wx2,wx4,wx',
    'main_graph': 'co2', 'main_graph_style': 'bars', 'box1': 'co2', 'box2': 'voc_index', 'box3': 'nox_index',
    'box1_style': '', 'box2_style': '', 'box3_style': '', 'env_t_style': 'line', 'env_h_style': 'line', 'env_p_style': 'gauge', 'screen_id': 'air',
  };
  static const _screens = ['air', 'wx1', 'wx2', 'wx4', 'wx', 'grid:astro_grid'];

  @override
  String get label => 'Демо (без станції)';
  @override
  Stream<Map<String, dynamic>> get messages => _msgs.stream;
  @override
  Stream<bool> get alive => const Stream.empty();
  @override
  Future<void> open() async => Future.delayed(const Duration(milliseconds: 300));
  @override
  Future<void> close() async => _sub?.cancel();

  double _wave(double base, double amp, double period, [double noise = 0]) {
    final t = DateTime.now().millisecondsSinceEpoch / 1000;
    return base + amp * sin(t / period) + noise * (_rnd.nextDouble() - 0.5);
  }

  Map<String, dynamic> _state() => {
        'ts': DateTime.now().millisecondsSinceEpoch / 1000,
        'ver': '6.39', 'name': 'AirStation', 'screen': _screen,
        'display_on': _on, 'brightness': _bright,
        'sensors': {
          'temperature': double.parse(_wave(22.4, 0.6, 300, 0.1).toStringAsFixed(1)),
          'humidity': double.parse(_wave(43, 3, 500, 0.5).toStringAsFixed(1)),
          'pressure': double.parse(_wave(1013.2, 1.2, 900).toStringAsFixed(1)),
          'co2': _wave(720, 180, 200, 10).round(),
          'voc_index': _wave(110, 30, 250, 4).round(),
          'nox_index': 1,
          'pm1_0': double.parse(_wave(3, 1, 120, 0.3).toStringAsFixed(1)),
          'pm2_5': double.parse(_wave(5, 2, 140, 0.3).toStringAsFixed(1)),
          'pm4_0': double.parse(_wave(6, 2, 150, 0.3).toStringAsFixed(1)),
          'pm10': double.parse(_wave(7, 2, 160, 0.3).toStringAsFixed(1)),
          'aqi': _wave(38, 10, 400, 2).round(),
        },
        'status': {'ble': 'advertising', 'cloud': 'off'},
        'outdoor': {'temperature': -2.4, 'humidity': 81, 'battery': 92, 'rssi': -70, 'age': 14},
      };

  @override
  Future<void> send(Map<String, dynamic> m) async {
    await Future.delayed(const Duration(milliseconds: 80));
    final a = (m['args'] as Map?)?.cast<String, dynamic>() ?? {};
    dynamic data;
    switch (m['op']) {
      case 'hello':
        data = {'proto': 1, 'name': 'AirStation', 'ver': '6.39', 'caps': [], 'auth_required': false};
      case 'state':
        data = _state();
      case 'screens':
        final car = '${_set['carousel']}'.split(',').where((e) => e.isNotEmpty).toList();
        data = {
          'current': _screen,
          'list': car,
          'all': [
            for (final id in [...car, ..._screens.where((e) => !car.contains(e))]) {'id': id, 'name': id, 'on': car.contains(id)},
          ],
        };
      case 'settings_schema':
        data = {'items': jsonDecode(demoSchemaJson)};
      case 'screen_shot':
        _msgs.add({'id': m['id'], 'ok': false, 'err': 'unknown_op'});
        return;
      case 'screen':
        final to = a['to'] as String;
        var i = _screens.indexOf(_screen);
        if (to == 'next') {
          i = (i + 1) % _screens.length;
        } else if (to == 'prev') {
          i = (i - 1 + _screens.length) % _screens.length;
        } else {
          i = max(0, _screens.indexOf(to));
        }
        _screen = _screens[i];
        data = {'current': _screen};
      case 'display':
        _on = a['on'] == true;
        data = {'on': _on};
      case 'brightness':
        _bright = (a['v'] as num).round();
        _set['bright_mode'] = 'const';
        data = {'v': _bright};
      case 'settings_get':
        data = Map<String, dynamic>.from(_set);
      case 'settings_set':
        final v = (a['values'] as Map).cast<String, dynamic>();
        _set.addAll(v.map((k, x) => MapEntry(k, '$x')));
        data = {'applied': v, 'rejected': {}};
      case 'history':
        final now = DateTime.now().millisecondsSinceEpoch / 1000;
        final hours = (a['hours'] as num?) ?? 24;
        final n = (a['points'] as num?)?.toInt() ?? 120;
        final base = const {
              'co2': 650.0, 'temperature': 22.0, 'humidity': 44.0, 'pressure': 1012.0, 'voc_index': 100.0,
              'nox_index': 2.0, 'aqi': 35.0, 'pm1_0': 3.0, 'pm2_5': 5.0, 'pm4_0': 6.0, 'pm10': 7.0,
            }[a['key']] ??
            10.0;
        final ph = (a['key'] as String).length.toDouble();
        final amp = a['key'] == 'pressure' ? 0.008 : (a['key'] == 'temperature' ? 0.3 : 1.0);
        data = {
          'key': a['key'],
          'pts': List.generate(n, (i) {
            final t = now - hours * 3600 * (1 - i / n);
            return [t, double.parse((base * (1 + amp * (0.12 * sin(i / 9 + ph) + 0.05 * sin(i / 3.1) + 0.03 * _rnd.nextDouble()))).toStringAsFixed(1))];
          }),
        };
      case 'astro':
        final now = DateTime.now().millisecondsSinceEpoch / 1000;
        data = {
          'ts': now,
          'moon': {'illum': 41, 'age_d': 6.5, 'phase': 0.22, 'idx': 2, 'name': 'Перша чверть', 'waxing': true},
          'sun': {'rise': '07:58', 'set': '16:21'},
          'kp': {
            'now': 3.7, 'status': 'спокійно', 'storm': null,
            'hist': List.generate(8, (i) => [now - (7 - i) * 10800, [2.0, 2.3, 3.0, 4.3, 3.7, 2.7, 3.3, 3.7][i]]),
            'days': [
              {'date': '2026-12-15', 'max': 5.0}, {'date': '2026-12-16', 'max': 3.7}, {'date': '2026-12-17', 'max': 2.7},
            ],
          },
          'aurora': {'possible': false, 'need_kp': 8, 'text': 'Аврора — за Kp ≥ 8 (зараз 4)'},
          'retro': [
            {
              'planet': 'Юпітер', 'glyph': '♃', 'from': '15.11', 'to': '31.12', 'days_left': 16, 'progress': 0.65,
              'phase': 'середина', 'area': 'Навчання, подорожі, великі плани',
              'advice': 'Добрий час переглянути плани, а не починати нові великі справи.',
            },
          ],
          'forecast': 'Спокійний день: магнітне поле стабільне, тиск без різких змін.',
          'tip': 'Провітрюйте вранці: CO₂ за ніч зростає, а свіже повітря додає бадьорості.',
          'disclaimer': 'для настрою, не медична порада',
        };
      case 'diag':
        data = {
          'status': {'ble': 'advertising', 'cloud': 'off'},
          'ble': {
            'state': 'advertising', 'detail': 'реклама активна', 'hint': '', 'address': 'D8:3A:DD:00:00:01',
            'clients': 0, 'bluez': '5.66',
            'checks': [
              {'id': 'adapter', 'ok': true, 'title': 'Адаптер hci0 увімкнено', 'detail': ''},
              {'id': 'libs', 'ok': true, 'title': 'python3-dbus, python3-gi', 'detail': ''},
              {'id': 'gatt', 'ok': true, 'title': 'GATT-сервіс зареєстровано', 'detail': ''},
              {'id': 'adv', 'ok': true, 'title': 'Реклама «AirStation»', 'detail': ''},
            ],
            'log': ['ble: GATT registered', 'ble: advertising as "AirStation"'],
          },
        };
      case 'subscribe':
        _sub?.cancel();
        final iv = (a['interval'] as num?)?.toInt() ?? 5;
        _sub = Timer.periodic(Duration(seconds: iv), (_) => _msgs.add({'ev': 'state', 'data': _state()}));
        data = {'interval': iv};
      default:
        data = {};
    }
    _msgs.add({'id': m['id'], 'ok': true, 'data': data});
  }
}
