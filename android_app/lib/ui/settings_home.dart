import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../station.dart';
import '../services/app_mode.dart';
import '../services/diary.dart';
import '../services/home_layout.dart';
import '../services/nav_menu.dart';
import '../services/tag_store.dart';
import '../services/update_check.dart';
import 'about_page.dart';
import 'account_page.dart';
import 'albums_page.dart';
import 'all_settings_page.dart';
import 'app_settings.dart';
import 'astro_more.dart' show AstroSettingsPage;
import 'batt_calc_page.dart';
import 'chart.dart';
import 'cloud_link_page.dart';
import 'common.dart';
import 'diag_page.dart';
import 'diary_setup_page.dart';
import 'frame_overlay_page.dart';
import 'gauge.dart';
import 'home_layouts.dart';
import 'home_order_page.dart';
import 'home_page.dart' show ScheduleTab;
import 'nav_menu_page.dart';
import 'notifications_page.dart';
import 'pair_scan_page.dart';
import 'screens.dart';
import 'sensor_help_page.dart';
import 'tags_pages.dart';
import 'tags_ui.dart';
import 'whereabouts_page.dart';
import 'updates_page.dart';
import 'widgets_page.dart';
import 'wifi_page.dart';

/// Рядок налаштувань: відкриває сторінку (стрілка) або перемикач. [words] — додаткові слова для пошуку.
class SetItem {
  const SetItem(this.icon, this.title, this.hint, VoidCallback this.onTap, {this.words = ''})
      : value = null,
        onChanged = null;
  const SetItem.toggle(this.icon, this.title, this.hint, bool this.value, ValueChanged<bool> this.onChanged,
      {this.words = ''})
      : onTap = null;
  final IconData icon;
  final String title, hint, words;
  final VoidCallback? onTap;
  final bool? value;
  final ValueChanged<bool>? onChanged;
}

class SetSection {
  const SetSection(this.title, this.items);
  final String title;
  final List<SetItem> items;
}

/// Налаштування — єдине місце, де щось змінюється. Три вкладки (гортаються свайпом):
/// Станція (що зберігає станція й показує її екран) · Мітки · Додаток (цей телефон).
/// Згори — пошук по всіх пунктах і по кожному окремому параметру станції.
/// Кнопки-шестерні на інших сторінках (Астро, Фото, мітка) ведуть сюди ж, на ті самі сторінки.
class SettingsHome extends StatelessWidget {
  const SettingsHome({super.key, required this.station, this.initial});
  final Station station;

