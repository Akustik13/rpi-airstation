import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import '../services/app_mode.dart';
import '../services/home_layout.dart';
import '../services/tag_store.dart';
import '../services/update_check.dart';
import 'about_page.dart';
import 'account_page.dart';
import 'all_settings_page.dart';
import 'app_settings.dart';
import 'chart.dart';
import 'cloud_link_page.dart';
import 'common.dart';
import 'diag_page.dart';
import 'frame_overlay_page.dart';
import 'gauge.dart';
import 'home_layouts.dart';
import 'home_order_page.dart';
import 'home_page.dart' show ScheduleTab;
import 'pair_scan_page.dart';
import 'screens.dart';
import 'sensor_help_page.dart';
import 'tags_pages.dart';
import 'tags_ui.dart';
import 'whereabouts_page.dart';
import 'updates_page.dart';
import 'widgets_page.dart';
import 'wifi_page.dart';

/// Налаштування: короткий список розділів, у кожному — лише своє.
/// «Як це виглядатиме на станції» — у розділах «Вигляд» та «Екрани» з мініатюрами.
/// Рівень меню в додатку: просте (основне для всіх) або розширене (усе).
final menuAdvanced = ValueNotifier<bool>(false);
Future<void> loadMenuLevel() async =>
    menuAdvanced.value = (await SharedPreferences.getInstance()).getBool('menu_advanced') ?? false;
Future<void> setMenuLevel(bool adv) async {
  menuAdvanced.value = adv;
  (await SharedPreferences.getInstance()).setBool('menu_advanced', adv);
}

class SettingsHome extends StatelessWidget {
  const SettingsHome({super.key, required this.station, this.initial});
  final Station station;

