import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/air_sensor.dart';
import '../services/tag_store.dart';
import '../station.dart';
import 'batt_calc_page.dart';
import 'common.dart';
import 'sensor_help_page.dart';
import 'tags_ui.dart';

/// «Мітки»: прив'язані до станції мітки (згруповані за кімнатами, зі станом зв'язку станції і телефона),
/// нові мітки поруч і пошук, прив'язка з вибором кімнати й типу. Шукають телефон і станція разом.
/// Концепція — docs/TAGS.md, протокол — docs/PROTOCOL.md §7.
class ExtSensorPage extends StatefulWidget {
  const ExtSensorPage({super.key, required this.station, this.scanner});
  final Station station;

  /// Пошук телефоном (у тестах — свій).
  final AirSensorScanner? scanner;

  /// Сторінка однієї прив'язаної мітки (дані, сигнал, налаштування, журнал) — через станцію.
  /// Для карток міток на Головній: `ExtSensorPage.openTag(context, station, mac)`.
  /// Шлях вибирається кращий: телефон, якщо він недавно чув мітку (з запасом на рідкі пакети) і сигнал у нього
  /// не гірший, ніж у станції; інакше — станція. Не вийде одним шляхом — сторінка сама пробує інший.
  static Future<void> openTag(BuildContext context, Station station, String mac) {
    final m = mac.toUpperCase();
    final h = TagStore.heard.value[m];
    final v = TagStore.view(station, m);
    final link = phoneFirst(h, v, station) ? AirSensorBle(h!.device!) : AirSensorViaStation(station, m);
    final phone = link is AirSensorBle;
    return Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => _SensorDetail(
            seen: phone ? h! : (SensorSeen(m)..airsensor = true), link: link, station: station)));
  }

  /// Телефон недавно чув мітку (10 хв: пакети бувають і раз на кілька хвилин) і чує її не гірше за станцію.
  static bool phoneFirst(SensorSeen? h, TagView? v, Station station) {
    if (h?.device == null || DateTime.now().difference(h!.seen) > const Duration(minutes: 10)) return false;
    final stationUp = station.connected && !station.offline && !station.stationOffline;
    if (!stationUp || v?.via != 'через станцію') return true;
    return h.rssi == null || v?.rssi == null || h.rssi! >= v!.rssi! - 3;
  }

  /// «Де ця мітка?» — кімната й тип мітки, той самий вибір, що на Головній і сторінці мітки
  /// (tags_ui.editTagPlaceOf): зберігається завжди — на телефоні одразу, прив'язана мітка ще й на станції
  /// (op `ext_meta`); станції немає на зв'язку чи вона не прийняла — зміна чекає в черзі з позначкою
  /// «чекає на станцію» і дійде сама. true — місце вибрали.
  static Future<bool> editPurpose(BuildContext context, Station station, String mac) =>
      editTagPlaceOf(context, station, mac);

  @override
  State<ExtSensorPage> createState() => _ExtSensorPageState();
}

Map<String, dynamic>? _extOf(Station st, String mac) {
  final l = st.state?['ext'];
  if (l is! List) return null;
  final m = mac.toUpperCase();
  for (final e in l) {
    if (e is Map && '${e['mac']}'.toUpperCase() == m) return Map<String, dynamic>.from(e);
  }
  return null;
}

String _kindName(String? k) => tagKinds.where((e) => e.$1 == k).map((e) => e.$2).firstOrNull ?? 'У кімнаті';

IconData _kindIcon(String? k) => switch (k) {
      'outdoor' => Icons.park_outlined,
      'carry' => Icons.key_outlined,
      _ => Icons.meeting_room_outlined,
    };

String _ago(int s) {
  if (s < 90) return '$s с';
  if (s < 3600) return '${s ~/ 60} хв';
  if (s < 86400) return '${s ~/ 3600} год';
  return '${s ~/ 86400} дн';
}

int get _unixNow => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Стан зв'язку станції з міткою (state.ext[].link, станція ≥ 7.01; старіша — за віком даних, так само,
/// як на картках міток: 3 / 10 пропущених пакетів).
String _linkOf(Map<String, dynamic> b) {
  final l = b['link'];
  if (l is String) return l;
  final age = (b['age'] as num?)?.toInt();
  if (age == null) return 'none';
  final adv = ((b['cfg'] as Map?)?['adv_interval_ms'] as num?)?.toDouble();
  final p = (b['pkt_s'] as num?)?.toDouble() ?? (adv == null ? null : adv / 1000);
  return TagView.linkOf(age, TagView.limitsFor(p, station: true));
}

/// Кімната для групування: зі станції (≥ 7.01); старіша станція кімнат не знає — тоді та, що на телефоні.
String _roomOf(Map<String, dynamic> b) {
  if (b.containsKey('kind')) return tagRoomLabel(b);
  final g = TagStore.byMac('${b['mac']}')?.group ?? '';
  return g.isNotEmpty ? g : tagRoomLabel(b);
}

/// (короткий напис, колір) для позначки стану.
(String, Color) _linkChip(String link, String? kind) => switch (link) {
      'ok' => ('на зв\'язку', kGood),
      'gaps' => ('пропуски', kWarn),
      'lost' => kind == 'carry' ? ('не поруч', kMuted) : ('немає зв\'язку', kBad),
      _ => ('ще не чула', kMuted),
    };

class _ExtSensorPageState extends State<ExtSensorPage> {
  late final AirSensorScanner _phone = widget.scanner ?? AirSensorScanner();
  List<SensorSeen> _stationFound = [];
  Timer? _poll, _tick;
  String? _msg, _stMsg;
  bool _busy = false, _phoneOn = false;
  DateTime _phoneSince = DateTime.now();

