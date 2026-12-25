import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/air_report.dart';
import '../services/alerts.dart';
import '../services/diary_health.dart';
import '../services/whereabouts.dart';
import '../station.dart';
import 'common.dart';
import 'whereabouts_page.dart';

const _levels = ['good', 'warn', 'bad'];
const _levelNames = ['добре', 'посередньо', 'погано'];
const _levelIcons = [Icons.check_circle, Icons.error, Icons.cancel];
const _levelColors = [kGood, kWarn, kBad];

/// Місця на смузі дня: сталі кольори за порядком появи (перевірені на темній картці), «не вдома» — своє.
const _placeColors = [Color(0xFF3987E5), Color(0xFFD95926), Color(0xFF9085E9), Color(0xFFC98500)];
const _awayColor = Color(0xFF199E70), _otherColor = Color(0xFF64748B), _none = Color(0xFF1E293B);

const _months = ['січень', 'лютий', 'березень', 'квітень', 'травень', 'червень', 'липень', 'серпень', 'вересень',
  'жовтень', 'листопад', 'грудень'];
const _monthsOf = ['січня', 'лютого', 'березня', 'квітня', 'травня', 'червня', 'липня', 'серпня', 'вересня',
  'жовтня', 'листопада', 'грудня'];
const _wd = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'нд'];

int _i(Object? v) => (v as num?)?.round() ?? 0;
String _n(Object? v, [int d = 0]) =>
    v is num ? v.toStringAsFixed(d).replaceAll('.', ',').replaceAll('-', '−') : '—';

/// «Звіти про повітря»: ранок (ніч, сон, порада, припущення) і скільки часу в якому повітрі — день, тиждень,
/// місяць, рік. Рахує сервер за записами «Де я».
class AirReportPage extends StatefulWidget {
  const AirReportPage({super.key, required this.station, this.initial});
  final Station station;

  /// morning | day | week | month | year (типово — до полудня ранковий, далі день).
  final String? initial;

  @override
  State<AirReportPage> createState() => _AirReportPageState();
}

class _AirReportPageState extends State<AirReportPage> {
  static const _tabs = [('morning', 'Ранок'), ('day', 'День'), ('week', 'Тиждень'), ('month', 'Місяць'), ('year', 'Рік')];
  late String _tab;
  DateTime _date = DateTime.now();
  Map<String, dynamic>? _r;
  String? _err;
  int _gen = 0;
  String? _gap; // чому немає сьогоднішнього сну
  bool _askBg = false; // годинник підключено, але у фоні його читати не можна

  @override
  void initState() {
    super.initState();
    final i = widget.initial;
    _tab = _tabs.any((t) => t.$1 == i) ? i! : (DateTime.now().hour < 12 ? 'morning' : 'day');
    _load();
  }

  Future<void> _load() async {
    final g = ++_gen;
    setState(() {
      _r = null;
      _err = null;
    });
    try {
      if (_tab == 'morning') {
        // додаток відкрито — тут сон прочитається і без дозволу на фон
        await DiaryHealth.sync(force: true, quick: true).timeout(const Duration(seconds: 15), onTimeout: () => 0);
        _gap = await DiaryHealth.sleepGap();
        _askBg = _gap != 'off' && await DiaryHealth.bg() == 'ask';
      }
      final r = _tab == 'morning' ? await AirReports.morning() : await AirReports.load(_tab, _date);
      if (mounted && g == _gen) setState(() => _r = r);
    } catch (e) {
      if (mounted && g == _gen) {
        setState(() => _err = switch (e is WhereException ? e.code : '') {
              'no_server' => 'Звіти рахує сервер — підключіть його: Налаштування › Додаток › Підключення',
              'old_server' => 'Сервер ще не вміє звіти — оновіть його: Налаштування › Додаток › Оновлення',
              _ => 'Сервер не відповів. Перевірте інтернет і спробуйте ще раз.',
            });
      }
    }
  }

  void _open(String tab, [DateTime? date]) {
    _tab = tab;
    _date = date ?? DateTime.now();
    _load();
  }