  /// З якої вкладки почати: station | tags | app.
  final String? initial;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: Listenable.merge([menuAdvanced, AppMode.mode, AppMode.frame, AppMode.homeFirst, TagStore.tags, HomeLayout.layout]),
      builder: (context, _) => _build(context, menuAdvanced.value));

  void _push(BuildContext context, String title, Widget Function() body) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: ListenableBuilder(listenable: station, builder: (_, _) => body()),
      ),
    ),
  );

  void _group(BuildContext context, String title, List<String> groups, {List<Widget>? header, bool simple = false}) =>
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) =>
              AllSettingsPage(station: station, groups: groups, title: title, header: header, simpleOnly: simple),
        ),
      );

  /// Три окремі вкладки, гортаються свайпом: Станція (що зберігає станція) · Мітки · Додаток (цей телефон).
  /// Показано лише те, що у вас є: без станції немає «Станції», у режимі «лише станція» — «Міток».
  Widget _build(BuildContext context, bool adv) {
    final tabs = <(String, String, IconData, Widget Function())>[
      if (AppMode.hasStation(station) && !AppMode.tagsOnly(station))
        ('station', 'Станція', Icons.router_outlined, () => _stationTab(context, adv)),
      if (AppMode.mode.value != 'station') ('tags', 'Мітки', Icons.sensors, () => _tagsTab(context)),
      ('app', 'Додаток', Icons.smartphone, () => _appTab(context, adv)),
    ];
    final i = tabs.indexWhere((t) => t.$1 == initial);
    return DefaultTabController(
      key: ValueKey(tabs.map((t) => t.$1).join(',')),
      length: tabs.length,
      initialIndex: i < 0 ? 0 : i,
      child: Column(
        children: [
          TabBar(
            tabs: [
              for (final t in tabs)
                Tab(
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(t.$3, size: 18),
                    const SizedBox(width: 6),
                    Flexible(child: Text(t.$2, overflow: TextOverflow.ellipsis)),
                  ]),
                ),
            ],
          ),
          Expanded(child: TabBarView(children: [for (final t in tabs) t.$4()])),
        ],
      ),
    );
  }

  Widget _list(List<Widget> children) =>
      ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: children);

  /// Розділ: заголовок і картка з рядками (іконка, назва, підпис, дія).
  List<Widget> _section(String title, List<(IconData, String, String, VoidCallback)> items,
          {List<Widget> top = const []}) =>
      [
        SectionTitle(title),
        Card(
          child: Column(
            children: [
              ...top,
              for (final (i, t) in items.indexed) ...[
                if (i > 0 || top.isNotEmpty) const Divider(height: 1, indent: 56),
                ListTile(
                  leading: Icon(t.$1, color: kAccent),
                  title: Text(t.$2),
                  subtitle: Text(
                    t.$3,
                    style: const TextStyle(color: kMuted, fontSize: 12),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: t.$4,
                ),
              ],
            ],
          ),
        ),
      ];

  // ── Станція: усе, що зберігається на станції й змінює її екран ──
  Widget _stationTab(BuildContext context, bool adv) {
    final s = station.settings;
    final car = station.carousel;
    final hidden = station.allScreenIds.length - car.length;
    final styleName = switch (s['gauge_style']) {
      'needle' => 'стрілка',
      'arc' => 'дуга',
      _ => 'скан',
    };
    void go(Widget Function() page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page()));
    final start = s['start_mode'];
    return _list([
      const SizedBox(height: 8),
      SegmentedButton<bool>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('Просте меню')),
          ButtonSegment(value: true, label: Text('Розширене')),
        ],
        selected: {adv},
        onSelectionChanged: (v) => setMenuLevel(v.first),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
        child: Text(
          adv ? 'Усі налаштування станції.' : 'Лише головне. Рідкісне — у «Розширене».',
          style: const TextStyle(color: kMuted, fontSize: 12),
        ),
      ),
      ..._section('Екран і вигляд', [
        (
          Icons.palette_outlined,
          'Вигляд',
          'Шкали: $styleName · графіки й бокси з попереднім переглядом',
          () => _push(context, 'Вигляд на станції', () => LookPage(station: station, advanced: adv)),
        ),
        if (adv)
          (
            Icons.view_carousel_outlined,
            'Екрани',
            '${car.length} в автопрокрутці${hidden > 0 ? ' · $hidden прихованих' : ''} · увімкнути, порядок',
            () => _push(context, 'Екрани станції', () => ScreensPage(station: station)),
          ),
        (
          Icons.brightness_6_outlined,
          'Яскравість і розклад',
          switch (s['bright_mode']) {
                'schedule' => 'за розкладом',
                'daynight' => 'день/ніч',
                _ => 'постійна',
              } +
              (s['screen_off'] == '1' ? ' · вимикається ${s['screen_off_from']}–${s['screen_off_to']}' : ''),
          () => _push(context, 'Яскравість і розклад', () => ScheduleTab(station: station)),
        ),
      ]),
      ..._section('Дані', [
        (
          Icons.place_outlined,
          'Місце, погода, одиниці',
          [
            s['loc_name'],
            (s['pressure_unit'] ?? 'hpa').toLowerCase() == 'mmhg' ? 'мм рт. ст.' : 'гПа',
          ].where((e) => e != null && e.isNotEmpty).join(' · '),
          () => _group(context, 'Місце, погода, одиниці', ['Головні', 'Погода'], simple: !adv),
        ),
        if (adv)
          (
            Icons.speed,
            'Барометр',
            'Шкала ${s['gauge_p_mode'] == 'manual' ? 'вручну' : 'авто'} · хід тиску за ${switch (s['gauge_p_span']) {
              '1' => '1 год',
              '48' => '2 доби',
              _ => 'добу',
            }}',
            () => _group(context, 'Барометр', ['Барометр']),
          ),
      ]),
      if (AppMode.showFrame(station))
        ..._section(
          'Фоторамка',
          [
            (Icons.photo_outlined, 'Що показувати на рамці', frameSummary(s), () => go(() => FrameOverlayPage(station: station))),
            if (adv)
              (
                Icons.tune,
                'Усі налаштування рамки',
                'Кожен параметр окремо',
                () => _group(context, 'Фоторамка', ['Фоторамка'], simple: false),
              ),
          ],
          top: [
            if (start != null)
              SwitchListTile(
                secondary: const Icon(Icons.play_circle_outline, color: kAccent),
                title: const Text('Після запуску — фоторамка'),
                subtitle: const Text(
                  'Інакше станція стартує з екрана даних',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
                value: start == 'photo',
                onChanged: (v) => station.saveSettings({'start_mode': v ? 'photo' : 'station'}),
              ),
          ],
        ),
      ..._section('Зв\'язок', [
        (
          Icons.wifi,
          'Wi-Fi станції',
          'Підключити станцію до нової мережі (по Bluetooth)',
          () => go(() => WifiPage(station: station)),
        ),
        if (adv)
          (
            Icons.bluetooth,
            'Bluetooth, хмара, PIN',
            '${s['ble_name'] ?? 'AirStation'} · хмара ${s['cloud_enabled'] == '1' ? 'увімкнена' : 'вимкнена'}',
            () =>
                _group(context, 'Bluetooth, хмара, PIN', ['Bluetooth', 'Хмара'], header: [_LocalPin(station: station)]),
          ),
      ]),
      ..._section('Система', [
        (
          Icons.system_update_alt,
          'Оновлення й система',
          'Оновити станцію, сенсори, перезавантаження',
          () => _group(context, 'Система', ['Сенсори', 'Система'], simple: !adv),
        ),
        if (adv)
          (
            Icons.health_and_safety_outlined,
            'Діагностика',
            'Самоперевірка Bluetooth і хмари на станції',
            () => go(() => DiagPage(station: station)),
          ),
        if (adv)
          (
            Icons.list_alt,
            'Усі налаштування одним списком',
            'Пошук будь-якого параметра станції',
            () => go(() => AllSettingsPage(station: station)),
          ),
      ]),
    ]);
  }

  // ── Мітки: що на Головній, кімнати, пошук нових, налаштування самих міток ──
  Widget _tagsTab(BuildContext context) {
    final views = TagStore.views(station, includeHidden: true);
    final ext = views.where((v) => v.station).length;
    final hiddenN = views.where((v) => v.meta.hidden).length;
    final rooms = TagStore.groups().where((g) => g.isNotEmpty).length;
    final has = AppMode.hasStation(station) && !AppMode.tagsOnly(station);
    return _list([
      const SizedBox(height: 8),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            const Icon(Icons.sensors, size: 30, color: kAccent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(views.isEmpty ? 'Ще немає міток' : tagsCount(views.length),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                Text(
                  views.isEmpty
                      ? 'Мітка — маленький датчик на батарейці: у кімнаті, надворі, в теплиці.'
                      : [
                          if (rooms > 0) 'кімнат: $rooms',
                          if (ext > 0) 'станція збирає: $ext',
                          if (hiddenN > 0) 'схованих: $hiddenN',
                        ].join(' · '),
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
              ]),
            ),
          ]),
        ),
      ),
      if (views.isNotEmpty)
        ..._section(
          'На Головній',
          [
            (Icons.swap_vert, 'Порядок і кімнати', 'Перетягнути, кімнати, сховати з Головної', () => openTagsManage(context, station)),
            (Icons.grid_view, 'Усі мітки', 'Разом зі схованими', () => openTagsAll(context, station)),
          ],
          top: [
            if (has)
              SwitchListTile(
                secondary: const Icon(Icons.vertical_align_top, color: kAccent),
                title: const Text('Мітки вище за станцію'),
                subtitle: const Text('Першими на Головній', style: TextStyle(color: kMuted, fontSize: 12)),
                value: AppMode.homeFirst.value == 'tags',
                onChanged: (v) => AppMode.setHomeFirst(v ? 'tags' : 'station'),
              ),
          ],
        ),
      ..._section('Додати й налаштувати', [
        (
          Icons.place_outlined,
          'Де стоять мітки',
          'Кімната, надворі чи брелок · чи на зв\'язку',
          () => showTagsSetup(context, station),
        ),
        (
          Icons.bluetooth_searching,
          'Шукати нові мітки',
          has ? 'Станція знайде мітку поруч і прив\'яже її' : 'Телефон слухає ефір — додати на Головну',
          () => openTagsSearch(context, station),
        ),
        (
          Icons.settings_input_antenna,
          'Датчики міток',
          '${has ? 'Прив\'язка до станції · ' : ''}як часто міряти, потужність, батарея',
          () => openTagSettings(context, station, null),
        ),
        (
          Icons.my_location,
          'Де я: мікроклімат людини',
          'Брелок, спальня, станція → щоденник бере повітря там, де ви',
          () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WhereaboutsPage(station: station))),
        ),
        (
          Icons.help_outline,
          'Які бувають датчики',
          'Що вимірює кожен сенсор, що вміють мітка і станція, скільки протримає батарея',
          () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SensorHelpPage())),
        ),
      ]),
      if (views.isNotEmpty) ...[
        const SectionTitle('Мітки'),
        Card(
          child: Column(children: [
            for (final (i, v) in views.indexed) ...[
              if (i > 0) const Divider(height: 1, indent: 56),
              ListTile(
                leading: Icon(v.carry ? Icons.key_outlined : roomIcon(v.group), color: v.meta.hidden ? kMuted : kAccent),
                title: Text(v.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  [
                    placeText(v),
                    if (v.link != 'ok' || v.stationLost) v.linkText,
                    v.shown.map((k) => fmtParam(k, v.values[k])).join(' · '),
                    if (v.meta.hidden) 'схована',
                  ].where((e) => e.isNotEmpty).join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => openTag(context, station, v.mac),
              ),
            ],
          ]),
        ),
      ],
    ]);
  }

  // ── Додаток: цей телефон — режим, сповіщення, віджети, акаунт, підключення, оновлення ──
  Widget _appTab(BuildContext context, bool adv) {
    void go(Widget Function() page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page()));
    return _list([
      ..._section('Головна і режим роботи', [
        (
          HomeLayout.icons[HomeLayout.layout.value] ?? Icons.view_quilt_outlined,
          'Вигляд Головної: ${HomeLayout.names[HomeLayout.layout.value] ?? 'Огляд'}',
          'Огляд, плитки, список чи великі цифри — гортайте прев\'ю і вибирайте',
          () => go(() => HomeLookPage(station: station)),
        ),
        (
          Icons.swap_vert,
          'Картки Головної',
          'Порядок карток і які з них показувати',
          () => showHomeOrderEditor(context),
        ),
        (
          Icons.dashboard_customize_outlined,
          'Режим: ${AppMode.names[AppMode.mode.value] ?? 'Авто'}',
          'Зараз: ${AppMode.summary(station)}',
          () => go(() => AppModePage(station: station)),
        ),
      ]),
      ..._section('Цей телефон', [
        (
          Icons.notifications_outlined,
          'Сповіщення й фон',
          'Пороги CO₂ і пилу, автопідключення, Bluetooth у фоні',
          () => _push(
            context,
            'Цей телефон',
            () => ListView(padding: const EdgeInsets.all(16), children: const [AppSettingsCard()]),
          ),
        ),
        (
          Icons.widgets_outlined,
          'Віджети',
          'Як додати на екран, що показувати, графіки',
          () => go(() => WidgetsPage(station: station)),
        ),
      ]),
      ..._section('Акаунт і зв\'язок', [
        (
          Icons.people_outline,
          'Люди і акаунт',
          'Ваш email, хто ще має доступ, запросити людину',
          () => go(() => AccountPage(station: station)),
        ),
        (
          Icons.link,
          'Підключення',
          'QR зі станції, через інтернет, відключитися',
          () => go(() => _ConnectionsPage(station: station, advanced: adv)),
        ),
      ]),
      ..._section('Про додаток', [
        (
          Icons.system_update_alt,
          'Оновлення',
          'Додаток, сервер і станція — перевірити й оновити',
          () => go(() => UpdatesPage(station: station)),
        ),
        (
          Icons.info_outline,
          'Про додаток і довідка',
          'Версія ${Updater.version.isEmpty ? '' : '${Updater.version} (${Updater.build}) · '}як користуватися',
          () => go(() => const AboutPage()),
        ),
      ]),
    ]);
  }
}

