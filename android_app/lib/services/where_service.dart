import 'dart:async';
import 'dart:isolate';
import 'dart:math' show max, min;
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb, visibleForTesting;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'keep_alive.dart' show KeepService;
import 'rooms_widget.dart' show RoomsWidgetSync;
import 'where_log.dart';
import 'whereabouts.dart';
import 'with_me.dart';

/// Зв'язок фонової служби з відкритим додатком. Це два рушії Flutter в одному процесі: служба питає, чи
/// додаток ще живий і що він зараз чує (Bluetooth зі станцією, мітки поруч), — сама вона цього не бачить.
class MainLink {
  static const _name = 'airstation.where.main';
  static ReceivePort? _port;

  /// Додаток: відповідати службі своїм знімком і слухати її події («checked» — служба щойно записала точку).
  static void serve(Map<String, dynamic> Function() snapshot, {void Function(String evt)? onEvent}) {
    if (kIsWeb) return;
    _port?.close();
    final rp = _port = ReceivePort();
    IsolateNameServer.removePortNameMapping(_name);
    IsolateNameServer.registerPortWithName(rp.sendPort, _name);
    rp.listen((m) {
      try {
        if (m is SendPort) {
          m.send(snapshot());
        } else if (m is String) {
          onEvent?.call(m);
        }
      } catch (e) {
        debugPrint('[where] зв\'язок зі службою: $e');
      }
    });
  }

  /// Додаток більше не відповідає (тести; у житті порт зникає разом з рушієм вікна).
  @visibleForTesting
  static void close() {
    _port?.close();
    _port = null;
    IsolateNameServer.removePortNameMapping(_name);
  }

  /// Служба: спитати додаток. null — додатка немає (його закрили) або він не відповів за півтори секунди.
  static Future<Map<String, dynamic>?> ask({Duration wait = const Duration(milliseconds: 1500)}) async {
    if (kIsWeb) return null;
    final to = IsolateNameServer.lookupPortByName(_name);
    if (to == null) return null;
    final rp = ReceivePort();
    try {
      to.send(rp.sendPort);
      final r = await rp.first.timeout(wait);
      return r is Map ? r.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    } finally {
      rp.close();
    }
  }

  /// Служба: сказати додатку, що щось змінилось.
  static void tell(String evt) {
    if (kIsWeb) return;
    try {
      IsolateNameServer.lookupPortByName(_name)?.send(evt);
    } catch (_) {}
  }
}

/// Коли записувати наступну точку «за рухом»: телефон відійшов від попередньої записаної на [step] м.
/// Груба точка рух не доводить: у приміщенні місце «стрибає» на десятки й сотні метрів. Тому похибка має бути
/// не більша за крок (для дрібного кроку — за 100 м), а пройдене — помітно більше за саму похибку: з кроком
/// 50 м і похибкою 60 м точка з'явиться за 90 м, а не за 50.
@visibleForTesting
bool movedEnough((double, double)? from, Position p, int step) {
  if (from == null || step <= 0 || p.accuracy > max(step, 100)) return false;
  return distM(from, (p.latitude, p.longitude)) >= max(step.toDouble(), p.accuracy * 1.5);
}

/// Запис «Де я» в режимі «постійно у фоні» («Точно»). Працює всередині фонової служби зі сповіщенням — в
/// окремому рушії Flutter, який живе, поки живе служба, а не вікно додатка. Раніше перевірки запускав таймер
/// самого додатка: закрили додаток — трек обривався, хоч режим і лишався ввімкненим.
///
/// Служба сама тримає потік місць, раз на [WhereCfg.every] хв робить перевірку і додає точку щоразу, як
/// телефон зрушив на [WhereCfg.trackM] м. Поки телефон лежить на місці, місце питає рідше (GPS відпочиває);
/// зрушив — знову часто. Відкритий додаток лише підказує їй, що чує сам ([MainLink]).
class WhereService {
  /// Найсвіжіше місце з потоку служби (null — потік не йде). Його беруть і звичайні перевірки.
  static Position? last;

  static StreamSubscription<Position>? _move;
  static String _moveSig = '';
  static bool _plain = false, _busy = false, _again = false, _ble = false, _tuning = false;
  static (double, double)? _from;
  static int _alone = 0, _reloadAt = 0, _moveAt = 0, _swapAt = 0, _far = 0, _wroteAt = 0, _notedAt = 0;

  /// Попередня точка «за рухом» була не давніше ніж [rollS] с тому, і GPS показує швидкість від [rollSpeed]
  /// м/с — телефон їде чи йде: наступну точку пишемо одразу, без другого підтвердження.
  static const rollS = 20;
  static const rollSpeed = 1.0;

