import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'common.dart';

/// Як фото виглядатиме на рамці (екран станції 16:9): поворот, «на весь екран» (обрізати)
/// або «повністю» (розмитий фон), яку частину лишити при обрізанні, годинник у куті.
///
/// [fit] — налаштування цього фото: '' (як для всіх) / auto / cover / fit.
/// [settings] — налаштування станції (photo_fit, photo_fit_land/port, photo_info, photo_info_pos).
class FramePreview extends StatefulWidget {
  const FramePreview({
    super.key,
    required this.bytes,
    this.rot = 0,
    this.fit = '',
    this.align = 'center',
    this.settings = const {},
    this.baseRot = 0,
    this.dim = false,
  });
  final Uint8List bytes;
  final int rot;

  /// Поворот, який уже «запечений» у [bytes] (мініатюри станції вже повернуті).
  final int baseRot;
  final String fit, align;
  final Map<String, String> settings;
  final bool dim;

  @override
  State<FramePreview> createState() => _FramePreviewState();
}

class _FramePreviewState extends State<FramePreview> {
  Size? _size;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void didUpdateWidget(FramePreview old) {
    super.didUpdateWidget(old);
    if (!identical(old.bytes, widget.bytes)) _decode();
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.bytes, targetWidth: 64);
      final f = await codec.getNextFrame();
      if (mounted) setState(() => _size = Size(f.image.width.toDouble(), f.image.height.toDouble()));
    } catch (_) {}
  }

  /// Яке вписування фактично застосує станція.
  String _effectiveFit(bool portrait) {
    final s = widget.settings;
    final f = widget.fit.isNotEmpty ? widget.fit : (s['photo_fit'] ?? 'auto');
    if (f == 'cover' || f == 'fit') return f;
    // auto: окремі правила для горизонтальних / вертикальних (станція 6.66), типово верт. — повністю
    return portrait ? (s['photo_fit_port'] ?? 'fit') : (s['photo_fit_land'] ?? 'cover');
  }

  /// Вирівнювання в системі координат повернутої картинки.
  Alignment _alignFor(int q) {
    const base = {'top': 0, 'right': 1, 'bottom': 2, 'left': 3};
    final i = base[widget.align];
    if (i == null) return Alignment.center;
    // RotatedBox обертає за годинниковою; сторона кадру «top» відповідає стороні картинки (i - q)
    const sides = [Alignment.topCenter, Alignment.centerRight, Alignment.bottomCenter, Alignment.centerLeft];
    return sides[(i - q) % 4];
  }

  @override
  Widget build(BuildContext context) {
    final q = (((widget.rot - widget.baseRot) ~/ 90) % 4 + 4) % 4;
    final sz = _size;
    final portrait = sz == null ? false : (q.isOdd ? sz.width > sz.height : sz.height > sz.width);
    final fit = _effectiveFit(portrait);
    Widget img(BoxFit f, {Alignment a = Alignment.center}) =>
        RotatedBox(quarterTurns: q, child: Image.memory(widget.bytes, fit: f, alignment: a, gaplessPlayback: true));
    final info = widget.settings['photo_info'] ?? '1';
    final pos = widget.settings['photo_info_pos'] ?? 'bl';
    final now = TimeOfDay.now();
    final clock = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Container(
          color: Colors.black,
          child: Stack(fit: StackFit.expand, children: [
            if (fit == 'fit') ...[
              ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: Opacity(opacity: 0.55, child: img(BoxFit.cover)),
              ),
              img(BoxFit.contain),
            ] else
              img(BoxFit.cover, a: _alignFor(q)),
            if (info != '0')
              Positioned(
                left: pos.endsWith('l') ? 10 : null,
                right: pos.endsWith('r') ? 10 : null,
                top: pos.startsWith('t') ? 8 : null,
                bottom: pos.startsWith('b') ? 8 : null,
                child: Text(clock,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        shadows: [Shadow(blurRadius: 6, color: Colors.black87)])),
              ),
            if (widget.dim) Container(color: const Color(0x99000000)),
            Positioned(
              right: 6,
              top: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(color: const Color(0xAA000000), borderRadius: BorderRadius.circular(6)),
                child: Text(fit == 'fit' ? 'повністю' : 'на весь екран',
                    style: const TextStyle(color: kMuted, fontSize: 10)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Елементи керування виглядом одного фото: поворот, вписування, що лишити при обрізанні.
class PhotoLookControls extends StatelessWidget {
  const PhotoLookControls({super.key, required this.rot, required this.fit, required this.align, required this.onChange});
  final int rot;
  final String fit, align;
  final ValueChanged<Map<String, dynamic>> onChange;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          IconButton.filledTonal(
              tooltip: 'Повернути вліво', onPressed: () => onChange({'rot': (rot + 270) % 360}), icon: const Icon(Icons.rotate_left)),
          const SizedBox(width: 6),
          IconButton.filledTonal(
              tooltip: 'Повернути вправо', onPressed: () => onChange({'rot': (rot + 90) % 360}), icon: const Icon(Icons.rotate_right)),
          const SizedBox(width: 10),
          Expanded(
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: '', label: FittedBox(child: Text('Як усі'))),
                ButtonSegment(value: 'cover', label: FittedBox(child: Text('На весь'))),
                ButtonSegment(value: 'fit', label: FittedBox(child: Text('Повністю'))),
              ],
              selected: {fit == 'auto' ? '' : fit},
              onSelectionChanged: (v) => onChange({'fit': v.first}),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          const Text('Лишити при обрізанні:', style: TextStyle(color: kMuted, fontSize: 12)),
          for (final (v, l) in const [('center', 'центр'), ('top', 'верх'), ('bottom', 'низ'), ('left', 'ліво'), ('right', 'право')])
            ChoiceChip(
              label: Text(l),
              visualDensity: VisualDensity.compact,
              selected: align == v,
              onSelected: (_) => onChange({'align': v}),
            ),
        ]),
      ]);
}
