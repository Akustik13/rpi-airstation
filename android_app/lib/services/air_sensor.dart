import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, visibleForTesting;
import 'package:flutter/services.dart' show rootBundle;

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';

/// Зовнішній BLE-датчик AirSensor (STM32WB + Bosch), docs/PROTOCOL.md §7.
/// Дані — рекламні пакети BTHome v2; налаштування — GATT-сервіс 6e5a0000-….
/// Доступ двома шляхами: напряму з телефона ([AirSensorBle]) або через станцію ([AirSensorViaStation]).

const _bthome128 = '0000fcd2-0000-1000-8000-00805f9b34fb';
final Guid asService = Guid('6e5a0000-7b1c-4f3a-9a52-415253454e53');
final Guid asCfg = Guid('6e5a0001-7b1c-4f3a-9a52-415253454e53');
final Guid asLive = Guid('6e5a0002-7b1c-4f3a-9a52-415253454e53');
final Guid asCmd = Guid('6e5a0003-7b1c-4f3a-9a52-415253454e53');
final Guid asInfo = Guid('6e5a0004-7b1c-4f3a-9a52-415253454e53');
/// Журнал (логер) мітки, прошивка ≥ 1.3: запис u32 seq + u32 unix → читання сторінки.
final Guid asLog = Guid('6e5a0005-7b1c-4f3a-9a52-415253454e53');

/// Оновлення прошивки мітки по Bluetooth (прошивка ≥ 1.9): команда 8 перезапускає мітку в завантажувач
/// ST BLE_Ota (ім'я STM_OTA, адреса мітки з першим байтом ^ 0x10), той приймає образ у службу 0000fe20.
final Guid otaService = Guid('0000fe20-cc7a-482a-984a-7f2ed5b3e58f');
final Guid otaBase = Guid('0000fe22-8e22-4541-9d4c-21edae82ed19');
final Guid otaConf = Guid('0000fe23-8e22-4541-9d4c-21edae82ed19');
final Guid otaRaw = Guid('0000fe24-8e22-4541-9d4c-21edae82ed19');

/// Якість повітря з газового датчика мітки (станція ≥ 7.09 рахує з опору BME68x): індекс 0…500 → слово.
/// Шкала як у Bosch BSEC. `iaq_acc` 0 — ще калібрується (перші 30 хв), тоді `iaq` немає.
String iaqWord(num iaq) => iaq <= 50
    ? 'добре'
    : iaq <= 100
        ? 'помірно'
        : iaq <= 150
            ? 'гірше'
            : iaq <= 200
                ? 'погано'
                : iaq <= 300
                    ? 'дуже погано'
                    : 'шкідливо';

/// Прошивка мітки, вкладена в додаток (assets/firmware/AirSensor.bin).
const tagFwBundled = '2.4';
const tagFwAsset = 'assets/firmware/AirSensor.bin';

/// Найновіша прошивка мітки, яку має телефон: вкладена в додаток або завантажена з GitHub
/// (`ble_sensor_fw/release/AirSensor-X.Y.bin` у гілці main — звідти ж її бере станція з оновленням коду).
/// Так нову прошивку можна поставити з телефона, не чекаючи нового додатка.
class TagFw {
  static const _repo = 'Akustik13/rpi-airstation';
  static const _verKey = 'tag_fw_dl', _chkKey = 'tag_fw_checked';
  static final latest = ValueNotifier<String>(tagFwBundled);
  static bool _loaded = false;

  static Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/AirSensor-dl.bin');

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final v = (await SharedPreferences.getInstance()).getString(_verKey);
      if (v != null && fwNum(v) > fwNum(tagFwBundled) && await (await _file()).exists()) latest.value = v;
    } catch (_) {}
  }

  /// Перевірити GitHub (не частіше раз на 6 год, [force] — одразу) і завантажити новішу за наявну прошивку.
  static Future<void> refresh({bool force = false}) async {
    await load();
    try {
      final p = await SharedPreferences.getInstance();
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - (p.getInt(_chkKey) ?? 0) < 6 * 3600 * 1000) return;
      await p.setInt(_chkKey, now);
      final r = await http.get(Uri.parse('https://api.github.com/repos/$_repo/contents/ble_sensor_fw/release?ref=main'),
          headers: {'Accept': 'application/vnd.github+json'}).timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) return;
      String? best, url;
      for (final f in jsonDecode(r.body) as List) {
        final m = RegExp(r'^AirSensor-(\d+\.\d+)\.bin$').firstMatch('${(f as Map)['name']}');
        if (m != null && (best == null || fwNum(m.group(1)) > fwNum(best))) {
          best = m.group(1);
          url = '${f['download_url']}';
        }
      }
      if (best == null || url == null || fwNum(best) <= fwNum(latest.value)) return;
      final b = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 30));
      if (b.statusCode != 200) return;
      otaImage(b.bodyBytes); // перевірка: справжній образ для оновлення по Bluetooth
      await (await _file()).writeAsBytes(b.bodyBytes, flush: true);
      await p.setString(_verKey, best);
      latest.value = best;
      debugPrint('[tagfw] з GitHub: $best');
    } catch (e) {
      debugPrint('[tagfw] $e');
    }
  }

  /// Образ найновішої прошивки, готовий до передачі мітці.
  static Future<Uint8List> image() async {
    await load();
    if (fwNum(latest.value) > fwNum(tagFwBundled)) {
      try {
        return otaImage(await (await _file()).readAsBytes());
      } catch (_) {}
    }
    return otaImage((await rootBundle.load(tagFwAsset)).buffer.asUint8List());
  }
}

/// Версія "1.9" → 109 (як [SensorState.fw]).
int fwNum(String? v) {
  final p = (v ?? '0.0').split('.');
  return (int.tryParse(p[0]) ?? 0) * 100 + (p.length > 1 ? int.tryParse(p[1]) ?? 0 : 0);
}

/// Мінімальна прошивка, яку можна оновити по Bluetooth (у ній є завантажувач).
const tagFwOtaMin = 109;

const _notConfirmed = 'Мітка не прийняла образ. Якщо так щоразу, у мітки старий завантажувач: '
    'прошийте її один раз кабелем (ble_sensor_fw/flash.bat), далі оновлення по Bluetooth працюватиме';

String loaderAddr(String mac) {
  final b = mac.toUpperCase().split(':');
  return [(int.parse(b[0], radix: 16) ^ 0x10).toRadixString(16).padLeft(2, '0').toUpperCase(), ...b.skip(1)].join(':');
}

/// Перевірити образ (вектори з 0x08007000, вказівник на «магічне» слово на +0x140) і доповнити до 8 байт.
Uint8List otaImage(Uint8List img) {
  const app = 0x08007000, end = 0x08015000, magic = 0x94448A29;
  if (img.length < 0x200 || img.length > end - app) throw Exception('Образ прошивки завеликий або порожній');
  final d = ByteData.sublistView(img);
  final sp = d.getUint32(0, Endian.little), reset = d.getUint32(4, Endian.little);
  final off = d.getUint32(0x140, Endian.little) - app;
  if (sp < 0x20000000 || sp > 0x20030000 || reset <= app || reset >= app + img.length ||
      off <= 0 || off > img.length - 4 || d.getUint32(off, Endian.little) != magic) {
    throw Exception('Це не образ прошивки мітки для оновлення по Bluetooth');
  }
  final pad = (8 - img.length % 8) % 8;
  return Uint8List.fromList([...img, ...List.filled(pad, 0xFF)]);
}

const sensorModels = {
  0: 'немає', 1: 'BME680', 2: 'BME688', 3: 'BME690', 4: 'BME280', 5: 'BMP280',
  6: 'BMP388', 7: 'BMP390', 8: 'BMP581', 9: 'BMP585', 10: 'AHT10',
};