  /// У дорозі (точка «за рухом» була не давніше ніж [rideS] с тому) мітки слухаємо частіше — раз на
  /// [rideEveryS] с: тиск брелока дає висоту дороги, а його повітря — її колір на карті. GPS у дорозі й так
  /// працює без упину, тож батареї це майже не коштує; на місці лишається розклад із налаштувань.
  static const rideS = 90;
  static const rideEveryS = 60;

  /// За скільки секунд після попередньої перевірки настає наступна; [sinceMove] — скільки секунд тому була
  /// остання точка «за рухом».
  @visibleForTesting
  static int dueS(WhereCfg c, {required int sinceMove}) =>
      c.trackM > 0 && c.geo != 'off' && sinceMove <= rideS ? min(c.every * 60, rideEveryS) : c.every * 60;

  /// У русі точки йдуть що кілька секунд; сповіщення служби оновлюємо не частіше ніж раз на стільки секунд
  /// (решту дожене такт раз на 30 с).
  @visibleForTesting
  static int noteS = 10;

  /// Телефон стоїть на місці: де саме, відколи (с), і чи потік уже питає місце рідше.
  static (double, double)? _rest;
  static int _restAt = 0;
  static bool _slow = false;

  /// Скільки секунд без руху — «стоїть», і в якому радіусі (м) це ще «без руху».
  @visibleForTesting
  static int restAfterS = 180;
  static const restR = 40.0;
  static String _shown = '', _streamErr = '';
  static Timer? _recheck;

  static int get _nowSec => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Службу запущено: одразу подивитись, що робити.
  static Future<void> start({bool system = false}) async {
    await WhereLog.add('svc', system ? 'службу перезапустив Android' : 'службу запущено');
    await tick(reload: true);
  }

  /// Службу зупиняють.
  static Future<void> stop() async {
    _recheck?.cancel();
    await _stopMove();
    await Whereabouts.settle();
    await WhereLog.add('svc', 'службу зупинено');
  }

  /// Раз на 30 с (і одразу після зміни налаштувань): чи час перевіряти, чи йде потік місць, що в сповіщенні.
  static Future<void> tick({bool reload = false}) async {
    if (_busy) {
      _again = _again || reload;
      return;
    }
    _busy = true;
    try {
      final p = await SharedPreferences.getInstance();
      // налаштування й час останньої перевірки пише ще й додаток (свій рушій, свій кеш prefs): перечитати
      if (reload || _nowSec - _reloadAt >= 60) {
        try {
          await p.reload();
        } catch (_) {}
        _reloadAt = _nowSec;
        await WithMe.load();
      }
      final c = await WhereCfg.load();
      Whereabouts.useCfg(c);
      final fg = c.on && c.listen == 'fg';
      final main = await MainLink.ask();
      if (!fg) {
        await _stopMove();
        // служба лишилась лише заради Bluetooth зі станцією, а його тримає вікно додатка: закрили додаток —
        // тримати більше нічого (раніше Android зупиняв службу сам, разом з вікном)
        if (main != null) {
          _alone = 0;
        } else if (++_alone >= 3) {
          await WhereLog.add('svc', 'додаток закрито, запис «Точно» не ввімкнено: служба не потрібна');
          await KeepService.saveSig('');
          await FlutterForegroundTask.stopService();
        } else {
          _recheck?.cancel();
          _recheck = Timer(const Duration(seconds: 6), () => unawaited(tick()));
        }
        return;
      }
      _alone = 0;
      final loc = c.geo != 'off' && await KeepService.hasLocation(fresh: false);
      await _ensureMove(c, loc);
      if (_nowSec - (p.getInt(Whereabouts.lastKey) ?? 0) >= dueS(c, sinceMove: _nowSec - _wroteAt) - 10) {
        await _check('timer', main: main, loc: loc);
      } else if (!Whereabouts.checking) {
        await Whereabouts.settle(); // рух скінчився — дописати відкладене в чергу, лічильник і журнал
      }
      await _notify(c, ble: main?['ble'] == true);
    } catch (e) {
      debugPrint('[where] служба: $e');
    } finally {
      _busy = false;
      if (_again) {
        _again = false;
        unawaited(tick(reload: true));
      }
    }
  }

