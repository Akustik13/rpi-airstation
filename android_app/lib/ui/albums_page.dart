import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../station.dart';
import '../services/photo_today.dart';
import 'common.dart';
import 'day_album_page.dart';

/// Мініатюри фото станції (спільний кеш для альбомів).
class Thumbs {
  static final Map<String, Uint8List> _c = {};
  static final Map<String, Future<Uint8List?>> _pending = {};

  static Uint8List? cached(String n) => _c[n];

  static Future<Uint8List?> get(Station st, String n) {
    if (n.isEmpty) return Future.value(null);
    if (_c[n] != null) return Future.value(_c[n]);
    return _pending[n] ??= () async {
      try {
        final r = await st.request('photo_thumb', {'name': n, 'size': 200}, const Duration(seconds: 20));
        return _c[n] = base64Decode('${r['b64']}');
      } catch (_) {
        return null;
      } finally {
        _pending.remove(n);
      }
    }();
  }
}

class ThumbImage extends StatelessWidget {
  const ThumbImage({super.key, required this.station, required this.name, this.radius = 10});
  final Station station;
  final String name;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final c = Thumbs.cached(name);
    Widget box(Widget child) => ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: ColoredBox(color: const Color(0xFF1C2740), child: child),
        );
    if (c != null) return box(Image.memory(c, fit: BoxFit.cover, gaplessPlayback: true));
    return FutureBuilder<Uint8List?>(
      future: Thumbs.get(station, name),
      builder: (_, s) => box(s.data != null
          ? Image.memory(s.data!, fit: BoxFit.cover, gaplessPlayback: true)
          : const Center(child: Icon(Icons.image_outlined, color: kMuted))),
    );
  }
}

const kCatIcons = <String, IconData>{
  'vacation': Icons.beach_access,
  'holiday': Icons.celebration,
  'family': Icons.family_restroom,
  'dates': Icons.favorite,
  'hobby': Icons.bakery_dining,
  'other': Icons.photo_album_outlined,
};

const kMemIcons = <String, IconData>{
  'otd': Icons.history,
  'trip': Icons.flight_takeoff,
  'day': Icons.event,
  'season': Icons.ac_unit,
  'holiday': Icons.celebration,
  'date': Icons.favorite,
};

/// Альбоми, категорії й спогади фоторамки (станція 6.76+, op photo_albums).
class AlbumsPage extends StatefulWidget {
  const AlbumsPage({super.key, required this.station, this.initialTab = 0});
  final Station station;
  final int initialTab;

  @override
  State<AlbumsPage> createState() => _AlbumsPageState();
}