/// «1 мітка», «3 мітки», «5 міток».
String tagsCount(int n) {
  final d = n % 10, h = n % 100;
  final w = d == 1 && h != 11 ? 'мітка' : (d >= 2 && d <= 4 && (h < 12 || h > 14) ? 'мітки' : 'міток');
  return '$n $w';
}

/// Підключення: QR, інтернет, відключитися (раніше — три кнопки внизу налаштувань).
class _ConnectionsPage extends StatelessWidget {
  const _ConnectionsPage({required this.station, required this.advanced});
  final Station station;
  final bool advanced;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Підключення')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: ListTile(
            leading: Icon(station.connected ? Icons.link : Icons.link_off, color: station.connected ? kGood : kMuted),
            title: Text(station.connected ? 'Підключено: ${station.label}' : 'Не підключено'),
          ),
        ),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.qr_code_scanner, color: kAccent),
                title: const Text('Підключити по QR зі станції'),
                subtitle: const Text('Меню станції → Додаток', style: TextStyle(color: kMuted, fontSize: 12)),
                onTap: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => PairScanPage(station: station))),
              ),
              const Divider(height: 1, indent: 56),
              ListTile(
                leading: const Icon(Icons.cloud_upload_outlined, color: kAccent),
                title: const Text('Підключення через інтернет'),
                subtitle: const Text(
                  'Пароль сервера — і станція доступна звідусіль',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
                onTap: () =>
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => CloudLinkPage(station: station))),
              ),
            ],
          ),
        ),
        if (advanced) _LocalPin(station: station),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () {
            Navigator.of(context).popUntil((r) => r.isFirst);
            station.disconnect();
          },
          icon: const Icon(Icons.logout),
          label: const Text('Відключитися від станції'),
        ),
      ],
    ),
  );
}

