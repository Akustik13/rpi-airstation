import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../station.dart';

/// Чи версія станції [a] новіша за [b] («7.08» > «7.07»): числа по черзі, як updater._vt на станції.
bool versionNewer(String a, String b) {
  List<int> p(String v) => [for (final m in RegExp(r'\d+').allMatches(v)) int.parse(m[0]!)];
  final x = p(a), y = p(b);
  for (var i = 0; i < max(x.length, y.length); i++) {
    final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
    if (d != 0) return d > 0;
  }
  return false;
}

/// Етапи оновлення так, як їх пише станція (updater.py; «Готую оновлення…» — станція 7.08+).
const otaPhases = [
  'Готую оновлення…',
  'Завантаження…',
  'Розпакування…',
  'Перевірка коду…',
  'Резервна копія…',
  'Застосування…',
  'Встановлення бібліотек…',
  'Не встановлено:',
];

/// Скільки кроків показує смужка: етапи станції, перезапуск, повернення.
const otaSteps = 8;

// що станція пише після перевірки (i18n upd_*): за цим стара станція (до 7.08) відрізняє перевірку від оновлення
const _checking = {'Перевірка…', 'Checking…'};
const _checked = [
  'Актуальна версія',
  'Up to date',
  'Доступно оновлення',
  'Update available',
  'Немає інтернету',
  'No internet',
  'Репо ще без VERSION',
];

/// Відповідь станції на action ota_check / ota_apply ({done, result}).
class OtaInfo {
  const OtaInfo({
    this.status = '',
    this.local,
    this.remote,
    this.avail = false,
    this.busy,
    this.job = '',
    this.started,
    this.applyOk,
    this.applyMsg,
  });

  factory OtaInfo.from(Map<String, dynamic> data) {
    final r = data['result'] is Map ? (data['result'] as Map).cast<String, dynamic>() : data;
    final ap = r['apply'];
    String? s(Object? v) => v == null || '$v'.isEmpty ? null : '$v';
    return OtaInfo(
      status: '${r['status'] ?? ''}',
      local: s(r['local']),
      remote: s(r['remote']),
      avail: r['avail'] == true,
      busy: r['busy'] is bool ? r['busy'] as bool : null,
      job: '${r['job'] ?? ''}',
      started: r['started'] is bool ? r['started'] as bool : null,
      applyOk: ap is Map ? ap['ok'] == true : null,
      applyMsg: ap is Map ? '${ap['msg'] ?? ''}' : null,
    );
  }

  final String status;
  final String? local, remote;
  final bool avail;

  /// Станція 7.08+ каже, чи зайнята і чим (job: check | apply); у старішої — null.
  final bool? busy;
  final String job;

  /// ota_apply на 7.08+: чи почалось оновлення саме від цього натискання.
  final bool? started;

  /// Чим скінчилось останнє оновлення (7.08+); null — ще не скінчилось або стара станція.
  final bool? applyOk;
  final String? applyMsg;

  bool get modern => busy != null;

  /// Станція саме перевіряє, чи є нова версія.
  bool get checking => modern ? busy == true && job == 'check' : _checking.contains(status);

  /// Відповідь після перевірки (стара станція): «Актуальна версія», «Доступно оновлення: …», «Немає інтернету».
  bool get checkResult => _checked.any(status.startsWith);

  /// Номер етапу оновлення (0..7); -1 — не оновлюється.
  int get phase => otaPhases.indexWhere(status.startsWith);

  /// Оновлення йде (завантаження, перевірка коду, застосування…).
  bool get applying => modern ? job == 'apply' && busy == true && applyOk == null : phase >= 0;

  /// Нова версія на місці, станція перезапускається.
  bool get applied => modern ? applyOk == true : status.startsWith('Оновлено');

  bool get hasUpdate => avail || (remote != null && local != null && versionNewer(remote!, local!));
}

enum OtaStage { idle, checking, ready, updating, done, failed }

/// Що показати: етап, текст, остання відповідь станції, крок (0..[otaSteps]) і нова версія.
class OtaState {
  const OtaState(this.stage, {this.text = '', this.info, this.step = 0, this.version});
  final OtaStage stage;
  final String text;
  final OtaInfo? info;
  final int step;
  final String? version;
}