  /// З якої вкладки почати: station | tags | app.
  final String? initial;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: Listenable.merge(
            [AppMode.mode, AppMode.simple, AppMode.frame, AppMode.homeFirst, TagStore.tags, HomeLayout.layout, NavMenu.ids]),
        builder: (context, _) => _build(context),
      );

  void _go(BuildContext context, Widget Function() page) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => page()));

  /// Сторінка з AppBar навколо вмісту, що оновлюється разом зі станцією.
  void _push(BuildContext context, String title, Widget Function() body) => Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(title)),
            body: ListenableBuilder(listenable: station, builder: (_, _) => body()),
          ),
        ),
      );

  /// Параметри станції за ключами (зі схеми станції) — одним списком, у заданому порядку.
  void _keys(BuildContext context, String title, List<String> keys, {List<Widget>? header}) =>
      _go(context, () => AllSettingsPage(station: station, keys: keys, title: title, header: header));

  bool get _hasStation => AppMode.hasStation(station) && !AppMode.tagsOnly(station);

  /// Вкладки: (id, назва, значок, розділи, зверху, знизу). Показано лише те, що у вас є.
  List<(String, String, IconData, List<SetSection>, List<Widget>, List<Widget>)> _tabs(BuildContext context) => [
        if (_hasStation) ('station', 'Станція', Icons.router_outlined, _station(context), const [], const []),
        if (AppMode.mode.value != 'station')
          ('tags', 'Мітки', Icons.sensors, _tags(context), [_tagsSummary()], _tagsList(context)),
        ('app', 'Додаток', Icons.smartphone, _app(context), [_lookSwitch()], [_aboutFooter(context)]),
      ];

  Widget _build(BuildContext context) {
    final tabs = _tabs(context);
    final i = tabs.indexWhere((t) => t.$1 == initial);
    return DefaultTabController(
      key: ValueKey(tabs.map((t) => t.$1).join(',')),
      length: tabs.length,
      initialIndex: i < 0 ? 0 : i,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 2),
            child: Material(
              color: kCard,
              shape: const StadiumBorder(),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: () => _go(context, () => SettingsSearchPage(station: station, tabs: _tabs(context))),
                child: const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 11),
                  child: Row(children: [
                    Icon(Icons.search, color: kMuted, size: 20),
                    SizedBox(width: 10),
                    Text('Знайти налаштування…', style: TextStyle(color: kMuted)),
                  ]),
                ),
              ),
            ),
          ),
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
          Expanded(
            child: TabBarView(children: [
              for (final t in tabs)
                ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: [
                    ...t.$5,
                    for (final s in t.$4)
                      if (s.items.isNotEmpty) ...[SectionTitle(s.title), Card(child: _rows(s.items))],
                    ...t.$6,
                  ],
                ),
            ]),
          ),
        ],
      ),
    );
  }

  static Widget _rows(List<SetItem> items) => Column(children: [
        for (final (i, it) in items.indexed) ...[
          if (i > 0) const Divider(height: 1, indent: 56),
          setTile(it),
        ],
      ]);

  // ─────────────────────────── Станція ───────────────────────────
  // Усе, що зберігається на станції й змінює її екран.
  List<SetSection> _station(BuildContext context) {
    final s = station.settings;
    final car = station.carousel;
    final hidden = station.allScreenIds.length - car.length;
    final styleName = switch (s['gauge_style']) {
      'needle' => 'стрілка',
      'arc' => 'дуга',
      _ => 'скан',
    };
    final simpleOn = s['simple_mode'] == '1';
    final start = s['start_mode'];
    final cal = [
      for (final (k, n) in const [
        ('cal_temperature', 'темп.'),
        ('cal_humidity', 'волог.'),
        ('cal_pressure', 'тиск'),
        ('cal_co2', 'CO₂'),
        ('cal_voc_index', 'VOC'),
        ('cal_nox_index', 'NOx'),
      ])
        if ((double.tryParse(s[k] ?? '') ?? 0) != 0) '$n ${s[k]!.startsWith('-') ? '' : '+'}${s[k]}',
    ];
    final pClean = int.tryParse(s['pm_clean_days'] ?? '') ?? 0;
    return [
      SetSection('Екран станції', [
        if (s.containsKey('simple_mode'))
          SetItem(
            Icons.auto_awesome_outlined,
            'Простий екран станції',
            simpleOn
                ? 'Увімкнено · екрани змінюються кожні ${s['simple_rot_s'] ?? '30'} с'
                    '${s['night_clock'] == '1' ? ' · нічний годинник ${s['night_from'] ?? ''}–${s['night_to'] ?? ''}' : ''}'
                : 'Вимкнено · великі «Повітря» й «Погода», нічний годинник',
            () => _keys(context, 'Простий екран станції',
                ['simple_mode', 'simple_rot_s', 'amb_strip', 'night_clock', 'night_from', 'night_to', 'night_style']),
            words: 'амбієнт ambient нічний годинник смужка доба',
          ),
        SetItem(
          Icons.palette_outlined,
          'Вигляд даних',
          'Шкали: $styleName · великий графік, бокси, клімат — з попереднім переглядом',
          () => _push(context, 'Вигляд даних на станції', () => LookPage(station: station)),
          words: 'шкала стрілка дуга скан графік бокс температура вологість тиск',
        ),
        SetItem(
          Icons.view_carousel_outlined,
          'Екрани й автопрокрутка',
          '${car.length} в автопрокрутці${hidden > 0 ? ' · $hidden прихованих' : ''} · порядок, мініатюри',
          () => _push(context, 'Екрани станції', () => ScreensPage(station: station)),
          words: 'карусель слайдшоу сховати',
        ),
        SetItem(
          Icons.brightness_6_outlined,
          'Яскравість і розклад',
          switch (s['bright_mode']) {
                'schedule' => 'за розкладом',
                'daynight' => 'день/ніч',
                _ => 'постійна',
              } +
              (s['screen_off'] == '1' ? ' · вимикається ${s['screen_off_from']}–${s['screen_off_to']}' : ''),
          () => _push(context, 'Яскравість і розклад', () => ScheduleTab(station: station)),
          words: 'ніч вимкнути екран підсвітка',
        ),
      ]),
      if (AppMode.showFrame(station))
        SetSection('Фоторамка', [
          if (start != null)
            SetItem.toggle(
              Icons.play_circle_outline,
              'Після запуску — фоторамка',
              'Інакше станція стартує з екрана даних',
              start == 'photo',
              (v) => station.saveSettings({'start_mode': v ? 'photo' : 'station'}),
              words: 'старт запуск',
            ),
          SetItem(
            Icons.photo_outlined,
            'Що показувати на рамці',
            frameSummary(s),
            () => _go(context, () => FrameOverlayPage(station: station)),
            words: 'годинник дата підпис дані розкладка сітка',
          ),
          SetItem(
            Icons.photo_album_outlined,
            'Які фото показувати',
            'Альбоми, свята, «у цей день», спогади',
            () => _go(context, () => AlbumsPage(station: station)),
            words: 'альбом свята спогади категорії',
          ),
          SetItem(
            Icons.tune,
            'Усі параметри рамки',
            'Кожен параметр окремо: час показу, перехід, порядок',
            () => _go(context, () => AllSettingsPage(station: station, groups: const ['Фоторамка'], title: 'Фоторамка')),
            words: 'перехід порядок випадково секунд',
          ),
        ]),
      SetSection('Місце і дані', [
        SetItem(
          Icons.place_outlined,
          'Місце і погода',
          [s['loc_name'], if ((s['station_room'] ?? '').isNotEmpty) 'станція: ${s['station_room']}']
              .where((e) => e != null && e.isNotEmpty)
              .join(' · '),
          () => _keys(context, 'Місце і погода',
              ['loc_name', 'lat', 'lon', 'station_room', 'wx_provider', 'outdoor_src', 'wx_refresh']),
          words: 'місто координати кімната прогноз надворі',
        ),
        SetItem(
          Icons.straighten,
          'Одиниці й мова',
          [
            (s['temp_unit'] ?? 'c') == 'f' ? '°F' : '°C',
            switch ((s['pressure_unit'] ?? 'hpa').toLowerCase()) {
              'mmhg' => 'мм рт. ст.',
              'inhg' => 'inHg',
              _ => 'гПа',
            },
            (s['lang'] ?? 'uk') == 'en' ? 'English' : 'українська',
          ].join(' · '),
          () => _keys(context, 'Одиниці й мова',
              ['lang', 'temp_unit', 'pressure_unit', 'pressure_mode', 'altitude_m', 'graph_hours']),
          words: 'цельсій фаренгейт гпа мм висота період графіків мова',
        ),
        SetItem(
          Icons.nightlight_outlined,
          'Астро',
          'Джерело магнітних бур, астрологія',
          () => _go(context, () => AstroSettingsPage(station: station)),
          words: 'kp магнітні бурі зодіак аспекти ретро',
        ),
        SetItem(
          Icons.exposure_outlined,
          'Корекція датчиків',
          cal.isEmpty ? 'Якщо датчик завищує чи занижує' : cal.join(' · '),
          () => _keys(context, 'Корекція датчиків',
              ['cal_temperature', 'cal_humidity', 'cal_pressure', 'cal_co2', 'cal_voc_index', 'cal_nox_index']),
          words: 'калібрування поправка зсув',
        ),
      ]),
      SetSection('Зв\'язок', [
        SetItem(
          Icons.wifi,
          'Wi-Fi станції',
          'Підключити станцію до іншої мережі (по Bluetooth)',
          () => _go(context, () => WifiPage(station: station)),
          words: 'мережа інтернет роутер',
        ),
        SetItem(
          Icons.bluetooth,
          'Bluetooth і PIN',
          '${s['ble_name'] ?? 'AirStation'}${(s['remote_pin'] ?? '').isNotEmpty ? ' · PIN задано' : ''}',
          () => _keys(context, 'Bluetooth і PIN', ['ble_ctl', 'ble_name', 'remote_pin', 'ble_test', 'ble_fix', 'ble_restart']),
          words: 'блютуз пін пароль самоперевірка',
        ),
        SetItem(
          Icons.cloud_outlined,
          'Сервер (через інтернет)',
          s['cloud_enabled'] == '1' ? 'увімкнено · ${s['cloud_host'] ?? ''}' : 'вимкнено',
          () => _go(context, () => AllSettingsPage(station: station, groups: const ['Хмара'], title: 'Сервер (хмара)')),
          words: 'хмара mqtt cloud сервер',
        ),
      ]),
      SetSection('Оновлення й обслуговування', [
        SetItem(
          Icons.system_update_alt,
          'Оновлення',
          'Станція${station.state?['ver'] == null ? '' : ' v${station.state!['ver']}'} · сервер і додаток',
          () => _go(context, () => UpdatesPage(station: station)),
          words: 'оновити версія ota',
        ),
        SetItem(
          Icons.air,
          'Датчики',
          pClean > 0 ? 'Продувка датчика пилу кожні $pClean діб · опитування' : 'Опитування, продувка датчика пилу',
          () => _keys(context, 'Датчики', [
            'pm_clean_days',
            'pm_clean_hour',
            'pm_clean_settle',
            'pm_clean',
            'poll_sec',
            'temp_source',
            'i2c_bus',
            'time_mode',
          ]),
          words: 'пил sps30 продути вентилятор i2c',
        ),
        SetItem(
          Icons.speed,
          'Барометр і шкали',
          'Шкала ${s['gauge_p_mode'] == 'manual' ? 'вручну' : 'авто'} · хід тиску за ${switch (s['gauge_p_span']) {
            '1' => '1 год',
            '48' => '2 доби',
            _ => 'добу',
          }}',
          () => _go(context, () => AllSettingsPage(station: station, groups: const ['Барометр'], title: 'Барометр і шкали')),
          words: 'тиск мін макс',
        ),
        SetItem(
          Icons.restart_alt,
          'Перезапуск і меню станції',
          'Перезапустити програму чи Raspberry Pi · просте чи розширене меню',
          () => _keys(context, 'Перезапуск і меню станції', ['menu_level', 'ota_after', 'restart', 'reboot']),
          words: 'перезавантажити reboot restart',
        ),
        SetItem(
          Icons.health_and_safety_outlined,
          'Діагностика',
          'Самоперевірка Bluetooth і хмари на станції',
          () => _go(context, () => DiagPage(station: station)),
          words: 'помилка перевірка не працює',
        ),
        SetItem(
          Icons.list_alt,
          'Усі параметри станції одним списком',
          'Кожен параметр, як на станції',
          () => _go(context, () => AllSettingsPage(station: station)),
        ),
      ]),
    ];
  }

  // ─────────────────────────── Мітки ───────────────────────────
  Widget _tagsSummary() {
    final views = TagStore.views(station, includeHidden: true);
    final ext = views.where((v) => v.station).length;
    final hiddenN = views.where((v) => v.meta.hidden).length;
    final rooms = TagStore.groups().where((g) => g.isNotEmpty).length;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Card(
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
    );
  }

  List<SetSection> _tags(BuildContext context) {
    final views = TagStore.views(station, includeHidden: true);
    final s = station.settings;
    return [
      SetSection('Додати й розставити', [
        SetItem(
          Icons.bluetooth_searching,
          views.isEmpty ? 'Додати мітку' : 'Шукати нові мітки',
          _hasStation ? 'Станція знайде мітку поруч і прив\'яже її' : 'Телефон слухає ефір — додати на Головну',
          () => openTagsSearch(context, station),
          words: 'знайти нова прив\'язати',
        ),
        if (views.isNotEmpty) ...[
          SetItem(
            Icons.place_outlined,
            'Де стоять мітки',
            'Кімната, надворі чи брелок · чи на зв\'язку',
            () => showTagsSetup(context, station),
            words: 'кімната надворі брелок місце',
          ),
          SetItem(
            Icons.swap_vert,
            'Порядок, кімнати, сховати',
            'Перетягнути мітки, згрупувати по кімнатах',
            () => openTagsManage(context, station),
            words: 'порядок перетягнути група',
          ),
          if (_hasStation)
            SetItem.toggle(
              Icons.vertical_align_top,
              'Мітки вище за станцію',
              'Першими на Головній',
              AppMode.homeFirst.value == 'tags',
              (v) => AppMode.setHomeFirst(v ? 'tags' : 'station'),
              words: 'перші головна',
            ),
        ],
      ]),
      SetSection('Самі мітки', [
        SetItem(
          Icons.settings_input_antenna,
          'Датчики міток',
          '${_hasStation ? 'Прив\'язка до станції · ' : ''}як часто міряти, потужність, батарея',
          () => openTagSettings(context, station, null),
          words: 'період потужність батарея прошивка',
        ),
        if (_hasStation && (s.containsKey('tag_rotate_s') || s.containsKey('ext_lost_n')))
          SetItem(
            Icons.router_outlined,
            'Мітки на екрані станції',
            'Яку показувати в «Надворі», по черзі, коли «немає зв\'язку»',
            () => _keys(context, 'Мітки на екрані станції', ['tag_show', 'tag_rotate_s', 'ext_gap_n', 'ext_lost_n', 'ext_macs']),
            words: 'надворі по черзі пропуски зв\'язок пакетів',
          ),
        SetItem(
          Icons.my_location,
          'Де я: мікроклімат людини',
          'Брелок, спальня, геолокація · саму карту відкриває меню › Для мене',
          () => _go(context, () => WhereaboutsPage(station: station)),
          words: 'брелок трек карта спальня де я був маршрут геолокація',
        ),
        SetItem(
          Icons.calculate_outlined,
          'Калькулятор батарейки',
          'Скільки протримається мітка і як налаштувати її на потрібний термін',
          () => _go(context, () => BattCalcPage(station: station)),
          words: 'батарея cr2032 er14250 термін роботи роки струм споживання конфіг',
        ),
        SetItem(
          Icons.help_outline,
          'Які бувають датчики',
          'Що вимірює кожен сенсор і скільки протримає батарея',
          () => _go(context, () => const SensorHelpPage()),
          words: 'довідка сенсор bme bmp sht',
        ),
      ]),
    ];
  }

  List<Widget> _tagsList(BuildContext context) {
    final views = TagStore.views(station, includeHidden: true);
    if (views.isEmpty) return const [];
    return [
      const SectionTitle('Кожна мітка окремо'),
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
    ];
  }

  // ─────────────────────────── Додаток ───────────────────────────
  // Цей телефон: як виглядає додаток, сповіщення, віджети, акаунт, підключення, оновлення.

  /// Простий чи повний вигляд — головний вибір, тому першим і великим.
  Widget _lookSwitch() => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Text('Вигляд додатка', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: true, icon: Icon(Icons.auto_awesome_outlined), label: Text('Простий')),
                  ButtonSegment(value: false, icon: Icon(Icons.dashboard_customize_outlined), label: Text('Повний')),
                ],
                selected: {AppMode.simple.value},
                onSelectionChanged: (v) => AppMode.setSimple(v.first),
              ),
              const SizedBox(height: 8),
              Text(
                AppMode.simple.value
                    ? 'Вкладки Повітря · Кімнати · Погода · Ще. Усе інше — у «Ще».'
                    : 'Головна з картками, вкладки внизу на вибір, бокове меню ☰.',
                style: const TextStyle(color: kMuted, fontSize: 12),
              ),
            ]),
          ),
        ),
      );

  List<SetSection> _app(BuildContext context) {
    final full = !AppMode.simple.value;
    return [
      // усе про сповіщення — одна сторінка (її ж відкриває дзвіночок у шапці й меню)
      SetSection('Сповіщення', [
        SetItem(
          Icons.notifications_outlined,
          'Сповіщення',
          'Погане повітря, станція офлайн, звіти, щоденник · що приходило',
          () => openNotifications(context, station),
          words: 'повідомлення поріг тривога co2 пил voc офлайн звіт ранковий вечірній нагадування спогади '
              'дзвіночок історія тестове',
        ),
      ]),
      SetSection('Що показувати', [
        if (full)
          SetItem(
            Icons.call_to_action_outlined,
            'Нижнє меню',
            [for (final id in NavMenu.ids.value) navItems[id]?.$2 ?? id].join(' · '),
            () => showNavMenuEditor(context, station),
            words: 'вкладки внизу порядок',
          ),
        if (full)
          SetItem(
            HomeLayout.icons[HomeLayout.layout.value] ?? Icons.view_quilt_outlined,
            'Вигляд Головної: ${HomeLayout.names[HomeLayout.layout.value] ?? 'Огляд'}',
            'Огляд, кімнати, плитки, список чи великі цифри',
            () => _go(context, () => HomeLookPage(station: station)),
            words: 'головна плитки список',
          ),
        if (full)
          SetItem(
            Icons.swap_vert,
            'Картки Головної',
            'Порядок карток і які з них показувати',
            () => showHomeOrderEditor(context),
            words: 'картки порядок сховати',
          ),
        SetItem(
          Icons.devices_other_outlined,
          'Що у вас є',
          '${AppMode.mode.value == 'auto' ? 'Визначає сам' : AppMode.names[AppMode.mode.value]} · зараз: ${AppMode.summary(station)}',
          () => _go(context, () => AppModePage(station: station)),
          words: 'режим роботи станція мітки фоторамка лише',
        ),
      ]),
      SetSection('Віджети і щоденник', [
        SetItem(
          Icons.widgets_outlined,
          'Віджети',
          'Як додати на екран телефона, що показувати',
          () => _go(context, () => WidgetsPage(station: station)),
          words: 'віджет робочий стіл',
        ),
        SetItem(
          Icons.favorite_outline,
          'Щоденник самопочуття',
          'Що питати, ліки, нагадування',
          () async {
            final p = await Diary.cachedProfile();
            if (context.mounted) _go(context, () => DiarySetupPage(initial: p.done ? p : null, wizard: !p.done));
          },
          words: 'самопочуття настрій анкета нагадування',
        ),
      ]),
      SetSection('Акаунт і зв\'язок', [
        SetItem(
          Icons.people_outline,
          'Люди і акаунт',
          'Ваш email, хто ще має доступ, запросити людину',
          () => _go(context, () => AccountPage(station: station)),
          words: 'email пошта доступ запросити',
        ),
        SetItem(
          Icons.link,
          'Підключення',
          station.connected
              ? 'Зараз: ${station.label} · автопідключення, Bluetooth у фоні'
              : 'QR зі станції, через інтернет, автопідключення, PIN',
          () => _go(context, () => _ConnectionsPage(station: station)),
          words: 'qr пін pin інтернет сервер відключитися bluetooth автопідключення фон',
        ),
      ]),
      SetSection('Оновлення', [
        SetItem(
          Icons.system_update_alt,
          'Оновлення',
          'Додаток${Updater.version.isEmpty ? '' : ' ${Updater.version} (${Updater.build})'} · станція й сервер',
          () => _go(context, () => UpdatesPage(station: station)),
          words: 'оновити версія apk',
        ),
      ]),
    ];
  }

  Widget _aboutFooter(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Center(
          child: TextButton.icon(
            onPressed: () => _go(context, () => const AboutPage()),
            icon: const Icon(Icons.help_outline, size: 18),
            label: const Text('Довідка і про додаток'),
          ),
        ),
      );
}