class _LocalPin extends StatelessWidget {
  const _LocalPin({required this.station});
  final Station station;
  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: const Icon(Icons.phone_android),
      title: const Text('PIN, який пам\'ятає цей телефон'),
      subtitle: Text(station.pin == null ? 'не задано' : 'задано', style: const TextStyle(color: kMuted)),
      onTap: () async {
        final c = TextEditingController();
        final v = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('PIN для цього телефона'),
            content: TextField(controller: c, obscureText: true, keyboardType: TextInputType.number, autofocus: true),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
              FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Зберегти')),
            ],
          ),
        );
        if (v == null) return;
        final p = await SharedPreferences.getInstance();
        await p.setString('pin', v);
        station.pin = v.isEmpty ? null : v;
        if (v.isNotEmpty) await station.request('auth', {'pin': v}).catchError((_) => <String, dynamic>{});
      },
    ),
  );
}

// ─────────────────────────────── Вигляд ───────────────────────────────

const _sensOpts = [
  ['co2', 'CO₂'],
  ['voc_index', 'VOC'],
  ['nox_index', 'NOx'],
  ['pm2_5', 'PM2.5'],
  ['pm10', 'PM10'],
  ['temperature', 'Температура'],
  ['humidity', 'Вологість'],
  ['pressure', 'Тиск'],
  ['aqi', 'AQI'],
];

