import 'dart:async';

import 'package:airstation_app/services/station_ota.dart';
import 'package:flutter_test/flutter_test.dart';

/// Станція, як її робить main.py: перевірка й оновлення йдуть у фоні, час — свій (с).
/// [modern] = 7.08+: відповідь з busy/job/apply, перевірка коротко чекається, «Оновити» не губиться.
class FakeStation {
  FakeStation({
    required this.modern,
    this.disk = '7.07',
    this.latest = '7.08',
    this.checkDur = 1,
    this.failAt,
    this.rebootDur = 40,
    this.noReturn = false,
  }) : local = disk;

  bool modern;
  String disk, latest, local;
  double checkDur;
  final double rebootDur;
  final String? failAt;
  final bool noReturn;

  double t = 0;
  bool busy = false, avail = false, down = false;
  String job = '', status = '';
  String? remote;
  double checkedAt = -1000;
  Map<String, dynamic>? apply;
  int checks = 0, checkAsks = 0, applies = 0, applyAsks = 0;
  final _ev = <(double, void Function())>[];

  void _at(double at, void Function() f) => _ev
    ..add((at, f))
    ..sort((a, b) => a.$1.compareTo(b.$1));

  void advance(double to) {
    while (_ev.isNotEmpty && _ev.first.$1 <= to) {
      final e = _ev.removeAt(0);
      t = e.$1;
      e.$2();
    }
    t = to;
  }

  void _check() {
    checks++;
    busy = true;
    job = 'check';
    status = 'Перевірка…';
    _at(t + checkDur, () {
      local = disk;
      remote = latest;
      avail = versionNewer(latest, disk);
      status = avail ? 'Доступно оновлення: $latest' : 'Актуальна версія';
      checkedAt = t;
      if (job == 'check') {
        busy = false;
        job = '';
      }
    });
  }

  void _apply(double from) {
    applies++;
    var at = from;
    for (final p in otaPhases.sublist(1, 7)) {
      _at(at, () => status = p);
      if (p == failAt) {
        _at(at + 1, () {
          status = 'Помилка коду в оновленні';
          apply = {'ok': false, 'msg': status};
          busy = false;
          job = '';
        });
        return;
      }
      if (p == 'Застосування…') _at(at + 0.5, () => disk = latest);
      at += 2;
    }
    _at(at, () {
      status = 'Оновлено ✓ Перезавантаження…';
      apply = {'ok': true, 'msg': 'Оновлено. Перезапуск…'};
      if (!modern) {
        busy = false; // стара станція: busy знято ще до перезапуску
        job = '';
      }
    });
    _at(at + 1.5, () => down = true);
    if (noReturn) return;
    _at(at + 1.5 + rebootDur, () {
      down = false; // новий запуск: уже нова версія коду
      modern = versionNewer(disk, '7.07');
      busy = false;
      job = '';
      status = '';
      local = disk;
      remote = null;
      avail = false;
      apply = null;
      checkedAt = -1000;
    });
  }

  Map<String, dynamic> get _info => modern
      ? {
          'status': status,
          'local': local,
          'remote': remote,
          'avail': avail,
          'busy': busy,
          'job': job,
          'checked_at': checkedAt,
          'apply': apply,
        }
      : {'status': status, 'local': local, 'remote': remote, 'avail': avail};

  Future<Map<String, dynamic>> request(String name) async {
    advance(t + 0.1);
    if (down) {
      advance(t + 12);
      throw TimeoutException('Станція не відповідає');
    }
    if (name == 'ota_check') {
      checkAsks++;
      if (!modern) {
        if (!busy) _check(); // фонова перевірка; відповідь — що є зараз
        return {'done': name, 'result': _info};
      }
      if (!busy && t - checkedAt > 20) _check();
      // 7.08: коротко чекає на перевірку
      final until = t + 2.5;
      while (job == 'check' && _ev.isNotEmpty && _ev.first.$1 <= until) {
        advance(_ev.first.$1);
      }
      if (job == 'check') advance(until);
      return {'done': name, 'result': _info};
    }
    if (name == 'ota_apply') {
      applyAsks++;
      if (!modern) {
        if (!busy) {
          busy = true;
          job = 'apply';
          apply = null;
          _apply(t);
        }
        return {
          'done': name,
          'result': {'status': 'updating'},
        };
      }
      if (job == 'apply') return {'done': name, 'result': _info..['started'] = false};
      // 7.08: перевірка, що саме йде, спершу скінчиться
      final checkEnd = job == 'check' ? _ev.first.$1 : t;
      busy = true;
      job = 'apply';
      apply = null;
      status = 'Готую оновлення…';
      _apply(checkEnd + 0.05);
      return {'done': name, 'result': _info..['started'] = true};
    }
    throw Exception('unknown_action');
  }
}

(StationOta, List<String>) _ota(FakeStation s) {
  final ota = StationOta(
    s.request,
    version: () => s.disk,
    sleep: (d) async => s.advance(s.t + d.inMicroseconds / 1e6),
    now: () => DateTime(2026, 12, 19).add(Duration(microseconds: (s.t * 1e6).round())),
  );
  final texts = <String>[];
  ota.state.addListener(() => texts.add(ota.state.value.text));
  return (ota, texts);
}

