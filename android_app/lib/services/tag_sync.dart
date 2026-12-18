import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import 'air_sensor.dart';
import 'diary.dart' show Diary;

/// Журнали прив'язаних до станції BLE-міток через телефон (PROTOCOL.md §7).
///
/// Коли телефон поруч із міткою, а станція її не чує (мітка на балконі, дача, станція вимкнена),
/// телефон сам — і на екрані, і у фоні (Workmanager раз на ~15 хв) — забирає з мітки нові записи
/// журналу, виставляє їй годинник і шле записи на сервер (`POST /api/<id>/tag_log`). Сервер
/// бере кожен запис (мітка, seq) один раз: якщо його вже дослала станція або інший телефон, дубля
/// не буде, і якщо на цей час уже є живі дані станції — теж.
class TagSync {
  static const _tagsKey = 'tag_sync_tags', _curKey = 'tag_sync_cursor', _lastKey = 'tag_sync_last';
  static const minGap = Duration(minutes: 10);
  static bool _busy = false;
  static Station? _st;

  /// На екрані: запам'ятовувати прив'язані мітки зі стану станції і пробувати синхронізацію.
  static void attach(Station st) {
    if (kIsWeb) return;
    _st = st;
    st.addListener(_onState);
  }

  static int _remT = 0;

  static void _onState() {
    final s = _st?.state;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (s == null || now - _remT < 60000) return; // стан приходить часто — раз на хвилину досить
    _remT = now;
    remember(s).then((_) => run()).catchError((_) => 0);
  }