  DateTime _shifted(int by) => switch (_tab) {
        'week' => DateTime(_date.year, _date.month, _date.day + 7 * by),
        'month' => DateTime(_date.year, _date.month + by),
        'year' => DateTime(_date.year + by),
        _ => DateTime(_date.year, _date.month, _date.day + by),
      };

  String get _title {
    final d = _date, now = DateTime.now();
    if (_tab == 'week') {
      final a = DateTime(d.year, d.month, d.day - d.weekday + 1), b = DateTime(d.year, d.month, d.day - d.weekday + 7);
      return a.month == b.month
          ? '${a.day}–${b.day} ${_monthsOf[b.month - 1]}'
          : '${a.day} ${_monthsOf[a.month - 1]} – ${b.day} ${_monthsOf[b.month - 1]}';
    }
    if (_tab == 'month') return '${_months[d.month - 1]} ${d.year}';
    if (_tab == 'year') return '${d.year} рік';
    final days = DateUtils.dateOnly(now).difference(DateUtils.dateOnly(d)).inHours / 24;
    final word = days.round() == 0 ? 'Сьогодні, ' : (days.round() == 1 ? 'Учора, ' : '${_wd[d.weekday - 1]}, ');
    return '$word${d.day} ${_monthsOf[d.month - 1]}';
  }

