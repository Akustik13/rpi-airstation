import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'demo_schema.dart';
import 'transport.dart';

/// Імітація станції без заліза — щоб подивитися додаток.
class DemoTransport implements Transport {
  String _wifiState = 'idle';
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
    'photo_frame': '0', 'photo_sec': '20', 'photo_fit': 'auto', 'photo_info_pos': 'bl', 'photo_info': '2', 'photo_sensors': 'outdoor,temperature,humidity,co2', 'photo_tag_vals': 'temperature,feels', 'photo_style': 'mini', 'photo_grid': '', 'photo_wx': '1', 'photo_layout': 'big', 'photo_alerts': '1', 'photo_fit_land': 'cover', 'photo_fit_port': 'fit', 'photo_order': 'seq', 'photo_mem_days': '1', 'photo_caption': '1', 'photo_geo': '1', 'photo_caption_pos': 'bc', 'photo_clock': '1', 'photo_time_fmt': '24', 'photo_date_fmt': 'short', 'photo_clock_size': 'l', 'kp_source': 'noaa', 'astro_astrology': '1', 'astro_zodiac': 'tropical', 'astro_retro_src': 'calc', 'astro_aspects': '1', 'astro_orb': '6', 'photo_fx': 'fade',
    'gauge_p_mode': 'auto', 'gauge_style': Uri.base.queryParameters['style'] ?? 'scan', 'gauge_p_span': '24', 'gauge_p_min': '990', 'gauge_p_max': '1030', 'ptrend_h': '3',
    'cloud_enabled': '0', 'cloud_host': '', 'cloud_port': '8883', 'cloud_tls': '1',
    'cloud_user': '', 'cloud_pass': '', 'cloud_device_id': 'airstation-pi5',
    'remote_pin': '', 'ble_ctl': '1', 'ble_name': 'AirStation', 'carousel': 'air,wx1,wx2,wx4,wx',
    'main_graph': 'co2', 'main_graph_style': 'bars', 'box1': 'co2', 'box2': 'voc_index', 'box3': 'nox_index',
    'box1_style': '', 'box2_style': '', 'box3_style': '', 'env_t_style': 'line', 'env_h_style': 'line', 'env_p_style': 'gauge', 'screen_id': 'air', 'start_mode': 'station',
    'simple_mode': '0', 'simple_rot_s': '30', 'amb_strip': 'bars', 'night_clock': '1', 'night_from': '22:00',
    'night_to': '07:00', 'lang': 'uk', 'temp_unit': 'c', 'pressure_mode': 'sea', 'graph_hours': '24',
    'wx_provider': 'om_best', 'outdoor_src': 'ble', 'cal_temperature': '-0.4', 'cal_humidity': '0', 'cal_pressure': '0',
    'cal_co2': '0', 'cal_voc_index': '0', 'cal_nox_index': '0', 'tag_show': '', 'tag_rotate_s': '8', 'ext_gap_n': '3',
    'ext_lost_n': '10', 'ext_macs': '', 'pm_clean_days': '7', 'pm_clean_hour': '3', 'pm_clean_settle': '60',
    'poll_sec': '5', 'temp_source': 'bmp280', 'i2c_bus': '1', 'time_mode': 'network', 'ota_after': 'restart',
    'menu_level': 'simple',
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

  /// ?demo=1&bad=1 — погане повітря у вітальні й сухо в спальні (знімки попереджень на Головній).
  static final bool _bad = Uri.base.queryParameters['bad'] == '1';

  /// ?demo=1&jump=1 — у спальні щойно різко зросла вологість (душ поруч): 34 → 68 %.
  static final bool _jump = Uri.base.queryParameters['jump'] == '1';

