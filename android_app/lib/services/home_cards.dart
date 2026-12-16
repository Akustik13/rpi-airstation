import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Картки на головній: який показник, у якому вигляді, порядок, сховані.
/// Вигляд: gauge (шкала) | bars (стовпчики за добу) | line (графік 6 год) | number (лише число).
class HomeCard {
  HomeCard(this.key, [this.view = 'gauge']);
  String key, view;
  Map<String, dynamic> toJson() => {'k': key, 'v': view};
}

class HomeCards {
  static final cards = ValueNotifier<List<HomeCard>>(_defaults());
  static List<HomeCard> _defaults() => [for (final k in ['temperature', 'humidity', 'co2', 'pm2_5']) HomeCard(k)];

  static Future<void> load() async {
    final raw = (await SharedPreferences.getInstance()).getString('home_cards');
    if (raw == null) return;
    try {
      cards.value = [
        for (final e in jsonDecode(raw) as List) HomeCard('${(e as Map)['k']}', '${e['v'] ?? 'gauge'}'),
      ];
    } catch (_) {}
  }

  static Future<void> _save(List<HomeCard> l) async {
    cards.value = List.of(l);
    (await SharedPreferences.getInstance()).setString('home_cards', jsonEncode([for (final c in l) c.toJson()]));
  }

  static Future<void> update(int i, {String? key, String? view}) async {
    final l = List.of(cards.value);
    if (key != null) l[i].key = key;
    if (view != null) l[i].view = view;
    await _save(l);
  }

  static Future<void> move(int i, int d) async {
    final l = List.of(cards.value);
    final j = i + d;
    if (j < 0 || j >= l.length) return;
    final t = l[i];
    l[i] = l[j];
    l[j] = t;
    await _save(l);
  }

  static Future<void> remove(int i) async => _save(List.of(cards.value)..removeAt(i));
  static Future<void> add(String key, [String view = 'gauge']) async => _save([...cards.value, HomeCard(key, view)]);
  static Future<void> reset() async => _save(_defaults());
}
