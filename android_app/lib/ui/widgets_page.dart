import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart';

import '../services/allergy.dart';
import '../services/astro_loc.dart';
import '../services/diary.dart';
import '../services/home_widget_sync.dart';
import '../services/weather_widget.dart';
import '../services/widget_prefs.dart';
import '../station.dart';
import 'common.dart';
import 'location_picker.dart';
import 'tags_pages.dart';

/// «Віджети»: як додати на домашній екран і що в кожному показувати.
class WidgetsPage extends StatefulWidget {
  const WidgetsPage({super.key, required this.station});
  final Station station;
  @override
  State<WidgetsPage> createState() => _WidgetsPageState();
}

class _WidgetsPageState extends State<WidgetsPage> {
  WidgetPrefs? _p;

  @override
  void initState() {
    super.initState();
    WidgetPrefs.load().then((p) {
      if (mounted) setState(() => _p = p);
    });
  }

  Future<void> _set(WidgetPrefs p) async {
    setState(() => _p = p);
    await p.save();
    if (kIsWeb) return;
    final s = widget.station.state;
    if (s != null) await HomeWidgetSync.push(s, day: widget.station.day.isEmpty ? null : widget.station.day);
    await HomeWidget.updateWidget(qualifiedAndroidName: 'com.akustik13.airstation_app.MemoryWidget');
    await DiaryWidgetSync.push(refreshRisk: true);
  }

  Widget _chips<T>(Map<T, String> opts, T cur, void Function(T) on) => Wrap(
    spacing: 8,
    runSpacing: 6,
    children: [
      for (final e in opts.entries)
        ChoiceChip(label: Text(e.value), selected: cur == e.key, onSelected: (_) => on(e.key)),
    ],
  );