/// Вигляд на станції: кожен вибір — картка з мініатюрою на справжніх даних.
class LookPage extends StatefulWidget {
  const LookPage({super.key, required this.station, this.advanced = true});
  final Station station;

  /// false — лише шкали й великий графік; бокси та клімат — у розширеному меню.
  final bool advanced;
  @override
  State<LookPage> createState() => _LookPageState();
}

class _LookPageState extends State<LookPage> {
  bool _show = true;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) setState(() => _show = p.getBool('look_show') ?? true);
    });
  }

  Future<void> _save(String key, String v, {String screen = 'air'}) async {
    final st = widget.station;
    await st.saveSettings({key: v});
    if (_show && st.screens.contains(screen) && st.state?['screen'] != screen) {
      await st.command('screen', {'to': screen});
    }
    st.shots.remove(screen);
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final s = st.settings;
    final metricStyle = s['metric_style'] ?? 'bars';
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Card(
          child: SwitchListTile(
            secondary: const Icon(Icons.visibility_outlined, color: kAccent),
            title: const Text('Показувати зміни на станції'),
            subtitle: const Text(
              'Станція сама перейде на екран, де видно зміну',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
            value: _show,
            onChanged: (v) async {
              setState(() => _show = v);
              (await SharedPreferences.getInstance()).setBool('look_show', v);
            },
          ),
        ),
        const SectionTitle('Шкали (стрілочні індикатори)'),
        _Chooser(
          station: st,
          value: const {'needle', 'arc'}.contains(s['gauge_style']) ? s['gauge_style']! : 'scan',
          options: const [
            ['scan', 'Скан'],
            ['needle', 'Стрілка'],
            ['arc', 'Дуга'],
          ],
          preview: (v) => _Preview(station: st, metric: 'pressure', kind: 'gauge', gaugeStyle: v),
          onPick: (v) => _save('gauge_style', v),
          height: 128,
        ),
        const SectionTitle('Великий графік (екран «Повітря»)'),
        _MetricPick(value: s['main_graph'] ?? 'co2', onPick: (v) => _save('main_graph', v)),
        _Chooser(
          station: st,
          value: s['main_graph_style'] ?? 'bars',
          options: const [
            ['bars', 'Гістограма'],
            ['line', 'Графік'],
            ['gauge', 'Стрілка'],
          ],
          preview: (v) => _Preview(station: st, metric: s['main_graph'] ?? 'co2', kind: v),
          onPick: (v) => _save('main_graph_style', v),
        ),
        if (!widget.advanced)
          const Padding(
            padding: EdgeInsets.only(top: 14),
            child: Text(
              'Бокси й клімат налаштовуються в розширеному меню.',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
          ),
        if (widget.advanced)
          for (final n in [1, 2, 3]) ...[
            SectionTitle('Бокс $n'),
            _MetricPick(
              value: s['box$n'] ?? const ['co2', 'voc_index', 'nox_index'][n - 1],
              onPick: (v) => _save('box$n', v),
            ),
            _Chooser(
              station: st,
              value: s['box${n}_style'] ?? '',
              options: const [
                ['', 'Типово'],
                ['bars', 'Стовпчики'],
                ['line', 'Графік'],
                ['gauge', 'Стрілка'],
                ['gradient', 'Градієнт'],
              ],
              preview: (v) => _Preview(
                station: st,
                metric: s['box$n'] ?? const ['co2', 'voc_index', 'nox_index'][n - 1],
                kind: v.isEmpty ? metricStyle : v,
              ),
              onPick: (v) => _save('box${n}_style', v),
            ),
          ],
        if (widget.advanced) const SectionTitle('Клімат: температура, вологість, тиск'),
        if (widget.advanced)
          for (final (k, key, title) in const [
            ('env_t_style', 'temperature', 'Температура'),
            ('env_h_style', 'humidity', 'Вологість'),
            ('env_p_style', 'pressure', 'Тиск'),
          ]) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 0, 4),
              child: Text(title, style: const TextStyle(color: kMuted)),
            ),
            _Chooser(
              station: st,
              value: s[k] ?? (k == 'env_p_style' ? 'gauge' : 'line'),
              options: const [
                ['line', 'Графік'],
                ['bars', 'Стовпчики'],
                ['gauge', 'Стрілка'],
                ['none', 'Лише число'],
              ],
              preview: (v) => _Preview(station: st, metric: key, kind: v),
              onPick: (v) => _save(k, v),
              height: 92,
            ),
          ],
      ],
    );
  }
}