  static Future<void> _check(String why, {Map<String, dynamic>? main, Position? pos, required bool loc}) async {
    // для Android це «фон» (вікна може й не бути), тож місце — лише коли служба має на нього право ([loc]);
    // надсилання не чекаємо: мережа в дорозі буває висне, а наступна точка чекати не може
    final row = await Whereabouts.check(
      why: why,
      who: 'svc',
      background: true,
      service: loc,
      awaitSend: false,
      main: main,
      pos: pos,
    );
    if (row == null) return;
    if (row.lat != null) _from = (row.lat!, row.lon!);
    try {
      if (await Whereabouts.withMeWanted()) await RoomsWidgetSync.pushMe(); // «Зі мною» у віджетах
    } catch (_) {}
    MainLink.tell('checked');
  }

  // ── потік місць ────────────────────────────────────────────────────────────

  /// Як часто потік питає місце, с: у русі — щоб трек був щільний, на місці — рідше, щоб GPS відпочивав.
  @visibleForTesting
  static int streamEvery(String geo, {required bool slow}) => geo == 'fine' ? (slow ? 30 : 5) : (slow ? 120 : 30);

  /// Потік місць для треку: поки він іде, Android тримає місце свіжим, тож кожна перевірка має координати
  /// одразу, а точки «за рухом» з'являються між перевірками.
  static Future<void> _ensureMove(WhereCfg c, bool loc) async {
    if (_tuning) return;
    _tuning = true;
    try {
      final want = loc && c.trackM > 0;
      final every = streamEvery(c.geo, slow: _slow);
      // потік запущено, а місць немає надто довго (Android буває мовчить без помилки): спробувати інакше —
      // напряму через систему замість служби Google чи навпаки; не частіше ніж раз на чверть години
      final quiet = _nowSec - max(_moveAt, _fixAt);
      if (want && _move != null && quiet > max(180, every * 6) && _nowSec - _swapAt > 900) {
        _swapAt = _nowSec;
        _plain = !_plain;
        await WhereLog.add('svc', 'потік місць мовчить: пробую ${_plain ? 'напряму через Android' : 'через службу місця Google'}');
      }
      final sig = want ? '${c.geo}|${c.trackM}|$_plain|$_slow' : '';
      if (sig == _moveSig && (_move != null || !want)) return;
      // той самий потік з іншим темпом чи іншим джерелом — останнє місце ще годиться
      await _stopMove(keepLast: want && _move != null);
      _moveSig = sig;
      if (!want) return;
      _moveAt = _nowSec;
      final fine = c.geo == 'fine';
      try {
        _move = Geolocator.getPositionStream(
          locationSettings: AndroidSettings(
            accuracy: fine ? LocationAccuracy.high : LocationAccuracy.medium,
            // відстань рахуємо самі ([movedEnough]): так місце лишається свіжим і коли телефон стоїть
            distanceFilter: 0,
            intervalDuration: Duration(seconds: every),
            forceLocationManager: _plain,
          ),
        ).listen(
          (p) => unawaited(_moved(p, c)),
          onError: (Object e) => unawaited(_streamFailed(e)),
          cancelOnError: false,
        );
      } catch (e) {
        await _streamFailed(e);
      }
    } finally {
      _tuning = false;
    }
  }

  static Future<void> _stopMove({bool keepLast = false}) async {
    final m = _move;
    _move = null;
    _moveSig = '';
    // той самий потік з іншим темпом (зрушили — питаємо частіше): перше «далеко» вже пораховано, і наступне
    // місце його підтвердить — інакше початок дороги губить ще кілька секунд
    if (!keepLast) {
      _far = 0;
      _wroteAt = 0;
      last = null;
      _rest = null;
      _slow = false;
    }
    try {
      await m?.cancel();
    } catch (_) {}
  }

  static int _fixAt = 0;

  static Future<void> _moved(Position p, WhereCfg c) async {
    last = p;
    _fixAt = _nowSec;
    if (_streamErr.isNotEmpty) {
      _streamErr = '';
      await WhereLog.add('svc', 'потік місць знову йде');
    }
    final here = (p.latitude, p.longitude);
    // стоїмо кілька хвилин у тому самому місці — питати місце досить рідше; зрушили — знову часто
    if (_rest == null || distM(_rest!, here) > max(restR, p.accuracy * 2)) {
      _rest = here;
      _restAt = _nowSec;
      if (_slow) {
        _slow = false;
        unawaited(_ensureMove(c, true));
      }
    } else if (!_slow && _nowSec - _restAt >= restAfterS) {
      _slow = true;
      unawaited(_ensureMove(c, true));
    }
    _from ??= here;
    if (!movedEnough(_from, p, c.trackM)) {
      _far = 0;
      return;
    }
    // один «стрибок» ще не рух (у приміщенні місце часом відскакує на сотні метрів і вертається): точку пишемо,
    // коли й наступне місце так само далеко. А коли телефон уже їде (попередня точка «за рухом» щойно, і GPS
    // сам каже, що швидкість є), другого підтвердження не чекаємо — інакше на швидкості в трек потрапляло б
    // лише кожне друге місце. Місце за Wi-Fi й вежами швидкості не має, тож «стрибки» в приміщенні так не пройдуть.
    // Саме йде перевірка (слухає мітки ~12 с) — спрацює наступне після неї
    final rolling = _nowSec - _wroteAt <= rollS && p.speed >= rollSpeed;
    if (++_far < (rolling ? 1 : 2) || Whereabouts.checking) return;
    _far = 0;
    _from = here;
    _wroteAt = _nowSec;
    await _check('move', pos: p, loc: true);
    if (_nowSec - _notedAt >= noteS) {
      _notedAt = _nowSec;
      await _notify(Whereabouts.cfg);
    }
  }