/// Біти параметрів (як CAP_* у прошивці): ключ, назва, одиниця.
const capParams = <(int, String, String, String)>[
  (0, 'battery', 'Батарея', '%'),
  (1, 'temperature', 'Температура', '°C'),
  (2, 'humidity', 'Вологість', '%'),
  (3, 'pressure', 'Тиск', 'гПа'),
  (4, 'voltage', 'Напруга', 'В'),
  (5, 'gas_resistance', 'Газ (опір)', 'Ом'),
  (6, 'tvoc', 'TVOC', 'мкг/м³'),
  (7, 'co2', 'CO₂', 'ppm'),
  (8, 'illuminance', 'Освітленість', 'лк'),
  (9, 'pm2_5', 'PM2.5', 'мкг/м³'),
  (10, 'pm10', 'PM10', 'мкг/м³'),
  (11, 'dewpoint', 'Точка роси', '°C'),
  (12, 'battery_low', 'Батарея розряджена', ''),
];

/// Потужність передавача: (дБм, код PA для aci_hal_set_tx_power_level).
const txPowers = <(String, int)>[
  ('−40 дБм', 0x00),
  ('−20 дБм', 0x01),
  ('−15 дБм', 0x06),
  ('−10 дБм', 0x0A),
  ('−5 дБм', 0x0F),
  ('0 дБм', 0x19),
  ('+2 дБм', 0x1B),
  ('+4 дБм', 0x1D),
  ('+6 дБм (макс.)', 0x1F),
];

/// BTHome v2: id -> (назва, байти, знаковий, множник). 0 байт = змінна довжина.
const _objects = <int, (String, int, bool, double)>{
  0x00: ('packet', 1, false, 1), 0x01: ('battery', 1, false, 1), 0x02: ('temperature', 2, true, 0.01),
  0x03: ('humidity', 2, false, 0.01), 0x04: ('pressure', 3, false, 0.01), 0x05: ('illuminance', 3, false, 0.01),
  0x08: ('dewpoint', 2, true, 0.01), 0x09: ('count', 1, false, 1), 0x0C: ('voltage', 2, false, 0.001),
  0x0D: ('pm2_5', 2, false, 1), 0x0E: ('pm10', 2, false, 1), 0x0F: ('generic_boolean', 1, false, 1),
  0x10: ('power_on', 1, false, 1), 0x11: ('opening', 1, false, 1), 0x12: ('co2', 2, false, 1),
  0x13: ('tvoc', 2, false, 1), 0x14: ('moisture', 2, false, 0.01), 0x15: ('battery_low', 1, false, 1),
  0x16: ('battery_charging', 1, false, 1), 0x1A: ('door', 1, false, 1), 0x20: ('moisture_wet', 1, false, 1),
  0x21: ('motion', 1, false, 1), 0x2D: ('window', 1, false, 1), 0x2E: ('humidity', 1, false, 1),
  0x2F: ('moisture', 1, false, 1), 0x3A: ('button', 1, false, 1), 0x3F: ('rotation', 2, true, 0.1),
  0x40: ('distance_mm', 2, false, 1), 0x43: ('current', 2, false, 0.001), 0x44: ('speed', 2, false, 0.01),
  0x45: ('temperature', 2, true, 0.1), 0x46: ('uv_index', 1, false, 0.1), 0x4A: ('voltage', 2, false, 0.1),
  0x53: ('text', 0, false, 1), 0x54: ('raw', 0, false, 1), 0x57: ('temperature', 1, true, 1),
  0x5E: ('direction', 2, false, 0.01), 0x5F: ('precipitation', 2, false, 0.1),
};

Map<String, dynamic> parseBthome(List<int> d) {
  final out = <String, dynamic>{};
  if (d.isEmpty || d[0] & 1 == 1) return out; // зашифровано — не підтримуємо
  var i = 1;
  while (i < d.length) {
    final o = _objects[d[i++]];
    if (o == null) break; // невідомий id — далі не розбираємо (так у специфікації)
    var (name, size, signed, mul) = o;
    dynamic v;
    if (size == 0) {
      if (i >= d.length) break;
      size = d[i++];
      if (i + size > d.length) break;
      final raw = d.sublist(i, i + size);
      v = name == 'text' ? utf8.decode(raw, allowMalformed: true) : raw;
    } else {
      if (i + size > d.length) break;
      var x = 0;
      for (var b = 0; b < size; b++) {
        x |= d[i + b] << (8 * b);
      }
      if (signed && x >= 1 << (8 * size - 1)) x -= 1 << (8 * size);
      v = mul == 1 ? x : double.parse((x * mul).toStringAsFixed(4));
    }
    i += size;
    var key = name, n = 2;
    while (out.containsKey(key)) {
      key = '${name}_${n++}';
    }
    out[key] = v;
  }
  return out;
}

/// Самоопис AirSensor у manufacturer data 0xFFFF — 14 байтів, як шле прошивка (app_ble.c) і читає станція
/// (ext_sensor.parse_descriptor): "AS" ver fw sensor parts period(u16) caps(u16) gas(u32).
Map<String, dynamic> parseDescriptor(List<int> m) {
  if (m.length < 14 || m[0] != 0x41 || m[1] != 0x53 || m[2] != 1) return {};
  final bd = ByteData.sublistView(Uint8List.fromList(m));
  final caps = bd.getUint16(8, Endian.little);
  final gas = bd.getUint32(10, Endian.little);
  return {
    'fw': '${m[3] >> 4}.${m[3] & 15}',
    'sensor': sensorModels[m[4]] ?? 'id${m[4]}',
    'parts': m[5],
    'period': bd.getUint16(6, Endian.little),
    'params': [for (final p in capParams) if (caps >> p.$1 & 1 == 1) p.$2],
    if (caps >> 5 & 1 == 1 && gas > 0) 'gas_resistance': gas,
  };
}

/// Датчик, знайдений у ефірі.
class SensorSeen {
  SensorSeen(this.mac, {this.device});
  final String mac;
  final BluetoothDevice? device; // null — знайшла станція
  String name = '';
  int? rssi;
  DateTime seen = DateTime.now();
  bool airsensor = false;
  final Map<String, dynamic> vals = {};

  /// Коли телефон востаннє чув самоопис мітки (який датчик і що він міряє); null — ще не чув.
  DateTime? descAt;

  String get title => name.isNotEmpty ? name : mac;
}

/// Назва мітки з пакета. Прошивка шле скорочене «AirSens» (повна назва «AirSens-XXXX» — кінець адреси — є лише
/// після з'єднання), тож усі мітки виглядали однаково: доповнюємо кінцем адреси, як у повній назві.
String tagAdvName(String adv, String mac, bool isAs) {
  if (isAs && (adv.isEmpty || adv == 'AirSens')) {
    final h = mac.replaceAll(':', '').toUpperCase();
    return 'AirSens-${h.substring(h.length - 4)}';
  }
  return adv;
}

/// Ключі вимірювань, які мітка оголошує бітами caps (усе, що вона взагалі може міряти).
final Set<String> capKeys = {for (final p in capParams) p.$2};

/// Чи лишати значення [k], коли самоопис мітки каже, що вона зараз міряє [params]: вимірювання — лише ті, що
/// в списку; службові й невідомі ключі — завжди.
bool keepParam(String k, List params) => params.contains(k) || !capKeys.contains(k);

