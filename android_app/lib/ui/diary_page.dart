import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/diary.dart';
import '../services/diary_health.dart';
import 'common.dart';
import 'diary_band_data.dart';
import 'diary_band_help.dart';
import 'diary_cards.dart';
import 'diary_help_page.dart';
import 'diary_setup_page.dart';

/// «Самопочуття»: швидкий запис (смайл самопочуття й настрою, симптоми, нотатка),
/// закономірності з сервера, графік за 60 днів і список записів.
class DiaryPage extends StatefulWidget {
  const DiaryPage({super.key});
  @override
  State<DiaryPage> createState() => _DiaryPageState();
}

class _DiaryPageState extends State<DiaryPage> with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  DateTime _day = _dateOnly(DateTime.now()); // який день показує вкладка «День»
  final _formKey = GlobalKey();
  bool _pastForm = false; // форма «додати відмітку за минулий день»
  final _vals = <String, int>{}; // шкала → 1..5 (well, mood, headache, sleep…)
  int? get _well => _vals['well'];
  int? get _mood => _vals['mood'];
  Map<String, int> get _scores => {
        for (final e in _vals.entries)
          if (e.key != 'well' && e.key != 'mood') e.key: e.value,
      };
  DiaryProfile _prof = DiaryProfile();
  bool _allSym = false;
  final _tags = <String>{};
  final _note = TextEditingController();
  final _name = TextEditingController();
  DateTime? _at; // null — зараз
  bool _busy = false, _loading = true;
  String? _err;
  DiaryList? _list;
  DiaryInsights? _ins;
  String? _person; // чий щоденник показуємо
  int _queued = 0;
  DiaryEntry? _ask; // недавній поганий запис без причини — спитати один раз
  final _askTags = <String>{};
  DiaryEntry? _edit; // редагуємо свій запис (тап по ньому в списку)
  DiaryNudge? _nudge; // «зараз буря — як ви?» (розумні питання)
  DiaryToday? _today; // прогноз на сьогодні
  List<DiaryMaybe> _maybe = const []; // «може бути пов'язано» після щойно відміченого симптому
  final _scroll = ScrollController();
  int? _chartDays; // 7 / 30 / 60; null — за замовчуванням (тиждень, поки записів мало)
  String _band = ''; // браслет: '' — не підключено, інакше підсумок останнього дня
  String _bandSt = ''; // available | update | missing
  List<Map<String, dynamic>> _bandDays = const []; // що отримано з Health Connect (по днях)

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _name.text = await Diary.myName();
    _prof = await Diary.cachedProfile();
    if (mounted) setState(() {});
    await _load();
  }

  @override
  void dispose() {
    _note.dispose();
    _name.dispose();
    _scroll.dispose();
    _tabs.dispose();
    super.dispose();
  }

  String? get _query {
    if (_person != null) return _person;
    final n = _name.text.trim();
    return n.isEmpty ? null : n;
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      await Diary.flush();
      await DiaryHealth.sync();
      final r = await Future.wait([Diary.list(days: 180, person: _query), Diary.insights(person: _query), Diary.profile()]);
      _list = r[0] as DiaryList;
      _ins = r[1] as DiaryInsights;
      _prof = r[2] as DiaryProfile;
      _nudge = null;
      _today = null;
      if (_list!.me == null || _person == _list!.me) {
        _today = await Diary.today().then<DiaryToday?>((v) => v).catchError((_) => null);
      }
      if (_prof.smart && (_list!.me == null || _person == _list!.me)) {
        _nudge = await Diary.nudge().catchError((_) => null);
      }
      if (_list!.me != null) _person ??= _list!.me;
      await _findAsk();
      if (_today != null) await DiaryWidgetSync.saveRisk(_today);
      DiaryWidgetSync.push(tip: DiaryWidgetSync.tipText(_ins!));
    } catch (e) {
      _err = '$e';
    }
    _queued = (await Diary.queue()).length;
    _band = await DiaryHealth.enabled() ? _orOn(await DiaryHealth.lastSummary()) : '';
    _bandDays = await DiaryHealth.days();
    if (_band.isEmpty && _bandSt.isEmpty) _bandSt = await DiaryHealth.status();
    if (mounted) setState(() => _loading = false);
    // перший візит без анкети — одразу помічник налаштування (один раз; далі — картка «Налаштуйте»)
    if (_err == null && _list != null && !_prof.done && (_list!.me == null || _person == _list!.me)) {
      final sp = await SharedPreferences.getInstance();
      if (!(sp.getBool('diary_intro_seen') ?? false) && mounted) {
        await sp.setBool('diary_intro_seen', true);
        _setup(wizard: true);
      }
    }
  }

  /// Один ненав'язливий запит: останній запис за добу, де було погано, а причину не вказано
  /// (зазвичай — відмітка з віджета). Відповіли чи пропустили — більше не питаємо.
  Future<void> _findAsk() async {
    final l = _list;
    _ask = null;
    _askTags.clear();
    if (l == null || (l.me != null && _person != l.me) || l.entries.isEmpty) return;
    if (!_prof.askWhy && !_prof.askPlace) return;
    final e = l.entries.last;
    if (DateTime.now().difference(e.time) > const Duration(hours: 24) || !e.needsAsk) return;
    if ((await Diary.asked()).contains(e.id)) return;
    _ask = e;
  }

  Future<void> _answerAsk({bool skip = false}) async {
    final e = _ask;
    if (e == null) return;
    await Diary.markAsked(e.id);
    setState(() => _ask = null);
    if (skip || _askTags.isEmpty) return;
    try {
      await Diary.update(e, tags: {...e.tags, ..._askTags}.toList());
      await _load();
    } catch (x) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$x')));
    }
  }

  void _setScale(String key, int? v) => setState(() {
        if (v == null) {
          _vals.remove(key);
        } else {
          _vals[key] = v;
        }
        if (!diaryLow(_well, _mood, _scores)) _tags.removeWhere((t) => t.startsWith('c_') || t.startsWith('p_'));
      });

  Future<void> _setup({bool? wizard}) async {
    final p = await Navigator.push<DiaryProfile>(
        context,
        MaterialPageRoute(
            builder: (_) => DiarySetupPage(initial: _prof.done ? _prof : null, wizard: wizard ?? !_prof.done)));
    if (p == null || !mounted) return;
    setState(() {
      _prof = p;
      _vals.removeWhere((k, _) => !p.rate.contains(k));
    });
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Збережено')));
  }

  Future<void> _save() async {
    // лише таблетка, «спортзал» чи лише симптом («сверблять очі») — теж відмітка (зі своїм часом);
    // смужки, яких не торкались, не записуються
    if (_vals.isEmpty && !_tags.any((t) => t.startsWith('m_') || t.startsWith('a_') || diarySymptoms.any((s) => s.$1 == t))) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Потягніть смужку або відмітьте, що турбує')));
      return;
    }
    setState(() => _busy = true);
    final name = _name.text.trim();
    final ed = _edit;
    if (ed == null) await (await SharedPreferences.getInstance()).setString(Diary.nameKey, name);
    try {
      var queued = false;
      if (ed != null) {
        // шкали, яких зараз немає в анкеті, лишаються як були
        final keep = {for (final s in ed.scores.entries) if (!_prof.rate.contains(s.key)) s.key: s.value};
        await Diary.update(ed,
            well: _well,
            mood: _mood,
            clearWell: _well == null,
            clearMood: _mood == null,
            scores: {...keep, ..._scores},
            tags: _tags.toList(),
            note: _note.text.trim(),
            at: _at);
      } else {
        final DiaryEntry? saved;
        (saved, queued) = await Diary.add(Diary.body(
            well: _well, mood: _mood, scores: _scores, tags: _tags.toList(), note: _note.text.trim(), at: _at, person: name));
        _maybe = saved?.maybe.where((m) => m.causes.isNotEmpty || m.hint.isNotEmpty).toList() ?? const [];
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ed != null
              ? 'Змінено'
              : queued
                  ? 'Збережено в телефоні — відправлю, щойно буде зв\'язок із сервером'
                  : 'Записано 💚')));
      _clearForm();
      _nudge = null;
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => _busy = false);
  }

  void _clearForm() => setState(() {
        _edit = null;
        _vals.clear();
        _tags.clear();
        _note.clear();
        _at = null;
        _pastForm = false;
      });

  /// Тап по своєму запису — форма вгорі заповнюється ним, «Зберегти» змінює запис.
  void _startEdit(DiaryEntry e) {
    setState(() {
      _edit = e;
      _vals
        ..clear()
        ..addAll({if (e.well != null) 'well': e.well!, if (e.mood != null) 'mood': e.mood!, ...e.scores});
      _tags
        ..clear()
        ..addAll(e.tags.where((t) => !e.scores.containsKey(t)));
      _note.text = e.note;
      _at = e.time;
      _allSym = true;
      _day = _dateOnly(e.time);
    });
    _tabs.animateTo(0);
    // форма під відмітками дня — прокрутити до неї
    WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(milliseconds: 350), () {
          final c = _formKey.currentContext;
          if (c != null && c.mounted) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 300));
        }));
  }

  /// Додати шкалу у форму (і на віджет, якщо там є місце) — зберігається в анкеті.
  Future<void> _addScale() async {
    final free = [for (final k in ['mood', ...diaryScores.map((s) => s.$1)]) if (!_prof.rate.contains(k)) k]
      ..sort((a, b) => a == 'irritable' ? -1 : b == 'irritable' ? 1 : 0);
    final k = await showModalBottomSheet<String>(
        context: context,
        builder: (c) => SafeArea(
              child: ListView(shrinkWrap: true, children: [
                const ListTile(title: Text('Що ще оцінювати щоразу?', style: TextStyle(fontWeight: FontWeight.w600))),
                for (final k in free)
                  ListTile(
                      leading: Text(diaryScale(k).$2, style: const TextStyle(fontSize: 22)),
                      title: Text(diaryScale(k).$1),
                      onTap: () => Navigator.pop(c, k)),
              ]),
            ));
    if (k == null || !mounted) return;
    try {
      final p = await Diary.saveProfile(DiaryProfile({..._prof.j, 'rate': [..._prof.rate, k]}));
      if (mounted) setState(() => _prof = p);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Не вдалося зберегти: $e')));
    }
  }

  Future<void> _pickTime() async {
    final now = DateTime.now();
    final d = await showDatePicker(
        context: context, firstDate: now.subtract(const Duration(days: 60)), lastDate: now, initialDate: _at ?? now);
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_at ?? now));
    if (t == null) return;
    final at = DateTime(d.year, d.month, d.day, t.hour, t.minute);
    setState(() => _at = at.isAfter(now) ? now : at);
  }

  Future<void> _delete(DiaryEntry e) async {
    final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
              title: const Text('Видалити запис?'),
              content: Text('${_fmtTime(e.time)} · ${diaryFaces[e.well ?? 0]} ${diaryFaces[e.mood ?? 0]}'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Ні')),
                FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Видалити')),
              ],
            ));
    if (ok != true) return;
    try {
      await Diary.delete(e.id);
      await _load();
    } catch (x) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$x')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = _list;
    final mine = l == null || l.me == null || _person == l.me;
    return Scaffold(
      appBar: AppBar(title: const Text('Самопочуття'), actions: [
        if (l != null && l.persons.length > 1)
          PopupMenuButton<String>(
            tooltip: 'Чий щоденник',
            icon: const Icon(Icons.people_alt_outlined),
            onSelected: (p) {
              setState(() => _person = p);
              _load();
            },
            itemBuilder: (_) => [
              for (final p in l.persons)
                CheckedPopupMenuItem(
                    value: p,
                    checked: p == (_person ?? _query ?? ''),
                    child: Text(p == l.me ? 'Мій щоденник' : (p.isEmpty ? '(без імені)' : p))),
            ],
          ),
        IconButton(
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DiaryHelpPage())),
            tooltip: 'Як це працює',
            icon: const Icon(Icons.help_outline)),
        IconButton(onPressed: _setup, tooltip: 'Налаштувати щоденник', icon: const Icon(Icons.tune)),
        IconButton(onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
      ], bottom: TabBar(controller: _tabs, tabs: const [Tab(text: 'День'), Tab(text: 'Загалом')])),
      body: TabBarView(controller: _tabs, children: [
        RefreshIndicator(onRefresh: _load, child: _dayView(l, mine)),
        RefreshIndicator(onRefresh: _load, child: _allView(l, mine)),
      ]),
    );
  }

  bool get _isToday => _day == _dateOnly(DateTime.now());

  List<DiaryEntry> _entriesOf(DateTime d) =>
      [for (final e in _list?.entries ?? const <DiaryEntry>[]) if (_dateOnly(e.time) == d) e]
        ..sort((a, b) => b.time.compareTo(a.time));

  /// Вкладка «День»: гортаємо дні; сьогодні — прогноз і форма, будь-який день — його відмітки й умови.
  Widget _dayView(DiaryList? l, bool mine) {
    final es = _entriesOf(_day);
    final form = mine && (_isToday || _edit != null || _pastForm);
    return ListView(controller: _scroll, padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      _dayStrip(),
      const SizedBox(height: 8),
      _daySummary(es),
      SectionTitle(es.isEmpty ? 'Відмітки' : 'Відмітки (${es.length})'),
      if (es.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(_isToday ? 'Сьогодні ще не відмічались.' : 'Цього дня відміток немає.',
              style: const TextStyle(color: kMuted)),
        )
      else
        for (final e in es) _entryTile(e, mine),
      if (_queued > 0)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Не відправлено: $_queued — дошлю, щойно буде зв\'язок із сервером',
              style: const TextStyle(color: kWarn, fontSize: 13)),
        ),
      const SizedBox(height: 8),
      if (_isToday && mine && !_prof.done && !_loading) _setupCard(),
      if (_isToday && _ask != null) _askCard(_ask!),
      if (_isToday && mine && _maybe.isNotEmpty && _edit == null) _maybeCard(),
      if (form) KeyedSubtree(key: _formKey, child: _entryCard(l)),
      if (mine && !form)
        OutlinedButton.icon(
            onPressed: () => setState(() {
                  _pastForm = true;
                  _at = DateTime(_day.year, _day.month, _day.day, 12);
                }),
            icon: const Icon(Icons.add),
            label: Text('Додати відмітку за ${_dayName(_day)}')),
      if (_isToday && mine && _edit == null) ...[
        if (_nudge != null) _nudgeCard(_nudge!),
        if (_today != null) ...[const SectionTitle('Прогноз на сьогодні'), _todayCard(_today!)],
      ],
    ]);
  }

  /// Вкладка «Загалом»: календар місяця, поради, висновки, графік, браслет, звіт — по всіх днях.
  Widget _allView(DiaryList? l, bool mine) => ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        if (l != null) DiaryMonthCard(entries: l.entries, onDay: (d) {
          setState(() => _day = d);
          _tabs.animateTo(0);
        }),
        if ((_ins?.advice ?? const []).isNotEmpty) DiaryAdviceCard(_ins!.advice, onAction: _adviceAction),
        const SectionTitle('Результати: що помічено у ваших записах'),
        _insightsCard(),
        if ((_ins?.sens ?? const []).isNotEmpty) _sensCard(_ins!.sens),
        if ((l?.entries.length ?? 0) > 0) _chartCard(l!),
        if (mine) _bandCard(),
        if (mine && _prof.sex == 'f')
          DiaryCycleCard(
            profile: _prof,
            onSave: _saveCycle,
          ),
        if (mine && (l?.entries.isNotEmpty ?? false))
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: OutlinedButton.icon(
              onPressed: _report,
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: const Text('Звіт для лікаря (за 30 днів, PDF)'),
            ),
          ),
      ]);

  static const _wd = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'нд'];
  static const _mon = ['січня', 'лютого', 'березня', 'квітня', 'травня', 'червня', 'липня', 'серпня', 'вересня',
    'жовтня', 'листопада', 'грудня'];

  String _dayName(DateTime d) {
    final today = _dateOnly(DateTime.now());
    if (d == today) return 'сьогодні';
    if (d == today.subtract(const Duration(days: 1))) return 'вчора';
    return '${_wd[d.weekday - 1]}, ${d.day} ${_mon[d.month - 1]}';
  }

  /// Перемикач днів: ◀ дата ▶ і тиждень з обличчями (середнє самопочуття дня), як у трекерах настрою.
  Widget _dayStrip() {
    final today = _dateOnly(DateTime.now());
    // тиждень, що містить вибраний день (пн–нд), але не далі за сьогодні
    final mon = _day.subtract(Duration(days: _day.weekday - 1));
    final week = [for (var i = 0; i < 7; i++) mon.add(Duration(days: i))];
    void go(DateTime d) {
      if (d.isAfter(today)) return;
      setState(() {
        _day = d;
        if (_edit == null) _pastForm = false;
      });
    }

    return Column(children: [
      Row(children: [
        IconButton(onPressed: () => go(_day.subtract(const Duration(days: 1))), icon: const Icon(Icons.chevron_left)),
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () async {
              final d = await showDatePicker(
                  context: context, firstDate: today.subtract(const Duration(days: 365)), lastDate: today, initialDate: _day);
              if (d != null) go(_dateOnly(d));
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.calendar_today_outlined, size: 16, color: kMuted),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                      _isToday ? 'Сьогодні, ${_day.day} ${_mon[_day.month - 1]}' : _dayName(_day)[0].toUpperCase() + _dayName(_day).substring(1),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
              ]),
            ),
          ),
        ),
        IconButton(
            onPressed: _isToday ? null : () => go(_day.add(const Duration(days: 1))), icon: const Icon(Icons.chevron_right)),
      ]),
      Row(children: [
        for (final d in week)
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: d.isAfter(today) ? null : () => go(d),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 2),
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  color: d == _day ? Theme.of(context).colorScheme.primary.withValues(alpha: .18) : null,
                  border: d == today ? Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: .5)) : null,
                ),
                child: Column(children: [
                  Text(_wd[d.weekday - 1], style: const TextStyle(fontSize: 11, color: kMuted)),
                  Text('${d.day}',
                      style: TextStyle(fontWeight: FontWeight.w600, color: d.isAfter(today) ? kMuted.withValues(alpha: .4) : null)),
                  const SizedBox(height: 2),
                  Text(_dayFace(d), style: const TextStyle(fontSize: 16)),
                ]),
              ),
            ),
          ),
      ]),
    ]);
  }

  String _dayFace(DateTime d) {
    final w = [for (final e in _entriesOf(d)) if (e.well != null) e.well!];
    if (w.isEmpty) return _entriesOf(d).isEmpty ? '·' : '•';
    return diaryFaces[(w.reduce((a, b) => a + b) / w.length).round().clamp(1, 5)];
  }

  /// Підсумок дня: середнє, симптоми, ліки, заняття; умови дня (тиск, буря, Місяць) і браслет.
  Widget _daySummary(List<DiaryEntry> es) {
    final w = [for (final e in es) if (e.well != null) e.well!];
    final m = [for (final e in es) if (e.mood != null) e.mood!];
    double? avg(List<int> v) => v.isEmpty ? null : v.reduce((a, b) => a + b) / v.length;
    final cnt = <String, int>{};
    for (final e in es) {
      for (final t in {...e.tags, ...e.scores.entries.where((s) => s.value <= diaryScoreThreshold(s.key) && s.key != 'well').map((s) => s.key)}) {
        if (t.startsWith('c_') || t.startsWith('p_') || t.startsWith('x_') || t.startsWith('d_')) continue;
        cnt[t] = (cnt[t] ?? 0) + 1;
      }
    }
    final syms = cnt.entries.where((x) => !x.key.startsWith('m_') && !x.key.startsWith('a_')).toList();
    final meds = cnt.entries.where((x) => x.key.startsWith('m_')).toList();
    final acts = cnt.entries.where((x) => x.key.startsWith('a_')).toList();
    // умови дня — з факторів відміток (тиск за добу, найбільший Kp, Місяць)
    num? f(String k, {bool max = false}) {
      final v = [for (final e in es) if (e.f[k] is num) e.f[k] as num];
      if (v.isEmpty) return null;
      return max ? v.reduce((a, b) => a > b ? a : b) : v.reduce((a, b) => a + b) / v.length;
    }

    final dk = '${_day.year}-${_day.month.toString().padLeft(2, '0')}-${_day.day.toString().padLeft(2, '0')}';
    final band = _bandDays.where((d) => d['day'] == dk).firstOrNull;
    final cond = <(String, String)>[
      if (f('dp24') != null) ('🌡️', 'тиск ${_signed(f('dp24'))} гПа/добу'),
      if (f('kp', max: true) != null) ('🧲', 'Kp до ${_d(f('kp', max: true)!.toDouble())}'),
      if (f('moon_ill') != null) ('🌙', 'Місяць ${f('moon_ill')!.round()} %'),
      if (f('co2') != null) ('🪟', 'CO₂ ${f('co2')!.round()} ppm'),
      if (band?['sleep_h'] != null) ('😴', 'сон ${_d((band!['sleep_h'] as num).toDouble())} год'),
      if (band?['steps'] != null) ('👟', '${band!['steps']} кроків'),
      if (band?['rhr'] != null) ('❤️', 'пульс ${band!['rhr']}'),
    ];
    if (es.isEmpty && cond.isEmpty) return const SizedBox.shrink();
    Widget chip(String t) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .5),
              borderRadius: BorderRadius.circular(8)),
          child: Text(t, style: const TextStyle(fontSize: 12)),
        );
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (es.isNotEmpty)
            Row(children: [
              if (avg(w) != null) ...[
                Text(diaryFaces[avg(w)!.round().clamp(1, 5)], style: const TextStyle(fontSize: 30)),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                      avg(w) != null
                          ? 'Самопочуття ${_d(avg(w))} з 5${avg(m) != null ? ' · настрій ${_d(avg(m))}' : ''}'
                          : 'Без оцінки самопочуття',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text('${es.length} ${es.length == 1 ? 'відмітка' : es.length < 5 ? 'відмітки' : 'відміток'}',
                      style: const TextStyle(fontSize: 12, color: kMuted)),
                ]),
              ),
            ]),
          if (syms.isNotEmpty || meds.isNotEmpty || acts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final x in [...syms, ...meds, ...acts])
                chip('${symptomLabel(x.key)}${x.value > 1 ? ' ×${x.value}' : ''}'),
            ]),
          ],
          if (cond.isNotEmpty) ...[
            const SizedBox(height: 10),
            const Text('Умови дня', style: TextStyle(fontSize: 12, color: kMuted)),
            const SizedBox(height: 4),
            Wrap(spacing: 6, runSpacing: 6, children: [for (final c in cond) chip('${c.$1} ${c.$2}')]),
          ],
        ]),
      ),
    );
  }

  Widget _scale(String title, int? v, ValueChanged<int?> set, [List<String> words = diaryWords]) =>
      DiaryRateSlider(title: title, value: v, onChanged: set, words: words);

  Future<void> _saveCycle(List<String> days) async {
    try {
      final p = await Diary.saveCycle(_prof, days);
      if (mounted) setState(() => _prof = p);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  /// Є відмічений симптом (чіпом або шкалою «помірно» і гірше) — тоді питаємо, коли турбувало.
  bool get _hasSymptom =>
      _tags.any((t) => diarySymptoms.any((s) => s.$1 == t)) ||
      _scores.entries.any((e) => e.value <= diaryScoreThreshold(e.key));

  Widget _entryCard(DiaryList? l) => Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Expanded(
                  child: Text(_edit == null ? 'Як ви зараз?' : 'Змінити запис ${_fmtTime(_edit!.time)}',
                      style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                ),
                if (_edit != null) TextButton(onPressed: _clearForm, child: const Text('Скасувати')),
              ]),
              const SizedBox(height: 10),
              for (final k in _prof.rate) ...[
                _scale(k == 'well' ? 'Самопочуття' : '${diaryScale(k).$2} ${diaryScale(k).$1}', _vals[k],
                    (v) => _setScale(k, v), diaryScale(k).$3),
                const SizedBox(height: 12),
              ],
              if (_prof.rate.length < diaryRateMax)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                      onPressed: _addScale,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(_prof.rate.contains('irritable') ? 'Ще шкала' : 'Ще шкала (напр. 😤 Дратівливість)')),
                ),
              const Text('Що турбує (необов\'язково)', style: TextStyle(color: kMuted, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: _symChips()),
              if (_hasSymptom) ...[
                const SizedBox(height: 12),
                const Text('Коли турбувало?', style: TextStyle(color: kMuted, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final d in diaryDurations)
                    ChoiceChip(
                      label: Text('${d.$3} ${d.$2}'),
                      selected: _tags.contains(d.$1),
                      onSelected: (on) => setState(() {
                        _tags.removeWhere((t) => t.startsWith('d_'));
                        if (on) _tags.add(d.$1);
                      }),
                    ),
                ]),
              ],
              if (diaryLow(_well, _mood, _scores) && (_prof.askWhy || _prof.askPlace)) ...[
                const SizedBox(height: 10),
                _whyBox(_tags),
              ],
              _moreBox(),
              const SizedBox(height: 10),
              TextField(
                controller: _note,
                maxLength: 500,
                decoration: const InputDecoration(hintText: 'Нотатка (необов\'язково)', counterText: '', isDense: true),
              ),
              const SizedBox(height: 8),
              // вузькі екрани (320 dp): ім'я й час — в одному рядку, кнопка — окремо на всю ширину
              Row(children: [
                if (l?.me == null && _edit == null)
                  Expanded(
                    child: TextField(
                      controller: _name,
                      maxLength: 30,
                      decoration: const InputDecoration(labelText: 'Хто', counterText: '', isDense: true),
                    ),
                  )
                else
                  const Spacer(),
                TextButton.icon(
                  onPressed: _pickTime,
                  icon: const Icon(Icons.schedule, size: 18),
                  label: Text(_at == null ? 'Зараз' : _fmtTime(_at!)),
                ),
              ]),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                    onPressed: _busy ? null : _save, child: Text(_edit == null ? 'Зберегти' : 'Зберегти зміни')),
              ),
            ],
          ),
        ),
      );

  /// Ліки, заняття й деталі — згорнуто під «＋», щоб анкета була короткою; обране видно в заголовку.
  Widget _moreBox() {
    final meds = _prof.meds, acts = _prof.acts;
    final picked = [
      for (final s in [...meds, ...acts, ...diaryExtras])
        if (_tags.contains(s.$1)) '${s.$3} ${s.$2}',
    ];
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: ValueKey('more${_edit?.id ?? 0}'),
        initiallyExpanded: picked.isNotEmpty,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: 6),
        title: Text(picked.isEmpty ? '＋ Ліки, заняття, деталі' : '＋ ${picked.join(', ')}',
            maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 13)),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Приймали ліки?', style: TextStyle(color: kMuted, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final m in meds) _chip(m, _tags)]),
              const SizedBox(height: 12),
              const Text('Чим займалися? (подивлюся, як це впливає того ж дня)', style: TextStyle(color: kMuted, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final a in acts) _chip(a, _tags)]),
              const SizedBox(height: 12),
              const Text('Детальніше', style: TextStyle(color: kMuted, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: [for (final s in diaryExtras) _chip(s, _tags)]),
              const SizedBox(height: 6),
              Text('Свого немає у списку? Додайте в налаштуваннях › «Свої ліки й заняття»',
                  style: TextStyle(color: kMuted.withValues(alpha: 0.8), fontSize: 11)),
            ]),
          ),
        ],
      ),
    );
  }

  /// Графік: тиждень, поки записів мало (видно збіги ще до висновків), далі — місяць; таблетки й заняття — мітками.
  Widget _chartCard(DiaryList l) {
    final daysSeen = (_ins?.days ?? 0);
    final days = _chartDays ?? (daysSeen < 14 ? 7 : 30);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionTitle('По днях'),
      Align(
        alignment: Alignment.centerRight,
        child: SegmentedButton<int>(
          showSelectedIcon: false,
          style: const ButtonStyle(visualDensity: VisualDensity.compact),
          segments: const [
            ButtonSegment(value: 7, label: Text('7 дн.')),
            ButtonSegment(value: 30, label: Text('30 дн.')),
            ButtonSegment(value: 60, label: Text('60 дн.')),
          ],
          selected: {days},
          onSelectionChanged: (s) => setState(() => _chartDays = s.first),
        ),
      ),
      const SizedBox(height: 6),
      Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 12, 12, 8),
          child: Column(children: [
            SizedBox(height: 190, child: CustomPaint(painter: _DiaryChart(l.entries, days), size: Size.infinite)),
            const SizedBox(height: 6),
            const Wrap(spacing: 10, runSpacing: 2, children: [
              _Legend(kGood, '━ самопочуття'),
              _Legend(Color(0xFFA78BFA), '━ настрій'),
              _Legend(Color(0xFF9E9E9E), '┅ тиск'),
              _Legend(kWarn, '💊 ліки'),
              _Legend(Color(0xFF4DD0E1), '▲ заняття'),
              _Legend(kBad, '● симптом'),
              _Legend(kMuted, '▮ буря Kp'),
            ]),
            if (daysSeen < 14)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text('Висновки — після 14 днів записів, а збіги видно вже тут: напр. ● симптом там, де ┅ тиск падає.',
                    style: TextStyle(color: kMuted, fontSize: 12)),
              ),
          ]),
        ),
      ),
    ]);
  }

  /// Браслет (Garmin, Samsung…) через Health Connect: сон, кроки, пульс спокою — для аналізу.
  /// Підключено → скільки днів отримано, за який період, міні-графік сну; тап → «Дані браслета».
  Widget _bandCard() {
    final on = _band.isNotEmpty;
    final none = on && _bandDays.isEmpty;
    final sleep = [for (final d in _bandDays.skip(_bandDays.length > 14 ? _bandDays.length - 14 : 0)) d['sleep_h'] as num?];
    String dd(String day) => day.length == 10 ? '${day.substring(8)}.${day.substring(5, 7)}' : day;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: on ? _bandData : null,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Text('⌚', style: TextStyle(fontSize: 22)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(on ? 'Браслет' : 'Браслет (Garmin, Samsung…)',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
                if (on) IconButton(tooltip: 'Оновити зараз', icon: const Icon(Icons.sync), onPressed: _bandSync),
                if (on) const Icon(Icons.chevron_right, color: kMuted),
              ]),
              const SizedBox(height: 4),
              if (!on)
                const Text('Сон, кроки й пульс спокою з годинника — щоб знайти, як вони на вас впливають.',
                    style: TextStyle(fontSize: 12, color: kMuted))
              else if (none)
                const Text('Підключено, але даних ще немає. Відкрийте, щоб побачити чому.',
                    style: TextStyle(fontSize: 13, color: Colors.orange))
              else ...[
                Text('Отримано ${_bandDays.length} дн. · ${dd(_bandDays.first['day'] as String)} – ${dd(_bandDays.last['day'] as String)}',
                    style: const TextStyle(fontSize: 13)),
                Text('Останнє: $_band', style: const TextStyle(fontSize: 12, color: kMuted)),
                const SizedBox(height: 6),
                SizedBox(
                  height: 26,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    const Text('😴 ', style: TextStyle(fontSize: 13)),
                    for (final v in sleep)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 1.5),
                          child: Container(
                              height: v == null ? 2 : (3 + 23 * (v / 10)).clamp(3, 26).toDouble(),
                              decoration: BoxDecoration(
                                  color: v == null
                                      ? kMuted.withValues(alpha: .3)
                                      : v < 6
                                          ? Colors.redAccent
                                          : v < 7
                                              ? Colors.amber
                                              : Colors.green,
                                  borderRadius: BorderRadius.circular(2))),
                        ),
                      ),
                  ]),
                ),
              ],
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (!on)
                  FilledButton.tonal(
                      onPressed: _bandSt == 'missing' ? _bandHelp : _bandConnect,
                      child: Text(_bandSt == 'missing' ? 'Налаштувати' : 'Підключити браслет')),
                if (on)
                  TextButton(onPressed: _bandData, child: const Text('Дані й що бере аналіз'))
                else
                  TextButton.icon(
                      onPressed: _bandHelp,
                      icon: const Icon(Icons.help_outline, size: 18),
                      label: const Text('Як підключити годинник')),
              ]),
            ]),
          ),
        ),
      ),
    );
  }

  Future<void> _adviceAction(String a) async {
    if (a != 'warn') return;
    try {
      _prof = await Diary.saveProfile(DiaryProfile({..._prof.j, 'warn': true}));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Попередження увімкнено')));
      }
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _bandData() async {
    final me = _list?.me;
    final mine = [
      for (final e in _list?.entries ?? const <DiaryEntry>[])
        if (me == null || e.person == me || e.person.isEmpty || e.person == _query) e
    ];
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => DiaryBandDataPage(entries: mine, links: _ins?.body)));
    await _bandRefresh();
  }

  Future<void> _bandRefresh() async {
    _band = await DiaryHealth.enabled() ? _orOn(await DiaryHealth.lastSummary()) : '';
    _bandDays = await DiaryHealth.days();
    if (mounted) setState(() {});
  }

  Future<void> _bandHelp() async {
    final go = await Navigator.of(context)
        .push<bool>(MaterialPageRoute(builder: (_) => DiaryBandHelpPage(connected: _band.isNotEmpty)));
    if (go == true && mounted) await _bandConnect();
  }

  Future<void> _bandConnect() async {
    try {
      final ok = await DiaryHealth.connect();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ok ? 'Браслет підключено' : 'Health Connect не дав дозволу — можна спробувати ще раз'),
          action: ok ? null : SnackBarAction(label: 'Інструкція', onPressed: _bandHelp)));
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Health Connect: $e')));
    }
  }

  Future<void> _bandSync() async {
    final n = await DiaryHealth.sync(force: true);
    final err = (await DiaryHealth.diag())['err'] != null;
    final have = (await DiaryHealth.days()).isNotEmpty;
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(n > 0
            ? 'Оновлено днів: $n'
            : err
                ? 'Не вдалося оновити дані браслета'
                : have
                    ? 'Дані браслета актуальні'
                    : 'Даних з браслета немає'),
        action: n > 0 || (have && !err) ? null : SnackBarAction(label: 'Чому?', onPressed: _bandData)));
    await _bandRefresh();
  }

  static String _orOn(String s) => s.isEmpty ? 'підключено' : s;

  Future<void> _report() async {
    try {
      final u = await Diary.reportLink(days: 30);
      if (!await launchUrl(u, mode: LaunchMode.externalApplication) && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Не вдалося відкрити браузер')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  /// Симптоми: спершу обрані в налаштуваннях (без тих, що оцінюються шкалою), решта — під «ще…».
  List<Widget> _symChips() {
    final pick = _prof.symptoms;
    final all = diarySymptoms.where((s) => !_prof.rate.contains(s.$1)).toList();
    final shown = pick.isEmpty || _allSym ? all : all.where((s) => pick.contains(s.$1) || _tags.contains(s.$1)).toList();
    return [
      for (final s in shown) _chip(s, _tags),
      if (pick.isNotEmpty && shown.length < all.length || _allSym && pick.isNotEmpty)
        ActionChip(
            label: Text(_allSym ? 'менше' : 'ще…'), onPressed: () => setState(() => _allSym = !_allSym)),
    ];
  }

  Widget _todayCard(DiaryToday d) => DiaryTodayCard(d);

  Widget _sensCard(List<DiarySens> sv) => DiarySensCard(sv);

  /// Після запису симптому: що з поточних умов могло його спричинити («очі — сухе повітря 28 %»).
  Widget _maybeCard() => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Card(
          color: kAccent.withValues(alpha: 0.10),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 6, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Expanded(
                    child: Text('Може бути пов\'язано', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600))),
                IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Закрити',
                    onPressed: () => setState(() => _maybe = const [])),
              ]),
              for (final m in _maybe) ...[
                Text(m.name, style: const TextStyle(fontWeight: FontWeight.w600)),
                if (m.causes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 6),
                    child: Text(m.hint, style: const TextStyle(color: kMuted, fontSize: 13)),
                  ),
                for (final c in m.causes)
                  Padding(
                    padding: const EdgeInsets.only(top: 2, bottom: 6),
                    child: Text('${c.emoji} ${c.what}${c.tip.isEmpty ? '' : ' — ${c.tip}'}',
                        style: const TextStyle(fontSize: 13)),
                  ),
              ],
              const Text('Це підказка, не діагноз. Чи це справді так у вас — покажуть записи в «Результатах».',
                  style: TextStyle(color: kMuted, fontSize: 12)),
            ]),
          ),
        ),
      );

  Widget _nudgeCard(DiaryNudge n) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Card(
          color: kAccent.withValues(alpha: 0.10),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(n.title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              Text(n.body, style: const TextStyle(color: kMuted, fontSize: 13)),
              if (n.keys.any((k) => !_prof.rate.contains(k))) ...[
                const SizedBox(height: 10),
                for (final k in n.keys.where((k) => !_prof.rate.contains(k)))
                  _scale('${diaryScale(k).$2} ${diaryScale(k).$1}', _vals[k], (v) => _setScale(k, v), diaryScale(k).$3),
              ],
            ]),
          ),
        ),
      );

  Widget _setupCard() => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Card(
          color: kAccent.withValues(alpha: 0.10),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Налаштуйте щоденник під себе', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text(
                  'Пів хвилини: що вас турбує, що оцінювати щоразу (напр. головний біль і сон), '
                  'що перевіряти, нагадування. Тоді тут буде лише важливе саме вам.',
                  style: TextStyle(color: kMuted, fontSize: 13)),
              const SizedBox(height: 8),
              Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.tonal(onPressed: _setup, child: const Text('Налаштувати'))),
            ]),
          ),
        ),
      );

  Widget _chip((String, String, String) s, Set<String> sel) => FilterChip(
        label: Text('${s.$3} ${s.$2}'),
        selected: sel.contains(s.$1),
        onSelected: (on) => setState(() => on ? sel.add(s.$1) : sel.remove(s.$1)),
      );

  /// «З чим пов'язуєте?» + «Де були?» — лише коли погано, усе можна пропустити.
  Widget _whyBox(Set<String> sel) => Container(
        width: double.infinity,
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(border: Border.all(color: Colors.white12), borderRadius: BorderRadius.circular(10)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (_prof.askWhy) ...[
            const Text('З чим пов\'язуєте? (можна пропустити)', style: TextStyle(color: kMuted, fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [for (final s in diaryCauses) _chip(s, sel)]),
          ],
          if (_prof.askWhy && _prof.askPlace) const SizedBox(height: 10),
          if (_prof.askPlace) ...[
            const Text('Де були останні години?', style: TextStyle(color: kMuted, fontSize: 13)),
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [for (final s in diaryPlaces) _chip(s, sel)]),
          ],
        ]),
      );

  Widget _askCard(DiaryEntry e) {
    final today = DateUtils.isSameDay(e.time, DateTime.now());
    final hhmm = _fmtTime(e.time).split(' ').last;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        color: kAccent.withValues(alpha: 0.10),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${today ? 'Сьогодні' : 'Учора'} о $hhmm було ${diaryFaces[e.well ?? e.mood ?? 0]} — що могло вплинути?',
                style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            const Text('Одне коротке питання, щоб відрізнити погоду від стресу чи недосипу.',
                style: TextStyle(color: kMuted, fontSize: 12)),
            const SizedBox(height: 10),
            _whyBox(_askTags),
            const SizedBox(height: 8),
            Row(children: [
              TextButton(onPressed: () => _answerAsk(skip: true), child: const Text('Пропустити')),
              const Spacer(),
              FilledButton(onPressed: _askTags.isEmpty ? null : () => _answerAsk(), child: const Text('Готово')),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _insightsCard() {
    final ins = _ins;
    Widget body;
    if (_loading && ins == null) {
      body = const Center(child: Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator()));
    } else if (ins == null) {
      body = Text(_err ?? 'Немає даних', style: const TextStyle(color: kWarn));
    } else if (!ins.ready) {
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Спостерігаємо днів: ${ins.days} з ${ins.needDays} потрібних для перших висновків '
            '(записів: ${ins.n}). Відмічайте скільки завгодно разів на день — рахуються дні.'),
        const SizedBox(height: 8),
        LinearProgressIndicator(
            value: min(1, ins.days / max(1, ins.needDays)), minHeight: 6, borderRadius: BorderRadius.circular(4)),
        const SizedBox(height: 8),
        const Text(
            'Відмічайте щодня, а краще двічі — вранці й увечері. Тиск, погоду, магнітні бурі й Місяць сервер додасть сам. '
            'Найшвидше — віджетом «Як ви?» на головному екрані.',
            style: TextStyle(color: kMuted, fontSize: 13)),
      ]);
    } else if (ins.findings.isEmpty) {
      body = Text('Записів: ${ins.n}. Поки нічого помітного: самопочуття не залежить від погоди, бур чи Місяця '
          'більше, ніж буває випадково. Це теж результат 🙂');
    } else {
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
            'Записів: ${ins.n}. Середнє самопочуття ${_d(ins.avgWell)}, настрій ${_d(ins.avgMood)}. '
            'Перевірено зв\'язків: ${ins.tested}.',
            style: const TextStyle(color: kMuted, fontSize: 13)),
        const SizedBox(height: 8),
        for (final f in ins.findings) _finding(f),
        if (ins.causesText.isNotEmpty) Text(ins.causesText, style: const TextStyle(color: kMuted, fontSize: 13)),
      ]);
    }
    if (ins != null && ins.beliefs.isNotEmpty) {
      const icon = {'yes': '✅', 'maybe': '🤔', 'no': '➖', 'no_data': '❔', 'wait': '⏳', 'off': '⏸️'};
      body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        body,
        const SizedBox(height: 10),
        const Text('Ваші здогадки', style: TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        for (final b in ins.beliefs)
          Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('${icon[b.verdict] ?? ''} ${b.text}')),
      ]);
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          body,
          const SizedBox(height: 8),
          const Text('Це статистика ваших записів, а не діагноз: збіг не означає причину.',
              style: TextStyle(color: kMuted, fontSize: 12)),
        ]),
      ),
    );
  }

  Widget _finding(DiaryFinding f) {
    final c = switch (f.strength) { 'strong' => kGood, 'medium' => kAccent, _ => kMuted };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        border: Border(left: BorderSide(color: c, width: 4)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(f.text),
        const SizedBox(height: 2),
        Text('${f.strengthText} · ${f.n} записів', style: TextStyle(color: c, fontSize: 12)),
      ]),
    );
  }

  Widget _entryTile(DiaryEntry e, bool mine) {
    // умови (тиск, Kp, Місяць) — у підсумку дня, тут лише те, що відмітили; сильніше — вище, «немає» не показуємо
    final sc = e.scores.entries.where((s) => !(s.value == 5 && diaryScale(s.key).$3 == diaryPainWords)).toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final tagText = [
      for (final s in sc) '${diaryScale(s.key).$2} ${diaryScale(s.key).$1}: ${diaryScale(s.key).$3[s.value].toLowerCase()}',
      ...e.tags.where((t) => !e.scores.containsKey(t)).map(symptomLabel),
    ];
    final sub = [
      if (tagText.isNotEmpty) tagText.join(', '),
      if (e.note.isNotEmpty) e.note,
    ].join('\n');
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        dense: true,
        leading: Text('${diaryFaces[e.well ?? 0]}${diaryFaces[e.mood ?? 0]}', style: const TextStyle(fontSize: 22)),
        title: Text(_hm(e.time), style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: sub.isEmpty ? null : Text(sub, style: const TextStyle(color: kMuted)),
        onTap: mine && !e.pending ? () => _startEdit(e) : null,
        trailing: mine && !e.pending
            ? Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(tooltip: 'Змінити', icon: const Icon(Icons.edit_outlined, size: 20), onPressed: () => _startEdit(e)),
                IconButton(tooltip: 'Видалити', icon: const Icon(Icons.delete_outline, size: 20), onPressed: () => _delete(e)),
              ])
            : null,
      ),
    );
  }
}

