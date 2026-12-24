import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/sensor_blocks.dart';
import '../services/tag_stats.dart' show NoServer;
import 'block_views.dart';
import 'chart.dart';
import 'common.dart';
import 'tag_trends.dart';
import 'tags_pages.dart' show sensorKeys, sensorOrder, tagTechKeys;
import 'tags_ui.dart' show paramIcon;

const _kSub = Color(0xFF93A1B7), _kBody = Color(0xFFC9D3E1);

/// Назва виду блоку й що він показує (так само в аркуші «Додати»).
const blockKindNames = {
  'gauge': 'Шкала',
  'ruler': 'Лінійка',
  'line': 'Графік',
  'bars': 'Стовпчики',
  'number': 'Число',
  'stats': 'Підсумки',
};

const _kindAcc = {
  'gauge': 'шкалу',
  'ruler': 'лінійку',
  'line': 'графік',
  'bars': 'стовпчики',
  'number': 'число',
  'stats': 'підсумки',
};

const _kindIcons = {
  'gauge': Icons.speed,
  'ruler': Icons.straighten,
  'line': Icons.show_chart,
  'bars': Icons.bar_chart,
  'number': Icons.numbers,
  'stats': Icons.summarize_outlined,
};

const _kindText = {
  'gauge':
      'Як на екрані станції: стрілка й кольори норми. Синя дуга — від найменшого до найбільшого за вибраний час, '
      'бірюзова — за годину.',
  'ruler': 'Смужка норми, біла риска — зараз, синя — куди ходило за вибраний час.',
  'line': 'Лінія за вибраний час. Можна додати пунктиром інший датчик, який міряє те саме.',
  'bars': 'За добу — по годинах, кольором норми. За тиждень чи місяць — по днях: від мін до макс і середнє.',
  'number': 'Велике значення, найбільше, найменше й середнє за вибраний час і куди воно йде.',
  'stats': 'Сьогодні, учора, тиждень і місяць одним блоком — як «Підсумки» раніше.',
};

const _periodNames = {'1h': '1 год', '6h': '6 год', 'day': 'Доба', 'week': 'Тиждень', 'month': 'Місяць'};

/// Показник малими літерами в реченні: «температуру», «вологість», «пил PM2.5».
String _acc(String k, Metric m) => switch (k) {
  'temperature' => 'температуру',
  'humidity' => 'вологість',
  'pressure' => 'тиск',
  'iaq' => 'якість повітря',
  'feels' => '«відчувається»',
  'pm2_5' || 'pm10' || 'pm1_0' || 'pm4_0' => 'пил ${m.label}',
  _ => m.label,
};

String _low(String k, Metric m) => switch (k) {
  'temperature' => 'температура',
  'humidity' => 'вологість',
  'pressure' => 'тиск',
  'iaq' => 'якість повітря',
  'feels' => 'відчувається',
  'pm2_5' || 'pm10' || 'pm1_0' || 'pm4_0' => 'пил ${m.label}',
  _ => m.label,
};

Widget _caption(String t) => Padding(
  padding: const EdgeInsets.fromLTRB(2, 18, 2, 8),
  child: Text(
    t.toUpperCase(),
    style: const TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600),
  ),
);

/// Інші датчики, що теж міряють [key] (для «Такий самий блок і на» і другої лінії пунктиром).
List<String> _othersWith(BlockSrc src, String key) => [
  for (final id in sensorOrder(src.st))
    if (id != src.id && sensorKeys(src.st, id).contains(key)) id,
];

// ───────────────────────────── Розділ на сторінці датчика ─────────────────────────────

/// «Мої шкали й графіки» на сторінці датчика: свій набір блоків у дві колонки (пів ширини чи на всю),
/// «Змінити» — ↑ ↓ × над кожним блоком і «Повернути як було спочатку», «Додати шкалу чи графік».
/// Дотик до блоку — графік докладно, затиснути — змінити чи прибрати.
class SensorBlocksSection extends StatefulWidget {
  const SensorBlocksSection({super.key, required this.src});
  final BlockSrc src;

  @override
  State<SensorBlocksSection> createState() => _SensorBlocksSectionState();
}

class _SensorBlocksSectionState extends State<SensorBlocksSection> {
  bool _edit = false;

  BlockSrc get src => widget.src;