  /// Чи є щось раніше / пізніше за показане.
  bool get _hasPrev => _r?['first'] is String && '${_r!['first']}'.compareTo('${_r!['from']}') < 0;
  bool get _hasNext => _r != null && _r!['open'] != true;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Звіти про повітря'),
          actions: [
            IconButton(
              tooltip: 'Коли надсилати',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => AirReportSettingsPage(station: widget.station))),
            ),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _load,
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
            Row(children: [
              // п'ять вкладок завжди видно всі: ширина — за довжиною слова
              for (final (i, (id, name)) in _tabs.indexed) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  flex: name.length + 3,
                  child: Material(
                    color: _tab == id ? kAccent.withValues(alpha: 0.22) : kCard,
                    borderRadius: BorderRadius.circular(10),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => _open(id),
                      child: Semantics(
                        button: true,
                        selected: _tab == id,
                        child: SizedBox(
                          height: 44,
                          child: Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(name, style: TextStyle(fontSize: 14, color: _tab == id ? kAccent : null)),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ]),
            if (_tab != 'morning')
              Row(children: [
                IconButton(
                    tooltip: 'Раніше',
                    icon: const Icon(Icons.chevron_left),
                    onPressed: _hasPrev ? () => _open(_tab, _shifted(-1)) : null),
                Expanded(
                    child: Text(_title, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600))),
                IconButton(
                    tooltip: 'Пізніше',
                    icon: const Icon(Icons.chevron_right),
                    onPressed: _hasNext ? () => _open(_tab, _shifted(1)) : null),
              ])
            else
              const SizedBox(height: 10),
            ..._body(),
          ]),
        ),
      );

  List<Widget> _body() {
    if (_err != null) {
      return [
        _Pad(Column(children: [
          Text(_err!, textAlign: TextAlign.center),
          TextButton(onPressed: _load, child: const Text('Спробувати ще раз')),
        ])),
      ];
    }
    final r = _r;
    if (r == null) {
      return const [Padding(padding: EdgeInsets.only(top: 80), child: Center(child: CircularProgressIndicator()))];
    }
    if (_tab == 'morning') return _morning(r);
    if (r['ok'] != true) return [_empty(r)];
    return _period(r);
  }

  Widget _empty(Map<String, dynamic> r) {
    final off = !Whereabouts.cfg.on && AirReports.fake == null;
    return _Pad(Column(children: [
      const Icon(Icons.my_location, color: kMuted, size: 36),
      const SizedBox(height: 10),
      Text(
        off
            ? 'Щоб порахувати, скільки часу і в якому повітрі ви були, телефон має помічати, де ви: '
                'біля станції, у кімнаті з міткою чи з брелоком, а не вдома — за місцем.'
            : 'За цей час телефон не повідомляв, де ви були, тож рахувати нема з чого.',
        textAlign: TextAlign.center,
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: () => Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => WhereaboutsPage(station: widget.station)))
            .then((_) => _load()),
        child: Text(off ? 'Увімкнути «Де я»' : 'Налаштування «Де я»'),
      ),
    ]));
  }

  // ── день, тиждень, місяць, рік ─────────────────────────────────────────────
  List<Widget> _period(Map<String, dynamic> r) {
    final t = (r['total'] as Map).cast<String, dynamic>();
    final facts = [for (final f in (r['facts'] as List?) ?? const []) (f as Map).cast<String, dynamic>()];
    final tip = r['tip'] as Map?;
    final places = ((t['places'] as Map?) ?? const {}).entries.toList()
      ..sort((a, b) => _i((b.value as Map)['min']).compareTo(_i((a.value as Map)['min'])));
    final unknown = _i(t['min']) - _i(t['home']) - _i(t['away']);
    final line = r['line'] as Map?;
    return [
      _Pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${r['head']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        Text('${r['where']}${unknown >= 60 && _tab == 'day' ? ' · невідомо ${durText(unknown)}' : ''}',
            style: const TextStyle(color: kMuted, fontSize: 13)),
        if (_sum(t['air']) > 0) ...[const SizedBox(height: 14), LevelBar(t['air'] as Map, legend: true)],
        if (_i(t['net']) >= 30) ...[
          const SizedBox(height: 10),
          Text('Не вдома — пил надворі за даними інтернету: ${durText(_i(t['net']))}',
              style: const TextStyle(color: kMuted, fontSize: 12)),
        ],
      ])),
      if (line != null)
        _Pad(DayStrip(line))
      else if (r['bars'] is List)
        _Pad(AirBars(
          [for (final b in r['bars'] as List) (b as Map).cast<String, dynamic>()],
          yearly: _tab == 'year',
          onOpen: (k) => _tab == 'year' ? _open('month', DateTime.parse('$k-01')) : _open('day', DateTime.parse(k)),
        )),
      if (facts.isNotEmpty) ...[
        const SectionTitle('На що звернути увагу'),
        Card(
          child: Column(children: [
            for (final f in facts)
              ListTile(
                dense: true,
                leading: Text('${f['emoji']}', style: const TextStyle(fontSize: 20)),
                title: Text('${f['text']}', style: const TextStyle(fontSize: 14)),
                subtitle: '${f['place']}'.isEmpty
                    ? null
                    : Text('здебільшого: ${f['place']}', style: const TextStyle(color: kMuted, fontSize: 12)),
              ),
            if (tip != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${tip['emoji']}  '),
                  Expanded(child: Text('${tip['text']}')),
                ]),
              ),
          ]),
        ),
      ],
      const SectionTitle('Де ви були'),
      _Pad(Column(children: [
        for (final (i, e) in places.indexed) ...[
          if (i > 0) const SizedBox(height: 14),
          Row(children: [
            Icon((e.value as Map)['at'] == 'away' ? Icons.directions_walk : Icons.home_outlined, size: 18, color: kMuted),
            const SizedBox(width: 8),
            Expanded(child: Text('${e.key}', maxLines: 1, overflow: TextOverflow.ellipsis)),
            Text(durText(_i((e.value as Map)['min'])), style: const TextStyle(fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 6),
          if (_sum(e.value) > 0)
            LevelBar(e.value as Map, height: 8)
          else
            const Align(
              alignment: Alignment.centerLeft,
              child: Text('тут немає датчика якості повітря', style: TextStyle(color: kMuted, fontSize: 12)),
            ),
        ],
      ])),
      if (_sum(t['climate']) > 0) ...[
        const SectionTitle('Тепло і вологість навколо вас'),
        _Pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          LevelBar(t['climate'] as Map, legend: true),
          const SizedBox(height: 10),
          for (final (k, name, unit, d) in const [('t', 'Температура', '°C', 1), ('h', 'Вологість', '%', 0)])
            if ((t['m'] as Map?)?[k] case final Map m)
              _Row(name, '${_n(m['avg'], d)} $unit', 'від ${_n(m['min'], d)} до ${_n(m['max'], d)}'),
        ])),
      ],
      if (t['kp'] != null || t['out'] != null || t['press'] != null) ...[
        const SectionTitle('Небо і погода у ваших місцях'),
        _Pad(Column(children: [
          if (t['out'] case final Map o) _Row('Надворі', '${_n(o['min'])}…${_n(o['max'])} °C', ''),
          if (t['press'] case final Map p)
            _Row('Тиск', '${_n(p['min'])}–${_n(p['max'])} гПа', 'найбільше за добу змінився на ${_n(p['swing'])} гПа'),
          if (t['kp'] != null)
            _Row('Магнітне поле', 'Kp до ${_n(t['kp'], 1)}',
                _i((t['storm'] as Map)['bad']) > 0 ? 'буря ${durText(_i((t['storm'] as Map)['bad']))}' : 'без бурь'),
          if (_sum(t['pollen']) > 0)
            _Row(
                'Пилок',
                _i((t['pollen'] as Map)['bad']) > 0 ? 'багато' : (_i((t['pollen'] as Map)['warn']) > 0 ? 'помірно' : 'мало'),
                _i((t['pollen'] as Map)['bad']) + _i((t['pollen'] as Map)['warn']) > 0
                    ? durText(_i((t['pollen'] as Map)['bad']) + _i((t['pollen'] as Map)['warn']))
                    : ''),
        ])),
      ],
    ];
  }

  // ── ранок ──────────────────────────────────────────────────────────────────
  List<Widget> _morning(Map<String, dynamic> r) {
    final night = r['night'] as Map?, body = r['body'] as Map?, tip = r['tip'] as Map?, g = r['guess'] as Map?;
    final risks = [for (final x in (r['risks'] as List?) ?? const []) x as Map];
    final learn = (r['learn'] as Map?) ?? const {};
    Widget items(List l, String Function(Map) sub) => Column(children: [
          for (final x in l.cast<Map>())
            _Row('${x['emoji'] == null ? '' : '${x['emoji']} '}${x['label']}', '${x['text']}', sub(x), zone: '${x['zone']}'),
        ]);
    return [
      if (tip != null)
        _Pad(Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${tip['emoji']}', style: const TextStyle(fontSize: 26)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Порада дня', style: TextStyle(color: kMuted, fontSize: 12)),
              Text('${tip['title']}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text('${tip['text']}'),
            ]),
          ),
        ])),
      const SectionTitle('Сон і тіло'),
      _Pad(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (body != null)
          items(body['items'] as List, (x) => [x['note'], x['norm']].where((s) => '${s ?? ''}'.isNotEmpty).join(' · ')),
        if (!((body?['items'] as List?) ?? const []).any((x) => x is Map && x['key'] == 'sleep'))
          Text(
              switch (_gap) {
                'off' => r['wait_sleep'] == true
                    ? 'Годинник ще не передав сьогоднішній сон.'
                    : 'Годинник не підключено. Підключити: Налаштування › Додаток › Щоденник самопочуття.',
                'wait' => 'Годинник ще не передав сьогоднішній сон. Відкрийте його застосунок '
                    '(наприклад, Garmin Connect), дочекайтеся синхронізації й поверніться сюди.',
                null => 'Сон є на телефоні, але сервер його ще не отримав. Відкрийте звіт ще раз трохи згодом.',
                _ => 'Не вдалося прочитати сон із Health Connect. Подробиці: щоденник › картка годинника.',
              },
              style: const TextStyle(color: kMuted)),
        if (_askBg) ...[
          const SizedBox(height: 10),
          const Text('Щоб сон потрапляв і в ранкове сповіщення, дозвольте читати годинник, коли додаток закритий.'),
          const SizedBox(height: 8),
          FilledButton.tonal(
            onPressed: () async {
              await DiaryHealth.allowBg();
              if (mounted) await _load();
            },
            child: const Text('Дозволити у фоні'),
          ),
        ],
      ])),
      const SectionTitle('Повітря вночі'),
      _Pad(night != null
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${night['place']}, ${durText(_i(night['min']))}', style: const TextStyle(color: kMuted, fontSize: 12)),
              items(night['items'] as List, (x) => 'найбільше ${x['max']}'),
            ])
          : const Text('Телефон не бачив, де ви спали: потрібні «Де я» і мітка в спальні або станція поруч.',
              style: TextStyle(color: kMuted))),
      const SectionTitle('Помічений зв\'язок'),
      _Pad(g != null
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${g['text']}'),
              const SizedBox(height: 6),
              Text(
                'Припущення, не висновок: ${g['sure']}${g['n'] == null ? '' : ' · даних: ${g['n']}'}. Збіг ще не означає причину.',
                style: const TextStyle(color: kMuted, fontSize: 12),
              ),
            ])
          : Text(
              _i(learn['days']) >= _i(learn['need_days']) || _i(learn['nights']) >= _i(learn['need_nights'])
                  ? 'Сьогодні нового не помічено.'
                  : 'Поки збираю дані: днів у щоденнику ${_i(learn['days'])} з ${_i(learn['need_days'])}, '
                      'ночей з годинника ${_i(learn['nights'])} з ${_i(learn['need_nights'])}.',
              style: const TextStyle(color: kMuted))),
      if (risks.isNotEmpty) ...[
        const SectionTitle('Сьогодні'),
        Card(
          child: Column(children: [
            for (final x in risks)
              ListTile(
                dense: true,
                leading: Text('${x['emoji']}', style: const TextStyle(fontSize: 20)),
                title: Text(_cap('${x['what']}'), style: const TextStyle(fontSize: 14)),
                subtitle: Text('${x['tip']}', style: const TextStyle(color: kMuted, fontSize: 12)),
              ),
          ]),
        ),
      ],
    ];
  }
}

