import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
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
      final codec = await ui.instantiateImageCodec(
        widget.bytes,
        targetWidth: 64,
      );
      final f = await codec.getNextFrame();
      if (mounted) {
        setState(() => _size = Size(f.image.width.toDouble(), f.image.height.toDouble()));
      }
    } catch (_) {}
  }

  /// Яке вписування фактично застосує станція.
  String _effectiveFit(bool portrait) {
    final s = widget.settings;
    final f = widget.fit.isNotEmpty ? widget.fit : (s['photo_fit'] ?? 'auto');
    if (f == 'cover' || f == 'fit') return f;
    // auto: окремі правила для горизонтальних / вертикальних (станція 6.66), типово верт. — повністю
    return portrait
        ? (s['photo_fit_port'] ?? 'fit')
        : (s['photo_fit_land'] ?? 'cover');
  }

  /// Вирівнювання в системі координат повернутої картинки.
  Alignment _alignFor(int q) {
    const base = {'top': 0, 'right': 1, 'bottom': 2, 'left': 3};
    final i = base[widget.align];
    if (i == null) return Alignment.center;
    // RotatedBox обертає за годинниковою; сторона кадру «top» відповідає стороні картинки (i - q)
    const sides = [
      Alignment.topCenter,
      Alignment.centerRight,
      Alignment.bottomCenter,
      Alignment.centerLeft,
    ];
    return sides[(i - q) % 4];
  }

  @override
  Widget build(BuildContext context) {
    final q = (((widget.rot - widget.baseRot) ~/ 90) % 4 + 4) % 4;
    final sz = _size;
    final portrait = sz == null
        ? false
        : (q.isOdd ? sz.width > sz.height : sz.height > sz.width);
    final fit = _effectiveFit(portrait);
    Widget img(BoxFit f, {Alignment a = Alignment.center}) => RotatedBox(
      quarterTurns: q,
      child: Image.memory(
        widget.bytes,
        fit: f,
        alignment: a,
        gaplessPlayback: true,
      ),
    );
    final info = widget.settings['photo_info'] ?? '1';
    final pos = widget.settings['photo_info_pos'] ?? 'bl';
    final now = TimeOfDay.now();
    final clock =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Container(
          color: Colors.black,
          child: Stack(
            fit: StackFit.expand,
            children: [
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
                  child: Text(
                    clock,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(blurRadius: 6, color: Colors.black87)],
                    ),
                  ),
                ),
              if (widget.dim) Container(color: const Color(0x99000000)),
              Positioned(
                right: 6,
                top: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xAA000000),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    fit == 'fit' ? 'повністю' : 'на весь екран',
                    style: const TextStyle(color: kMuted, fontSize: 10),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Елементи керування виглядом одного фото: поворот, вписування, що лишити при обрізанні.
class PhotoLookControls extends StatelessWidget {
  const PhotoLookControls({
    super.key,
    required this.rot,
    required this.fit,
    required this.align,
    required this.onChange,
  });
  final int rot;
  final String fit, align;
  final ValueChanged<Map<String, dynamic>> onChange;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          IconButton.filledTonal(
            tooltip: 'Повернути вліво',
            onPressed: () => onChange({'rot': (rot + 270) % 360}),
            icon: const Icon(Icons.rotate_left),
          ),
          const SizedBox(width: 6),
          IconButton.filledTonal(
            tooltip: 'Повернути вправо',
            onPressed: () => onChange({'rot': (rot + 90) % 360}),
            icon: const Icon(Icons.rotate_right),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(
                  value: '',
                  label: FittedBox(child: Text('Як усі')),
                ),
                ButtonSegment(
                  value: 'cover',
                  label: FittedBox(child: Text('На весь')),
                ),
                ButtonSegment(
                  value: 'fit',
                  label: FittedBox(child: Text('Повністю')),
                ),
              ],
              selected: {fit == 'auto' ? '' : fit},
              onSelectionChanged: (v) => onChange({'fit': v.first}),
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text(
            'Лишити при обрізанні:',
            style: TextStyle(color: kMuted, fontSize: 12),
          ),
          for (final (v, l) in const [
            ('center', 'центр'),
            ('top', 'верх'),
            ('bottom', 'низ'),
            ('left', 'ліво'),
            ('right', 'право'),
          ])
            ChoiceChip(
              label: Text(l),
              visualDensity: VisualDensity.compact,
              selected: align == v,
              onSelected: (_) => onChange({'align': v}),
            ),
        ],
      ),
    ],
  );
}

/// Кадр, вибраний пальцями: зум [z] (1 = на весь екран) і центр [cx], [cy] (0..1 від повернутої картинки).
class Crop {
  const Crop({this.z = 1, this.cx = 0.5, this.cy = 0.5});
  final double z, cx, cy;
  Map<String, double> toJson() => {'z': z, 'cx': cx, 'cy': cy};
}

/// Розмір вирізу 16:9 у пікселях картинки [w]×[h] для зуму [z] (вписаний у картинку при z=1).
(double, double) cropSize(double w, double h, double z) {
  final (cw, ch) = w / h > 16 / 9 ? (h * 16 / 9, h) : (w, w * 9 / 16);
  return (cw / z, ch / z);
}

/// Обмежити центр так, щоб виріз не виходив за картинку.
Crop clampCrop(double w, double h, Crop c) {
  final z = c.z.clamp(1.0, 8.0);
  final (cw, ch) = cropSize(w, h, z);
  final hx = cw / w / 2, hy = ch / h / 2;
  return Crop(z: z, cx: c.cx.clamp(hx, 1 - hx), cy: c.cy.clamp(hy, 1 - hy));
}

