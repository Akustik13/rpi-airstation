import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:home_widget/home_widget.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../station.dart';
import '../transport/cloud_transport.dart';
import 'alerts.dart';
import 'connector.dart';
import 'home_widget_sync.dart';

/// Розділ ранкового альбому: особливий день або спогад.
class DaySection {
  const DaySection({
    required this.id,
    required this.title,
    this.sub = '',
    this.desc = '',
    this.when = '',
    required this.photos,
  });
  final String id, title, sub, desc, when;
  final List<String> photos;

  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'sub': sub, 'desc': desc, 'when': when, 'photos': photos};
  static DaySection fromJson(Map j) => DaySection(
    id: '${j['id']}',
    title: '${j['title'] ?? ''}',
    sub: '${j['sub'] ?? ''}',
    desc: '${j['desc'] ?? ''}',
    when: '${j['when'] ?? ''}',
    photos: ((j['photos'] as List?) ?? []).map((e) => '$e').toList(),
  );
}

/// Ранковий альбом: що за день + підбірка фото, які можна пролистати на телефоні.
class DayAlbum {
  const DayAlbum({required this.date, required this.sections, this.files = const {}, this.special = false});
  final String date;
  final List<DaySection> sections;

  /// ім'я фото на станції → файл на телефоні (заздалегідь завантажене)
  final Map<String, String> files;
  final bool special; // особливий день (свято, річниця)

  List<String> get photos {
    final out = <String>[];
    for (final s in sections) {
      for (final n in s.photos) {
        if (!out.contains(n)) out.add(n);
      }
    }
    return out;
  }

  String get title => sections.isEmpty ? 'Спогади дня' : sections.first.title;
  String get sub {
    if (sections.isEmpty) return '';
    final s = sections.first;
    return [if (s.when.isNotEmpty) s.when, if (s.sub.isNotEmpty) s.sub].join(' · ');
  }

  /// Розділ, до якого належить фото.
  DaySection? sectionOf(String name) {
    for (final s in sections) {
      if (s.photos.contains(name)) return s;
    }
    return null;
  }

  /// Ключ підбірки: нове сповіщення — лише коли підбірка змінилась (станція міняє її раз на photo_mem_days).
  String get sig => [for (final s in sections) s.id].join('|');

