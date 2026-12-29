import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier, debugPrint, kIsWeb;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../station.dart';
import 'alerts.dart';
import 'connector.dart';
import 'home_widget_sync.dart';
import 'photo_send.dart';

/// Одне фото в черзі на рамку: копія оригіналу на телефоні + як його показувати.
class QueueItem {
  QueueItem({
    required this.id,
    required this.name,
    this.path = '',
    this.rot = 0,
    this.fit = '',
    this.align = 'center',
    this.crop,
    this.show = false,
    this.tries = 0,
    this.err = '',
  });

  final String id, name, path;
  final int rot;
  final String fit, align;
  final List<double>? crop; // [z, cx, cy]
  final bool show;
  int tries;
  String err;

  Map<String, dynamic> get look => {'rot': rot, 'fit': fit, 'align': align};

  Map<String, dynamic> toJson() => {
    'id': id, 'name': name, 'path': path, 'rot': rot, 'fit': fit, 'align': align,
    'crop': crop, 'show': show, 'tries': tries, 'err': err, //
  };

  static QueueItem fromJson(Map<String, dynamic> j) => QueueItem(
    id: '${j['id']}',
    name: '${j['name']}',
    path: '${j['path'] ?? ''}',
    rot: (j['rot'] as num?)?.toInt() ?? 0,
    fit: '${j['fit'] ?? ''}',
    align: '${j['align'] ?? 'center'}',
    crop: (j['crop'] as List?)?.map((e) => (e as num).toDouble()).toList(),
    show: j['show'] == true,
    tries: (j['tries'] as num?)?.toInt() ?? 0,
    err: '${j['err'] ?? ''}',
  );
}

/// Черга «Фото на рамку» з гарантією доставки.
///
/// Фото спершу копіюються в пам'ять додатка й записуються в чергу, і лише потім надсилаються —
/// у фоні, незалежно від того, чи відкрита сторінка. Не вдалося — повтор (30 с, 1, 2, 5, 10 хв…),
/// а якщо додаток закрили — Android сам запустить відправку через сервер, щойно буде інтернет.
/// Про хід і результат — сповіщення.
class SendQueue {
  static const _key = 'send_queue';
  static const _metaKey = 'send_queue_meta'; // налаштування фото, надісланих сервером у фоні
  static const _lockKey = 'send_queue_lock';
  static const task = 'airstation_send';
  static const _nId = 7301;

  /// Фото, що чекають відправки (для показу в додатку).
  static final items = ValueNotifier<List<QueueItem>>(const []);

  /// Що зараз відбувається (null — нічого).
  static final status = ValueNotifier<String?>(null);

  static Station? _st;
  static bool _running = false;
  static Timer? _retry;
  static final Map<String, Uint8List> _mem = {}; // веб-демо: без файлів

  static Future<void> init(Station st) async {
    _st = st;
    items.value = await _load();
    st.addListener(_onStation);
    if (items.value.isNotEmpty) Timer(const Duration(seconds: 5), pump);
  }

  static bool _wasConnected = false;
  static void _onStation() {
    final c = _st?.connected == true && _st?.offline != true;
    if (c && !_wasConnected) {
      if (items.value.isNotEmpty) pump();
      _applyPendingMeta();
    }
    _wasConnected = c;
  }

  // ---------- збереження ----------