String _cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
int _sum(Object? m) => m is Map ? [for (final l in _levels) _i(m[l])].fold(0, (a, b) => a + b) : 0;

class _Pad extends StatelessWidget {
  const _Pad(this.child);
  final Widget child;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Card(
          margin: EdgeInsets.zero,
          child: SizedBox(width: double.infinity, child: Padding(padding: const EdgeInsets.all(14), child: child)),
        ),
      );
}

/// Показник: назва, під нею пояснення, справа значення (з позначкою рівня, якщо [zone]).
class _Row extends StatelessWidget {
  const _Row(this.name, this.value, this.sub, {this.zone});
  final String name, value, sub;
  final String? zone;
  @override
  Widget build(BuildContext context) {
    final l = _levels.indexOf(zone ?? '');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(name),
            if (sub.isNotEmpty) Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
          ]),
        ),
        const SizedBox(width: 8),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        if (l >= 0) ...[
          const SizedBox(width: 6),
          Icon(_levelIcons[l], size: 16, color: _levelColors[l], semanticLabel: _levelNames[l]),
        ],
      ]),
    );
  }
}

/// Смуга «добре · посередньо · погано» за хвилинами; [legend] — з підписами й тривалістю.
class LevelBar extends StatelessWidget {
  const LevelBar(this.m, {super.key, this.height = 14, this.legend = false});
  final Map m;
  final double height;
  final bool legend;

