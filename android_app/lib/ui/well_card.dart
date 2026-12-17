import 'package:material_ui/material_ui.dart';

import '../services/diary.dart';
import 'common.dart';

/// Блок «Самопочуття» на Головній: останній запис (або «Як ви сьогодні?») і одна підказка зі щоденника.
/// Тап — вкладка «Самопочуття».
class WellCard extends StatefulWidget {
  const WellCard({super.key, required this.onTap});
  final VoidCallback onTap;
  @override
  State<WellCard> createState() => _WellCardState();
}

class _WellCardState extends State<WellCard> {
  DiaryEntry? _last;
  String _tip = '';
  bool _ready = false, _on = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _on = await Diary.configured();
      if (_on) {
        final l = await Diary.list(days: 7);
        final mine = l.entries.where((e) => l.me == null || e.person.isEmpty || e.person == l.me).toList()
          ..sort((a, b) => b.time.compareTo(a.time));
        _last = mine.isEmpty ? null : mine.first;
        try {
          _tip = DiaryWidgetSync.tipText(await Diary.insights());
        } catch (_) {}
      }
    } catch (_) {}
    if (mounted) setState(() => _ready = true);
  }

  static String when(DateTime t, DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(t.hour)}:${two(t.minute)}';
    final d = DateTime(now.year, now.month, now.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    return d == 0
        ? 'сьогодні $hm'
        : d == 1
        ? 'вчора $hm'
        : '${two(t.day)}.${two(t.month)}';
  }

  @override
  Widget build(BuildContext context) {
    final e = _last;
    final v = e?.well ?? e?.mood;
    final today = e != null && DateTime.now().difference(e.time) < const Duration(hours: 18);
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: widget.onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          child: Row(
            children: [
              Text(v != null && v >= 1 && v <= 5 ? diaryFaces[v] : '💚', style: const TextStyle(fontSize: 28)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      !_ready
                          ? 'Самопочуття'
                          : !_on
                          ? 'Самопочуття — щоденник на сервері'
                          : today && v != null
                          ? 'Самопочуття: ${diaryWords[v].toLowerCase()}'
                          : 'Як ви сьогодні?',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      !_ready
                          ? ''
                          : !_on
                          ? 'Потрібне підключення до сервера'
                          : e == null
                          ? 'Відмітьте самопочуття — з часом видно, що на вас впливає'
                          : [
                              if (!today) 'Останній запис: ${when(e.time, DateTime.now())}',
                              if (_tip.isNotEmpty) _tip,
                            ].join(' · ').ifEmpty('Записано ${when(e.time, DateTime.now())}'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: kMuted),
            ],
          ),
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
