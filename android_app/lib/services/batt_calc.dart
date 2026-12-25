import 'dart:math';

import 'air_sensor.dart';

/// Калькулятор батарейки мітки: налаштування → термін роботи і навпаки, термін → налаштування.
/// Струм рахує tagModelParts (модель прошивки 2.4). Той самий розрахунок — у вебпанелі, server/hub/static/tag_calc.html.
class CalcBatt {
  const CalcBatt(this.name, this.type, this.capMah, this.use, this.useGas, this.self, this.volt, this.d, this.h, this.weight,
      this.temp, this.good, this.bad,
      {this.coin = false, this.pair = false});
  final String name;

  /// Тип у налаштуваннях мітки (battTypes); 0 — такого типу в прошивці немає, свій діапазон напруги.
  final int type;
  final int capMah;

  /// Яку частку ємності віддасть: без газу і з нагрівом газу.
  final double use, useGas;

  /// Саморозряд за рік, частка.
  final double self;
  final String volt;

  /// Діаметр і висота, мм.
  final double d, h;
  final String weight, temp, good, bad;
  final bool coin, pair;

  String get size => '${pair ? '2 × ' : ''}Ø $d × $h мм'.replaceAll('.', ',');
}

const calcBatts = [
  CalcBatt('CR2032', 1, 220, .8, .5, .01, '3 В', 20, 3.2, '2,8 г', '−30…+85 °C',
      'Найпоширеніша плоска «монетка», є в кожному магазині. Легка й тонка, підходить для брелока.',
      'Маленька ємність. Нагрів газу її швидко виснажує, а на морозі вона слабшає.',
      coin: true),
  CalcBatt('CR2450', 0, 620, .8, .6, .01, '3 В', 24.5, 5, '6,2 г', '−30…+85 °C',
      'Ширша й товстіша монетка, майже втричі більша ємність за CR2032.',
      'Потрібен інший тримач. У прошивці такого типу ще немає: мітка покаже відсоток за напругою, без прогнозу днів.',
      coin: true),
  CalcBatt('CR2477', 0, 1000, .8, .6, .01, '3 В', 24.5, 7.7, '10,5 г', '−30…+85 °C',
      'Найбільша зі звичних монеток: діаметр як у CR2450, але вища.',
      'Дорожча, рідше трапляється, тримач високий. Прогнозу днів у самій мітці теж не буде.',
      coin: true),
  CalcBatt('2 × AAA', 2, 1000, .95, .95, .02, '3 В (2 × 1,5)', 10.5, 44.5, '23 г пара', '−18…+55 °C',
      'Дві мізинчикові лужні. Дешеві, легко тягнуть нагрів газу.',
      'Великі для брелока. Не люблять морозу й можуть протекти, якщо їх забути.',
      pair: true),
  CalcBatt('2 × AA', 3, 2500, .95, .95, .02, '3 В (2 × 1,5)', 14.5, 50.5, '46 г пара', '−18…+55 °C',
      'Дві пальчикові лужні. Найдовше працюють за малі гроші, добре для кімнати.',
      'Найважчі й найбільші. Для морозу краще ER14505.',
      pair: true),
  CalcBatt('ER14250', 4, 1200, .95, .95, .01, '3,6 В', 14.55, 25.15, 'близько 9 г', '−60…+85 °C',
      'Половинка пальчикової, літій-тіонілхлоридна. Компактна й добре тримає мороз.',
      'Напруга рівна до самого кінця, тому заряд мітка рахує за витратою. Не заряджати.'),
  CalcBatt('ER14505', 5, 2400, .95, .95, .01, '3,6 В', 14.6, 50.3, '17 г', '−60…+85 °C',
      'Розмір пальчикової, та напруга 3,6 В. Найкраща для вулиці на роки.',
      'Не ставити замість звичайної AA в інші прилади. Не заряджати.'),
];

/// Поля, які впливають на струм і які можна закріпити.
enum CalcField { meas, adv, tx, gas, led, log }