/// Новий пакет мітки → [s]. Мітка шле значення частинами (кілька реклам по черзі), тож їх зливаємо; але самоопис
/// каже, що вона міряє зараз, — решту прибираємо: після заміни датчика (BME680 → BMP280) старі вологість і газ
/// інакше висіли б до перезапуску додатка. Інший датчик — старих значень не лишаємо зовсім. true — датчик змінився.
bool mergeTagPacket(SensorSeen s, Map<String, dynamic>? bthome, Map<String, dynamic>? desc, {DateTime? at}) {
  var swapped = false;
  if (desc != null && desc.isNotEmpty) {
    final was = s.vals['sensor'], now = desc['sensor'];
    if (was != null && now != null && was != now) {
      s.vals.clear();
      swapped = true;
    }
    s.vals.addAll(desc);
    final ps = desc['params'];
    if (ps is List && ps.isNotEmpty) s.vals.removeWhere((k, _) => !keepParam(k, ps));
    s.descAt = at ?? DateTime.now();
  }
  if (bthome != null) s.vals.addAll(bthome);
  return swapped;
}

/// Пошук датчиків телефоном.
class AirSensorScanner {
  final Map<String, SensorSeen> found = {};
  StreamSubscription? _sub;

  /// Чи потрібен зараз спільний пошук міток (його тримає TagStore, поки мітки на екрані):
  /// тоді сторінка, що закривається, пошук не зупиняє.
  static bool Function() keepScan = () => false;

  /// Зараз іде широкий пошук (без фільтрів, кожен пакет); будь-яка зупинка пошуку це скидає.
  static bool wide = false;
  static StreamSubscription<bool>? _watch;

  /// Скільки дій зараз з'єднуються з міткою чи оновлюють її: поки так, пошук міток не перезапускається.
  static int busy = 0;

  static Future<T> hold<T>(Future<T> Function() f) async {
    busy++;
    try {
      return await f();
    } finally {
      busy--;
    }
  }

  /// Широкий пошук на хвилину: кожен пакет кожного пристрою — почуте бачать усі, хто слухає.
  static Future<void> scanWide() async {
    _watch ??= FlutterBluePlus.isScanning.listen((on) {
      if (!on) wide = false;
    });
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 60), continuousUpdates: true);
    wide = true;
  }

  /// [join] — широкий пошук уже йде (мітки на екрані): лише слухати його. Зайвий старт шкодить:
  /// Android дає 5 стартів за 30 с, а далі мовчки нічого не чує.
  Future<void> start(void Function() onChange, {bool join = false}) async {
    if (FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) {
      try {
        await FlutterBluePlus.turnOn();
      } catch (_) {}
    }
    _sub ??= FlutterBluePlus.onScanResults.listen((results) {
      if (note(results)) onChange();
    });
    if (join && wide && FlutterBluePlus.isScanningNow) return;
    await scanWide();
  }

  /// Результати пошуку → [found]. Пошук віддає весь список на кожен пакет будь-якого пристрою,
  /// тож беремо лише нові пакети і час — коли пакет прийшов (інакше мітка, почута раз, «поруч» до кінця пошуку).
  @visibleForTesting
  bool note(List<ScanResult> results) {
    var changed = false;
    for (final r in results) {
      final mac = r.device.remoteId.str.toUpperCase();
      final old = found[mac];
      if (old != null && !r.timeStamp.isAfter(old.seen)) continue;
      final ad = r.advertisementData;
      List<int>? sd;
      for (final e in ad.serviceData.entries) {
        if (e.key.str128.toLowerCase() == _bthome128) sd = e.value;
      }
      final md = ad.manufacturerData[0xFFFF];
      final isAs = md != null && md.length >= 2 && md[0] == 0x41 && md[1] == 0x53;
      if (sd == null && !isAs) continue;
      final s = old ?? (found[mac] = SensorSeen(mac, device: r.device));
      final nm = tagAdvName(ad.advName, mac, isAs);
      if (nm.isNotEmpty) s.name = nm;
      s.rssi = r.rssi;
      s.seen = r.timeStamp;
      s.airsensor |= isAs;
      try {
        mergeTagPacket(
          s,
          sd == null ? null : (parseBthome(sd)..remove('packet')),
          isAs ? parseDescriptor(md) : null,
          at: r.timeStamp,
        );
      } catch (e) {
        debugPrint('[tags] пакет $mac: $e'); // незрозумілий пакет не має зупиняти решту
      }
      PhoneSeen.note(mac, r.rssi);
      changed = true;
    }
    return changed;
  }

  /// Перестати слухати. Сам пошук зупиняється, лише коли спільний пошук міток не потрібен.
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    if (keepScan()) return;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
  }
}

/// Призначення мітки (PROTOCOL.md §7, станція ≥ 7.01): тип і підказки кімнат — однакові на станції,
/// у веб-панелі й додатку. Зберігає станція (op `ext_meta`), тож усі бачать однакове.
const tagRooms = [
  'Вітальня', 'Спальня', 'Дитяча', 'Кухня', 'Кабінет', 'Ванна', //
  'Надворі', 'Балкон', 'Теплиця', 'Гараж', 'Підвал', 'Дача',
];

/// (kind, назва, пояснення).
const tagKinds = [
  ('room', 'У кімнаті', 'Мікроклімат кімнати. Зникла зі зв\'язку — щось не так (батарея, далеко).'),
  ('outdoor', 'Надворі', 'Вулиця, балкон. Перша така мітка — картка «Надворі» на станції.'),
  ('carry', 'Брелок, з собою', 'Мітку носять із собою: пише дані в пам\'ять, а станція й телефон забирають їх, '
      'коли поруч. Зникнення — норма.'),
];

/// Назва групи мітки: кімната, або за типом, якщо кімнату не вказано.
String tagRoomLabel(Map<String, dynamic> t) {
  final r = '${t['room'] ?? ''}'.trim();
  if (r.isNotEmpty) return r;
  return switch (t['kind']) { 'outdoor' => 'Надворі', 'carry' => 'З собою', _ => 'Без кімнати' };
}

/// Коли телефон востаннє чув кожну мітку (на телефоні, і після перезапуску додатка): поряд зі зв'язком
/// станції (`state.ext[].last`) видно, де мітка пропала. Пише пошук міток і фонове забирання журналів.
class PhoneSeen {
  static const _key = 'tag_phone_seen';
  static final Map<String, (int, int?)> _m = {}; // MAC -> (unix-час, RSSI)
  static bool _loaded = false;
  static int _saved = 0;

  static int get _now => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final j = jsonDecode((await SharedPreferences.getInstance()).getString(_key) ?? '{}') as Map;
      j.forEach((k, v) {
        if (v is List && v.isNotEmpty && v[0] is num) {
          _m.putIfAbsent('$k', () => ((v[0] as num).toInt(), v.length > 1 ? (v[1] as num?)?.toInt() : null));
        }
      });
    } catch (_) {}
  }

  static void note(String mac, int? rssi) {
    _m[mac.toUpperCase()] = (_now, rssi);
    if (_now - _saved >= 60) save();
  }

  /// (коли востаннє чув, RSSI) або null.
  static (int, int?)? of(String mac) => _m[mac.toUpperCase()];

  static Future<void> save() async {
    _saved = _now;
    try {
      await (await SharedPreferences.getInstance())
          .setString(_key, jsonEncode({for (final e in _m.entries) e.key: [e.value.$1, e.value.$2]}));
    } catch (_) {}
  }
}

/// Режим роботи мітки: вибір ставить одразу період виміру й пакета, потужність, світлодіод, газ і журнал.
/// Та сама таблиця — у прошивці (cfg.c), станції (ext_sensor.py) і docs/PROTOCOL.md §7. Прошивка ≥ 1.8
/// запам'ятовує режим (байт 38) і сама скидає його в 0 «свої», якщо якесь поле змінили вручну.
class TagProfile {
  const TagProfile(this.id, this.name, this.about, this.measS, this.advMs, this.tx, this.led, this.gas, this.logMin);
  final int id, measS, advMs, tx, led, gas, logMin;
  final String name, about;
}

