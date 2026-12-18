import 'package:material_ui/material_ui.dart';

import '../services/home_layout.dart';
import '../services/home_order.dart';
import 'common.dart';

/// Значок, назва і що це — для кожної картки Головної.
const homeItems = <String, (IconData, String, String)>{
  'tags': (Icons.sensors, 'Мітки', 'кімнати й надворі; поки міток немає — «Надворі»'),
  'air': (Icons.air, 'Повітря', 'загальна оцінка: чисте, помірне чи погане'),
  'well': (Icons.favorite_outline, 'Самопочуття', 'як ви сьогодні — щоденник'),
  'norm': (Icons.rule, 'Поза нормою', 'що зараз не в нормі, тап — усі показники'),
  'day': (Icons.bar_chart, 'Остання доба', 'стовпчики за 24 години'),
  'tiles': (Icons.speed, 'Показники', 'шкали: температура, CO₂, пил…'),
};

/// Переставити картки Головної: перетягнути за смужки — інший порядок, вимикач — показувати чи ні.
/// [focus] — картка, яку щойно затиснули: її видно в списку виділеною.
Future<void> showHomeOrderEditor(BuildContext context, {String? focus}) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  // висота — від самого аркуша: картка, з якої його відкрили, може зникнути з Головної (сховали)
  builder: (sheet) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheet).height * 0.88),
    child: _OrderEditor(focus: focus),
  ),
);

class _OrderEditor extends StatelessWidget {
  const _OrderEditor({this.focus});
  final String? focus;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([HomeOrder.order, HomeOrder.hidden, HomeLayout.layout]),
    builder: (context, _) {
      final order = HomeOrder.order.value, off = HomeOrder.hidden.value;
      final overview = HomeLayout.layout.value == 'overview';
      return SafeArea(
        child: ReorderableListView(
          shrinkWrap: true,
          buildDefaultDragHandles: false,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          header: const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Картки Головної', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                SizedBox(height: 2),
                Text(
                  'Тягніть за смужки праворуч, щоб переставити. Вимикач — показувати картку на Головній чи ні. '
                  'Самі мітки переставляються на Головній: затисніть мітку і тягніть.',
                  style: TextStyle(color: kMuted, fontSize: 12.5),
                ),
              ],
            ),
          ),
          footer: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!overview)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                  child: Text(
                    'Зараз вибрано вигляд «${HomeLayout.names[HomeLayout.layout.value] ?? ''}»: у ньому порядок '
                    'діє лише для міток (вгорі чи внизу). Усі картки по-своєму — у вигляді «Огляд».',
                    style: const TextStyle(color: kWarn, fontSize: 12.5),
                  ),
                ),
              if (!overview)
                TextButton.icon(
                  onPressed: () => HomeLayout.setLayout('overview'),
                  icon: const Icon(Icons.view_agenda_outlined, size: 18),
                  label: const Text('Перейти на «Огляд»'),
                ),
              const SizedBox(height: 8),
              if (HomeOrder.custom)
                TextButton.icon(
                  onPressed: HomeOrder.reset,
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: const Text('Як було'),
                ),
            ],
          ),
          onReorderItem: (a, b) {
            final l = List.of(order);
            l.insert(b, l.removeAt(a));
            HomeOrder.set(l); // одразу видно на Головній позаду
          },
          children: [
            for (final (i, id) in order.indexed)
              Card(
                key: ValueKey(id),
                margin: const EdgeInsets.symmetric(vertical: 3),
                shape: id == focus
                    ? RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: const BorderSide(color: kAccent, width: 1.5),
                      )
                    : null,
                child: ListTile(
                  contentPadding: const EdgeInsets.only(left: 12, right: 4),
                  leading: Icon(homeItems[id]!.$1, color: off.contains(id) ? kMuted : kAccent),
                  title: Text(homeItems[id]!.$2, style: off.contains(id) ? const TextStyle(color: kMuted) : null),
                  subtitle: Text(
                    off.contains(id) ? 'сховано' : homeItems[id]!.$3,
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(value: !off.contains(id), onChanged: (v) => HomeOrder.show(id, v)),
                      ReorderableDragStartListener(
                        index: i,
                        child: const Padding(padding: EdgeInsets.all(12), child: Icon(Icons.drag_handle)),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}