class _MetricPick extends StatelessWidget {
  const _MetricPick({required this.value, required this.onPick});
  final String value;
  final ValueChanged<String> onPick;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final o in _sensOpts)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(label: Text(o[1]), selected: o[0] == value, onSelected: (_) => onPick(o[0])),
            ),
        ],
      ),
    ),
  );
}

/// Ряд карток-варіантів з мініатюрою; вибраний — підсвічений.
class _Chooser extends StatelessWidget {
  const _Chooser({
    required this.station,
    required this.value,
    required this.options,
    required this.preview,
    required this.onPick,
    this.height = 104,
  });
  final Station station;
  final String value;
  final List<List<String>> options;
  final Widget Function(String v) preview;
  final ValueChanged<String> onPick;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height + 30,
    child: ListView(
      scrollDirection: Axis.horizontal,
      children: [
        for (final o in options)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => onPick(o[0]),
              child: Container(
                width: height * 1.15,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: kCard,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: o[0] == value ? kAccent : const Color(0xFF243049),
                    width: o[0] == value ? 2 : 1,
                  ),
                ),
                child: Column(
                  children: [
                    Expanded(child: IgnorePointer(child: preview(o[0]))),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (o[0] == value) const Icon(Icons.check_circle, size: 14, color: kAccent),
                        if (o[0] == value) const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            o[1],
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: o[0] == value ? kAccent : kMuted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// Мініатюра того, як показник виглядатиме у вибраному стилі (на справжніх даних).
class _Preview extends StatelessWidget {
  const _Preview({required this.station, required this.metric, required this.kind, this.gaugeStyle});
  final Station station;
  final String metric;
  final String kind; // bars | line | gauge | gradient | none
  final String? gaugeStyle;

  @override
  Widget build(BuildContext context) {
    final m = metricByKey(metric) ?? metrics.first;
    final v = ((station.state?['sensors'] as Map?)?[metric] as num?)?.toDouble();
    final day = (station.day[metric] ?? []).map((p) => p[1]).toList();
    final sp = station.sparks[metric] ?? const <double>[];
    final series = day.length > 3 ? day : sp;
    switch (kind) {
      case 'gauge':
        return ArcGauge(
          m: m,
          value: v,
          history: sp,
          style: gaugeStyleOf(gaugeStyle ?? station.settings['gauge_style']),
          ranges: station.scanRanges(metric),
          band: metric == 'pressure' ? station.pressureBand : null,
        );
      case 'line':
        return Column(
          children: [
            _num(m, v),
            Expanded(child: series.length > 1 ? Sparkline(series, color: m.line) : const SizedBox()),
          ],
        );
      case 'bars':
        return Column(
          children: [
            _num(m, v),
            Expanded(
              child: MiniBars(values: series.length > 24 ? series.sublist(series.length - 24) : series, metric: metric),
            ),
          ],
        );
      case 'gradient':
        final lo = m.scale?[0] ?? (series.isEmpty ? 0 : series.reduce(min));
        final hi = m.scale?[1] ?? (series.isEmpty ? 1 : series.reduce(max));
        final f = v == null || hi <= lo ? 0.0 : ((v - lo) / (hi - lo)).clamp(0.0, 1.0);
        return Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _num(m, v),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, c) {
                return SizedBox(
                  height: 14,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        top: 3,
                        bottom: 3,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(4),
                            gradient: const LinearGradient(colors: [kGood, kWarn, Color(0xFFFB923C), kBad]),
                          ),
                        ),
                      ),
                      Positioned(
                        left: f * (c.maxWidth - 4),
                        top: 0,
                        bottom: 0,
                        child: Container(
                          width: 4,
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(2)),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        );
      default:
        return Center(child: _num(m, v, big: true));
    }
  }

  Widget _num(Metric m, double? v, {bool big = false}) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: m.fmt(v),
            style: TextStyle(fontSize: big ? 26 : 15, fontWeight: FontWeight.w700),
          ),
          TextSpan(
            text: ' ${m.unit}',
            style: const TextStyle(fontSize: 10, color: kMuted),
          ),
        ],
      ),
    ),
  );
}

