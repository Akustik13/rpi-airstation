import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'services/alerts.dart';
import 'services/aqi.dart';
import 'transport/demo_transport.dart';
import 'transport/transport.dart';

/// Підключена станція: запити з id, підписка на стан, кеш налаштувань.
class Station extends ChangeNotifier {
  Transport? _t;
  StreamSubscription? _msgSub, _aliveSub;
  Timer? _ping;
  int _nextId = 1;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};

  Map<String, dynamic>? state; // останній знімок (docs/PROTOCOL.md §3)

  /// Коли телефон отримав цей знімок (null — архів або ще немає). state.ts — час останнього виміру
  /// станції за її годинником, тож для «чи свіжий стан» береться цей час.
  DateTime? stateRx;
  Map<String, String> settings = {};
  List<String> screens = [];

  /// Усі екрани станції, разом із прихованими: [{id, name, on}] (якщо станція повідомляє).
  List<Map<String, dynamic>> screensAll = [];

  /// Мініатюри екранів (op screen_shot), кеш на сеанс.
  final Map<String, Uint8List> shots = {};
  final Set<String> _shotMissing = {};
  Future<void> _shotQueue = Future.value();
  bool shotsUnsupported = false;
  bool authRequired = false;
  String? pin;
  String? error;
  bool connecting = false;
  bool lost = false;

  /// Сервер повідомив (retained `/status`), що станція офлайн.
  bool peerOffline = false;

  /// Час останніх даних станції (state.ts).
  DateTime? get stateAt {
    final ts = state?['ts'];
    return ts is num && ts > 0 ? DateTime.fromMillisecondsSinceEpoch((ts * 1000).round()) : null;
  }

  /// Телефон на зв'язку із сервером, але сама станція офлайн (LWT або дані старші за 3 хв).
  bool get stationOffline {
    if (!connected || offline) return false;
    final at = stateAt;
    return peerOffline || (at != null && DateTime.now().difference(at) > const Duration(minutes: 3));
  }

  /// Міні-графіки для плиток огляду: ключ -> значення за останні 6 год.
  Map<String, List<double>> sparks = {};

  /// Діапазон тиску (мін, макс) за період `gauge_p_span` год — внутрішня дуга барометра.
  (double, double)? pressureBand;


  /// Погодинні значення за добу: ключ -> [[ts, середнє], ...] (стовпчики на головній).
  Map<String, List<List<double>>> day = {};

  /// Мін–макс за добу (для подвійної шкали стилю scan).
  (double, double)? dayRange(String k) {
    final d = day[k];
    if (d == null || d.length < 2) return null;
    final v = d.map((p) => p[1]);
    return (v.reduce(min), v.reduce(max));
  }

  /// Опис налаштувань станції (op settings_schema), кешується.
  List<Map<String, dynamic>>? schema;
  Future<List<Map<String, dynamic>>?> loadSchema({bool force = false}) async {
    if (schema != null && !force) return schema;
    try {
      final r = await request('settings_schema');
      final list = (r['items'] ?? r['schema'] ?? r['list']) as List?;
      schema = (list ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    } catch (_) {
      schema = null;
    }
    return schema;
  }
  DateTime? _sparkAt;
  bool _sparkBusy = false;

  /// Стан модулів станції (BLE / хмара), якщо станція його повідомляє.
  Map<String, String> get moduleStatus =>
      ((state?['status'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v'));

  bool get connected => _t != null && !connecting;
  String get label => offline ? 'Немає зв\'язку' : (_t?.label ?? '');

  /// Немає зв'язку: показуємо збережені (архівні) дані, підключення пробується у фоні.
  bool offline = false;
  DateTime? cachedAt;
  bool get showHome => connected || offline;

  /// Демо-режим (без справжньої станції): нічого не зберігаємо на телефон.
  bool get isDemo => _t is DemoTransport;
  DateTime? _cacheSaved;

  /// Зберегти останній знімок (стан, налаштування, графіки) — для показу без зв'язку.
  Future<void> saveCache({bool force = false}) async {
    if (state == null || offline || (_t is DemoTransport && !force)) return;
    final now = DateTime.now();
    if (!force && _cacheSaved != null && now.difference(_cacheSaved!).inSeconds < 60) return;
    _cacheSaved = now;
    final p = await SharedPreferences.getInstance();
    await p.setString(
        'cache_v1',
        jsonEncode({
          'at': now.millisecondsSinceEpoch,
          'state': state,
          'settings': settings,
          'sparks': sparks,
          'day': day,
          'pband': pressureBand == null ? null : [pressureBand!.$1, pressureBand!.$2],
        }));
  }

  /// Показати архівні дані без зв'язку. false — архіву немає.
  Future<bool> loadCache() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString('cache_v1');
      if (raw == null) return false;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      state = (j['state'] as Map).cast<String, dynamic>();
      stateRx = null;
      settings = ((j['settings'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v'));
      sparks = ((j['sparks'] as Map?) ?? {})
          .map((k, v) => MapEntry('$k', (v as List).map((e) => (e as num).toDouble()).toList()));
      day = ((j['day'] as Map?) ?? {}).map((k, v) => MapEntry(
          '$k', (v as List).map((e) => (e as List).map((x) => (x as num).toDouble()).toList()).toList()));
      final pb = j['pband'] as List?;
      pressureBand = pb == null ? null : ((pb[0] as num).toDouble(), (pb[1] as num).toDouble());
      cachedAt = DateTime.fromMillisecondsSinceEpoch((j['at'] as num).toInt());
      offline = true;
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Вийти з режиму «без зв'язку» до екрана вибору станції.
  void leaveOffline() {
    offline = false;
    notifyListeners();
  }

  Future<void> connect(Transport t, {String? pin}) async {
    await disconnect(keepData: offline || state != null);
    connecting = true;
    error = null;
    lost = false;
    peerOffline = false;
    this.pin = (pin == null || pin.isEmpty) ? null : pin;
    notifyListeners();
    try {
      await t.open();
      _t = t;
      _msgSub = t.messages.listen(_onMsg);
      _aliveSub = t.alive.listen((ok) {
        lost = !ok;
        notifyListeners();
      });
      final hello = await request('hello');
      authRequired = hello['auth_required'] == true;
      if (authRequired && this.pin != null) await request('auth', {'pin': this.pin});
      await refreshAll();
      await request('subscribe', {'interval': 3});
      offline = false;
      saveCache();
      loadSparks();
      _ping = Timer.periodic(const Duration(seconds: 30), (_) {
        request('subscribe', {'interval': 3}).catchError((_) => <String, dynamic>{});
        if (stationOffline) notifyListeners(); // плашка «станція офлайн», коли дані застаріли
      });
    } catch (e) {
      error = _human(e);
      await t.close();
      _t = null;
      rethrow;
    } finally {
      connecting = false;
      notifyListeners();
    }
  }

  Future<void> refreshAll() async {
    state = await request('state');
    stateRx = DateTime.now();
    final s = await request('settings_get');
    settings = s.map((k, v) => MapEntry(k, '$v'));
    final sc = await request('screens');
    screens = ((sc['list'] as List?) ?? []).map((e) => '$e').toList();
    screensAll = ((sc['all'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    notifyListeners();
  }

  /// Екрани в автопрокрутці (порядок), з налаштування `carousel` або зі списку станції.
  List<String> get carousel {
    final c = (settings['carousel'] ?? '').split(',').where((e) => e.isNotEmpty).toList();
    if (c.isNotEmpty) return c;
    if (screensAll.isNotEmpty) return [for (final e in screensAll) if (e['on'] != false) '${e['id']}'];
    return List.of(screens);
  }

  /// Усі відомі екрани: увімкнені за порядком, далі приховані.
  List<String> get allScreenIds {
    final ids = [for (final e in screensAll) '${e['id']}', ...screens];
    final car = carousel;
    return [...car, ...ids.where((i) => !car.contains(i)).toSet()];
  }

  Future<void> setCarousel(List<String> ids) async {
    await saveSettings({'carousel': ids.join(',')});
    try {
      await refreshAll();
    } catch (_) {}
  }

  /// Мініатюра екрана (JPEG) — null, якщо станція цього ще не вміє.
  /// Запити йдуть по черзі: станція малює кожен екран до ~6 с.
  Future<Uint8List?> screenShot(String id, {bool force = false}) {
    final done = Completer<Uint8List?>();
    _shotQueue = _shotQueue.then((_) async => done.complete(await _shot(id, force))).catchError((_) {});
    return done.future;
  }

  Future<Uint8List?> _shot(String id, bool force) async {
    if (!force && shots.containsKey(id)) return shots[id];
    if (_t == null || shotsUnsupported || (!force && _shotMissing.contains(id))) return null;
    try {
      final r = await request('screen_shot', {'id': id, 'w': 320}, const Duration(seconds: 15));
      final b = r['b64'];
      if (b is! String) throw Exception('no image');
      final img = base64Decode(b);
      shots[id] = img;
      notifyListeners();
      return img;
    } catch (e) {
      if ('$e'.contains('unknown_op')) {
        shotsUnsupported = true;
      } else {
        _shotMissing.add(id);
      }
      notifyListeners();
      return null;
    }
  }

  /// Зсув корекції датчика, який станція ще не врахувала в історії. Станція 6.84+ сама додає
  /// корекцію `cal_<key>` до точок history і пише `cal` у відповідь; старіша віддає сирі значення з БД,
  /// тоді як «зараз» (state) уже скориговане, і графік розходиться з числом.
  static double historyOffset(Map<String, dynamic> resp, String key, Map<String, String> settings,
      {double? current, DateTime? now}) {
    if (resp.containsKey('cal')) return 0;
    final set = double.tryParse(settings['cal_$key'] ?? '');
    if (set != null) return set;
    // станція ≤ 6.83 не дає ні cal, ні cal_<key>: оцінюємо зсув як різницю «зараз» (з корекцією) і
    // останньої точки історії (сирої) — лише для повільних величин і лише коли різниця явно більша за шум
    const noise = {'temperature': 0.6, 'humidity': 3.0, 'pressure': 1.0};
    final pts = (resp['pts'] as List?) ?? const [];
    if (current == null || !noise.containsKey(key) || pts.isEmpty) return 0;
    final last = pts.last as List;
    final age = (now ?? DateTime.now()).millisecondsSinceEpoch / 1000 - (last[0] as num);
    if (age > 2 * 3600) return 0;
    final d = current - (last[1] as num);
    return d.abs() > noise[key]! ? double.parse(d.toStringAsFixed(1)) : 0;
  }

  /// Історія показника з корекцією датчиків: [[ts, v], …].
  Future<List<List<double>>> history(String key, {num hours = 24, int points = 120}) async {
    // AQI станція не зберігає (рахує з пилу на льоту) і на нього відповідає «bad key» — рахуємо так само з PM
    if (key == 'aqi') {
      final pm25 = await history('pm2_5', hours: hours, points: points);
      var pm10 = <List<double>>[];
      try {
        pm10 = await history('pm10', hours: hours, points: points);
      } catch (_) {}
      return aqiSeries(pm25, pm10, hours * 3600 / points);
    }
    final r = await request('history', {'key': key, 'hours': hours, 'points': points});
    final off = historyOffset(r, key, settings, current: ((state?['sensors'] as Map?)?[key] as num?)?.toDouble());
    return [
      for (final e in (r['pts'] as List?) ?? [])
        [((e as List)[0] as num).toDouble(), (e[1] as num).toDouble() + off],
    ];
  }

  int get pressureSpan => int.tryParse(settings['gauge_p_span'] ?? '') ?? 24;

  Future<void> loadPressureBand() async {
    try {
      final v = (await history('pressure', hours: pressureSpan, points: 60)).map((e) => e[1]).toList();
      pressureBand = v.length > 1 ? (v.reduce(min), v.reduce(max)) : null;
      notifyListeners();
    } catch (_) {}
  }

  /// Подвійна шкала (як на станції): [(мін, макс, год)] — довгий період (доба,
  /// для тиску `gauge_p_span`) і коротший (1 год; 3 год, якщо довгий = 1 год).
  /// Поточне значення завжди всередині діапазонів.
  List<(double, double, int)> scanRanges(String k) {
    final cur = ((state?['sensors'] as Map?)?[k] as num?)?.toDouble();
    (double, double) withCur((double, double) r) => cur == null ? r : (min(r.$1, cur), max(r.$2, cur));
    final long = k == 'pressure' ? pressureBand : dayRange(k);
    final longH = k == 'pressure' ? pressureSpan : 24;
    final shortH = longH == 1 ? 3 : 1;
    final out = <(double, double, int)>[];
    if (long != null) {
      final r = withCur(long);
      out.add((r.$1, r.$2, longH));
    }
    final sp = sparks[k];
    if (sp != null && sp.isNotEmpty) {
      final t = sp.sublist(max(0, sp.length - shortH * 6));
      final r = withCur((t.reduce(min), t.reduce(max)));
      out.add((r.$1, r.$2, shortH));
    }
    return out;
  }

  Future<void> loadSparks() async {
    if (_sparkBusy || _t == null) return;
    _sparkBusy = true;
    _sparkAt = DateTime.now();
    try {
      final keys = ((state?['sensors'] as Map?) ?? {}).keys.map((e) => '$e').toList();
      if (keys.contains('pressure')) await loadPressureBand();
      for (final k in keys) {
        if (_t == null) break;
        try {
          sparks[k] = (await history(k, hours: 6, points: 36)).map((e) => e[1]).toList();
          notifyListeners();
          day[k] = await history(k, hours: 24, points: 24);
          notifyListeners();
        } catch (_) {/* ключ без історії — пропускаємо */}
      }
    } finally {
      _sparkBusy = false;
    }
  }

  /// keepData — не стирати показані дані (перепідключення з архівного режиму).
  Future<void> disconnect({bool keepData = false}) async {
    _ping?.cancel();
    await _msgSub?.cancel();
    await _aliveSub?.cancel();
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(Exception('Відключено'));
    }
    _pending.clear();
    final t = _t;
    _t = null;
    if (!keepData) {
      state = null;
      stateRx = null;
      sparks = {};
      pressureBand = null;
      day = {};
      offline = false;
    }
    schema = null;
    shots.clear();
    _shotMissing.clear();
    shotsUnsupported = false;
    screensAll = [];
    _sparkAt = null;
    if (t != null) await t.close();
    notifyListeners();
  }

  void _onMsg(Map<String, dynamic> m) {
    if (m['ev'] == 'state' && m['data'] is Map) {
      state = (m['data'] as Map).cast<String, dynamic>();
      stateRx = DateTime.now();
      lost = false;
      Alerts.check((state!['sensors'] as Map?)?.cast<String, dynamic>());
      if (_sparkAt != null && DateTime.now().difference(_sparkAt!).inMinutes >= 5) loadSparks();
      saveCache();
      notifyListeners();
      return;
    }
    if (m['ev'] == 'peer') {
      peerOffline = m['status'] == 'offline';
      notifyListeners();
      return;
    }
    final id = m['id'];
    if (id is int && _pending.containsKey(id)) {
      final c = _pending.remove(id)!;
      if (m['ok'] == true) {
        c.complete(((m['data'] as Map?) ?? {}).cast<String, dynamic>());
      } else {
        c.completeError(StationError('${m['err']}'));
      }
    }
  }

  Future<Map<String, dynamic>> request(String op, [Map<String, dynamic>? args, Duration timeout = const Duration(seconds: 10)]) {
    final t = _t;
    if (t == null) return Future.error(Exception('Немає з\'єднання'));
    final id = _nextId++;
    final c = Completer<Map<String, dynamic>>();
    _pending[id] = c;
    final msg = <String, dynamic>{'id': id, 'op': op, 'args': ?args, 'pin': ?pin};
    t.send(msg).catchError((e) {
      if (!c.isCompleted) c.completeError(e);
      _pending.remove(id);
    });
    return c.future.timeout(timeout, onTimeout: () {
      _pending.remove(id);
      throw TimeoutException('Станція не відповідає');
    });
  }

  /// Команда, що змінює стан: показує помилку і оновлює стан.
  Future<bool> command(String op, [Map<String, dynamic>? args]) async {
    try {
      final r = await request(op, args);
      if (op == 'brightness' && state != null) {
        state!['brightness'] = r['v'];
        settings['bright_mode'] = 'const';
      }
      if (op == 'display' && state != null) state!['display_on'] = r['on'];
      if (op == 'screen' && state != null) state!['screen'] = r['current'];
      error = null;
      notifyListeners();
      return true;
    } catch (e) {
      error = _human(e);
      notifyListeners();
      return false;
    }
  }

  Future<bool> saveSettings(Map<String, String> values) async {
    try {
      final r = await request('settings_set', {'values': values});
      final applied = ((r['applied'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v'));
      settings.addAll(applied);
      if (applied.containsKey('gauge_p_span')) loadPressureBand();
      final rej = (r['rejected'] as Map?) ?? {};
      error = rej.isEmpty ? null : 'Не прийнято: ${rej.entries.map((e) => '${e.key} (${e.value})').join(', ')}';
      notifyListeners();
      return rej.isEmpty;
    } catch (e) {
      error = _human(e);
      notifyListeners();
      return false;
    }
  }

  void clearError() {
    error = null;
    notifyListeners();
  }

  static String _human(Object e) {
    final s = e.toString();
    if (s.contains('bad_pin')) return 'Невірний PIN станції';
    return s.replaceFirst('Exception: ', '');
  }
}

class StationError implements Exception {
  StationError(this.code);
  final String code;
  @override
  String toString() => code;
}