  @override
  void initState() {
    super.initState();
    SensorBlocks.load();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([SensorBlocks.changed, BlockData.version]),
    builder: (context, _) {
      final keys = src.keys;
      final shown = SensorBlocks.shown(src.id, keys, station: src.isStation);
      final custom = SensorBlocks.custom(src.id) != null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 0, 0),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    'МОЇ ШКАЛИ Й ГРАФІКИ',
                    style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2, fontWeight: FontWeight.w600),
                  ),
                ),
                if (shown.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => setState(() => _edit = !_edit),
                    icon: Icon(_edit ? Icons.check : Icons.edit_outlined, size: 16),
                    label: Text(_edit ? 'Готово' : 'Змінити'),
                  ),
              ],
            ),
          ),
          if (_edit)
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(
                'Стрілками — вище чи нижче, хрестиком — прибрати. Торкніться блоку — змінити, що він показує і як.',
                style: TextStyle(color: _kSub, fontSize: 12.5, height: 1.35),
              ),
            )
          else
            const SizedBox(height: 4),
          if (keys.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
              child: Text(
                'Шкали й графіки з\'являться, щойно датчик надішле дані.',
                style: TextStyle(color: kMuted),
              ),
            )
          else ...[
            LayoutBuilder(builder: (context, c) => _grid(shown, c.maxWidth)),
            if (shown.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 4, 4, 10),
                child: Text('Тут поки порожньо. Додайте першу шкалу чи графік.', style: TextStyle(color: kMuted)),
              ),
            OutlinedButton.icon(
              onPressed: () => showBlockSheet(context, src),
              icon: const Icon(Icons.add),
              label: const Text('Додати шкалу чи графік'),
              style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(46)),
            ),
            if (_edit && custom)
              TextButton(
                onPressed: () => SensorBlocks.reset(src.id),
                child: const Text('Повернути як було спочатку', style: TextStyle(color: _kSub)),
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 8, 4, 0),
              child: Text(
                'Затисніть блок — змінити або прибрати. У кожного датчика свій набір, і вибір лише з того, що він міряє.',
                style: TextStyle(color: _kSub, fontSize: 12, height: 1.35),
              ),
            ),
          ],
        ],
      );
    },
  );

  /// Дві колонки: блоки «пів ширини» парами (однакової висоти), «на всю ширину» — окремим рядком.
  Widget _grid(List<(int, SensorBlock)> shown, double width) {
    const gap = 10.0;
    final half = (width - gap) / 2;
    final rows = <Widget>[];
    var i = 0;
    while (i < shown.length) {
      final a = shown[i];
      if (a.$2.wide) {
        rows.add(_cell(a, i, shown.length));
        i++;
        continue;
      }
      final hasB = i + 1 < shown.length && !shown[i + 1].$2.wide;
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: half, child: _cell(a, i, shown.length)),
              const SizedBox(width: gap),
              SizedBox(width: half, child: hasB ? _cell(shown[i + 1], i + 1, shown.length) : null),
            ],
          ),
        ),
      );
      i += hasB ? 2 : 1;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final r in rows) Padding(padding: const EdgeInsets.only(bottom: gap), child: r),
      ],
    );
  }

  Widget _cell((int, SensorBlock) e, int pos, int count) {
    final (i, b) = e;
    final card = BlockCard(
      src: src,
      block: b,
      onTap: _edit ? () => showBlockSheet(context, src, index: i, block: b) : () => showMetricSheet(context, src, b.key, period: b.period),
      onLongPress: () => showBlockSheet(context, src, index: i, block: b),
    );
    if (!_edit) return card;
    Widget btn(IconData ic, String tip, Color c, VoidCallback? on) => IconButton(
      tooltip: tip,
      onPressed: on,
      icon: Icon(ic, size: 18, color: on == null ? c.withValues(alpha: 0.3) : c),
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      padding: EdgeInsets.zero,
    );
    final keys = src.keys, st = src.isStation;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        CustomPaint(foregroundPainter: _DashedEdge(), child: card),
        Positioned(
          top: 4,
          right: 4,
          child: DecoratedBox(
            decoration: BoxDecoration(color: const Color(0xEB0B1220), borderRadius: BorderRadius.circular(18)),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                btn(Icons.arrow_upward, 'Вище', _kBody, pos == 0 ? null : () => SensorBlocks.move(src.id, keys, i, -1, station: st)),
                btn(
                  Icons.arrow_downward,
                  'Нижче',
                  _kBody,
                  pos == count - 1 ? null : () => SensorBlocks.move(src.id, keys, i, 1, station: st),
                ),
                btn(Icons.close, 'Прибрати блок', kBad, () => _remove(i)),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _remove(int i) async {
    final keys = src.keys;
    final before = SensorBlocks.all(src.id, keys, station: src.isStation);
    await SensorBlocks.remove(src.id, keys, i, station: src.isStation);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Блок прибрано'),
          action: SnackBarAction(label: 'Повернути', onPressed: () => SensorBlocks.setAll(src.id, before)),
        ),
      );
  }
}

