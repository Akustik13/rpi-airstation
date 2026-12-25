import 'package:material_ui/material_ui.dart';

import '../services/air_sensor.dart';
import '../services/batt_calc.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'batt_picture.dart';
import 'common.dart';
import 'ext_sensor_page.dart';

String _sec(int s) => s < 60 ? '$s с' : (s < 3600 ? '${s ~/ 60} хв' : '${s ~/ 3600} год');
String _num(double v) => v < 10 ? v.toStringAsFixed(1).replaceAll('.', ',') : v.toStringAsFixed(0);

/// Значення поля словами: «кожні 30 с», «+6 дБм (макс.)», «вимкнено».
String calcText(CalcField f, int v) => switch (f) {
      CalcField.meas => 'кожні ${_sec(v)}',
      CalcField.adv => 'кожні ${v % 1000 == 0 ? '${v ~/ 1000}' : (v / 1000).toString().replaceAll('.', ',')} с',
      CalcField.tx => txPowers.where((t) => t.$2 == v).firstOrNull?.$1 ?? 'код $v',
      CalcField.gas => v == 0 ? 'вимкнено' : 'нагрів $v °C',
      CalcField.led => switch (v) {
          0 => 'вимкнено',
          1 => 'при кожному вимірі',
          2 => 'лише при ввімкненні',
          3 => 'лише попередження',
          4 => 'пульс кожні 5 с',
          _ => '$v',
        },
      CalcField.log => v == 0 ? 'вимкнено' : 'кожні ${v < 60 ? '$v хв' : _sec(v * 60)}',
    };

const _fields = <(CalcField, IconData, String, List<int>)>[
  (CalcField.meas, Icons.thermostat, 'Вимірювати', calcMeas),
  (CalcField.adv, Icons.podcasts, 'Слати пакет', calcAdv),
  (CalcField.tx, Icons.cell_tower, 'Потужність радіо', calcTx),
  (CalcField.gas, Icons.air, 'Газ (якість повітря)', [0, 200, 250, 300, 350, 400]),
  (CalcField.led, Icons.lightbulb_outline, 'Світлодіод', [0, 1, 2, 3, 4]),
  (CalcField.log, Icons.sd_card_outlined, "Запис у пам'ять", calcLog),
];

/// «Калькулятор батарейки»: на скільки вистачить мітки з такими налаштуваннями, або які налаштування потрібні для
/// бажаного терміну. Готове записується прямо в мітку: у відкриту ([tag], [write]) чи вибрану зі списку [station].
class BattCalcPage extends StatefulWidget {
  const BattCalcPage({super.key, this.station, this.tag, this.start, this.tagName = '', this.write, this.goalYears});
  final Station? station;
  final SensorState? tag;

  /// Звідки почати: налаштування з екрана мітки, ще не збережені теж.
  final SensorCfg? start;
  final String tagName;
  final Future<SensorState> Function(SensorCfg)? write;

  /// Одразу «Підібрати» на стільки років.
  final double? goalYears;

  @override
  State<BattCalcPage> createState() => _BattCalcPageState();
}

class _BattCalcPageState extends State<BattCalcPage> {
  late SensorState? _tag = widget.tag;
  late String _tagName = widget.tagName;
  late Future<SensorState> Function(SensorCfg)? _write = widget.write;
  AirSensorLink? _link; // свій зв'язок, коли мітку вибрано тут

  late CalcCfg _want = widget.start != null
      ? CalcCfg.of(widget.start!)
      : (_tag != null ? CalcCfg.of(_tag!.cfg) : const CalcCfg());
  late CalcBatt _batt = _battOf(_tag, widget.start?.battType) ?? calcBatts.first;
  late bool _battPicked = _tag != null && widget.start != null && widget.start!.battType != _tag!.cfg.battType;
  late String _sensor = _sensorOf(_tag) ?? 'BME688';
  bool _smps = false;
  late bool _goal = widget.goalYears != null;
  late double _years = widget.goalYears ?? 2;
  final _lock = <CalcField>{};
  String? _busy, _err;

  static String? _sensorOf(SensorState? s) {
    final v = '${s?.info?['sensor'] ?? s?.live['sensor'] ?? ''}';
    return v.isEmpty ? null : v;
  }

  /// Батарейка мітки: вибраний тип; не вибрано, а напруга 3,4 В і більше — ER14250; інакше невідомо.
  static CalcBatt? _battOf(SensorState? s, [int? type]) {
    if (s == null) return null;
    final t = type ?? s.cfg.battType;
    if (t > 0) return calcBatts.where((b) => b.type == t).firstOrNull;
    final v = s.live['voltage'];
    return v is num && (v < 10 ? v * 1000 : v) >= 3400 ? calcBatts.firstWhere((b) => b.name == 'ER14250') : null;
  }

