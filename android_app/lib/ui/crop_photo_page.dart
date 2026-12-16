import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'common.dart';
import 'frame_preview.dart';

/// Перекадрувати фото, яке вже на станції: кадр зберігається в його налаштуваннях (photo_meta crop),
/// станція вирізає його з оригіналу — нічого не пересилаємо.
class CropPhotoPage extends StatefulWidget {
  const CropPhotoPage({super.key, required this.station, required this.name, this.thumb, this.crop});
  final Station station;
  final String name;
  final Uint8List? thumb;
  final Crop? crop;
  @override
  State<CropPhotoPage> createState() => _CropPhotoPageState();
}

class _CropPhotoPageState extends State<CropPhotoPage> {
  Uint8List? _img;
  late Crop _crop = widget.crop ?? const Crop();
  bool _busy = false;
  String? _err;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    _img = widget.thumb;
    _loadBig();
  }

  /// Найбільша мініатюра (400 px) — для точнішого кадрування.
  Future<void> _loadBig() async {
    try {
      final r = await st.request('photo_thumb', {'name': widget.name, 'size': 400}, const Duration(seconds: 30));
      final b = base64Decode('${r['b64']}');
      if (mounted) setState(() => _img = b);
    } catch (_) {}
  }

  Future<void> _save(Crop? c) async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final r = await st.request('photo_meta', {'name': widget.name, 'crop': c?.toJson(), 'show': true}, const Duration(seconds: 15));
      final meta = (r['meta'] as Map?) ?? {};
      if (c != null && !meta.containsKey('crop')) {
        throw Exception('Станція ще не вміє кадрувати збережені фото — оновіть станцію');
      }
      if (mounted) Navigator.of(context).pop(meta);
    } catch (e) {
      if (mounted) setState(() => _err = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Кадрувати фото')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          if (_img == null)
            const AspectRatio(aspectRatio: 16 / 9, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
          else
            CropBox(bytes: _img!, rot: 0, crop: _crop, onChange: _busy ? null : (c) => setState(() => _crop = c)),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Тягніть фото пальцем, двома пальцями — зум, подвійний дотик — скинути. '
                'Рамка = екран станції.', textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 12)),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _busy ? null : () => _save(_crop),
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.check),
            label: const Text('Зберегти кадр і показати'),
          ),
          const SizedBox(height: 8),
          if (widget.crop != null)
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _save(null),
              icon: const Icon(Icons.crop_free),
              label: const Text('Прибрати свій кадр'),
            ),
          if (_err != null)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(_err!, style: const TextStyle(color: kBad))),
        ]),
      );
}
