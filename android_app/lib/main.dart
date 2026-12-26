import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'services/rooms.dart';
import 'services/tag_last.dart';
import 'services/tag_sync.dart';
import 'services/app_mode.dart';
import 'services/home_layout.dart';
import 'services/house_order.dart';
import 'services/recent_values.dart';
import 'services/home_order.dart';
import 'services/nav_menu.dart';
import 'services/astro_loc.dart';
import 'services/tag_store.dart';
import 'services/rooms_widget.dart';
import 'services/whereabouts.dart';
import 'ui/tags_pages.dart';
import 'services/widget_prefs.dart';
import 'ui/allergy_page.dart';
import 'ui/diary_page.dart';
import 'ui/diary_quick_page.dart';
import 'ui/diary_risk_page.dart';
import 'services/diary.dart';
import 'ui/astro_more.dart';
import 'services/alerts.dart';
import 'services/notif_log.dart';
import 'ui/air_report_page.dart';
import 'services/connector.dart';
import 'services/home_cards.dart';
import 'services/keep_alive.dart';
import 'services/photo_today.dart';
import 'services/send_queue.dart';
import 'services/share_in.dart';
import 'services/update_check.dart';
import 'station.dart';
import 'transport/demo_transport.dart';
import 'services/home_widget_sync.dart';
import 'ui/common.dart';
import 'ui/update_banner.dart';
import 'package:home_widget/home_widget.dart';

import 'ui/day_album_page.dart';
import 'ui/connect_page.dart';
import 'ui/home_page.dart';
import 'ui/messages_page.dart';
import 'ui/room_cards.dart' show RoomPage;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Alerts.init();
  NotifLog.refreshUnread();
  PhotoToday.init();
  HomeCards.load();
  // режим роботи і список міток — до першого кадру, щоб одразу показати потрібне
  await Future.wait([AppMode.load().then((_) => HomeOrder.load()), TagStore.load(), Rooms.load(), TagLast.load(), HomeLayout.load(), HouseOrder.load(), HouseView.load(), RecentValues.load(), NavMenu.load()]).catchError((_) => <void>[]);
  runApp(const AirStationApp());
}

class AirStationApp extends StatefulWidget {
  const AirStationApp({super.key});
  @override
  State<AirStationApp> createState() => _AirStationAppState();
}

class _AirStationAppState extends State<AirStationApp> with WidgetsBindingObserver {
  final station = Station();
  final nav = GlobalKey<NavigatorState>();

  /// Поки читаємо збережені дані станції — порожній екран (а не стартовий, що блимне й зникне).
  bool _booting = !Uri.base.queryParameters.containsKey('demo');

  @override
  void initState() {
    super.initState();
    connector = Connector(station);
    final q = Uri.base.queryParameters;
    // Веб-перегляд: ?demo=1 одразу відкриває демо-режим, ?offline=1 — архівний режим.
    if (q['mode'] != null) AppMode.mode.value = q['mode']!; // ?mode=tags — для скріншотів
    if (q['layout'] != null) HomeLayout.layout.value = q['layout']!; // ?layout=tiles|list|big — для скріншотів
    if (q['simple'] != null) AppMode.simple.value = q['simple'] == '1'; // ?simple=0|1 — повний чи простий вигляд
    if (q.containsKey('demo')) {
      connector.stop();
      station.connect(DemoTransport()).then((_) async {
        if (q.containsKey('offline')) {
          await Future.delayed(const Duration(seconds: 2));
          await station.saveCache(force: true);
          await station.disconnect();
          await station.loadCache();
        }
      });
    } else {
      BleKeeper(station);
      HomeWidgetSync.attach(station);
      TagSync.attach(station); // журнали BLE-міток, коли телефон поруч, а станція їх не чує
      RoomsWidgetSync.attach(station); // віджети «Кімнати» й «Одна кімната»
      Whereabouts.attach(station); // «Де я»: брелок, кімнати, станція → мікроклімат людини для щоденника
      HomeWidgetSync.schedule().then((_) => PhotoToday.schedule());
      SendQueue.init(station); // недосланих з минулого разу — дошле
      Diary.flush().then((_) => DiaryWidgetSync.push()).catchError((_) {}); // записи віджета без мережі
      // тап по віджету «Спогад дня» → альбом дня
      _widgetSub = HomeWidget.launches<WidgetLaunch>(decodeWidgetLaunch).listen(
          (l) => switch (l.page) {
                'astro' => _openAstro(),
                'allergy' => nav.currentState
                    ?.push(MaterialPageRoute(builder: (_) => AllergyPage(station: station))),
                'diary' => nav.currentState?.push(MaterialPageRoute(builder: (_) => const DiaryPage())),
                'room' => _openRoomFromWidget(l.index),
                'tags' => nav.currentState?.push(MaterialPageRoute(builder: (_) => TagsAllPage(station: station))),
                'withme' => _openWithMe(),
                _ => _openDay(index: l.index),
              },
          onError: (_) {});
      // Спершу показуємо архів (якщо є), паралельно шукаємо станцію: сервер → Bluetooth.
      station.loadCache().whenComplete(() {
        if (mounted) setState(() => _booting = false);
      }).then((_) => connector.run());
      Future.delayed(const Duration(seconds: 2), () => mounted && _booting ? setState(() => _booting = false) : null);
    }
    AstroLoc.init();
    TagStore.attach(station);
    Rooms.attach(station);
    TagLast.attach(station);
    ShareIn.init(nav, station);
    // «Що за день»: свято / особлива дата / у цей день — раз на день після підключення
    PhotoToday.onOpen = _openDay;
    // сповіщення щоденника (нагадування, звіт) → сторінка «Самопочуття»
    Alerts.onPayload = (p) {
      if (p == 'diary' || p == 'diary_day') nav.currentState?.push(MaterialPageRoute(builder: (_) => const DiaryPage()));
      // «Як ви?» — лише смужки й «Записати», без усієї форми
      if (p.startsWith('air_report:')) {
        nav.currentState?.push(MaterialPageRoute(
            builder: (_) => AirReportPage(station: station, initial: p.substring('air_report:'.length))));
      }
      // diary_quick[:умова] — смужки (і «Дізнатись більше» про умову); diary_risk[:умова] — пояснення й поради
      if (p.startsWith('diary_quick')) {
        final k = p.contains(':') ? p.substring(p.indexOf(':') + 1) : null;
        nav.currentState?.push(MaterialPageRoute(builder: (_) => DiaryQuickPage(risk: k)));
      }
      if (p.startsWith('diary_risk')) {
        final k = p.contains(':') ? p.substring(p.indexOf(':') + 1) : null;
        nav.currentState?.push(MaterialPageRoute(builder: (_) => DiaryRiskPage(focus: k)));
      }
    };
    // тап по сповіщенню → його повний текст («Повідомлення»), звідти — кнопка на потрібну сторінку
    Alerts.onMessage = (key, _) =>
        nav.currentState?.push(MaterialPageRoute(builder: (_) => MessagesPage(station: station, focus: key)));
    station.addListener(_photoToday);
    WidgetsBinding.instance.addObserver(this);
    Updater.check(force: true).catchError((_) => null); // холодний старт — завжди
    _updTimer = Timer.periodic(const Duration(hours: 3), (_) => Updater.check().catchError((_) => null));
  }