  BattCalc get _calc => BattCalc(sensor: _sensor, fw: _tag?.fw, smps: _smps);

  @override
  void dispose() {
    _link?.close();
    super.dispose();
  }

  // ── запис у мітку ──

  Future<void> _pickTag() async {
    final st = widget.station;
    if (st == null) return;
    final list = TagStore.views(st);
    final v = await showModalBottomSheet<TagView>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('У яку мітку записати?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          if (list.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
              child: Text('Міток ще немає. Додайте мітку в Налаштування › Мітки, і вона з\'явиться тут.',
                  style: TextStyle(color: kMuted)),
            ),
          for (final v in list)
            ListTile(
              leading: const Icon(Icons.sensors),
              title: Text(v.title),
              subtitle: Text([if (v.place.isNotEmpty) v.place, v.whoText].join(' · '),
                  style: const TextStyle(color: kMuted, fontSize: 12)),
              onTap: () => Navigator.pop(c, v),
            ),
        ]),
      ),
    );
    if (v == null || !mounted) return;
    setState(() {
      _busy = 'Підключаюся до «${v.title}»…';
      _err = null;
    });
    _link?.close();
    final h = TagStore.heard.value[v.mac.toUpperCase()];
    final link = _link =
        ExtSensorPage.phoneFirst(h, v, st) ? AirSensorBle(h!.device!) : AirSensorViaStation(st, v.mac.toUpperCase());
    try {
      final s = await link.read();
      if (!mounted) return;
      setState(() {
        _tag = s;
        _tagName = v.title;
        _write = link.write;
        _sensor = _sensorOf(s) ?? _sensor;
        if (!_battPicked) _batt = _battOf(s) ?? _batt;
        _busy = null;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = null;
          _err = '$e'.replaceFirst('Exception: ', '');
        });
      }
      return;
    }
    await _save();
  }

  /// Показати, що зміниться, і записати.
  Future<void> _save() async {
    final tag = _tag!, write = _write!;
    if (tag.fw < 202) {
      setState(() => _err = 'На мітці стара прошивка. Оновіть її до 2.2 або новішої, тоді можна записати.');
      return;
    }
    final now = CalcCfg.of(tag.cfg);
    final next = _result.cfg;
    final battChanged = _battPicked && (_batt.type == 0 || _batt.type != tag.cfg.battType);
    final diff = [
      for (final f in _shown)
        if (now[f.$1] != next[f.$1]) (f.$3, calcText(f.$1, now[f.$1]), calcText(f.$1, next[f.$1])),
      if (battChanged)
        ('Батарейка', battTypes.where((t) => t.$1 == tag.cfg.battType && t.$1 > 0).firstOrNull?.$2 ?? 'не вибрано', _batt.name),
    ];
    if (diff.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('У мітці вже такі налаштування')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Записати в «$_tagName»?'),
        content: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            for (final (n, a, b) in diff)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: '$n\n', style: const TextStyle(color: kMuted, fontSize: 12)),
                  TextSpan(text: '$a → '),
                  TextSpan(text: b, style: const TextStyle(fontWeight: FontWeight.w600)),
                ])),
              ),
            Text('На новій ${_batt.name} вистачить на ${_life(_result.days)}. Решта налаштувань мітки не зміниться.',
                style: const TextStyle(color: kMuted, fontSize: 13)),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Записати')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      _busy = 'Записую в мітку…';
      _err = null;
    });
    try {
      final cfg = SensorCfg.fromBytes(tag.cfg.toBytes());
      next.applyTo(cfg, _batt, battChanged: battChanged);
      final s = await write(cfg);
      if (!mounted) return;
      setState(() {
        _tag = s;
        _want = CalcCfg.of(s.cfg);
        _battPicked = false;
        _busy = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Записано в «$_tagName»')));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = null;
        _err = '$e'.replaceFirst('Exception: ', '');
      });
    }
  }

  // ── вигляд ──

  late CalcResult _result;

  List<(CalcField, IconData, String, List<int>)> get _shown =>
      [for (final f in _fields) if (f.$1 != CalcField.gas || _calc.hasGas) f];

  static String _life(double d) => d >= 3650 ? '10 років і більше' : BattInfo.daysText(d.round());

  @override
  Widget build(BuildContext context) {
    final calc = _calc;
    _result = _goal
        ? calc.solve(_years * 365.25, _want, _lock, _batt)
        : CalcResult(_want, calc.days(_want, _batt), true);
    return Scaffold(
      appBar: AppBar(title: const Text('Калькулятор батарейки')),
      body: Column(children: [
        if (_busy != null) const LinearProgressIndicator(minHeight: 3, color: kAccent),
        Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 0), child: _top(calc)),
        Expanded(
          child: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 16), children: [
            _title('Батарейка'),
            _battRow(),
            if (_goal) ...[_changes(calc), const SizedBox(height: 4)],
            _battCard(),
            _title(_goal ? 'Як хотілося б' : 'Режим мітки'),
            _settings(),
            _title('Куди йде струм'),
            _breakdown(calc),
          ]),
        ),
      ]),
      bottomNavigationBar: _bottom(),
    );
  }

  Widget _title(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 6),
        child: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)),
      );

  Widget _top(BattCalc calc) {
    final r = _result;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('Порахувати')),
              ButtonSegment(value: true, label: Text('Підібрати')),
            ],
            selected: {_goal},
            onSelectionChanged: (v) => setState(() => _goal = v.first),
          ),
          if (_goal)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 6, children: [
                for (final (t, y) in const [('пів року', .5), ('1 рік', 1.0), ('2 роки', 2.0), ('3 роки', 3.0), ('5 років', 5.0)])
                  ChoiceChip(
                    label: Text(t),
                    visualDensity: VisualDensity.compact,
                    showCheckmark: false,
                    selected: _years == y,
                    onSelected: (_) => setState(() => _years = y),
                  ),
              ]),
            ),
          const SizedBox(height: 10),
          Text(_life(r.days),
              style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: r.ok ? kGood : kWarn)),
          Text(
            [
              if (!r.ok) 'Стільки не вийде, це найбільше' else '${_batt.name} протримається',
              'струм ${_num(calc.ua(r.cfg, _batt))} мкА',
            ].join(' · '),
            style: const TextStyle(color: kMuted, fontSize: 13),
          ),
        ]),
      ),
    );
  }

  Widget _battRow() => SizedBox(
        height: 112,
        child: ListView(scrollDirection: Axis.horizontal, children: [
          for (final b in calcBatts)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() {
                  _batt = b;
                  _battPicked = true;
                }),
                child: Container(
                  width: 86,
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: kCard,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: b == _batt ? kAccent : Colors.transparent, width: 2),
                  ),
                  child: Column(children: [
                    Expanded(child: Center(child: BattPicture(b, scale: 1.35))),
                    const SizedBox(height: 4),
                    Text(b.name, style: const TextStyle(fontSize: 12)),
                  ]),
                ),
              ),
            ),
        ]),
      );

  Widget _battCard() {
    final b = _batt;
    final gas = _calc.hasGas && _result.cfg.gas > 0;
    Widget fact(String k, String v) => Padding(
          padding: const EdgeInsets.only(bottom: 3),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 92, child: Text(k, style: const TextStyle(color: kMuted, fontSize: 12))),
            Expanded(child: Text(v, style: const TextStyle(fontSize: 12))),
          ]),
        );
    return Card(
      margin: const EdgeInsets.only(top: 8),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            SizedBox(width: 104, child: Center(child: BattPicture(b, scale: b.coin ? 3.8 : (b.h < 30 ? 4.4 : 2.7)))),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                fact('Ємність', '${b.capMah} мА·год'),
                fact('Віддасть', '${((gas ? b.useGas : b.use) * 100).round()} %${gas && b.useGas < b.use ? ' (з газом)' : ''}'),
                fact('Напруга', b.volt),
                fact('Розмір', b.size),
                fact('Вага', b.weight),
                fact('Тепло й мороз', b.temp),
                fact('Саморозряд', 'близько ${(b.self * 100).round()} % на рік'),
              ]),
            ),
          ]),
          const SizedBox(height: 8),
          Text(b.good, style: const TextStyle(fontSize: 13)),
          Text(b.bad, style: const TextStyle(color: kMuted, fontSize: 13)),
          if (b.coin && gas)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Газ і монетка погано дружать: через нагрів вона віддасть лише частину ємності.',
                  style: TextStyle(color: kWarn, fontSize: 13)),
            ),
        ]),
      ),
    );
  }

  /// Що змінити, щоб вистачило на потрібний термін.
  Widget _changes(BattCalc calc) {
    final c = _result.cfg;
    final ch = [for (final f in _shown) if (c[f.$1] != _want[f.$1]) f];
    final other = _result.ok
        ? const <CalcBatt>[]
        : [for (final b in calcBatts) if (b != _batt && calc.solve(_years * 365.25, _want, _lock, b).ok) b];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _title(_result.ok ? (ch.isEmpty ? 'Міняти нічого не треба' : 'Що змінити') : 'Найбільше, що вийде'),
      Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final f in ch)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(children: [
                  Icon(f.$2, size: 20, color: kAccent),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text.rich(TextSpan(children: [
                      TextSpan(text: '${f.$3}: '),
                      TextSpan(text: '${calcText(f.$1, _want[f.$1])} → ', style: const TextStyle(color: kMuted)),
                      TextSpan(text: calcText(f.$1, c[f.$1]), style: const TextStyle(fontWeight: FontWeight.w600)),
                    ])),
                  ),
                ]),
              ),
            Text(
              _result.ok
                  ? (ch.isEmpty ? 'Батарейки вистачить і так.' : 'Решта лишається як є. Замок нижче не дає міняти поле.')
                  : [
                      if (_lock.isNotEmpty) 'Спробуйте зняти замок з якогось поля.',
                      if (other.isNotEmpty) 'Такий термін можливий на ${other.map((b) => b.name).join(', ')}.',
                      if (_lock.isEmpty && other.isEmpty) 'Такого терміну не дасть жодна з цих батарейок.',
                    ].join(' '),
              style: const TextStyle(color: kMuted, fontSize: 13),
            ),
          ]),
        ),
      ),
    ]);
  }

  Widget _settings() => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 6, children: [
              for (final p in tagProfiles)
                ActionChip(
                  label: Text(p.name),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _want = CalcCfg.profile(p)),
                ),
            ]),
            for (final f in _shown) _field(f),
            if (_tag == null)
              _row(Icons.sensors, 'Датчик', _drop(_sensor, const ['BME688', 'BME680', 'BME280', 'SHT40'], (v) => v,
                  (v) => setState(() => _sensor = v))),
            _row(Icons.memory, 'Чип живиться через SMPS', Align(
                  alignment: Alignment.centerRight,
                  child: Switch(value: _smps, onChanged: (v) => setState(() => _smps = v)),
                )),
            const Text('SMPS є на чипах Rev Z, наприклад у мітці A460: пакет коштує на 30 % менше. Не знаєте, лишіть вимкненим.',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ]),
        ),
      );

  Widget _row(IconData i, String t, Widget w, {Widget? end}) => Row(children: [
        Icon(i, size: 20, color: kMuted),
        const SizedBox(width: 10),
        Expanded(flex: 5, child: Text(t, style: const TextStyle(fontSize: 14))),
        const SizedBox(width: 6),
        Expanded(flex: 6, child: w),
        ?end,
      ]);

  Widget _drop<T>(T v, List<T> opts, String Function(T) text, void Function(T) on) => DropdownButton<T>(
        value: v,
        isExpanded: true,
        items: [
          for (final o in [if (!opts.contains(v)) v, ...opts])
            DropdownMenuItem(value: o, child: Text(text(o), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14))),
        ],
        onChanged: (x) => x == null ? null : on(x),
      );

  Widget _field((CalcField, IconData, String, List<int>) f) {
    final locked = _lock.contains(f.$1);
    return _row(
      f.$2,
      f.$3,
      _drop(_want[f.$1], f.$4, (v) => calcText(f.$1, v), (v) => setState(() => _want = _want.put(f.$1, v))),
      end: !_goal
          ? null
          : IconButton(
              tooltip: locked ? '${f.$3}: не міняти' : '${f.$3}: можна міняти',
              icon: Icon(locked ? Icons.lock : Icons.lock_open, size: 20, color: locked ? kAccent : kMuted),
              onPressed: () => setState(() => locked ? _lock.remove(f.$1) : _lock.add(f.$1)),
            ),
    );
  }

  Widget _breakdown(BattCalc calc) {
    final p = calc.parts(_result.cfg, _batt).entries.where((e) => e.value >= .05).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final e in p)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                SizedBox(width: 112, child: Text(e.key, style: const TextStyle(fontSize: 13))),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(3),
                    child: LinearProgressIndicator(
                        value: e.value / p.first.value, minHeight: 6, color: kAccent, backgroundColor: kBg),
                  ),
                ),
                SizedBox(
                    width: 66,
                    child: Text('${_num(e.value)} мкА', textAlign: TextAlign.right, style: const TextStyle(fontSize: 13))),
              ]),
            ),
          const Text('Прогноз для нової батарейки в кімнаті; на морозі буде менше.',
              style: TextStyle(color: kMuted, fontSize: 12)),
        ]),
      ),
    );
  }

  Widget? _bottom() {
    final can = _tag != null && _write != null;
    if (!can && widget.station == null) return null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_err != null)
            Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(_err!, style: const TextStyle(color: kBad))),
          FilledButton.icon(
            icon: const Icon(Icons.save_alt),
            label: Text(_busy ?? (can ? 'Записати в «$_tagName»' : 'Записати в мітку…'),
                maxLines: 1, overflow: TextOverflow.ellipsis),
            onPressed: _busy != null ? null : (can ? _save : _pickTag),
          ),
          if (can && widget.station != null)
            TextButton(onPressed: _busy != null ? null : _pickTag, child: const Text('Інша мітка')),
        ]),
      ),
    );
  }
}
