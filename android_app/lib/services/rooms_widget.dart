import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show Listenable, debugPrint, kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import '../ui/common.dart' show bandOf, metricByKey, normLevel;
import '../ui/home_house.dart' show houseWorst, roomState;
import 'air_sensor.dart' show TagCfgCache;
import 'feels.dart';
import 'home_widget_sync.dart' show HomeWidgetSync;
import 'recent_values.dart';
import 'rooms.dart';
import 'tag_store.dart';
import 'weather_widget.dart' show Forecast, WeatherSync;
import 'with_me.dart';
import 'with_me_view.dart';

/// Віджети «Кімнати» (TagsWidget.kt) і «Одна кімната» (RoomWidget.kt): станція й мітки разом, як на сторінці
/// «Кімнати дому». Усе, що треба віджетам, — один JSON `r_data`: заголовок з найгіршою кімнатою, стан брелока,
/// рядки кімнат і «Зі мною» (`me`: брелок; коли людина не вдома — першим). Норми, слова й порядок — ті самі,
/// що в додатку. Пишеться з додатка і у фоні разом з «Повітрям», «Зі мною» — ще й після фонової перевірки брелока.
class RoomsWidgetSync {
  static const androidAll = 'com.akustik13.airstation_app.TagsWidget';
  static const androidOne = 'com.akustik13.airstation_app.RoomWidget';
  static const maxRooms = 12;

  static const good = '#3DDC97', warn = '#F5C445', bad = '#FF7A85', cool = '#8CC4FF', lostCol = '#FFA45C', muted = '#A9B7C8';

  /// Стільки, с, віримо даним минулого оновлення, коли зараз кімнату ніхто не чує: телефон слухає ефір уривками,
  /// а фон прокидається раз на ~15 хв, тож одне порожнє оновлення — ще не «немає зв'язку».
  static const keepS = 20 * 60;

  static String icon(Room r) => switch (r.name.toLowerCase()) {
    'вітальня' => 'sofa',
    'спальня' => 'bed',
    'ванна' || 'ванна кімната' => 'bath',
    'кухня' => 'kitchen',
    'кабінет' || 'офіс' => 'desk',
    'дитяча' => 'child',
    'балкон' => 'balcony',
    'теплиця' => 'plant',
    'гараж' => 'garage',
    'дача' => 'cottage',
    _ => r.outdoor ? 'tree' : (r.hasStation ? 'home' : 'room'),
  };

  /// Колір відхилення: холодно й волого — блакитним, решта — жовтим чи червоним за рівнем.
  static String _color(String key, num v, int level) {
    if (level <= 0) return good;
    if ((key == 'temperature' || key == 'humidity') && (bandOf(key, v)?.$3 ?? 0) < 0) return cool;
    return level == 1 ? warn : bad;
  }

  /// Висновок тими самими словами, що на Головній, без поради: «сухо», «повітря помірне»; для CO₂, запахів і
  /// пилу — ще й число: «задушливо · CO₂ 1450».
  static String _word(Room r, String key, num v) {
    final w = roomState(r).text.split(' — ').first;
    if (!const {'co2', 'voc_index', 'pm2_5', 'pm10'}.contains(key)) return w;
    final m = metricByKey(key);
    return '$w · ${m?.short ?? m?.label ?? key} ${m?.fmt(v) ?? v}';
  }

  /// Значок біля висновку: сухо, волого, температура, гази (CO₂, запахи), якість повітря, пил.
  static String subIcon(String key, num v) => switch (key) {
    'humidity' => v < 30 ? 'dry' : 'wet',
    'temperature' => 'temp',
    'co2' || 'voc_index' => 'gas',
    'iaq' => 'leaf',
    'pm2_5' || 'pm10' => 'dust',
    _ => '',
  };

  /// Погода надворі для значка біля «Надворі»; '' — прогнозу на цю годину немає.
  static String weather(Forecast? f, DateTime now) {
    final c = f?.codeAt(now);
    if (f == null || c == null) return '';
    int m(DateTime t) => t.hour * 60 + t.minute;
    final up = f.sunrise, down = f.sunset;
    final night = up == null || down == null ? now.hour < 7 || now.hour >= 18 : m(now) < m(up) || m(now) >= m(down);
    return switch (c) {
      0 || 1 => night ? 'moon' : 'sun',
      2 => night ? 'cloud' : 'part',
      45 || 48 => 'fog',
      >= 71 && <= 77 || 85 || 86 => 'snow',
      >= 95 => 'storm',
      >= 51 => 'rain',
      _ => 'cloud',
    };
  }