class _AlbumsPageState extends State<AlbumsPage> {
  Station get st => widget.station;
  Map<String, dynamic>? _d;
  String? _err;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      _d = await st.request('photo_albums', {'photos': true}, const Duration(seconds: 25));
      _err = null;
    } catch (e) {
      final s = '$e'.replaceFirst('Exception: ', '');
      _err = s.contains('unknown_op') ? 'Оновіть станцію до 6.76 — там з\'явились альбоми й спогади' : s;
    }
    if (mounted) setState(() => _loading = false);
  }

  List<Map<String, dynamic>> _list(String k) =>
      ((_d?[k] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();

  String get _source => '${_d?['source'] ?? 'all'}';

  Future<void> play(String src, String title) async {
    try {
      final r = await st.request('photo_source', {'src': src}, const Duration(seconds: 20));
      _d?['source'] = r['source'];
      _d?['source_title'] = r['title'];
      if (mounted) setState(() {});
      _snack('На рамці: ${r['title'] ?? title} (${r['count']} фото)');
    } catch (e) {
      _snack('$e'.replaceFirst('Exception: ', ''));
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _editAlbum([Map<String, dynamic>? al]) async {
    final res = await showAlbumEditor(context, al, _list('cats'));
    if (res == null) return;
    try {
      await st.request('photo_album', {'action': al == null ? 'create' : 'update', if (al != null) 'id': al['id'], ...res},
          const Duration(seconds: 15));
      await _load();
    } catch (e) {
      _snack('$e'.replaceFirst('Exception: ', ''));
    }
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      initialIndex: widget.initialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Альбоми й спогади'),
          actions: [IconButton(tooltip: 'Оновити', onPressed: _load, icon: const Icon(Icons.refresh))],
          bottom: const TabBar(tabs: [Tab(text: 'Спогади'), Tab(text: 'Категорії'), Tab(text: 'Альбоми')]),
        ),
        floatingActionButton: _d == null
            ? null
            : FloatingActionButton.extended(
                onPressed: () => _editAlbum(),
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('Новий альбом'),
              ),
        body: _loading && _d == null
            ? const Center(child: CircularProgressIndicator())
            : _err != null
                ? ListView(padding: const EdgeInsets.all(16), children: [
                    Card(child: ListTile(leading: const Icon(Icons.info_outline, color: kWarn), title: Text(_err!))),
                  ])
                : RefreshIndicator(
                    onRefresh: _load,
                    child: TabBarView(children: [_memoriesTab(), _categoriesTab(), _albumsTab()]),
                  ),
      ),
    );
  }

  // ── Що зараз на рамці ─────────────────────────────────────────────────────
  Widget _nowCard() {
    final all = _source == 'all';
    return Card(
      color: const Color(0xFF16324A),
      child: ListTile(
        leading: const Icon(Icons.tv, color: kAccent),
        title: Text('На рамці: ${_d?['source_title'] ?? 'Усі фото'}'),
        subtitle: Text('${_d?['indexed'] ?? 0} фото з датою · ${_d?['with_gps'] ?? 0} з місцем',
            style: const TextStyle(color: kMuted, fontSize: 12)),
        trailing: all ? null : TextButton(onPressed: () => play('all', 'Усі фото'), child: const Text('Усі фото')),
      ),
    );
  }

  Widget _playBtn(String src, String title) => IconButton(
        tooltip: 'Показати на рамці',
        onPressed: () => play(src, title),
        icon: Icon(_source == src ? Icons.tv : Icons.play_circle_outline, color: kAccent),
      );

  // ── Спогади ───────────────────────────────────────────────────────────────
  Widget _memoriesTab() {
    final occ = _list('occasions');
    final mems = _list('memories');
    final fe = ((_d?['featured'] as List?) ?? []).map((e) => '$e').toSet();
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 96), children: [
      _nowCard(),
      for (final o in occ) _occasionCard(o),
      Card(
        child: Column(children: [
          SwitchListTile(
            value: _source == 'memories',
            onChanged: (v) => play(v ? 'memories' : 'all', v ? 'Спогади дня' : 'Усі фото'),
            secondary: const Icon(Icons.auto_awesome, color: kAccent),
            title: const Text('Спогади дня на рамці'),
            subtitle: const Text('Щодня нова добірка: «у цей день», поїздки, свята, сезони',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ),
          SwitchListTile(
            value: st.settings['photo_occasion'] != '0',
            onChanged: (v) => st.saveSettings({'photo_occasion': v ? '1' : '0'}).then((_) => setState(() {})),
            secondary: const Icon(Icons.favorite_outline, color: kAccent),
            title: const Text('Особливі дні й свята'),
            subtitle: const Text('У сам день і напередодні рамка крутить лише їхню підбірку',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ),
        ]),
      ),
      MorningCard(station: st),
      SectionTitle('Спогади · ${mems.length}'),
      if (mems.isEmpty)
        const Card(
          child: ListTile(
            leading: Icon(Icons.photo_library_outlined, color: kMuted),
            title: Text('Спогадів ще немає'),
            subtitle: Text(
                'Їх складає станція з дати зйомки й місця (EXIF). Надсилайте фото з додатка — дата й GPS тепер зберігаються.',
                style: TextStyle(color: kMuted)),
          ),
        ),
      for (final m in mems) _memTile(m, fe.contains('${m['id']}')),
    ]);
  }

  Widget _occasionCard(Map<String, dynamic> o) {
    final src = o['kind'] == 'date' ? 'album:${o['album']}' : 'mem:${o['id']}';
    return Card(
      color: const Color(0xFF3A1E3A),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openPhotos('${o['title']}', ((o['photos'] as List?) ?? []).map((e) => '$e').toList(), src),
        child: Row(children: [
          SizedBox(width: 110, height: 96, child: ThumbImage(station: st, name: '${o['cover']}', radius: 0)),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${o['when']}', style: const TextStyle(color: kWarn, fontSize: 12, fontWeight: FontWeight.w600)),
                Text('${o['title']}${(o['sub'] ?? '') != '' ? ' · ${o['sub']}' : ''}',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                if ((o['desc'] ?? '') != '')
                  Text('${o['desc']}', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted)),
                Text('${o['count']} фото', style: const TextStyle(color: kMuted, fontSize: 12)),
              ]),
            ),
          ),
          _playBtn(src, '${o['title']}'),
        ]),
      ),
    );
  }

  Widget _memTile(Map<String, dynamic> m, bool featured) {
    final src = 'mem:${m['id']}';
    return Card(
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
        leading: SizedBox(width: 64, height: 48, child: ThumbImage(station: st, name: '${m['cover']}', radius: 8)),
        title: Row(children: [
          Icon(kMemIcons['${m['kind']}'] ?? Icons.photo, size: 16, color: kMuted),
          const SizedBox(width: 6),
          Expanded(child: Text('${m['title']}', overflow: TextOverflow.ellipsis)),
          if (featured) const Icon(Icons.star, size: 16, color: kWarn),
        ]),
        subtitle: Text([if ((m['desc'] ?? '') != '') '${m['desc']}', '${m['sub']}'].join(' · '),
            style: const TextStyle(color: kMuted, fontSize: 12)),
        trailing: _playBtn(src, '${m['title']}'),
        onTap: () => _openPhotos('${m['title']}', ((m['photos'] as List?) ?? []).map((e) => '$e').toList(), src),
      ),
    );
  }

  // ── Категорії по роках ────────────────────────────────────────────────────
  Widget _categoriesTab() {
    final cats = _list('categories');
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 96), children: [
      _nowCard(),
      if (cats.isEmpty)
        const Card(
          child: ListTile(
            leading: Icon(Icons.category_outlined, color: kMuted),
            title: Text('Категорій ще немає'),
            subtitle: Text('Відпустки з\'являються самі з фото з GPS (далі 50 км від дому), свята — з дати зйомки. '
                'Свої альбоми можна віднести до категорії: Відпустки, Свята, Сім\'я, Хобі…',
                style: TextStyle(color: kMuted)),
          ),
        ),
      for (final c in cats)
        Card(
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            initiallyExpanded: cats.length <= 2,
            leading: Icon(kCatIcons['${c['id']}'] ?? Icons.photo_album_outlined, color: kAccent),
            title: Text('${c['title']}'),
            subtitle: Text('${c['count']} фото · ${(c['years'] as List).length} р.', style: const TextStyle(color: kMuted, fontSize: 12)),
            trailing: _playBtn('${c['src']}', '${c['title']}'),
            children: [
              for (final y in (c['years'] as List).cast<Map>())
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 4, 10),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Text('${y['year']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () => play('${y['src']}', '${c['title']} ${y['year']}'),
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: Text('Увесь ${y['year']}'),
                      ),
                    ]),
                    SizedBox(
                      height: 132,
                      child: ListView(scrollDirection: Axis.horizontal, children: [
                        for (final it in (y['items'] as List).cast<Map>()) _itemCard(it.cast<String, dynamic>()),
                      ]),
                    ),
                  ]),
                ),
            ],
          ),
        ),
    ]);
  }

  Widget _itemCard(Map<String, dynamic> it) {
    final src = '${it['src']}';
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: () => _openPhotos('${it['title']}', ((it['photos'] as List?) ?? []).map((e) => '$e').toList(), src),
        child: SizedBox(
          width: 150,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              height: 84,
              width: 150,
              child: Stack(fit: StackFit.expand, children: [
                ThumbImage(station: st, name: '${it['cover']}'),
                if (_source == src) const Positioned(left: 4, top: 4, child: Icon(Icons.tv, size: 16, color: kAccent)),
              ]),
            ),
            const SizedBox(height: 4),
            Text('${it['title']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            Text('${it['sub']}', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 11)),
          ]),
        ),
      ),
    );
  }

  // ── Альбоми ───────────────────────────────────────────────────────────────
  Widget _albumsTab() {
    final al = _list('albums');
    final au = _list('auto');
    final cats = {for (final c in _list('cats')) '${c['id']}': '${c['title']}'};
    return ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 96), children: [
      _nowCard(),
      SectionTitle('Мої альбоми · ${al.length}'),
      if (al.isEmpty)
        const Card(
          child: ListTile(
            leading: Icon(Icons.create_new_folder_outlined, color: kMuted),
            title: Text('Альбомів ще немає'),
            subtitle: Text('«Новий альбом»: назва, короткий опис теми (видно на рамці), категорія і, за бажання, '
                'особлива дата — напр. весілля: у цей день і напередодні рамка покаже саме цю підбірку.',
                style: TextStyle(color: kMuted)),
          ),
        ),
      for (final a in al)
        Card(
          child: ListTile(
            contentPadding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            leading: SizedBox(width: 64, height: 48, child: ThumbImage(station: st, name: '${a['cover']}', radius: 8)),
            title: Text('${a['name']}'),
            subtitle: Text(
                [
                  '${a['count']} фото',
                  cats['${a['cat']}'] ?? '',
                  if ((a['date'] ?? '') != '') '♥ ${fmtAlbumDate('${a['date']}')}',
                  if (a['theme'] == true) 'інколи в показі',
                  if ((a['desc'] ?? '') != '') '${a['desc']}',
                ].where((e) => e.isNotEmpty).join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: kMuted, fontSize: 12)),
            trailing: _playBtn('album:${a['id']}', '${a['name']}'),
            onTap: () async {
              await Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => AlbumDetailPage(station: st, album: a, cats: _list('cats'), play: play)));
              _load();
            },
          ),
        ),
      const SectionTitle('Автоматичні'),
      Wrap(spacing: 8, runSpacing: 8, children: [
        for (final a in au)
          ActionChip(
            avatar: Icon(_source == a['id'] ? Icons.tv : Icons.photo_library_outlined, size: 18),
            label: Text('${a['name']} · ${a['count']}'),
            onPressed: () => _openPhotos('${a['name']}', ((a['photos'] as List?) ?? []).map((e) => '$e').toList(), '${a['id']}'),
          ),
      ]),
    ]);
  }

  void _openPhotos(String title, List<String> photos, String src) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => PhotoSetPage(station: st, title: title, photos: photos, onPlay: () => play(src, title)),
    ));
  }
}

