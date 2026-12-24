import 'package:material_ui/material_ui.dart';

import '../services/home_layout.dart';
import '../services/home_order.dart';
import '../services/house_order.dart';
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

/// Картки Головної «Дім».
const houseItems = <String, (IconData, String, String)>{
  'me': (Icons.key, 'Зі мною', 'коли ви не вдома: брелок, погода там, де ви, і дім одним рядком'),
  'sum': (Icons.home_outlined, 'Підсумок', 'чи все добре вдома й головні попередження'),
  'out': (Icons.park_outlined, 'Надворі', 'погода, як відчувається, прогноз на кілька годин'),
  'rooms': (Icons.meeting_room_outlined, 'Кімнати', 'плитки кімнат — коротко або детально'),
  'well': (Icons.favorite_outline, 'Самопочуття', 'як ви сьогодні — щоденник'),
  'dev': (Icons.sensors, 'Пристрої', 'хто на зв’язку, хто мовчить, у кого сідає батарея'),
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
    listenable: Listenable.merge([HomeOrder.order, HomeOrder.hidden, HouseOrder.order, HouseOrder.hidden, HomeLayout.layout]),
    builder: (context, _) {
      // «Дім» має свої картки; решта виглядів — картки «Огляду»
      final house = HomeLayout.layout.value == 'rooms';
      final order = house ? HouseOrder.order.value : HomeOrder.order.value;
      final off = house ? HouseOrder.hidden.value : HomeOrder.hidden.value;
      final items = house ? houseItems : homeItems;
      final overview = house || HomeLayout.layout.value == 'overview';
      final custom = house ? HouseOrder.custom : HomeOrder.custom;
      void setOrder(List<String> l) => house ? HouseOrder.set(l) : HomeOrder.set(l);
      void show(String id, bool on) => house ? HouseOrder.show(id, on) : HomeOrder.show(id, on);
      return SafeArea(
        child: ReorderableListView(
          shrinkWrap: true,
          buildDefaultDragHandles: false,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          header: Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Картки Головної', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(
                  house
                      ? 'Тягніть за смужки праворуч, щоб переставити. Вимикач — показувати картку на Головній чи ні.'
                      : 'Тягніть за смужки праворуч, щоб переставити. Вимикач — показувати картку на Головній чи ні. '
                            'Самі мітки переставляються на Головній: затисніть мітку і тягніть.',
                  style: const TextStyle(color: kMuted, fontSize: 12.5),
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
              if (custom)
                TextButton.icon(
                  onPressed: house ? HouseOrder.reset : HomeOrder.reset,
                  icon: const Icon(Icons.restart_alt, size: 18),
                  label: const Text('Як було'),
                ),
            ],
          ),
          onReorderItem: (a, b) {
            final l = List.of(order);
            l.insert(b, l.removeAt(a));
            setOrder(l); // одразу видно на Головній позаду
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
                  leading: Icon(items[id]!.$1, color: off.contains(id) ? kMuted : kAccent),
                  title: Text(items[id]!.$2, style: off.contains(id) ? const TextStyle(color: kMuted) : null),
                  subtitle: Text(
                    off.contains(id) ? 'сховано' : items[id]!.$3,
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(value: !off.contains(id), onChanged: (v) => show(id, v)),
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