/// Пунктирна рамка блоку в режимі «Змінити».
class _DashedEdge extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = kAccent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)).deflate(0.75));
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, min(d + 5, m.length)), p);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedEdge o) => false;
}

// ───────────────────────────── «Додати» / «Змінити блок» ─────────────────────────────

/// Аркуш блоку: що показати (лише те, що міряє цей датчик), як, за який час, розмір, друга лінія пунктиром,
/// «Такий самий блок і на» — і вгорі, нерухомо, як це виглядатиме. [index] — змінюємо наявний блок.
Future<void> showBlockSheet(
  BuildContext context,
  BlockSrc src, {
  int? index,
  SensorBlock? block,
  String? key,
  String kind = 'gauge',
  String period = 'day',
}) async {
  final keys = src.keys;
  if (keys.isEmpty) return;
  final start =
      block ?? SensorBlock(kind, key != null && keys.contains(key) ? key : keys.first, period: period, wide: kindWide(kind));
  final res = await showModalBottomSheet<(String, SensorBlock, Set<String>)>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    backgroundColor: kBg,
    builder: (_) => _BlockSheet(src: src, keys: keys, start: start, editing: index != null),
  );
  if (res == null || !context.mounted) return;
  final (act, b, copies) = res;
  final st = src.isStation;
  final msg = ScaffoldMessenger.of(context);
  switch (act) {
    case 'remove':
      final before = SensorBlocks.all(src.id, keys, station: st);
      await SensorBlocks.remove(src.id, keys, index!, station: st);
      msg
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('Блок прибрано'),
            action: SnackBarAction(label: 'Повернути', onPressed: () => SensorBlocks.setAll(src.id, before)),
          ),
        );
    case 'save':
      await SensorBlocks.replace(src.id, keys, index!, b, station: st);
    default:
      await SensorBlocks.add(src.id, keys, b, station: st);
      for (final id in copies) {
        final o = BlockSrc(src.st, id);
        await SensorBlocks.add(id, o.keys, b.cmp == id ? b.copyWith(noCmp: true) : b, station: o.isStation);
      }
      final m = src.metric(b.key);
      final also = [for (final id in copies) '«${BlockSrc(src.st, id).name}»'];
      msg
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Додано ${_kindAcc[b.kind]} «${m.label}» на сторінку «${src.name}»'
              '${also.isEmpty ? '' : ' і на ${also.join(', ')}'}. Змінити чи прибрати — затисніть блок.',
            ),
          ),
        );
  }
}

class _BlockSheet extends StatefulWidget {
  const _BlockSheet({required this.src, required this.keys, required this.start, required this.editing});
  final BlockSrc src;
  final List<String> keys;
  final SensorBlock start;
  final bool editing;

  @override
  State<_BlockSheet> createState() => _BlockSheetState();
}

class _BlockSheetState extends State<_BlockSheet> {
  late SensorBlock b = widget.start;
  final _copies = <String>{};

  BlockSrc get src => widget.src;

  void _set(SensorBlock n) => setState(() => b = n);