const tagProfiles = [
  TagProfile(1, 'Швидкий', 'вимір кожні 10 с, пакет щосекунди, повна потужність: дані майже наживо, батарея сідає найшвидше',
      10, 1000, 0x1F, 1, 1, 10),
  TagProfile(2, 'Звичайний', 'вимір щохвилини, пакет кожні 2 с, світлодіод лише попереджає', 60, 2000, 0x1F, 3, 1, 10),
  TagProfile(3, 'Економний', 'вимір кожні 5 хв, пакет кожні 5 с, потужність 0 дБм, газ вимкнено, журнал кожні 15 хв',
      300, 5000, 0x19, 3, 0, 15),
  TagProfile(4, 'Макс. автономність',
      'вимір кожні 10 хв, пакет кожні 10 с, 0 дБм, світлодіод і газ вимкнено, журнал кожні 30 хв: найдовша робота від батареї',
      600, 10000, 0x19, 0, 0, 30),
];

/// Налаштування (40 байт, cfg.h прошивки ≥ 1.5; 32 — 1.2–1.4; 16 — 1.0/1.1).
class SensorCfg {
  SensorCfg.fromBytes(List<int> b) : v2 = b.length >= 32, v3 = b.length >= 40 {
    final d = ByteData.sublistView(Uint8List.fromList(b));
    version = b[0];
    ledMode = b[1];
    advIntervalMs = d.getUint16(2, Endian.little);
    measPeriodS = d.getUint16(4, Endian.little);
    txPower = b[6];
    connMode = b[7];
    gasEnable = b[8];
    connWindowS = b[9];
    battMinMv = d.getUint16(10, Endian.little);
    battMaxMv = d.getUint16(12, Endian.little);
    heaterTempC = d.getUint16(14, Endian.little);
    if (v2) {
      sendMask = d.getUint16(16, Endian.little);
      final n = b.sublist(18, 30);
      final z = n.indexOf(0);
      name = ascii.decode(z < 0 ? n : n.sublist(0, z), allowInvalid: true);
      battLowPct = b[30];
      logPeriodMin = b[31];
    }
    if (v3) {
      vlowMv = d.getUint16(32, Endian.little);
      vcritMv = d.getUint16(34, Endian.little);
      lowMode = b[36];
      vhyst10mv = b[37];
      profile = b[38];
      battType = b[39];
    }
  }

  SensorCfg.fromJson(Map<String, dynamic> j)
      : v2 = j.containsKey('send_mask'),
        v3 = j.containsKey('vlow_mv') {
    version = _i(j['version']);
    ledMode = _i(j['led_mode']);
    advIntervalMs = _i(j['adv_interval_ms']);
    measPeriodS = _i(j['meas_period_s']);
    txPower = _i(j['tx_power']);
    connMode = _i(j['conn_mode']);
    gasEnable = _i(j['gas_enable']);
    connWindowS = _i(j['conn_window_s']);
    battMinMv = _i(j['batt_min_mv']);
    battMaxMv = _i(j['batt_max_mv']);
    heaterTempC = _i(j['heater_temp_c']);
    sendMask = _i(j['send_mask'], 0xFFFF);
    name = '${j['name'] ?? ''}';
    battLowPct = _i(j['batt_low_pct'], 10);
    logPeriodMin = _i(j['log_period_min']);
    vlowMv = _i(j['vlow_mv'], 2300);
    vcritMv = _i(j['vcrit_mv'], 2050);
    lowMode = _i(j['low_mode'], 7);
    vhyst10mv = _i(j['vhyst_10mv'], 10);
    profile = _i(j['profile']);
    battType = _i(j['batt_type']);
  }

  static int _i(Object? v, [int d = 0]) => v is num ? v.toInt() : int.tryParse('$v') ?? d;

  final bool v2, v3;
  int version = 0, ledMode = 1, advIntervalMs = 1000, measPeriodS = 30, txPower = 0x1F, connMode = 1;
  int gasEnable = 1, connWindowS = 120, battMinMv = 2000, battMaxMv = 3000, heaterTempC = 300;
  int sendMask = 0xFFFF, battLowPct = 10;
  /// Журнал у flash мітки: запис кожні N хв, 0 = вимкнено (прошивка ≥ 1.3; на старшій — резерв).
  int logPeriodMin = 0;
  /// Контроль напруги (прошивка ≥ 1.5): нижче vlowMv — економія (lowMode), нижче vcritMv — критично; 0 = вимкнено.
  int vlowMv = 2300, vcritMv = 2050, lowMode = 7, vhyst10mv = 10;
  /// Режим роботи (tagProfiles), 0 = свої налаштування.
  int profile = 0;
  /// Тип батарейки (battTypes, прошивка ≥ 2.2), 0 = свій діапазон напруги.
  int battType = 0;
  String name = '';

  void applyProfile(TagProfile p) {
    profile = p.id;
    measPeriodS = p.measS;
    advIntervalMs = p.advMs;
    txPower = p.tx;
    ledMode = p.led;
    gasEnable = p.gas;
    if (v2) logPeriodMin = p.logMin;
  }

  /// Після ручної зміни: якщо поля вже не збігаються з режимом — «свої».
  void syncProfile() {
    final p = tagProfiles.where((p) => p.id == profile).firstOrNull;
    if (p == null) {
      profile = 0;
      return;
    }
    if (measPeriodS != p.measS || advIntervalMs != p.advMs || txPower != p.tx || ledMode != p.led ||
        gasEnable != p.gas || (v2 && logPeriodMin != p.logMin)) {
      profile = 0;
    }
  }

  Map<String, dynamic> toJson() => {
        'led_mode': ledMode, 'adv_interval_ms': advIntervalMs, 'meas_period_s': measPeriodS,
        'tx_power': txPower, 'conn_mode': connMode, 'gas_enable': gasEnable, 'conn_window_s': connWindowS,
        'batt_min_mv': battMinMv, 'batt_max_mv': battMaxMv, 'heater_temp_c': heaterTempC,
        if (v2) ...{'send_mask': sendMask, 'name': name, 'batt_low_pct': battLowPct, 'log_period_min': logPeriodMin},
        if (v3) ...{'vlow_mv': vlowMv, 'vcrit_mv': vcritMv, 'low_mode': lowMode, 'vhyst_10mv': vhyst10mv},
        if (v3) 'profile': profile,
        if (v3) 'batt_type': battType,
      };

  Uint8List toBytes() {
    final b = Uint8List(v3 ? 40 : v2 ? 32 : 16);
    final d = ByteData.sublistView(b);
    b[0] = version;
    b[1] = ledMode;
    d.setUint16(2, advIntervalMs, Endian.little);
    d.setUint16(4, measPeriodS, Endian.little);
    b[6] = txPower;
    b[7] = connMode;
    b[8] = gasEnable;
    b[9] = connWindowS;
    d.setUint16(10, battMinMv, Endian.little);
    d.setUint16(12, battMaxMv, Endian.little);
    d.setUint16(14, heaterTempC, Endian.little);
    if (v2) {
      d.setUint16(16, sendMask, Endian.little);
      final n = ascii.encode(name.replaceAll(RegExp(r'[^\x20-\x7E]'), '_'));
      b.setRange(18, 18 + (n.length > 11 ? 11 : n.length), n);
      b[30] = battLowPct;
      b[31] = logPeriodMin;
    }
    if (v3) {
      d.setUint16(32, vlowMv, Endian.little);
      d.setUint16(34, vcritMv, Endian.little);
      b[36] = lowMode;
      b[37] = vhyst10mv;
      b[38] = profile;
      b[39] = battType == 0 ? 0x80 : battType; // 0 мітка читає як «не змінювати»
    }
    return b;
  }
}