  Timer? _updTimer;
  StreamSubscription<WidgetLaunch>? _widgetSub;

  void _openDay({int index = 0}) => nav.currentState
      ?.push(MaterialPageRoute(builder: (_) => DayAlbumPage(station: station, initialIndex: index)));

  void _openAstro() => nav.currentState?.push(MaterialPageRoute(builder: (_) => AstroPage(station: station)));

  /// Тап по плитці віджета «Кімнати» чи «Одна кімната» → ця кімната (id — з даних віджета, як він її показав):
  /// лише одна мітка в ній — одразу сторінка мітки, інакше сторінка кімнати.
  Future<void> _openRoomFromWidget(int i) async {
    final rooms = (await RoomsWidgetSync.read())['rooms'];
    if (rooms is! List || i < 0 || i >= rooms.length) return;
    final row = rooms[i] as Map;
    final id = '${row['id']}';
    // мітка без кімнати має у віджеті свою плитку з назвою мітки
    final tag = TagStore.views(station).where((t) => t.group.isEmpty && t.title.toLowerCase() == id).firstOrNull;
    final room = Rooms.build([station]).where((r) => r.name.toLowerCase() == id).firstOrNull;
    final only = room == null ? tag : room.onlyTag;
    nav.currentState?.push(
      MaterialPageRoute(
        builder: (_) => only != null
            ? TagPage(station: station, mac: only.mac)
            : RoomPage(station: station, title: room?.title ?? Room('').title),
      ),
    );
  }

  /// Тап по «Зі мною» у віджеті → сторінка брелока (його числа, графіки), а без нього — «Мітки».
  Future<void> _openWithMe() async {
    final mac = '${((await RoomsWidgetSync.read())['me'] as Map?)?['mac'] ?? ''}';
    final known = mac.isNotEmpty && TagStore.tags.value.any((t) => t.mac == mac);
    nav.currentState?.push(
      MaterialPageRoute(
        builder: (_) => known ? TagPage(station: station, mac: mac) : TagsAllPage(station: station),
      ),
    );
  }

  void _photoToday() {
    if (station.connected && !station.offline) PhotoToday.check(station);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // повернулись у додаток без зв'язку — пробуємо одразу
    if (s == AppLifecycleState.resumed && connector.enabled && (station.offline || station.lost)) connector.run();
    if (s == AppLifecycleState.resumed) Updater.check().catchError((_) => null); // не частіше ніж раз на годину
    if (s == AppLifecycleState.resumed) NotifLog.refreshUnread(); // фонові задачі могли щось надіслати
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    station.removeListener(_photoToday);
    _updTimer?.cancel();
    _widgetSub?.cancel();
    ShareIn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: nav,
      title: 'AirStation',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      builder: (context, child) => Column(children: [
        ValueListenableBuilder<UpdateInfo?>(
          valueListenable: Updater.available,
          builder: (context, u, _) => u == null ? const SizedBox.shrink() : UpdateBanner(info: u, nav: nav),
        ),
        // Android 15+ малює додаток під системною панеллю (кнопки/жести) — відступаємо знизу,
        // щоб нижні кнопки, меню і списки не ховались під нею.
        Expanded(
          child: ColoredBox(
            color: kBg,
            child: SafeArea(top: false, child: child!),
          ),
        ),
      ]),
      // що є, те й показуємо: станція → її Головна; лише мітки → мітки; нічого → стартовий екран
      home: ListenableBuilder(
        listenable: Listenable.merge([station, AppMode.mode, TagStore.tags]),
        builder: (context, _) => _booting
            ? const ColoredBox(color: kBg)
            : AppMode.tagsOnly(station)
                ? TagsHome(station: station)
                : station.showHome
                    ? HomePage(station: station)
                    : ConnectPage(station: station),
      ),
    );
  }
}
