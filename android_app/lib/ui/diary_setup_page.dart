import 'package:material_ui/material_ui.dart';

import '../services/alerts.dart';
import '../services/diary.dart';
import 'common.dart';

/// Одноразове налаштування щоденника: що людину турбує, що оцінювати щоразу (саме ці шкали
/// показує віджет), у що вона вірить, що система враховує сама, нагадування й звіти.
/// Усе необов'язкове й приватне: профіль бачить лише сама людина. Повертає збережений профіль.
class DiarySetupPage extends StatefulWidget {
  const DiarySetupPage({super.key, this.initial});
  final DiaryProfile? initial;
  @override
  State<DiarySetupPage> createState() => _DiarySetupPageState();
}

class _DiarySetupPageState extends State<DiarySetupPage> {
  late DiaryProfile _p0;
  String _age = '', _sex = '';
  final _life = <String, String>{};
  final _cond = <String>{}, _sym = <String>{}, _bel = <String>{}, _off = <String>{};
  final _rate = <String>['well'];
  String _mode = 'proactive'; // режим роботи (diaryModes)
  bool _askWhy = true, _askPlace = true, _remind = false, _warn = true, _busy = false, _loading = true;
  int _remindH = 24;
  String _report = 'off';

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final p = widget.initial ?? await Diary.profile();
    _p0 = p;
    _age = p.age;
    _sex = p.sex;
    for (final q in diaryLifestyle) {
      _life[q.$1] = p.life(q.$1);
    }
    _cond.addAll(p.conditions);
    _sym.addAll(p.symptoms);
    _bel.addAll(p.beliefs);
    _off.addAll(p.offEff);
    _rate
      ..clear()
      ..addAll(p.rate);
    _askWhy = p.askWhy;
    _askPlace = p.askPlace;
    _remind = p.remind;
    _mode = p.mode;
    _warn = p.warn;
    _remindH = const [12, 24, 48, 72].contains(p.remindH) ? p.remindH : 24;
    _report = p.report;
    if (mounted) setState(() => _loading = false);
  }

  /// Вибір стану одразу підказує симптоми, здогадки й шкалу для оцінки.
  void _toggleCond(String k, bool on) => setState(() {
        if (!on) {
          _cond.remove(k);
          return;
        }
        _cond.add(k);
        final c = diaryConditions.firstWhere((x) => x.$1 == k);
        _sym.addAll(c.$4);
        _bel.addAll(c.$5);
        if (diaryAllergyWanted([k], c.$5)) _off.remove('allergy');
        final first = c.$4.first;
        if (!_rate.contains(first) && _rate.length < diaryRateMax) _rate.add(first);
      });

  void _toggleRate(String k, bool on) {
    if (k == 'well') return; // загальне самопочуття — завжди
    if (on && _rate.length >= diaryRateMax) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не більше $diaryRateMax шкал — щоб віджет лишався простим')));
      return;
    }
    setState(() => on ? _rate.add(k) : _rate.remove(k));
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    final p = DiaryProfile({
      ..._p0.j,
      'age': _age,
      'sex': _sex,
      'conditions': _cond.toList(),
      'rate': _rate,
      'symptoms': _sym.where((s) => !_rate.contains(s)).toList(),
      'beliefs': _bel.toList(),
      'track_off': _off.toList(),
      'track_on': [for (final g in diaryOptInTrack) if (!_off.contains(g)) g],
      ..._life,
      // деталі, які показати першими: цикл (жінка), алкоголь/спорт/кава — якщо це про людину
      'extras': [
        if (_sex == 'f') 'x_cycle',
        for (final q in diaryLifestyle)
          if (q.$4 != null && (_life[q.$1] ?? '').isNotEmpty && _life[q.$1] != q.$3.first.$1) q.$4!,
      ],
      'ask_why': _askWhy,
      'ask_place': _askPlace,
      'remind': _remind,
      'mode': _mode,
      'smart': _mode == 'active' || _mode == 'proactive',
      'warn': _warn,
      'remind_h': _remindH,
      'report': _report,
    });
    try {
      final saved = await Diary.saveProfile(p);
      await DiaryWidgetSync.push();
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  /// Скинути анкету (і, за бажанням, усі свої записи), потім заповнити наново тут же.
  Future<void> _reset(bool all) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: Text(all ? 'Видалити всі ваші записи?' : 'Скинути анкету?'),
              content: Text(all
                  ? 'Усі ваші записи самопочуття й відповіді анкети буде видалено з сервера. Цього не повернути. '
                      'Записи інших людей не зміняться.'
                  : 'Відповіді анкети буде скинуто, записи залишаться. Далі заповните анкету заново.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Ні')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(all ? 'Видалити' : 'Скинути')),
              ],
            ));
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final n = await Diary.reset(entries: all);
      _p0 = DiaryProfile();
      _age = _sex = '';
      _life.clear();
      _cond.clear();
      _sym.clear();
      _bel.clear();
      _off
        ..clear()
        ..addAll(_p0.offEff);
      _rate
        ..clear()
        ..addAll(_p0.rate);
      _askWhy = _askPlace = true;
      _remind = false;
      _mode = 'proactive';
      _warn = true;
      _remindH = 24;
      _report = 'off';
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(all ? 'Видалено записів: $n. Заповніть анкету заново' : 'Анкету скинуто — заповніть заново')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Налаштування щоденника'), actions: [
        TextButton(onPressed: _busy || _loading ? null : _save, child: const Text('Зберегти')),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
              const Text('Усе необов\'язково й видно лише вам. Від цього залежить, що показувати, про що питати '
                  'і що перевіряти першим.', style: TextStyle(color: kMuted, fontSize: 13)),
              _section('Режим роботи', 'Наскільки активно щоденник стежить і питає. Змінити можна будь-коли.', [
                for (final m in diaryModes)
                  InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () async {
                      setState(() => _mode = m.$1);
                      if (m.$1 == 'active' || m.$1 == 'proactive') await Alerts.requestPermission();
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(_mode == m.$1 ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                            color: _mode == m.$1 ? kAccent : kMuted, size: 22),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('${m.$3} ${m.$2}${m.$1 == 'proactive' ? ' (рекомендовано)' : ''}',
                                style: const TextStyle(fontWeight: FontWeight.w600)),
                            Text(m.$4, style: const TextStyle(color: kMuted, fontSize: 12)),
                          ]),
                        ),
                      ]),
                    ),
                  ),
              ]),
              _section('Про вас', null, [
                _label('Вік'),
                _choices([...diaryAges, ('', 'не вказувати')], _age, (v) => setState(() => _age = v)),
                const SizedBox(height: 8),
                _label('Стать'),
                _choices([...diarySexes, ('', 'не вказувати')], _sex, (v) => setState(() => _sex = v)),
              ]),
              _section('Спосіб життя', 'Допоможе відрізнити вплив погоди від звичок', [
                for (final q in diaryLifestyle) ...[
                  _label(q.$2),
                  _choices([...q.$3, ('', 'не вказувати')], _life[q.$1] ?? '', (v) => setState(() => _life[q.$1] = v)),
                  const SizedBox(height: 8),
                ],
              ]),
              _section('Що вас стосується?', 'Підкажу, що відстежувати', [
                _wrap([
                  for (final c in diaryConditions)
                    FilterChip(
                        label: Text('${c.$3} ${c.$2}'),
                        selected: _cond.contains(c.$1),
                        onSelected: (on) => _toggleCond(c.$1, on)),
                ]),
              ]),
              _section('Що оцінювати щоразу', 'Від «дуже погано» до «чудово». Саме ці шкали буде на віджеті «Як ви?» (до $diaryRateMax).', [
                _wrap([
                  for (final k in ['well', 'mood', for (final s in diaryScores) s.$1])
                    FilterChip(
                      label: Text('${diaryScale(k).$2} ${k == 'well' ? 'Загальне самопочуття' : diaryScale(k).$1}'),
                      selected: _rate.contains(k),
                      onSelected: k == 'well' ? null : (on) => _toggleRate(k, on),
                    ),
                ]),
              ]),
              _section('Що ще можна відмітити', 'Ці симптоми покажу першими, решта — під «ще…»', [
                _wrap([
                  for (final s in diarySymptoms.where((s) => !_rate.contains(s.$1)))
                    FilterChip(
                        label: Text('${s.$3} ${s.$2}'),
                        selected: _sym.contains(s.$1),
                        onSelected: (on) => setState(() => on ? _sym.add(s.$1) : _sym.remove(s.$1))),
                ]),
              ]),
              _section('Що, на вашу думку, на вас впливає?', 'Перевірю за вашими записами й чесно скажу, видно це чи ні', [
                _wrap([
                  for (final b in diaryBeliefs)
                    FilterChip(
                        label: Text('${b.$3} ${b.$2}'),
                        selected: _bel.contains(b.$1),
                        onSelected: (on) => setState(() => on ? _bel.add(b.$1) : _bel.remove(b.$1))),
                ]),
              ]),
              _section('Що система враховує сама', 'Додається до кожного запису автоматично. Вимкніть, що вам не цікаво.', [
                for (final t in diaryTrack)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: !_off.contains(t.$1),
                    onChanged: (on) => setState(() => on ? _off.remove(t.$1) : _off.add(t.$1)),
                    title: Text('${t.$3} ${t.$2}'),
                    subtitle: Text(t.$4, style: const TextStyle(color: kMuted, fontSize: 12)),
                  ),
              ]),
              _section('Коли погано', 'Одне коротке питання, щоб відрізнити погоду від стресу чи недосипу', [
                SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: _askWhy,
                    onChanged: (v) => setState(() => _askWhy = v),
                    title: const Text('Питати, з чим пов\'язуєте')),
                SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    value: _askPlace,
                    onChanged: (v) => setState(() => _askPlace = v),
                    title: const Text('Питати, де були')),
              ]),
              _section('Нагадування й звіти', 'Сповіщення на цьому телефоні, лише вдень (9:00–21:00)', [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _warn,
                  onChanged: (v) async {
                    setState(() => _warn = v);
                    if (v) await Alerts.requestPermission();
                  },
                  title: const Text('Попередження'),
                  subtitle: const Text(
                      'Магнітна буря, повітря в кімнаті не в нормі або імовірний для вас ризик сьогодні — '
                      'коротко, що може відчуватися і що допоможе. Раз на день на кожну подію.',
                      style: TextStyle(color: kMuted, fontSize: 12)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  value: _remind,
                  onChanged: (v) async {
                    setState(() => _remind = v);
                    if (v) await Alerts.requestPermission();
                  },
                  title: const Text('Нагадати відмітитись'),
                  subtitle: const Text('Якщо записів давно не було', style: TextStyle(color: kMuted, fontSize: 12)),
                ),
                if (_remind) ...[
                  _label('Якщо записів не було'),
                  _choices(const [('12', '12 год'), ('24', 'доба'), ('48', '2 доби'), ('72', '3 доби')], '$_remindH',
                      (v) => setState(() => _remindH = int.parse(v))),
                ],
                const SizedBox(height: 8),
                _label('Звіт про самопочуття'),
                _choices(const [('off', 'не надсилати'), ('day', 'щовечора'), ('week', 'щотижня'), ('month', 'щомісяця')], _report, (v) async {
                  setState(() => _report = v);
                  if (v != 'off') await Alerts.requestPermission();
                }),
              ]),
              const SizedBox(height: 16),
              FilledButton(onPressed: _busy ? null : _save, child: const Text('Зберегти')),
              const SizedBox(height: 8),
              _section('Почати заново', 'Стосується лише вашого щоденника', [
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _reset(false),
                  icon: const Icon(Icons.restart_alt),
                  label: const Text('Скинути анкету й пройти заново'),
                ),
                const SizedBox(height: 6),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: kBad),
                  onPressed: _busy ? null : () => _reset(true),
                  icon: const Icon(Icons.delete_forever_outlined),
                  label: const Text('Видалити всі мої записи й анкету'),
                ),
              ]),
            ]),
    );
  }

  Widget _section(String title, String? hint, List<Widget> children) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              if (hint != null) ...[
                const SizedBox(height: 2),
                Text(hint, style: const TextStyle(color: kMuted, fontSize: 12)),
              ],
              const SizedBox(height: 8),
              ...children,
            ]),
          ),
        ),
      );

  Widget _label(String t) => Padding(
      padding: const EdgeInsets.only(bottom: 4), child: Text(t, style: const TextStyle(color: kMuted, fontSize: 13)));

  Widget _wrap(List<Widget> c) => Wrap(spacing: 6, runSpacing: 6, children: c);

  Widget _choices(List<(String, String)> items, String cur, ValueChanged<String> set) => _wrap([
        for (final i in items) ChoiceChip(label: Text(i.$2), selected: cur == i.$1, onSelected: (_) => set(i.$1)),
      ]);
}