  @override
  Widget build(BuildContext context) {
    final on = [for (var i = 0; i < 3; i++) if (_i(m[_levels[i]]) > 0) i];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          height: height,
          child: Row(children: [
            for (final (j, i) in on.indexed) ...[
              if (j > 0) const SizedBox(width: 2),
              Expanded(flex: max(1, _i(m[_levels[i]])), child: ColoredBox(color: _levelColors[i], child: const SizedBox.expand())),
            ],
          ]),
        ),
      ),
      if (legend) ...[
        const SizedBox(height: 8),
        Wrap(spacing: 14, runSpacing: 4, children: [
          for (final i in on)
            Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(_levelIcons[i], size: 14, color: _levelColors[i]),
              const SizedBox(width: 4),
              Flexible(child: Text('${_levelNames[i]} ${durText(_i(m[_levels[i]]))}', style: const TextStyle(fontSize: 13))),
            ]),
        ]),
      ],
    ]);
  }
}

/// Доба смугою по 10 хв: угорі — де ви були, внизу — яке повітря. Торкання показує час, місце й рівень.
class DayStrip extends StatefulWidget {
  const DayStrip(this.line, {super.key});
  final Map line;
  @override
  State<DayStrip> createState() => _DayStripState();
}

class _DayStripState extends State<DayStrip> {
  int? _at;