  Map<String, dynamic> toJson() => {
    'date': date,
    'special': special,
    'sections': [for (final s in sections) s.toJson()],
    'files': files,
  };
  static DayAlbum fromJson(Map j) => DayAlbum(
    date: '${j['date']}',
    special: j['special'] == true,
    sections: [for (final s in (j['sections'] as List?) ?? []) DaySection.fromJson(s as Map)],
    files: ((j['files'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v')),
  );
}

/// «Альбом дня» зранку: у налаштований час (типово 08:00) Android будить додаток, той бере
/// зі станції (через сервер) свято/особливу дату й спогади дня, заздалегідь завантажує фото
/// на телефон, оновлює віджет «Спогад дня» і показує сповіщення — тап відкриває перегляд зі свайпом.
/// Як часто міняється підбірка — налаштування станції `photo_mem_days`; додаток сповіщає лише про нову.
class PhotoToday {
  static final enabled = ValueNotifier<bool>(true);
  static final time = ValueNotifier<String>('08:00');
  static const _payload = 'photo_today';
  static const task = 'airstation_morning';
  static const maxPhotos = 30;
  static bool _busy = false;
  static bool _have = false; // альбом на телефоні вже є

  /// Що робити, коли користувач торкнувся сповіщення / віджета (ставить main.dart).
  static void Function()? onOpen;

  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    enabled.value = p.getBool('photo_today_on') ?? true;
    time.value = p.getString('photo_today_time') ?? '08:00';
  }

  static Future<void> setEnabled(bool v) async {
    enabled.value = v;
    final p = await SharedPreferences.getInstance();
    await p.setBool('photo_today_on', v);
    await schedule();
  }

  static Future<void> setTime(String hhmm) async {
    time.value = hhmm;
    final p = await SharedPreferences.getInstance();
    await p.setString('photo_today_time', hhmm);
    await schedule();
  }

  /// Обробник тапу для FlutterLocalNotificationsPlugin.initialize (див. Alerts.init).
  static bool handle(NotificationResponse r) {
    if (r.payload != _payload) return false;
    onOpen?.call();
    return true;
  }

  static String day(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static (int, int) _hm() {
    final p = time.value.split(':');
    return ((int.tryParse(p.first) ?? 8).clamp(0, 23), (int.tryParse(p.length > 1 ? p[1] : '') ?? 0).clamp(0, 59));
  }

  /// Наступний ранковий запуск.
  static DateTime nextRun([DateTime? now]) {
    final n = now ?? DateTime.now();
    final (h, m) = _hm();
    var t = DateTime(n.year, n.month, n.day, h, m);
    if (!t.isAfter(n)) t = t.add(const Duration(days: 1));
    return t;
  }

  /// Чи вже настав ранковий час сьогодні.
  static bool morningPassed([DateTime? now]) {
    final n = now ?? DateTime.now();
    final (h, m) = _hm();
    return !n.isBefore(DateTime(n.year, n.month, n.day, h, m));
  }

  /// Запланувати фонову задачу на наступний ранок.
  static Future<void> schedule() async {
    if (kIsWeb) return;
    try {
      await HomeWidgetSync.ensureInit();
      if (!enabled.value) {
        await Workmanager().cancelByUniqueName(task);
        return;
      }
      await Workmanager().registerOneOffTask(
        task,
        task,
        existingWorkPolicy: ExistingWorkPolicy.replace,
        initialDelay: nextRun().difference(DateTime.now()),
        constraints: Constraints(networkType: NetworkType.connected),
        backoffPolicy: BackoffPolicy.linear,
        backoffPolicyDelay: const Duration(minutes: 15),
      );
    } catch (e) {
      debugPrint('[morning] schedule: $e');
    }
  }

  // ---------- підбірка ----------

  /// Скласти альбом дня з photo_albums (особливі дні + обрані станцією спогади).
  static DayAlbum fromAlbums(Map<String, dynamic> r, {DateTime? now}) {
    List<String> ph(Map m) => ((m['photos'] as List?) ?? []).map((e) => '$e').toList();
    final sections = <DaySection>[];
    final occ = ((r['occasions'] as List?) ?? []).cast<Map>();
    for (final o in occ) {
      if (ph(o).isEmpty) continue;
      sections.add(
        DaySection(
          id: '${o['id']}',
          title: '${o['title']}',
          sub: '${o['sub'] ?? ''}',
          desc: '${o['desc'] ?? ''}',
          when: '${o['when'] ?? ''}',
          photos: ph(o),
        ),
      );
    }
    final fe = ((r['featured'] as List?) ?? []).map((e) => '$e').toList();
    final mems = ((r['memories'] as List?) ?? []).cast<Map>();
    for (final id in fe) {
      final m = mems.where((m) => '${m['id']}' == id).firstOrNull;
      if (m == null || ph(m).isEmpty) continue;
      sections.add(
        DaySection(id: id, title: '${m['title']}', sub: '${m['sub'] ?? ''}', desc: '${m['desc'] ?? ''}', photos: ph(m)),
      );
    }
    // не більше maxPhotos загалом
    var left = maxPhotos;
    final cut = <DaySection>[];
    for (final s in sections) {
      if (left <= 0) break;
      final k = s.photos.length.clamp(0, left);
      cut.add(
        DaySection(id: s.id, title: s.title, sub: s.sub, desc: s.desc, when: s.when, photos: s.photos.sublist(0, k)),
      );
      left -= k;
    }
    return DayAlbum(date: day(now ?? DateTime.now()), sections: cut, special: cut.isNotEmpty && occ.isNotEmpty);
  }

  /// (заголовок, текст) сповіщення.
  static (String, String) note(DayAlbum a) {
    final n = a.photos.length;
    if (a.special) {
      final s = a.sections.first;
      return (
        '${s.when.isNotEmpty ? '${s.when}: ' : ''}${s.title}${s.sub.isNotEmpty ? ' · ${s.sub}' : ''}',
        '${s.desc.isNotEmpty ? '${s.desc}. ' : ''}Альбом дня готовий — $n фото. Гортайте!',
      );
    }
    return ('Альбом дня: ${a.title}', '${a.sections.map((s) => s.title).join(' · ')} — $n фото. Гортайте за кавою');
  }

  // ---------- кеш на телефоні ----------

  static Future<Directory> _dir() async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/day_album');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  static final _mem = <String, Uint8List>{}; // веб-демо

  /// Останній підготовлений альбом (може бути й учорашній).
  static Future<DayAlbum?> cached() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final raw = p.getString('photo_today_album');
    if (raw == null) return null;
    try {
      return DayAlbum.fromJson(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }

  static Future<Uint8List?> image(DayAlbum a, String name) async {
    if (kIsWeb) return _mem[name];
    final f = a.files[name];
    if (f == null) return null;
    try {
      return await File(f).readAsBytes();
    } catch (_) {
      return null;
    }
  }

  static String _safe(String n) => n.replaceAll(RegExp(r'[^\w.-]+'), '_');

  /// Завантажити фото альбому на телефон (великі мініатюри зі станції; 6.77+ — до 1280 px).
  static Future<DayAlbum> prefetch(Station st, DayAlbum a, {int size = 1080}) async {
    final files = <String, String>{};
    final dir = kIsWeb ? null : await _dir();
    if (dir != null) {
      for (final f in dir.listSync()) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
    }
    for (final n in a.photos) {
      try {
        final r = await st.request('photo_thumb', {'name': n, 'size': size}, const Duration(seconds: 30));
        final b = base64Decode('${r['b64']}');
        if (dir == null) {
          _mem[n] = b;
          files[n] = n;
        } else {
          final path = '${dir.path}/${_safe(n)}';
          await File(path).writeAsBytes(b, flush: true);
          files[n] = path;
        }
      } catch (e) {
        debugPrint('[morning] thumb $n: $e');
      }
    }
    final out = DayAlbum(date: a.date, sections: a.sections, files: files, special: a.special);
    final p = await SharedPreferences.getInstance();
    await p.setString('photo_today_album', jsonEncode(out.toJson()));
    return out;
  }

  /// Скласти, завантажити, оновити віджет і (якщо підбірка нова) сповістити.
  /// [mark] — вважати ранковий альбом на сьогодні зробленим (false — лише «щоб віджет не був порожнім»).
  static Future<DayAlbum?> prepare(Station st, {bool notify = true, bool mark = true}) async {
    var a = DayAlbum(date: day(DateTime.now()), sections: const []);
    try {
      a = fromAlbums(await st.request('photo_albums', {'photos': true}, const Duration(seconds: 30)));
    } catch (e) {
      if (!'$e'.contains('unknown_op')) rethrow; // станція до 6.76 — лише фото з рамки
    }
    final p = await SharedPreferences.getInstance();
    if (mark) await p.setString('photo_today_last', a.date);
    var fallback = false;
    if (a.photos.isEmpty) {
      // спогадів сьогодні немає — добірка з фото рамки, щоб віджет і альбом не були порожні
      Map<String, dynamic>? pod;
      try {
        // станція 6.79+: «фото дня» є завжди (особливий день → спогад → просто гарне фото)
        final t = await st.request('photo_today', null, const Duration(seconds: 20));
        pod = (t['photo_of_day'] as Map?)?.cast<String, dynamic>();
      } catch (_) {}
      a = fallbackAlbum(await st.request('photo_list', null, const Duration(seconds: 20)), photoOfDay: pod);
      fallback = true;
      if (a.photos.isEmpty) return null;
    }
    final old = await cached();
    final same = old != null && old.sig == a.sig && old.files.length >= a.photos.length ~/ 2;
    a = same
        ? DayAlbum(date: a.date, sections: a.sections, files: old.files, special: a.special)
        : await prefetch(st, a);
    if (same) await p.setString('photo_today_album', jsonEncode(a.toJson()));
    await pushWidget(a);
    final fresh = !fallback && (p.getString('photo_today_sig') != a.sig || a.special);
    if (!fallback) await p.setString('photo_today_sig', a.sig);
    if (notify && fresh) {
      final (t, b) = note(a);
      await Alerts.notify(7300, t, b, channel: 'photo_today', payload: _payload);
    }
    return a;
  }

  /// Добірка «З фоторамки»: до 12 фото, щодня інші (зсув за датою).
  static DayAlbum fallbackAlbum(Map<String, dynamic> list, {DateTime? now, Map<String, dynamic>? photoOfDay}) {
    final n = now ?? DateTime.now();
    final pod = photoOfDay;
    if (pod != null && '${pod['name'] ?? ''}'.isNotEmpty) {
      final rest = fallbackAlbum(list, now: n).photos.where((e) => e != pod['name']).take(11).toList();
      return DayAlbum(
        date: day(n),
        sections: [
          DaySection(
            id: 'pod:${pod['id'] ?? pod['name']}',
            title: '${pod['title'] ?? 'Фото дня'}',
            sub: '${pod['sub'] ?? ''}',
            desc: '${pod['caption'] ?? ''}',
            photos: ['${pod['name']}'],
          ),
          if (rest.isNotEmpty) DaySection(id: 'frame:${day(n)}', title: 'З фоторамки', photos: rest),
        ],
      );
    }
    final all = [
      for (final e in (list['list'] as List?) ?? [])
        if (((e as Map)['meta'] as Map?)?['hidden'] != true) '${e['name']}',
    ];
    if (all.isEmpty) return DayAlbum(date: day(n), sections: const []);
    final k = all.length <= 12 ? all.length : 12;
    final start = (n.difference(DateTime(2024)).inDays * 7) % all.length;
    final ph = [for (var i = 0; i < k; i++) all[(start + i) % all.length]];
    return DayAlbum(
      date: day(n),
      sections: [DaySection(id: 'frame:${day(n)}', title: 'З фоторамки', sub: '${ph.length} фото', photos: ph)],
    );
  }

  /// Віджет порожній (щойно додали, а альбому ще не було) — підготувати добірку зараз, без сповіщення.
  static Future<void> ensure(Station st) async {
    if (_have || _busy || kIsWeb || !st.connected || st.offline) return;
    final c = await cached();
    if (c != null && c.files.isNotEmpty) {
      _have = true;
      return;
    }
    _busy = true;
    try {
      await prepare(st, notify: false, mark: morningPassed());
    } catch (e) {
      debugPrint('[morning] ensure: $e');
    } finally {
      _busy = false;
    }
  }

  /// Віджет «Спогад дня»: обкладинка + назва.
  static Future<void> pushWidget(DayAlbum a) async {
    if (kIsWeb || a.photos.isEmpty) return;
    try {
      final w = widgetSlides(a);
      if (w.isEmpty) return;
      final sig = [a.date, ...w.map((e) => e.$1)].join('|');
      final now = DateTime.now().millisecondsSinceEpoch;
      await HomeWidget.saveWidgetData<String>('m_img', w.first.$1);
      await HomeWidget.saveWidgetData<String>('m_imgs', w.map((e) => e.$1).join('\n'));
      await HomeWidget.saveWidgetData<String>('m_titles', w.map((e) => e.$2).join('\n'));
      await HomeWidget.saveWidgetData<String>('m_subs', w.map((e) => e.$3).join('\n'));
      await HomeWidget.saveWidgetData<String>('m_title', w.first.$2);
      await HomeWidget.saveWidgetData<String>('m_sub', w.first.$3);
      if (await HomeWidget.getWidgetData<String>('m_sig') != sig) {
        // нова добірка — з першого фото; далі віджет гортає сам (стрілки / за часом)
        await HomeWidget.saveWidgetData<String>('m_sig', sig);
        await HomeWidget.saveWidgetData<String>('m_idx', '0');
        await HomeWidget.saveWidgetData<String>('m_t0', '$now');
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: 'com.akustik13.airstation_app.MemoryWidget');
    } catch (e) {
      debugPrint('[morning] widget: $e');
    }
  }

  /// Номер фото в альбомі для кадру віджета [slide] (на віджеті лише вже завантажені фото).
  static int photoIndexOfSlide(DayAlbum a, int slide) {
    final withFile = [for (final n in a.photos) if ((a.files[n] ?? '').isNotEmpty) n];
    if (withFile.isEmpty || slide <= 0) return 0;
    return a.photos.indexOf(withFile[slide.clamp(0, withFile.length - 1)]);
  }

  /// Кадри для віджета: (файл, заголовок, підпис) — лише фото, вже завантажені на телефон (до 12).
  static List<(String, String, String)> widgetSlides(DayAlbum a) {
    final out = <(String, String, String)>[];
    final ph = a.photos;
    final withFile = [
      for (final n in ph)
        if ((a.files[n] ?? '').isNotEmpty) n,
    ];
    for (var i = 0; i < withFile.length && out.length < 12; i++) {
      final n = withFile[i];
      final sec = a.sectionOf(n);
      final title = '${a.special && sec == a.sections.first ? '🎉' : '✨'} ${sec?.title ?? a.title}';
      final sub = [if (sec != null && sec.when.isNotEmpty) sec.when, '${ph.indexOf(n) + 1} / ${ph.length}'].join(' · ');
      out.add((a.files[n]!, title.replaceAll('\n', ' '), sub));
    }
    return out;
  }

  /// Індекс фото на віджеті: стартовий + скільки разів минув інтервал гортання (як у MemoryWidget.kt).
  static int widgetIndex({required int idx, required int t0, required int now, required int rotMin, required int n}) {
    if (n <= 0) return 0;
    final steps = rotMin > 0 && now > t0 ? (now - t0) ~/ (rotMin * 60000) : 0;
    return ((idx + steps) % n + n) % n;
  }

  /// Додаток відкрито й станція на зв'язку: якщо ранок уже настав, а альбом сьогодні ще не готували — зробити.
  static Future<void> check(Station st) async {
    if (_busy || kIsWeb || !st.connected || st.offline) return;
    if (!enabled.value || !morningPassed()) return ensure(st);
    final p = await SharedPreferences.getInstance();
    if (p.getString('photo_today_last') == day(DateTime.now())) return;
    _busy = true;
    try {
      await prepare(st);
    } catch (e) {
      if ('$e'.contains('unknown_op')) await p.setString('photo_today_last', day(DateTime.now())); // стара станція
      debugPrint('[morning] $e');
    } finally {
      _busy = false;
    }
  }

  /// З періодичної фонової задачі віджетів: якщо альбому ще нема (віджет щойно додали) — зробити через сервер.
  static Future<void> ensureBackground() async {
    if ((await cached())?.files.isNotEmpty ?? false) return;
    final cfg = await Connector.savedCloud();
    if (cfg == null || cfg.pass.isEmpty) return;
    final p = await SharedPreferences.getInstance();
    final st = Station();
    try {
      await st.connect(CloudTransport(cfg), pin: p.getString('pin'));
      if (st.connected) await prepare(st, notify: false, mark: false);
    } catch (e) {
      debugPrint('[morning] ensure bg: $e');
    } finally {
      await st.disconnect();
    }
  }

  /// Фонова задача Android (у налаштований час): через сервер, без відкриття додатка.
  static Future<bool> runBackground() async {
    await init();
    if (!enabled.value) return true;
    final p = await SharedPreferences.getInstance();
    try {
      if (p.getString('photo_today_last') == day(DateTime.now())) return true;
      final cfg = await Connector.savedCloud();
      if (cfg == null || cfg.pass.isEmpty) return true; // без інтернету — зробимо, коли відкриють додаток
      final st = Station();
      try {
        await st.connect(CloudTransport(cfg), pin: p.getString('pin'));
        if (!st.connected) return false;
        await prepare(st);
      } finally {
        await st.disconnect();
      }
      return true;
    } catch (e) {
      debugPrint('[morning] bg: $e');
      return false; // Android повторить
    } finally {
      await schedule(); // наступний ранок
    }
  }
}
