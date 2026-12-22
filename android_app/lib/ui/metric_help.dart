import 'package:material_ui/material_ui.dart';

import 'common.dart';

/// Пояснення показника простими словами: що це, звідки береться, на що впливає, що робити.
/// Один текст для аркуша «ⓘ» на Головній і сторінки графіка.
///
/// Джерела тверджень: Sensirion «What is Sensirion's VOC Index?»; US EPA Indoor Air Quality (VOC, NO₂, PM,
/// Care for Your Air); ASHRAE Position Document on Indoor Carbon Dioxide (2025); WHO Global Air Quality
/// Guidelines (2021) і Housing and Health Guidelines (2018); Wolkoff 2024 (вологість).
class MetricInfo {
  const MetricInfo({required this.what, required this.from, required this.effect, required this.act, this.more = ''});
  final String what, from, effect, act;

  /// Тонкощі — згорнуті під «Докладніше».
  final String more;
}

const _dustEffect =
    'Подразнює очі, ніс і горло, загострює астму, хвороби легень і серця. Найчутливіші — діти, літні люди й ті, '
    'хто вже має такі хвороби. Шкодить передусім довгий вплив, а короткий сплеск від сковорідки — значно менше.';
const _dustAct =
    'Приберіть джерело, увімкніть витяжку або провітріть. Якщо дим чи смог надворі — навпаки, зачиніть вікна '
    'й увімкніть очищувач із HEPA-фільтром.';

