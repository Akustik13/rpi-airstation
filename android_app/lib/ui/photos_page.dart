import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'albums_page.dart';
import 'all_settings_page.dart';
import 'common.dart';
import 'day_album_page.dart';
import 'now_playing_page.dart';
import '../services/send_queue.dart';
import 'crop_photo_page.dart';
import 'frame_preview.dart';
import 'send_photos_page.dart';

/// Фоторамка: фото на станції (docs/PROTOCOL.md §8).
/// Вибір фото з галереї → стиснення на телефоні до ~1280 px → передача шматками
/// (BLE або хмара, той самий протокол) → сітка мініатюр, показати / видалити.
class PhotosPage extends StatefulWidget {
  const PhotosPage({super.key, required this.station, this.embedded = false});
  final Station station;

  /// true — як вкладка головного екрана (без власного AppBar).
  final bool embedded;

  @override
  State<PhotosPage> createState() => _PhotosPageState();
}

class _PhotosPageState extends State<PhotosPage> {
  Station get st => widget.station;

  List<Map<String, dynamic>> _photos = [];
  String _current = '';
  String _source = 'all';
  bool _frame = false;
  int? _freeMb;
  bool _loading = true;
  bool _unsupported = false;
  String? _err;

  final Map<String, Uint8List> _thumbs = {};

  /// Вибрані фото (довге натискання) — для спільних дій.
  final Set<String> _sel = {};
  bool _thumbBusy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final r = await st.request('photo_list', null, const Duration(seconds: 15));
      _photos = ((r['list'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList().reversed.toList();
      _current = '${r['current'] ?? ''}';
      _frame = r['frame'] == true;
      _source = '${r['source'] ?? 'all'}';
      _freeMb = (r['free_mb'] as num?)?.toInt();
      _unsupported = false;
    } catch (e) {
      final s = '$e';
      _unsupported = s.contains('unknown_op');
      _err = _unsupported ? null : s.replaceFirst('Exception: ', '');
    }
    if (!mounted) return;
    setState(() => _loading = false);
    _loadThumbs();
  }

  /// Мініатюри по одній (BLE — вузька труба; разом з передачею не вантажимо).
  Future<void> _loadThumbs() async {
    if (_thumbBusy) return;
    _thumbBusy = true;
    try {
      for (final p in List.of(_photos)) {
        if (!mounted) break;
        final n = '${p['name']}';
        if (_thumbs.containsKey(n)) continue;
        try {
          final r = await st.request('photo_thumb', {'name': n, 'size': 200}, const Duration(seconds: 20));
          _thumbs[n] = base64Decode('${r['b64']}');
          if (mounted) setState(() {});
        } catch (_) {/* пропускаємо — покажемо заглушку */}
      }
    } finally {
      _thumbBusy = false;
    }
  }

  Future<void> _pick() async {
    final List<XFile> files;
    try {
      // фото надсилаються вже зменшеними (див. SendPhotosPage) — тут беремо оригінали
      files = await ImagePicker().pickMultiImage(limit: 20);
    } catch (e) {
      _snack('Не вдалося відкрити галерею: $e');
      return;
    }
    if (files.isEmpty || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => SendPhotosPage(station: st, files: files)));
    if (mounted) _load();
  }

  Future<void> _setFrame(bool on) async {
    setState(() => _frame = on);
    final ok = await st.command('photo_show', {'frame': on});
    if (!ok && mounted) setState(() => _frame = !on);
  }

  Future<void> _show(String name) async {
    if (await st.command('photo_show', {'name': name})) {
      setState(() => _current = name);
      _snack('Показую на станції');
    }
  }

