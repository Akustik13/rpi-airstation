import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/air_sensor.dart';
import '../station.dart';
import 'common.dart';
import 'sensor_help_page.dart';

/// «Зовнішній датчик»: пошук датчиків AirSensor / BTHome, їхні дані, налаштування.
/// Шукати й налаштовувати може телефон (напряму) або станція (через неї — коли телефон далеко).
class ExtSensorPage extends StatefulWidget {
  const ExtSensorPage({super.key, required this.station});
  final Station station;

  /// Сторінка однієї прив'язаної мітки (дані, сигнал, налаштування, журнал) — через станцію.
  /// Для карток міток на Головній: `ExtSensorPage.openTag(context, station, mac)`.
  static Future<void> openTag(BuildContext context, Station station, String mac) {
    final m = mac.toUpperCase();
    return Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => _SensorDetail(seen: SensorSeen(m)..airsensor = true, link: AirSensorViaStation(station, m))));
  }

  @override
  State<ExtSensorPage> createState() => _ExtSensorPageState();
}

class _ExtSensorPageState extends State<ExtSensorPage> {
  bool _viaStation = false;
  final _phone = AirSensorScanner();
  List<SensorSeen> _stationList = [];
  Timer? _poll;
  String? _msg;
  bool _busy = false;

  Station get st => widget.station;
  String get _extMac => (st.settings['ext_mac'] ?? '').toUpperCase();

  /// Прив'язані до станції мітки (state.ext): ext_mac — «Надворі», далі інші.
  List<Map<String, dynamic>> get _bound {
    final l = st.state?['ext'];
    if (l is List) return [for (final e in l) if (e is Map) Map<String, dynamic>.from(e)];
    return _extMac.isEmpty ? [] : [{'mac': _extMac, 'outdoor': true}];
  }

  Set<String> get _boundMacs => {for (final b in _bound) '${b['mac']}'.toUpperCase()};

  /// Сигнал до станції — лише якщо станція чула мітку за останні 10 хв.
  int? _stationRssi(Map<String, dynamic> b) {
    final age = (b['age'] as num?)?.toInt();
    return age != null && age < 600 ? (b['rssi'] as num?)?.toInt() : null;
  }