/// Оновлення станції з телефона: перевірити, оновити і дочекатися, поки станція повернеться з новою версією.
///
/// Станція до 7.08 відповідає на перевірку результатом попередньої (нова йде у фоні), а «Оновити», натиснуте,
/// поки перевірка ще йде, мовчки губить; тут обидва випадки враховано: питаємо ще раз, перед оновленням
/// даємо перевірці скінчитись, а якщо станція оновлення не почала — пробуємо ще раз.
class StationOta {
  StationOta(this._req, {String? Function()? version, Future<void> Function(Duration)? sleep, DateTime Function()? now})
    : _version = version ?? (() => null),
      _sleep = sleep ?? ((d) => Future<void>.delayed(d)),
      _now = now ?? DateTime.now;

  /// Один на станцію: сторінку можна закрити й відкрити — оновлення стежиться далі.
  factory StationOta.of(Station st) {
    final c = _cur;
    if (c != null && identical(c._st, st)) return c;
    return _cur = StationOta(
      (n) => st.request('action', {'name': n}, const Duration(seconds: 12)),
      version: () => st.state?['ver']?.toString(),
    ).._st = st;
  }
  static StationOta? _cur;
  Station? _st;

  final Future<Map<String, dynamic>> Function(String name) _req;
  final String? Function() _version;
  final Future<void> Function(Duration) _sleep;
  final DateTime Function() _now;

  final state = ValueNotifier(const OtaState(OtaStage.idle));
  DateTime? _asked; // остання перевірка: на старій станції кожна могла запустити нову

  bool get updating => state.value.stage == OtaStage.updating;

  void _set(OtaStage s, String text, {OtaInfo? info, int step = 0, String? version}) =>
      state.value = OtaState(s, text: text, info: info ?? state.value.info, step: step, version: version);

  Future<OtaInfo> _ask(String name) async {
    if (name == 'ota_check') _asked = _now();
    return OtaInfo.from(await _req(name));
  }

  static String human(Object e) {
    final s = '$e'.replaceFirst(RegExp(r'^(Timeout)?Exception[^:]*: '), '');
    return switch (s) {
      'unknown_action' => 'станція не вміє оновлюватись з додатка — оновіть її з екрана',
      'action_unavailable' => 'станція зараз не може оновлюватись',
      'bad_pin' => 'невірний PIN станції',
      _ => s,
    };
  }

  static String _checkText(OtaInfo i) {
    if (i.remote == null) {
      return 'Станція не змогла перевірити: ${i.status.isEmpty ? 'GitHub не відповів' : i.status}';
    }
    return i.hasUpdate ? 'Є оновлення: ${i.remote}' : 'Найновіша версія';
  }

  /// Перевірити, чи є нова версія. Станція вже оновлюється (з її екрана чи веб-панелі) — стежимо за цим.
  Future<OtaInfo?> check() async {
    if (updating) return state.value.info;
    _set(OtaStage.checking, 'Перевіряю…');
    try {
      var i = await _ask('ota_check');
      // стара станція першою відповіддю дає минулу перевірку (нова йде у фоні) — питаємо ще; далі кожна
      // відповідь каже «Перевірка…» (запит сам запускає нову), але версії в ній — з уже скінченої
      bool settled(OtaInfo i, int n) =>
          i.applying || i.applied || (i.modern ? !i.checking : n > 0 && (i.remote != null || i.checkResult));
      for (var n = 0; n < 6 && !settled(i, n); n++) {
        await _sleep(i.modern ? const Duration(seconds: 1) : const Duration(milliseconds: 2500));
        i = await _ask('ota_check');
      }
      if (i.applying || i.applied) {
        unawaited(_follow(i.local ?? _version(), modern: i.modern, seen: i));
        return i;
      }
      final wait = i.modern ? i.checking : i.remote == null && !i.checkResult;
      _set(OtaStage.ready, wait ? 'Станція ще перевіряє — спробуйте за хвилину' : _checkText(i), info: i);
      return i;
    } catch (e) {
      _set(OtaStage.ready, 'Не вдалося перевірити: ${human(e)}', info: null);
      return null;
    }
  }

  /// Оновити станцію і стежити, поки вона не повернеться з новою версією.
  Future<void> apply() async {
    if (updating) return;
    final info = state.value.info;
    final v0 = info?.local ?? _version();
    final modern = info?.modern ?? false;
    _set(OtaStage.updating, 'Готую оновлення…');
    try {
      // стара станція губить «Оновити», поки йде перевірка: даємо їй скінчитись
      final a = _asked;
      if (!modern && a != null) {
        final left = const Duration(seconds: 3) - _now().difference(a);
        if (left > Duration.zero) await _sleep(left);
      }
      final r = await _ask('ota_apply');
      if (r.modern && r.started == false && r.job != 'apply') {
        return _fail('Станція не почала оновлення: ${r.status.isEmpty ? 'вона зайнята' : r.status}');
      }
      await _follow(v0, modern: r.modern || modern);
    } catch (e) {
      _fail('Станція не прийняла команду: ${human(e)}');
    }
  }

