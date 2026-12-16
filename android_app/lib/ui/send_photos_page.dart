import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/connector.dart';
import '../services/photo_send.dart';
import '../station.dart';
import 'common.dart';

/// «Поділитися → AirStation»: фото з галереї одразу на рамку.
/// Канал: інтернет-сервер (якщо хмара задана як https://домен), інакше — Bluetooth / MQTT.
class SendPhotosPage extends StatefulWidget {
  const SendPhotosPage({super.key, required this.station, required this.files});
  final Station station;
  final List<XFile> files;
  @override
  State<SendPhotosPage> createState() => _SendPhotosPageState();
}

class _SendPhotosPageState extends State<SendPhotosPage> {
  final List<Uint8List?> _thumbs = [];
  bool _show = true, _busy = false, _cancel = false, _done = false;
  String _status = '';
  double? _frac;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    _thumbs.addAll(List.filled(widget.files.length, null));
    for (final (i, f) in widget.files.indexed) {
      f.readAsBytes().then((b) {
        if (mounted) setState(() => _thumbs[i] = b);
      }).catchError((_) {});
    }
    // одразу шукаємо зв'язок, поки людина дивиться на фото
    if (!st.connected) connector.run(manual: true);
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _cancel = false;
      _status = 'Готую фото…';
      _frac = null;
    });
    try {
      final prepared = <(String, Uint8List)>[];
      for (final (i, f) in widget.files.indexed) {
        setState(() => _status = 'Готую фото ${i + 1} з ${widget.files.length}…');
        prepared.add((jpgName(f.name), await prepareJpeg(await f.readAsBytes())));
      }
      // 1) інтернет-сервер — найшвидше
      final cfg = await Connector.savedCloud();
      if (cfg != null && hubBase(cfg) != null) {
        try {
          setState(() => _status = 'Надсилаю через інтернет…');
          final names = await sendViaServer(cfg, prepared);
          if (_show && names.isNotEmpty) showWhenSynced(st, names.last);
          _finish('Надіслано через інтернет: ${names.length}. На рамці за кілька секунд.');
          return;
        } catch (e) {
          setState(() => _status = 'Інтернет не вдався ($e), пробую напряму…');
        }
      }
      // 2) напряму через станцію (Bluetooth або хмара MQTT)
      if (!st.connected) {
        setState(() => _status = 'Підключаюсь до станції…');
        await connector.run(manual: true);
      }
      if (!st.connected) throw Exception('Станція недоступна ні через інтернет, ні по Bluetooth');
      var ok = 0;
      for (final (i, (name, bytes)) in prepared.indexed) {
        if (_cancel) break;
        setState(() {
          _status = 'Надсилаю ${i + 1} з ${prepared.length} (${st.label})…';
          _frac = 0;
        });
        final r = await sendViaStation(st, name, bytes,
            show: _show && i == prepared.length - 1,
            progress: (f) {
              if (mounted) setState(() => _frac = f);
            },
            cancelled: () => _cancel || !mounted);
        if (r != null) ok++;
      }
      if (_show && ok > 0) await st.command('photo_show', {'frame': true});
      _finish(_cancel ? 'Скасовано. Надіслано: $ok' : 'Готово: $ok фото на рамці');
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '${e is Exception ? '$e'.replaceFirst('Exception: ', '') : e}';
        });
      }
    }
  }

  void _finish(String msg) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _done = true;
      _status = msg;
      _frac = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.files.length;
    return Scaffold(
      appBar: AppBar(title: Text(n == 1 ? 'Фото на рамку' : '$n фото на рамку')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        GridView.count(
          crossAxisCount: n == 1 ? 1 : 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 6,
          crossAxisSpacing: 6,
          childAspectRatio: n == 1 ? 16 / 10 : 1,
          children: [
            for (final t in _thumbs)
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: t == null
                    ? Container(color: kCard, child: const Center(child: CircularProgressIndicator(strokeWidth: 2)))
                    : Image.memory(t, fit: BoxFit.cover, cacheWidth: 400),
              ),
          ],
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
          if (_busy) LinearProgressIndicator(value: _frac),
        ],
        const SizedBox(height: 16),
        if (_done)
          FilledButton.icon(onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.check), label: const Text('Готово'))
        else if (_busy)
          OutlinedButton.icon(
              onPressed: () => setState(() => _cancel = true), icon: const Icon(Icons.close), label: const Text('Скасувати'))
        else
          FilledButton.icon(
            onPressed: _send,
            icon: const Icon(Icons.send),
            label: Text(n == 1 ? 'Надіслати на рамку' : 'Надіслати $n фото'),
          ),
      ]),
    );
  }
}