  @override
  void didUpdateWidget(DayStrip old) {
    super.didUpdateWidget(old);
    if (old.line != widget.line) _at = null;
  }

  @override
  Widget build(BuildContext context) {
    final air = '${widget.line['air']}', at = '${widget.line['at']}';
    final names = [for (final n in (widget.line['names'] as List?) ?? const []) '$n'];
    var c = 0;
    final colors = [for (final n in names) n == 'Не вдома' ? _awayColor : (c < _placeColors.length ? _placeColors[c++] : _otherColor)];
    int? place(int i) => at[i] == '-' ? null : at.codeUnitAt(i) - 97;
    String text() {
      final i = _at;
      if (i == null || i >= air.length) return 'Торкніться смуги, щоб побачити час';
      final p = place(i), l = int.tryParse(air[i]);
      final hm = '${(i ~/ 6).toString().padLeft(2, '0')}:${i % 6}0';
      if (p == null) return '$hm · невідомо, де ви були';
      return '$hm · ${names[p]} · ${l == null ? 'якість повітря невідома' : 'повітря: ${_levelNames[l]}'}';
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 36, // підпис не зсуває смугу, коли стає довшим
        child: Text(text(), maxLines: 2, style: TextStyle(fontSize: 13, color: _at == null ? kMuted : null)),
      ),
      const SizedBox(height: 8),
      LayoutBuilder(builder: (context, box) {
        void touch(Offset o) =>
            setState(() => _at = (o.dx / box.maxWidth * 144).floor().clamp(0, max(0, air.length - 1)));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => touch(d.localPosition),
          onHorizontalDragUpdate: (d) => touch(d.localPosition),
          child: CustomPaint(
            size: Size(box.maxWidth, 66),
            painter: _StripPainter(
              [for (var i = 0; i < at.length; i++) place(i) == null ? _none : colors[place(i)!]],
              [for (final l in air.split('')) int.tryParse(l) == null ? _none : _levelColors[int.parse(l)]],
              _at,
            ),
          ),
        );
      }),
      const SizedBox(height: 8),
      Wrap(spacing: 12, runSpacing: 4, children: [
        for (final (i, n) in names.indexed) _Dot(colors[i], n),
        if (at.contains('-')) const _Dot(_none, 'невідомо', ring: true),
      ]),
    ]);
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color, this.text, {this.ring = false});
  final Color color;
  final String text;
  final bool ring;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
              color: color, borderRadius: BorderRadius.circular(3), border: ring ? Border.all(color: kMuted) : null),
        ),
        const SizedBox(width: 5),
        Flexible(child: Text(text, style: const TextStyle(fontSize: 12))),
      ]);
}

class _StripPainter extends CustomPainter {
  _StripPainter(this.places, this.air, this.at);
  final List<Color> places, air;
  final int? at;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / 144;
    void row(List<Color> cs, double y, double h) {
      canvas.save();
      canvas.clipRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, y, size.width, h), const Radius.circular(4)));
      canvas.drawRect(Rect.fromLTWH(0, y, size.width, h), Paint()..color = _none.withValues(alpha: 0.5));
      for (var i = 0; i < cs.length;) {
        var j = i;
        while (j < cs.length && cs[j] == cs[i]) {
          j++;
        }
        final gap = j < cs.length ? 1.0 : 0.0;
        canvas.drawRect(Rect.fromLTRB(i * w, y, j * w - gap, y + h), Paint()..color = cs[i]);
        i = j;
      }
      canvas.restore();
    }

    row(places, 0, 18);
    row(air, 22, 24);
    if (at != null) {
      final x = (at! + 0.5) * w;
      canvas.drawLine(Offset(x, -2), Offset(x, 48), Paint()..color = Colors.white..strokeWidth = 2);
    }
    for (var h = 0; h <= 24; h += 6) {
      final tp = _label('$h:00');
      tp.paint(canvas, Offset((h / 24 * size.width - (h == 0 ? 0 : h == 24 ? tp.width : tp.width / 2)), 52));
    }
  }

  @override
  bool shouldRepaint(_StripPainter o) => o.at != at || o.air != air || o.places != places;
}