  Station get st => widget.station;
  String get _extMac => (st.settings['ext_mac'] ?? '').toUpperCase();

  /// Прив'язані до станції мітки (state.ext): ext_mac — «Надворі», далі інші.
  List<Map<String, dynamic>> get _bound {
    final l = st.state?['ext'];
    if (l is List) return [for (final e in l) if (e is Map) Map<String, dynamic>.from(e)];
    return _extMac.isEmpty ? [] : [{'mac': _extMac, 'outdoor': true}];
  }

  Set<String> get _boundMacs => {for (final b in _bound) '${b['mac']}'.toUpperCase()};

  @override
  void initState() {
    super.initState();
    PhoneSeen.load().then((_) => mounted ? setState(() {}) : null);
    // спільний пошук телефона: що чує сторінка, те саме бачать картки й сторінка мітки
    TagStore.listen().whenComplete(() => mounted ? _start() : null);
    _tick = Timer.periodic(const Duration(seconds: 2), (_) => mounted ? setState(() {}) : null);
    st.addListener(_onStation);
  }

  void _onStation() => mounted ? setState(() {}) : null;

  @override
  void dispose() {
    st.removeListener(_onStation);
    _poll?.cancel();
    _tick?.cancel();
    _phone.stop().whenComplete(TagStore.unlisten);
    PhoneSeen.save();
    super.dispose();
  }

  /// Шукають обидва: телефон (поруч з ним) і станція (поруч з нею, коли на зв'язку).
  Future<void> _start() async {
    _poll?.cancel();
    setState(() => _msg = _stMsg = null);
    try {
      _phoneSince = DateTime.now();
      await _phone.start(() {
        if (mounted) setState(() {});
      }, join: true);
      _phoneOn = true;
    } catch (e) {
      _phoneOn = false;
      if (mounted) setState(() => _msg = 'Телефон не може шукати: увімкніть Bluetooth і дозвіл «Пристрої поблизу»');
    }
    if (!st.connected) return;
    var busy = false; // запит іще йде (повільна хмара) — не накладати новий
    Future<void> tick() async {
      if (busy) return;
      busy = true;
      try {
        final l = await stationScan(st);
        if (mounted) {
          setState(() {
            _stationFound = l;
            _stMsg = null;
          });
        }
      } catch (e) {
        final old = '$e'.contains('unknown_op');
        if (mounted) {
          // зв'язок зі станцією на мить пропав (хмара перепідключається) — без сирої помилки, пробуємо далі
          setState(() => _stMsg = old
              ? 'Станцію треба оновити — ця версія не вміє шукати мітки'
              : 'Станція зараз не відповідає — пробую ще');
        }
        if (old) _poll?.cancel();
      } finally {
        busy = false;
      }
    }

    await tick();
    _poll = Timer.periodic(const Duration(seconds: 3), (_) => tick());
  }

  /// Нові мітки й датчики поруч (не прив'язані): що чує телефон і що чує станція, разом.
  List<(SensorSeen, bool, bool)> get _nearby {
    final out = <String, (SensorSeen, bool, bool)>{};
    final now = DateTime.now();
    for (final s in _phone.found.values) {
      if (now.difference(s.seen).inSeconds < 120) out[s.mac] = (s, true, false);
    }
    for (final s in _stationFound) {
      final p = out[s.mac];
      out[s.mac] = p == null ? (s, false, true) : (p.$1, true, true);
    }
    final l = out.values.where((e) => !_boundMacs.contains(e.$1.mac)).toList()
      ..sort((a, b) => (b.$1.rssi ?? -200) - (a.$1.rssi ?? -200));
    return l;
  }

  /// ext_bind / ext_unbind (станція ≥ цієї версії); старіша станція — лише одна мітка через ext_mac.
  Future<void> _bindOp(String op, String mac, {bool outdoor = false}) async {
    setState(() => _busy = true);
    String? msg;
    var askPurpose = false;
    try {
      final first = _boundMacs.isEmpty;
      final r = await st.request(op, {'mac': mac, if (outdoor) 'outdoor': true});
      st.settings['ext_mac'] = '${r['ext_mac'] ?? ''}';
      if (op == 'ext_bind' && (outdoor || first)) await st.saveSettings({'outdoor_src': 'ble'});
      await st.refreshAll();
      if (op == 'ext_unbind') {
        msg = 'Відв\'язано';
      } else if (outdoor) {
        msg = 'Ця мітка тепер «Надворі»';
      } else {
        askPurpose = _extOf(st, mac)?.containsKey('kind') == true; // станція ≥ 7.01
        msg = askPurpose ? null : 'Прив\'язано до станції';
      }
    } catch (e) {
      if ('$e'.contains('unknown_op')) {
        final ok = await st.saveSettings(op == 'ext_unbind' ? {'ext_mac': ''} : {'ext_mac': mac, 'outdoor_src': 'ble'});
        msg = ok ? 'Збережено (станція підтримує лише одну мітку — оновіть її)' : (st.error ?? 'Не вдалося');
      } else {
        msg = '$e'.replaceFirst('Exception: ', '');
      }
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (msg != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    if (askPurpose) await ExtSensorPage.editPurpose(context, st, mac);
  }

  void _open(SensorSeen s, {bool forceStation = false}) {
    final AirSensorLink link =
        (forceStation || s.device == null) ? AirSensorViaStation(st, s.mac) : AirSensorBle(s.device!);
    _poll?.cancel();
    _phone.stop();
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => _SensorDetail(seen: s, link: link, station: st.connected ? st : null)))
        .then((_) => mounted ? _start() : null);
  }

