import 'package:material_ui/material_ui.dart';

import '../services/diary.dart';
import 'common.dart';
import 'diary_cards.dart';
import 'diary_page.dart';
import 'diary_risk_page.dart';

/// Швидка відмітка зі сповіщення «Як ви?»: лише смужки, які людина обрала (самопочуття + свої шкали),
/// і «Записати». Повна форма (симптоми, ліки, заняття, нотатка) — кнопкою «Детальніше».
class DiaryQuickPage extends StatefulWidget {
  const DiaryQuickPage({super.key, this.risk});

  /// Умова, через яку спитали (зі сповіщення) — тоді вгорі «Дізнатись більше».
  final String? risk;

  @override
  State<DiaryQuickPage> createState() => _DiaryQuickPageState();
}

class _DiaryQuickPageState extends State<DiaryQuickPage> {
  DiaryProfile _prof = DiaryProfile();
  final _vals = <String, int>{};
  final _tags = <String>{};
  bool _busy = false;
  bool _allSym = false;

  @override
  void initState() {
    super.initState();
    Diary.cachedProfile().then((p) {
      if (mounted) setState(() => _prof = p);
    });
  }

  Future<void> _save() async {
    if (_vals.isEmpty && _tags.isEmpty) return;
    setState(() => _busy = true);
    try {
      final (_, queued) = await Diary.add(Diary.body(
          well: _vals['well'],
          mood: _vals['mood'],
          scores: {for (final e in _vals.entries) if (e.key != 'well' && e.key != 'mood') e.key: e.value},
          tags: _tags.toList(),
          person: await Diary.myName()));
      await DiaryNudges.sawEntry(DateTime.now());
      DiaryWidgetSync.push();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(queued ? 'Збережено в телефоні — відправлю, щойно буде зв\'язок' : 'Записано 💚')));
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
  }

  /// Симптоми з анкети (решта — під «ще…»), без тих, що вже мають смужку.
  List<(String, String, String)> _syms(List<String> rate) {
    final all = [for (final s in diarySymptoms) if (!rate.contains(s.$1)) (s.$1, s.$2, s.$3)];
    final pick = _prof.symptoms;
    return pick.isEmpty || _allSym ? all : all.where((s) => pick.contains(s.$1) || _tags.contains(s.$1)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final rate = _prof.rate.isEmpty ? const ['well'] : _prof.rate;
    return Scaffold(
      appBar: AppBar(title: const Text('Як ви зараз?')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const Text(
            'Потягніть лише ту смужку, що хочете відмітити, — інші не запишуться. Або просто оберіть, що турбує. '
            'Час запишеться сам.',
            style: TextStyle(color: kMuted, fontSize: 13)),
        if (widget.risk != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
                onPressed: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => DiaryRiskPage(focus: widget.risk))),
                icon: const Icon(Icons.info_outline, size: 18),
                label: const Text('Дізнатись більше: що це й що допоможе')),
          ),
        const SizedBox(height: 14),
        for (final k in rate) ...[
          DiaryRateSlider(
              title: k == 'well' ? 'Самопочуття' : '${diaryScale(k).$2} ${diaryScale(k).$1}',
              value: _vals[k],
              words: diaryScale(k).$3,
              onChanged: (v) => setState(() => v == null ? _vals.remove(k) : _vals[k] = v)),
          const SizedBox(height: 12),
        ],
        const Text('Що турбує (необов\'язково)', style: TextStyle(color: kMuted, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final x in _syms(rate))
            FilterChip(
                label: Text('${x.$3} ${x.$2}'),
                selected: _tags.contains(x.$1),
                onSelected: (on) => setState(() => on ? _tags.add(x.$1) : _tags.remove(x.$1))),
          if (_prof.symptoms.isNotEmpty)
            ActionChip(label: Text(_allSym ? 'менше' : 'ще…'), onPressed: () => setState(() => _allSym = !_allSym)),
        ]),
        const SizedBox(height: 16),
        FilledButton(
            onPressed: (_vals.isEmpty && _tags.isEmpty) || _busy ? null : _save,
            child: Text(_busy ? 'Записую…' : 'Записати')),
        const SizedBox(height: 4),
        TextButton(
            onPressed: () => Navigator.of(context)
                .pushReplacement(MaterialPageRoute(builder: (_) => const DiaryPage())),
            child: const Text('Детальніше: симптоми, ліки, нотатка ›')),
      ]),
    );
  }
}