  Future<void> _delete(String name) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Видалити фото зі станції?'),
        content: Text(name),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Видалити')),
        ],
      ),
    );
    if (yes != true) return;
    if (await st.command('photo_delete', {'name': name})) {
      _thumbs.remove(name);
      _load();
    }
  }

  void _snack(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Map<String, dynamic> _meta(Map<String, dynamic> p) =>
      {'rot': 0, 'fit': '', 'align': 'center', 'hidden': false, ...((p['meta'] as Map?)?.cast<String, dynamic>() ?? {})};

  /// Зміна налаштувань одного фото (op photo_meta, станція 6.64+). show — одразу показати його.
  Future<bool> _setMeta(Map<String, dynamic> p, Map<String, dynamic> change) async {
    try {
      final r = await st.request('photo_meta', {'name': p['name'], ...change, 'show': true}, const Duration(seconds: 15));
      p['meta'] = r['meta'];
      _current = '${p['name']}';
      if (change.containsKey('rot')) {
        _thumbs.remove('${p['name']}'); // мініатюра на станції вже повернута — перезавантажимо
        _loadThumbs();
      }
      if (mounted) setState(() {});
      return true;
    } catch (e) {
      final s = '$e';
      _snack(s.contains('unknown_op') ? 'Оновіть станцію до 6.64 — там є налаштування окремого фото' : s.replaceFirst('Exception: ', ''));
      return false;
    }
  }

  void _photoMenu(Map<String, dynamic> p) {
    final name = '${p['name']}';
    final cloud = p['cloud'] == true;
    final thumbRot = (_meta(p)['rot'] as num).toInt(); // мініатюра вже з цим поворотом
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final m = _meta(p);
        final rot = (m['rot'] as num).toInt();
        Future<void> change(Map<String, dynamic> c) async {
          if (await _setMeta(p, c)) setSheet(() {});
        }

        return SafeArea(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (_thumbs[name] != null && CropBox.fromJson(m['crop']) != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: CropBox(bytes: _thumbs[name]!, rot: (rot - thumbRot) % 360, crop: CropBox.fromJson(m['crop'])!),
                )
              else if (_thumbs[name] != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: FramePreview(
                    bytes: _thumbs[name]!,
                    rot: rot,
                    baseRot: thumbRot,
                    fit: '${m['fit']}',
                    align: '${m['align']}',
                    settings: st.settings,
                    dim: m['hidden'] == true,
                  ),
                ),
              Text(_title(name), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text('${_kb(p['size'])}${cloud ? ' · з хмари' : ''} · ${photoDateLabel(p)}',
                  textAlign: TextAlign.center, style: const TextStyle(color: kMuted, fontSize: 12)),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
                child: Text('ЯК ПОКАЗУВАТИ ЦЕ ФОТО', style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(children: [
                  OutlinedButton.icon(
                    onPressed: () => change({'rot': (rot + 270) % 360}),
                    icon: const Icon(Icons.rotate_left),
                    label: const Text('Вліво'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => change({'rot': (rot + 90) % 360}),
                    icon: const Icon(Icons.rotate_right),
                    label: const Text('Вправо'),
                  ),
                  const SizedBox(width: 12),
                  Text(rot == 0 ? 'без повороту' : '$rot°', style: const TextStyle(color: kMuted)),
                ]),
              ),
              ListTile(
                leading: const Icon(Icons.crop, color: kAccent),
                title: const Text('Кадрувати пальцями'),
                subtitle: Text(
                  CropBox.fromJson(m['crop']) != null
                      ? 'свій кадр ×${CropBox.fromJson(m['crop'])!.z.toStringAsFixed(1)} — торкніться, щоб змінити'
                      : 'вибрати, яку частину фото показувати',
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final meta = await Navigator.of(context).push<Map>(MaterialPageRoute(
                    builder: (_) => CropPhotoPage(
                      station: st,
                      name: name,
                      thumb: _thumbs[name],
                      crop: CropBox.fromJson(m['crop']),
                    ),
                  ));
                  if (meta != null) {
                    p['meta'] = meta;
                    _current = name;
                    setSheet(() {});
                    if (mounted) setState(() {});
                  }
                },
              ),
              if (CropBox.fromJson(m['crop']) == null) ...[
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: '', label: Text('Як усі')),
                    ButtonSegment(value: 'auto', label: Text('Авто')),
                    ButtonSegment(value: 'cover', label: Text('На весь')),
                    ButtonSegment(value: 'fit', label: Text('Повністю')),
                  ],
                  selected: {'${m['fit']}'},
                  showSelectedIcon: false,
                  onSelectionChanged: (v) => change({'fit': v.first}),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: Text('Яку частину лишити, коли фото обрізається', style: TextStyle(color: kMuted, fontSize: 12)),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final (v, l) in const [
                    ('center', 'Центр'),
                    ('top', 'Верх'),
                    ('bottom', 'Низ'),
                    ('left', 'Ліво'),
                    ('right', 'Право'),
                  ])
                    ChoiceChip(label: Text(l), selected: m['align'] == v, onSelected: (_) => change({'align': v})),
                ]),
              ),
              ],
              SwitchListTile(
                value: m['hidden'] != true,
                onChanged: (v) => change({'hidden': !v}),
                title: const Text('Показувати в рамці'),
                subtitle: const Text('Вимкнене фото лишається на станції, але не показується в автопрокрутці',
                    style: TextStyle(color: kMuted, fontSize: 12)),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.event, color: kAccent),
                title: const Text('Дата зйомки'),
                subtitle: Text(
                    '${p['taken'] ?? ''}'.length >= 10 ? photoDateLabel(p) : 'невідома — вкажіть, щоб фото потрапило в спогади',
                    style: const TextStyle(color: kMuted, fontSize: 12)),
                onTap: () async {
                  final t = '${p['taken'] ?? ''}';
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: DateTime.tryParse(t) ?? DateTime.now(),
                    firstDate: DateTime(1950),
                    lastDate: DateTime.now(),
                    helpText: 'Коли зроблено фото',
                  );
                  if (d == null) return;
                  try {
                    final r = await st.request('photo_info',
                        {'name': name, 'taken': '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}T12:00:00'},
                        const Duration(seconds: 15));
                    p.addAll(((r['info'] as Map?) ?? {}).cast<String, dynamic>());
                    setSheet(() {});
                  } catch (e) {
                    _snack('$e'.contains('unknown_op') ? 'Оновіть станцію до 6.76' : '$e'.replaceFirst('Exception: ', ''));
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.photo_album_outlined, color: kAccent),
                title: const Text('Додати в альбом'),
                onTap: () {
                  Navigator.pop(ctx);
                  _toAlbum([name]);
                },
              ),
              ListTile(
                leading: const Icon(Icons.tv, color: kAccent),
                title: const Text('Показати на станції зараз'),
                onTap: () {
                  Navigator.pop(ctx);
                  _show(name);
                },
              ),
              ListTile(
                enabled: !cloud,
                leading: Icon(Icons.delete_outline, color: cloud ? kMuted : kBad),
                title: const Text('Видалити зі станції'),
                subtitle: cloud ? const Text('Фото з хмари видаляються на сервері', style: TextStyle(color: kMuted)) : null,
                onTap: () {
                  Navigator.pop(ctx);
                  _delete(name);
                },
              ),
            ]),
          ),
        );
      }),
    );
  }

  String _settingsSummary() {
    final x = st.settings;
    final sec = int.tryParse(x['photo_sec'] ?? '') ?? 20;
    final info = switch (x['photo_info']) { '0' => 'без написів', '2' => 'годинник і дані', _ => 'годинник' };
    return 'кожні ${sec < 60 ? '$sec с' : '${sec ~/ 60} хв'} · $info · ${x['photo_order'] == 'shuffle' ? 'випадково' : 'по черзі'}';
  }

  Widget _selectionBar() {
    final ps = _photos.where((p) => _sel.contains('${p['name']}')).toList();
    final own = ps.where((p) => p['cloud'] != true).toList();
    Future<void> each(Map<String, dynamic> change) async {
      var ok = 0;
      for (final p in ps) {
        try {
          final r = await st.request('photo_meta', {'name': p['name'], ...change}, const Duration(seconds: 15));
          p['meta'] = r['meta'];
          ok++;
        } catch (_) {}
      }
      if (change.containsKey('rot')) {
        for (final p in ps) {
          _thumbs.remove('${p['name']}');
        }
        _loadThumbs();
      }
      if (mounted) setState(() {});
      _snack('Змінено фото: $ok');
    }

    Future<void> delete() async {
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Видалити ${own.length} фото зі станції?'),
          content: own.length < ps.length ? const Text('Фото з хмари видаляються на сервері — їх пропущу.') : null,
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Скасувати')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Видалити')),
          ],
        ),
      );
      if (yes != true) return;
      for (final p in own) {
        if (await st.command('photo_delete', {'name': p['name']})) _thumbs.remove('${p['name']}');
      }
      _sel.clear();
      _load();
    }

    return Card(
      color: const Color(0xFF16324A),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('Вибрано: ${_sel.length}', style: const TextStyle(fontWeight: FontWeight.w600))),
            TextButton(
                onPressed: () => setState(() => _sel
                  ..clear()
                  ..addAll(_photos.map((p) => '${p['name']}'))),
                child: const Text('Усі')),
            IconButton(tooltip: 'Скасувати вибір', onPressed: () => setState(_sel.clear), icon: const Icon(Icons.close)),
          ]),
          Wrap(spacing: 6, runSpacing: 6, children: [
            ActionChip(
                avatar: const Icon(Icons.photo_album_outlined, size: 18),
                label: const Text('В альбом'),
                onPressed: () => _toAlbum(ps.map((p) => '${p['name']}').toList())),
            ActionChip(avatar: const Icon(Icons.visibility, size: 18), label: const Text('Показувати'), onPressed: () => each({'hidden': false})),
            ActionChip(avatar: const Icon(Icons.visibility_off, size: 18), label: const Text('Сховати'), onPressed: () => each({'hidden': true})),
            ActionChip(avatar: const Icon(Icons.fit_screen, size: 18), label: const Text('Повністю'), onPressed: () => each({'fit': 'fit'})),
            ActionChip(avatar: const Icon(Icons.crop, size: 18), label: const Text('На весь екран'), onPressed: () => each({'fit': 'cover'})),
            ActionChip(avatar: const Icon(Icons.auto_awesome, size: 18), label: const Text('Як усі'), onPressed: () => each({'fit': ''})),
            ActionChip(avatar: const Icon(Icons.rotate_right, size: 18), label: const Text('Повернути'), onPressed: () async {
              for (final p in ps) {
                final r = (((p['meta'] as Map?)?['rot'] as num?) ?? 0).toInt();
                try {
                  final res = await st.request('photo_meta', {'name': p['name'], 'rot': (r + 90) % 360}, const Duration(seconds: 15));
                  p['meta'] = res['meta'];
                  _thumbs.remove('${p['name']}');
                } catch (_) {}
              }
              _loadThumbs();
              if (mounted) setState(() {});
            }),
            if (own.isNotEmpty)
              ActionChip(
                avatar: const Icon(Icons.delete_outline, size: 18, color: kBad),
                label: Text('Видалити (${own.length})'),
                onPressed: delete,
              ),
          ]),
        ]),
      ),
    );
  }

  String _sourceLabel(String s) {
    if (s == 'memories') return 'спогади дня';
    if (s.startsWith('cat:')) return 'категорія';
    if (s.startsWith('album:')) return 'альбом';
    if (s.startsWith('mem:')) return 'спогад';
    return s;
  }

  Future<void> _toAlbum(List<String> names) async {
    Map<String, dynamic> r;
    try {
      r = await st.request('photo_albums', {'photos': false}, const Duration(seconds: 20));
    } catch (e) {
      _snack('$e'.contains('unknown_op') ? 'Оновіть станцію до 6.76 — там є альбоми' : '$e'.replaceFirst('Exception: ', ''));
      return;
    }
    if (!mounted) return;
    final albums = ((r['albums'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    final cats = ((r['cats'] as List?) ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text('Додати ${names.length} фото в альбом', style: const TextStyle(fontWeight: FontWeight.w600))),
          ListTile(
            leading: const Icon(Icons.create_new_folder_outlined, color: kAccent),
            title: const Text('Новий альбом…'),
            onTap: () => Navigator.pop(ctx, ''),
          ),
          for (final a in albums)
            ListTile(
              leading: Icon(kCatIcons['${a['cat']}'] ?? Icons.photo_album_outlined),
              title: Text('${a['name']}'),
              subtitle: Text('${a['count']} фото', style: const TextStyle(color: kMuted)),
              onTap: () => Navigator.pop(ctx, '${a['id']}'),
            ),
        ]),
      ),
    );
    if (pick == null || !mounted) return;
    try {
      if (pick.isEmpty) {
        final f = await showAlbumEditor(context, null, cats);
        if (f == null) return;
        await st.request('photo_album', {'action': 'create', ...f, 'photos': names}, const Duration(seconds: 15));
      } else {
        await st.request('photo_album', {'action': 'add', 'id': pick, 'photos': names}, const Duration(seconds: 15));
      }
      setState(_sel.clear);
      _snack('Додано в альбом: ${names.length}');
    } catch (e) {
      _snack('$e'.replaceFirst('Exception: ', ''));
    }
  }

  String _title(String n) {
    final base = n.split('/').last;
    final dot = base.lastIndexOf('.');
    return (dot > 0 ? base.substring(0, dot) : base).replaceAll('_', ' ');
  }

  String _kb(dynamic size) {
    final s = (size as num?)?.toInt() ?? 0;
    return s >= 1048576 ? '${(s / 1048576).toStringAsFixed(1)} МБ' : '${(s / 1024).round()} КБ';
  }

  // ── Налаштування показу ────────────────────────────────────────────────────
  Widget _settingsCard() {
    final s = st.settings;
    final sec = int.tryParse(s['photo_sec'] ?? '') ?? 20;
    final fit = s['photo_fit'] ?? 'auto';
    final pos = s['photo_info_pos'] ?? 'bl';
    final info = s['photo_info'] ?? '1';
    final shuffle = s['photo_order'] == 'shuffle';
    final sensors = (s['photo_sensors'] ?? 'temperature,humidity,co2').split(',').where((e) => e.isNotEmpty).toList();
    const secs = [10, 20, 30, 60, 300, 900, 3600];
    String secLbl(int v) => v < 60 ? '$v с' : (v < 3600 ? '${v ~/ 60} хв' : '1 год');
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SwitchListTile(
            value: _frame,
            onChanged: _setFrame,
            secondary: Icon(Icons.photo_size_select_actual_outlined, color: _frame ? kAccent : kMuted),
            title: const Text('Режим фоторамки'),
            subtitle: Text(_frame ? 'Станція показує лише фото. Свайп на станції — наступне фото' : 'Фото — звичайний екран у каруселі',
                style: const TextStyle(color: kMuted, fontSize: 12)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 6),
            child: Text('Змінювати фото кожні', style: TextStyle(color: kMuted, fontSize: 12)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final v in secs)
                ChoiceChip(
                  label: Text(secLbl(v)),
                  selected: v == sec,
                  onSelected: (_) => st.saveSettings({'photo_sec': '$v'}).then((_) => setState(() {})),
                ),
            ]),
          ),
          const SizedBox(height: 12),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text('Як вписувати фото в екран', style: TextStyle(color: kMuted, fontSize: 12)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'auto', label: FittedBox(child: Text('Окремо'))),
                ButtonSegment(value: 'cover', label: FittedBox(child: Text('Усі на весь'))),
                ButtonSegment(value: 'fit', label: FittedBox(child: Text('Усі повністю'))),
              ],
              selected: {fit},
              showSelectedIcon: false,
              onSelectionChanged: (v) => st.saveSettings({'photo_fit': v.first}).then((_) => setState(() {})),
            ),
          ),
          if (fit == 'auto') ...[
            for (final (key, title, def) in const [
              ('photo_fit_land', 'Горизонтальні', 'cover'),
              ('photo_fit_port', 'Вертикальні', 'fit'),
            ])
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
                child: Row(children: [
                  SizedBox(width: 112, child: Text(title)),
                  Expanded(
                    child: SegmentedButton<String>(
                      segments: const [
                        ButtonSegment(value: 'cover', label: FittedBox(child: Text('На весь екран'))),
                        ButtonSegment(value: 'fit', label: FittedBox(child: Text('Повністю'))),
                      ],
                      selected: {s[key] ?? def},
                      showSelectedIcon: false,
                      onSelectionChanged: (v) => st.saveSettings({key: v.first}).then((_) => setState(() {})),
                    ),
                  ),
                ]),
              ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Text('«На весь екран» обрізає краї; для вертикальних краще «Повністю» — збоку розмитий фон.',
                  style: TextStyle(color: kMuted, fontSize: 11)),
            ),
          ],
          const SizedBox(height: 10),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: '0', label: FittedBox(child: Text('Без написів'))),
                ButtonSegment(value: '1', label: FittedBox(child: Text('Годинник'))),
                ButtonSegment(value: '2', label: FittedBox(child: Text('+ датчики'))),
              ],
              selected: {info},
              showSelectedIcon: false,
              onSelectionChanged: (v) => st.saveSettings({'photo_info': v.first}).then((_) => setState(() {})),
            ),
          ),
          if (info != '0') ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 6),
              child: Text('Де годинник і дата (датчики — у протилежному куті)', style: TextStyle(color: kMuted, fontSize: 12)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final (v, l, ic) in const [
                  ('tl', 'Вгорі ліворуч', Icons.north_west),
                  ('tr', 'Вгорі праворуч', Icons.north_east),
                  ('bl', 'Знизу ліворуч', Icons.south_west),
                  ('br', 'Знизу праворуч', Icons.south_east),
                ])
                  ChoiceChip(
                    avatar: Icon(ic, size: 16),
                    label: Text(l),
                    selected: v == pos,
                    onSelected: (_) => st.saveSettings({'photo_info_pos': v}).then((_) => setState(() {})),
                  ),
              ]),
            ),
          ],
          if (info == '2') ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text('Які дані показувати (порядок — як вибирали)', style: TextStyle(color: kMuted, fontSize: 12)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final (k, l) in const [
                  ('temperature', 'Температура'),
                  ('humidity', 'Вологість'),
                  ('pressure', 'Тиск'),
                  ('co2', 'CO₂'),
                  ('voc_index', 'VOC'),
                  ('nox_index', 'NOx'),
                  ('pm2_5', 'PM2.5'),
                  ('pm10', 'PM10'),
                  ('outdoor', 'Надворі (датчик)'),
                ])
                  FilterChip(
                    label: Text(l),
                    selected: sensors.contains(k),
                    onSelected: (on) {
                      final n = [...sensors]..remove(k);
                      if (on) n.add(k);
                      st.saveSettings({'photo_sensors': n.join(',')}).then((_) => setState(() {}));
                    },
                  ),
              ]),
            ),
            SwitchListTile(
              value: s['photo_wx'] != '0',
              onChanged: (v) => st.saveSettings({'photo_wx': v ? '1' : '0'}).then((_) => setState(() {})),
              title: const Text('Погода з інтернету'),
              subtitle: const Text('Іконка й температура надворі за прогнозом', style: TextStyle(color: kMuted, fontSize: 12)),
              dense: true,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'big', label: FittedBox(child: Text('Температура велика'))),
                  ButtonSegment(value: 'row', label: FittedBox(child: Text('Усе в рядок'))),
                ],
                selected: {s['photo_layout'] ?? 'big'},
                showSelectedIcon: false,
                onSelectionChanged: (v) => st.saveSettings({'photo_layout': v.first}).then((_) => setState(() {})),
              ),
            ),
          ],
          SwitchListTile(
            value: s['photo_alerts'] != '0',
            onChanged: (v) => st.saveSettings({'photo_alerts': v ? '1' : '0'}).then((_) => setState(() {})),
            title: const Text('Попередження на фото'),
            subtitle: const Text('Лише коли щось не в нормі: CO₂, пил, VOC, вологість, температура',
                style: TextStyle(color: kMuted, fontSize: 12)),
            dense: true,
          ),
          SwitchListTile(
            value: shuffle,
            onChanged: (v) => st.saveSettings({'photo_order': v ? 'shuffle' : 'seq'}).then((_) => setState(() {})),
            title: const Text('Випадковий порядок'),
            dense: true,
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final actions = [
          IconButton(
            tooltip: 'Усі налаштування фоторамки',
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => AllSettingsPage(station: st, groups: const ['Фоторамка'], title: 'Фоторамка'))),
          ),
          IconButton(tooltip: 'Оновити', icon: const Icon(Icons.refresh), onPressed: _load),
    ];
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('Фоторамка'), actions: actions),
      floatingActionButton: _unsupported
          ? null
          : FloatingActionButton.extended(
              onPressed: _pick,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: const Text('Додати фото'),
            ),
      body: ListenableBuilder(
        listenable: st,
        builder: (context, _) => RefreshIndicator(
          onRefresh: _load,
          child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 96), children: [
            if (widget.embedded)
              Row(children: [
                const Expanded(child: Text('Фоторамка', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600))),
                ...actions,
              ]),
            if (_unsupported)
              const Card(
                child: ListTile(
                  leading: Icon(Icons.system_update, color: kWarn),
                  title: Text('Станція ще не вміє фоторамку'),
                  subtitle: Text('Оновіть станцію до версії 6.62 або новішої (Налаштування → Система → Оновити станцію).',
                      style: TextStyle(color: kMuted)),
                ),
              )
            else ...[
              const _QueueCard(),
              Card(
                child: Column(children: [
                  ListTile(
                    leading: const Icon(Icons.slideshow, color: kAccent),
                    title: const Text('Зараз на рамці'),
                    subtitle: Text(
                        _current.isEmpty ? 'Яке фото показується і що далі в черзі' : _current.split('/').last,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: kMuted, fontSize: 12)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => NowPlayingPage(station: st)));
                      if (mounted) _load();
                    },
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.photo_library, color: kAccent),
                    title: const Text('Альбом дня'),
                    subtitle: const Text('Спогади й особливі дні — пролистати на телефоні',
                        style: TextStyle(color: kMuted, fontSize: 12)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DayAlbumPage(station: st))),
                  ),
                  const Divider(height: 1, indent: 56),
                  SwitchListTile(
                    value: _frame,
                    onChanged: _setFrame,
                    secondary: Icon(Icons.photo_size_select_actual_outlined, color: _frame ? kAccent : kMuted),
                    title: const Text('Режим фоторамки'),
                    subtitle: Text(_frame ? 'Станція показує лише фото' : 'Фото — звичайний екран у каруселі',
                        style: const TextStyle(color: kMuted, fontSize: 12)),
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.auto_awesome, color: kAccent),
                    title: const Text('Альбоми й спогади'),
                    subtitle: Text(
                        _source == 'all'
                            ? 'Відпустки, свята, особливі дати, «у цей день»…'
                            : 'Зараз на рамці: ${_sourceLabel(_source)}',
                        style: const TextStyle(color: kMuted, fontSize: 12)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => AlbumsPage(station: st)));
                      if (mounted) _load();
                    },
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.tune, color: kAccent),
                    title: const Text('Налаштування рамки'),
                    subtitle: Text(_settingsSummary(), style: const TextStyle(color: kMuted, fontSize: 12)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: const Text('Налаштування рамки')),
                        body: ListenableBuilder(
                          listenable: st,
                          builder: (_, _) => ListView(padding: const EdgeInsets.all(16), children: [_settingsCard()]),
                        ),
                      ),
                    )),
                  ),
                ]),
              ),
              if (_sel.isNotEmpty) _selectionBar(),
              SectionTitle('Фото на станції${_photos.isEmpty ? '' : ' · ${_photos.length}'}'
                  '${_freeMb == null ? '' : ' · вільно ${_freeMb! >= 1024 ? '${(_freeMb! / 1024).toStringAsFixed(1)} ГБ' : '$_freeMb МБ'}'}'),
              if (_loading && _photos.isEmpty)
                const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              else if (_err != null)
                Card(child: ListTile(leading: const Icon(Icons.error_outline, color: kBad), title: Text(_err!)))
              else if (_photos.isEmpty)
                const Card(
                  child: ListTile(
                    leading: Icon(Icons.photo_outlined, color: kMuted),
                    title: Text('Фото ще немає'),
                    subtitle: Text('Натисніть «Додати фото» — їх буде стиснуто й надіслано на станцію.', style: TextStyle(color: kMuted)),
                  ),
                )
              else
                GridView.count(
                  crossAxisCount: 3,
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  mainAxisSpacing: 8,
                  crossAxisSpacing: 8,
                  childAspectRatio: 16 / 11,
                  children: [for (final p in _photos) _tile(p)],
                ),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _tile(Map<String, dynamic> p) {
    final n = '${p['name']}';
    final th = _thumbs[n];
    final cur = n == _current;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _sel.isEmpty ? _photoMenu(p) : setState(() => _sel.contains(n) ? _sel.remove(n) : _sel.add(n)),
      onLongPress: () => setState(() => _sel.contains(n) ? _sel.remove(n) : _sel.add(n)),
      child: Container(
        decoration: BoxDecoration(
          color: kCard,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: _sel.contains(n) ? kAccent : (cur ? kAccent : const Color(0x22FFFFFF)),
              width: _sel.contains(n) ? 3 : (cur ? 2 : 1)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(fit: StackFit.expand, children: [
          if (th != null)
            Opacity(opacity: _meta(p)['hidden'] == true ? 0.35 : 1, child: Image.memory(th, fit: BoxFit.cover, gaplessPlayback: true))
          else
            const Center(child: Icon(Icons.image_outlined, color: kMuted)),
          if (p['cloud'] == true)
            const Positioned(right: 4, top: 4, child: Icon(Icons.cloud_outlined, size: 16, color: Colors.white)),
          if (cur)
            const Positioned(left: 4, top: 4, child: Icon(Icons.tv, size: 16, color: kAccent)),
          if (_sel.isNotEmpty)
            Positioned(
              right: 4,
              bottom: 4,
              child: Icon(_sel.contains(n) ? Icons.check_circle : Icons.radio_button_unchecked,
                  size: 22, color: _sel.contains(n) ? kAccent : Colors.white),
            ),
          if (_meta(p)['hidden'] == true)
            const Center(child: Icon(Icons.visibility_off_outlined, color: Colors.white)),
          if (_meta(p)['hidden'] != true && (_meta(p)['rot'] != 0 || _meta(p)['fit'] != '' || _meta(p)['align'] != 'center'))
            const Positioned(right: 4, bottom: 4, child: Icon(Icons.tune, size: 16, color: Colors.white)),
        ]),
      ),
    );
  }
}