TextPainter _label(String s) => TextPainter(
      text: TextSpan(text: s, style: const TextStyle(color: kMuted, fontSize: 10)),
      textDirection: TextDirection.ltr,
    )..layout();

/// Стовпчики по днях (тиждень, місяць) або місяцях (рік): години доброго, посереднього й поганого повітря.
/// Торкання показує числа, кнопка відкриває цей день чи місяць.
class AirBars extends StatefulWidget {
  const AirBars(this.bars, {super.key, required this.yearly, required this.onOpen});
  final List<Map<String, dynamic>> bars;
  final bool yearly;
  final void Function(String key) onOpen;
  @override
  State<AirBars> createState() => _AirBarsState();
}

class _AirBarsState extends State<AirBars> {
  int? _at;

  @override
  void didUpdateWidget(AirBars old) {
    super.didUpdateWidget(old);
    if (old.bars != widget.bars) _at = null;
  }

  String _name(String k) {
    if (widget.yearly) return _cap(_months[int.parse(k.substring(5, 7)) - 1]);
    final d = DateTime.parse(k);
    return '${_wd[d.weekday - 1]}, ${d.day} ${_monthsOf[d.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final b = _at == null ? null : widget.bars[_at!];
    final known = b == null ? 0 : _i(b['home']) + _i(b['away']);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 40,
        child: Row(children: [
          Expanded(
            child: Text(
              b == null
                  ? 'Години за якістю повітря. Торкніться стовпчика.'
                  : known == 0
                      ? '${_name('${b['k']}')}: немає даних'
                      : '${_name('${b['k']}')}: ${[
                          for (var i = 0; i < 3; i++)
                            if (_i(b[_levels[i]]) > 0) '${_levelNames[i]} ${durText(_i(b[_levels[i]]))}',
                          'не вдома ${durText(_i(b['away']))}',
                        ].join(', ')}',
              maxLines: 2,
              style: TextStyle(fontSize: 13, color: b == null ? kMuted : null),
            ),
          ),
          if (known > 0) TextButton(onPressed: () => widget.onOpen('${b!['k']}'), child: const Text('Відкрити')),
        ]),
      ),
      const SizedBox(height: 6),
      LayoutBuilder(builder: (context, box) {
        final n = widget.bars.length;
        void touch(Offset o) => setState(() =>
            _at = ((o.dx - _BarsPainter.left) / (box.maxWidth - _BarsPainter.left) * n).floor().clamp(0, n - 1));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => touch(d.localPosition),
          onHorizontalDragUpdate: (d) => touch(d.localPosition),
          child: CustomPaint(
              size: Size(box.maxWidth, 170), painter: _BarsPainter(widget.bars, widget.yearly, _at)),
        );
      }),
    ]);
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.bars, this.yearly, this.at);
  final List<Map<String, dynamic>> bars;
  final bool yearly;
  final int? at;
  static const left = 30.0;

  @override
  void paint(Canvas canvas, Size size) {
    const top = 8.0, bottom = 20.0;
    final h = size.height - top - bottom, n = bars.length, slot = (size.width - left) / n;
    // день — завжди 24 год (видно, скільки часу невідомо); рік — за найбільшим місяцем
    final most = bars.map(_sum).fold(0, max);
    final step = yearly ? ([60, 120, 240].firstWhere((s) => most / 60 <= s * 3, orElse: () => 240)) : 8;
    final full = step * 3 * 60;
    for (var i = 0; i <= 3; i++) {
      final y = top + h * (1 - i / 3);
      canvas.drawLine(Offset(left, y), Offset(size.width, y), Paint()..color = Colors.white.withValues(alpha: 0.07));
      final tp = _label(i == 3 ? '${step * i} г' : '${step * i}');
      tp.paint(canvas, Offset(left - 6 - tp.width, y - tp.height / 2));
    }
    final w = min(slot * 0.68, 26.0);
    for (var i = 0; i < n; i++) {
      final x = left + slot * (i + 0.5);
      var y = top + h;
      final on = [for (var l = 0; l < 3; l++) if (_i(bars[i][_levels[l]]) > 0) l];
      for (final (j, l) in on.indexed) {
        final d = _i(bars[i][_levels[l]]) / full * h;
        final r = Rect.fromLTRB(x - w / 2, y - d, x + w / 2, y - (j > 0 ? min(1.5, d / 2) : 0));
        final rad = Radius.circular(j == on.length - 1 ? min(4, w / 3) : 0);
        canvas.drawRRect(RRect.fromRectAndCorners(r, topLeft: rad, topRight: rad),
            Paint()..color = _levelColors[l].withValues(alpha: at == null || at == i ? 1 : 0.45));
        y -= d;
      }
      final k = '${bars[i]['k']}';
      final day = yearly ? 0 : int.parse(k.substring(8));
      final show = yearly || n <= 7 || day == 1 || day % 5 == 0;
      if (show) {
        final tp = _label(yearly ? '${int.parse(k.substring(5))}' : n <= 7 ? _wd[i] : '$day');
        tp.paint(canvas, Offset(x - tp.width / 2, size.height - bottom + 6));
      }
    }
  }

  @override
  bool shouldRepaint(_BarsPainter o) => o.at != at || o.bars != bars;
}