String fmtAlbumDate(String v) {
  final p = v.split('-');
  const mon = ['січ', 'лют', 'бер', 'квіт', 'трав', 'черв', 'лип', 'серп', 'вер', 'жовт', 'лист', 'груд'];
  if (p.length < 2) return v;
  final m = int.tryParse(p[p.length - 2]) ?? 1, d = int.tryParse(p.last) ?? 1;
  return '$d ${mon[(m - 1).clamp(0, 11)]}${p.length == 3 ? ' ${p[0]}' : ''}';
}

/// Сітка фото підбірки + «Показати на рамці».
class PhotoSetPage extends StatelessWidget {
  const PhotoSetPage({super.key, required this.station, required this.title, required this.photos, this.onPlay, this.actions});
  final Station station;
  final String title;
  final List<String> photos;
  final VoidCallback? onPlay;
  final List<Widget>? actions;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
      floatingActionButton: onPlay == null
          ? null
          : FloatingActionButton.extended(onPressed: onPlay, icon: const Icon(Icons.tv), label: const Text('Показати на рамці')),
      body: GridView.count(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 96),
        crossAxisCount: 3,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 16 / 11,
        children: [
          for (final n in photos)
            InkWell(
              onTap: () => station.command('photo_show', {'name': n}),
              child: ThumbImage(station: station, name: n),
            ),
        ],
      ),
    );
  }
}