  Map<String, dynamic> _state() => {
        'ts': DateTime.now().millisecondsSinceEpoch / 1000,
        'ver': _otaVer, 'name': 'AirStation', 'screen': _screen, 'room': _set['station_room'] ?? 'Вітальня',
        'display_on': _on, 'brightness': _bright,
        'sensors': {
          'temperature': double.parse(_wave(22.4, 0.6, 300, 0.1).toStringAsFixed(1)),
          'humidity': double.parse(_wave(43, 3, 500, 0.5).toStringAsFixed(1)),
          'pressure': double.parse(_wave(1013.2, 1.2, 900).toStringAsFixed(1)),
          'co2': _bad ? 1480 : _wave(720, 180, 200, 10).round(),
          'voc_index': _bad ? 290 : _wave(110, 30, 250, 4).round(),
          'nox_index': 1,
          'pm1_0': double.parse(_wave(3, 1, 120, 0.3).toStringAsFixed(1)),
          'pm2_5': _bad ? 41.0 : double.parse(_wave(5, 2, 140, 0.3).toStringAsFixed(1)),
          'pm4_0': double.parse(_wave(6, 2, 150, 0.3).toStringAsFixed(1)),
          'pm10': double.parse(_wave(7, 2, 160, 0.3).toStringAsFixed(1)),
          'aqi': _wave(38, 10, 400, 2).round(),
        },
        'status': {'ble': 'advertising', 'cloud': 'off'},
        'outdoor': Uri.base.queryParameters['novals'] == '1' ? null : {'temperature': -2.4, 'humidity': 81, 'battery': 92, 'rssi': -70, 'age': 2, 'link': 'ok',
          'last': DateTime.now().millisecondsSinceEpoch ~/ 1000 - 2},
        // прив'язані мітки (PROTOCOL §7): «Надворі», спальня (пропуски), дитяча (немає зв'язку, батарея сідає),
        // брелок (не поруч — для брелока це норма)
        'ext': [
          for (final e in [
            {'mac': 'D4:8A:FC:12:9B:01', 'name': 'AirSensor 9B01', 'outdoor': true, 'sensor': 'BME280', 'fw': '1.4',
              'rssi': -71, 'age': 2, 'pwr': 'ok', 'vals': {'temperature': -2.4, 'humidity': 81, 'pressure': 1008.6, 'battery': 92}},
            {'mac': 'D4:8A:FC:12:7C:22', 'name': 'AirSensor 7C22', 'outdoor': false, 'sensor': 'BME688', 'fw': '1.4',
              'rssi': -86, 'age': 9, 'pwr': 'ok',
              'vals': {'temperature': double.parse(_wave(19.6, 0.4, 400).toStringAsFixed(1)), 'humidity': _bad ? 27 : (_jump ? 68 : 52), 'pressure': 1009.1,
                'battery': 78, 'gas_resistance': 184000}},
            {'mac': 'D4:8A:FC:12:3E:5A', 'name': 'AirSensor 3E5A', 'outdoor': false, 'sensor': 'BME280', 'fw': '1.3',
              'rssi': -88, 'age': 2400, 'pwr': 'low', 'vals': {'temperature': 23.1, 'humidity': 38, 'battery': 9, 'battery_low': 1}},
            {'mac': 'D4:8A:FC:12:B4:0C', 'name': 'AirSensor B40C', 'outdoor': false, 'sensor': 'BME280', 'fw': '1.9',
              'rssi': -90, 'age': 5400, 'pwr': 'ok', 'vals': {'temperature': 24.1, 'humidity': 45, 'battery': 71}},
          ])
            _x(e),
        ],
      };

  /// Кімната й тип міток (op ext_meta, станція 7.01).
  final Map<String, Map<String, String>> _extMeta = {
    'D4:8A:FC:12:9B:01': {'room': 'Надворі', 'kind': 'outdoor'},
    'D4:8A:FC:12:7C:22': {'room': 'Спальня', 'kind': 'room'},
    'D4:8A:FC:12:3E:5A': {'room': 'Дитяча', 'kind': 'room'},
    'D4:8A:FC:12:B4:0C': {'room': '', 'kind': 'carry'},
  };