  Widget _card(String emoji, String title, String sub, List<Widget> children) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(emoji, style: const TextStyle(fontSize: 22)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                    Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    ),
  );

  Widget _switch(String t, bool v, void Function(bool) on) =>
      SwitchListTile(contentPadding: EdgeInsets.zero, dense: true, title: Text(t), value: v, onChanged: on);

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return Scaffold(
      appBar: AppBar(title: const Text('Віджети')),
      body: p == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Card(
                  child: ListTile(
                    leading: Icon(Icons.widgets_outlined, color: kAccent),
                    title: Text('Як додати віджет'),
                    subtitle: Text(
                      'Затисніть порожнє місце на домашньому екрані → «Віджети» → AirStation → '
                      'перетягніть потрібний. Розмір можна змінити, затиснувши віджет.',
                    ),
                  ),
                ),
                const SectionTitle('Місце'),
                ValueListenableBuilder<String>(
                  valueListenable: AstroLoc.mode,
                  builder: (_, m, _) => Card(
                    child: ListTile(
                      leading: Icon(switch (m) {
                        'phone' => Icons.smartphone,
                        'manual' => Icons.location_city,
                        _ => Icons.router_outlined,
                      }, color: kAccent),
                      title: FutureBuilder<Place?>(
                        future: AstroLoc.manual(),
                        builder: (_, pl) => Text(switch (m) {
                          'phone' => 'Де зараз телефон',
                          'manual' => pl.data?.name ?? 'Вибране місто',
                          _ => 'Місце станції',
                        }),
                      ),
                      subtitle: const Text(
                        'Погода, пилок, магнітні бурі й схід/захід — для цього місця. Тап — змінити',
                      ),
                      trailing: const Icon(Icons.swap_horiz),
                      onTap: () => showLocationSheet(context, (v) async {
                        await AstroLoc.setMode(v);
                        if (widget.station.connected) {
                          // астро (схід/захід, аврора) — одразу для нового місця
                          await WeatherSync.fetchAstro(
                            widget.station,
                            ask: false,
                          ).then(WeatherSync.rememberAstro).catchError((_) {});
                        }
                        await _set(p);
                      }),
                    ),
                  ),
                ),
                const SectionTitle('Графіки у віджетах'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _chips(WidgetPrefs.chartStyles, p.chartStyle, (v) => _set(p.copyWith(chartStyle: v))),
                        const SizedBox(height: 6),
                        const Text(
                          'Стовпчики: пил і повітря — погодинно, у кольорі зони; тиск — по 3 год, '
                          'бірюзовий росте, помаранчевий падає. Читати зліва направо: пунктир і білий час — «зараз», '
                          'ліворуч (світліше тло) — минуле, праворуч контуром — прогноз.',
                          style: TextStyle(color: kMuted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
                const SectionTitle('Що показувати'),
                _card('🌿', 'Повітря', 'Кільце CO₂, t°, вологість, PM2.5, VOC зі стрілками тренду', [
                  const Text('Графік за добу (з кольоровими зонами)', style: TextStyle(color: kMuted, fontSize: 12)),
                  const SizedBox(height: 6),
                  _chips(WidgetPrefs.airCharts, p.airChart, (v) => _set(p.copyWith(airChart: v))),
                  _switch('Підписи рівня: норма / посередньо / погано', p.airBars, (v) => _set(p.copyWith(airBars: v))),
                ]),
                _card(
                  '⛅',
                  'Погода',
                  'Прогноз для вибраного місця, тиск, схід/захід. Тап по дню — графіки на той день, тап по графіку — знову 2 доби',
                  [
                    _switch('Графік температури на добу', p.wxChart, (v) => _set(p.copyWith(wxChart: v))),
                    const Text(
                      'Температура й тиск: скільки минулого показувати (далі — прогноз на 2 доби)',
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    _chips(WidgetPrefs.pHists, p.pHist, (v) => _set(p.copyWith(pHist: v))),
                  ],
                ),
                _card('🧲', 'Астро · магнітні бурі', 'Kp, прогноз бурі, Місяць. Тап — детальна сторінка', [
                  _switch('Ретроградні планети', p.astroRetro, (v) => _set(p.copyWith(astroRetro: v))),
                  _switch('Порада дня', p.astroTip, (v) => _set(p.copyWith(astroTip: v))),
                ]),
                _card(
                  '🤧',
                  'Пил і алергія',
                  'Пил у кімнаті, якість повітря й пилок надворі, ризик і порада. Тап — деталі',
                  [
                    const Text(
                      'Графік пилу (або тапніть плитку PM у самому віджеті)',
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    _chips(AllergySync.pmKeys, p.allergyPm, (v) => _set(p.copyWith(allergyPm: v))),
                    const SizedBox(height: 6),
                    const Text(
                      'Пилок і якість повітря надворі — з Open-Meteo (CAMS, лише Європа) за координатами станції.',
                      style: TextStyle(color: kMuted, fontSize: 12),
                    ),
                  ],
                ),
                _card('💚', 'Як ви? (самопочуття)', 'Смужки сьогоднішніх оцінок; тап — швидка оцінка смайлами', [
                  _switch('Ризики дня', p.diaryRisks, (v) => _set(p.copyWith(diaryRisks: v))),
                  const Text(
                    'Рядок угорі: що сьогодні може вплинути і на що звернути увагу — напр. «🧲 Магнітна буря · '
                    'стежте: тиск, головний біль». З\'являється лише коли щось є.',
                    style: TextStyle(color: kMuted, fontSize: 12),
                  ),
                ]),
                _card('✨', 'Спогад дня', 'Фото з альбому дня. Стрілки ‹ › гортають, тап відкриває альбом', [
                  const Text('Гортати саме', style: TextStyle(color: kMuted, fontSize: 12)),
                  const SizedBox(height: 6),
                  _chips(WidgetPrefs.rotations, p.memRotate, (v) => _set(p.copyWith(memRotate: v))),
                ]),
                _card('🏠', 'Кімнати', 'Станція й мітки разом: t°, вологість і чи все добре. Тап — кімната', [
                  const Text(
                    'У заголовку найгірша кімната або «Удома все добре», ключик — брелок поруч (зелений) чи ні. '
                    'Стиснутий в один ряд віджет показує лише числа. Замінив віджет «Мітки».',
                    style: TextStyle(color: kMuted, fontSize: 12),
                  ),
                  TextButton.icon(
                    onPressed: () => openTagsManage(context, widget.station),
                    icon: const Icon(Icons.swap_vert),
                    label: const Text('Порядок кімнат'),
                  ),
                ]),
                _card('🛏', 'Одна кімната', 'Маленький 2×2, можна поставити кілька', [
                  const Text(
                    'Кімнату вибирають, коли ставлять віджет. Змінити: затиснути віджет і вибрати налаштування '
                    '(Android 12+) або поставити його знову.',
                    style: TextStyle(color: kMuted, fontSize: 12),
                  ),
                ]),
                const SizedBox(height: 8),
                const Text(
                  'Віджети оновлюються, коли додаток на зв\'язку зі станцією, і у фоні приблизно раз на 15–30 хв '
                  '(так дозволяє Android).',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
              ],
            ),
    );
  }
}