  void _openBound(Map<String, dynamic> b) {
    final mac = '${b['mac']}'.toUpperCase();
    final ph = _phone.found[mac] ?? TagStore.heard.value[mac];
    // прив'язана мітка — налаштування через станцію: вона сама з'єднується з міткою (телефон поруч не потрібен,
    // її збір даних не переривається); напряму телефоном — лише коли станції немає на зв'язку
    final viaStation = st.connected && !st.offline && !st.stationOffline;
    _open(ph ?? (SensorSeen(mac)..airsensor = true), forceStation: viaStation);
  }

  /// «Телефон: поруч · −66 дБм» / «пропуски · чув 2 хв тому» / «чув 3 год тому» / «не чує» —
  /// за тими самими правилами, що й картки міток і сторінка мітки.
  (String, Color)? _phoneLine(String mac) {
    final now = DateTime.now();
    final h = TagStore.phoneHearing(mac) ?? TagStore.hearingOf(_phone.found[mac]);
    if (h != null) {
      final sig = h.$3 != null ? ' · ${h.$3} дБм' : '';
      return h.$1 == 'ok' ? ('поруч$sig', kGood) : ('пропуски · чув ${_ago(h.$2)} тому$sig', kWarn);
    }
    final last = PhoneSeen.of(mac);
    if (last != null) return ('чув ${_ago(_unixNow - last.$1)} тому', kMuted);
    if (!_phoneOn) return null;
    return now.difference(_phoneSince).inSeconds < 15 ? ('шукає…', kMuted) : ('не чує', kMuted);
  }

  (String, Color) _stationLine(Map<String, dynamic> b) {
    final link = _linkOf(b);
    final age = (b['age'] as num?)?.toInt();
    final rssi = (b['rssi'] as num?)?.toInt();
    final sig = rssi != null && (link == 'ok' || link == 'gaps') ? ' · $rssi дБм' : '';
    return switch (link) {
      'ok' => ('на зв\'язку$sig', kGood),
      'gaps' => ('пропуски: ${b['miss'] ?? '?'} пак.$sig', kWarn),
      'lost' => b['kind'] == 'carry'
          ? ('не поруч, була ${_ago(age ?? 0)} тому', kMuted)
          : ('немає зв\'язку ${_ago(age ?? 0)}', kBad),
      _ => ('ще не чула', kMuted),
    };
  }

  Widget _section(String text, {Widget? trailing, IconData? icon}) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
        child: Row(children: [
          if (icon != null) ...[Icon(icon, size: 18, color: kMuted), const SizedBox(width: 6)],
          Expanded(child: Text(text, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
          ?trailing,
        ]),
      );

  Widget _valueChips(Map<String, dynamic> v, {bool stale = false}) {
    final items = [
      for (final k in ['temperature', 'humidity', 'pressure', 'co2', 'iaq', 'eco2', 'gas_resistance', 'battery'])
        if (v[k] != null) _fmt(k, v[k]),
      if (v['iaq_cal'] != null) 'IAQ калібрується ${v['iaq_cal']}%' else if (v['iaq'] == null && v['iaq_acc'] == 0) 'IAQ калібрується',
      if (v['battery_low'] == 1) '⚠ батарея',
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 6, runSpacing: 6, children: [
      for (final t in items)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: (stale ? kMuted : kAccent).withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(t,
              style: TextStyle(
                  fontSize: 13,
                  color: t.startsWith('⚠') ? kBad : (stale ? kMuted : null),
                  fontWeight: FontWeight.w500)),
        ),
    ]);
  }

