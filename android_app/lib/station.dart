import 'dart:async';
import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'services/alerts.dart';
import 'transport/transport.dart';

/// Підключена станція: запити з id, підписка на стан, кеш налаштувань.
class Station extends ChangeNotifier {
  Transport? _t;
  StreamSubscription? _msgSub, _aliveSub;
  Timer? _ping;
  int _nextId = 1;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};

  Map<String, dynamic>? state; // останній знімок (docs/PROTOCOL.md §3)
  Map<String, String> settings = {};
  List<String> screens = [];
  bool authRequired = false;
  String? pin;
  String? error;
  bool connecting = false;
  bool lost = false;

  /// Міні-графіки для плиток огляду: ключ -> значення за останні 6 год.
  Map<String, List<double>> sparks = {};

  /// Діапазон тиску (мін, макс) за період `gauge_p_span` год — внутрішня дуга барометра.
  (double, double)? pressureBand;

  /// CO₂ по годинах за добу: [[ts, середнє], ...] — для гістограми на головній.
  List<List<double>> co2Day = [];

  /// Мін–макс за добу (для подвійної шкали стилю scan).
  Map<String, (double, double)> dayRange = {};
  DateTime? _sparkAt;
  bool _sparkBusy = false;

  /// Стан модулів станції (BLE / хмара), якщо станція його повідомляє.
  Map<String, String> get moduleStatus =>
      ((state?['status'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v'));

  bool get connected => _t != null && !connecting;
  String get label => _t?.label ?? '';

  Future<void> connect(Transport t, {String? pin}) async {
    await disconnect();
    connecting = true;
    error = null;
    lost = false;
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
      loadSparks();
      _ping = Timer.periodic(const Duration(seconds: 30), (_) {
        request('subscribe', {'interval': 3}).catchError((_) => <String, dynamic>{});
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
    final s = await request('settings_get');
    settings = s.map((k, v) => MapEntry(k, '$v'));
    final sc = await request('screens');
    screens = ((sc['list'] as List?) ?? []).map((e) => '$e').toList();
    notifyListeners();
  }

  int get pressureSpan => int.tryParse(settings['gauge_p_span'] ?? '') ?? 24;

  Future<void> loadPressureBand() async {
    try {
      final r = await request('history', {'key': 'pressure', 'hours': pressureSpan, 'points': 60});
      final v = ((r['pts'] as List?) ?? []).map((e) => ((e as List)[1] as num).toDouble()).toList();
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
    final long = k == 'pressure' ? pressureBand : dayRange[k];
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
      if (keys.contains('co2')) {
        try {
          final r = await request('history', {'key': 'co2', 'hours': 24, 'points': 24});
          co2Day = ((r['pts'] as List?) ?? [])
              .map((e) => (e as List).map((x) => (x as num).toDouble()).toList())
              .toList();
          notifyListeners();
        } catch (_) {}
      }
      for (final k in keys) {
        if (_t == null) break;
        try {
          final r = await request('history', {'key': k, 'hours': 6, 'points': 36});
          sparks[k] = ((r['pts'] as List?) ?? []).map((e) => ((e as List)[1] as num).toDouble()).toList();
          notifyListeners();
          if (k != 'pressure') {
            final d = await request('history', {'key': k, 'hours': 24, 'points': 48});
            final v = ((d['pts'] as List?) ?? []).map((e) => ((e as List)[1] as num).toDouble()).toList();
            if (v.length > 1) dayRange[k] = (v.reduce(min), v.reduce(max));
            notifyListeners();
          }
        } catch (_) {/* ключ без історії — пропускаємо */}
      }
    } finally {
      _sparkBusy = false;
    }
  }

  Future<void> disconnect() async {
    _ping?.cancel();
    await _msgSub?.cancel();
    await _aliveSub?.cancel();
    for (final c in _pending.values) {
      if (!c.isCompleted) c.completeError(Exception('Відключено'));
    }
    _pending.clear();
    final t = _t;
    _t = null;
    state = null;
    sparks = {};
    pressureBand = null;
    co2Day = [];
    dayRange = {};
    _sparkAt = null;
    if (t != null) await t.close();
    notifyListeners();
  }

  void _onMsg(Map<String, dynamic> m) {
    if (m['ev'] == 'state' && m['data'] is Map) {
      state = (m['data'] as Map).cast<String, dynamic>();
      lost = false;
      Alerts.check((state!['sensors'] as Map?)?.cast<String, dynamic>());
      if (_sparkAt != null && DateTime.now().difference(_sparkAt!).inMinutes >= 5) loadSparks();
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

  Future<Map<String, dynamic>> request(String op, [Map<String, dynamic>? args]) {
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
    return c.future.timeout(const Duration(seconds: 10), onTimeout: () {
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
