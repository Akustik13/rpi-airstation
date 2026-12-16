import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'albums_page.dart';
import 'common.dart';

/// «Зараз на рамці»: яке фото показується, звідки підбірка і що буде далі (op photo_now, станція 6.77+).
class NowPlayingPage extends StatefulWidget {
  const NowPlayingPage({super.key, required this.station});
  final Station station;
  @override
  State<NowPlayingPage> createState() => _NowPlayingPageState();
}

class _NowPlayingPageState extends State<NowPlayingPage> {
  Map<String, dynamic>? _d;
  bool _loading = true, _old = false;
  String? _err;
  int _left = 0; // секунд до наступного фото
  Timer? _tick;
  final Map<String, Uint8List> _big = {};
  int _gen = 0;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    _load();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _d == null) return;
      if (_left > 0) setState(() => _left--);
      // фото мало змінитись — перечитати (з невеликим запасом)
      if (_left == 0 && _d!['on_screen'] == true && !_loading) {
        _left = -3;
        Future.delayed(const Duration(milliseconds: 1500), _load);
      } else if (_left < 0) {
        _left++;
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final g = ++_gen;
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      Map<String, dynamic> r;
      try {
        r = await st.request('photo_now', {'limit': 300}, const Duration(seconds: 20));
        _old = false;
      } catch (e) {
        if (!'$e'.contains('unknown_op')) rethrow;
        // станція до 6.77 — знаємо лише поточне фото
        final l = await st.request('photo_list', null, const Duration(seconds: 15));
        r = {
          'current': l['current'] ?? '',
          'frame': l['frame'],
          'list': [],
          'idx': -1,
          'count': (l['list'] as List?)?.length ?? 0,
        };
        _old = true;
      }
      if (!mounted || g != _gen) return;
      _d = r;
      _left = (r['next_in'] as num?)?.toInt() ?? 0;
      final cur = '${r['current'] ?? ''}';
      if (cur.isNotEmpty && !_big.containsKey(cur)) _loadBig(cur);
    } catch (e) {
      _err = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted && g == _gen) setState(() => _loading = false);
  }

  Future<void> _loadBig(String n) async {
    try {
      final r = await st.request('photo_thumb', {'name': n, 'size': 640}, const Duration(seconds: 30));
      _big[n] = base64Decode('${r['b64']}');
      if (mounted) setState(() {});
    } catch (_) {}
  }

  List<Map<String, dynamic>> get _list =>
      ((_d?['list'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();

  int get _idx => (_d?['idx'] as num?)?.toInt() ?? -1;

  Future<void> _show(String name) async {
    await st.command('photo_show', {'name': name, 'frame': true});
    _big.remove(name);
    await Future.delayed(const Duration(milliseconds: 600));
    await _load();
  }

  /// Сусіднє не приховане фото у списку показу.
  String? _neighbour(int dir) {
    final l = _list;
    if (l.isEmpty || _idx < 0) return null;
    for (var k = 1; k < l.length; k++) {
      final m = l[(_idx + dir * k) % l.length];
      if (m['hidden'] != true) return '${m['name']}';
    }
    return null;
  }

  /// Що буде далі: від поточного, по колу.
  List<(int, Map<String, dynamic>)> get _upcoming {
    final l = _list;
    if (l.isEmpty) return const [];
    final start = _idx < 0 ? 0 : _idx + 1;
    return [
      for (var k = 0; k < l.length - (_idx < 0 ? 0 : 1) && k < 40; k++)
        ((start + k) % l.length, l[(start + k) % l.length]),
    ];
  }

  String _caption(Map<String, dynamic> m) => [
    for (final k in ['caption', 'topic'])
      if ('${m[k] ?? ''}'.isNotEmpty) '${m[k]}',
  ].join(' · ');

  String _short(String n) {
    final b = n.split('/').last;
    final dot = b.lastIndexOf('.');
    return (dot > 0 ? b.substring(0, dot) : b).replaceAll('_', ' ');
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Зараз на рамці'),
        actions: [IconButton(tooltip: 'Оновити', onPressed: _load, icon: const Icon(Icons.refresh))],
      ),
      body: d == null
          ? Center(
              child: _err != null
                  ? Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(_err!, textAlign: TextAlign.center),
                    )
                  : const CircularProgressIndicator(),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  _current(d),
                  const SizedBox(height: 8),
                  _controls(d),
                  if (_old)
                    const Card(
                      child: ListTile(
                        leading: Icon(Icons.system_update, color: kWarn),
                        title: Text('Оновіть станцію до 6.77'),
                        subtitle: Text(
                          'Тоді тут буде видно всю чергу показу й підписи.',
                          style: TextStyle(color: kMuted),
                        ),
                      ),
                    ),
                  if (_list.isNotEmpty) ...[
                    SectionTitle(d['order'] == 'shuffle' ? 'Далі (випадковий порядок)' : 'Далі в черзі'),
                    for (final (i, m) in _upcoming) _queueTile(i, m),
                    if (_list.length < ((d['count'] as num?)?.toInt() ?? 0))
                      Padding(
                        padding: const EdgeInsets.all(8),
                        child: Text(
                          'Показано ${_list.length} з ${d['count']}',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                      ),
                  ],
                ],
              ),
            ),
    );
  }

  Widget _current(Map<String, dynamic> d) {
    final cur = '${d['current'] ?? ''}';
    final m = _idx >= 0 && _idx < _list.length ? _list[_idx] : const <String, dynamic>{};
    final cap = _caption(m);
    final title = '${d['title'] ?? d['source_title'] ?? ''}';
    final count = (d['count'] as num?)?.toInt() ?? 0;
    final b = _big[cur];
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ColoredBox(
              color: Colors.black,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (b != null)
                    Image.memory(b, fit: BoxFit.contain, gaplessPlayback: true)
                  else if (cur.isNotEmpty)
                    ThumbImage(station: st, name: cur, radius: 0)
                  else
                    const Center(child: Icon(Icons.image_not_supported_outlined, color: kMuted, size: 40)),
                  Positioned(
                    left: 8,
                    top: 8,
                    child: _pill(
                      d['on_screen'] == true
                          ? 'на екрані'
                          : (d['frame'] == true ? 'рамка ввімкнена' : 'рамка вимкнена'),
                      d['on_screen'] == true ? kGood : kMuted,
                    ),
                  ),
                  if (d['on_screen'] == true && _left > 0)
                    Positioned(right: 8, top: 8, child: _pill('далі через $_left с', kAccent)),
                  if (_loading)
                    const Positioned(
                      right: 8,
                      bottom: 8,
                      child: SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  cap.isNotEmpty ? cap : (cur.isEmpty ? 'Нічого не показується' : _short(cur)),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
                if ('${m['desc'] ?? ''}'.isNotEmpty) Text('${m['desc']}', style: const TextStyle(color: kMuted)),
                const SizedBox(height: 4),
                Text(
                  [
                    if (title.isNotEmpty) 'Підбірка: $title',
                    if (_idx >= 0 && count > 0) 'фото ${_idx + 1} з $count',
                    if ((d['sec'] as num?) != null) 'кожні ${_dur((d['sec'] as num).toInt())}',
                  ].join(' · '),
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _dur(int s) => s >= 60 && s % 60 == 0 ? '${s ~/ 60} хв' : '$s с';

  Widget _pill(String t, Color c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(10)),
    child: Text(
      t,
      style: TextStyle(color: c, fontSize: 11, fontWeight: FontWeight.w600),
    ),
  );

  Widget _controls(Map<String, dynamic> d) {
    final prev = _neighbour(-1), next = _neighbour(1);
    return Row(
      children: [
        IconButton.filledTonal(
          tooltip: 'Попереднє',
          onPressed: prev == null ? null : () => _show(prev),
          icon: const Icon(Icons.skip_previous),
        ),
        const SizedBox(width: 8),
        IconButton.filledTonal(
          tooltip: 'Наступне',
          onPressed: next == null ? null : () => _show(next),
          icon: const Icon(Icons.skip_next),
        ),
        const SizedBox(width: 8),
        // на вузькому екрані кнопка стискається, а не вилазить за край
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: d['frame'] != true
                  ? FilledButton.icon(
                      onPressed: () async {
                        await st.command('photo_show', {'frame': true});
                        await _load();
                      },
                      icon: const Icon(Icons.tv),
                      label: const Text('Увімкнути рамку'),
                    )
                  : OutlinedButton.icon(
                      onPressed: () async {
                        await Navigator.of(context).push(MaterialPageRoute(builder: (_) => AlbumsPage(station: st)));
                        if (mounted) _load();
                      },
                      icon: const Icon(Icons.auto_awesome),
                      label: const Text('Змінити підбірку'),
                    ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _queueTile(int i, Map<String, dynamic> m) {
    final n = '${m['name']}';
    final hidden = m['hidden'] == true;
    final cap = _caption(m);
    return Opacity(
      opacity: hidden ? 0.45 : 1,
      child: Card(
        margin: const EdgeInsets.only(bottom: 6),
        child: ListTile(
          dense: true,
          contentPadding: const EdgeInsets.fromLTRB(8, 2, 8, 2),
          leading: SizedBox(
            width: 64,
            height: 40,
            child: ThumbImage(station: st, name: n, radius: 6),
          ),
          title: Text(cap.isNotEmpty ? cap : _short(n), maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(
            hidden ? '№${i + 1} · приховане — рамка пропустить' : '№${i + 1}',
            style: const TextStyle(color: kMuted, fontSize: 11),
          ),
          trailing: hidden
              ? const Icon(Icons.visibility_off, size: 18, color: kMuted)
              : const Icon(Icons.play_arrow, color: kAccent),
          onTap: hidden ? null : () => _show(n),
        ),
      ),
    );
  }
}
