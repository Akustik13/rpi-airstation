import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show Listenable, debugPrint, kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import '../ui/common.dart' show normColors, normLevel;
import 'tag_store.dart';

/// Віджет «Мітки» на домашньому екрані (TagsWidget.kt): до 6 BLE-міток — значення, де стоїть, хто її чує
/// (станція / телефон) і з яким сигналом, батарея. Порядок — як у додатку (сховані з Головної не показуємо).
/// Стан зв'язку Kotlin перераховує сам за часом останніх даних (t_ts_N) і порогами t_gap_N / t_lost_N — 3 і 10
/// пропущених пакетів, — тож «немає зв'язку» з'являється й тоді, коли додаток закритий. Оновлюється з додатку
/// і у фоні разом з віджетом «Повітря».
class TagsWidgetSync {
  static const android = 'com.akustik13.airstation_app.TagsWidget';
  static const rows = 6;

  static String _hex(int argb) => '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  /// Що пам'ятаємо про мітку, коли її зараз ніхто не чує (хто чує і сигнал — лише живі).
  static const _cached = ['val', 'val2', 'vcol', 'ts', 'gap', 'lost', 'src', 'batp'];

  /// Рядки для віджета. [cache] — останні відомі значення міток (MAC → рядок): мітку, яку зараз ніхто
  /// не чує (телефон без пошуку у фоні), показуємо з її останніми даними і часом, а не порожньою.
  static Map<String, String> compose(List<TagView> views, {DateTime? now, Map<String, dynamic> cache = const {}}) {
    final t = now ?? DateTime.now();
    final out = <String, String>{
      't_n': '${min(views.length, rows)}',
      't_total': '${views.length}',
      't_upd': '${t.millisecondsSinceEpoch}',
    };
    for (var i = 0; i < rows; i++) {
      if (i >= views.length) {
        out['t_mac_$i'] = '';
        continue;
      }
      final v = views[i];
      final keys = v.shown;
      final main = keys.isEmpty ? null : keys.first;
      final lvl = main == null || v.kind != 'room' ? null : normLevel(main, v.values[main]);
      final last = v.age == null ? null : t.subtract(Duration(seconds: v.age!));
      final (gap, lost) = v.limits;
      final row = <String, String>{
        't_name_$i': v.title,
        // місце, якщо воно не повторює назву (мітка «Спальня» у спальні)
        't_room_$i': v.place == v.title ? '' : v.place,
        't_val_$i': main == null ? '—' : fmtParam(main, v.values[main]),
        't_val2_$i': keys.length > 1 ? fmtParam(keys[1], v.values[keys[1]]) : '',
        't_vcol_$i': lvl == null || lvl == 0 ? '' : _hex(normColors[lvl].toARGB32()),
        't_ts_$i': '${last?.millisecondsSinceEpoch ?? 0}',
        't_gap_$i': '$gap',
        't_lost_$i': '$lost',
        't_link_$i': v.age == null ? 'none' : (v.fromStation ? (v.stationLink ?? 'ok') : 'ok'),
        't_carry_$i': v.carry ? '1' : '0',
        't_src_$i': v.age == null ? '' : (v.fromStation ? 'station' : 'phone'),
        't_stl_$i': v.stationLost && !v.carry ? '1' : '0',
        't_bat_$i': v.lowBattery ? '1' : '0',
        't_mac_$i': v.mac,
        // хто чує зараз і з яким сигналом (дБм) — того, хто чує; батарея, %; прив'язана до станції
        't_who_$i': v.stationHears && v.phoneHears
            ? 'both'
            : (v.stationHears ? 'station' : (v.phoneHears ? 'phone' : '')),
        't_sig_$i': '${(v.stationHears ? v.stationRssi : (v.phoneHears ? v.phoneRssi : null)) ?? ''}',
        't_batp_$i': v.vals['battery'] is num ? '${(v.vals['battery'] as num).round()}' : '',
        't_bound_$i': v.station ? '1' : '0',
      };
      // зараз даних немає — останні відомі з минулого разу (Kotlin покаже «немає зв'язку з …»)
      final c = cache[v.mac];
      if (v.age == null && c is Map && '${c['ts'] ?? 0}' != '0') {
        for (final k in _cached) {
          if (c[k] != null) row['t_${k}_$i'] = '${c[k]}';
        }
        row['t_link_$i'] = 'ok';
      }
      out.addAll(row);
    }
    return out;
  }

  /// Останні відомі значення міток — щоб не губити їх, коли зараз міток ніхто не чує.
  static Map<String, dynamic> updateCache(Map<String, dynamic> cache, Map<String, String> rowsOut) {
    final c = Map<String, dynamic>.of(cache);
    for (var i = 0; i < rows; i++) {
      final mac = rowsOut['t_mac_$i'] ?? '';
      if (mac.isEmpty || (rowsOut['t_ts_$i'] ?? '0') == '0') continue;
      c[mac] = {for (final k in _cached) k: rowsOut['t_${k}_$i'] ?? ''};
    }
    return c;
  }

  /// Мітки з налаштувань телефона (у фоні список у пам'яті порожній).
  static Future<List<TagMeta>> _metas() async {
    if (TagStore.tags.value.isNotEmpty) return TagStore.tags.value;
    try {
      final raw = (await SharedPreferences.getInstance()).getString('tags_meta');
      if (raw == null) return [];
      return [for (final e in jsonDecode(raw) as List) TagMeta.fromJson((e as Map).cast<String, dynamic>())];
    } catch (_) {
      return [];
    }
  }

  /// Оновити віджет: [state] — стан станції (з додатку чи з сервера у фоні), null — лише те, що чує телефон.
  static Future<void> push(Map<String, dynamic>? state) async {
    if (kIsWeb || TagStore.inDemo) return; // демо-мітки на домашній екран не пишемо
    try {
      final ext = <String, Map>{
        for (final e in (state?['ext'] as List?) ?? const [])
          if (e is Map && e['mac'] != null) '${e['mac']}'.toUpperCase(): e,
      };
      final views = TagStore.viewsFrom(ext, TagStore.heard.value, await _metas(), stateTs: state?['ts'] as num?);
      Map<String, dynamic> cache = {};
      try {
        final s = await HomeWidget.getWidgetData<String>('t_cache');
        if (s != null && s.isNotEmpty) cache = (jsonDecode(s) as Map).cast<String, dynamic>();
      } catch (_) {}
      final out = compose(views, cache: cache);
      out['t_cache'] = jsonEncode(updateCache(cache, out));
      for (final e in out.entries) {
        await HomeWidget.saveWidgetData<String>(e.key, e.value);
      }
      await HomeWidget.updateWidget(qualifiedAndroidName: android);
    } catch (e) {
      debugPrint('[tags widget] $e');
    }
  }

  static DateTime? _last;
  static Timer? _later;

  /// Із додатку: змінились мітки (назва, кімната) чи телефон почув нові дані — оновити віджет,
  /// не частіше ніж раз на хвилину (останню зміну все одно запише). Дані станції пише HomeWidgetSync.push.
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

    Listenable.merge([TagStore.tags, TagStore.heard]).addListener(go);
  }
}