  /// «Сигнал: до станції −64 дБм (добрий) · до телефона −71 дБм (середній)».
  String _signalLine(Map<String, dynamic> b) {
    final st = _stationRssi(b);
    final ph = _phone.found['${b['mac']}'.toUpperCase()];
    final phr = ph != null && DateTime.now().difference(ph.seen).inSeconds < 60 ? ph.rssi : null;
    final parts = [
      if (st != null) 'до станції $st дБм (${rssiWord(st)})',
      if (phr != null) 'до телефона $phr дБм (${rssiWord(phr)})',
    ];
    return parts.isEmpty ? 'Сигнал: станція зараз не чує мітку' : 'Сигнал: ${parts.join(' · ')}';
  }

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _phone.stop();
    super.dispose();
  }

  Future<void> _start() async {
    _poll?.cancel();
    setState(() => _msg = null);
    if (_viaStation) {
      await _phone.stop();
      Future<void> tick() async {
        try {
          final l = await stationScan(st);
          if (mounted) setState(() => _stationList = l);
        } catch (e) {
          if (mounted) {
            setState(() => _msg = '$e'.contains('unknown_op')
                ? 'Станцію треба оновити — ця версія не вміє шукати датчики'
                : 'Станція: ${'$e'.replaceFirst('Exception: ', '')}');
          }
          _poll?.cancel();
        }
      }

      await tick();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => tick());
    } else {
      try {
        await _phone.start(() {
          if (mounted) setState(() {});
        });
      } catch (e) {
        setState(() => _msg = 'Не вдалося почати пошук: $e');
      }
    }
  }

  List<SensorSeen> get _list {
    final l = _viaStation ? _stationList : _phone.found.values.toList();
    l.sort((a, b) {
      final ma = a.mac == _extMac ? 0 : 1, mb = b.mac == _extMac ? 0 : 1;
      if (ma != mb) return ma - mb;
      if (a.airsensor != b.airsensor) return a.airsensor ? -1 : 1;
      return (b.rssi ?? -200) - (a.rssi ?? -200);
    });
    return l;
  }

  /// ext_bind / ext_unbind (станція ≥ цієї версії); старіша станція — лише одна мітка через ext_mac.
  Future<void> _bindOp(String op, String mac, {bool outdoor = false}) async {
    setState(() => _busy = true);
    String msg;
    try {
      final r = await st.request(op, {'mac': mac, if (outdoor) 'outdoor': true});
      st.settings['ext_mac'] = '${r['ext_mac'] ?? ''}';
      if (op == 'ext_bind' && (outdoor || _boundMacs.isEmpty)) await st.saveSettings({'outdoor_src': 'ble'});
      await st.refreshAll();
      msg = op == 'ext_unbind' ? 'Відв\'язано' : (outdoor ? 'Ця мітка тепер «Надворі»' : 'Прив\'язано до станції');
    } catch (e) {
      if ('$e'.contains('unknown_op')) {
        final ok = await st.saveSettings(op == 'ext_unbind' ? {'ext_mac': ''} : {'ext_mac': mac, 'outdoor_src': 'ble'});
        msg = ok ? 'Збережено (станція підтримує лише одну мітку — оновіть її)' : (st.error ?? 'Не вдалося');
      } else {
        msg = '$e'.replaceFirst('Exception: ', '');
      }
    }
    if (mounted) {
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  void _open(SensorSeen s, {bool forceStation = false}) {
    final AirSensorLink link = (_viaStation || forceStation || s.device == null)
        ? AirSensorViaStation(st, s.mac)
        : AirSensorBle(s.device!);
    _poll?.cancel();
    _phone.stop();
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => _SensorDetail(seen: s, link: link)))
        .then((_) => mounted ? _start() : null);
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    return Scaffold(
      appBar: AppBar(title: const Text('Зовнішній датчик'), actions: [
        IconButton(
          tooltip: 'Які бувають сенсори',
          icon: const Icon(Icons.help_outline),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SensorHelpPage())),
        ),
      ]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: [
              const ButtonSegment(value: false, label: Text('Телефон шукає'), icon: Icon(Icons.smartphone)),
              ButtonSegment(
                  value: true,
                  label: const Text('Станція шукає'),
                  icon: const Icon(Icons.router_outlined),
                  enabled: st.connected),
            ],
            selected: {_viaStation},
            onSelectionChanged: (v) {
              setState(() => _viaStation = v.first);
              _start();
            },
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
            child: Text(
              _viaStation
                  ? 'Станція слухає ефір і сама підключається до датчика — так можна налаштувати його здалеку.'
                  : 'Телефон слухає ефір поруч. Торкніться датчика, щоб побачити дані й змінити налаштування.',
              style: const TextStyle(color: kMuted, fontSize: 12),
            ),
          ),
          if (st.connected) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
              child: Text('Прив\'язані до станції: ${_bound.length}', style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (_bound.isEmpty)
              const Card(
                child: ListTile(
                  leading: Icon(Icons.link_off, color: kMuted),
                  title: Text('Жодної мітки'),
                  subtitle: Text('Знайдіть мітку нижче і натисніть «Прив\'язати». Перша стає «Надворі».',
                      style: TextStyle(color: kMuted, fontSize: 12)),
                ),
              ),
            for (final b in _bound)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Card(
                  child: ListTile(
                    leading: Icon(Icons.sensors, color: b['outdoor'] == true ? kGood : kAccent),
                    title: Row(children: [
                      Expanded(
                        child: Text('${(b['name'] ?? '').toString().isNotEmpty ? b['name'] : b['mac']}'
                            '${b['outdoor'] == true ? ' · Надворі' : ''}'),
                      ),
                      SignalBars(_stationRssi(b)),
                    ]),
                    subtitle: Text(
                      [
                        [b['sensor'], b['mac']].where((e) => e != null && '$e'.isNotEmpty).join(' · '),
                        _brief(Map<String, dynamic>.from((b['vals'] as Map?) ?? {})),
                        _signalLine(b),
                        if (b['cfg'] is Map)
                          'вимір кожні ${(b['cfg'] as Map)['meas_period_s']} с · '
                              '${txPowers.where((t) => t.$2 == (b['cfg'] as Map)['tx_power']).map((t) => t.$1).firstOrNull ?? ''}',
                      ].where((e) => e.isNotEmpty).join('\n'),
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                    isThreeLine: true,
                    onTap: () => _open(_phone.found['${b['mac']}'.toUpperCase()] ??
                        (SensorSeen('${b['mac']}'.toUpperCase())..airsensor = true),
                        forceStation: !_phone.found.containsKey('${b['mac']}'.toUpperCase())),
                    trailing: PopupMenuButton<String>(
                      enabled: !_busy,
                      onSelected: (v) => _bindOp(v == 'main' ? 'ext_bind' : 'ext_unbind', '${b['mac']}', outdoor: v == 'main'),
                      itemBuilder: (_) => [
                        if (b['outdoor'] != true) const PopupMenuItem(value: 'main', child: Text('Зробити «Надворі»')),
                        const PopupMenuItem(value: 'unbind', child: Text('Відв\'язати')),
                      ],
                    ),
                  ),
                ),
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 10, 4, 6),
              child: Text('Знайдені поруч', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
          ],
          const SizedBox(height: 10),
          if (_msg != null) Padding(padding: const EdgeInsets.all(8), child: Text(_msg!, style: const TextStyle(color: kWarn))),
          if (list.isEmpty)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: Text('Шукаю датчики…', style: TextStyle(color: kMuted))),
            ),
          for (final s in list.where((x) => !_boundMacs.contains(x.mac)))
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Card(
                child: ListTile(
                  leading: Icon(s.airsensor ? Icons.sensors : Icons.bluetooth,
                      color: s.mac == _extMac ? kGood : kAccent),
                  title: Row(children: [Expanded(child: Text(s.title)), SignalBars(s.rssi)]),
                  subtitle: Text(
                    [
                      if (s.vals['sensor'] != null) '${s.vals['sensor']}',
                      _brief(s.vals),
                      '${s.mac}${s.rssi != null ? ' · ${_viaStation ? 'до станції' : 'до телефона'} '
                          '${s.rssi} дБм, ${rssiWord(s.rssi!)}' : ''}',
                    ].where((e) => e.isNotEmpty).join('\n'),
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                  isThreeLine: true,
                  onTap: s.airsensor && (_viaStation || s.device != null) ? () => _open(s) : null,
                  trailing: !st.connected
                      ? null
                      : TextButton(
                          onPressed: _busy ? null : () => _bindOp('ext_bind', s.mac),
                          child: const Text('Прив\'язати'),
                        ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _fmt(String k, Object? v) {
  if (v is! num) return '$v';
  return switch (k) {
    'temperature' || 'dewpoint' => '${v.toStringAsFixed(1)} °C',
    'humidity' => '${v.toStringAsFixed(0)} %',
    'pressure' => '${v.toStringAsFixed(1)} гПа',
    'battery' => '🔋 ${v.toInt()} %',
    'voltage' => '${v.toStringAsFixed(2)} В',
    'gas_resistance' => '${(v / 1000).toStringAsFixed(1)} кОм',
    'co2' => '${v.toInt()} ppm',
    _ => '$v',
  };
}

String _brief(Map<String, dynamic> v) => [
      for (final k in ['temperature', 'humidity', 'pressure', 'battery', 'voltage', 'gas_resistance', 'co2'])
        if (v[k] != null) _fmt(k, v[k]),
      if (v['battery_low'] == 1) '⚠ батарея розряджена',
    ].join(' · ');

class _SensorDetail extends StatefulWidget {
  const _SensorDetail({required this.seen, required this.link});
  final SensorSeen seen;
  final AirSensorLink link;

  @override
  State<_SensorDetail> createState() => _SensorDetailState();
}

class _SensorDetailState extends State<_SensorDetail> {
  SensorState? _s;
  SensorCfg? _edit;
  String? _err;
  String? _busy = 'Підключаюся…';
  final _name = TextEditingController();

  @override
  void initState() {
    super.initState();
    _run('Підключаюся…', () async => _set(await widget.link.read()));
  }

  @override
  void dispose() {
    widget.link.close();
    _name.dispose();
    super.dispose();
  }

  void _set(SensorState s) {
    _s = s;
    _edit = SensorCfg.fromBytes(s.cfg.toBytes());
    _name.text = _edit!.name;
  }

  Future<void> _run(String what, Future<void> Function() f, {String? done}) async {
    setState(() {
      _busy = what;
      _err = null;
    });
    try {
      await f();
      if (done != null && mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      _err = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => _busy = null);
  }

  /// Останні події мітки зі станції (state.ext[].events): перезапуски, напруга, датчик.
  List<String> _events() {
    final l = widget.link;
    if (l is! AirSensorViaStation) return const [];
    final ext = l.station.state?['ext'];
    if (ext is! List) return const [];
    final t = ext.whereType<Map>().where((e) => '${e['mac']}'.toUpperCase() == l.mac.toUpperCase()).firstOrNull;
    final ev = t?['events'];
    if (ev is! List) return const [];
    return [
      for (final e in ev.take(5))
        if (e is List && e.length >= 4)
          '${_hm(e[0] as num)} — ${tagEventText((e[1] as num).toInt(), (e[2] as num).toInt(), (e[3] as num).toInt())}',
    ];
  }

  /// Прошивка, доступна для оновлення: через станцію — її образ (state.ext[].fw_avail), напряму — вкладений у додаток.
  String? _fwAvail() {
    final l = widget.link;
    if (l is! AirSensorViaStation) return tagFwBundled;
    final ext = l.station.state?['ext'];
    if (ext is! List) return null;
    final t = ext.whereType<Map>().where((e) => '${e['mac']}'.toUpperCase() == l.mac.toUpperCase()).firstOrNull;
    return t?['fw_avail'] as String?;
  }

  Widget _fwCard(SensorState s) {
    final avail = _fwAvail();
    final newer = avail != null && fwNum(avail) > s.fw;
    final cur = '${s.info?['fw'] ?? '?'}';
    final String note;
    if (!newer) {
      note = 'Прошивка $cur — остання.';
    } else if (s.fw < tagFwOtaMin) {
      note = 'Прошивка $cur, є $avail. Оновлення по Bluetooth працює з прошивки 1.9: її один раз ставлять кабелем (ST-Link).';
    } else {
      note = 'Прошивка $cur, є нова $avail. Оновлення займає до хвилини, журнал і налаштування мітки лишаються. '
          'Тримайте ${widget.link is AirSensorViaStation ? 'станцію' : 'телефон'} поруч з міткою.';
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(note, style: const TextStyle(color: kMuted, fontSize: 12)),
          if (newer && s.fw >= tagFwOtaMin) ...[
            const SizedBox(height: 8),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.system_update_alt, size: 18),
              label: Text('Оновити прошивку до $avail'),
              onPressed: _busy != null ? null : () => _updateFw(avail),
            ),
          ],
        ]),
      ),
    );
  }

  Future<void> _updateFw(String to) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Оновити прошивку до $to?'),
        content: const Text('Мітка на хвилину перейде в режим оновлення. Якщо зв\'язок обірветься, '
            'мітка чекає і оновлення можна повторити; без нової спроби вона за 3 хв повертається до старої прошивки.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Оновити')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run('Оновлюю прошивку…', () async {
      _set(await widget.link.updateFirmware((phase, part) {
        if (mounted) setState(() => _busy = phase == 'Передаю' ? 'Передаю ${(part * 100).round()}%' : phase);
      }));
    }, done: 'Прошивку оновлено');
  }

  static String _hm(num ts) {
    final d = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
    String p(int v) => v.toString().padLeft(2, '0');
    return '${p(d.day)}.${p(d.month)} ${p(d.hour)}:${p(d.minute)}';
  }

  Widget _drop<T>(String title, T value, List<(String, T)> opts, void Function(T) on) {
    final has = opts.any((o) => o.$2 == value);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title),
      trailing: DropdownButton<T>(
        value: value,
        items: [
          if (!has) DropdownMenuItem(value: value, child: Text('$value')),
          for (final o in opts) DropdownMenuItem(value: o.$2, child: Text(o.$1)),
        ],
        onChanged: (v) => v == null
            ? null
            : setState(() {
                on(v);
                _edit?.syncProfile();
              }),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _s, c = _edit;
    final info = s?.info;
    final gas = ['BME680', 'BME688', 'BME690'].contains(info?['sensor'] ?? s?.live['sensor']);
    return Scaffold(
      appBar: AppBar(title: Text(c != null && c.name.isNotEmpty ? c.name : widget.seen.title), actions: [
        IconButton(
          tooltip: 'Які бувають сенсори',
          icon: const Icon(Icons.help_outline),
          onPressed: () => Navigator.push(context,
              MaterialPageRoute(builder: (_) => SensorHelpPage(current: '${info?['sensor'] ?? s?.live['sensor'] ?? ''}'))),
        ),
      ]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          if (_busy != null) LinearProgressIndicator(minHeight: 3, color: kAccent),
          if (_busy != null)
            Padding(padding: const EdgeInsets.all(8), child: Text('$_busy (${widget.link.via})', style: const TextStyle(color: kMuted))),
          if (_err != null)
            Card(
              child: ListTile(
                leading: const Icon(Icons.error_outline, color: kBad),
                title: Text(_err!),
                subtitle: const Text(
                    'Датчик приймає з\'єднання, якщо в налаштуваннях «завжди», або 2 хв після ввімкнення / піднесення магніту.',
                    style: TextStyle(color: kMuted, fontSize: 12)),
                trailing: TextButton(
                    onPressed: () => _run('Підключаюся…', () async => _set(await widget.link.read())),
                    child: const Text('Ще раз')),
              ),
            ),
          if (s != null) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${info?['sensor'] ?? s.live['sensor'] ?? ''} · прошивка ${info?['fw'] ?? '1.0'}',
                      style: const TextStyle(color: kMuted, fontSize: 12)),
                  const SizedBox(height: 6),
                  Text(_brief({...widget.seen.vals, ...s.live}),
                      style: const TextStyle(fontSize: 16)),
                  Text(widget.seen.mac, style: const TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (c!.v2) ...[
                    const Padding(
                      padding: EdgeInsets.only(top: 8, bottom: 6),
                      child: Text('Режим роботи', style: TextStyle(fontWeight: FontWeight.w600)),
                    ),
                    Wrap(spacing: 6, runSpacing: 6, children: [
                      for (final p in tagProfiles)
                        ChoiceChip(
                          label: Text(p.name),
                          selected: c.profile == p.id,
                          onSelected: (_) => setState(() => c.applyProfile(p)),
                        ),
                    ]),
                    Padding(
                      padding: const EdgeInsets.only(top: 6, bottom: 4),
                      child: Text(
                        c.profile == 0
                            ? 'Свої налаштування (задані вручну нижче). Для довшої роботи від батареї виберіть '
                                '«Економний» або «Макс. автономність».'
                            : '${tagProfiles.firstWhere((p) => p.id == c.profile).about}. '
                                'Щоб застосувати, натисніть «Зберегти в датчик».',
                        style: const TextStyle(color: kMuted, fontSize: 12),
                      ),
                    ),
                  ],
                  if (c.v2)
                    TextField(
                      controller: _name,
                      maxLength: 11,
                      decoration: const InputDecoration(labelText: 'Назва мітки (латиницею, до 11 знаків)'),
                      onChanged: (v) => c.name = v,
                    )
                  else
                    const Text('Оновіть прошивку датчика до 1.2, щоб міняти назву й склад даних',
                        style: TextStyle(color: kWarn, fontSize: 12)),
                  _drop('Потужність передавача', c.txPower, txPowers, (v) => c.txPower = v),
                  _drop('Як часто слати пакет', c.advIntervalMs, const [
                    ('0.1 с', 100), ('0.25 с', 250), ('0.5 с', 500), ('1 с', 1000), ('2 с', 2000), ('5 с', 5000), ('10 с', 10000),
                  ], (v) => c.advIntervalMs = v),
                  _drop('Як часто міряти', c.measPeriodS, const [
                    ('10 с', 10), ('30 с', 30), ('1 хв', 60), ('2 хв', 120), ('5 хв', 300), ('10 хв', 600), ('30 хв', 1800), ('1 год', 3600),
                  ], (v) => c.measPeriodS = v),
                  _drop("З'єднання для налаштувань", c.connMode, const [
                    ('завжди', 1), ('лише після ввімкнення / магніту', 0),
                  ], (v) => c.connMode = v),
                  _drop('Світлодіод', c.ledMode, [
                    ('спалах при кожному вимірі', 1), ('лише при ввімкненні й магніті', 2),
                    if (s.fw >= 106) ...[('лише попередження (батарея, датчик)', 3), ('пульс кожні 5 с', 4)],
                    ('вимкнено', 0),
                  ], (v) => c.ledMode = v),
                  if (s.fw >= 106)
                    const Text(
                      'Попередження — подвійний спалах при вимірі, поки щось не так: низька напруга, датчик не '
                      'відповідає. Пульс показує, що мітка жива, але витрачає найбільше. «Знайти мітку» внизу '
                      'блимає 10 с у будь-якому режимі.',
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                  if (gas) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Газовий сенсор (нагрівач)'),
                      value: c.gasEnable == 1,
                      onChanged: (v) => setState(() {
                        c.gasEnable = v ? 1 : 0;
                        c.syncProfile();
                      }),
                    ),
                    _drop('Температура нагрівача', c.heaterTempC, const [
                      ('200 °C', 200), ('250 °C', 250), ('300 °C', 300), ('350 °C', 350), ('400 °C', 400),
                    ], (v) => c.heaterTempC = v),
                  ],
                ]),
              ),
            ),
            if (c.v2) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 16, 4, 6),
                child: Text('Що передавати', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
              Card(
                child: Column(children: [
                  for (final p in capParams)
                    if (s.availMask >> p.$1 & 1 == 1)
                      CheckboxListTile(
                        dense: true,
                        title: Text(p.$3),
                        value: c.sendMask >> p.$1 & 1 == 1,
                        onChanged: (v) => setState(() => c.sendMask = v == true
                            ? c.sendMask | (1 << p.$1)
                            : c.sendMask & ~(1 << p.$1)),
                      ),
                ]),
              ),
            ],
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 16, 4, 6),
              child: Text('Батарея', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
                child: Column(children: [
                  _drop('0 % — при напрузі', c.battMinMv, const [
                    ('2.0 В', 2000), ('2.2 В', 2200), ('2.4 В', 2400), ('2.7 В', 2700), ('3.0 В', 3000), ('3.3 В', 3300),
                  ], (v) => c.battMinMv = v),
                  _drop('100 % — при напрузі', c.battMaxMv, const [
                    ('3.0 В', 3000), ('3.2 В', 3200), ('3.3 В', 3300), ('3.6 В', 3600), ('4.2 В', 4200),
                  ], (v) => c.battMaxMv = v),
                  if (c.v2)
                    _drop('«Батарея розряджена» від', c.battLowPct, const [
                      ('5 %', 5), ('10 %', 10), ('15 %', 15), ('20 %', 20), ('30 %', 30),
                    ], (v) => c.battLowPct = v),
                ]),
              ),
            ),
            if (c.v3) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 16, 4, 6),
                child: Text('Живлення і сторож', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (s.pwr != null)
                      Text(
                        switch (s.pwr) {
                          'ok' => 'Живлення: норма',
                          'low' => 'Живлення: низька напруга — економія',
                          'crit' => 'Живлення: критично — мітка майже не працює',
                          _ => 'Живлення: ${s.pwr}',
                        },
                        style: TextStyle(color: s.pwr == 'ok' ? kGood : kWarn, fontWeight: FontWeight.w600),
                      ),
                    if (s.rst != null && s.rst!.length >= 4)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Останній перезапуск: ${resetNames[s.rst![0]] ?? s.rst![0]}. '
                          'Сторож: ${s.rst![1]}, збої: ${s.rst![2]}, просідання: ${s.rst![3]} (з останньої заміни батареї).',
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                      ),
                    for (final e in _events())
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(e, style: const TextStyle(fontSize: 12)),
                      ),
                    _drop('Економія, коли напруга нижче', c.vlowMv, [
                      ('вимкнено', 0),
                      for (var v = 2000; v <= 3300; v += 100) ('${(v / 1000).toStringAsFixed(1)} В', v),
                    ], (v) => c.vlowMv = v),
                    _drop('Критично, коли нижче', c.vcritMv, [
                      ('вимкнено', 0),
                      for (var v = 1800; v <= 2600; v += 50) ('${(v / 1000).toStringAsFixed(2)} В', v),
                    ], (v) => c.vcritMv = v),
                    for (final b in const [
                      (1, 'Економія: газ вимкнути'),
                      (2, 'Економія: вимірювати вчетверо рідше'),
                      (4, 'Економія: світлодіод вимкнути'),
                      (8, 'Економія: потужність до 0 дБм'),
                    ])
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(b.$2),
                        value: c.lowMode & b.$1 != 0,
                        onChanged: (v) => setState(() => c.lowMode = v == true ? c.lowMode | b.$1 : c.lowMode & ~b.$1),
                      ),
                    const Text(
                      'Критично: усе з економії, вимір раз на 10 хв і жодного запису в пам\'ять мітки, щоб не зіпсувати її '
                      'при слабкій батареї. Сторож перезапускає мітку, якщо вона зависла, а датчик — якщо перестав '
                      'відповідати; кожен такий випадок записується в журнал.',
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ]),
                ),
              ),
            ],
            if (s.log != null) ...[
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 16, 4, 6),
                child: Text('Журнал (логер)', style: TextStyle(fontWeight: FontWeight.w600)),
              ),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    _drop('Записувати в пам\'ять мітки', c.logPeriodMin, const [
                      ('вимкнено', 0), ('кожну хвилину', 1), ('кожні 5 хв', 5), ('кожні 10 хв', 10), ('кожні 15 хв', 15),
                      ('кожні 30 хв', 30), ('щогодини', 60), ('кожні 2 год', 120), ('кожні 4 год', 240),
                    ], (v) => c.logPeriodMin = v),
                    Text(
                      'Мітка зберігає виміри у flash навіть без зв\'язку і після заміни батареї: '
                      '${s.log!['n']} з ${s.log!['cap']} записів'
                      '${c.logPeriodMin > 0 ? ' (вистачить на ~${_span((s.log!['cap'] as num).toInt() * c.logPeriodMin)})' : ''}. '
                      'Станція сама забирає журнал, коли мітка знову на зв\'язку, і досилає пропущене на сервер.',
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ]),
                ),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              icon: const Icon(Icons.save_outlined),
              label: const Text('Зберегти в датчик'),
              onPressed: _busy != null
                  ? null
                  : () => _run('Записую…', () async => _set(await widget.link.write(c)), done: 'Збережено'),
            ),
            const SizedBox(height: 8),
            _fwCard(s),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (s.fw >= 106)
                OutlinedButton.icon(
                  icon: const Icon(Icons.flare, size: 18),
                  onPressed: _busy != null
                      ? null
                      : () => _run('Шукаю…', () => widget.link.command('identify'), done: 'Мітка блимає 10 с'),
                  label: const Text('Знайти мітку'),
                ),
              OutlinedButton(
                onPressed: _busy != null
                    ? null
                    : () => _run('Вимірюю…', () async {
                          await widget.link.command('measure');
                          await Future.delayed(const Duration(seconds: 2));
                          _set(await widget.link.read());
                        }),
                child: const Text('Виміряти зараз'),
              ),
              OutlinedButton(
                onPressed: _busy != null
                    ? null
                    : () => _run('Скидаю…', () async {
                          await widget.link.command('defaults');
                          await Future.delayed(const Duration(seconds: 2));
                          _set(await widget.link.read());
                        }, done: 'Заводські налаштування'),
                child: const Text('Заводські налаштування'),
              ),
              OutlinedButton(
                onPressed: _busy != null
                    ? null
                    : () => _run('Перезапускаю…', () => widget.link.command('reboot'), done: 'Датчик перезапускається'),
                child: const Text('Перезапустити'),
              ),
              if (c.v3)
                OutlinedButton(
                  onPressed: _busy != null
                      ? null
                      : () => _run('Перевіряю сторож…', () => widget.link.command('test_wdg'),
                          done: 'Мітка навмисно зависла: сторож перезапустить її за 30 с'),
                  child: const Text('Перевірити сторож'),
                ),
            ]),
          ],
        ],
      ),
    );
  }
}