/// Що повертає читання датчика.
class SensorState {
  SensorState(this.cfg, this.info, this.live);
  final SensorCfg cfg;
  final Map<String, dynamic>? info; // JSON з характеристики info (fw ≥ 1.1)
  final Map<String, dynamic> live;

  int get availMask => (info?['avail'] as num?)?.toInt() ?? 0x1F;

  /// Стан журналу з info: {per, n, cap, clk} або null (прошивка < 1.3).
  Map<String, dynamic>? get log => info?['log'] is Map ? Map<String, dynamic>.from(info!['log'] as Map) : null;

  /// Версія прошивки як число: "1.6" → 106.
  int get fw {
    final p = '${info?['fw'] ?? '0.0'}'.split('.');
    return (int.tryParse(p[0]) ?? 0) * 100 + (p.length > 1 ? int.tryParse(p[1]) ?? 0 : 0);
  }

  /// Живлення: ok / low / crit (прошивка ≥ 1.5).
  String? get pwr => info?['pwr'] as String?;

  /// Перезапуски: [остання причина, сторож, збої, просідання] (прошивка ≥ 1.5).
  List? get rst => info?['rst'] as List?;

  /// Батарейка (прошивка ≥ 2.2): тип, ємність, витрачено, середній струм, прогноз.
  BattInfo? get batt => info?['batt'] is Map ? BattInfo(Map<String, dynamic>.from(info!['batt'] as Map)) : null;
}

/// Типи батарейок (байт 39 налаштувань, прошивка ≥ 2.2; таблиця — batt.c і ext_sensor.BATT_TYPES).
const battTypes = <(int, String, String)>[
  (0, 'Свій діапазон напруги', 'відсоток лінійно між напругами нижче'),
  (1, 'CR2032', 'монетка 3 В, 220 мА·год; відсоток за напругою'),
  (2, '2 × AAA лужні', '3 В, 1000 мА·год; відсоток за напругою'),
  (3, '2 × AA лужні', '3 В, 2500 мА·год; відсоток за напругою'),
  (4, 'ER14250 (½ AA)', '3,6 В, 1200 мА·год; напруга рівна до кінця, відсоток — за витраченим зарядом'),
  (5, 'ER14505 (AA)', '3,6 В, 2400 мА·год; відсоток — за витраченим зарядом'),
];

/// info "batt": {t, cap мА·год, used мкА·год, ua — середній струм ×0,1 мкА, days — днів лишилось або -1}.
class BattInfo {
  BattInfo(this.j);
  final Map<String, dynamic> j;
  int _n(String k) => (j[k] as num?)?.toInt() ?? -1;
  int get type => _n('t');
  int get capMah => _n('cap');
  double get usedMah => _n('used') / 1000;
  double get avgUa => _n('ua') / 10;
  int get days => _n('days');

  /// Мітку вимикали з живлення, і ще не сказали, яка батарейка тепер: (мВ до, мВ після); 1 — невідомо (≥ 2.3).
  (int, int)? get powerUp {
    final p = j['pu'];
    if (p is! List || p.length < 2) return null;
    return ((p[0] as num).toInt(), (p[1] as num).toInt());
  }

  /// «≈ 2 роки 3 міс.», «≈ 5 міс.», «≈ 12 дн.»; null — ще невідомо.
  String? get left => days < 0 ? null : daysText(days);

  static String daysText(int d) {
    if (d >= 3650) return 'понад 10 років';
    if (d < 60) return '≈ $d дн.';
    final m = (d / 30.44).round();
    if (m < 24) return '≈ $m міс.';
    final y = m ~/ 12, r = m % 12;
    return '≈ $y ${y < 5 ? 'роки' : 'років'}${r > 0 ? ' $r міс.' : ''}';
  }
}

/// Останні налаштування й батарейка мітки, які телефон прочитав сам (для прогнозу міток без станції).
class TagCfgCache {
  static const _k = 'tag_cfg_cache';
  static Map<String, dynamic> _m = {};
  static bool _loaded = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_k);
      if (raw != null) _m = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {}
  }

  static Map? of(String mac) => _m[mac.toUpperCase()] is Map ? _m[mac.toUpperCase()] as Map : null;

  static Future<void> put(String mac, Map<String, dynamic> cfg) async {
    _m[mac.toUpperCase()] = cfg;
    try {
      await (await SharedPreferences.getInstance()).setString(_k, jsonEncode(_m));
    } catch (_) {}
  }
}

/// Ємність за типом батарейки, мА·год (batt.c).
const battCapMah = {1: 220, 2: 1000, 3: 2500, 4: 1200, 5: 2400};

/// Яку частку ємності мітка реально візьме: CR2032 погано віддає імпульси 15–20 мА (передавач, нагрів газу),
/// а з нагрівом газу — ще гірше; лужні й ER14xxx віддають майже все до напруги, нижче якої мітка не працює.
double battUsable(int type, {bool gas = false}) => type == 1 ? (gas ? 0.5 : 0.8) : 0.95;

/// Саморозряд батарейки як струм, мкА: ≈ 1 %/рік ємності в літієвих, ≈ 2 %/рік у лужних (як у прошивці 2.4).
double battSelfUa(int type) => (battCapMah[type] ?? 0) * 1000 * (type == 2 || type == 3 ? 0.02 : 0.01) / 8760;

// Модель струму мітки — та сама, що в прошивці 2.4 (batt_model.h): заміряно PPK2 на мітці з BME688.
const _tagSleepUa = 7.0; // сон 5,9 мкА + калібрування радіо ≈ 1,1 мкА
const _tagRunMa = 4.4; // процесор не спить: вимір, очікування датчика, публікація
const _tagWakeMs = 17.0; // на кожен вимір: прокинутись, напруга батарейки, публікація
const _tagLedMs = 30.0; // спалах світлодіода на кожен вимір
const _tagHeaterMs = 100.0;
const _tagLogUc = 3250.0; // запис у журнал: процесор ≈ 0,8 с чекає радіо, мкКл (до прошивки 2.4)
// Прошивка 2.4: процесор спить, поки датчик міряє, і не чекає радіо перед записом у журнал.
// Перевірено PPK2 на A460: вимір із газом 1,33 мКл, середній струм 86 мкА (модель 88).
const _tagNapMs = 2.0; // на кожен вимір: прокинутись після сну, поки датчик міряє
const _tagLog24Uc = 50.0; // запис у журнал, мкКл
// Пакет на 3 каналах разом із відповіддю на активне сканування станції, мкКл (без відповіді: +6 дБм 28,8).
const _tagAdvUc = {0x00: 21.0, 0x01: 21.1, 0x06: 21.5, 0x0A: 22.2, 0x0F: 23.6, 0x19: 29.4, 0x1B: 32.6, 0x1D: 34.4, 0x1F: 36.1};
const _tagHeaterMa = {200: 9.3, 300: 11.0, 400: 12.1}; // нагрів газу понад процесор

/// Струм світлодіода, мА: падає з напругою (5,4 мА при 3,6 В, 2 мА при 3,0 В, 0 при 2,4 В).
/// ER14250/ER14505 — 3,6 В; CR2032, 2 × AA і 2 × AAA більшу частину життя 2,6–3,0 В — у середньому ≈ 1,5 мА.
double tagLedMa(int battType, {num? mv}) {
  if (battType == 4 || battType == 5) return 5.4;
  if (battType >= 1 && battType <= 3) return 1.5;
  if (mv != null && mv > 0) return mv > 2650 ? (mv - 2650) * 0.0057 : 0;
  return 5.4;
}

