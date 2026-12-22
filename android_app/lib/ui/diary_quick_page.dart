import 'package:material_ui/material_ui.dart';

import '../services/diary.dart';
import 'common.dart';
import 'diary_cards.dart';
import 'diary_page.dart';

/// Швидка відмітка зі сповіщення «Як ви?»: лише смужки, які людина обрала (самопочуття + свої шкали),
/// і «Записати». Повна форма (симптоми, ліки, заняття, нотатка) — кнопкою «Детальніше».
class DiaryQuickPage extends StatefulWidget {
  const DiaryQuickPage({super.key});

  @override
  State<DiaryQuickPage> createState() => _DiaryQuickPageState();
}

class _DiaryQuickPageState extends State<DiaryQuickPage> {
  DiaryProfile _prof = DiaryProfile();
  final _vals = <String, int>{};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    Diary.cachedProfile().then((p) {
      if (mounted) setState(() => _prof = p);
    });
  }

  Future<void> _save() async {
    if (_vals.isEmpty) return;
    setState(() => _busy = true);
    try {
      final (_, queued) = await Diary.add(Diary.body(
          well: _vals['well'],
          mood: _vals['mood'],
          scores: {for (final e in _vals.entries) if (e.key != 'well' && e.key != 'mood') e.key: e.value},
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

  @override
  Widget build(BuildContext context) {
    final rate = _prof.rate.isEmpty ? const ['well'] : _prof.rate;
    return Scaffold(
      appBar: AppBar(title: const Text('Як ви зараз?')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        const Text('Потягніть смужку — і «Записати». Час запишеться сам.', style: TextStyle(color: kMuted, fontSize: 13)),
        const SizedBox(height: 14),
        for (final k in rate) ...[
          DiaryRateSlider(
              title: k == 'well' ? 'Самопочуття' : '${diaryScale(k).$2} ${diaryScale(k).$1}',
              value: _vals[k],
              words: diaryScale(k).$3,
              onChanged: (v) => setState(() => v == null ? _vals.remove(k) : _vals[k] = v)),
          const SizedBox(height: 12),
        ],
        const SizedBox(height: 8),
        FilledButton(
            onPressed: _vals.isEmpty || _busy ? null : _save,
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