/// Альбом: фото, додати/прибрати, змінити тему, видалити.
class AlbumDetailPage extends StatefulWidget {
  const AlbumDetailPage({super.key, required this.station, required this.album, required this.cats, required this.play});
  final Station station;
  final Map<String, dynamic> album;
  final List<Map<String, dynamic>> cats;
  final Future<void> Function(String src, String title) play;

  @override
  State<AlbumDetailPage> createState() => _AlbumDetailPageState();
}

class _AlbumDetailPageState extends State<AlbumDetailPage> {
  Station get st => widget.station;
  late Map<String, dynamic> al = Map.of(widget.album);
  final Set<String> _sel = {};

  List<String> get photos => ((al['photos'] as List?) ?? []).map((e) => '$e').toList();

  Future<void> _op(Map<String, dynamic> a) async {
    try {
      final r = await st.request('photo_album', {'id': al['id'], ...a}, const Duration(seconds: 15));
      if (r['album'] != null) setState(() => al = (r['album'] as Map).cast<String, dynamic>());
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e'.replaceFirst('Exception: ', ''))));
    }
  }

  Future<void> _add() async {
    final picked = await Navigator.of(context).push<List<String>>(MaterialPageRoute(
      builder: (_) => PickStationPhotos(station: st, exclude: photos.toSet()),
    ));
    if (picked != null && picked.isNotEmpty) await _op({'action': 'add', 'photos': picked});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('${al['name']}'), actions: [
        IconButton(
          tooltip: 'Змінити',
          icon: const Icon(Icons.edit_outlined),
          onPressed: () async {
            final r = await showAlbumEditor(context, al, widget.cats);
            if (r != null) await _op({'action': 'update', ...r});
          },
        ),
        IconButton(
          tooltip: 'Видалити альбом',
          icon: const Icon(Icons.delete_outline),
          onPressed: () async {
            final yes = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text('Видалити альбом «${al['name']}»?'),
                content: const Text('Самі фото лишаться на станції.'),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Скасувати')),
                  FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Видалити')),
                ],
              ),
            );
            if (yes == true) {
              await _op({'action': 'delete'});
              if (context.mounted) Navigator.pop(context);
            }
          },
        ),
      ]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _add,
        icon: const Icon(Icons.add_photo_alternate_outlined),
        label: const Text('Додати фото'),
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 96), children: [
        if ((al['desc'] ?? '') != '' || (al['date'] ?? '') != '')
          Card(
            child: ListTile(
              leading: Icon((al['date'] ?? '') != '' ? Icons.favorite : Icons.notes, color: kAccent),
              title: Text((al['desc'] ?? '') != '' ? '${al['desc']}' : 'Особлива дата'),
              subtitle: (al['date'] ?? '') != ''
                  ? Text('${fmtAlbumDate('${al['date']}')} — у цей день і напередодні рамка покаже цю підбірку '
                      '(і фото, зняті цього дня)', style: const TextStyle(color: kMuted, fontSize: 12))
                  : null,
            ),
          ),
        Row(children: [
          FilledButton.icon(
            onPressed: () => widget.play('album:${al['id']}', '${al['name']}'),
            icon: const Icon(Icons.tv),
            label: const Text('Показати на рамці'),
          ),
          const Spacer(),
          if (_sel.isNotEmpty) ...[
            TextButton.icon(
              onPressed: () async {
                await _op({'action': 'update', 'cover': _sel.first});
                setState(_sel.clear);
              },
              icon: const Icon(Icons.image_outlined),
              label: const Text('Обкладинка'),
            ),
            TextButton.icon(
              onPressed: () async {
                await _op({'action': 'remove', 'photos': _sel.toList()});
                setState(_sel.clear);
              },
              icon: const Icon(Icons.remove_circle_outline, color: kBad),
              label: Text('Прибрати ${_sel.length}'),
            ),
          ],
        ]),
        const SizedBox(height: 8),
        if (photos.isEmpty)
          const Card(child: ListTile(title: Text('Порожньо'), subtitle: Text('Натисніть «Додати фото».', style: TextStyle(color: kMuted)))),
        GridView.count(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          crossAxisCount: 3,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 16 / 11,
          children: [
            for (final n in photos)
              InkWell(
                onTap: () => _sel.isEmpty ? st.command('photo_show', {'name': n}) : setState(() => _sel.contains(n) ? _sel.remove(n) : _sel.add(n)),
                onLongPress: () => setState(() => _sel.contains(n) ? _sel.remove(n) : _sel.add(n)),
                child: Stack(fit: StackFit.expand, children: [
                  ThumbImage(station: st, name: n),
                  if (al['cover'] == n) const Positioned(left: 4, top: 4, child: Icon(Icons.star, size: 16, color: kWarn)),
                  if (_sel.isNotEmpty)
                    Positioned(
                      right: 4,
                      bottom: 4,
                      child: Icon(_sel.contains(n) ? Icons.check_circle : Icons.radio_button_unchecked,
                          size: 22, color: _sel.contains(n) ? kAccent : Colors.white),
                    ),
                ]),
              ),
          ],
        ),
      ]),
    );
  }
}