/// Рядок налаштувань (і в списку, і в пошуку).
Widget setTile(SetItem it, {String? path}) {
  final sub = Text(
    path == null ? it.hint : '$path${it.hint.isEmpty ? '' : ' · ${it.hint}'}',
    style: const TextStyle(color: kMuted, fontSize: 12),
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
  );
  if (it.onChanged != null) {
    return SwitchListTile(
      secondary: Icon(it.icon, color: kAccent),
      title: Text(it.title),
      subtitle: sub,
      value: it.value ?? false,
      onChanged: it.onChanged,
    );
  }
  return ListTile(
    leading: Icon(it.icon, color: kAccent),
    title: Text(it.title),
    subtitle: sub,
    trailing: const Icon(Icons.chevron_right),
    onTap: it.onTap,
  );
}

/// Пошук налаштувань: по всіх пунктах трьох вкладок і по кожному параметру станції окремо.
class SettingsSearchPage extends StatefulWidget {
  const SettingsSearchPage({super.key, required this.station, required this.tabs});
  final Station station;
  final List<(String, String, IconData, List<SetSection>, List<Widget>, List<Widget>)> tabs;
  @override
  State<SettingsSearchPage> createState() => _SettingsSearchPageState();
}

class _SettingsSearchPageState extends State<SettingsSearchPage> {
  final _q = TextEditingController(text: Uri.base.queryParameters['q'] ?? '');
  List<Map<String, dynamic>>? _schema;