const _info = <String, MetricInfo>{
  'voc_index': MetricInfo(
    what: 'Леткі органічні речовини — випари й запахи в повітрі. Це не концентрація, а порівняння з вашою ж кімнатою '
        'за останню добу: 100 — як зазвичай, більше — запахів додалося.',
    from: 'Готування, прибирання й побутова хімія, парфуми, фарба, клей, нові меблі, алкоголь, самі люди в кімнаті.',
    effect: 'Може подразнювати очі, ніс і горло, викликати головний біль. Залежить від речовини: одні нешкідливі, інші '
        'токсичні, а датчик їх не розрізняє. Високий індекс — привід провітрити, а не ознака отруєння.',
    act: 'Відчиніть вікно на 5–10 хвилин і приберіть джерело запаху. Якщо пахне газом чи хімією — вийдіть на свіже повітря.',
    more: 'Датчик звикає: якщо запах тримається кілька годин, індекс сам повзе до 100, хоча повітря не стало чистішим. '
        'І навпаки, після дуже чистої доби навіть звичайна вечеря дає високе число.',
  ),
  'nox_index': MetricInfo(
    what: 'Оксиди азоту — гази від горіння. Це індекс, а не концентрація: 1 — звичайне повітря, і так має бути майже весь час.',
    from: 'Газова плита чи колонка, гасовий обігрівач, камін, тютюновий дим, вихлоп машин з вулиці.',
    effect: 'Подразнює очі, ніс і дихальні шляхи. Може посилювати астму, а в малих дітей — частішають застуди.',
    act: 'Увімкніть витяжку над плитою або відчиніть вікно. Якщо стрибає щоразу біля плити чи колонки — перевірте тягу.',
    more: 'Чадний газ (CO) цей датчик не вимірює: якщо вдома є газ або піч, потрібен окремий сигналізатор.',
  ),
  'co2': MetricInfo(
    what: 'Вуглекислий газ, який ми видихаємо. Показує, наскільки кімната провітрена: надворі близько 420 ppm.',
    from: 'Люди й тварини в зачиненій кімнаті, газова плита. Найшвидше росте вночі у спальні та коли людей багато.',
    effect: 'Задуха, млявість, іноді головний біль. Сам CO₂ на такому рівні не токсичний, але разом із ним накопичується '
        'все, що ми видихаємо, зокрема віруси.',
    act: 'Відчиніть вікно на 5–10 хвилин, краще навпроти відчинених дверей. На ніч лишіть щілину.',
    more: 'Чи погіршує сам CO₂ увагу при 1000–2000 ppm, дослідження розходяться. Межа для робочих місць — 5000 ppm за зміну.',
  ),
  'aqi': MetricInfo(
    what: 'Індекс пилу, порахований із PM2.5 і PM10, як на станції. CO₂ і запахів (VOC) він не враховує.',
    from: 'Готування, свічки, куріння, прибирання, смог і дим з вулиці.',
    effect: _dustEffect,
    act: _dustAct,
    more: 'Загальна оцінка за найгіршим показником — на Головній: «Індекс якості».',
  ),
  'pm1_0': MetricInfo(
    what: 'Найдрібніші частинки, до 1 мкм.',
    from: 'Дим, свічки, смаження, вихлоп.',
    effect: _dustEffect,
    act: _dustAct,
    more: 'Окремої норми ВООЗ для PM1 немає, орієнтуйтеся на PM2.5.',
  ),
  'pm2_5': MetricInfo(
    what: 'Дрібний пил до 2,5 мкм. Його не видно, він проникає глибоко в легені й частково у кров.',
    from: 'Смаження й підгоріла їжа, свічки, куріння, камін, а також смог і дим з вулиці.',
    effect: _dustEffect,
    act: _dustAct,
    more: 'ВООЗ радить не більше 15 мкг/м³ в середньому за добу і 5 за рік. Станція показує значення зараз, тож '
        'короткий стрибок ще не означає, що добову норму перевищено.',
  ),
  'pm4_0': MetricInfo(
    what: 'Частинки до 4 мкм — проміжний розмір між PM2.5 і PM10.',
    from: 'Готування, дим, піднятий із підлоги пил.',
    effect: _dustEffect,
    act: _dustAct,
    more: 'Окремої норми ВООЗ для PM4 немає, орієнтуйтеся на PM2.5 і PM10.',
  ),
  'pm10': MetricInfo(
    what: 'Пил до 10 мкм: разом із дрібним сюди входить і крупніший побутовий.',
    from: 'Прибирання, килими, шерсть тварин, пилок, ремонт, пил з вулиці.',
    effect: _dustEffect,
    act: '$_dustAct Від побутового пилу допомагає вологе прибирання.',
    more: 'ВООЗ радить не більше 45 мкг/м³ в середньому за добу.',
  ),
  'temperature': MetricInfo(
    what: 'Температура повітря там, де стоїть станція.',
    from: 'Опалення, сонце у вікно, готування, техніка поруч із датчиком.',
    effect: 'У спеці гірше спиться і важче зосередитись; літнім людям і малим дітям вона дається найважче.',
    act: 'Прикрутіть опалення, затініть вікна, провітрюйте вночі та вранці, пийте воду.',
  ),
  'temperature<': MetricInfo(
    what: 'Температура повітря там, де стоїть станція.',
    from: 'Слабке опалення, відчинене вікно, протяг, холодна стіна поруч.',
    effect: 'Холод у домі підвищує тиск і загострює хвороби легень і серця. ВООЗ радить узимку щонайменше 18 °C, '
        'а для дітей і літніх людей — тепліше.',
    act: 'Зачиніть вікно, додайте опалення, перевірте, чи не дме з вікон.',
  ),
  'humidity': MetricInfo(
    what: 'Скільки вологи в повітрі порівняно з найбільшою можливою за цієї температури.',
    from: 'Душ, готування, сушіння білизни, багато рослин, погане провітрювання.',
    effect: 'Довго понад 60 % — ріст плісняви й пилових кліщів, а вони загострюють алергію та астму.',
    act: 'Провітріть коротко й широко, увімкніть витяжку, не сушіть білизну в кімнаті. Допоможе осушувач.',
  ),
  'humidity<': MetricInfo(
    what: 'Скільки вологи в повітрі порівняно з найбільшою можливою за цієї температури.',
    from: 'Найчастіше взимку: холодне повітря з вулиці несе мало вологи, а опалення його нагріває.',
    effect: 'Сохнуть очі, ніс, горло і шкіра, слизова гірше захищає від вірусів.',
    act: 'Увімкніть зволожувач, провітрюйте коротко, не перегрівайте кімнату.',
    more: 'Найкраще 40–60 %. Вище не піднімайте: узимку на холодних вікнах почне збиратися вода.',
  ),
};

/// Пояснення для значення [v]: у температури й вологості «замало» і «забагато» — різні історії.
MetricInfo? metricInfo(String key, [num? v]) {
  final low = switch (key) { 'temperature' => 19, 'humidity' => 30, _ => null };
  return low != null && v != null && v < low ? _info['$key<'] : _info[key];
}