  /// Поля зв'язку, як їх рахує станція: last, pkt_s, miss, link (ok · gaps ≥ 3 · lost ≥ 10 пропущених пакетів).
  Map<String, dynamic> _x(Map<String, dynamic> e0) {
    const pkt = 2;
    // ?demo=1&novals=1 — як після перезапуску станції: мітку «Надворі» давно не чути, значень станція не пам'ятає
    final e = e0['outdoor'] == true && Uri.base.queryParameters['novals'] == '1'
        ? {...e0, 'age': 3 * 3600, 'vals': <String, dynamic>{}}
        : e0;
    final age = e['age'] as int;
    final miss = age ~/ pkt;
    return {
      ...e,
      ...?_extMeta[e['mac']],
      'last': DateTime.now().millisecondsSinceEpoch ~/ 1000 - age,
      'pkt_s': pkt,
      'miss': miss,
      'link': miss >= 10 ? 'lost' : (miss >= 3 ? 'gaps' : 'ok'),
    };
  }

  final List<String> _photos = [
    '01_mountains_Rubihorn.jpg', '02_poppies_Edonia.jpg', '03_sunset_Halifax.jpg',
    '04_foggy_forest.jpg', '05_coast_El_Haouaria.jpg', '06_starry_sky.jpg', 'cloud/Карпати.jpg',
  ];
  String _photoCur = '03_sunset_Halifax.jpg';
  final Map<String, Map<String, dynamic>> _albums = {
    'a1': {'id': 'a1', 'name': 'Весілля', 'photos': <String>['03_sunset_Halifax.jpg', '05_coast_El_Haouaria.jpg'],
      'desc': 'Наш найкращий день', 'date': '2015-12-17', 'theme': false, 'cat': 'dates'},
    'a2': {'id': 'a2', 'name': 'Перший хліб', 'photos': <String>['04_foggy_forest.jpg'],
      'desc': 'Як ми вчилися пекти', 'date': '', 'theme': true, 'cat': 'hobby'},
  };

  Map<String, dynamic> _albumView(Map<String, dynamic> al) {
    final ps = (al['photos'] as List).cast<String>();
    return {...al, 'count': ps.length, 'cover': ps.isEmpty ? '' : ps.first, 'photos': List.of(ps)};
  }

  Map<String, dynamic> _demoAlbums() {
    Map<String, dynamic> it(String src, String t, String sub, List<String> ps) =>
        {'src': src, 'title': t, 'sub': sub, 'count': ps.length, 'cover': ps.first, 'photos': ps};
    final p = _photos;
    return {
      'albums': [for (final a in _albums.values) _albumView(a)],
      'auto': [
        {'id': 'auto:all', 'name': 'Усі фото', 'count': p.length, 'cover': p.first, 'photos': List.of(p)},
        {'id': 'auto:y2025', 'name': '2025', 'count': 4, 'cover': p[1], 'photos': p.sublist(0, 4)},
        {'id': 'auto:y2024', 'name': '2024', 'count': 3, 'cover': p[4], 'photos': p.sublist(4)},
        {'id': 'auto:gps', 'name': 'З місцем (GPS)', 'count': 3, 'cover': p[0], 'photos': [p[0], p[4], p[6]]},
      ],
      'memories': [
        {'id': 'otd', 'kind': 'otd', 'title': 'У цей день', 'sub': '3 роки тому', 'desc': '', 'count': 2, 'cover': p[5], 'photos': [p[5], p[2]]},
        {'id': 'trip:20240712', 'kind': 'trip', 'title': 'Яремче', 'sub': '12–16 лип 2024 · 3 фото', 'desc': '', 'count': 3, 'cover': p[6], 'photos': [p[6], p[0], p[3]]},
        {'id': 'hol:newyear', 'kind': 'holiday', 'title': 'Новий рік', 'sub': '3 р. · 9 фото', 'desc': 'Новорічні фото за різні роки', 'count': 2, 'cover': p[5], 'photos': [p[5], p[1]]},
        {'id': 'season:2024-w', 'kind': 'season', 'title': 'Зима 2024/25', 'sub': '14 фото', 'desc': '', 'count': 2, 'cover': p[3], 'photos': [p[3], p[5]]},
      ],
      'featured': ['otd', 'hol:newyear'],
      'cats': [
        {'id': 'vacation', 'title': 'Відпустки'}, {'id': 'holiday', 'title': 'Свята'}, {'id': 'family', 'title': "Сім'я"},
        {'id': 'dates', 'title': 'Особливі дати'}, {'id': 'hobby', 'title': 'Хобі й теми'}, {'id': 'other', 'title': 'Інше'},
      ],
      'categories': [
        {'id': 'vacation', 'title': 'Відпустки', 'count': 5, 'src': 'cat:vacation', 'cover': p[6], 'years': [
          {'year': 2025, 'src': 'cat:vacation:2025', 'items': [it('album:a9', 'Італія', 'Альбом · 12 фото', [p[4], p[2]])]},
          {'year': 2024, 'src': 'cat:vacation:2024', 'items': [
            it('mem:trip:20240712', 'Яремче', '12–16 лип 2024 · 3 фото', [p[6], p[0], p[3]]),
            it('mem:trip:20240203', 'Буковель', '3–7 лют 2024 · 8 фото', [p[3], p[5]]),
          ]},
        ]},
        {'id': 'holiday', 'title': 'Свята', 'count': 4, 'src': 'cat:holiday', 'cover': p[5], 'years': [
          {'year': 2025, 'src': 'cat:holiday:2025', 'items': [
            it('mem:hol:newyear@2025', 'Новий рік 2025', '5 фото', [p[5]]),
            it('mem:hol:easter@2025', 'Великдень 2025', '3 фото', [p[1]]),
          ]},
          {'year': 2024, 'src': 'cat:holiday:2024', 'items': [it('mem:hol:newyear@2024', 'Новий рік 2024', '4 фото', [p[2]])]},
        ]},
      ],
      'occasions': [
        {'id': 'date:a1', 'kind': 'date', 'album': 'a1', 'title': 'Весілля', 'desc': 'Наш найкращий день', 'sub': '11 років',
          'when': 'Завтра', 'eve': true, 'count': 2, 'cover': '03_sunset_Halifax.jpg', 'photos': ['03_sunset_Halifax.jpg', '05_coast_El_Haouaria.jpg']},
      ],
      'source': _set['photo_src'] ?? 'all',
      'source_title': (_set['photo_src'] ?? 'all') == 'all' ? 'Усі фото' : 'Підбірка',
      'indexed': 6, 'with_gps': 3,
    };
  }
  final Map<String, Map<String, dynamic>> _photoMeta = {
    '02_poppies_Edonia.jpg': {'rot': 0, 'fit': '', 'align': 'center', 'hidden': true},
  };