  Widget _src(IconData icon, String who, (String, Color) l) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 14, color: kMuted),
        const SizedBox(width: 4),
        Flexible(
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: '$who: ', style: const TextStyle(color: kMuted)),
              TextSpan(text: l.$1, style: TextStyle(color: l.$2)),
            ]),
            style: const TextStyle(fontSize: 12),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ]);

  Widget _boundCard(Map<String, dynamic> b) {
    final mac = '${b['mac']}'.toUpperCase();
    final link = _linkOf(b);
    final kind = b['kind'] as String? ?? (b['outdoor'] == true ? 'outdoor' : 'room');
    final stale = link == 'lost' || link == 'none';
    final chip = _linkChip(link, kind);
    final name = '${b['name'] ?? ''}'.isNotEmpty ? '${b['name']}' : 'Мітка ${mac.replaceAll(':', '').substring(8)}';
    // датчик на мітці замінили, а станція ще пам'ятає старий і його значення — головніший самоопис, який чув телефон
    final sensor = TagStore.sensorNow(mac) ?? b['sensor'];
    final swap = TagStore.swapOf(mac);
    final sub = [
      if (b['outdoor'] == true) 'картка «Надворі»',
      if (sensor != null) '$sensor',
      mac.substring(12),
    ].join(' · ');
    final ph = _phoneLine(mac);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openBound(b),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: chip.$2.withValues(alpha: 0.15),
                child: Icon(_kindIcon(kind), size: 20, color: chip.$2),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
                  Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  border: Border.all(color: chip.$2.withValues(alpha: 0.7)),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Text(chip.$1, style: TextStyle(color: chip.$2, fontSize: 11)),
              ),
              PopupMenuButton<String>(
                enabled: !_busy,
                tooltip: 'Дії',
                onSelected: (v) => switch (v) {
                  'meta' => ExtSensorPage.editPurpose(context, st, mac),
                  'main' => _bindOp('ext_bind', mac, outdoor: true),
                  _ => _bindOp('ext_unbind', mac),
                },
                itemBuilder: (_) => [
                  if (b.containsKey('kind')) const PopupMenuItem(value: 'meta', child: Text('Кімната і тип…')),
                  if (b['outdoor'] != true) const PopupMenuItem(value: 'main', child: Text('Показувати в картці «Надворі»')),
                  const PopupMenuItem(value: 'unbind', child: Text('Відв\'язати від станції')),
                ],
              ),
            ]),
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 8, 0),
              child: _valueChips(TagStore.trimToTag(mac, Map<String, dynamic>.from((b['vals'] as Map?) ?? {})), stale: stale),
            ),
            if (swap != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 6, 8, 0),
                child: Row(children: [
                  const Icon(Icons.swap_horiz, size: 16, color: kAccent),
                  const SizedBox(width: 6),
                  Expanded(child: Text('Датчик замінено: ${swap.from} → ${swap.to}', style: const TextStyle(fontSize: 12))),
                ]),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 8, 8, 0),
              child: Wrap(spacing: 14, runSpacing: 4, children: [
                _src(Icons.router_outlined, 'Станція', _stationLine(b)),
                if (ph != null) _src(Icons.smartphone, 'Телефон', ph),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _nearCard((SensorSeen, bool, bool) e) {
    final (s, byPhone, byStation) = e;
    final who = [if (byPhone) 'телефон', if (byStation) 'станція'].join(' і ');
    final sensor = s.vals['sensor'];
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: s.airsensor && (s.device != null || st.connected) ? () => _open(s, forceStation: s.device == null) : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: kAccent.withValues(alpha: 0.12),
                child: Icon(s.airsensor ? Icons.sensors : Icons.bluetooth, size: 20, color: kAccent),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(s.name.isNotEmpty ? s.name : s.mac,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text([if (sensor != null) '$sensor', s.mac.substring(12)].join(' · '),
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
              SignalBars(s.rssi),
              if (st.connected && s.airsensor) ...[
                const SizedBox(width: 6),
                FilledButton.tonal(
                  style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 12)),
                  onPressed: _busy ? null : () => _bindOp('ext_bind', s.mac),
                  child: const Text('Прив\'язати'),
                ),
              ],
            ]),
            if (s.vals.isNotEmpty)
              Padding(padding: const EdgeInsets.only(top: 8), child: _valueChips(s.vals)),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Чує $who${s.rssi != null ? ' · ${s.rssi} дБм, ${rssiWord(s.rssi!)}' : ''}',
                  style: const TextStyle(color: kMuted, fontSize: 12)),
            ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bound = _bound
      ..sort((a, b) {
        int ko(Map t) => switch (t['kind'] ?? (t['outdoor'] == true ? 'outdoor' : 'room')) {
              'outdoor' => 0,
              'carry' => 2,
              _ => 1,
            };
        final k = ko(a) - ko(b);
        if (k != 0) return k;
        return _roomOf(a).toLowerCase().compareTo(_roomOf(b).toLowerCase());
      });
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final b in bound) {
      groups.putIfAbsent(_roomOf(b), () => []).add(b);
    }
    final near = _nearby;
    final tags = near.where((e) => e.$1.airsensor).toList();
    final other = near.where((e) => !e.$1.airsensor).toList();
    final searching = [if (_phoneOn) 'телефон', if (st.connected && _stMsg == null) 'станція'];
    return Scaffold(
      appBar: AppBar(title: const Text('Мітки'), actions: [
        IconButton(
          tooltip: 'Шукати знову',
          icon: const Icon(Icons.refresh),
          onPressed: _start,
        ),
        IconButton(
          tooltip: 'Які бувають сенсори',
          icon: const Icon(Icons.help_outline),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SensorHelpPage())),
        ),
      ]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
        children: [
          if (_msg != null) _note(Icons.bluetooth_disabled, _msg!, kWarn),
          if (_stMsg != null) _note(Icons.router_outlined, _stMsg!, kWarn),
          if (st.connected) ...[
            _section('На станції · ${bound.length}', icon: Icons.router_outlined),
            if (bound.isEmpty)
              _note(Icons.link_off, 'Жодної мітки. Знайдіть нову нижче і натисніть «Прив\'язати»: перша стає «Надворі».',
                  kMuted),
            for (final g in groups.entries) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
                child: Row(children: [
                  Icon(_kindIcon(g.value.first['kind'] as String?), size: 16, color: kAccent),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(g.key, maxLines: 1, overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: kAccent, fontWeight: FontWeight.w600)),
                  ),
                  if (g.value.length > 1) Text('${g.value.length}', style: const TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
              for (final b in g.value) _boundCard(b),
            ],
          ],
          _section(st.connected ? 'Нові поруч' : 'Мітки поруч',
              icon: Icons.radar,
              trailing: searching.isEmpty
                  ? null
                  : Row(mainAxisSize: MainAxisSize.min, children: [
                      const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.6)),
                      const SizedBox(width: 6),
                      Text('шукає ${searching.join(' і ')}', style: const TextStyle(color: kMuted, fontSize: 12)),
                    ])),
          if (tags.isEmpty)
            _note(Icons.sensors, 'Нових міток поруч не видно. Піднесіть мітку ближче до телефона або станції; '
                'якщо вона спить у режимі «Макс. автономність», пакет приходить раз на 10 с.', kMuted),
          for (final e in tags) _nearCard(e),
          if (other.isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: const EdgeInsets.symmetric(horizontal: 4),
                title: Text('Інші Bluetooth-датчики · ${other.length}', style: const TextStyle(fontSize: 14)),
                subtitle: const Text('BTHome-датчики інших виробників: лише показ даних',
                    style: TextStyle(color: kMuted, fontSize: 12)),
                children: [for (final e in other) _nearCard(e)],
              ),
            ),
        ],
      ),
    );
  }

  Widget _note(IconData icon, String text, Color c) => Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, size: 18, color: c),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: TextStyle(color: c == kMuted ? kMuted : null, fontSize: 13))),
          ]),
        ),
      );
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
    'iaq' => 'IAQ ${v.toInt()} · ${iaqWord(v)}',
    'eco2' => 'eCO₂ ~${v.toInt()} ppm',
    _ => '$v',
  };
}