/// Межі словами — з тих самих чисел, що й кольори, щоб текст не розійшовся з оцінкою.
String normText(String key) {
  switch (key) {
    case 'temperature':
      return 'Норма 19–25 °C, увага 16–19 і 25–28 °C, далі — погано.';
    case 'humidity':
      return 'Норма 30–60 %, увага 20–30 і 60–70 %, далі — погано.';
  }
  final m = metricByKey(key);
  final z = m?.zones ?? m?.levels;
  if (m == null || z == null) return '';
  String n(double x) => x == x.roundToDouble() ? '${x.round()}' : '$x';
  final u = m.unit.isEmpty ? '' : ' ${m.unit}';
  return 'Норма до ${n(z[0])}$u, увага ${n(z[0])}–${n(z[1])}, понад ${n(z[1])} — погано.';
}

/// Значок ⓘ біля показника поза нормою.
class MetricInfoButton extends StatelessWidget {
  const MetricInfoButton({super.key, required this.metric, required this.value, this.onChart});
  final Metric metric;
  final num? value;

  /// Відкрити графік з аркуша (null — без кнопки).
  final ValueChanged<String>? onChart;

  @override
  Widget build(BuildContext context) {
    final lv = normLevel(metric.key, value) ?? 0;
    return IconButton(
      onPressed: () => showMetricInfo(context, metric, value, onChart: onChart),
      icon: Icon(Icons.info_outline, size: 18, color: lv == 0 ? kMuted : normColors[lv]),
      tooltip: 'Що це: ${metric.label}',
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      constraints: const BoxConstraints.tightFor(width: 40, height: 36),
    );
  }
}

/// Аркуш «що це»: коротко — чотири пункти, тонкощі й межі — під «Докладніше».
Future<void> showMetricInfo(BuildContext context, Metric m, num? v, {ValueChanged<String>? onChart}) {
  final info = metricInfo(m.key, v);
  if (info == null) return Future.value();
  final lv = normLevel(m.key, v) ?? 0;
  final c = normColors[lv];
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(m.icon, color: m.line),
              const SizedBox(width: 10),
              Expanded(child: Text(m.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
              if (v != null) ...[
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '${m.fmt(v)}${m.unit.isEmpty ? '' : ' ${m.unit}'}',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: c),
                    ),
                    Text(const ['норма', 'увага', 'погано'][lv], style: TextStyle(fontSize: 12, color: c)),
                  ],
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          MetricInfoText(metricKey: m.key, info: info),
          if (onChart != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  onChart(m.key);
                },
                icon: const Icon(Icons.show_chart, size: 18),
                label: const Text('Графік'),
              ),
            ),
        ],
      ),
    ),
  );
}

/// Чотири пункти пояснення; межі й тонкощі розгортаються.
class MetricInfoText extends StatefulWidget {
  const MetricInfoText({super.key, required this.metricKey, required this.info});
  final String metricKey;
  final MetricInfo info;
  @override
  State<MetricInfoText> createState() => _MetricInfoTextState();
}

class _MetricInfoTextState extends State<MetricInfoText> {
  bool _more = false;

  Widget _part(IconData icon, String title, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: kAccent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(color: kMuted, fontSize: 12)),
              const SizedBox(height: 2),
              Text(text, style: const TextStyle(fontSize: 14, height: 1.35)),
            ],
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final i = widget.info;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _part(Icons.help_outline, 'Що це', i.what),
        _part(Icons.place_outlined, 'Звідки береться', i.from),
        _part(Icons.favorite_outline, 'На що впливає', i.effect),
        _part(Icons.check_circle_outline, 'Що зробити', i.act),
        InkWell(
          onTap: () => setState(() => _more = !_more),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Text(_more ? 'Згорнути' : 'Докладніше: норма', style: const TextStyle(color: kAccent)),
                Icon(_more ? Icons.expand_less : Icons.expand_more, color: kAccent),
              ],
            ),
          ),
        ),
        if (_more)
          Text(
            [normText(widget.metricKey), i.more].where((e) => e.isNotEmpty).join('\n\n'),
            style: const TextStyle(color: kMuted, fontSize: 13, height: 1.35),
          ),
      ],
    );
  }
}