/// Скільки процесор чекає датчик за один вимір, мс: час вимірювання з даташитів і очікування в драйверах.
const tagSensorWaitMs = {
  'BME680': 16, 'BME688': 16, 'BME690': 16, 'BME280': 20, 'BMP280': 15,
  'BMP388': 20, 'BMP390': 20, 'BMP581': 7, 'BMP585': 7, 'AHT10': 85,
};

double _lin(Map<int, double> pts, num x) {
  final k = pts.keys.toList()..sort();
  if (x <= k.first) return pts[k.first]!;
  for (var i = 1; i < k.length; i++) {
    if (x <= k[i]) return pts[k[i - 1]]! + (pts[k[i]]! - pts[k[i - 1]]!) * (x - k[i - 1]) / (k[i] - k[i - 1]);
  }
  return pts[k.last]!;
}

/// Куди йде струм мітки за її налаштуваннями, мкА. [cfg] — як у toJson / станції (meas_period_s, adv_interval_ms…),
/// [battType] — тип батарейки (інакше з cfg), [mv] — напруга, коли тип не вибрано.
({double sleep, double adv, double meas, double gas, double led, double log}) tagModelParts(Map cfg, String? sensor,
    {int? battType, num? mv, int? fw}) {
  final fw24 = (fw ?? 999) >= 204;
  double n(String k, double d) => (cfg[k] as num?)?.toDouble() ?? d;
  final period = n('meas_period_s', 30).clamp(5, 3600);
  final adv = n('adv_interval_ms', 1000).clamp(100, 10000);
  final led = n('led_mode', 1).toInt();
  final logMin = n('log_period_min', 10);
  final s = sensor ?? '';
  final gasSensor = s.startsWith('BME68') || s.startsWith('BME69');
  final gas = n('gas_enable', 1) == 1 && gasSensor;
  final wait = tagSensorWaitMs[s] ?? 20;
  final ledMa = tagLedMa(battType ?? n('batt_type', 0).toInt(), mv: mv);
  final meas = (_tagWakeMs + (fw24 ? _tagNapMs : wait + (gas ? _tagHeaterMs : 0))) * _tagRunMa / period;
  final heat = gas ? _tagHeaterMs * _lin(_tagHeaterMa, n('heater_temp_c', 300)) / period : 0.0;
  // «серцебиття»: спалах 15 мс кожні 5 с, разом із пробудженням ≈ 86 мкКл при 3,6 В
  final ledUa = switch (led) { 1 => _tagLedMs * ledMa / period, 4 => (5 + 15 * ledMa) / 5, _ => 0.0 };
  return (
    sleep: _tagSleepUa,
    adv: _lin(_tagAdvUc, n('tx_power', 0x1F)) / (adv / 1000),
    meas: meas,
    gas: heat,
    led: ledUa,
    log: logMin > 0 ? (fw24 ? _tagLog24Uc : _tagLogUc) / (logMin * 60) : 0.0,
  );
}

/// Середній струм мітки за її налаштуваннями, мкА.
double tagModelUa(Map cfg, String? sensor, {int? battType, num? mv, int? fw}) {
  final p = tagModelParts(cfg, sensor, battType: battType, mv: mv, fw: fw);
  return p.sleep + p.adv + p.meas + p.gas + p.led + p.log;
}

/// «нагрів газу 37 мкА · пакети 36 · виміри 20 · сон 7 · світлодіод 5,4 · журнал 5,4»: що з'їдає батарейку, від більшого.
String tagModelBreakdown(Map cfg, String? sensor, {int? battType, num? mv, int? fw}) {
  final p = tagModelParts(cfg, sensor, battType: battType, mv: mv, fw: fw);
  String f(double v) => v < 10 ? v.toStringAsFixed(1).replaceAll('.', ',') : v.toStringAsFixed(0);
  final parts = [
    ('пакети', p.adv), ('виміри', p.meas), ('нагрів газу', p.gas), ('світлодіод', p.led), ('журнал', p.log),
    ('сон', p.sleep),
  ].where((e) => e.$2 >= 0.05).toList()
    ..sort((a, b) => b.$2.compareTo(a.$2));
  return parts.indexed.map((e) => '${e.$2.$1} ${f(e.$2.$2)}${e.$1 == 0 ? ' мкА' : ''}').join(' · ');
}

/// На скільки вистачить батарейки: [line] — головне, [note] — звідки й чого бракує; [days] -1 — невідомо.
class BattEstimate {
  const BattEstimate(this.line, this.note, {this.days = -1, this.needType = false, this.needCfg = false});
  final String line;
  final String note;
  final int days;
  final bool needType, needCfg;

  /// [batt] — info "batt" мітки (≥ 2.2), [cfg] — її налаштування, [pct] — заряд %, [mv] — напруга.
  /// [own] false — налаштування змінено, але ще не збережено: прогноз мітки вже не про них, рахуємо за моделлю.
  /// [fw] — прошивка мітки як число (204 = 2.4; null — найновіша).
  static BattEstimate of({Map? batt, Map? cfg, String? sensor, num? pct, num? mv, int? fw, bool own = true}) {
    final b = batt == null ? null : BattInfo(Map<String, dynamic>.from(batt));
    final t = (own && b != null && b.type >= 0)
        ? b.type
        : ((cfg?['batt_type'] as num?)?.toInt() ?? (b != null && b.type >= 0 ? b.type : 0));
    final tName = battTypes.where((x) => x.$1 == t).firstOrNull?.$2;
    if (own && b != null && t > 0 && b.days >= 0) {
      return BattEstimate('$tName · вистачить ще ${b.left}',
          'За витратою, яку рахує сама мітка: середній струм ${b.avgUa.toStringAsFixed(1)} мкА'
          '${cfg != null ? ' (${tagModelBreakdown(cfg, sensor, battType: t, mv: mv, fw: fw)})' : ''}. Прогноз приблизний.',
          days: b.days);
    }
    final guessEr = t == 0 && mv != null && mv >= 3400;
    final cap = t > 0 ? battCapMah[t] : (guessEr ? 1200 : null);
    if (cap == null) {
      return const BattEstimate('Тип батарейки не вибрано',
          'Виберіть його в «Налаштування мітки» → «Батарея», і тут буде видно, на скільки вистачить.',
          needType: true);
    }
    if (cfg == null) {
      return BattEstimate('${guessEr ? 'Схоже на ER14250' : tName} · прогноз ще не пораховано',
          'Відкрийте «Налаштування мітки» один раз: за частотою вимірів і пакетів порахую, на скільки вистачить.',
          needCfg: true, needType: guessEr);
    }
    final tt = guessEr ? 4 : t;
    final ua = tagModelUa(cfg, sensor, battType: tt, mv: mv, fw: fw);
    final gas = (cfg['gas_enable'] as num?)?.toInt() == 1 && (sensor ?? '').startsWith('BME6');
    final er = tt == 4 || tt == 5;
    var leftUah = cap * 1000.0 * ((pct ?? 100).clamp(0, 100)) / 100;
    if (er && b != null && b.usedMah >= 0 && b.type == t) leftUah = (cap * 1000 - b.usedMah * 1000).clamp(0, cap * 1000.0);
    leftUah *= battUsable(tt, gas: gas);
    final days = min(leftUah / (ua + battSelfUa(tt)) / 24, 3650.0).floor();
    String f(double v) => v < 10 ? v.toStringAsFixed(1).replaceAll('.', ',') : v.toStringAsFixed(0);
    return BattEstimate(
        '${guessEr ? 'Схоже на ER14250' : tName} · вистачить ще ${BattInfo.daysText(days)}',
        'Оцінка за налаштуваннями: середній струм ≈ ${f(ua)} мкА (${tagModelBreakdown(cfg, sensor, battType: tt, mv: mv, fw: fw)}). '
        '${tt == 1 && gas ? 'CR2032 погано тягне нагрів газу (15 мА): краще ER14250 або 2 × AA. ' : ''}'
        '${guessEr ? 'Якщо батарейка інша, виберіть тип у налаштуваннях. ' : ''}'
        'Змініть налаштування — прогноз зміниться одразу.',
        days: days, needType: guessEr);
  }
}