String _brief(Map<String, dynamic> v) => [
      for (final k in ['temperature', 'humidity', 'pressure', 'battery', 'voltage', 'iaq', 'eco2', 'gas_resistance', 'co2'])
        if (v[k] != null) _fmt(k, v[k]),
      if (v['battery_low'] == 1) '⚠ батарея розряджена',
    ].join(' · ');

class _SensorDetail extends StatefulWidget {
  const _SensorDetail({required this.seen, required this.link, this.station});
  final SensorSeen seen;
  final AirSensorLink link;

  /// Станція, до якої мітка може бути прив'язана: зв'язок станції, кімната й тип.
  final Station? station;

  @override
  State<_SensorDetail> createState() => _SensorDetailState();
}

class _SensorDetailState extends State<_SensorDetail> {
  SensorState? _s;
  SensorCfg? _edit;
  String? _err;
  String? _busy = 'Підключаюся…';
  final _name = TextEditingController();
  late AirSensorLink _link = widget.link;
  int _gen = 0; // спроба підключення: результат старої після перемикання шляху не потрібен

  @override
  void initState() {
    super.initState();
    _connect();
    TagFw.refresh().then((_) => mounted ? setState(() {}) : null); // новіша прошивка мітки на GitHub
  }

  @override
  void dispose() {
    _link.close();
    _name.dispose();
    super.dispose();
  }

  /// Підключитися поточним шляхом; не вийшло — один раз іншим (телефон ↔ станція).
  Future<void> _connect({bool fallback = true}) async {
    final g = ++_gen;
    setState(() {
      _busy = 'Підключаюся…';
      _err = null;
    });
    try {
      final st = await _link.read();
      if (g != _gen || !mounted) return;
      _set(st);
      setState(() => _busy = null);
    } catch (e) {
      if (g != _gen || !mounted) return;
      if (fallback && _altAvailable) {
        await _switchLink();
        return;
      }
      setState(() {
        _err = '$e'.replaceFirst('Exception: ', '');
        _busy = null;
      });
    }
  }

  /// Іншим шляхом можна: зараз через станцію, а телефон чув мітку; або напряму, а станція на зв'язку.
  bool get _altAvailable {
    final l = _link;
    if (l is AirSensorViaStation) {
      return widget.seen.device != null || TagStore.heard.value[widget.seen.mac.toUpperCase()]?.device != null;
    }
    final st = widget.station;
    return st != null && st.connected && !st.offline && !st.stationOffline;
  }

  Future<void> _switchLink() async {
    final old = _link;
    final g = ++_gen;
    if (old is AirSensorViaStation) {
      setState(() => _busy = 'Шукаю мітку поруч з телефоном…');
      final dev = widget.seen.device ??
          TagStore.heard.value[widget.seen.mac.toUpperCase()]?.device ??
          await AirSensorBle.findNearby(widget.seen.mac);
      if (g != _gen || !mounted) return;
      if (dev == null) {
        setState(() {
          _busy = null;
          _err = 'Телефон зараз не чує мітку';
        });
        return;
      }
      _link = AirSensorBle(dev);
    } else {
      _link = AirSensorViaStation(widget.station!, widget.seen.mac.toUpperCase());
    }
    old.close();
    await _connect(fallback: false);
  }

  void _set(SensorState s) {
    _s = s;
    TagCfgCache.put(widget.seen.mac, s.cfg.toJson()); // прогноз батарейки на сторінці мітки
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
    final l = _link;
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
    final l = _link;
    if (l is! AirSensorViaStation) return TagFw.latest.value;
    final ext = l.station.state?['ext'];
    if (ext is! List) return null;
    final t = ext.whereType<Map>().where((e) => '${e['mac']}'.toUpperCase() == l.mac.toUpperCase()).firstOrNull;
    return t?['fw_avail'] as String?;
  }