String _d(double? v) => v == null ? '—' : v.toStringAsFixed(1).replaceAll('.', ',');
String _signed(Object? v) {
  final n = (v as num).toDouble();
  return '${n > 0 ? '+' : n < 0 ? '−' : ''}${n.abs().toStringAsFixed(1).replaceAll('.', ',')}';
}

DateTime _dateOnly(DateTime t) => DateTime(t.year, t.month, t.day);

String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String _fmtTime(DateTime t) {
  String p(int v) => v.toString().padLeft(2, '0');
  return '${p(t.day)}.${p(t.month)} ${p(t.hour)}:${p(t.minute)}';
}

class _Legend extends StatelessWidget {
  const _Legend(this.color, this.text);
  final Color color;
  final String text;
  @override
  Widget build(BuildContext context) => Text(text, style: TextStyle(color: color, fontSize: 11));
}

/// Денні середні самопочуття/настрою, тиск (пунктир), Kp стовпчиками, мітки ліків, занять і симптомів.
class _DiaryChart extends CustomPainter {
  _DiaryChart(this.es, [this.days = 60]);
  final List<DiaryEntry> es;
  final int days;

  @override
  void paint(Canvas c, Size s) {
    const l = 26.0, b = 40.0, t = 6.0;
    final now = DateTime.now();
    final t0 = DateTime(now.year, now.month, now.day).subtract(Duration(days: this.days - 1));
    final span = now.difference(t0).inMinutes.toDouble();
    double x(DateTime d) => l + d.difference(t0).inMinutes / span * (s.width - l);
    double y(double v) => t + (5 - v) / 4 * (s.height - t - b);
    final grid = Paint()
      ..color = Colors.white10
      ..strokeWidth = 1;
    for (var v = 1; v <= 5; v++) {
      c.drawLine(Offset(l, y(v.toDouble())), Offset(s.width, y(v.toDouble())), grid);
      final tp = TextPainter(text: TextSpan(text: diaryFaces[v], style: const TextStyle(fontSize: 11)), textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(c, Offset(0, y(v.toDouble()) - tp.height / 2));
    }
    final days = <DateTime, List<DiaryEntry>>{};
    for (final e in es) {
      final d = DateTime(e.time.year, e.time.month, e.time.day);
      if (d.isBefore(t0)) continue;
      days.putIfAbsent(d, () => []).add(e);
    }
    final keys = days.keys.toList()..sort();
    for (final d in keys) {
      final kps = days[d]!.map((e) => (e.f['kp'] as num?)?.toDouble()).whereType<double>();
      if (kps.isEmpty) continue;
      final kp = kps.reduce(max);
      final h = max(2.0, kp / 9 * 16);
      c.drawRect(Rect.fromLTWH(x(d.add(const Duration(hours: 12))) - 2.5, s.height - h, 5, h),
          Paint()..color = kp >= 5 ? kBad : (kp >= 4 ? kWarn : kGood.withValues(alpha: 0.5)));
    }
    // тиск — пунктиром у власному масштабі
    final ps = <Offset>[];
    final pv = <(DateTime, double)>[];
    for (final d in keys) {
      final p = days[d]!.map((e) => (e.f['p'] as num?)?.toDouble()).whereType<double>().toList();
      if (p.isNotEmpty) pv.add((d, p.reduce((a, b) => a + b) / p.length));
    }
    if (pv.length >= 2) {
      final lo = pv.map((e) => e.$2).reduce(min), hi = pv.map((e) => e.$2).reduce(max);
      final sp = max(hi - lo, 1.0);
      for (final (d, v) in pv) {
        ps.add(Offset(x(d.add(const Duration(hours: 12))), t + (hi - v) / sp * (s.height - t - b)));
      }
      final paint = Paint()
        ..color = const Color(0xFF9E9E9E)
        ..strokeWidth = 1.2;
      for (var i = 0; i + 1 < ps.length; i++) {
        final a = ps[i], z = ps[i + 1];
        const n = 8;
        for (var k = 0; k < n; k += 2) {
          c.drawLine(Offset.lerp(a, z, k / n)!, Offset.lerp(a, z, (k + 1) / n)!, paint);
        }
      }
    }
    // мітки під графіком: ліки (💊), заняття (▲), симптом (●) — у час запису
    for (final e in es) {
      if (e.time.isBefore(t0)) continue;
      final xx = x(e.time);
      if (e.tags.any((g) => g.startsWith('m_'))) {
        final tp = TextPainter(text: const TextSpan(text: '💊', style: TextStyle(fontSize: 9)), textDirection: TextDirection.ltr)
          ..layout();
        tp.paint(c, Offset(xx - tp.width / 2, s.height - b + 1));
      }
      if (e.tags.any((g) => g.startsWith('a_'))) {
        final p = Path()
          ..moveTo(xx, s.height - b + 13)
          ..lineTo(xx - 4, s.height - b + 20)
          ..lineTo(xx + 4, s.height - b + 20)
          ..close();
        c.drawPath(p, Paint()..color = const Color(0xFF4DD0E1));
      }
      final sym = e.tags.any((g) => !g.contains('_') && g.isNotEmpty) ||
          e.scores.entries.any((sc) => sc.value <= diaryScoreThreshold(sc.key));
      if (sym) c.drawCircle(Offset(xx + 6, s.height - b + 17), 2.5, Paint()..color = kBad);
    }
    for (final (k, col) in [('well', kGood), ('mood', const Color(0xFFA78BFA))]) {
      final pts = <Offset>[];
      for (final d in keys) {
        final v = days[d]!.map((e) => k == 'well' ? e.well : e.mood).whereType<int>().toList();
        if (v.isEmpty) continue;
        pts.add(Offset(x(d.add(const Duration(hours: 12))), y(v.reduce((a, b) => a + b) / v.length)));
      }
      if (pts.isEmpty) continue;
      final p = Paint()
        ..color = col
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke;
      c.drawPath(Path()..addPolygon(pts, false), p);
      for (final o in pts) {
        c.drawCircle(o, 2.5, Paint()..color = col);
      }
    }
  }

  @override
  bool shouldRepaint(_DiaryChart o) => o.es != es || o.days != days;
}