  /// Скільки лишилось батареї, що сідає: «3 дні», «до доби». Прогнозу немає або він задовгий, як на порожню
  /// батарею (понад [battDays] днів), — відсоток.
  static String batteryLeft(TagView t) {
    final d = tagBattEstimate(t).days;
    if (d == 0) return 'до доби';
    if (d > 0 && d <= battDays) {
      final teen = d % 100 >= 11 && d % 100 <= 14;
      return '$d ${!teen && d % 10 == 1 ? 'день' : (!teen && d % 10 >= 2 && d % 10 <= 4 ? 'дні' : 'днів')}';
    }
    final p = t.values['battery'];
    return p == null ? '' : '${p.round()}%';
  }

  static const battDays = 60;

  static String _two(int v) => v.toString().padLeft(2, '0');

  /// «немає зв'язку з 09:12», учора й раніше — «з 22.12».
  static String lostText(int ts, DateTime now) {
    if (ts <= 0) return 'ще немає даних';
    final d = DateTime.fromMillisecondsSinceEpoch(ts);
    final today = d.year == now.year && d.month == now.month && d.day == now.day;
    return "немає зв'язку з ${today ? '${_two(d.hour)}:${_two(d.minute)}' : '${_two(d.day)}.${_two(d.month)}'}";
  }

  static String _fmt(String key, num v) => fmtParam(key, v).replaceFirst('-', '−');

  static Map<String, dynamic> _row(Room r, DateTime now, Forecast? fc) {
    final b = r.best;
    final main = b.containsKey('temperature')
        ? 'temperature'
        : [...Rooms.keys, 'pressure'].where(b.containsKey).firstOrNull ?? b.keys.firstOrNull;
    final hum = main == 'humidity' ? null : b['humidity'];
    final age = main == null ? null : b[main]!.$2.age;
    final low = r.sources.map((s) => s.tag).nonNulls.where((t) => t.lowBattery).firstOrNull;
    final row = <String, dynamic>{
      'id': r.name.toLowerCase(),
      'name': r.name,
      'icon': icon(r),
      'v': main == null ? '—' : _fmt(main, b[main]!.$1),
      'v2': hum == null ? '' : _fmt('humidity', hum.$1),
      'c2': '',
      'ts': main == null || (age == null && !r.anyFresh) ? 0 : now.millisecondsSinceEpoch - (age ?? 0) * 1000,
      'lost': !r.anyFresh || main == null,
      'lvl': 0,
      'sub': '',
      'sc': muted,
      if (r.hasStation) 'st': true,
      if (low != null) ...{'low': true, 'bat': batteryLeft(low)},
      if (r.outdoor) 'wx': weather(fc, now),
    };
    if (row['lost'] as bool) return row..['sub'] = lostText(row['ts'] as int, now);
    if (hum != null && !r.outdoor) {
      final l = normLevel('humidity', hum.$1) ?? 0;
      if (l > 0) row['c2'] = _color('humidity', hum.$1, l);
    }
    final w = houseWorst(r);
    final co2 = b['co2'];
    final t = b['temperature'];
    final feels = r.outdoor ? feelsLike(t?.$1, b['humidity']?.$1, windKmh: OutdoorWind.now.value ?? fc?.windAt(now)) : null;
    if (w != null && w.$1 > 0) {
      final v = b[w.$2]!.$1;
      row
        ..['lvl'] = w.$1
        ..['sub'] = _word(r, w.$2, v)
        ..['si'] = subIcon(w.$2, v)
        ..['sc'] = _color(w.$2, v, w.$1);
    } else if (feels != null) {
      row['sub'] = 'відчувається ${feels.round()}°'.replaceFirst('-', '−');
    } else if (co2 != null && !r.outdoor) {
      row
        ..['sub'] = '${roomState(r).text} · CO₂ ${co2.$1.round()}'
        ..['sc'] = good;
    } else if (w != null) {
      row
        ..['sub'] = roomState(r).text
        ..['sc'] = good;
    }
    return row;
  }

  /// «Зі мною» для віджетів: брелок з головними числами, висновком про повітря й часом, коли його чули.
  /// `away` — людина не вдома: «Кімнати» показують його першим; «Одна кімната», закріплена на брелоку, — завжди.
  static Map<String, dynamic>? meRow(WithMeView? m, DateTime now) {
    if (m == null) return null;
    final v = m.vals;
    final main = ['temperature', 'humidity', 'pressure'].where(v.containsKey).firstOrNull;
    final hum = main == 'humidity' ? null : v['humidity'];
    final p = main == 'pressure' ? null : v['pressure'];
    final a = m.air;
    return {
      'id': '@me',
      'mac': m.mac,
      'name': 'Зі мною',
      'icon': 'key',
      'v': main == null ? '—' : _fmt(main, v[main]!),
      'v2': hum == null ? '' : _fmt('humidity', hum),
      'c2': '',
      'p': p == null ? '' : _fmt('pressure', p),
      'ts': m.ts * 1000,
      'lost': !m.freshAt(now.millisecondsSinceEpoch ~/ 1000),
      'lvl': a?.level ?? 0,
      'sub': a?.text ?? (m.warming ? 'повітря: датчик гріється' : ''),
      'sc': a == null ? muted : _color(a.key, a.v, a.level),
      if (a != null && a.level > 0) 'si': subIcon(a.key, a.v),
      'away': m.away,
    };
  }

