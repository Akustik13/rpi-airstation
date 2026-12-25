import 'package:material_ui/material_ui.dart';

import '../services/alerts.dart';
import '../services/diary.dart';
import 'common.dart';

/// Одноразове налаштування щоденника: що людину турбує, що оцінювати щоразу (саме ці шкали
/// показує віджет), у що вона вірить, що система враховує сама, нагадування й звіти.
/// Усе необов'язкове й приватне: профіль бачить лише сама людина. Повертає збережений профіль.
class DiarySetupPage extends StatefulWidget {
  const DiarySetupPage({super.key, this.initial, this.wizard = false, this.only});
  final DiaryProfile? initial;

  /// Лише один розділ анкети (напр. «Нагадування й звіти» зі сторінки «Сповіщення»); решта зберігається як була.
  final String? only;

  /// Помічник: вступ і анкета по кроках з поясненнями (перший запуск, після «Почати заново»).
  final bool wizard;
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
  final _own = <(String, String, String)>[]; // свої ліки й заняття: (m_u1|a_u1, назва, емодзі)
  final _chk = <int>[]; // «як ви?» о цих годинах; порожньо — вимкнено
  bool _chkOn = false;
  late bool _wizard = widget.wizard && widget.only == null;
  int _stepI = 0; // 0 — вступ, далі кроки анкети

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
    _mode = p.done || p.j['mode'] != null ? p.mode : 'proactive'; // новим — рекомендований
    _warn = p.warn;
    _remindH = const [12, 24, 48, 72].contains(p.remindH) ? p.remindH : 24;
    _report = p.report;
    _own.addAll(p.own);
    _chk.addAll(p.checkins.isEmpty ? const [9, 14, 20] : p.checkins);
    _chkOn = p.checkins.isNotEmpty;
    if (mounted) setState(() => _loading = false);
  }

  void _addOwn(String kind) {
    if (_own.length >= 20) return;
    var n = 1;
    while (_own.any((o) => o.$1 == '${kind}_u$n')) {
      n++;
    }
    setState(() => _own.add(('${kind}_u$n', '', kind == 'm' ? '💊' : '⭐')));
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
      'own': [
        for (final o in _own)
          if (o.$2.trim().isNotEmpty) {'key': o.$1, 'name': o.$2.trim(), 'emoji': o.$3},
      ],
      'checkins': _chkOn ? (_chk.toSet().toList()..sort()) : <int>[],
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
      _wizard = true;
      _stepI = 0;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(all ? 'Видалено записів: $n. Заповніть анкету заново' : 'Анкету скинуто — заповніть заново')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => _busy = false);
  }

  /// Розділи анкети: (заголовок, підказка, вміст). У звичайному вигляді — усі одразу, у помічнику — по одному.
  List<(String, String?, List<Widget>)> _steps() => [
    ('Режим роботи', 'Наскільки активно щоденник стежить і питає. Змінити можна будь-коли.', [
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
    ('Про вас', null, [
      _label('Вік'),
      _choices([...diaryAges, ('', 'не вказувати')], _age, (v) => setState(() => _age = v)),
      const SizedBox(height: 8),
      _label('Стать'),
      _choices([...diarySexes, ('', 'не вказувати')], _sex, (v) => setState(() => _sex = v)),
    ]),
    ('Спосіб життя', 'Допоможе відрізнити вплив погоди від звичок', [
      for (final q in diaryLifestyle) ...[
        _label(q.$2),
        _choices([...q.$3, ('', 'не вказувати')], _life[q.$1] ?? '', (v) => setState(() => _life[q.$1] = v)),
        const SizedBox(height: 8),
      ],
    ]),
    ('Що вас стосується?', 'Підкажу, що відстежувати', [
      _wrap([
        for (final c in diaryConditions)
          FilterChip(
              label: Text('${c.$3} ${c.$2}'),
              selected: _cond.contains(c.$1),
              onSelected: (on) => _toggleCond(c.$1, on)),
      ]),
    ]),
    ('Що оцінювати щоразу', 'Від «дуже погано» до «чудово». Саме ці шкали буде на віджеті «Як ви?» (до $diaryRateMax).', [
      _wrap([
        for (final k in ['well', 'mood', for (final s in diaryScores) s.$1])
          FilterChip(
            label: Text('${diaryScale(k).$2} ${k == 'well' ? 'Загальне самопочуття' : diaryScale(k).$1}'),
            selected: _rate.contains(k),
            onSelected: k == 'well' ? null : (on) => _toggleRate(k, on),
          ),
      ]),
    ]),
    ('Що ще можна відмітити', 'Ці симптоми покажу першими, решта — під «ще…»', [
      _wrap([
        for (final s in diarySymptoms.where((s) => !_rate.contains(s.$1)))
          FilterChip(
              label: Text('${s.$3} ${s.$2}'),
              selected: _sym.contains(s.$1),
              onSelected: (on) => setState(() => on ? _sym.add(s.$1) : _sym.remove(s.$1))),
      ]),
    ]),
    ('Що, на вашу думку, на вас впливає?', 'Перевірю за вашими записами й чесно скажу, видно це чи ні', [
      _wrap([
        for (final b in diaryBeliefs)
          FilterChip(
              label: Text('${b.$3} ${b.$2}'),
              selected: _bel.contains(b.$1),
              onSelected: (on) => setState(() => on ? _bel.add(b.$1) : _bel.remove(b.$1))),
      ]),
    ]),
    ('Що система враховує сама', 'Додається до кожного запису автоматично. Вимкніть, що вам не цікаво.', [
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
    ('Свої ліки й заняття', 'Чого немає у списку — додайте: з\'явиться у формі запису й у віджеті', [
      for (var i = 0; i < _own.length; i++)
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            SizedBox(
                width: 64,
                child: Text(_own[i].$1.startsWith('m_') ? 'ліки' : 'заняття',
                    style: const TextStyle(color: kMuted, fontSize: 12))),
            SizedBox(
              width: 44,
              child: TextFormField(
                initialValue: _own[i].$3,
                maxLength: 8,
                textAlign: TextAlign.center,
                decoration: const InputDecoration(counterText: '', isDense: true),
                onChanged: (v) => _own[i] = (_own[i].$1, _own[i].$2, v),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextFormField(
                key: ValueKey(_own[i].$1),
                initialValue: _own[i].$2,
                maxLength: 30,
                decoration: const InputDecoration(hintText: 'назва', counterText: '', isDense: true),
                onChanged: (v) => _own[i] = (_own[i].$1, v, _own[i].$3),
              ),
            ),
            IconButton(
                tooltip: 'Прибрати',
                icon: const Icon(Icons.close, size: 18),
                onPressed: () => setState(() => _own.removeAt(i))),
          ]),
        ),
      if (_own.isEmpty) const Text('Поки немає', style: TextStyle(color: kMuted, fontSize: 12)),
      _wrap([
        ActionChip(label: const Text('＋ ліки'), onPressed: () => _addOwn('m')),
        ActionChip(label: const Text('＋ заняття'), onPressed: () => _addOwn('a')),
      ]),
    ]),
    ('Коли погано', 'Одне коротке питання, щоб відрізнити погоду від стресу чи недосипу', [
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
    ('Нагадування й звіти', 'Сповіщення на цьому телефоні, лише вдень (9:00–21:00)', [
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
        value: _chkOn,
        onChanged: (v) async {
          setState(() => _chkOn = v);
          if (v) await Alerts.requestPermission();
        },
        title: const Text('«Як ви?» у звичні години'),
        subtitle: const Text(
            'Сповіщення з кнопками «погано / так собі / добре» — відповідь записується одразу, з часом. '
            'Так у щоденнику будуть і добрі дні, і висновки будуть чесніші.',
            style: TextStyle(color: kMuted, fontSize: 12)),
      ),
      if (_chkOn) ...[
        _label('О котрій питати (до 3)'),
        _wrap([
          for (final h in const [7, 8, 9, 10, 12, 13, 14, 15, 17, 18, 19, 20, 21, 22])
            FilterChip(
              label: Text('$h:00'),
              selected: _chk.contains(h),
              onSelected: (on) => setState(() {
                if (on && _chk.length >= 3) _chk.removeAt(0);
                on ? _chk.add(h) : _chk.remove(h);
              }),
            ),
        ]),
        const SizedBox(height: 8),
      ],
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
      ];

  /// Навіщо кожен крок — пояснення в помічнику.
  static const _why = {
    'Режим роботи': 'Це головне: наскільки активно щоденник стежить за погодою, бурями й повітрям і чи питає вас сам. '
        'Не знаєте — оберіть проактивний: питає мало і лише про ваше.',
    'Про вас': 'Вік і стать впливають на те, як ми реагуємо на погоду (напр. перепади тиску). Можна не вказувати.',
    'Спосіб життя': 'Щоб відрізнити вплив погоди від звичок: після вечора з алкоголем чи без сну голова болить і без '
        'магнітної бурі. Звички враховуються в аналізі, а не оцінюються.',
    'Що вас стосується?': 'Мігрені, тиск, суглоби, алергія… Від цього залежить, що підказати відстежувати і про які '
        'ризики попереджати першими.',
    'Що оцінювати щоразу': 'Ваші шкали 1–5 — головне для пошуку закономірностей. Загальне самопочуття завжди, плюс до 3 '
        'ваших (напр. головний біль і сон). Саме їх покаже віджет.',
    'Що ще можна відмітити': 'Симптоми, які відмічаєте лише коли є. Їх покажу першими у формі запису.',
    'Що, на вашу думку, на вас впливає?': 'Ваші здогадки. Щоденник перевірить кожну на ваших записах і чесно скаже: '
        'впливає, ні, чи ще не ясно.',
    'Що система враховує сама': 'Погода, тиск, бурі, Місяць, повітря в кімнаті додаються автоматично — вам нічого '
        'вводити не треба. Вимкніть те, що вам не цікаво.',
    'Свої ліки й заняття': 'Напр. «Ібупрофен» чи «Басейн». Аналіз рахує їх так само, як стандартні.',
    'Коли погано': 'Одне коротке питання, щоб відрізнити погоду від стресу чи недосипу. Можна пропускати.',
    'Нагадування й звіти': 'Що й коли повідомляти на цьому телефоні. Усе лише вдень і не частіше, ніж раз на день на подію.',
  };

  Widget _wizardView() {
    final steps = _steps();
    final n = steps.length;
    final last = _stepI == n;
    Widget body;
    if (_stepI == 0) {
      body = ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const SizedBox(height: 8),
        const Text('💚', style: TextStyle(fontSize: 48), textAlign: TextAlign.center),
        const SizedBox(height: 8),
        const Text('Щоденник самопочуття', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        const Text(
            'Допоможе з\'ясувати, що саме впливає на ваше самопочуття: перепади тиску, магнітні бурі, Місяць, спека, '
            'сухе чи задушливе повітря, пил, пилок — чи, може, звички й недосип.',
            style: TextStyle(height: 1.4)),
        const SizedBox(height: 12),
        for (final (e, t) in const [
          ('✍️', 'Ви відмічаєте, як почуваєтесь — кілька секунд, 1–2 рази на день'),
          ('📡', 'Погоду, тиск, бурі й повітря система додає сама'),
          ('🧮', 'Після ~2 тижнів покаже, що на вас справді впливає, а що ні'),
          ('💡', 'Щодня — короткий прогноз і на що звернути увагу'),
        ])
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 32, child: Text(e, style: const TextStyle(fontSize: 18))),
              Expanded(child: Text(t)),
            ]),
          ),
        const SizedBox(height: 12),
        Text('Далі — $n коротких кроків, близько хвилини. Усе необов\'язково й видно лише вам; змінити можна будь-коли.',
            style: const TextStyle(color: kMuted, fontSize: 13)),
      ]);
    } else {
      final st = steps[_stepI - 1];
      body = ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        Text('Крок $_stepI з $n', style: const TextStyle(color: kMuted, fontSize: 12)),
        const SizedBox(height: 4),
        Text(st.$1, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
        if (_why[st.$1] != null)
          Container(
            margin: const EdgeInsets.only(top: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: kAccent.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(10)),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Icon(Icons.lightbulb_outline, color: kAccent, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(_why[st.$1]!, style: const TextStyle(fontSize: 13, height: 1.35))),
            ]),
          ),
        if (st.$2 != null) ...[
          const SizedBox(height: 8),
          Text(st.$2!, style: const TextStyle(color: kMuted, fontSize: 12)),
        ],
        const SizedBox(height: 12),
        ...st.$3,
      ]);
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Налаштування щоденника'), actions: [
        if (!last && _stepI > 0)
          TextButton(onPressed: _busy ? null : _save, child: const Text('Пропустити')),
      ]),
      body: Column(children: [
        LinearProgressIndicator(value: _stepI / n, minHeight: 3),
        Expanded(child: body),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
              Flexible(
                child: _stepI > 0
                    ? TextButton(onPressed: () => setState(() => _stepI--), child: const Text('Назад'))
                    : TextButton(
                        onPressed: () => setState(() => _wizard = false),
                        child: const Text('Усе на одній сторінці', overflow: TextOverflow.ellipsis)),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _busy ? null : (last ? _save : () => setState(() => _stepI++)),
                child: Text(_stepI == 0 ? 'Почнімо' : last ? 'Готово' : 'Далі'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_wizard && !_loading) return _wizardView();
    return Scaffold(
      appBar: AppBar(title: Text(widget.only ?? 'Налаштування щоденника'), actions: [
        TextButton(onPressed: _busy || _loading ? null : _save, child: const Text('Зберегти')),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
              if (widget.only == null)
                const Text('Усе необов\'язково й видно лише вам. Від цього залежить, що показувати, про що питати '
                    'і що перевіряти першим.', style: TextStyle(color: kMuted, fontSize: 13)),
              for (final st in _steps())
                if (widget.only == null || st.$1 == widget.only) _section(st.$1, st.$2, st.$3),
              const SizedBox(height: 16),
              FilledButton(onPressed: _busy ? null : _save, child: const Text('Зберегти')),
              const SizedBox(height: 8),
              if (widget.only == null)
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
