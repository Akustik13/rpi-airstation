import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../services/connector.dart';
import '../services/photo_send.dart';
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
  @override
  State<SendPhotosPage> createState() => _SendPhotosPageState();
}

class _SendPhotosPageState extends State<SendPhotosPage> {
  final List<Uint8List?> _thumbs = [];
  final List<Map<String, dynamic>> _look = [];
  final List<Crop?> _crop = []; // кадр пальцями (null — як налаштовано вище)
  int _page = 0;
  bool _show = true, _busy = false, _cancel = false, _done = false;
  String _status = '';
  double? _frac;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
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

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _cancel = false;
      _status = 'Готую фото…';
      _frac = null;
    });
    try {
      final prepared = <(String, Uint8List)>[];
      final looks = [for (final l in _look) Map<String, dynamic>.of(l)];
      for (final (i, f) in widget.files.indexed) {
        setState(() => _status = 'Готую фото ${i + 1} з ${widget.files.length}…');
        final c = _crop[i];
        if (c != null) {
          // свій кадр: телефон сам вирізає 1280×720, станція показує його на весь екран без обрізки
          prepared.add((jpgName(f.name), await cropJpeg(await f.readAsBytes(), looks[i]['rot'] as int, c.z, c.cx, c.cy)));
          looks[i] = {'rot': 0, 'fit': 'cover', 'align': 'center'};
        } else {
          prepared.add((jpgName(f.name), await prepareJpeg(await f.readAsBytes())));
        }
      }
      // 1) інтернет-сервер — найшвидше
      final c0 = await Connector.savedCloud();
      final lan = await Connector.savedLan();
      for (final c in [?c0, ?lan]) {
        final cfg = await Connector.hubAuth(c);
        if (hubBase(cfg) == null) continue;
        try {
          setState(() => _status = c == lan ? 'Надсилаю через сервер у домашній мережі…' : 'Надсилаю через інтернет…');
          final names = await sendViaServer(cfg, prepared);
          for (final (i, n) in names.indexed) {
            if (i < looks.length && _changed(looks[i])) applyMetaWhenSynced(st, n, looks[i]);
          }
          if (_show && names.isNotEmpty) showWhenSynced(st, names.last);
          _finish('Надіслано через сервер: ${names.length}. На рамці за кілька секунд.');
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
            onStatus: (m) {
              if (mounted) setState(() => _status = m);
            },
            cancelled: () => _cancel || !mounted);
        if (r != null) {
          ok++;
          if (_changed(looks[i])) {
            try {
              await st.request('photo_meta', {'name': r, ...looks[i], if (_show && i == prepared.length - 1) 'show': true});
            } catch (_) {/* станція до 6.64 — без налаштувань фото */}
          }
        }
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

  bool _changed(Map<String, dynamic> m) => m['rot'] != 0 || m['fit'] != '' || m['align'] != 'center';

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