const calcMeas = [10, 30, 60, 120, 300, 600, 1800, 3600];
const calcAdv = [100, 250, 500, 1000, 2000, 5000, 10000];
const calcLog = [0, 1, 5, 10, 15, 30, 60, 120, 240];
const calcTx = [0x1F, 0x1D, 0x1B, 0x19, 0x0F, 0x0A, 0x06, 0x01, 0x00];
const _dbm = {0x1F: 6, 0x1D: 4, 0x1B: 2, 0x19: 0, 0x0F: -5, 0x0A: -10, 0x06: -15, 0x01: -20, 0x00: -40};

/// Налаштування, з якими працює калькулятор. [gas] — температура нагріву, 0 — газ вимкнено.
class CalcCfg {
  const CalcCfg({this.meas = 30, this.adv = 1000, this.tx = 0x1F, this.gas = 300, this.led = 1, this.log = 10});

  factory CalcCfg.of(SensorCfg c) => CalcCfg(
      meas: c.measPeriodS,
      adv: c.advIntervalMs,
      tx: c.txPower,
      gas: c.gasEnable == 1 ? c.heaterTempC : 0,
      led: c.ledMode,
      log: c.logPeriodMin);

  factory CalcCfg.profile(TagProfile p) =>
      CalcCfg(meas: p.measS, adv: p.advMs, tx: p.tx, gas: p.gas == 1 ? 300 : 0, led: p.led, log: p.logMin);

  final int meas, adv, tx, gas, led, log;

  int operator [](CalcField f) => switch (f) {
        CalcField.meas => meas,
        CalcField.adv => adv,
        CalcField.tx => tx,
        CalcField.gas => gas,
        CalcField.led => led,
        CalcField.log => log,
      };

  CalcCfg put(CalcField f, int v) => CalcCfg(
      meas: f == CalcField.meas ? v : meas,
      adv: f == CalcField.adv ? v : adv,
      tx: f == CalcField.tx ? v : tx,
      gas: f == CalcField.gas ? v : gas,
      led: f == CalcField.led ? v : led,
      log: f == CalcField.log ? v : log);

  Map<String, dynamic> toMap() => {
        'meas_period_s': meas, 'adv_interval_ms': adv, 'tx_power': tx, 'gas_enable': gas > 0 ? 1 : 0,
        'heater_temp_c': gas > 0 ? gas : 300, 'led_mode': led, 'log_period_min': log,
      };

  /// Записати в налаштування мітки разом із типом батарейки; решта полів мітки лишається.
  /// [battChanged] false — батарейку не міняли: тип і пороги напруги мітки не чіпаємо.
  void applyTo(SensorCfg c, CalcBatt b, {bool battChanged = true}) {
    c
      ..measPeriodS = meas
      ..advIntervalMs = adv
      ..txPower = tx
      ..gasEnable = gas > 0 ? 1 : 0
      ..ledMode = led;
    if (gas > 0) c.heaterTempC = gas;
    if (c.v2) c.logPeriodMin = log;
    if (c.v3) {
      final p = tagProfiles.where((p) {
        final q = CalcCfg.profile(p);
        return q.meas == meas && q.adv == adv && q.tx == tx && q.led == led && q.log == log && (q.gas > 0) == (gas > 0);
      }).firstOrNull;
      c.profile = p?.id ?? 0;
      if (battChanged) {
        c.battType = b.type;
        if (b.type == 0) {
          c
            ..battMinMv = 2000
            ..battMaxMv = 3000
            ..vlowMv = 2300
            ..vcritMv = 2050;
        }
      }
    }
  }
}

class CalcResult {
  const CalcResult(this.cfg, this.days, this.ok);
  final CalcCfg cfg;
  final double days;

  /// Потрібний термін досягнуто; false — це найбільше, що вийде.
  final bool ok;
}

class BattCalc {
  const BattCalc({required this.sensor, this.fw, this.smps = false});
  final String sensor;
  final int? fw;

  /// Чип Rev Z з прошивкою 2.4: живлення через SMPS, пакет коштує ×0,7 (batt.c, заміряно PPK2).
  final bool smps;

  bool get hasGas => sensor.startsWith('BME68') || sensor.startsWith('BME69');