  /// Прив'язані мітки зі стану станції (`state.ext`) — для фону, коли стану немає.
  static Future<void> remember(Map<String, dynamic> state) async {
    final l = state['ext'];
    if (l is! List) return;
    final tags = [
      for (final e in l)
        if (e is Map && e['mac'] is String)
          {
            'mac': '${e['mac']}'.toUpperCase(),
            'outdoor': e['outdoor'] == true,
            'age': e['age'],
            'got': (e['log'] is Map) ? (e['log'] as Map)['got'] : null,
            'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          },
    ];
    await (await SharedPreferences.getInstance()).setString(_tagsKey, jsonEncode(tags));
  }

  /// Один прохід: знайти прив'язані мітки поруч, забрати нові записи, віддати серверу.
  /// [force] — без паузи між проходами (кнопка, тест). Повертає кількість нових записів на сервері.
  static Future<int> run({bool force = false, bool background = false}) async {
    if (kIsWeb || _busy) return 0;
    final p = await SharedPreferences.getInstance();
    final last = p.getInt(_lastKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (!force && now - last < minGap.inSeconds) return 0;
    final tags = _tags(p);
    if (tags.isEmpty || await Diary.ctx() == null) return 0;
    await PhoneSeen.load();
    // станція чує мітку сама (дані свіжі) — нехай вона й забирає; телефон — коли станція не чує
    final want = tags.where((t) {
      final age = (t['age'] as num?)?.toInt();
      final stale = now - ((t['ts'] as num?)?.toInt() ?? 0);
      return age == null || age + stale > 600;
    }).toList();
    if (want.isEmpty) return 0;
    if (await FlutterBluePlus.adapterState.first != BluetoothAdapterState.on) return 0;
    if (FlutterBluePlus.isScanningNow) return 0; // сторінка «Зовнішній датчик» сама сканує
    _busy = true;
    await p.setInt(_lastKey, now);
    var total = 0;
    try {
      final seen = await _scan({for (final t in want) t['mac'] as String});
      for (final t in want) {
        final dev = seen[t['mac']];
        if (dev == null) continue;
        try {
          total += await _syncOne(p, dev, t);
        } catch (e) {
          debugPrint('[tags] ${t['mac']}: $e');
        }
      }
    } finally {
      _busy = false;
    }
    if (total > 0) debugPrint('[tags] ${background ? 'фон' : 'екран'}: +$total записів на сервер');
    return total;
  }

  static List<Map<String, dynamic>> _tags(SharedPreferences p) {
    try {
      return [for (final e in jsonDecode(p.getString(_tagsKey) ?? '[]') as List) (e as Map).cast<String, dynamic>()];
    } catch (_) {
      return [];
    }
  }

  /// Коротке сканування з фільтром за адресами (Android сканує так і з вимкненим екраном).
  static Future<Map<String, BluetoothDevice>> _scan(Set<String> macs) async {
    final out = <String, BluetoothDevice>{};
    final sub = FlutterBluePlus.onScanResults.listen((rs) {
      for (final r in rs) {
        final m = r.device.remoteId.str.toUpperCase();
        if (macs.contains(m)) {
          out[m] = r.device;
          PhoneSeen.note(m, r.rssi);
        }
      }
    });
    try {
      await FlutterBluePlus.startScan(withRemoteIds: macs.toList(), timeout: const Duration(seconds: 8));
      await FlutterBluePlus.isScanning.where((s) => !s).first.timeout(const Duration(seconds: 12));
    } catch (_) {
    } finally {
      await sub.cancel();
      await PhoneSeen.save();
    }
    return out;
  }

  static Future<int> _syncOne(SharedPreferences p, BluetoothDevice dev, Map<String, dynamic> t) async {
    final mac = t['mac'] as String;
    final cur = (jsonDecode(p.getString(_curKey) ?? '{}') as Map).cast<String, dynamic>();
    final since = [(cur[mac] as num?)?.toInt() ?? 0, (t['got'] as num?)?.toInt() ?? 0].reduce((a, b) => a > b ? a : b);
    await dev.connect(license: License.nonprofit, timeout: const Duration(seconds: 15));
    TagLog log;
    try {
      final svc = (await dev.discoverServices()).where((s) => s.uuid == asService).firstOrNull;
      final ch = svc?.characteristics.where((c) => c.uuid == asLog).firstOrNull;
      if (ch == null) return 0; // прошивка < 1.3: журналу немає
      log = await TagLog.read(ch, since);
    } finally {
      try {
        await dev.disconnect();
      } catch (_) {}
    }
    var added = 0;
    if (log.records.isNotEmpty) {
      final x = (await Diary.ctx())!;
      final prefix = t['outdoor'] == true ? 'out_' : 'x${mac.replaceAll(':', '').substring(8).toLowerCase()}_';
      final rows = [
        for (final r in log.records)
          if (r.ts != null) [r.seq, r.ts, r.values],
      ];
      final u = x.$1.replace(path: '/api/${x.$3}/tag_log');
      final res = await http
          .post(u, headers: x.$2, body: jsonEncode({'mac': mac, 'prefix': prefix, 'rows': rows}))
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw Exception('сервер: HTTP ${res.statusCode}');
      added = ((jsonDecode(res.body) as Map)['new'] as num?)?.toInt() ?? 0;
    }
    cur[mac] = log.next;
    await p.setString(_curKey, jsonEncode(cur));
    return added;
  }
}

/// Запис журналу мітки.
class TagRecord {
  TagRecord(this.seq, this.t, this.flags, this.values);
  final int seq, t, flags;
  final Map<String, Object> values; // числа; подія — '_ev': [код, деталь, додатково]
  int? ts; // unix-час після перерахунку
  bool approx = false;
}

/// Журнал мітки: формат GATT `log` (PROTOCOL.md §7).
class TagLog {
  TagLog(this.first, this.next, this.periodMin, this.records);
  final int first, next, periodMin;
  final List<TagRecord> records;

  static const fUnix = 1, fTp = 2, fHum = 4, fGas = 8, fEvt = 0x40, fBoot = 0x80;

  /// Прочитати записи від [since] і заодно виставити мітці годинник.
  static Future<TagLog> read(BluetoothCharacteristic ch, int since, {int limit = 4000}) async {
    var seq = since;
    final recs = <TagRecord>[];
    while (true) {
      final w = ByteData(8)
        ..setUint32(0, seq, Endian.little)
        ..setUint32(4, DateTime.now().millisecondsSinceEpoch ~/ 1000, Endian.little);
      await ch.write(w.buffer.asUint8List());
      final b = Uint8List.fromList(await ch.read());
      if (b.length < 24) throw Exception('журнал: коротка відповідь');
      final d = ByteData.sublistView(b);
      final first = d.getUint32(0, Endian.little), next = d.getUint32(4, Endian.little);
      final start = d.getUint32(8, Endian.little), n = b[12], rs = b[13], per = b[14];
      final up = d.getUint32(16, Endian.little), unix = d.getUint32(20, Endian.little);
      for (var i = 0; i < n; i++) {
        final o = 24 + i * rs;
        if (o + 16 > b.length) break;
        final f = b[o + 11];
        if (f == 0xFF) continue;
        final v = <String, Object>{'battery': b[o + 14]};
        if (b[o + 15] != 0) v['voltage'] = (1500 + b[o + 15] * 10) / 1000;
        if (f & fEvt != 0) {
          // подія (прошивка ≥ 1.5): перезапуск, напруга, датчик — сервер зберігає окремо від даних
          v['_ev'] = [d.getInt16(o + 4, Endian.little), d.getUint16(o + 6, Endian.little),
            b[o + 8] | b[o + 9] << 8 | b[o + 10] << 16];
        } else if (f & fTp != 0) {
          v['temperature'] = d.getInt16(o + 4, Endian.little) / 100;
          v['pressure'] = (b[o + 8] | b[o + 9] << 8 | b[o + 10] << 16) / 100;
        }
        if (f & fEvt == 0 && f & fHum != 0) v['humidity'] = d.getUint16(o + 6, Endian.little) / 100;
        if (f & fEvt == 0 && f & fGas != 0) v['gas_resistance'] = d.getUint16(o + 12, Endian.little) * 100;
        recs.add(TagRecord(start + i, d.getUint32(o, Endian.little), f, v));
      }
      seq = start + n;
      if (n == 0 || seq >= next || recs.length >= limit) {
        final log = TagLog(first, next, per, recs);
        log._times(up, unix);
        return log;
      }
    }
  }

  /// Записи без годинника (від увімкнення) → unix-час, як ext_sensor.log_times на станції.
  void _times(int uptime, int unixNow) {
    final per = (periodMin > 0 ? periodMin : 10) * 60;
    final segs = <List<TagRecord>>[];
    var cur = <TagRecord>[];
    for (final r in records) {
      if (r.flags & fBoot != 0 && cur.isNotEmpty) {
        segs.add(cur);
        cur = [];
      }
      cur.add(r);
    }
    if (cur.isNotEmpty) segs.add(cur);
    int? nextTs;
    for (var si = segs.length - 1; si >= 0; si--) {
      final seg = segs[si];
      int? off;
      var approx = false;
      if (si == segs.length - 1 && unixNow != 0) {
        off = unixNow - uptime;
      } else {
        for (var k = 1; k < seg.length; k++) {
          if (seg[k].flags & fUnix != 0) {
            off = seg[k].t - (seg[k - 1].t + per);
            approx = true;
            break;
          }
        }
      }
      if (off == null && nextTs != null) {
        final unc = seg.where((r) => r.flags & fUnix == 0).toList();
        if (unc.isNotEmpty) {
          off = nextTs - per - unc.last.t;
          approx = true;
        }
      }
      for (final r in seg) {
        if (r.flags & fUnix != 0) {
          r.ts = r.t;
        } else if (off != null) {
          r.ts = r.t + off;
          r.approx = approx;
        }
      }
      final known = seg.where((r) => r.ts != null);
      if (known.isNotEmpty) nextTs = known.first.ts;
    }
  }
}