  /// Що міряє датчик, одним реченням (і що eCO₂ — оцінка).
  String _note() {
    final names = [for (final k in widget.keys) _low(k, src.metric(k))].join(', ');
    var t = src.isStation
        ? 'Станція міряє: $names.'
        : 'Тут лише те, що міряє ${src.who == 'брелок' ? 'цей брелок' : 'ця мітка'}: $names.';
    if (widget.keys.contains('iaq') || widget.keys.contains('eco2')) {
      t += ' Якість повітря й eCO₂ — оцінка з газового датчика, не справжній CO₂.';
    }
    return t;
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    final others = _othersWith(src, b.key);
    final m = src.metric(b.key);
    return SizedBox(
      height: h * 0.88,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              widget.editing ? 'Змінити блок на сторінці «${src.name}»' : 'Додати на сторінку «${src.name}»',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
          ),
          // як виглядатиме — нерухомо вгорі, поки гортаєте вибір
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _caption('Так виглядатиме'),
                LayoutBuilder(
                  builder: (context, c) => Align(
                    alignment: Alignment.centerLeft,
                    child: SizedBox(
                      width: b.wide ? c.maxWidth : (c.maxWidth - 10) / 2,
                      child: ListenableBuilder(
                        listenable: BlockData.version,
                        builder: (_, _) => BlockCard(src: src, block: b),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                _caption('Що показати'),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final k in widget.keys)
                      ChoiceChip(
                        avatar: Icon(
                          paramIcon(k) == Icons.circle_outlined ? src.metric(k).icon : paramIcon(k),
                          size: 16,
                          color: k == b.key ? src.metric(k).line : kMuted,
                        ),
                        label: Text(src.metric(k).label),
                        selected: k == b.key,
                        showCheckmark: false,
                        onSelected: (_) {
                          _copies.clear();
                          _set(b.copyWith(key: k, noCmp: true));
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(Icons.info_outline, size: 16, color: _kSub),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(_note(), style: const TextStyle(color: _kSub, fontSize: 12.5, height: 1.35)),
                    ),
                  ],
                ),
                _caption('Як показати'),
                LayoutBuilder(
                  builder: (context, c) => Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final k in blockKinds)
                        SizedBox(
                          width: (c.maxWidth - 16) / 3,
                          child: _KindTile(
                            kind: k,
                            on: k == b.kind,
                            onTap: () => _set(b.copyWith(kind: k, wide: kindWide(k), noCmp: k != 'line')),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Text(_kindText[b.kind] ?? '', style: const TextStyle(color: _kBody, fontSize: 12.5, height: 1.35)),
                _caption('За який час'),
                if (b.kind == 'stats')
                  const Text(
                    'Підсумки завжди показують сьогодні, учора, тиждень і місяць.',
                    style: TextStyle(color: _kSub, fontSize: 12.5),
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final p in blockPeriods)
                        ChoiceChip(
                          label: Text(_periodNames[p]!),
                          selected: p == b.period,
                          showCheckmark: false,
                          onSelected: (_) => _set(b.copyWith(period: p)),
                        ),
                    ],
                  ),
                _caption('Розмір'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final (w, t) in [(false, 'Пів ширини'), (true, 'На всю ширину')])
                      ChoiceChip(
                        avatar: Icon(
                          w ? Icons.crop_7_5 : Icons.crop_square,
                          size: 16,
                          color: w == b.wide ? kAccent : kMuted,
                        ),
                        label: Text(t),
                        selected: w == b.wide,
                        showCheckmark: false,
                        onSelected: (_) => _set(b.copyWith(wide: w)),
                      ),
                  ],
                ),
                if (b.kind == 'line' && others.isNotEmpty) ...[
                  _caption('Друга лінія пунктиром'),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ChoiceChip(
                        label: const Text('Ні'),
                        selected: b.cmp == null,
                        showCheckmark: false,
                        onSelected: (_) => _set(b.copyWith(noCmp: true)),
                      ),
                      for (final id in others)
                        ChoiceChip(
                          label: Text(BlockSrc(src.st, id).name),
                          selected: b.cmp == id,
                          showCheckmark: false,
                          onSelected: (_) => _set(b.copyWith(cmp: id)),
                        ),
                    ],
                  ),
                ],
                if (!widget.editing && others.isNotEmpty) ...[
                  _caption('Такий самий блок і на'),
                  for (final id in others)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: _copies.contains(id),
                      title: Text(BlockSrc(src.st, id).name),
                      subtitle: Text(BlockSrc(src.st, id).who, style: const TextStyle(color: _kSub)),
                      onChanged: (v) => setState(() => v == true ? _copies.add(id) : _copies.remove(id)),
                    ),
                  Text(
                    'Лише датчики, які теж міряють ${_acc(b.key, m)}.',
                    style: const TextStyle(color: _kSub, fontSize: 12.5),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 16, 8),
              child: Row(
                children: [
                  if (widget.editing)
                    TextButton.icon(
                      onPressed: () => Navigator.pop(context, ('remove', b, const <String>{})),
                      icon: const Icon(Icons.delete_outline, color: kBad),
                      label: const Text('Прибрати', style: TextStyle(color: kBad)),
                    ),
                  Expanded(
                    child: OverflowBar(
                      alignment: MainAxisAlignment.end,
                      overflowAlignment: OverflowBarAlignment.end,
                      spacing: 8,
                      children: [
                        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Скасувати')),
                        FilledButton(
                    onPressed: () => Navigator.pop(context, (
                      widget.editing ? 'save' : 'add',
                      b.cmp != null && !others.contains(b.cmp) ? b.copyWith(noCmp: true) : b,
                      {..._copies},
                    )),
                          child: Text(widget.editing ? 'Зберегти' : 'Додати на сторінку'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KindTile extends StatelessWidget {
  const _KindTile({required this.kind, required this.on, required this.onTap});
  final String kind;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: on ? const Color(0xFF1E3A52) : Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: on ? kAccent : const Color(0xFF2B3A56), width: on ? 1.5 : 1),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Semantics(
        selected: on,
        button: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_kindIcons[kind], size: 22, color: on ? kAccent : _kSub),
              const SizedBox(height: 4),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  blockKindNames[kind]!,
                  maxLines: 1,
                  style: TextStyle(fontSize: 13, color: on ? Colors.white : _kBody),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

// ───────────────────────────── Графік докладно ─────────────────────────────

/// Графік одного показника докладно (дотик до плитки «Зараз», до блоку чи до службового значення в «Пристрій»):
/// за 1 год … місяць, мін · середнє · макс, у мітки — ще «Підсумки» по днях; «Додати на сторінку».
Future<void> showMetricSheet(BuildContext context, BlockSrc src, String key, {String period = 'day'}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: kBg,
      builder: (_) => _MetricSheet(
        src: src,
        k: key,
        period: period,
        onAdd: src.keys.contains(key)
            ? (p) => showBlockSheet(context, src, key: key, kind: 'line', period: p)
            : null,
      ),
    );

/// Історії немає — чому і що зробити (як було на сторінці мітки).
String metricNoHistory(BlockSrc src, BlockRows? r) {
  final e = r?.err;
  if (e is NoServer) return 'Історія зберігається на сервері — підключіть його: Налаштування → Додаток → Підключення.';
  if (e != null) return 'Не вдалося взяти історію: ${'$e'.replaceFirst('Exception: ', '')}';
  final v = src.view;
  if (v != null && !v.station) {
    return 'Історії ще немає. Поки телефон поруч, він сам передає дані мітки на сервер. Цілодобово їх '
        'збирає станція — прив\'яжіть мітку в «Налаштування мітки».';
  }
  if (v != null) return 'Історії ще немає. Вона збирається на сервері, поки станція в інтернеті (або телефон поруч із міткою).';
  return 'Історії ще немає';
}

class _MetricSheet extends StatefulWidget {
  const _MetricSheet({required this.src, required this.k, required this.period, required this.onAdd});
  final BlockSrc src;
  final String k, period;
  final void Function(String period)? onAdd;

  @override
  State<_MetricSheet> createState() => _MetricSheetState();
}

class _MetricSheetState extends State<_MetricSheet> {
  late String _p = widget.period;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: BlockData.version,
    builder: (context, _) {
      final src = widget.src, k = widget.k;
      final m = src.metric(k);
      final cur = src.now(k);
      final r = BlockData.get(src, k, _p);
      final pts = r == null ? null : blockUpToNow(r.pts, cur, src.live, periodHours(_p));
      final w = blockWord(m, cur);
      final v = src.view;
      String? stats;
      if (pts != null && pts.length > 1) {
        final vs = [for (final p in pts) p[1]];
        stats =
            'мін ${bv(m, vs.reduce(min))} · середнє ${bv(m, vs.reduce((a, b) => a + b) / vs.length)}'
            ' · макс ${bv(m, vs.reduce(max))}';
      }
      return SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.85,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            Row(
              children: [
                Icon(paramIcon(k) == Icons.circle_outlined ? m.icon : paramIcon(k), color: m.line),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(m.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                ),
                if (cur != null)
                  Text(
                    bv(m, cur),
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600, color: blockValueColor(m, cur)),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              [src.name, if (w != null && w.$1.isNotEmpty) w.$1].join(' · '),
              style: const TextStyle(color: _kSub, fontSize: 13),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final p in blockPeriods)
                  ChoiceChip(
                    label: Text(_periodNames[p]!),
                    selected: p == _p,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => _p = p),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      height: 220,
                      child: pts == null
                          ? const Center(child: CircularProgressIndicator())
                          : pts.length < 2
                          ? Center(
                              child: Text(
                                metricNoHistory(src, r),
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: kMuted),
                              ),
                            )
                          : LineChart(series: [Series(m, pts, m.line)]),
                    ),
                    if (stats != null) ...[
                      const SizedBox(height: 6),
                      Text(stats, style: const TextStyle(color: kMuted, fontSize: 12)),
                    ],
                  ],
                ),
              ),
            ),
            if (widget.onAdd != null) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.pop(context);
                  widget.onAdd!(_p);
                },
                icon: const Icon(Icons.add),
                label: const Text('Додати такий графік на сторінку'),
              ),
            ],
            // у мітки — «Підсумки» по днях, як були на її сторінці
            if (v != null && !tagTechKeys.contains(k)) ...[
              SectionTitle('Підсумки · ${m.label}'),
              TagTrends(view: v, paramKey: k),
            ],
          ],
        ),
      );
    },
  );
}