/// Коли надсилати звіти (Налаштування › Додаток › Звіти про повітря).
class AirReportSettingsPage extends StatefulWidget {
  const AirReportSettingsPage({super.key, required this.station});
  final Station station;
  @override
  State<AirReportSettingsPage> createState() => _AirReportSettingsPageState();
}

class _AirReportSettingsPageState extends State<AirReportSettingsPage> {
  SharedPreferences? _p;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) => mounted ? setState(() => _p = p) : null);
  }

  Widget _one(IconData icon, String title, String sub, String onKey, String atKey, String def) {
    final p = _p!, on = p.getBool(onKey) ?? true, at = p.getString(atKey) ?? def;
    return Column(children: [
      SwitchListTile(
        secondary: Icon(icon),
        title: Text(title),
        subtitle: Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
        value: on,
        onChanged: (v) async {
          if (v) await Alerts.requestPermission();
          await p.setBool(onKey, v);
          if (mounted) setState(() {});
        },
      ),
      if (on)
        ListTile(
          contentPadding: const EdgeInsets.only(left: 72, right: 24),
          dense: true,
          title: const Text('О котрій'),
          trailing: Text(at, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          onTap: () async {
            final t = await pickHHMM(context, at);
            if (t == null) return;
            await p.setString(atKey, hhmm(t));
            if (mounted) setState(() {});
          },
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Звіти про повітря')),
        body: _p == null
            ? const SizedBox.shrink()
            : ListView(padding: const EdgeInsets.all(16), children: [
                Card(
                  child: Column(children: [
                    _one(Icons.wb_sunny_outlined, 'Ранковий звіт', 'Ніч, сон і пульс із годинника, порада дня, помічений зв\'язок',
                        AirReports.morningOn, AirReports.morningAt, AirReports.morningDef),
                    const Divider(height: 1),
                    _one(
                        Icons.nights_stay_outlined,
                        'Вечірній звіт',
                        'Підсумок дня; у неділю — тижня, в останній день місяця — місяця, 31 грудня — року',
                        AirReports.eveningOn,
                        AirReports.eveningAt,
                        AirReports.eveningDef),
                  ]),
                ),
                const SizedBox(height: 10),
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.my_location),
                    title: const Text('Де я'),
                    subtitle: const Text('Звіт рахується з цього: станція, мітки кімнат, брелок, місце',
                        style: TextStyle(color: kMuted, fontSize: 12)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context)
                        .push(MaterialPageRoute(builder: (_) => WhereaboutsPage(station: widget.station))),
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 12, 4, 0),
                  child: Text(
                    'Сповіщення може прийти на 15–30 хвилин пізніше: телефон сам вирішує, коли прокидатися у фоні. '
                    'Ранковий звіт чекає сон із годинника до двох годин.',
                    style: TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
              ]),
      );
}