  static Future<List<QueueItem>> _load() async {
    final p = await SharedPreferences.getInstance();
    await p.reload(); // інший процес (фонова задача) міг змінити чергу
    try {
      return [for (final e in jsonDecode(p.getString(_key) ?? '[]') as List) QueueItem.fromJson((e as Map).cast())];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _save(List<QueueItem> l) async {
    items.value = List.unmodifiable(l);
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode([for (final i in l) i.toJson()]));
  }

  static Future<Directory> _dir() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/send_queue');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  static Future<Uint8List> _read(QueueItem i) async => kIsWeb ? _mem[i.id]! : await File(i.path).readAsBytes();

  static Future<void> _drop(QueueItem i) async {
    _mem.remove(i.id);
    if (!kIsWeb && i.path.isNotEmpty) {
      try {
        await File(i.path).delete();
      } catch (_) {}
    }
  }

  /// Поставити фото в чергу. Оригінали копіюються одразу — далі галерею можна закривати.
  static Future<int> add(
    List<(String name, Uint8List bytes, Map<String, dynamic> look, List<double>? crop)> photos, {
    bool show = true,
  }) async {
    final l = [...await _load()];
    final stamp = DateTime.now().millisecondsSinceEpoch;
    for (final (k, (name, bytes, look, crop)) in photos.indexed) {
      final id = '${stamp}_$k';
      var path = '';
      if (kIsWeb) {
        _mem[id] = bytes;
      } else {
        path = '${(await _dir()).path}/$id.img';
        await File(path).writeAsBytes(bytes, flush: true);
      }
      l.add(
        QueueItem(
          id: id,
          name: jpgName(name),
          path: path,
          rot: (look['rot'] as int?) ?? 0,
          fit: '${look['fit'] ?? ''}',
          align: '${look['align'] ?? 'center'}',
          crop: crop,
          show: show && k == photos.length - 1,
        ),
      );
    }
    await _save(l);
    unawaited(_scheduleBackground());
    unawaited(pump());
    return photos.length;
  }

  /// Прибрати з черги (кнопка «Скасувати»).
  static Future<void> remove(String id) async {
    final l = [...await _load()];
    for (final i in l.where((e) => e.id == id)) {
      await _drop(i);
    }
    l.removeWhere((e) => e.id == id);
    await _save(l);
  }

  static Future<void> clear() async {
    for (final i in await _load()) {
      await _drop(i);
    }
    await _save([]);
    await _note(null, null);
  }

  // ---------- відправка ----------

  static Future<(String, Uint8List)> _prepare(QueueItem i) async {
    final raw = await _read(i);
    final c = i.crop;
    if (c != null && c.length == 3) return (i.name, await cropJpeg(raw, i.rot, c[0], c[1], c[2]));
    return (i.name, await prepareJpeg(raw));
  }

  static Map<String, dynamic> _lookAfter(QueueItem i) =>
      i.crop != null ? {'rot': 0, 'fit': 'cover', 'align': 'center'} : i.look;

  static bool _changed(Map<String, dynamic> m) => m['rot'] != 0 || m['fit'] != '' || m['align'] != 'center';

  /// Чи хтось інший (фонова задача / основний процес) уже надсилає.
  static Future<bool> _lock() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final t = p.getInt(_lockKey) ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - t < 90000) return false;
    await p.setInt(_lockKey, now);
    return true;
  }

  static Future<void> _touch() async =>
      (await SharedPreferences.getInstance()).setInt(_lockKey, DateTime.now().millisecondsSinceEpoch);
  static Future<void> _unlock() async => (await SharedPreferences.getInstance()).remove(_lockKey);

  /// Надіслати все, що в черзі. [background] — без станції (лише сервер), з фонової задачі Android.
  static Future<bool> pump({bool background = false}) async {
    if (_running) return true;
    _running = true;
    _retry?.cancel();
    if (!await _lock()) {
      // надсилає інший процес (фонова задача) — перевіримо пізніше
      _running = false;
      if (!background) _retry = Timer(const Duration(seconds: 60), pump);
      return false;
    }
    var sent = 0, failed = 0;
    String? lastErr;
    try {
      var l = await _load();
      final total = l.length;
      while (l.isNotEmpty) {
        final i = l.first;
        final n = sent + failed + 1;
        await _note('Надсилаю фото $n з $total на рамку…', i.name, progress: (n - 1, total));
        String? err;
        try {
          await _touch();
          final prep = await _prepare(i);
          err = await _sendOne(i, prep, background: background, onStatus: (s) => status.value = s);
        } catch (e) {
          err = '$e'.replaceFirst('Exception: ', '');
        }
        l = await _load(); // могли додати нові фото, поки надсилали
        final k = l.indexWhere((e) => e.id == i.id);
        if (err == null) {
          sent++;
          if (k >= 0) l.removeAt(k);
          await _drop(i);
        } else {
          failed++;
          lastErr = err;
          if (k >= 0) {
            l[k]
              ..tries += 1
              ..err = err;
            // невдале — в кінець, щоб не заважало іншим
            l.add(l.removeAt(k));
          }
          debugPrint('[sendq] ${i.name}: $err');
        }
        await _save(l);
        // усі, що лишились, уже пробували в цьому проході — далі повтор пізніше
        if (l.isNotEmpty && l.every((e) => e.err.isNotEmpty) && failed >= l.length) break;
      }
      final left = l.length;
      if (left == 0) {
        await _note(null, null);
        if (sent > 0) await _result('Надіслано на рамку: $sent фото', 'Усе дійшло.');
        if (!background && !kIsWeb) {
          try {
            await Workmanager().cancelByUniqueName(task);
          } catch (_) {}
        }
      } else {
        final tries = l.map((e) => e.tries).reduce((a, b) => a < b ? a : b);
        final wait = _backoff(tries);
        await _result(
          sent > 0 ? 'Надіслано $sent, ще $left чекають' : 'Фото ще не надіслано ($left)',
          'Повторю ${wait.inMinutes >= 1 ? 'за ${wait.inMinutes} хв' : 'за ${wait.inSeconds} с'} або щойно буде зв\'язок. ${lastErr ?? ''}',
        );
        if (!background) {
          _retry = Timer(wait, pump);
          await _scheduleBackground(); // якщо додаток закриють — Android дошле сам
        }
      }
      return left == 0;
    } finally {
      status.value = null;
      _running = false;
      await _unlock();
    }
  }

  static Duration _backoff(int tries) => const [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 10),
  ][tries.clamp(1, 5) - 1];

  /// null — надіслано, інакше текст помилки.
  static Future<String?> _sendOne(
    QueueItem i,
    (String, Uint8List) prep, {
    required bool background,
    void Function(String)? onStatus,
  }) async {
    final look = _lookAfter(i);
    final st = _st;
    // 1) інтернет-сервер — найшвидше, і працює навіть з фонової задачі
    final c0 = await Connector.savedCloud();
    final lan = await Connector.savedLan();
    String? err;
    for (final c in [?c0, ?lan]) {
      final cfg = await Connector.hubAuth(c);
      if (hubBase(cfg) == null) continue;
      try {
        onStatus?.call(c == lan ? 'Надсилаю через сервер у домашній мережі…' : 'Надсилаю через інтернет…');
        final names = await sendViaServer(cfg, [prep]);
        final name = names.last;
        if (st != null && !background) {
          if (_changed(look)) unawaited(applyMetaWhenSynced(st, name, look));
          if (i.show) unawaited(showWhenSynced(st, name));
        } else if (_changed(look) || i.show) {
          await _addPendingMeta(name, look, i.show);
        }
        return null;
      } catch (e) {
        err = 'сервер: $e'.replaceFirst('Exception: ', '');
      }
    }
    if (background || st == null) return err ?? 'сервер не налаштовано';
    // 2) напряму через станцію (Bluetooth або хмара MQTT)
    if (!st.connected || st.offline) {
      onStatus?.call('Підключаюсь до станції…');
      await connector.run(manual: true);
    }
    if (!st.connected || st.offline) return err ?? 'станція недоступна';
    final r = await sendViaStation(st, prep.$1, prep.$2, show: i.show, onStatus: onStatus, progress: (_) => _touch());
    if (r == null) return 'скасовано';
    if (_changed(look)) {
      try {
        await st.request('photo_meta', {'name': r, ...look, if (i.show) 'show': true});
      } catch (_) {
        /* станція до 6.64 */
      }
    }
    if (i.show) await st.command('photo_show', {'frame': true});
    return null;
  }

  // ---------- налаштування фото, надісланих у фоні ----------

  static Future<void> _addPendingMeta(String name, Map<String, dynamic> look, bool show) async {
    final p = await SharedPreferences.getInstance();
    final l = (jsonDecode(p.getString(_metaKey) ?? '[]') as List).cast<Map>();
    l.add({'name': name, 'look': look, 'show': show, 'at': DateTime.now().millisecondsSinceEpoch});
    await p.setString(_metaKey, jsonEncode(l));
  }

  static Future<void> _applyPendingMeta() async {
    final st = _st;
    if (st == null) return;
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final l = (jsonDecode(p.getString(_metaKey) ?? '[]') as List).cast<Map>();
    if (l.isEmpty) return;
    final keep = <Map>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final m in l) {
      final look = (m['look'] as Map).cast<String, dynamic>();
      try {
        if (_changed(look)) await st.request('photo_meta', {'name': m['name'], ...look});
        if (m['show'] == true) await st.request('photo_show', {'name': m['name'], 'frame': true});
      } catch (_) {
        // станція ще не забрала фото з сервера — спробуємо пізніше (до доби)
        if (now - ((m['at'] as num?) ?? now) < 86400000) keep.add(m);
      }
    }
    await p.setString(_metaKey, jsonEncode(keep));
  }

  // ---------- фонова задача Android ----------

  static Future<void> _scheduleBackground() async {
    if (kIsWeb) return;
    try {
      await HomeWidgetSync.ensureInit();
      await Workmanager().registerOneOffTask(
        task,
        task,
        existingWorkPolicy: ExistingWorkPolicy.replace,
        initialDelay: const Duration(minutes: 2),
        constraints: Constraints(networkType: NetworkType.connected),
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 1),
      );
    } catch (e) {
      debugPrint('[sendq] workmanager: $e');
    }
  }

  /// Виклик із фонової задачі: true — черга порожня (задачу не повторювати).
  static Future<bool> runBackground() async {
    final ok = await pump(background: true);
    return ok; // false → Android повторить пізніше (backoff)
  }

  // ---------- сповіщення ----------

  static Future<void> _note(String? text, String? name, {(int, int)? progress}) async {
    status.value = text;
    if (text == null) {
      await Alerts.cancel(_nId);
      return;
    }
    await Alerts.progress(_nId, text, name ?? '', progress);
  }

  static Future<void> _result(String title, String body) async {
    await Alerts.cancel(_nId);
    await Alerts.notify(_nId + 1, title, body, channel: 'photo_send', payload: 'photos');
  }
}