/// Причини перезапуску мітки (info "rst", подія журналу 1).
const resetNames = {
  'power': 'увімкнення або просідання живлення', 'wdg': 'сторож (мітка зависла)', 'wwdg': 'сторож',
  'lowpwr': 'збій живлення', 'cmd': 'команда або перепрошивка', 'fault': 'збій програми', 'pin': 'кнопка reset',
  'ble': 'Bluetooth не запустився', 'sensor': 'датчик', 'ob': 'налаштування чипа',
};
const _resetIds = [null, 'power', 'wdg', 'wwdg', 'lowpwr', 'cmd', 'fault', 'pin', 'ble', 'sensor', 'ob'];

/// Подія з журналу мітки [код, деталь, додатково] → текст.
String tagEventText(int code, int detail, int extra) => switch (code) {
      1 => 'Перезапуск: ${resetNames[detail < _resetIds.length ? _resetIds[detail] : null] ?? detail}',
      2 => 'Низька напруга ${(detail / 1000).toStringAsFixed(2)} В — економія',
      3 => 'Критична напруга ${(detail / 1000).toStringAsFixed(2)} В — мітка майже не працює',
      4 => 'Напруга в нормі ${(detail / 1000).toStringAsFixed(2)} В',
      5 => 'Датчик не відповідає — перезапуск шини I2C',
      6 => 'Датчик знову працює (після $extra невдач)',
      _ => 'Подія $code',
    };

Map<String, dynamic> _liveFromBytes(List<int> b) {
  if (b.length < 16) return {};
  final d = ByteData.sublistView(Uint8List.fromList(b));
  final fl = b[1];
  return {
    'sensor': sensorModels[b[0]] ?? 'id${b[0]}',
    'valid': fl & 1 == 1,
    'temperature': d.getInt16(2, Endian.little) / 100,
    if (fl & 2 == 2) 'humidity': d.getUint16(4, Endian.little) / 100,
    'pressure': d.getUint32(6, Endian.little) / 100,
    if (fl & 4 == 4) 'gas_resistance': d.getUint32(10, Endian.little),
    'voltage': d.getUint16(14, Endian.little) / 1000,
  };
}

/// Спільний інтерфейс: напряму або через станцію.
abstract class AirSensorLink {
  String get via;
  Future<SensorState> read();
  Future<SensorState> write(SensorCfg cfg);
  Future<void> command(String cmd); // measure | reboot | defaults | end_config
  /// Оновити прошивку мітки; [on] — етап і частка 0..1. Повертає стан мітки з новою прошивкою.
  Future<SensorState> updateFirmware(void Function(String phase, double part) on);
  Future<void> close();
}

const _cmdCodes = {
  'measure': 1, 'reboot': 2, 'defaults': 3, 'end_config': 4, 'log_clear': 5, 'test_wdg': 6, 'identify': 7,
  'ota': 8, 'batt_new': 9, 'batt_same': 10,
};

/// Код команди; batt_left_N — батарейка не нова, лишилось ≈ N % (0x10 + N/10, прошивка ≥ 2.3).
int cmdCode(String cmd) =>
    cmd.startsWith('batt_left_') ? 0x10 + (int.parse(cmd.substring(10)) ~/ 10).clamp(0, 10) : _cmdCodes[cmd]!;

/// Напряму: телефон підключається до датчика по Bluetooth.
class AirSensorBle implements AirSensorLink {
  AirSensorBle(this.device);
  final BluetoothDevice device;
  BluetoothCharacteristic? _cfg, _live, _cmd, _info, _log;

  @override
  String get via => 'напряму по Bluetooth';

  Future<void> _open() async {
    if (_cfg != null && device.isConnected) return;
    await AirSensorScanner.hold(_connect);
  }