  /// Демо-«мініатюра»: BMP 48×30 з градієнтом неба й землі (без бібліотек кодування).
  static Uint8List _demoBmp(int i) {
    const w = 48, h = 30;
    const skies = [[120, 170, 230], [150, 190, 220], [250, 160, 120], [180, 190, 200], [90, 160, 220], [15, 20, 50], [130, 180, 240]];
    const lands = [[60, 110, 60], [200, 50, 40], [40, 50, 70], [60, 80, 60], [180, 120, 70], [40, 30, 30], [50, 90, 50]];
    final sky = skies[i.clamp(0, skies.length - 1)], land = lands[i.clamp(0, lands.length - 1)];
    final row = (w * 3 + 3) & ~3;
    final b = BytesData(54 + row * h);
    b.header(w, h, row);
    for (var y = 0; y < h; y++) {
      final fromTop = h - 1 - y; // BMP — знизу вгору
      final horizon = 18 + (4 * sin((0.0 + y) / 3)).round();
      for (var x = 0; x < w; x++) {
        final ground = fromTop > horizon - (x % 17 < 8 ? x % 17 : 17 - x % 17) ~/ 2;
        final c = ground ? land : sky;
        final k = ground ? 1.0 : 0.75 + 0.25 * fromTop / h;
        final o = 54 + y * row + x * 3;
        b.d[o] = (c[2] * k).round().clamp(0, 255);
        b.d[o + 1] = (c[1] * k).round().clamp(0, 255);
        b.d[o + 2] = (c[0] * k).round().clamp(0, 255);
      }
    }
    return b.d;
  }