  static const _examples = ['яскравість', 'Wi-Fi', 'сповіщення', 'фоторамка', 'PIN', 'оновлення', 'мітки', 'одиниці'];

  @override
  void initState() {
    super.initState();
    if (AppMode.hasStation(widget.station) && !AppMode.tagsOnly(widget.station)) {
      widget.station.loadSchema().then((s) {
        if (mounted) setState(() => _schema = s);
      }).catchError((_) => null);
    }
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  static bool _match(String text, List<String> words) {
    final t = text.toLowerCase();
    return words.every(t.contains);
  }

  @override
  Widget build(BuildContext context) {
    final words = _q.text.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final hits = <(SetItem, String)>[];
    final schemaHits = <Map<String, dynamic>>[];
    if (words.isNotEmpty) {
      for (final t in widget.tabs) {
        for (final s in t.$4) {
          for (final it in s.items) {
            if (_match('${it.title} ${it.hint} ${it.words} ${s.title} ${t.$2}', words)) hits.add((it, '${t.$2} › ${s.title}'));
          }
        }
      }
      for (final e in _schema ?? const <Map<String, dynamic>>[]) {
        if (e['type'] == 'action' && e['key'] != 'wx_refresh' && e['key'] != 'pm_clean') continue;
        if (_match('${e['title']} ${e['group']} ${e['hint'] ?? ''} ${e['key']}', words)) schemaHits.add(e);
      }
    }
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: _q,
          autofocus: true,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(hintText: 'Що шукаєте? Напр. яскравість', border: InputBorder.none),
        ),
        actions: [
          if (_q.text.isNotEmpty)
            IconButton(
              tooltip: 'Очистити',
              icon: const Icon(Icons.close),
              onPressed: () => setState(_q.clear),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          if (words.isEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 4, 4, 10),
              child: Text('Напишіть слово — знайду пункт у будь-якій вкладці, навіть окремий параметр станції.',
                  style: TextStyle(color: kMuted)),
            ),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final e in _examples)
                ActionChip(label: Text(e), onPressed: () => setState(() => _q.text = e)),
            ]),
          ] else if (hits.isEmpty && schemaHits.isEmpty)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text('Нічого не знайшлося. Спробуйте інше слово.', style: TextStyle(color: kMuted)),
            ),
          if (hits.isNotEmpty)
            Card(
              child: Column(children: [
                for (final (i, h) in hits.indexed) ...[
                  if (i > 0) const Divider(height: 1, indent: 56),
                  setTile(
                    h.$1.onChanged == null
                        ? h.$1
                        : SetItem.toggle(h.$1.icon, h.$1.title, h.$1.hint, h.$1.value ?? false, (v) {
                            h.$1.onChanged!(v);
                            Navigator.of(context).pop();
                          }),
                    path: h.$2,
                  ),
                ],
              ]),
            ),
          if (schemaHits.isNotEmpty) ...[
            const SectionTitle('Окремі параметри станції'),
            Card(
              child: Column(children: [
                for (final (i, e) in schemaHits.take(30).indexed) ...[
                  if (i > 0) const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: const Icon(Icons.tune, color: kMuted),
                    title: Text('${e['title']}'),
                    subtitle: Text('Станція › ${e['group']}', style: const TextStyle(color: kMuted, fontSize: 12)),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => AllSettingsPage(
                          station: widget.station, keys: ['${e['key']}'], title: '${e['group']}'),
                    )),
                  ),
                ],
              ]),
            ),
          ],
        ],
      ),
    );
  }
}

/// «1 мітка», «3 мітки», «5 міток».
String tagsCount(int n) {
  final d = n % 10, h = n % 100;
  final w = d == 1 && h != 11 ? 'мітка' : (d >= 2 && d <= 4 && (h < 12 || h > 14) ? 'мітки' : 'міток');
  return '$n $w';
}

/// Відкрити «Підключення» звідусіль (напр. порожня карта «Де я» без сервера).
void openConnections(BuildContext context, Station st) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => _ConnectionsPage(station: st)));

/// Підключення: QR, інтернет, відключитися (раніше — три кнопки внизу налаштувань).
class _ConnectionsPage extends StatelessWidget {
  const _ConnectionsPage({required this.station});
  final Station station;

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
        _LocalPin(station: station),
        const ConnectionPrefsCard(),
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
