import 'package:material_ui/material_ui.dart';

import '../services/diary.dart';
import 'common.dart';
import 'diary_cards.dart';
import 'diary_quick_page.dart';

/// «Дізнатись більше» зі сповіщення: що за умова сьогодні, наскільки вона поза нормою, на що може вплинути
/// (у кожного по-різному), що допоможе і чому ви це бачите. У самому сповіщенні — лише нейтральні слова.
class DiaryRiskPage extends StatefulWidget {
  const DiaryRiskPage({super.key, this.focus});

  /// Ключ умови зі сповіщення (dry, p_fall, storm…) — показується першою.
  final String? focus;

  @override
  State<DiaryRiskPage> createState() => _DiaryRiskPageState();
}

class _DiaryRiskPageState extends State<DiaryRiskPage> {
  DiaryToday? _t;
  String? _err;

  @override
  void initState() {
    super.initState();
    Diary.today().then((t) {
      if (mounted) setState(() => _t = t);
    }).catchError((Object e) {
      if (mounted) setState(() => _err = '$e');
    });
  }

  @override
  Widget build(BuildContext context) {
    final rs = [...?_t?.risks]..sort((a, b) => (a.key == widget.focus ? 0 : 1).compareTo(b.key == widget.focus ? 0 : 1));
    return Scaffold(
      appBar: AppBar(title: const Text('Пояснення й поради')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
        if (_t == null && _err == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
        if (_err != null) Text('Не вдалося завантажити: $_err', style: const TextStyle(color: kWarn)),
        if (_t != null && rs.isEmpty)
          const Text('Зараз нічого особливого: погода, тиск і повітря спокійні.', style: TextStyle(color: kMuted)),
        for (final r in rs) _risk(r, first: r == rs.first),
        if (_t != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FilledButton.icon(
                onPressed: () => Navigator.of(context)
                    .pushReplacement(MaterialPageRoute(builder: (_) => const DiaryQuickPage())),
                icon: const Icon(Icons.edit_note),
                label: const Text('Відмітити, як я почуваюся')),
          ),
        const SizedBox(height: 12),
        const Text(
            'Це загальні спостереження й ваші власні записи, а не діагноз. У кожного по-різному: '
            'щоденник якраз і з\'ясовує, що впливає саме на вас.',
            style: TextStyle(color: kMuted, fontSize: 12)),
      ]),
    );
  }

  Widget _risk(DiaryRisk r, {required bool first}) {
    String cap(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
    Widget h(String t) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 4),
        child: Text(t, style: const TextStyle(fontSize: 12, color: kMuted, fontWeight: FontWeight.w600)));
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(r.emoji, style: const TextStyle(fontSize: 26)),
            const SizedBox(width: 10),
            Expanded(child: Text(cap(r.what), style: TextStyle(fontSize: first ? 17 : 15, fontWeight: FontWeight.w600))),
          ]),
          if (r.gauge != null) ...[const SizedBox(height: 12), DiaryZoneGauge(r.gauge!)],
          if (r.tip.isNotEmpty) ...[
            h('💡 Що допоможе'),
            Text('${cap(r.tip)}.', style: const TextStyle(fontSize: 14)),
          ],
          if (r.symptoms.isNotEmpty) ...[
            h('На що може вплинути (не обов\'язково)'),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final k in r.symptoms.take(5))
                Chip(label: Text(symptomLabel(k)), visualDensity: VisualDensity.compact),
            ]),
          ],
          if (r.why.isNotEmpty) ...[
            h('Чому ви це бачите'),
            Text(cap(r.why), style: const TextStyle(fontSize: 13, color: kMuted)),
          ],
        ]),
      ),
    );
  }
}