  /// Дані для віджетів. [prev] — попередній r_data: кімнату, яку зараз ніхто не чує, показуємо з останніми
  /// відомими числами, а не порожньою; без [hasStation] (стану станції немає) її кімната лишається з минулого разу.
  /// [withMe] — стан «Зі мною» (типово поточний), [forecast] — для значка погоди й вітру надворі.
  static Map<String, dynamic> compose(
    List<Room> rooms, {
    DateTime? now,
    Map<String, dynamic> prev = const {},
    bool hasStation = true,
    WithMeState? withMe,
    Forecast? forecast,
  }) {
    final t = now ?? DateTime.now();
    final old = <String, Map<String, dynamic>>{
      for (final e in (prev['rooms'] as List?) ?? const [])
        if (e is Map) '${e['id']}': e.cast<String, dynamic>(),
    };
    Map<String, dynamic> merge(Map<String, dynamic> row) {
      final o = old[row['id']];
      final ots = (o?['ts'] as num?)?.toInt() ?? 0;
      if (o == null || row['lost'] != true || ots <= (row['ts'] as int)) return row;
      final m = {...o, 'name': row['name'], 'icon': row['icon']};
      if (t.millisecondsSinceEpoch - ots <= keepS * 1000 && o['lost'] != true) return m;
      return m
        ..['lost'] = true
        ..['lvl'] = 0
        ..['sub'] = lostText(ots, t);
    }

    final out = [for (final r in rooms) if (!r.carry) merge(_row(r, t, forecast))];
    if (!hasStation) {
      final have = {for (final r in out) r['id']};
      out.insertAll(0, [
        for (final o in old.values)
          if (o['st'] == true && !have.contains(o['id']))
            merge({'id': o['id'], 'name': o['name'], 'icon': o['icon'], 'ts': 0, 'lost': true}),
      ]);
    }
    final carry = rooms.where((r) => r.carry).firstOrNull;
    final (title, color) = _title(out);
    final me = meRow(WithMeView.of(withMe ?? WithMe.state.value, carry, t.millisecondsSinceEpoch ~/ 1000), t);
    return {
      'upd': t.millisecondsSinceEpoch,
      'title': title,
      'tc': color,
      'key': carry == null ? '' : (carry.anyFresh ? 'near' : 'away'),
      'rooms': out.take(maxRooms).toList(),
      'me': ?me,
    };
  }

  /// Лише «Зі мною» поверх минулого запису [prev] — після фонової перевірки брелока (решта віджета — як була).
  /// Удома минулий запис міг прийти від станції (вона ще й рахує якість повітря): свіжіший лишаємо.
  static Map<String, dynamic>? withMeOnly(Map<String, dynamic> prev, WithMeState s, DateTime now) {
    final m = WithMeView.of(s, null, now.millisecondsSinceEpoch ~/ 1000);
    if (m == null) return null;
    final old = (prev['me'] as Map?)?.cast<String, dynamic>();
    final me = old != null && !m.away && ((old['ts'] as num?) ?? 0) >= m.ts * 1000
        ? {...old, 'away': false}
        : meRow(m, now)!;
    if (old != null && jsonEncode(old) == jsonEncode(me)) return null;
    return {...prev, 'me': me};
  }

  /// Найважливіше про дім одним рядком: спершу найгірша кімната, потім — хто не на зв'язку.
  static (String, String) _title(List<Map<String, dynamic>> rows) {
    if (rows.isEmpty) return ('Кімнати', muted);
    final lost = [for (final r in rows) if (r['lost'] == true) '${r['name']}'];
    Map<String, dynamic>? w;
    for (final r in rows) {
      if (r['lost'] != true && (r['lvl'] as int) > ((w?['lvl'] as int?) ?? 0)) w = r;
    }
    if (w != null) return ('${w['name']}: ${w['sub']}', '${w['sc']}');
    if (lost.length == rows.length) return ("Немає зв'язку", lostCol);
    if (lost.length == 1) return ("${lost.first}: немає зв'язку", lostCol);
    if (lost.length > 1) return ("Без зв'язку: ${lost.join(', ')}", lostCol);
    return ('Удома все добре', good);
  }