  Widget _fwCard(SensorState s) {
    var avail = _fwAvail();
    // станція ще зі старим образом (не оновлена), а в додатку новіша — оновити напряму з телефона
    final viaPhone = _link is AirSensorViaStation &&
        fwNum(TagFw.latest.value) > s.fw &&
        (avail == null || fwNum(TagFw.latest.value) > fwNum(avail));
    if (viaPhone) avail = TagFw.latest.value;
    final newer = avail != null && fwNum(avail) > s.fw;
    final cur = '${s.info?['fw'] ?? '?'}';
    final String note;
    if (!newer) {
      note = 'Прошивка $cur — остання.';
    } else if (s.fw < tagFwOtaMin) {
      note = 'Прошивка $cur, є $avail. Оновлення по Bluetooth працює з прошивки 1.9: її один раз ставлять кабелем (ST-Link).';
    } else {
      note = 'Прошивка $cur, є нова $avail. Оновлення займає до хвилини, журнал і налаштування мітки лишаються. '
          '${viaPhone ? 'Станція ще не має цієї версії, тож оновлює телефон: тримайте його поруч з міткою.' : 'Тримайте ${_link is AirSensorViaStation ? 'станцію' : 'телефон'} поруч з міткою.'}';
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
              onPressed: _busy != null ? null : () => _updateFw(avail!, viaPhone: viaPhone),
            ),
          ],
        ]),
      ),
    );
  }

  /// Тип батарейки, витрачений заряд, середній струм і прогноз; «Нова батарейка» (прошивка ≥ 2.2).
  List<Widget> _battType(SensorState s, SensorCfg c) {
    final b = s.batt;
    final t = battTypes.where((x) => x.$1 == c.battType).firstOrNull;
    final pct = widget.seen.vals['battery'];
    return [
      _drop('Батарейка', c.battType, [for (final x in battTypes) (x.$2, x.$1)], (v) => c.battType = v),
      if (t != null)
        Align(
          alignment: Alignment.centerLeft,
          child: Text(t.$3, style: const TextStyle(color: kMuted, fontSize: 12)),
        ),
      if (b != null && b.type > 0 && b.type == c.battType)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              [
                if (pct != null) 'Заряд $pct %',
                'витрачено ${b.usedMah.toStringAsFixed(b.usedMah < 10 ? 2 : 1)} з ${b.capMah} мА·год',
                if (b.avgUa > 0) 'середній струм ${b.avgUa.toStringAsFixed(1)} мкА',
                if (b.left != null) 'вистачить ще ${b.left}' else 'прогноз — після першої години роботи',
              ].join(' · '),
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ),
      if (b != null && b.type > 0 && b.type == c.battType)
        const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text('Витрату мітка рахує за оцінкою струмів, тож прогноз поки приблизний.',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ),
        ),
      if (b != null && b.type > 0)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            icon: const Icon(Icons.battery_charging_full, size: 18),
            label: const Text('Нова батарейка'),
            onPressed: _busy != null ? null : _battNew,
          ),
        ),
    ];
  }

  /// Батарейка нагорі сторінки: заряд і прогноз, або підказка вибрати тип (прошивка ≥ 2.2).
  Widget? _battSummary(SensorState s, SensorCfg c) {
    if (!c.v3) return null;
    final v = s.live['voltage'];
    // з налаштуваннями на екрані, ще не збереженими: змініть будь-яке з тих, що впливають на струм, —
    // прогноз за моделлю зміниться одразу; поки нічого не змінено, показуємо прогноз самої мітки
    final o = s.cfg;
    final same = c.battType == (s.batt?.type ?? -1) && o.measPeriodS == c.measPeriodS &&
        o.advIntervalMs == c.advIntervalMs && o.txPower == c.txPower && o.ledMode == c.ledMode &&
        o.gasEnable == c.gasEnable && o.heaterTempC == c.heaterTempC && o.logPeriodMin == c.logPeriodMin;
    final e = BattEstimate.of(
      batt: s.info?['batt'] is Map ? s.info!['batt'] as Map : null,
      own: same,
      cfg: c.toJson(),
      sensor: '${s.info?['sensor'] ?? s.live['sensor'] ?? ''}',
      fw: s.fw,
      pct: widget.seen.vals['battery'],
      mv: v is num ? (v < 10 ? v * 1000 : v) : null,
    );
    return Card(
      child: ListTile(
        leading: Icon(e.days >= 0 ? Icons.battery_std : Icons.battery_unknown),
        title: Text(e.line, style: const TextStyle(fontSize: 14)),
        subtitle: Text(
          [
            e.note,
            if (s.batt case final b? when b.type > 0)
              'Витрачено ${b.usedMah.toStringAsFixed(b.usedMah < 10 ? 2 : 1)} з ${b.capMah} мА·год.',
          ].join(' '),
          style: const TextStyle(color: kMuted, fontSize: 12),
        ),
      ),
    );
  }

  /// Калькулятор батарейки з налаштуваннями цієї мітки; запис — тим самим зв'язком, що й сторінка.
  void _openCalc(SensorState s, SensorCfg c) => Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => BattCalcPage(
          tag: s,
          start: c,
          tagName: c.name.isNotEmpty ? c.name : widget.seen.title,
          write: (cfg) async {
            final st = await _link.write(cfg);
            if (mounted) {
              setState(() {
                final rest = _edit; // інші ще не збережені правки на сторінці не губимо
                _set(st);
                if (rest != null) {
                  _edit = rest
                    ..measPeriodS = st.cfg.measPeriodS
                    ..advIntervalMs = st.cfg.advIntervalMs
                    ..txPower = st.cfg.txPower
                    ..gasEnable = st.cfg.gasEnable
                    ..heaterTempC = st.cfg.heaterTempC
                    ..ledMode = st.cfg.ledMode
                    ..logPeriodMin = st.cfg.logPeriodMin
                    ..profile = st.cfg.profile
                    ..battType = st.cfg.battType
                    ..battMinMv = st.cfg.battMinMv
                    ..battMaxMv = st.cfg.battMaxMv
                    ..vlowMv = st.cfg.vlowMv
                    ..vcritMv = st.cfg.vcritMv;
                  _name.text = rest.name;
                }
              });
            }
            return st;
          },
        ),
      ));

  /// Мітку вимикали з живлення, а ніхто ще не сказав, яка батарейка тепер (прошивка ≥ 2.3).
  Widget? _powerUpCard(SensorState s, SensorCfg c) {
    final b = s.batt;
    final pu = b?.powerUp;
    if (b == null || pu == null || b.type <= 0) return null;
    final v0 = pu.$1, v1 = pu.$2;
    String f(int mv) => (mv / 1000).toStringAsFixed(2).replaceAll('.', ',');
    final er = b.type == 4 || b.type == 5;
    final String hint;
    if (v1 <= 0) {
      hint = '';
    } else if (er) {
      hint = v1 < 3300
          ? 'Напруга ${f(v1)} В — батарейка майже розряджена.'
          : 'Напруга ${f(v1)} В. У ER14250 вона рівна майже до кінця, тож по ній не видно, нова батарейка чи ні.';
    } else if (v0 > 1 && v1 - v0 >= 150) {
      hint = 'Напруга виросла з ${f(v0)} до ${f(v1)} В — схоже, батарейка нова.';
    } else if (v0 > 1 && (v1 - v0).abs() < 80) {
      hint = 'Напруга та сама (${f(v1)} В) — схоже, поставили ту саму батарейку.';
    } else {
      hint = 'Напруга зараз ${f(v1)} В.';
    }
    return Card(
      color: kWarn.withValues(alpha: 0.10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Мітку вимикали з живлення. Яка батарейка в ній тепер?',
              style: TextStyle(fontWeight: FontWeight.w600)),
          if (hint.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(hint, style: const TextStyle(color: kMuted, fontSize: 12)),
            ),
          Wrap(spacing: 4, children: [
            TextButton(onPressed: _busy != null ? null : () => _battCmd('batt_new', 'Рахую з нової батарейки'),
                child: const Text('Нова')),
            TextButton(onPressed: _busy != null ? null : () => _battCmd('batt_same', 'Рахую далі'),
                child: const Text('Та сама')),
            TextButton(onPressed: _busy != null ? null : _battUsed, child: const Text('Інша, не нова…')),
          ]),
        ]),
      ),
    );
  }

  Future<void> _battCmd(String cmd, String done) => _run('Записую…', () async {
        await _link.command(cmd);
        await Future.delayed(const Duration(seconds: 2));
        _set(await _link.read());
      }, done: done);

  Future<void> _battUsed() async {
    final p = await showDialog<int>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('Скільки приблизно лишилось?'),
        children: [
          for (final v in const [90, 75, 50, 25, 10])
            SimpleDialogOption(onPressed: () => Navigator.pop(c, v), child: Text('$v %')),
        ],
      ),
    );
    if (p == null || !mounted) return;
    await _battCmd('batt_left_$p', 'Записано: лишилось близько $p %');
  }

  Future<void> _battNew() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Поставили нову батарейку?'),
        content: const Text('Мітка почне рахувати витрачений заряд з нуля. Якщо поставили ту саму батарейку '
            'назад, не натискайте: мітка пам\'ятає, скільки з неї вже витрачено.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Так, нова')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _run('Записую…', () async {
      await _link.command('batt_new');
      await Future.delayed(const Duration(seconds: 2));
      _set(await _link.read());
    }, done: 'Лічильник батарейки скинуто');
  }

  Future<void> _updateFw(String to, {bool viaPhone = false}) async {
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
      var link = _link;
      if (viaPhone) {
        if (mounted) setState(() => _busy = 'Шукаю мітку поруч з телефоном…');
        final dev = widget.seen.device ?? await AirSensorBle.findNearby(widget.seen.mac);
        if (dev == null) throw Exception('Телефон не чує мітку: піднесіть його ближче і спробуйте ще раз');
        link = AirSensorBle(dev);
      }
      _set(await link.updateFirmware((phase, part) {
        if (mounted) setState(() => _busy = phase == 'Передаю' ? 'Передаю ${(part * 100).round()}%' : phase);
      }));
    }, done: 'Прошивку оновлено');
  }

  static String _hm(num ts) {
    final d = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
    String p(int v) => v.toString().padLeft(2, '0');
    return '${p(d.day)}.${p(d.month)} ${p(d.hour)}:${p(d.minute)}';
  }

  /// Назва зліва, вибір справа; довгі варіанти обрізаються «…», а не вилазять за екран.
  Widget _drop<T>(String title, T value, List<(String, T)> opts, void Function(T) on) {
    final has = opts.any((o) => o.$2 == value);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Expanded(flex: 5, child: Text(title)),
        const SizedBox(width: 10),
        Expanded(
          flex: 6,
          child: DropdownButton<T>(
            value: value,
            isExpanded: true,
            items: [
              if (!has) DropdownMenuItem(value: value, child: Text('$value', overflow: TextOverflow.ellipsis)),
              for (final o in opts)
                DropdownMenuItem(value: o.$2, child: Text(o.$1, maxLines: 2, overflow: TextOverflow.ellipsis)),
            ],
            selectedItemBuilder: (_) => [
              if (!has) Align(alignment: Alignment.centerLeft, child: Text('$value', overflow: TextOverflow.ellipsis)),
              for (final o in opts)
                Align(alignment: Alignment.centerLeft, child: Text(o.$1, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => v == null
                ? null
                : setState(() {
                    on(v);
                    _edit?.syncProfile();
                  }),
          ),
        ),
      ]),
    );
  }

  /// Зв'язок станції й телефона з міткою, кімната і тип (коли мітка прив'язана до станції).
  Widget? _purposeCard() {
    final st = widget.station;
    if (st == null) return null;
    final b = _extOf(st, widget.seen.mac);
    if (b == null) return null;
    final link = _linkOf(b), age = (b['age'] as num?)?.toInt() ?? 0;
    final kind = b['kind'] as String?;
    final stLine = switch (link) {
      'ok' => 'на зв\'язку${b['rssi'] != null ? ' · ${b['rssi']} дБм' : ''}',
      'gaps' => 'пропуски: ${b['miss'] ?? '?'} пакетів поспіль',
      'lost' => kind == 'carry' ? 'не поруч, була ${_ago(age)} тому' : 'немає зв\'язку ${_ago(age)}, дані застарілі',
      _ => 'ще не чула',
    };
    final ph = PhoneSeen.of(widget.seen.mac);
    final phLine = ph == null ? 'ще не чув' : (_unixNow - ph.$1 < 20 ? 'поруч' : 'чув ${_ago(_unixNow - ph.$1)} тому');
    final chip = _linkChip(link, kind);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(_kindIcon(kind), color: chip.$2),
            const SizedBox(width: 8),
            Expanded(
              child: Text(b.containsKey('kind') ? '${tagRoomLabel(b)} · ${_kindName(kind).toLowerCase()}' : 'Прив\'язана до станції',
                  style: const TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (b.containsKey('kind'))
              TextButton(
                onPressed: () async {
                  if (await ExtSensorPage.editPurpose(context, st, widget.seen.mac) && mounted) setState(() {});
                },
                child: const Text('Змінити'),
              ),
          ]),
          const SizedBox(height: 4),
          Text('Станція: $stLine', style: TextStyle(color: chip.$2 == kGood ? null : chip.$2, fontSize: 13)),
          Text('Телефон: $phLine', style: const TextStyle(color: kMuted, fontSize: 13)),
          if (b['chip_hint'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('Датчик не знайдено. ${b['chip_hint']}', style: const TextStyle(color: kWarn, fontSize: 13)),
            ),
          if (b['pkt_s'] != null)
            Text('Мітка шле пакет приблизно раз на ${b['pkt_s']} с; «пропуски» — 3 пропущені поспіль, '
                '«немає зв\'язку» — 10.', style: const TextStyle(color: kMuted, fontSize: 12)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = _s, c = _edit;
    final info = s?.info;
    final viaStation = _link is AirSensorViaStation;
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
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                Expanded(child: Text('$_busy (${_link.via})', style: const TextStyle(color: kMuted))),
                if (_busy == 'Підключаюся…' && _altAvailable)
                  TextButton(
                    onPressed: _switchLink,
                    child: Text(_link is AirSensorViaStation ? 'Через телефон' : 'Через станцію'),
                  ),
              ]),
            ),
          if (viaStation && _err == null)
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 0, 4, 10),
              child: Row(children: [
                Icon(Icons.router_outlined, size: 16, color: kMuted),
                SizedBox(width: 8),
                Expanded(
                  child: Text('Через станцію: вона сама з\'єднується з міткою, телефон поруч не потрібен.',
                      style: TextStyle(color: kMuted, fontSize: 12)),
                ),
              ]),
            ),
          if (_err != null)
            Card(
              child: Column(children: [
                ListTile(
                  leading: const Icon(Icons.error_outline, color: kBad),
                  title: Text(_err!),
                  subtitle: Text(
                      '${viaStation ? 'Станція не змогла з\'єднатися з міткою. ' : ''}'
                      'Датчик приймає з\'єднання, якщо в налаштуваннях «завжди», або 2 хв після ввімкнення / піднесення магніту.',
                      style: const TextStyle(color: kMuted, fontSize: 12)),
                  trailing: TextButton(onPressed: () => _connect(fallback: false), child: const Text('Ще раз')),
                ),
                if (_altAvailable)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: 8, bottom: 4),
                      child: TextButton.icon(
                        onPressed: _switchLink,
                        icon: Icon(viaStation ? Icons.smartphone : Icons.router, size: 18),
                        label: Text(viaStation ? 'Напряму з телефона' : 'Через станцію'),
                      ),
                    ),
                  ),
              ]),
            ),
          ?_purposeCard(),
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
            ?_powerUpCard(s, c!),
            ?_battSummary(s, c),
            if (s.fw >= 202)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.calculate_outlined, color: kAccent),
                  title: const Text('Калькулятор батарейки', style: TextStyle(fontSize: 14)),
                  subtitle: const Text('Скільки протримається, або які налаштування треба на 2 роки',
                      style: TextStyle(color: kMuted, fontSize: 12)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _busy != null ? null : () => _openCalc(s, c),
                ),
              ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 14, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (c.v2) ...[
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
                  if (s.fw >= 202) ..._battType(s, c),
                  if (s.fw < 202 || c.battType == 0)
                  _drop('0 % — при напрузі', c.battMinMv, const [
                    ('2.0 В', 2000), ('2.2 В', 2200), ('2.4 В', 2400), ('2.7 В', 2700), ('3.0 В', 3000), ('3.3 В', 3300),
                  ], (v) => c.battMinMv = v),
                  if (s.fw < 202 || c.battType == 0)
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
                  : () => _run('Записую…', () async => _set(await _link.write(c)), done: 'Збережено'),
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
                      : () => _run('Шукаю…', () => _link.command('identify'), done: 'Мітка блимає 10 с'),
                  label: const Text('Знайти мітку'),
                ),
              OutlinedButton(
                onPressed: _busy != null
                    ? null
                    : () => _run('Вимірюю…', () async {
                          await _link.command('measure');
                          await Future.delayed(const Duration(seconds: 2));
                          _set(await _link.read());
                        }),
                child: const Text('Виміряти зараз'),
              ),
              OutlinedButton(
                onPressed: _busy != null
                    ? null
                    : () => _run('Скидаю…', () async {
                          await _link.command('defaults');
                          await Future.delayed(const Duration(seconds: 2));
                          _set(await _link.read());
                        }, done: 'Заводські налаштування'),
                child: const Text('Заводські налаштування'),
              ),
              OutlinedButton(
                onPressed: _busy != null
                    ? null
                    : () => _run('Перезапускаю…', () => _link.command('reboot'), done: 'Датчик перезапускається'),
                child: const Text('Перезапустити'),
              ),
              if (c.v3)
                OutlinedButton(
                  onPressed: _busy != null
                      ? null
                      : () => _run('Перевіряю сторож…', () => _link.command('test_wdg'),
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