  // оновлення станції (демо): 7.07 → 7.08, етапи по 1.5 с, перезапуск 6 с
  DateTime? _otaAt;
  String _otaVer = '7.07';
  Map<String, dynamic>? _ota(String name) {
    final now = DateTime.now();
    if (name == 'ota_apply') _otaAt ??= now;
    final base = <String, dynamic>{'local': _otaVer, 'remote': '7.08', 'avail': _otaVer != '7.08', 'busy': false,
        'job': '', 'checked_at': now.millisecondsSinceEpoch / 1000, 'apply': null};
    final at = _otaAt;
    if (at == null) return {...base, 'status': 'Доступно оновлення: 7.08'};
    const ph = ['Готую оновлення…', 'Завантаження…', 'Розпакування…', 'Перевірка коду…', 'Резервна копія…',
        'Застосування…', 'Встановлення бібліотек…'];
    final k = now.difference(at).inMilliseconds ~/ 1500;
    final run = {...base, 'busy': true, 'job': 'apply', if (name == 'ota_apply') 'started': true};
    if (k < ph.length) return {...run, 'status': ph[k]};
    if (k < ph.length + 1) {
      return {...run, 'status': 'Оновлено ✓ Перезавантаження…', 'apply': {'ok': true, 'msg': 'Оновлено. Перезапуск…'}};
    }
    if (k < ph.length + 5) return null;
    _otaVer = '7.08';
    return {...base, 'local': '7.08', 'avail': false, 'status': ''};
  }