void main() {
  test('версії станції: числа по черзі', () {
    expect(versionNewer('7.08', '7.07'), isTrue);
    expect(versionNewer('7.10', '7.9'), isTrue);
    expect(versionNewer('7.07', '7.07'), isFalse);
    expect(versionNewer('6.99', '7.0'), isFalse);
  });

  test('відповідь станції — у result (так було завжди; додаток читав верхній рівень)', () {
    final i = OtaInfo.from({
      'done': 'ota_check',
      'result': {'status': 'Доступно оновлення: 7.08', 'local': '7.07', 'remote': '7.08', 'avail': true},
    });
    expect([i.local, i.remote, i.hasUpdate, i.modern, i.checkResult], ['7.07', '7.08', true, false, true]);
    expect(OtaInfo.from({'status': 'Завантаження…'}).phase, 1);
    expect(OtaInfo.from({'status': 'Не встановлено: dbus'}).applying, isTrue);
  });

  test('стара станція (7.07): перша відповідь — минула перевірка, тож питаємо ще; оновлення до кінця', () async {
    final s = FakeStation(modern: false);
    final (ota, texts) = _ota(s);
    final i = await ota.check();
    expect(i!.hasUpdate, isTrue);
    expect(ota.state.value.text, 'Є оновлення: 7.08');
    expect(ota.state.value.stage, OtaStage.ready);

    await ota.apply();
    expect(ota.state.value.stage, OtaStage.done);
    expect(ota.state.value.text, 'Готово: станція оновлена до 7.08');
    expect(s.applies, 1);
    expect(texts, containsAll(['Завантаження…', 'Застосування…', 'Станція перезавантажується… зазвичай 1–2 хв']));
  });

  test('стара станція загубила «Оновити», бо саме перевіряла — додаток пробує ще раз', () async {
    final s = FakeStation(modern: false, checkDur: 5);
    final (ota, texts) = _ota(s);
    await ota.check();
    expect(ota.state.value.info!.hasUpdate, isTrue);
    await ota.apply();
    expect(s.applyAsks, 2);
    expect(s.applies, 1);
    expect(texts, contains('Станція саме перевіряла оновлення — пробую ще раз…'));
    expect(ota.state.value.stage, OtaStage.done);
  });

  test('оновлення не вдалося — видно, що станція лишилась на старій версії', () async {
    final s = FakeStation(modern: false, failAt: 'Перевірка коду…');
    final (ota, _) = _ota(s);
    await ota.check();
    await ota.apply();
    expect(ota.state.value.stage, OtaStage.failed);
    expect(ota.state.value.text, contains('7.07'));
  });

  test('станція 7.08+: свіжа відповідь з першого разу, «Оновити» під час перевірки не губиться', () async {
    final s = FakeStation(modern: true, disk: '7.08', latest: '7.09');
    final (ota, texts) = _ota(s);
    await ota.check();
    expect([s.checkAsks, ota.state.value.text], [1, 'Є оновлення: 7.09']);
    // хтось інший (веб-панель) саме запустив довгу перевірку
    s
      ..checkDur = 4
      ..checkedAt = -1000;
    await s.request('ota_check');
    expect(s.job, 'check');
    await ota.apply();
    expect([s.applyAsks, s.applies], [1, 1]);
    expect(texts, isNot(contains('Станція саме перевіряла оновлення — пробую ще раз…')));
    expect(ota.state.value.text, 'Готово: станція оновлена до 7.09');
  });

  test('станція 7.08+: помилку оновлення показуємо як є', () async {
    final s = FakeStation(modern: true, disk: '7.08', latest: '7.09', failAt: 'Перевірка коду…');
    final (ota, _) = _ota(s);
    await ota.check();
    await ota.apply();
    expect([ota.state.value.stage, ota.state.value.text], [OtaStage.failed, 'Помилка коду в оновленні']);
  });

  test('станція вже оновлюється (з її екрана) — сторінка показує хід і кінець', () async {
    final s = FakeStation(modern: false);
    final (ota, _) = _ota(s);
    await s.request('ota_check');
    s.advance(s.t + 2);
    await s.request('ota_apply');
    s.advance(s.t + 1);
    await ota.check();
    expect(ota.state.value.stage, OtaStage.updating);
    while (ota.state.value.stage == OtaStage.updating) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(ota.state.value.text, 'Готово: станція оновлена до 7.08');
  });

  test('станція не повернулась після перезапуску — кажемо, куди глянути', () async {
    final s = FakeStation(modern: false, noReturn: true);
    final (ota, texts) = _ota(s);
    await ota.check();
    await ota.apply();
    expect(texts, contains('Станція перезавантажується… зазвичай 1–2 хв'));
    expect(
      [ota.state.value.stage, ota.state.value.text],
      [OtaStage.failed, 'Станція не повернулась після перезапуску за 5 хв — подивіться на неї.'],
    );
  });

  test('немає зв\'язку — зрозуміла помилка перевірки', () async {
    final ota = StationOta((_) async => throw TimeoutException('Станція не відповідає'));
    expect(await ota.check(), isNull);
    expect(ota.state.value.text, 'Не вдалося перевірити: Станція не відповідає');
    final old = StationOta((_) async => throw Exception('unknown_action'));
    await old.check();
    expect(old.state.value.text, contains('оновіть її з екрана'));
  });
}