/// Вибір фото, що вже є на станції.
class PickStationPhotos extends StatefulWidget {
  const PickStationPhotos({super.key, required this.station, this.exclude = const {}});
  final Station station;
  final Set<String> exclude;

  @override
  State<PickStationPhotos> createState() => _PickStationPhotosState();
}

class _PickStationPhotosState extends State<PickStationPhotos> {
  List<Map<String, dynamic>> _all = [];
  final Set<String> _sel = {};
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    widget.station.request('photo_list', null, const Duration(seconds: 15)).then((r) {
      _all = ((r['list'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList().reversed.toList();
      if (mounted) setState(() => _loading = false);
    }).catchError((_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final list = _all.where((p) => !widget.exclude.contains('${p['name']}')).toList();
    return Scaffold(
      appBar: AppBar(title: Text(_sel.isEmpty ? 'Вибрати фото' : 'Вибрано: ${_sel.length}'), actions: [
        TextButton(onPressed: _sel.isEmpty ? null : () => Navigator.pop(context, _sel.toList()), child: const Text('Додати')),
      ]),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : GridView.count(
              padding: const EdgeInsets.all(12),
              crossAxisCount: 3,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 16 / 13,
              children: [
                for (final p in list)
                  InkWell(
                    onTap: () => setState(() => _sel.contains('${p['name']}') ? _sel.remove('${p['name']}') : _sel.add('${p['name']}')),
                    child: Column(children: [
                      Expanded(
                        child: Stack(fit: StackFit.expand, children: [
                          ThumbImage(station: widget.station, name: '${p['name']}'),
                          Positioned(
                            right: 4,
                            bottom: 4,
                            child: Icon(_sel.contains('${p['name']}') ? Icons.check_circle : Icons.radio_button_unchecked,
                                size: 22, color: _sel.contains('${p['name']}') ? kAccent : Colors.white),
                          ),
                        ]),
                      ),
                      Text(photoDateLabel(p), style: const TextStyle(color: kMuted, fontSize: 11)),
                    ]),
                  ),
              ],
            ),
    );
  }
}

/// «16.12.2023 · Львів» з полів photo_list (станція 6.76+).
String photoDateLabel(Map p) {
  final t = '${p['taken'] ?? ''}';
  final parts = <String>[];
  if (t.length >= 10) parts.add('${t.substring(8, 10)}.${t.substring(5, 7)}.${t.substring(0, 4)}');
  if ((p['place'] ?? '') != '') parts.add('${p['place']}');
  if (parts.isEmpty && p['lat'] != null) parts.add('📍');
  return parts.isEmpty ? 'без дати' : parts.join(' · ');
}

/// Діалог альбому/теми: назва, опис, категорія, особлива дата, «інколи вставляти в показ».
Future<Map<String, dynamic>?> showAlbumEditor(BuildContext context, Map<String, dynamic>? al, List<Map<String, dynamic>> cats) {
  final name = TextEditingController(text: '${al?['name'] ?? ''}');
  final desc = TextEditingController(text: '${al?['desc'] ?? ''}');
  var cat = '${al?['cat'] ?? 'other'}';
  var date = '${al?['date'] ?? ''}';
  var theme = al?['theme'] == true;
  final catList = cats.isEmpty
      ? const [
          {'id': 'vacation', 'title': 'Відпустки'},
          {'id': 'holiday', 'title': 'Свята'},
          {'id': 'family', 'title': "Сім'я"},
          {'id': 'dates', 'title': 'Особливі дати'},
          {'id': 'hobby', 'title': 'Хобі й теми'},
          {'id': 'other', 'title': 'Інше'},
        ]
      : cats;
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(al == null ? 'Новий альбом' : 'Альбом'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: name, maxLength: 40, decoration: const InputDecoration(labelText: 'Назва', hintText: 'Перший хліб')),
            TextField(
              controller: desc,
              maxLength: 140,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Коротко про тему (видно на рамці)', hintText: 'Як ми вчилися пекти'),
            ),
            const SizedBox(height: 4),
            const Text('Категорія', style: TextStyle(color: kMuted, fontSize: 12)),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final c in catList)
                ChoiceChip(
                  avatar: Icon(kCatIcons['${c['id']}'], size: 16),
                  label: Text('${c['title']}'),
                  selected: cat == c['id'],
                  onSelected: (_) => set(() => cat = '${c['id']}'),
                ),
            ]),
            const SizedBox(height: 10),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.favorite_outline),
              title: Text(date.isEmpty ? 'Особлива дата — немає' : 'Особлива дата: ${fmtAlbumDate(date)}'),
              subtitle: const Text('У цей день і напередодні рамка крутить цю підбірку', style: TextStyle(color: kMuted, fontSize: 12)),
              trailing: date.isEmpty ? null : IconButton(onPressed: () => set(() => date = ''), icon: const Icon(Icons.close)),
              onTap: () async {
                final p = date.split('-');
                final init = p.length == 3
                    ? DateTime(int.parse(p[0]), int.parse(p[1]), int.parse(p[2]))
                    : p.length == 2
                        ? DateTime(DateTime.now().year, int.parse(p[0]), int.parse(p[1]))
                        : DateTime.now();
                final d = await showDatePicker(context: ctx, initialDate: init, firstDate: DateTime(1950), lastDate: DateTime(2100),
                    helpText: 'Дата (рік — щоб рахувати «N років»)');
                if (d != null) {
                  set(() => date = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}');
                  if (cat == 'other') set(() => cat = 'dates');
                }
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: theme,
              onChanged: (v) => set(() => theme = v),
              title: const Text('Інколи вставляти в показ'),
              subtitle: const Text('Кілька фото теми між звичайними', style: TextStyle(color: kMuted, fontSize: 12)),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
          FilledButton(
            onPressed: () {
              if (name.text.trim().isEmpty) return;
              Navigator.pop(ctx, {'name': name.text.trim(), 'desc': desc.text.trim(), 'cat': cat, 'date': date, 'theme': theme});
            },
            child: const Text('Зберегти'),
          ),
        ],
      ),
    ),
  );
}