  Future<void> _connect() async {
    await FlutterBluePlus.stopScan();
    await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 15));
    final svc = (await device.discoverServices()).where((s) => s.uuid == asService).firstOrNull;
    if (svc == null) {
      await device.disconnect();
      throw Exception('Це не AirSensor (немає сервісу налаштувань)');
    }
    BluetoothCharacteristic? ch(Guid g) => svc.characteristics.where((c) => c.uuid == g).firstOrNull;
    _cfg = ch(asCfg);
    _live = ch(asLive);
    _cmd = ch(asCmd);
    _info = ch(asInfo);
    _log = ch(asLog);
  }

  @override
  Future<SensorState> read() async {
    await _open();
    if (_log != null) {
      // виставити годинник мітки, щоб записи журналу мали точний час
      final b = ByteData(8)
        ..setUint32(0, 0xFFFFFFFF, Endian.little)
        ..setUint32(4, DateTime.now().millisecondsSinceEpoch ~/ 1000, Endian.little);
      try {
        await _log!.write(b.buffer.asUint8List());
      } catch (_) {}
    }
    final cfg = SensorCfg.fromBytes(await _cfg!.read());
    final live = _live == null ? <String, dynamic>{} : _liveFromBytes(await _live!.read());
    Map<String, dynamic>? info;
    if (_info != null) {
      try {
        info = jsonDecode(utf8.decode(await _info!.read(), allowMalformed: true)) as Map<String, dynamic>;
      } catch (_) {}
    }
    return SensorState(cfg, info, live);
  }

  @override
  Future<SensorState> write(SensorCfg cfg) async {
    await _open();
    await _cfg!.write(cfg.toBytes(), allowLongWrite: true);
    await Future.delayed(const Duration(seconds: 2)); // датчик пише flash і оновлює info
    return read();
  }

  @override
  Future<void> command(String cmd) async {
    await _open();
    await _cmd!.write([cmdCode(cmd)]);
  }

  /// Мітка поруч з телефоном (коротке сканування за адресою) або null.
  static Future<BluetoothDevice?> findNearby(String mac, {Duration t = const Duration(seconds: 8)}) =>
      AirSensorScanner.hold(() => _find(mac.toUpperCase(), t));

  static Future<BluetoothDevice?> _find(String id, Duration t) async {
    BluetoothDevice? found;
    final sub = FlutterBluePlus.onScanResults.listen((rs) {
      for (final r in rs) {
        if (r.device.remoteId.str.toUpperCase() == id) found = r.device;
      }
    });
    try {
      await FlutterBluePlus.stopScan();
      await FlutterBluePlus.startScan(withRemoteIds: [id], timeout: t);
      final end = DateTime.now().add(t);
      while (found == null && DateTime.now().isBefore(end)) {
        await Future.delayed(const Duration(milliseconds: 200));
      }
    } finally {
      await FlutterBluePlus.stopScan();
      await sub.cancel();
    }
    return found;
  }

  @override
  Future<SensorState> updateFirmware(void Function(String phase, double part) on) =>
      AirSensorScanner.hold(() => _updateFirmware(on)); // поки оновлюється, пошук міток не заважає

  Future<SensorState> _updateFirmware(void Function(String phase, double part) on) async {
    final img = await TagFw.image();
    final la = loaderAddr(device.remoteId.str);
    on('Мітка переходить в оновлення…', 0);
    var ld = await _find(la, const Duration(seconds: 4)); // уже в завантажувачі (збій раніше)
    if (ld == null) {
      await _open();
      try {
        await _cmd!.write([_cmdCodes['ota']!]);
      } catch (_) {} // мітка розриває зв'язок одразу
      await close();
      _cfg = null;
      ld = await _find(la, const Duration(seconds: 30));
      if (ld == null) throw Exception('Мітка не перейшла в оновлення (потрібна прошивка 1.9)');
    }
    // Завантажувач (з v7.11 станції) після першої команди розриває зв'язок, стирає пам'ять без радіо
    // і чекає повторного підключення — тоді та сама команда вже без стирання.
    for (var attempt = 0;; attempt++) {
      if (await _send(ld!, img, on)) break;
      if (attempt > 0) throw Exception('Завантажувач не стер пам\'ять — спробуйте ще раз');
      on('Мітка стирає стару прошивку…', 0);
      await Future.delayed(const Duration(seconds: 2));
      ld = await _find(la, const Duration(seconds: 20));
      if (ld == null) throw Exception('Мітка не повернулась після стирання');
    }
    on('Мітка перезапускається…', 1);
    for (var k = 0; k < 4; k++) {
      await Future.delayed(const Duration(seconds: 4));
      try {
        _cfg = null;
        return await read();
      } catch (_) {}
    }
    throw Exception('Мітка не повернулась після оновлення');
  }

  /// false: завантажувач розірвав зв'язок після першої команди, щоб стерти пам'ять.
  Future<bool> _send(BluetoothDevice ld, Uint8List img, void Function(String phase, double part) on) async {
    await ld.connect(license: License.nonprofit, timeout: const Duration(seconds: 15));
    try {
      if (Platform.isAndroid) {
        try {
          await ld.requestMtu(247);
        } catch (_) {}
      }
      final svc = (await ld.discoverServices()).where((s) => s.uuid == otaService).firstOrNull;
      if (svc == null) throw Exception('Немає служби оновлення');
      BluetoothCharacteristic ch(Guid g) => svc.characteristics.firstWhere((c) => c.uuid == g);
      final base = ch(otaBase), conf = ch(otaConf), raw = ch(otaRaw);
      final ok = Completer<void>();
      final sub = conf.onValueReceived.listen((v) {
        if (v.isNotEmpty && v[0] == 1 && !ok.isCompleted) ok.complete();
      });
      try {
        await conf.setNotifyValue(true);
        final n = (min(244, ld.mtuNow - 3) ~/ 4) * 4;
        await base.write([2, 0x00, 0x70, 0x00], withoutResponse: true);
        await Future.delayed(const Duration(milliseconds: 2500)); // старий завантажувач стирає 28 сторінок тут же
        if (!ld.isConnected) return false;
        for (var i = 0; i < img.length; i += n) {
          await raw.write(img.sublist(i, min(i + n, img.length)), withoutResponse: true);
          await Future.delayed(const Duration(milliseconds: 15));
          on('Передаю', min(1.0, (i + n) / img.length));
        }
        await Future.delayed(const Duration(milliseconds: 500));
        await base.write([7, 0, 0, 0], withoutResponse: true);
        await ok.future.timeout(const Duration(seconds: 10),
            onTimeout: () => throw Exception(_notConfirmed));
      } finally {
        await sub.cancel();
      }
    } finally {
      try {
        await ld.disconnect();
      } catch (_) {}
    }
    return true;
  }

  @override
  Future<void> close() async {
    try {
      await device.disconnect();
    } catch (_) {}
  }
}

/// Через станцію: станція сама підключається до датчика (op ext_read / ext_write / ext_cmd).
class AirSensorViaStation implements AirSensorLink {
  AirSensorViaStation(this.station, this.mac);
  final Station station;
  final String mac;

  @override
  String get via => 'через станцію';

  Future<Map<String, dynamic>> _job(String op, Map<String, dynamic> args) async {
    final r = await station.request(op, {'mac': mac, ...args});
    final id = r['job'];
    final until = DateTime.now().add(const Duration(seconds: 75));
    while (DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(seconds: 1));
      final j = await station.request('ext_job', {'job': id});
      if (j['state'] == 'done') return Map<String, dynamic>.from((j['result'] as Map?) ?? {});
      if (j['state'] == 'error') {
        final e = '${j['err']}';
        throw Exception(e == 'not_found' ? 'Станція не бачить датчик' : 'Станція: $e');
      }
    }
    throw TimeoutException('Станція не дочекалася датчика');
  }

  SensorState _state(Map<String, dynamic> r) => SensorState(
        SensorCfg.fromJson(Map<String, dynamic>.from(r['cfg'] as Map)),
        (r['info'] as Map?)?.cast<String, dynamic>(),
        Map<String, dynamic>.from((r['live'] as Map?) ?? {}),
      );

  @override
  Future<SensorState> read() async => _state(await _job('ext_read', {}));

  @override
  Future<SensorState> write(SensorCfg cfg) async => _state(await _job('ext_write', {'cfg': cfg.toJson()}));

  @override
  // команди батарейки — кодом: станції до 7.22 назв не знають, а число передають мітці як є
  Future<void> command(String cmd) async => _job('ext_cmd', {'cmd': cmd.startsWith('batt_') ? cmdCode(cmd) : cmd});

  /// Станція бере свій образ (ble_sensor_fw/release) і сама передає його мітці.
  @override
  Future<SensorState> updateFirmware(void Function(String phase, double part) on) async {
    final r = await station.request('ext_ota', {'mac': mac});
    final id = r['job'];
    const ph = {'loader': 'Мітка переходить в оновлення…', 'erase': 'Мітка стирає стару прошивку…', 'upload': 'Передаю', 'reboot': 'Мітка перезапускається…'};
    final until = DateTime.now().add(const Duration(minutes: 7));
    while (DateTime.now().isBefore(until)) {
      await Future.delayed(const Duration(seconds: 1));
      final j = await station.request('ext_job', {'job': id});
      on(ph['${j['phase']}'] ?? 'Чекаю на станцію…', ((j['progress'] as num?) ?? 0) / 100);
      if (j['state'] == 'done') return _state(Map<String, dynamic>.from((j['result'] as Map?) ?? {}));
      if (j['state'] == 'error') {
        final e = '${j['err']}';
        throw Exception(const {
              'not_found': 'Станція не бачить мітку',
              'no_loader': 'Мітка не перейшла в оновлення (потрібна прошивка 1.9)',
              'not_confirmed': _notConfirmed,
              'not_erased': 'Завантажувач не стер пам\'ять — спробуйте ще раз',
              'no_return': 'Мітка не повернулась після оновлення',
              'no_image': 'На станції немає образу прошивки (оновіть станцію)',
            }[e] ??
            'Станція: $e');
      }
    }
    throw TimeoutException('Станція не завершила оновлення');
  }

  @override
  Future<void> close() async {}
}

/// Пошук датчиків станцією (op ext_scan): ті самі дані, що бачить вона.
Future<List<SensorSeen>> stationScan(Station station) async {
  final r = await station.request('ext_scan', {'secs': 20});
  final out = <SensorSeen>[];
  for (final e in (r['list'] as List? ?? [])) {
    final m = Map<String, dynamic>.from(e as Map);
    final s = SensorSeen('${m['mac']}')
      ..name = '${m['name'] ?? ''}'
      ..rssi = (m['rssi'] as num?)?.toInt()
      ..airsensor = m['airsensor'] == true
      ..seen = DateTime.now().subtract(Duration(seconds: (m['age'] as num?)?.toInt() ?? 0));
    s.vals.addAll(Map<String, dynamic>.from((m['vals'] as Map?) ?? {}));
    out.add(s);
  }
  return out;
}