  @override
  Future<void> send(Map<String, dynamic> m) async {
    await Future.delayed(const Duration(milliseconds: 80));
    final a = (m['args'] as Map?)?.cast<String, dynamic>() ?? {};
    dynamic data;
    switch (m['op']) {
      case 'hello':
        data = {'proto': 1, 'name': 'AirStation', 'ver': _otaVer, 'caps': [], 'auth_required': false};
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
              for (final (i, mx) in [3.7, 5.3, 2.7].indexed)
                {
                  'date': DateTime.now().add(Duration(days: i)).toIso8601String().substring(0, 10),
                  'max': mx,
                  'slots': [
                    for (var h = 0; h < 8; h++)
                      {
                        'ts': DateTime.now().add(Duration(days: i)).copyWith(hour: h * 3, minute: 0).millisecondsSinceEpoch ~/ 1000,
                        'kp': (mx - (h - 4).abs() * 0.4).clamp(1.0, 9.0),
                      },
                  ],
                  'storm': mx >= 5 ? {'level': 'G1', 'label': 'Слабка буря', 'expect': 'Можлива втома, головний біль у метеочутливих.', 'advice': 'Більше води й сну, менше кави.'} : null,
                },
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
          'location': a['lat'] is num
              ? {'name': '${a['name'] ?? 'Телефон'}', 'lat': a['lat'], 'lon': a['lon'], 'source': 'args'}
              : {'name': 'Київ', 'lat': 50.45, 'lon': 30.52, 'source': 'station'},
          'sky': {
            'astrology': _set['astro_astrology'] == '1',
            'bodies': [
              for (final b in const [
                ['sun', 'Сонце', '☉', 'Змієносець', false], ['moon', 'Місяць', '☽', 'Водолій', false],
                ['mercury', 'Меркурій', '☿', 'Стрілець', false], ['venus', 'Венера', '♀', 'Скорпіон', false],
                ['mars', 'Марс', '♂', 'Козеріг', false], ['jupiter', 'Юпітер', '♃', 'Близнюки', true],
                ['saturn', 'Сатурн', '♄', 'Риби', false], ['uranus', 'Уран', '♅', 'Телець', true],
                ['neptune', 'Нептун', '♆', 'Риби', false], ['pluto', 'Плутон', '♇', 'Козеріг', false],
              ])
                {'key': b[0], 'name': b[1], 'glyph': b[2], 'constellation': b[3], 'retro': b[4], 'speed': 0.5},
            ],
            'next_retro': [
              {'key': 'mercury', 'planet': 'Меркурій', 'glyph': '☿', 'start_date': '2027-02-26', 'in_days': 72},
              {'key': 'mars', 'planet': 'Марс', 'glyph': '♂', 'start_date': '2027-01-10', 'in_days': 25},
            ],
            if (_set['astro_astrology'] == '1') ...{
              'zodiac': _set['astro_zodiac'] ?? 'tropical',
              'sun_sign': {'sign': 'Стрілець', 'glyph': '♐', 'deg': '24°31′'},
              'moon_sign': {'sign': 'Водолій', 'glyph': '♒', 'deg': '3°10′', 'text': 'час для друзів і нових ідей'},
              'asc': {'sign': 'Лев', 'glyph': '♌', 'deg': '12°05′'},
              'mc': {'sign': 'Телець', 'glyph': '♉', 'deg': '2°48′'},
              'lunar_day': 7,
              'elements': {'Вогонь': 3, 'Земля': 3, 'Повітря': 2, 'Вода': 2},
              'planets': [
                {'key': 'sun', 'name': 'Сонце', 'glyph': '☉', 'sign': 'Стрілець', 'sign_glyph': '♐', 'deg': '24°31′'},
                {'key': 'moon', 'name': 'Місяць', 'glyph': '☽', 'sign': 'Водолій', 'sign_glyph': '♒', 'deg': '3°10′'},
                {'key': 'venus', 'name': 'Венера', 'glyph': '♀', 'sign': 'Скорпіон', 'sign_glyph': '♏', 'deg': '18°02′'},
              ],
              'aspects': [
                {'a_name': 'Сонце', 'b_name': 'Марс', 'name': 'секстиль', 'glyph': '⚹', 'kind': 'soft', 'orb': 1.2,
                  'text': 'енергія йде легко — добре для справ'},
                {'a_name': 'Місяць', 'b_name': 'Венера', 'name': 'квадрат', 'glyph': '□', 'kind': 'hard', 'orb': 3.4,
                  'text': 'емоції гостріші — не поспішайте з висновками'},
              ],
            },
          },
          'sources': {
            'kp': {'selected': _set['kp_source'] ?? 'noaa', 'used': _set['kp_source'] ?? 'noaa', 'error': null},
            'kp_forecast': 'NOAA SWPC', 'ephemeris': 'local', 'retro': _set['astro_retro_src'] ?? 'calc',
          },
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
      case 'photo_list':
        data = {
          'list': [
            for (final (i, n) in _photos.indexed)
              {'name': n, 'size': 140000 + i * 9000, 'ts': 1765800000 + i, 'cloud': n.startsWith('cloud/'), 'meta': _photoMeta[n] ?? {}},
          ],
          'current': _photoCur,
          'frame': _set['photo_frame'] == '1',
          'free_mb': 21400,
          'chunk': 3072,
        };
      case 'photo_now':
        final i = _photos.indexOf(_photoCur).clamp(0, _photos.length - 1);
        data = {
          'source': _set['photo_src'] ?? 'all', 'title': 'Усі фото', 'source_title': 'Усі фото',
          'current': _photos[i], 'idx': i, 'count': _photos.length,
          'list': [
            for (final n in _photos)
              {'name': n, 'caption': n.startsWith('05') ? 'Яремче · липень 2024' : '', 'topic': '', 'desc': '',
                'hidden': (_photoMeta[n]?['hidden'] ?? false) == true},
          ],
          'frame': _set['photo_frame'] == '1', 'on_screen': _set['photo_frame'] == '1', 'sec': 30, 'next_in': 17,
          'order': _set['photo_order'] ?? 'seq',
        };
      case 'photo_albums':
        data = _demoAlbums();
      case 'photo_album':
        final id = '${a['id'] ?? 'a${_albums.length + 1}'}';
        final al = _albums.putIfAbsent(id, () => {'id': id, 'name': '', 'photos': <String>[], 'desc': '', 'date': '', 'theme': false, 'cat': 'other'});
        for (final k in ['name', 'desc', 'date', 'theme', 'cat', 'cover']) {
          if (a.containsKey(k)) al[k] = a[k];
        }
        final ps = ((a['photos'] as List?) ?? []).map((e) => '$e').toList();
        final cur = (al['photos'] as List).cast<String>();
        if (a['action'] == 'add' || a['action'] == 'create') cur.addAll(ps.where((x) => !cur.contains(x)));
        if (a['action'] == 'remove') cur.removeWhere(ps.contains);
        if (a['action'] == 'delete') _albums.remove(id);
        data = {'id': id, 'deleted': a['action'] == 'delete', 'album': a['action'] == 'delete' ? null : _albumView(al)};
      case 'photo_source':
        _set['photo_src'] = '${a['src']}';
        data = {'source': a['src'], 'title': a['src'] == 'all' ? 'Усі фото' : 'Підбірка', 'count': 4};
      case 'photo_today':
        data = {'date': '2026-12-16', 'occasions': (_demoAlbums()['occasions'] as List), 'memories': []};
      case 'photo_thumb':
        data = {'name': a['name'], 'b64': base64Encode(_demoBmp(_photos.indexOf('${a['name']}'))), 'bytes': 0};
      case 'photo_show':
        if (a['name'] != null) _photoCur = '${a['name']}';
        if (a.containsKey('frame')) _set['photo_frame'] = a['frame'] == true ? '1' : '0';
        data = {'current': _photoCur, 'frame': _set['photo_frame'] == '1'};
      case 'photo_meta':
        final n = '${a['name']}';
        final m = <String, dynamic>{'rot': 0, 'fit': '', 'align': 'center', 'hidden': false, 'crop': null, ...?_photoMeta[n]};
        for (final k in ['rot', 'fit', 'align', 'hidden', 'crop']) {
          if (a.containsKey(k)) m[k] = a[k];
        }
        _photoMeta[n] = m;
        if (a['show'] == true) _photoCur = n;
        data = {'name': n, 'meta': m};
      case 'photo_delete':
        _photos.remove('${a['name']}');
        data = {'deleted': a['name']};
      case 'photo_begin':
        data = {'tid': 'demo', 'chunk': 3072};
      case 'photo_chunk':
        data = {'got': 0};
      case 'photo_end':
        _photos.add('Нове фото ${_photos.length + 1}.jpg');
        data = {'name': _photos.last, 'w': 1280, 'h': 960, 'size': 150000};
      case 'wifi_status':
        data = {'available': true, 'connected': true, 'ssid': 'Home-5G', 'ip': '192.168.2.201', 'signal': 78,
          'last': {'state': _wifiState, 'ssid': 'Home-5G'}};
      case 'wifi_scan':
        data = {'nets': [
          {'ssid': 'Home-5G', 'signal': 78, 'security': 'WPA2', 'open': false, 'saved': true, 'active': true},
          {'ssid': 'Home', 'signal': 64, 'security': 'WPA2', 'open': false, 'saved': true, 'active': false},
          {'ssid': 'Dacha_WiFi', 'signal': 41, 'security': 'WPA2/WPA3', 'open': false, 'saved': false, 'active': false},
          {'ssid': 'Guest', 'signal': 22, 'security': '', 'open': true, 'saved': false, 'active': false},
        ]};
      case 'wifi_connect':
        _wifiState = 'ok';
        data = {'started': true};
      case 'wifi_forget':
        data = {};
      case 'ext_meta':
        final mac = '${a['mac']}'.toUpperCase();
        final cur = _extMeta[mac];
        if (cur == null) {
          _msgs.add({'id': m['id'], 'ok': false, 'err': 'not_bound'});
          return;
        }
        if (a['room'] != null) cur['room'] = '${a['room']}';
        if (a['kind'] != null) cur['kind'] = '${a['kind']}';
        data = {'mac': mac, ...cur, 'ext_mac': 'D4:8A:FC:12:9B:01'};
      case 'action' when a['name'] == 'ota_check' || a['name'] == 'ota_apply':
        final r = _ota('${a['name']}');
        if (r == null) return; // «перезавантажується» — не відповідає
        data = {'done': a['name'], 'result': r};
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


class BytesData {
  BytesData(int n) : d = Uint8List(n);
  final Uint8List d;
  void _u32(int o, int v) => d.buffer.asByteData().setUint32(o, v, Endian.little);
  void header(int w, int h, int row) {
    d[0] = 0x42;
    d[1] = 0x4D;
    _u32(2, d.length);
    _u32(10, 54);
    _u32(14, 40);
    _u32(18, w);
    _u32(22, h);
    d.buffer.asByteData().setUint16(26, 1, Endian.little);
    d.buffer.asByteData().setUint16(28, 24, Endian.little);
    _u32(34, row * h);
  }
}
