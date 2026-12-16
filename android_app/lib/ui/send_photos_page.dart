import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/connector.dart';
import '../services/send_queue.dart';
import '../station.dart';
import 'common.dart';
import 'frame_preview.dart';

/// «Поділитися → AirStation»: фото з галереї одразу на рамку.
/// Канал: інтернет-сервер (якщо хмара задана як https://домен), інакше — Bluetooth / MQTT.
class SendPhotosPage extends StatefulWidget {
  const SendPhotosPage({super.key, required this.station, required this.files, this.demoCrop = false});
  final Station station;
  final List<XFile> files;
  final bool demoCrop;

  static bool Function(List<XFile>)? _open;

  /// Додати фото до вже відкритої сторінки. false — сторінки немає (або вона вже надсилає).
  static bool addToOpen(List<XFile> files) => _open?.call(files) ?? false;

  @override
  State<SendPhotosPage> createState() => _SendPhotosPageState();
}

class _SendPhotosPageState extends State<SendPhotosPage> {
  final List<Uint8List?> _thumbs = [];
  final List<Map<String, dynamic>> _look = [];
  final List<Crop?> _crop = []; // кадр пальцями (null — як налаштовано вище)
  final List<XFile> _files = [];
  int _page = 0;
  bool _show = true, _busy = false, _done = false;
  String _status = '';

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    SendPhotosPage._open = _addFiles;
    _files.addAll(widget.files);
    _thumbs.addAll(List.filled(widget.files.length, null));
    _look.addAll(List.generate(widget.files.length, (_) => {'rot': 0, 'fit': '', 'align': 'center'}));
    _crop.addAll(List.filled(widget.files.length, widget.demoCrop ? const Crop(z: 1.6, cx: 0.6, cy: 0.4) : null));
    for (final (i, f) in widget.files.indexed) {
      f.readAsBytes().then((b) {
        if (mounted) setState(() => _thumbs[i] = b);
      }).catchError((_) {});
    }
    // одразу шукаємо зв'язок, поки людина дивиться на фото
    if (!st.connected) connector.run(manual: true);
  }

  @override
  void dispose() {
    if (SendPhotosPage._open == _addFiles) SendPhotosPage._open = null;
    super.dispose();
  }

  /// Поставити в чергу й закрити: далі фото надсилаються у фоні (SendQueue) з повтором і сповіщенням.
  Future<void> _send() async {
    setState(() {
      _busy = true;
      _status = 'Зберігаю фото в чергу…';
    });
    try {
      final items = <(String, Uint8List, Map<String, dynamic>, List<double>?)>[];
      for (final (i, f) in _files.indexed) {
        final c = _crop[i];
        items.add((f.name, await f.readAsBytes(), Map<String, dynamic>.of(_look[i]), c == null ? null : [c.z, c.cx, c.cy]));
      }
      final n = await SendQueue.add(items, show: _show);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _done = true;
        _status = 'У черзі: $n фото. Надсилаю у фоні — сторінку можна закрити, про результат прийде сповіщення.';
      });
      await Future.delayed(const Duration(milliseconds: 1600));
      if (mounted) Navigator.of(context).maybePop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = 'Не вдалося зберегти фото: $e';
        });
      }
    }
  }

  /// Ще фото, якими поділились, поки сторінка відкрита — додати сюди ж, а не відкривати нову.
  bool _addFiles(List<XFile> files) {
    if (_busy || _done || !mounted) return false;
    setState(() {
      for (final f in files) {
        if (_files.any((x) => x.path == f.path && f.path.isNotEmpty)) continue;
        final i = _files.length;
        _files.add(f);
        _thumbs.add(null);
        _look.add({'rot': 0, 'fit': '', 'align': 'center'});
        _crop.add(null);
        f.readAsBytes().then((b) {
          if (mounted) setState(() => _thumbs[i] = b);
        }).catchError((_) {});
      }
    });
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final n = _files.length;
    return Scaffold(
      appBar: AppBar(title: Text(n == 1 ? 'Фото на рамку' : '$n фото на рамку')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        ListenableBuilder(
          listenable: st,
          builder: (context, _) => SizedBox(
            height: (MediaQuery.of(context).size.width - 32) * 9 / 16,
            child: PageView.builder(
              itemCount: n,
              physics: _crop[_page] != null ? const NeverScrollableScrollPhysics() : null,
              onPageChanged: (i) => setState(() => _page = i),
              itemBuilder: (_, i) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _thumbs[i] == null
                    ? Container(
                        decoration: BoxDecoration(color: kCard, borderRadius: BorderRadius.circular(10)),
                        child: const Center(child: CircularProgressIndicator(strokeWidth: 2)))
                    : _crop[i] != null
                    ? CropBox(
                        bytes: _thumbs[i]!,
                        rot: _look[i]['rot'] as int,
                        crop: _crop[i]!,
                        onChange: (c) => setState(() => _crop[i] = c),
                      )
                    : FramePreview(
                        bytes: _thumbs[i]!,
                        rot: _look[i]['rot'] as int,
                        fit: '${_look[i]['fit']}',
                        align: '${_look[i]['align']}',
                        settings: st.settings,
                      ),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 4),
          child: Text(
            _crop[_page] != null
                ? 'Тягніть фото пальцем, двома пальцями — зум, подвійний дотик — скинути'
                : n > 1
                ? 'Так фото ${_page + 1} з $n виглядатиме на рамці · гортайте вбік'
                : 'Так фото виглядатиме на рамці',
            textAlign: TextAlign.center,
            style: const TextStyle(color: kMuted, fontSize: 12),
          ),
        ),
        if (!_busy && !_done)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _crop[_page] == null
                ? OutlinedButton.icon(
                    onPressed: () => setState(() => _crop[_page] = const Crop()),
                    icon: const Icon(Icons.crop),
                    label: const Text('Кадрувати пальцями'),
                  )
                : Row(children: [
                    IconButton.filledTonal(
                      tooltip: 'Повернути ліворуч',
                      onPressed: () => setState(() {
                        _look[_page]['rot'] = ((_look[_page]['rot'] as int) + 270) % 360;
                        _crop[_page] = const Crop();
                      }),
                      icon: const Icon(Icons.rotate_left),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filledTonal(
                      tooltip: 'Повернути праворуч',
                      onPressed: () => setState(() {
                        _look[_page]['rot'] = ((_look[_page]['rot'] as int) + 90) % 360;
                        _crop[_page] = const Crop();
                      }),
                      icon: const Icon(Icons.rotate_right),
                    ),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: () => setState(() => _crop[_page] = null),
                      icon: const Icon(Icons.crop_free),
                      label: const Text('Без кадрування'),
                    ),
                  ]),
          ),
        if (!_busy && !_done && _crop[_page] == null)
          PhotoLookControls(
            rot: _look[_page]['rot'] as int,
            fit: '${_look[_page]['fit']}',
            align: '${_look[_page]['align']}',
            onChange: (c) => setState(() => _look[_page].addAll(c)),
          ),
        const SizedBox(height: 12),
        Card(
          child: SwitchListTile(
            secondary: const Icon(Icons.photo_outlined, color: kAccent),
            title: const Text('Показати одразу'),
            subtitle: const Text('Увімкнути на станції режим фоторамки з цим фото', style: TextStyle(color: kMuted, fontSize: 12)),
            value: _show,
            onChanged: _busy ? null : (v) => setState(() => _show = v),
          ),
        ),
        ListenableBuilder(
          listenable: st,
          builder: (context, _) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(children: [
              Icon(st.connected ? Icons.link : Icons.link_off, size: 16, color: st.connected ? kGood : kMuted),
              const SizedBox(width: 6),
              Expanded(
                child: ValueListenableBuilder<String?>(
                  valueListenable: connector.status,
                  builder: (_, s, _) => Text(
                    s ?? (st.connected ? 'Станція: ${st.label}' : 'Станція не підключена — спробую інтернет-сервер'),
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
              ),
            ]),
          ),
        ),
        if (_status.isNotEmpty) ...[
          Text(_status, style: TextStyle(color: _done ? kGood : null)),
          const SizedBox(height: 8),
          if (_busy) const LinearProgressIndicator(),
        ],
        const SizedBox(height: 16),
        if (_done)
          FilledButton.icon(onPressed: () => Navigator.of(context).maybePop(), icon: const Icon(Icons.check), label: const Text('Готово'))
        else
          FilledButton.icon(
            onPressed: _busy ? null : _send,
            icon: const Icon(Icons.send),
            label: Text(n == 1 ? 'Надіслати на рамку' : 'Надіслати $n фото'),
          ),
        const SizedBox(height: 8),
        const Text('Фото спершу зберігаються в черзі на телефоні, тож не загубляться, навіть якщо закрити додаток.',
            textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 11)),
      ]),
    );
  }
}