/// Кадрування пальцями: тягнути — посунути, двома пальцями — зум. Кадр 16:9 = екран станції.
class CropBox extends StatefulWidget {
  const CropBox({
    super.key,
    required this.bytes,
    required this.rot,
    required this.crop,
    this.onChange,
  });

  static Crop? fromJson(dynamic j) {
    if (j is! Map) return null;
    double d(String k, double def) => (j[k] as num?)?.toDouble() ?? def;
    return Crop(z: d('z', 1), cx: d('cx', 0.5), cy: d('cy', 0.5));
  }

  final Uint8List bytes;
  final int rot;
  final Crop crop;

  /// null — лише показ (без жестів).
  final ValueChanged<Crop>? onChange;
  @override
  State<CropBox> createState() => _CropBoxState();
}

class _CropBoxState extends State<CropBox> {
  Size? _size; // розмір картинки без повороту
  Crop? _start;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(
        widget.bytes,
        targetWidth: 256,
      );
      final f = await codec.getNextFrame();
      if (mounted) {
        setState(() => _size = Size(f.image.width.toDouble(), f.image.height.toDouble()));
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) => AspectRatio(
    aspectRatio: 16 / 9,
    child: LayoutBuilder(
      builder: (context, box) {
        final s0 = _size;
        if (s0 == null) {
          return Container(
            color: Colors.black,
            child: const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          );
        }
        final q = (widget.rot ~/ 90) % 4;
        final w = q.isOdd ? s0.height : s0.width,
            h = q.isOdd ? s0.width : s0.height;
        final c = clampCrop(w, h, widget.crop);
        final (cw, _) = cropSize(w, h, c.z);
        final k = box.maxWidth / cw; // екранних точок на піксель картинки
        final left = box.maxWidth / 2 - c.cx * w * k,
            top = box.maxHeight / 2 - c.cy * h * k;
        final on = widget.onChange;
        void onStart(ScaleStartDetails _) => _start = c;
        void onUpdate(ScaleUpdateDetails d) {
          final st = _start ?? c;
          final z = st.z * d.scale;
          final (cw2, _) = cropSize(w, h, z.clamp(1.0, 8.0));
          final k2 = box.maxWidth / cw2;
          final cur = clampCrop(w, h, widget.crop);
          final nx =
              (d.pointerCount > 1 ? st.cx : cur.cx) -
              d.focalPointDelta.dx / (w * k2);
          final ny =
              (d.pointerCount > 1 ? st.cy : cur.cy) -
              d.focalPointDelta.dy / (h * k2);
          final n = clampCrop(w, h, Crop(z: z, cx: nx, cy: ny));
          if (d.pointerCount > 1) _start = Crop(z: st.z, cx: n.cx, cy: n.cy);
          on!(n);
        }

        // Жест забираємо одразу (eager), інакше вертикальний рух перехоплює прокрутка сторінки,
        // а горизонтальний — гортання фото. Подвійний дотик ловимо вручну.
        final (cwz, chz) = cropSize(w, h, c.z);
        final stuck =
            cwz >= w - 0.5 && chz >= h - 0.5; // при цьому зумі рухати нікуди
        return Listener(
          onPointerUp: on == null ? null : _tapUp,
          onPointerDown: on == null ? null : _tapDown,
          child: RawGestureDetector(
            gestures: on == null
                ? const {}
                : {
                    _EagerScale:
                        GestureRecognizerFactoryWithHandlers<_EagerScale>(
                          _EagerScale.new,
                          (r) => r
                            ..onStart = onStart
                            ..onUpdate = onUpdate,
                        ),
                  },
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                children: [
                  Positioned.fill(child: Container(color: Colors.black)),
                  Positioned(
                    left: left,
                    top: top,
                    width: w * k,
                    height: h * k,
                    child: RotatedBox(
                      quarterTurns: q,
                      child: Image.memory(
                        widget.bytes,
                        fit: BoxFit.fill,
                        gaplessPlayback: true,
                      ),
                    ),
                  ),
                  // сітка третин — легше вирівняти горизонт
                  IgnorePointer(
                    child: CustomPaint(size: Size.infinite, painter: _Thirds()),
                  ),
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '×${c.z.toStringAsFixed(1)} · 1280×720${stuck && on != null ? ' · збільште двома пальцями, щоб посунути' : ''}',
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  DateTime? _lastUp;
  Offset? _downAt;
  bool _moved = false;

  void _tapDown(PointerDownEvent e) {
    _downAt = e.position;
    _moved = false;
  }

  void _tapUp(PointerUpEvent e) {
    if (_downAt != null && (e.position - _downAt!).distance > 12) _moved = true;
    if (_moved) {
      _lastUp = null;
      return;
    }
    final now = DateTime.now();
    if (_lastUp != null &&
        now.difference(_lastUp!) < const Duration(milliseconds: 350)) {
      _lastUp = null;
      widget.onChange?.call(const Crop());
    } else {
      _lastUp = now;
    }
  }
}

/// Розпізнавач масштабу, що одразу виграє «арену» жестів у батьківських прокруток.
class _EagerScale extends ScaleGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

class _Thirds extends CustomPainter {
  @override
  void paint(Canvas canvas, Size s) {
    final p = Paint()
      ..color = Colors.white24
      ..strokeWidth = 1;
    for (final f in [1 / 3, 2 / 3]) {
      canvas.drawLine(Offset(s.width * f, 0), Offset(s.width * f, s.height), p);
      canvas.drawLine(
        Offset(0, s.height * f),
        Offset(s.width, s.height * f),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(_Thirds old) => false;
}
