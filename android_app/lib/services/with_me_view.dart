import '../ui/common.dart' show normLevel;
import 'rooms.dart';
import 'with_me.dart';

/// Висновок про повітря біля брелока: рівень 0…2, слова, звідки (ключ показника) і значення.
typedef WithMeAir = ({int level, String text, String key, num v});

/// Що показати «Зі мною» у віджетах і на Головній: дані брелока, головні числа й висновок про повітря.
/// Не вдома — те, що чує телефон (з його оцінкою якості повітря); удома — кімната «З собою» (станція там ще й
/// рахує якість), а якщо її давно не чути — телефон.
class WithMeView {
  const WithMeView({
    required this.mac,
    required this.ts,
    required this.vals,
    this.name = '',
    this.iaq,
    this.cal,
    this.estimate = false,
    this.away = false,
  });

  final String mac, name;

  /// Коли брелок чули, с.
  final int ts;
  final Map<String, num> vals;

  /// Якість повітря 0…500 з газового датчика; null — газу немає або датчик ще гріється.
  final int? iaq;

  /// Калібрування якості, % (менше 100 — ще вчиться); null — відкалібровано.
  final int? cal;

  /// Якість оцінив телефон (людина не вдома), а не станція.
  final bool estimate;

  /// Людина не вдома, а брелок чули нещодавно: «Зі мною» показувати першим.
  final bool away;

  bool freshAt(int now) => now - ts <= WithMe.fobFreshS;

  /// Газовий датчик є, але оцінки ще немає (перші пів години).
  bool get warming => iaq == null && cal != null && vals.containsKey('gas_resistance');

  /// Брелок «Зі мною» з того, що чув телефон ([s]), і кімнати «З собою» ([carry]); null — брелока немає.
  static WithMeView? of(WithMeState s, Room? carry, int now) {
    final f = s.fob;
    final away = s.showAt(now);
    final phone = f == null
        ? null
        : WithMeView(
            mac: f.mac,
            name: f.name,
            ts: f.ts,
            vals: f.vals,
            iaq: f.iaq,
            cal: f.cal,
            estimate: f.iaq != null,
            away: away,
          );
    final src = carry == null
        ? null
        : (carry.sources.where((x) => x.id == f?.mac).firstOrNull ?? carry.sources.firstOrNull);
    if (src == null || src.values.isEmpty) return phone;
    final ts = now - (src.age ?? 1 << 30);
    // не вдома — лише телефон: станція брелока не чує, а її давня оцінка повітря не про це місце
    if (phone != null && (s.away || (!src.fresh && f!.ts > ts))) return phone;
    final v = src.values;
    return WithMeView(
      mac: src.id,
      name: src.title,
      ts: ts,
      vals: v,
      iaq: v['iaq']?.round(),
      cal: v['iaq_cal']?.round(),
      away: away,
    );
  }

  /// Найгірше з CO₂, VOC, пилу й якості з газу; null — судити нема чим (лише температура, вологість, тиск).
  /// Клімат брелока не оцінюємо: у кишені чи в сумці він про людину, а не про місце.
  WithMeAir? get air {
    WithMeAir? w;
    void put(int l, String text, String k, num v) {
      if (w == null || l > w!.level) w = (level: l, text: text, key: k, v: v);
    }

    for (final k in const ['co2', 'voc_index', 'pm2_5']) {
      final v = vals[k];
      if (v == null) continue;
      final l = normLevel(k, v) ?? 0;
      put(
        l,
        l == 0
            ? 'Повітря добре'
            : switch (k) {
                'co2' => 'Задушливо · CO₂ ${v.round()}',
                'voc_index' => 'Запахи · VOC ${v.round()}',
                _ => 'Пил · PM2.5 ${v.round()}',
              },
        k,
        v,
      );
    }
    final q = iaq;
    if (q != null && !vals.containsKey('voc_index')) put(iaqLevel(q), airWord(q), 'iaq', q);
    return w;
  }

  static int iaqLevel(num q) => q <= 50 ? 0 : (q <= 150 ? 1 : 2);

  /// Якість повітря словами — шкала як у Bosch BSEC (і [iaqWord] на картці мітки).
  static String airWord(num q) => q <= 50
      ? 'Повітря добре'
      : q <= 100
      ? 'Повітря помірне'
      : q <= 150
      ? 'Повітря гірше норми'
      : q <= 200
      ? 'Повітря погане'
      : q <= 300
      ? 'Повітря дуже погане'
      : 'Повітря шкідливе';
}