/// Стовпчики значень, кольори — норма/увага/погано.
class MiniBars extends StatelessWidget {
  const MiniBars({super.key, required this.values, required this.metric, this.gap = 1.5});
  final List<double> values;
  final String metric;
  final double gap;
  @override
  Widget build(BuildContext context) => CustomPaint(painter: _BarsPainter(values, metric, gap), size: Size.infinite);
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.v, this.key, this.gap);
  final List<double> v;
  final String key;
  final double gap;
  @override
  void paint(Canvas canvas, Size size) {
    if (v.isEmpty) return;
    final m = metricByKey(key);
    var lo = v.reduce(min), hi = v.reduce(max);
    if (m?.zones != null) lo = min(lo, m!.scale?[0] ?? 0);
    final pad = (hi - lo) * 0.15 + (m?.digits == 0 ? 1 : 0.2);
    lo -= pad;
    final w = size.width / v.length;
    for (var i = 0; i < v.length; i++) {
      final f = ((v[i] - lo) / max(hi - lo, 1e-6)).clamp(0.06, 1.0);
      final h = size.height * f;
      final lv = normLevel(key, v[i]) ?? 0;
      final col = key == 'pressure' ? kAccent : normColors[lv];
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * w + gap / 2, size.height - h, max(1, w - gap), h),
          const Radius.circular(2),
        ),
        Paint()..color = col.withValues(alpha: i == v.length - 1 ? 1 : 0.8),
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter o) => o.v != v || o.key != key;
}

// ─────────────────────────────── Екрани ───────────────────────────────

/// Усі екрани станції (з прихованими): мініатюра, увімкнути/сховати, порядок, показати зараз.
class ScreensPage extends StatefulWidget {
  const ScreensPage({super.key, required this.station});
  final Station station;
  @override
  State<ScreensPage> createState() => _ScreensPageState();
}