String _span(int minutes) {
  if (minutes < 60 * 48) return '${(minutes / 60).round()} год';
  if (minutes < 60 * 24 * 60) return '${(minutes / 1440).round()} дн';
  return '${(minutes / 43200).round()} міс';
}

/// Якість сигналу BLE за RSSI (дБм).
String rssiWord(int rssi) => rssi >= -60
    ? 'відмінний'
    : rssi >= -70
        ? 'добрий'
        : rssi >= -80
            ? 'середній'
            : rssi >= -90
                ? 'слабкий'
                : 'дуже слабкий';

/// Чотири стовпчики сигналу, як на телефоні; null — сигналу немає.
class SignalBars extends StatelessWidget {
  const SignalBars(this.rssi, {super.key});
  final int? rssi;

  @override
  Widget build(BuildContext context) {
    final r = rssi;
    final lv = r == null ? 0 : r >= -60 ? 4 : r >= -70 ? 3 : r >= -80 ? 2 : r >= -90 ? 1 : 0;
    final col = lv >= 3 ? kGood : lv == 2 ? kWarn : Colors.redAccent;
    return Tooltip(
      message: r == null ? 'немає сигналу' : '$r дБм · ${rssiWord(r)}',
      child: Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < 4; i++)
          Container(
            width: 4,
            height: 5.0 + i * 4,
            margin: const EdgeInsets.only(left: 2),
            decoration: BoxDecoration(
              color: i < lv ? col : kMuted.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
      ]),
    );
  }
}
