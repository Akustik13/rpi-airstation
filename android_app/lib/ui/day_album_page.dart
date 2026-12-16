import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../services/photo_today.dart';
import '../station.dart';
import 'albums_page.dart';
import 'common.dart';

/// Альбом дня: повноекранний перегляд зі свайпом (фото вже на телефоні — відкривається миттєво).
class DayAlbumPage extends StatefulWidget {
  const DayAlbumPage({super.key, required this.station, this.initialIndex = 0});
  final Station station;

  /// З якого фото почати (тап по віджету «Спогад дня» — те, що на ньому зараз).
  final int initialIndex;
  @override
  State<DayAlbumPage> createState() => _DayAlbumPageState();
}

class _DayAlbumPageState extends State<DayAlbumPage> {
  DayAlbum? _a;
  bool _loading = true, _chrome = true;
  String? _msg;
  int _page = 0;
  PageController _ctl = PageController();
  final Map<String, Future<Uint8List?>> _img = {};

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open({bool fresh = false}) async {
    setState(() {
      _loading = true;
      _msg = null;
    });
    var a = fresh ? null : await PhotoToday.cached();
    final today = PhotoToday.day(DateTime.now());
    if ((a == null || a.date != today || fresh) && st.connected && !st.offline) {
      try {
        a = await PhotoToday.prepare(st, notify: false) ?? a;
        if (a == null) {
          _msg = 'Сьогодні станція не підібрала спогадів. Додайте фото з датою зйомки — і вони з\'являться.';
        }
      } catch (e) {
        _msg = '$e'.contains('unknown_op') ? 'Оновіть станцію до 6.76+, щоб був альбом дня.' : 'Не вдалося: $e';
      }
    } else if (a == null) {
      _msg = 'Альбом дня ще не готовий — підключіться до станції.';
    }
    if (!mounted) return;
    _img.clear();
    final start = a == null || a.photos.isEmpty || fresh ? 0 : PhotoToday.photoIndexOfSlide(a, widget.initialIndex);
    _ctl.dispose();
    setState(() {
      _a = a;
      _page = start;
      _ctl = PageController(initialPage: start);
      _loading = false;
    });
  }

  Future<Uint8List?> _image(String n) => _img[n] ??= () async {
    final b = await PhotoToday.image(_a!, n);
    return b ?? (st.connected ? await Thumbs.get(st, n) : null); // не встигли завантажити — мініатюра наживо
  }();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    if (a == null || a.photos.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: const Text('Альбом дня')),
        body: Center(
          child: _loading
              ? const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 12),
                    Text('Готую альбом дня…', style: TextStyle(color: kMuted)),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    _msg ?? 'Порожньо',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: kMuted),
                  ),
                ),
        ),
      );
    }
    final photos = a.photos;
    final name = photos[_page.clamp(0, photos.length - 1)];
    final sec = a.sectionOf(name);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          PageView.builder(
            controller: _ctl,
            itemCount: photos.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) => GestureDetector(
              onTap: () => setState(() => _chrome = !_chrome),
              child: FutureBuilder<Uint8List?>(
                future: _image(photos[i]),
                builder: (_, s) => s.data != null
                    ? InteractiveViewer(
                        maxScale: 4,
                        child: Center(child: Image.memory(s.data!, fit: BoxFit.contain, gaplessPlayback: true)),
                      )
                    : Center(
                        child: s.connectionState == ConnectionState.done
                            ? const Icon(Icons.image_not_supported_outlined, color: kMuted, size: 48)
                            : const CircularProgressIndicator(),
                      ),
              ),
            ),
          ),
          AnimatedOpacity(
            opacity: _chrome ? 1 : 0,
            duration: const Duration(milliseconds: 200),
            child: IgnorePointer(
              ignoring: !_chrome,
              child: Column(
                children: [
                  Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xCC000000), Color(0x00000000)],
                      ),
                    ),
                    child: SafeArea(
                      bottom: false,
                      child: Row(
                        children: [
                          const BackButton(color: Colors.white),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if ((sec?.when ?? '').isNotEmpty)
                                  Text(
                                    sec!.when,
                                    style: const TextStyle(color: kWarn, fontSize: 12, fontWeight: FontWeight.w600),
                                  ),
                                Text(
                                  sec?.title ?? a.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if ((sec?.sub ?? '').isNotEmpty)
                                  Text(sec!.sub, style: const TextStyle(color: Colors.white70, fontSize: 12)),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Оновити зі станції',
                            onPressed: _loading ? null : () => _open(fresh: true),
                            icon: const Icon(Icons.refresh, color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [Color(0xCC000000), Color(0x00000000)],
                      ),
                    ),
                    padding: const EdgeInsets.fromLTRB(16, 24, 16, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if ((sec?.desc ?? '').isNotEmpty)
                          Text(sec!.desc, style: const TextStyle(color: Colors.white, fontSize: 14)),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Text('${_page + 1} / ${photos.length}', style: const TextStyle(color: Colors.white70)),
                            const Spacer(),
                            if (st.connected && !st.offline)
                              FilledButton.tonalIcon(
                                onPressed: () async {
                                  final ok = await st.command('photo_show', {'name': name, 'frame': true});
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(content: Text(ok ? 'Показую на рамці' : 'Станція не відповіла')),
                                    );
                                  }
                                },
                                icon: const Icon(Icons.tv),
                                label: const Text('На рамку'),
                              ),
                          ],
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