  void _fail(String text) => _set(OtaStage.failed, text);

  Future<void> _follow(String? v0, {required bool modern, OtaInfo? seen}) async {
    _set(OtaStage.updating, seen?.status ?? 'Готую оновлення…', info: seen, step: max(0, seen?.phase ?? 0));
    if (seen != null && seen.applied) return _reboot(v0);
    var saw = seen != null && seen.applying, resent = seen != null, fails = 0, idle = 0;
    final t0 = _now();
    while (_now().difference(t0) < const Duration(minutes: 5)) {
      await _sleep(const Duration(milliseconds: 1500));
      final OtaInfo i;
      try {
        i = await _ask('ota_check');
        fails = 0;
      } catch (e) {
        // після етапів оновлення станція замовкла — це перезапуск; до них — просто не відповідає
        if (saw && ++fails >= 2) return _reboot(v0);
        if (!saw && ++fails >= 4) return _fail('Станція не відповідає: ${human(e)}');
        continue;
      }
      final moved = saw && i.local != null && v0 != null && i.local != v0; // нові файли вже на місці
      if (i.applied || moved) return _reboot(v0);
      if (i.applying) {
        saw = true;
        idle = 0;
        _set(OtaStage.updating, i.status, info: i, step: max(0, i.phase));
        continue;
      }
      if (modern && i.modern && i.applyOk == false) {
        return _fail(i.applyMsg?.isNotEmpty == true ? i.applyMsg! : 'Оновлення не вдалося');
      }
      if (!saw) {
        // стара станція саме перевіряла — «Оновити» загубилось: ще раз, коли перевірка скінчиться
        if (!resent && (i.checking || i.checkResult || i.status.isEmpty)) {
          resent = true;
          _set(OtaStage.updating, 'Станція саме перевіряла оновлення — пробую ще раз…', info: i);
          await _sleep(const Duration(seconds: 7));
          await _ask('ota_apply');
          continue;
        }
        if (i.checking || i.checkResult || i.status.isEmpty) {
          return _fail('Станція не почала оновлення. Спробуйте ще раз за хвилину.');
        }
        return _fail(i.status);
      }
      // етапи були, а тепер ні етапу, ні «Оновлено»: текст помилки — показуємо; «Перевірка…» (стара станція
      // запускає її на кожен запит) — після успіху за мить стане нова версія або станція зникне, тож чекаємо
      // трохи; так і лишилась стара — оновлення не вдалося
      if (!i.checking && !i.checkResult && i.status.isNotEmpty) return _fail(i.status);
      if (++idle >= 3) {
        return _fail('Оновлення не вдалося, станція лишилась на ${i.local ?? v0 ?? 'старій версії'}.');
      }
    }
    _fail('Станція оновлюється вже понад 5 хв — подивіться на її екран.');
  }

  /// Нова версія на місці: станція перезавантажується. Готово, коли вона знову відповідає з новою версією.
  Future<void> _reboot(String? v0) async {
    _set(OtaStage.updating, 'Станція перезавантажується… зазвичай 1–2 хв', step: otaSteps - 1);
    var down = false;
    final t0 = _now();
    String? v;
    while (_now().difference(t0) < const Duration(minutes: 5)) {
      await _sleep(const Duration(seconds: 3));
      final OtaInfo i;
      try {
        i = await _ask('ota_check');
      } catch (_) {
        down = true;
        continue;
      }
      v = i.local ?? _version();
      // повернулась: зникала, або вже відповідає як новий запуск (7.08+: не «оновлюється»)
      final back = down || (i.modern && i.job != 'apply') || _now().difference(t0) > const Duration(seconds: 150);
      if (v != null && v != v0 && back) return _done(v, i);
    }
    _fail(
      down
          ? 'Станція не повернулась після перезапуску за 5 хв — подивіться на неї.'
          : 'Станція не перезапустилась з новою версією (${v ?? v0 ?? '?'}) — подивіться на її екран.',
    );
  }

  void _done(String v, OtaInfo? i) =>
      _set(OtaStage.done, 'Готово: станція оновлена до $v', info: i, step: otaSteps, version: v);
}
