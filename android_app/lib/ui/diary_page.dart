import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/diary.dart';
import 'common.dart';
import 'diary_help_page.dart';
import 'diary_setup_page.dart';

/// «Самопочуття»: швидкий запис (смайл самопочуття й настрою, симптоми, нотатка),
/// закономірності з сервера, графік за 60 днів і список записів.
class DiaryPage extends StatefulWidget {
  const DiaryPage({super.key});
  @override
  State<DiaryPage> createState() => _DiaryPageState();
}

class _DiaryPageState extends State<DiaryPage> {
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
      final r = await Future.wait([Diary.list(person: _query), Diary.insights(person: _query), Diary.profile()]);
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
    if (_vals.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Оберіть, як ви почуваєтесь')));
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
    });
    if (_scroll.hasClients) _scroll.animateTo(0, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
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
      ]),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          controller: _scroll,
          padding: const EdgeInsets.all(16),
          children: [
            if (mine && !_prof.done && !_loading) _setupCard(),
            if (mine && _maybe.isNotEmpty && _edit == null) _maybeCard(),
            if (mine && _today != null && _edit == null) _todayCard(_today!),
            if (mine && _nudge != null && _edit == null) _nudgeCard(_nudge!),
            if (_ask != null) _askCard(_ask!),
            if (mine) _entryCard(l),
            if (_queued > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Не відправлено: $_queued — дошлю, щойно буде зв\'язок із сервером',
                    style: const TextStyle(color: kWarn, fontSize: 13)),
              ),
            const SectionTitle('Результати: що помічено у ваших записах'),
            _insightsCard(),
            if ((_ins?.sens ?? const []).isNotEmpty) _sensCard(_ins!.sens),
            if ((l?.entries.length ?? 0) > 1) ...[
              const SectionTitle('Останні 60 днів'),
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 12, 12, 8),
                  child: Column(children: [
                    SizedBox(height: 170, child: CustomPaint(painter: _DiaryChart(l!.entries), size: Size.infinite)),
                    const SizedBox(height: 6),
                    const Text('Зелена — самопочуття, фіолетова — настрій (середнє за день). Стовпчики знизу — магнітні бурі Kp.',
                        style: TextStyle(color: kMuted, fontSize: 12)),
                  ]),
                ),
              ),
            ],
            if (l != null && l.entries.isNotEmpty) ...[
              const SectionTitle('Записи'),
              for (final e in l.entries.reversed.take(60)) _entryTile(e, mine),
            ],
          ],
        ),
      ),
    );
  }

  Widget _scale(String title, int? v, ValueChanged<int?> set, [List<String> words = diaryWords]) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(color: kMuted, fontSize: 13)),
          const SizedBox(height: 6),
          Row(children: [
            for (var i = 1; i <= 5; i++)
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => set(v == i ? null : i),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        color: v == i ? kAccent.withValues(alpha: 0.22) : Colors.white.withValues(alpha: 0.04),
                        border: Border.all(color: v == i ? kAccent : Colors.white12),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(children: [
                        Text(diaryFaces[i], style: const TextStyle(fontSize: 26)),
                        const SizedBox(height: 2),
                        Text(words[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: kMuted, fontSize: 10)),
                      ]),
                    ),
                  ),
                ),
              ),
          ]),
        ],
      );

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
              const Text('Що турбує (необов\'язково)', style: TextStyle(color: kMuted, fontSize: 13)),
              const SizedBox(height: 6),
              Wrap(spacing: 6, runSpacing: 6, children: _symChips()),
              if (diaryLow(_well, _mood, _scores) && (_prof.askWhy || _prof.askPlace)) ...[
                const SizedBox(height: 10),
                _whyBox(_tags),
              ],
              Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 6),
                  title: const Text('Детальніше (за бажанням)', style: TextStyle(color: kMuted, fontSize: 13)),
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(spacing: 6, runSpacing: 6, children: [for (final s in diaryExtras) _chip(s, _tags)]),
                    ),
                  ],
                ),
              ),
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

  Widget _todayCard(DiaryToday d) {
    const colors = [kMuted, kMuted, kWarn, kBad];
    const words = ['', 'можливо', 'імовірно', 'дуже імовірно'];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Сьогодні', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            Text(d.summary, style: const TextStyle(color: kMuted, fontSize: 13)),
            for (final r in d.risks.take(4))
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 8),
                padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.04),
                  border: Border(left: BorderSide(color: colors[r.level.clamp(1, 3)], width: 3)),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${r.emoji} ${r.text}'),
                  const SizedBox(height: 2),
                  Text(
                      '${words[r.level.clamp(1, 3)]} · ${r.why}${r.sens != null ? ' · ваша чутливість ${r.sens} %' : ''}'
                      '${r.tip.isEmpty ? '' : ' · ${r.tip}'}',
                      style: const TextStyle(color: kMuted, fontSize: 12)),
                ]),
              ),
            if (d.focus.isNotEmpty) ...[
              const SizedBox(height: 10),
              const Text('Що ви відстежуєте — що зараз може це порушити:', style: TextStyle(color: kMuted, fontSize: 12)),
              for (final (name, causes, hint) in d.focus)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text.rich(TextSpan(children: [
                    TextSpan(text: '$name: ', style: const TextStyle(fontWeight: FontWeight.w600)),
                    causes.isEmpty
                        ? TextSpan(text: hint, style: const TextStyle(color: kMuted))
                        : TextSpan(text: causes.join(', ')),
                  ]), style: const TextStyle(fontSize: 13)),
                ),
            ],
          ]),
        ),
      ),
    );
  }

  /// Розширений звіт: чутливість до кожної умови — смужка 0–100 % і висновок.
  Widget _sensCard(List<DiarySens> sv) {
    const labels = {'yes': 'впливає', 'maybe': 'ще не ясно', 'no': 'не впливає', 'unknown': 'мало даних'};
    final colors = {'yes': kBad, 'maybe': kWarn, 'no': kMuted, 'unknown': kMuted};
    final known = sv.where((x) => x.verdict != 'unknown').toList();
    final unk = sv.where((x) => x.verdict == 'unknown').toList();
    return Card(
      margin: const EdgeInsets.only(top: 12),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: known.isNotEmpty,
          title: const Text('Розширений звіт: ваша чутливість', style: TextStyle(fontWeight: FontWeight.w600)),
          subtitle: const Text('Наскільки частіше вам погано під час кожної умови, ніж зазвичай',
              style: TextStyle(color: kMuted, fontSize: 12)),
          childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final x in known) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(child: Text('${x.emoji} ${x.name}')),
                Text('${labels[x.verdict]} · ${x.sens ?? 0} %', style: TextStyle(color: colors[x.verdict], fontSize: 12)),
              ]),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: ((x.sens ?? 0) / 100).clamp(0.02, 1.0),
                  minHeight: 8,
                  color: colors[x.verdict],
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                ),
              ),
              const SizedBox(height: 3),
              Text(x.text, style: const TextStyle(color: kMuted, fontSize: 12)),
            ],
            if (unk.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text('Ще з\'ясовуємо: ${unk.map((x) => '${x.emoji} ${x.name.toLowerCase()} (${x.nIn}/${x.need})').join(', ')}',
                  style: const TextStyle(color: kMuted, fontSize: 12)),
            ],
            const SizedBox(height: 8),
            const Text(
                'Що «не впливає» — прибрано з прогнозу й питань. Про «ще не ясно» і «мало даних» щоденник питатиме далі '
                '(в активному чи проактивному режимі).',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ],
        ),
      ),
    );
  }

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
        Text('Записів: ${ins.n} з ${ins.need} потрібних для перших висновків.'),
        const SizedBox(height: 8),
        LinearProgressIndicator(value: min(1, ins.n / max(1, ins.need)), minHeight: 6, borderRadius: BorderRadius.circular(4)),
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
    final f = e.f;
    final bits = <String>[
      if (f['dp24'] != null) 'тиск ${_signed(f['dp24'])} гПа/добу',
      if (f['kp'] != null) 'Kp ${(f['kp'] as num).toStringAsFixed(1)}',
      if (f['moon_ill'] != null) 'Місяць ${(f['moon_ill'] as num).round()}%',
    ];
    final sc = e.scores;
    final tagText = [
      for (final s in sc.entries) '${diaryScale(s.key).$2} ${diaryScale(s.key).$1}: ${diaryScale(s.key).$3[s.value].toLowerCase()}',
      ...e.tags.where((t) => !sc.containsKey(t)).map(symptomLabel),
    ];
    final sub = [
      if (tagText.isNotEmpty) tagText.join(', '),
      if (e.note.isNotEmpty) e.note,
      if (bits.isNotEmpty) bits.join(' · '),
    ].join('\n');
    return Card(
      margin: const EdgeInsets.only(bottom: 6),
      child: ListTile(
        dense: true,
        leading: Text('${diaryFaces[e.well ?? 0]}${diaryFaces[e.mood ?? 0]}', style: const TextStyle(fontSize: 22)),
        title: Text(_fmtTime(e.time)),
        subtitle: sub.isEmpty ? null : Text(sub, style: const TextStyle(color: kMuted)),
        onTap: mine && !e.pending ? () => _startEdit(e) : null,
        onLongPress: mine ? () => _delete(e) : null,
      ),
    );
  }
}

String _d(double? v) => v == null ? '—' : v.toStringAsFixed(1).replaceAll('.', ',');
String _signed(Object? v) {
  final n = (v as num).toDouble();
  return '${n > 0 ? '+' : n < 0 ? '−' : ''}${n.abs().toStringAsFixed(1).replaceAll('.', ',')}';
}

String _fmtTime(DateTime t) {
  String p(int v) => v.toString().padLeft(2, '0');
  return '${p(t.day)}.${p(t.month)} ${p(t.hour)}:${p(t.minute)}';
}

/// Денні середні самопочуття/настрою + Kp стовпчиками.
class _DiaryChart extends CustomPainter {
  _DiaryChart(this.es);
  final List<DiaryEntry> es;

  @override
  void paint(Canvas c, Size s) {
    const l = 26.0, b = 24.0, t = 6.0;
    final now = DateTime.now();
    final t0 = DateTime(now.year, now.month, now.day).subtract(const Duration(days: 60));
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
  bool shouldRepaint(_DiaryChart o) => o.es != es;
}