  /// Мітки й порядок кімнат з пам'яті телефона (у фоні [TagStore] порожній).
  static Future<(List<TagMeta>, List<String>)> _saved() async {
    if (TagStore.tags.value.isNotEmpty) return (TagStore.tags.value, TagStore.groups());
    try {
      final p = await SharedPreferences.getInstance();
      final raw = p.getString('tags_meta');
      final metas = [
        if (raw != null)
          for (final e in jsonDecode(raw) as List) TagMeta.fromJson((e as Map).cast<String, dynamic>()),
      ];
      return (metas, {...?p.getStringList('tags_groups'), for (final m in metas) m.group}.toList());
    } catch (_) {
      return (<TagMeta>[], <String>[]);
    }
  }

  static Future<Map<String, dynamic>> read() async {
    try {
      final s = await HomeWidget.getWidgetData<String>('r_data');
      if (s != null && s.isNotEmpty) return (jsonDecode(s) as Map).cast<String, dynamic>();
    } catch (_) {}
    return {};
  }

  /// Оновити віджети: [state] — стан станції (з додатку, архіву чи сервера), null — лише те, що чує телефон.
  static Future<void> push(Map<String, dynamic>? state) async {
    if (kIsWeb || TagStore.inDemo) return; // демо на домашній екран не пишемо
    try {
      final now = DateTime.now();
      final ts = state?['ts'] as num?;
      final age = ts == null ? null : (now.millisecondsSinceEpoch / 1000 - ts).round().clamp(0, 1 << 31);
      final ext = <String, Map>{
        for (final e in (state?['ext'] as List?) ?? const [])
          if (e is Map && e['mac'] != null) '${e['mac']}'.toUpperCase(): e,
      };
      final (metas, order) = await _saved();
      final rooms = Rooms.fromState(
        state,
        TagStore.viewsFrom(ext, TagStore.heard.value, metas, stateTs: ts),
        room: state?['room'] is String ? state!['room'] as String : await Rooms.saved(),
        stationAge: age,
        fresh: age == null || age <= HomeWidgetSync.offlineAfter.inSeconds,
        order: order,
      );
      // журнал для «різко змінилось» на Головній: у фоні — раз на ~15 хв, тож стрибок видно й після запуску
      await RecentValues.ensureLoaded();
      RecentValues.record(rooms);
      await RecentValues.save(force: true);
      await WithMe.ensureLoaded(); // у фоні віджет пишеться раніше, ніж перевірка брелока
      await TagCfgCache.load(); // для прогнозу батареї
      final fc = rooms.any((r) => r.outdoor) ? await WeatherSync.forecast() : null; // кеш на 30 хв
      final out = compose(rooms, now: now, prev: await read(), hasStation: state != null, forecast: fc);
      await _save(out);
    } catch (e) {
      debugPrint('[rooms widget] $e');
    }
  }

  static Future<void> _save(Map<String, dynamic> out) async {
    await HomeWidget.saveWidgetData<String>('r_data', jsonEncode(out));
    await HomeWidget.updateWidget(qualifiedAndroidName: androidAll);
    await HomeWidget.updateWidget(qualifiedAndroidName: androidOne);
  }

  /// Після фонової перевірки брелока: оновити в віджетах лише «Зі мною».
  static Future<void> pushMe() async {
    if (kIsWeb || TagStore.inDemo) return;
    try {
      await WithMe.ensureLoaded();
      final out = withMeOnly(await read(), WithMe.state.value, DateTime.now());
      if (out != null) await _save(out);
    } catch (e) {
      debugPrint('[rooms widget] зі мною: $e');
    }
  }

  static DateTime? _last;
  static Timer? _later;

  /// Із додатку: змінились мітки (назва, кімната) чи телефон почув нові дані — оновити віджети, не частіше ніж
  /// раз на хвилину (останню зміну все одно запише). Дані станції пише HomeWidgetSync.push.
  static void attach(Station st) {
    if (kIsWeb) return;
    void go() {
      _later?.cancel();
      final now = DateTime.now();
      final wait = _last == null ? Duration.zero : const Duration(minutes: 1) - now.difference(_last!);
      _later = Timer(wait.isNegative ? Duration.zero : wait, () {
        _last = DateTime.now();
        push(st.connected && !st.offline && !st.isDemo ? st.state : null);
      });
    }

    Listenable.merge([TagStore.tags, TagStore.heard, Rooms.stationRoom, WithMe.state]).addListener(go);
  }
}