  static Future<void> _streamFailed(Object e) async {
    final text = Whereabouts.short(e);
    debugPrint('[where] потік місць: $e');
    if (text != _streamErr) {
      _streamErr = text;
      await WhereLog.add('svc', 'потік місць зупинився: $text');
    }
    await _stopMove();
    // служба Google не може показати у фоні своє вікно «увімкніть точність місця» і відмовляє: далі питаємо
    // Android напряму (GPS); наступний такт запустить потік знову
    if (e is LocationServiceDisabledException && !_plain) _plain = true;
  }

  // ── сповіщення ─────────────────────────────────────────────────────────────

  /// Текст сповіщення служби: коли остання точка і скільки їх сьогодні — видно, що запис живий.
  @visibleForTesting
  static (String, String) notice(WhereCfg c, WhereStat s, {bool ble = false, DateTime? now}) {
    final n = now ?? DateTime.now();
    String hm(int ts) {
      final t = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }

    final today = s.day == WhereStat.dayOf(n) ? s : const WhereStat();
    final title = ble ? 'AirStation на зв\'язку · «Де я» записує' : 'AirStation: «Де я» записує';
    final pace = 'раз на ${c.every} хв${c.trackM > 0 && c.geo != 'off' ? ' і кожні ${c.trackM} м' : ''}';
    if (today.n == 0) return (title, 'Перевірка $pace. Перша точка ось-ось.');
    if (c.geo == 'off') return (title, 'Остання перевірка о ${hm(today.last)}, сьогодні їх ${today.n} ($pace).');
    final count = 'Сьогодні точок: ${today.place}${today.place < today.n ? ' (ще ${today.n - today.place} без місця)' : ''}.';
    if (today.why.isEmpty && today.lastPlace > 0) return (title, 'Остання точка о ${hm(today.lastPlace)}. $count');
    // службу підняв Android у фоні, а дозволу «Завжди» немає: місце вона отримає, щойно відкриють додаток
    if (today.why == 'bg_perm') return (title, 'Зараз без місця: відкрийте додаток, і служба знову його отримає. $count');
    return (title, 'О ${hm(today.last)} без місця: ${Whereabouts.placeWhyText(today.why)}. $count');
  }

  /// Що відкриє тап по сповіщенню: запис іде — карта з треком; місця немає (чи його вимкнено) — «Де я», де
  /// видно, чому.
  @visibleForTesting
  static String tapTarget(WhereCfg c, WhereStat s, {DateTime? now}) {
    final today = s.day == WhereStat.dayOf(now ?? DateTime.now());
    return c.geo != 'off' && today && s.why.isEmpty && s.lastPlace > 0 ? 'airstation://wheremap' : 'airstation://where';
  }

  /// [ble] — додаток на Bluetooth зі станцією (null — як минулого разу: між тактами додаток не питаємо).
  static Future<void> _notify(WhereCfg c, {bool? ble}) async {
    try {
      _ble = ble ?? _ble;
      var stat = await WhereStat.load(fresh: false);
      // точки «за рухом» у лічильник дня лягають пачкою раз на хвилину, а в сповіщенні мають бути одразу
      final (n, ts) = Whereabouts.pendingMoves;
      if (n > 0) stat = stat.plus(place: true, times: n, now: DateTime.fromMillisecondsSinceEpoch(ts * 1000));
      final (title, text) = notice(c, stat, ble: _ble);
      final to = tapTarget(c, stat);
      if ('$title|$text|$to' == _shown) return;
      _shown = '$title|$text|$to';
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: text,
        notificationInitialRoute: to,
      );
    } catch (e) {
      debugPrint('[where] сповіщення служби: $e');
    }
  }
}