/// Фото в черзі на рамку (надсилаються у фоні): скільки, що зараз, повторити / очистити.
class _QueueCard extends StatelessWidget {
  const _QueueCard();

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<QueueItem>>(
      valueListenable: SendQueue.items,
      builder: (context, l, _) {
        if (l.isEmpty) return const SizedBox.shrink();
        final failed = l.where((e) => e.err.isNotEmpty).toList();
        return Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const Icon(Icons.cloud_upload_outlined, color: kAccent),
                const SizedBox(width: 12),
                Expanded(
                  child: Text('У черзі на рамку: ${l.length} фото',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ]),
              ValueListenableBuilder<String?>(
                valueListenable: SendQueue.status,
                builder: (_, s, _) => Padding(
                  padding: const EdgeInsets.only(left: 36, top: 4),
                  child: Text(
                    s ?? (failed.isNotEmpty ? 'Не вдалося: ${failed.first.err}. Повторю автоматично.' : 'Чекає зв\'язку…'),
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
              ),
              if (SendQueue.status.value != null) const Padding(
                padding: EdgeInsets.only(left: 36, top: 6, right: 8),
                child: LinearProgressIndicator(),
              ),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                TextButton(onPressed: () => SendQueue.clear(), child: const Text('Очистити')),
                TextButton(onPressed: () => SendQueue.pump(), child: const Text('Надіслати зараз')),
              ]),
            ]),
          ),
        );
      },
    );
  }
}