class _ScreensPageState extends State<ScreensPage> {
  @override
  void initState() {
    super.initState();
    widget.station.refreshAll().catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final car = st.carousel;
    final ids = st.allScreenIds;
    final cur = st.state?['screen']?.toString();
    final def = st.settings['screen_id'];
    final noAll = st.screensAll.isEmpty;
    Future<void> move(String id, int d) async {
      final l = List.of(car);
      final i = l.indexOf(id), j = i + d;
      if (i < 0 || j < 0 || j >= l.length) return;
      l[i] = l[j];
      l[j] = id;
      await st.setCarousel(l);
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Text(
          'Увімкнені екрани йдуть в автопрокрутці в цьому порядку. Вимкнені — приховані, '
          'але їх завжди можна показати кнопкою «Показати».'
          '${noAll ? '\nСтанція ще не повідомляє приховані екрани — оновіть її, щоб побачити всі.' : ''}',
          style: const TextStyle(color: kMuted, fontSize: 12),
        ),
        const SizedBox(height: 10),
        for (final id in ids)
          _ScreenCard(
            station: st,
            id: id,
            name: _nameOf(st, id),
            on: car.contains(id),
            current: id == cur,
            isDefault: id == def,
            first: car.indexOf(id) == 0,
            last: car.indexOf(id) == car.length - 1,
            onToggle: (v) {
              if (!v && car.length <= 1) return;
              st.setCarousel(v ? [...car, id] : car.where((e) => e != id).toList());
            },
            onUp: () => move(id, -1),
            onDown: () => move(id, 1),
            onShow: () => st.command('screen', {'to': id}),
            onDefault: () => st.saveSettings({'screen_id': id}),
          ),
      ],
    );
  }

  static String _nameOf(Station st, String id) {
    for (final e in st.screensAll) {
      if ('${e['id']}' == id && e['name'] != null && '${e['name']}' != id) return '${e['name']}';
    }
    return screenName(id);
  }
}

class _ScreenCard extends StatefulWidget {
  const _ScreenCard({
    required this.station,
    required this.id,
    required this.name,
    required this.on,
    required this.current,
    required this.isDefault,
    required this.first,
    required this.last,
    required this.onToggle,
    required this.onUp,
    required this.onDown,
    required this.onShow,
    required this.onDefault,
  });
  final Station station;
  final String id, name;
  final bool on, current, isDefault, first, last;
  final ValueChanged<bool> onToggle;
  final VoidCallback onUp, onDown, onShow, onDefault;
  @override
  State<_ScreenCard> createState() => _ScreenCardState();
}

class _ScreenCardState extends State<_ScreenCard> {
  @override
  void initState() {
    super.initState();
    widget.station.screenShot(widget.id);
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final img = st.shots[widget.id];
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (img != null)
                  Image.memory(img, fit: BoxFit.cover, gaplessPlayback: true)
                else
                  Container(
                    color: const Color(0xFF0E1626),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          widget.id.contains('astro')
                              ? Icons.nightlight_outlined
                              : (widget.id.startsWith('wx') ? Icons.cloud_outlined : Icons.air),
                          size: 36,
                          color: kMuted,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          st.shotsUnsupported
                              ? 'Мініатюри з\'являться після оновлення станції'
                              : 'Завантаження мініатюри…',
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                if (!widget.on) Container(color: const Color(0x99000000)),
                Positioned(
                  left: 8,
                  top: 8,
                  child: Wrap(
                    spacing: 6,
                    children: [
                      if (widget.current) const _Tag('зараз на екрані', kAccent),
                      if (widget.isDefault) const _Tag('стартовий', kGood),
                      if (!widget.on) const _Tag('прихований', kMuted),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.name,
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (widget.on) ...[
                  IconButton(
                    tooltip: 'Вище',
                    onPressed: widget.first ? null : widget.onUp,
                    icon: const Icon(Icons.arrow_upward),
                  ),
                  IconButton(
                    tooltip: 'Нижче',
                    onPressed: widget.last ? null : widget.onDown,
                    icon: const Icon(Icons.arrow_downward),
                  ),
                ],
                Switch(value: widget.on, onChanged: widget.onToggle),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: widget.onShow,
                  icon: const Icon(Icons.cast, size: 18),
                  label: const Text('Показати'),
                ),
                if (!widget.isDefault)
                  TextButton.icon(
                    onPressed: widget.onDefault,
                    icon: const Icon(Icons.home_outlined, size: 18),
                    label: const Text('Зробити стартовим'),
                  ),
                if (img != null)
                  TextButton.icon(
                    onPressed: () => st.screenShot(widget.id, force: true),
                    icon: const Icon(Icons.refresh, size: 18),
                    label: const Text('Оновити'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.text, this.color);
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.85), borderRadius: BorderRadius.circular(10)),
    child: Text(
      text,
      style: const TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.w700),
    ),
  );
}
