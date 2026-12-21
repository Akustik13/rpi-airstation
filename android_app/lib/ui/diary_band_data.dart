import 'package:material_ui/material_ui.dart';

import '../services/diary.dart';
import '../services/diary_health.dart';
import 'common.dart';
import 'diary_band_help.dart';

/// «Дані браслета»: що прийшло з Health Connect (по днях), за який період, чи дійшло на сервер
/// і що з цього бере аналіз. Якщо даних немає — чому (дозвіл, Garmin нічого не передав, помилка).
class DiaryBandDataPage extends StatefulWidget {
  const DiaryBandDataPage({super.key, this.entries = const [], this.links});

  /// З чим пов'язані сон і пульс (з аналізу на сервері).
  final DiaryBodyLinks? links;

  /// Свої записи — щоб поруч із даними браслета показати самопочуття того дня.
  final List<DiaryEntry> entries;

  @override
  State<DiaryBandDataPage> createState() => _DiaryBandDataPageState();
}

class _DiaryBandDataPageState extends State<DiaryBandDataPage> {
  List<Map<String, dynamic>> _days = const [];
  Map<String, dynamic> _diag = const {};
  int? _server; // днів на сервері
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _days = await DiaryHealth.days();
    _diag = await DiaryHealth.diag();
    if (mounted) setState(() {});
    try {
      _server = (await Diary.healthOnServer()).length;
    } catch (_) {
      _server = null;
    }
    if (mounted) setState(() {});
  }

  Future<void> _sync() async {
    setState(() => _busy = true);
    await DiaryHealth.sync(force: true);
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _perm() async {
    try {
      await DiaryHealth.connect();
    } catch (_) {}
    await _load();
  }

  static String _d(String day) {
    final p = day.split('-');
    return p.length == 3 ? '${p[2]}.${p[1]}' : day;
  }

  static String _f1(num v) => v.toStringAsFixed(1).replaceAll('.', ',');

  static String _steps(num v) {
    final s = v.round().toString();
    return s.length > 3 ? '${s.substring(0, s.length - 3)} ${s.substring(s.length - 3)}' : s;
  }

  /// Середнє самопочуття за день (1..5) із записів.
  Map<String, double> get _well {
    final m = <String, List<int>>{};
    for (final e in widget.entries) {
      final w = e.well;
      if (w == null) continue;
      final t = e.time;
      final k = '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';
      m.putIfAbsent(k, () => []).add(w);
    }
    return m.map((k, v) => MapEntry(k, v.reduce((a, b) => a + b) / v.length));
  }

  int _count(String k) => _days.where((d) => d[k] != null).length;

  Widget _status() {
    final ts = (_diag['ts'] as num?)?.toInt();
    final raw = ((_diag['raw'] as Map?) ?? const {}).cast<String, dynamic>();
    final err = _diag['err'] as String?;
    final warn = _diag['warn'] as String?;
    final perm = _diag['perm'];
    final none = _days.isEmpty;
    String when(int ms) {
      final t = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')} '
          '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }

    String? why;
    if (err != null) {
      why = 'Помилка читання: $err';
    } else if (perm == false) {
      why = 'Health Connect не дав дозволу на всі дані (сон, кроки, пульс). Натисніть «Дати дозвіл» і ввімкніть усе.';
    } else if (ts != null && none) {
      why = 'Health Connect відповів, але даних немає: Garmin ще нічого туди не передав. '
          'Перевірте в Garmin Connect: ☰ Ще › Налаштування › Health Connect, і зробіть синхронізацію годинника.';
    } else if (ts == null) {
      why = 'Ще не синхронізували — натисніть «Оновити зараз».';
    }
    final period = none ? '' : '${_d(_days.first['day'] as String)} – ${_d(_days.last['day'] as String)}';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(none ? 'Даних з браслета ще немає' : 'Отримано ${_days.length} дн. · $period',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: none ? Colors.orange : null)),
          const SizedBox(height: 6),
          if (!none)
            Wrap(spacing: 6, runSpacing: 6, children: [
              _chip('😴 сон', _count('sleep_h')),
              _chip('👟 кроки', _count('steps')),
              _chip('❤️ пульс спокою', _count('rhr')),
            ]),
          const SizedBox(height: 8),
          Text(
              [
                if (ts != null) 'Остання перевірка: ${when(ts)}',
                if (raw.isNotEmpty)
                  'знайдено в Health Connect: сон ${raw['sleep'] ?? 0}, пульс спокою ${raw['rhr'] ?? 0}, '
                      'вимірів пульсу ${raw['hr'] ?? 0}, днів з кроками ${raw['steps'] ?? 0}',
                if (_server != null) 'на сервері для аналізу: $_server дн.',
              ].join('\n'),
              style: const TextStyle(fontSize: 12, color: kMuted, height: 1.4)),
          if (warn != null) ...[
            const SizedBox(height: 6),
            Text('Не прочиталось: $warn', style: const TextStyle(fontSize: 11, color: kMuted)),
          ],
          if (why != null) ...[
            const SizedBox(height: 8),
            Text(why, style: const TextStyle(fontSize: 13, color: Colors.orange, height: 1.35)),
          ],
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            FilledButton.tonal(
                onPressed: _busy ? null : _sync, child: Text(_busy ? 'Оновлюю…' : 'Оновити зараз')),
            if (perm == false) OutlinedButton(onPressed: _perm, child: const Text('Дати дозвіл')),
            if (none)
              TextButton(
                  onPressed: () => Navigator.of(context)
                      .push(MaterialPageRoute(builder: (_) => const DiaryBandHelpPage(connected: true))),
                  child: const Text('Інструкція')),
          ]),
        ]),
      ),
    );
  }

  Widget _chip(String t, int n) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
            color: (n > 0 ? Colors.green : Colors.orange).withValues(alpha: .15), borderRadius: BorderRadius.circular(8)),
        child: Text('$t: $n дн.', style: const TextStyle(fontSize: 12)),
      );

  Widget _uses() => const Card(
        child: Padding(
          padding: EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Що бере аналіз', style: TextStyle(fontWeight: FontWeight.w600)),
            SizedBox(height: 6),
            Text(
                '😴 Сон минулої ночі → самопочуття цього дня (мало сну — частіше головний біль і втома).\n'
                '👟 Кроки за вчора → самопочуття сьогодні (рух учора, а наслідок — наступного дня).\n'
                '❤️ Пульс спокою цього дня (вищий за ваш звичний — недосип, стрес, застуда).\n'
                'Висновки з\'являються, коли є 14 днів і записів, і даних браслета.',
                style: TextStyle(fontSize: 13, color: kMuted, height: 1.4)),
          ]),
        ),
      );

  Widget _links() {
    final b = widget.links;
    if (b == null || b.n == 0) return const SizedBox.shrink();
    final col = {'strong': kGood, 'medium': Colors.lightBlue, 'weak': kMuted};
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('З чим пов\'язані ваш сон і пульс', style: TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          if (!b.ready)
            Text(
                'Днів з даними: ${b.n} з ${b.need}. Шукаємо зв\'язки з повітрям у спальні вночі (CO₂, температура, '
                'вологість), тиском, бурями, кроками й заняттями напередодні.',
                style: const TextStyle(fontSize: 13, color: kMuted, height: 1.35))
          else if (b.links.isEmpty)
            Text('Днів: ${b.n}. Поки нічого помітного — сон і пульс не залежать від повітря, погоди чи занять більше, ніж випадково.',
                style: const TextStyle(fontSize: 13, color: kMuted, height: 1.35))
          else
            for (final l in b.links)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
                decoration: BoxDecoration(
                    border: Border(left: BorderSide(color: col[l.strength] ?? kMuted, width: 3)),
                    color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .4),
                    borderRadius: BorderRadius.circular(6)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(l.text, style: const TextStyle(fontSize: 13)),
                  Text('${l.strengthText} · ${l.n} днів', style: const TextStyle(fontSize: 11, color: kMuted)),
                ]),
              ),
        ]),
      ),
    );
  }

  Widget _chart(String title, String k, Color Function(num) col, String Function(num) label) {
    final last = _days.length > 21 ? _days.sublist(_days.length - 21) : _days;
    final vals = [for (final d in last) d[k] as num?];
    final nn = vals.whereType<num>();
    if (nn.isEmpty) return const SizedBox.shrink();
    final mx = nn.reduce((a, b) => a > b ? a : b).toDouble();
    final mn = k == 'rhr' ? nn.reduce((a, b) => a < b ? a : b).toDouble() - 5 : 0.0;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('$title · останнє ${label(nn.last)}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        SizedBox(
          height: 46,
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            for (final v in vals)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 1.5),
                  child: v == null
                      ? Container(height: 2, color: kMuted.withValues(alpha: .3))
                      : Container(
                          height: 4 + 42 * ((v - mn) / (mx - mn <= 0 ? 1 : mx - mn)).clamp(0, 1),
                          decoration: BoxDecoration(color: col(v), borderRadius: BorderRadius.circular(2))),
                ),
              ),
          ]),
        ),
        Row(children: [
          Text(_d(last.first['day'] as String), style: const TextStyle(fontSize: 10, color: kMuted)),
          const Spacer(),
          Text(_d(last.last['day'] as String), style: const TextStyle(fontSize: 10, color: kMuted)),
        ]),
      ]),
    );
  }

  Widget _table() {
    final well = _well;
    const h = TextStyle(fontSize: 12, color: kMuted, fontWeight: FontWeight.w600);
    TableRow row(List<Widget> c) => TableRow(
        children: [for (final w in c) Padding(padding: const EdgeInsets.symmetric(vertical: 5), child: w)]);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Table(
          columnWidths: const {0: FlexColumnWidth(1.1), 1: FlexColumnWidth(1), 2: FlexColumnWidth(1.2), 3: FlexColumnWidth(1), 4: FlexColumnWidth(.8)},
          children: [
            row(const [Text('День', style: h), Text('😴 сон', style: h), Text('👟 кроки', style: h), Text('❤️ пульс', style: h), Text('Як ви', style: h)]),
            for (final d in _days.reversed)
              row([
                Text(_d(d['day'] as String), style: const TextStyle(fontSize: 13)),
                Text(d['sleep_h'] == null ? '—' : '${_f1(d['sleep_h'] as num)} год', style: const TextStyle(fontSize: 13)),
                Text(d['steps'] == null ? '—' : _steps(d['steps'] as num), style: const TextStyle(fontSize: 13)),
                Text(d['rhr'] == null ? '—' : '${d['rhr_est'] == true ? '≈' : ''}${d['rhr']}', style: const TextStyle(fontSize: 13)),
                Text(well[d['day']] == null ? '' : diaryFaces[well[d['day']]!.round().clamp(1, 5)],
                    style: const TextStyle(fontSize: 15)),
              ]),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final est = _days.any((d) => d['rhr_est'] == true);
    return Scaffold(
      appBar: AppBar(title: const Text('Дані браслета')),
      body: RefreshIndicator(
        onRefresh: _sync,
        child: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
          _status(),
          _links(),
          _uses(),
          if (_days.isNotEmpty) ...[
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
                child: Column(children: [
                  _chart('😴 Сон', 'sleep_h', (v) => v < 6 ? Colors.redAccent : v < 7 ? Colors.amber : Colors.green,
                      (v) => '${_f1(v)} год'),
                  _chart('👟 Кроки', 'steps', (v) => v < 4000 ? Colors.amber : Colors.lightBlue, (v) => _steps(v)),
                  _chart('❤️ Пульс спокою', 'rhr', (_) => Colors.pinkAccent, (v) => '$v уд/хв'),
                ]),
              ),
            ),
            _table(),
            if (est)
              const Padding(
                padding: EdgeInsets.fromLTRB(6, 4, 6, 0),
                child: Text('≈ — Garmin не передав пульс спокою, оцінено з найнижчого пульсу за день.',
                    style: TextStyle(fontSize: 12, color: kMuted)),
              ),
          ],
        ]),
      ),
    );
  }
}
