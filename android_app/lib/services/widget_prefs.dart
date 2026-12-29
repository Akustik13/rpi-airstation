import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Налаштування віджетів на домашньому екрані (сторінка «Віджети»).
class WidgetPrefs {
  const WidgetPrefs({
    this.airChart = 'co2',
    this.airBars = true,
    this.wxChart = true,
    this.astroRetro = true,
    this.astroTip = true,
    this.memRotate = 60,
    this.chartStyle = 'bars',
    this.allergyPm = 'pm2_5',
    this.pHist = 24,
    this.diaryRisks = true,
  });

  /// Графік за добу у віджеті «Повітря»: co2 | temperature | humidity | pm2_5 | voc_index | off.
  final String airChart;

  /// Міні-шкали під числами у віджеті «Повітря».
  final bool airBars;

  /// Графік t° на добу у віджеті «Погода».
  final bool wxChart;

  /// Рядки ретроградів і поради у віджеті «Астро».
  final bool astroRetro, astroTip;

  /// «Спогад дня»: як часто саме гортати фото, хв (0 — лише стрілками).
  final int memRotate;

  /// Вигляд графіків у віджетах: bars — стовпчики (як барограф станції), line — крива.
  final String chartStyle;

  bool get bars => chartStyle != 'line';

  /// Яка фракція пилу на графіку віджета «Алергія» (тап по плитці у віджеті теж її міняє).
  final String allergyPm;

  /// Скільки годин минулого показувати на графіках температури й тиску у віджеті «Погода» (далі — прогноз на 2 доби).
  final int pHist;

  /// Віджет «Як ви?»: рядок із ризиками дня («🧲 Магнітна буря · стежте: тиск, головний біль»).
  final bool diaryRisks;

  static const pHists = {6: '6 год', 12: '12 год', 24: 'Доба'};

  static const chartStyles = {'bars': 'Стовпчики', 'line': 'Лінія'};

  static const airCharts = {
    'co2': 'CO₂',
    'temperature': 'Температура',
    'humidity': 'Вологість',
    'pm2_5': 'PM2.5',
    'voc_index': 'VOC',
    'off': 'Без графіка',
  };
  static const rotations = {0: 'Лише стрілками', 15: '15 хв', 60: 'Щогодини', 180: '3 год'};

  WidgetPrefs copyWith({
    String? airChart,
    bool? airBars,
    bool? wxChart,
    bool? astroRetro,
    bool? astroTip,
    int? memRotate,
    String? chartStyle,
    String? allergyPm,
    int? pHist,
    bool? diaryRisks,
  }) => WidgetPrefs(
    airChart: airChart ?? this.airChart,
    airBars: airBars ?? this.airBars,
    wxChart: wxChart ?? this.wxChart,
    astroRetro: astroRetro ?? this.astroRetro,
    astroTip: astroTip ?? this.astroTip,
    memRotate: memRotate ?? this.memRotate,
    chartStyle: chartStyle ?? this.chartStyle,
    allergyPm: allergyPm ?? this.allergyPm,
    pHist: pHist ?? this.pHist,
    diaryRisks: diaryRisks ?? this.diaryRisks,
  );

  static Future<WidgetPrefs> load() async {
    final p = await SharedPreferences.getInstance();
    return WidgetPrefs(
      airChart: p.getString('wp_air_chart') ?? 'co2',
      airBars: p.getBool('wp_air_bars') ?? true,
      wxChart: p.getBool('wp_wx_chart') ?? true,
      astroRetro: p.getBool('wp_astro_retro') ?? true,
      astroTip: p.getBool('wp_astro_tip') ?? true,
      memRotate: p.getInt('wp_mem_rotate') ?? 60,
      chartStyle: p.getString('wp_chart_style') ?? 'bars',
      allergyPm: p.getString('wp_allergy_pm') ?? 'pm2_5',
      pHist: p.getInt('wp_p_hist') ?? 24,
      diaryRisks: p.getBool('wp_diary_risks') ?? true,
    );
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('wp_air_chart', airChart);
    await p.setBool('wp_air_bars', airBars);
    await p.setBool('wp_wx_chart', wxChart);
    await p.setBool('wp_astro_retro', astroRetro);
    await p.setBool('wp_astro_tip', astroTip);
    await p.setInt('wp_mem_rotate', memRotate);
    await p.setString('wp_chart_style', chartStyle);
    await p.setString('wp_allergy_pm', allergyPm);
    await p.setInt('wp_p_hist', pHist);
    await p.setBool('wp_diary_risks', diaryRisks);
    if (kIsWeb) return;
    // те, що читає сам віджет (Kotlin), — у його сховище
    await HomeWidget.saveWidgetData<String>('m_rot', '$memRotate');
    await HomeWidget.saveWidgetData<String>('w_bars', airBars ? '1' : '0');
    await HomeWidget.saveWidgetData<String>('a_sel', allergyPm);
  }
}

/// Тап по віджету: що відкрити в додатку. airstation://morning?i=3 → альбом дня з 4-го фото,
/// airstation://astro → сторінка «Астро», airstation://room?i=2 → 3-тя кімната віджета «Кімнати»,
/// airstation://withme → брелок «Зі мною». Так само приходить тап по сповіщенню фонової служби (MainActivity.kt):
/// airstation://wheremap → карта, airstation://where → «Де я», airstation://link → хто з ким з'єднаний.
typedef WidgetLaunch = ({String page, int index});

WidgetLaunch? decodeWidgetLaunch(Uri u) {
  if (u.scheme != 'airstation') return null;
  return switch (u.host) {
    'morning' => (page: 'morning', index: int.tryParse(u.queryParameters['i'] ?? '') ?? 0),
    'astro' => (page: 'astro', index: 0),
    'allergy' => (page: 'allergy', index: 0),
    'diary' => (page: 'diary', index: 0),
    'room' => (page: 'room', index: int.tryParse(u.queryParameters['i'] ?? '') ?? 0),
    'tags' => (page: 'tags', index: 0),
    'withme' => (page: 'withme', index: 0),
    'where' || 'wheremap' || 'link' => (page: u.host, index: 0),
    _ => null,
  };
}