/// Налаштування ранкового альбому: вмикач, час сповіщення, як часто нова підбірка (станція photo_mem_days).
class MorningCard extends StatefulWidget {
  const MorningCard({super.key, required this.station});
  final Station station;
  @override
  State<MorningCard> createState() => _MorningCardState();
}

class _MorningCardState extends State<MorningCard> {
  Station get st => widget.station;
  static const _days = {'1': 'щодня', '2': 'раз на 2 дні', '3': 'раз на 3 дні', '7': 'раз на тиждень', '14': 'раз на 2 тижні', '30': 'раз на місяць'};

  @override
  Widget build(BuildContext context) {
    final md = st.settings['photo_mem_days'];
    return Card(
      child: ValueListenableBuilder<bool>(
        valueListenable: PhotoToday.enabled,
        builder: (_, on, _) => Column(children: [
          ListTile(
            leading: const Icon(Icons.photo_library, color: kAccent),
            title: const Text('Альбом дня'),
            subtitle: const Text('Пролистати спогади й особливі дні на телефоні', style: TextStyle(color: kMuted, fontSize: 12)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DayAlbumPage(station: st))),
          ),
          const Divider(height: 1, indent: 56),
          SwitchListTile(
            value: on,
            onChanged: (v) => PhotoToday.setEnabled(v),
            secondary: const Icon(Icons.notifications_outlined, color: kAccent),
            title: const Text('Ранкове сповіщення'),
            subtitle: const Text('Альбом готується заздалегідь — відкривається миттєво, є й віджет «Спогад дня»',
                style: TextStyle(color: kMuted, fontSize: 12)),
          ),
          if (on)
            ValueListenableBuilder<String>(
              valueListenable: PhotoToday.time,
              builder: (_, t, _) => ListTile(
                leading: const Icon(Icons.schedule, color: kMuted),
                title: const Text('Час'),
                trailing: Text(t, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                onTap: () async {
                  final p = t.split(':');
                  final r = await showTimePicker(
                    context: context,
                    initialTime: TimeOfDay(hour: int.tryParse(p.first) ?? 8, minute: int.tryParse(p.last) ?? 0),
                  );
                  if (r != null) {
                    await PhotoToday.setTime('${r.hour.toString().padLeft(2, '0')}:${r.minute.toString().padLeft(2, '0')}');
                  }
                },
              ),
            ),
          if (md != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Нова підбірка', style: TextStyle(color: kMuted, fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final e in _days.entries)
                    ChoiceChip(
                      label: Text(e.value),
                      selected: md == e.key,
                      onSelected: (_) => st.saveSettings({'photo_mem_days': e.key}).then((_) => setState(() {})),
                    ),
                ]),
                const SizedBox(height: 4),
                const Text('Особливі дні (свята, річниці) — завжди в сам день', style: TextStyle(color: kMuted, fontSize: 11)),
              ]),
            ),
        ]),
      ),
    );
  }
}