  /// Куди йде струм, мкА.
  Map<String, double> parts(CalcCfg c, CalcBatt b) {
    final p = tagModelParts(c.toMap(), sensor, battType: b.type == 0 ? 1 : b.type, fw: fw);
    return {
      'Радіо, пакети': p.adv * (smps ? .7 : 1),
      'Нагрів газу': p.gas,
      'Сон чипа': p.sleep,
      'Виміри': p.meas,
      'Світлодіод': p.led,
      "Запис у пам'ять": p.log,
    };
  }

  double ua(CalcCfg c, CalcBatt b) => parts(c, b).values.fold(0, (a, v) => a + v);

  double days(CalcCfg c, CalcBatt b) {
    final cap = b.capMah * 1000.0;
    return min(3650, cap * (hasGas && c.gas > 0 ? b.useGas : b.use) / (ua(c, b) + cap * b.self / 8760) / 24);
  }

  /// Найменша зміна бажаних налаштувань [want], з якою батарейки вистачить на [target] днів. Закріплені [lock] не
  /// міняються, решта лише стає ощаднішою. Не виходить — найдовший можливий термін.
  CalcResult solve(double target, CalcCfg want, Set<CalcField> lock, CalcBatt b) {
    List<int> opts(CalcField f, Iterable<int> more) => [want[f], if (!lock.contains(f)) ...more];
    double lg(int a, int b) => log(a / b) / ln2;
    final w0 = _dbm[want.tx];
    double txLoss(int t) {
      final d = _dbm[t];
      if (d == null || w0 == null) return 0;
      return .12 * (max(w0, 0) - max(d, 0)) + .35 * (min(w0, 0) - min(d, 0));
    }

    final meas = opts(CalcField.meas, calcMeas.where((v) => v > want.meas));
    final adv = opts(CalcField.adv, calcAdv.where((v) => v > want.adv));
    final tx = opts(CalcField.tx, calcTx.where((v) => v > 0 && w0 != null && _dbm[v]! < w0));
    final gas = opts(CalcField.gas, [if (hasGas && want.gas > 0) 0]);
    final led = opts(CalcField.led, [if (want.led == 1 || want.led == 4) 3]);
    final logs = opts(CalcField.log, [if (want.log > 0) ...calcLog.where((v) => v > want.log)]);
    // струм складається з незалежних частин, тож рахуємо їх наперед, а не для кожної з тисяч комбінацій
    double part(CalcCfg c, List<String> k) {
      final p = parts(c, b);
      return k.fold(0, (s, e) => s + p[e]!);
    }

    final radio = [for (final a in adv) [for (final t in tx) part(CalcCfg(adv: a, tx: t), ['Радіо, пакети'])]];
    final logUa = [for (final j in logs) part(CalcCfg(log: j), ["Запис у пам'ять"])];
    final cap = b.capMah * 1000.0, self = cap * b.self / 8760;
    CalcResult? best, longest;
    var loss = double.infinity;
    for (final m in meas) {
      for (final g in gas) {
        final give = cap * (hasGas && g > 0 ? b.useGas : b.use);
        for (final e in led) {
          final base = part(CalcCfg(meas: m, gas: g, led: e), ['Нагрів газу', 'Сон чипа', 'Виміри', 'Світлодіод']);
          for (final (ai, a) in adv.indexed) {
            for (final (ti, t) in tx.indexed) {
              for (final (ji, j) in logs.indexed) {
                final d = min(3650.0, give / (base + radio[ai][ti] + logUa[ji] + self) / 24);
                CalcCfg cfg() => CalcCfg(meas: m, adv: a, tx: t, gas: g, led: e, log: j);
                if (longest == null || d > longest.days + .01) longest = CalcResult(cfg(), d, false);
                if (d < target) continue;
                final w = lg(m, want.meas) + 1.2 * lg(a, want.adv) + txLoss(t) + (g != want.gas ? 4 : 0) +
                    (e != want.led ? .3 : 0) + (j != want.log ? .3 * lg(j, want.log) : 0);
                if (best == null || w < loss - 1e-9 || ((w - loss).abs() < 1e-9 && d > best.days)) {
                  best = CalcResult(cfg(), d, true);
                  loss = w;
                }
              }
            }
          }
        }
      }
    }
    return best ?? longest!;
  }
}
