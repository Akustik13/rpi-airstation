import 'dart:math';

import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:geolocator/geolocator.dart' show LocationPermission;
import 'package:material_ui/material_ui.dart';

import 'albums_page.dart';

import '../station.dart';
import 'batt_calc_page.dart';
import 'diary_risk_page.dart';
import 'common.dart';
import '../services/link_diag.dart';
import '../services/allergy.dart';
import '../services/air_report.dart';
import '../services/air_report_demo.dart';
import 'air_report_page.dart';
import 'allergy_page.dart';
import '../services/diary.dart';
import '../services/diary_demo.dart';
import 'diary_help_page.dart';
import 'diary_page.dart';
import 'diary_setup_page.dart';
import 'astro_more.dart';
import 'astro_page.dart';
import 'widgets_page.dart';
import '../services/connector.dart';
import '../services/app_mode.dart';
import '../services/home_cards.dart';
import '../services/home_layout.dart';
import '../services/home_order.dart';
import '../services/nav_menu.dart';
import '../services/keep_alive.dart';
import '../services/tag_store.dart';
import 'app_drawer.dart';
import 'tags_pages.dart';
import 'tags_ui.dart';
import 'whereabouts_page.dart';
import 'where_map_page.dart';
import '../services/where_demo.dart';
import '../services/where_places.dart';
import '../services/whereabouts.dart';
import 'gauge.dart';
import 'home_layouts.dart';
import 'room_cards.dart';
import 'home_order_page.dart';
import 'nav_menu_page.dart';
import 'notifications_page.dart';
import 'link_map.dart';
import 'about_page.dart';
import 'account_page.dart';
import 'day_album_page.dart';
import 'frame_grid.dart';
import 'frame_overlay_page.dart';
import 'now_playing_page.dart';
import 'chart.dart';
import 'send_photos_page.dart';
import 'cloud_link_page.dart';
import 'updates_page.dart';
import 'well_card.dart';
import 'wifi_page.dart';
import 'charts_page.dart';
import 'photos_page.dart';
import 'screens.dart';
import 'settings_home.dart';
import 'simple_pages.dart' hide airVerdict;
import 'app_menu.dart';
import 'messages_page.dart';
import 'metric_help.dart';
import '../services/notif_log.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.station});
  final Station station;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String _tab = Uri.base.queryParameters['stab'] ?? _allIds[(int.tryParse(Uri.base.queryParameters['tab'] ?? '') ?? 0).clamp(0, 3)];
  final _scaffold = GlobalKey<ScaffoldState>();
  PageController? _pc;
  String? _ids;
  String _chartKey = 'co2';
  int _chartGen = 0;

  @override
  void initState() {
    super.initState();
    // ?page=settings|look|screens|schedule — для скріншотів демо
    final pg = Uri.base.queryParameters['page'];
    // &pending=1 — друга мітка «чекає на станцію» (як буває без зв'язку)
    if (Uri.base.queryParameters['pending'] == '1') {
      Future.delayed(const Duration(milliseconds: 1500), () {
        final macs = orderedMacs();
        if (macs.length > 1) TagStore.demoPending(macs[1]);
      });
    }
    // &phone=1 — мітку, яку станція загубила, чує телефон (мітка поруч із вами, а не зі станцією)
    if (Uri.base.queryParameters['phone'] == '1') {
      Future.delayed(const Duration(milliseconds: 1500), () {
        for (final v in TagStore.views(widget.station)) {
          if (v.station && v.link == 'lost' && !v.carry) {
            TagStore.demoPhoneHears(v.mac, {...v.vals, 'temperature': 22.4, 'humidity': 41});
            break;
          }
        }
      });
    }
    // &withme=away — «Зі мною»: ви не вдома з брелоком (Головна «Дім» показує його першим)
    if (Uri.base.queryParameters['withme'] != null) withMeDemo();
    // &order=tags,norm,air,… — свій порядок карток Головної; &off=well,day — сховані (демо)
    final order = Uri.base.queryParameters['order'], off = Uri.base.queryParameters['off'];
    if (order != null) HomeOrder.set(order.split(','));
    for (final id in off?.split(',') ?? const <String>[]) {
      HomeOrder.show(id, false);
    }
    if (pg == 'crop') {
      // демо кадрування: згенероване «фото» 4:3
      final im = img.Image(width: 1200, height: 900);
      for (var y = 0; y < 900; y++) {
        for (var x = 0; x < 1200; x++) {
          im.setPixelRgb(x, y, y < 500 ? 90 + y ~/ 6 : 40, y < 500 ? 150 + y ~/ 10 : 110 - (y - 500) ~/ 8, y < 500 ? 230 : 50);
        }
      }
      img.fillCircle(im, x: 850, y: 220, radius: 90, color: img.ColorRgb8(255, 210, 90));
      final f = XFile.fromData(img.encodeJpg(im), name: 'demo.jpg', mimeType: 'image/jpeg');
      WidgetsBinding.instance.addPostFrameCallback((_) => Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => SendPhotosPage(station: widget.station, files: [f], demoCrop: true))));
    } else if (pg == 'albums') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => AlbumsPage(
              station: widget.station, initialTab: int.tryParse(Uri.base.queryParameters['atab'] ?? '') ?? 0))));
    } else if (pg == 'wifi' || pg == 'cloud') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => pg == 'wifi' ? WifiPage(station: widget.station) : CloudLinkPage(station: widget.station))));
    } else if (pg == 'framegrid') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (mounted) {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => FrameGridPage(station: widget.station)));
            }
          }));
    } else if (pg == 'frame') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (mounted) {
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => FrameOverlayPage(station: widget.station)));
            }
          }));
    } else if (pg == 'now' || pg == 'day') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => pg == 'now' ? NowPlayingPage(station: widget.station) : DayAlbumPage(station: widget.station)));
          }));
    } else if (pg == 'diary' || pg == 'diaryset' || pg == 'diaryhelp' || pg == 'diarywiz' || pg == 'diaryrisk') {
      Diary.fake = demoDiary;
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 1), () {
            if (mounted) {
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => pg == 'diaryrisk'
                      ? DiaryRiskPage(focus: Uri.base.queryParameters['focus'])
                      : pg == 'diary'
                      ? const DiaryPage()
                      : pg == 'diaryhelp'
                          ? const DiaryHelpPage()
                          : DiarySetupPage(wizard: pg == 'diarywiz')));
            }
          }));
    } else if (pg == 'allergy') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (mounted) {
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => AllergyPage(station: widget.station, outdoor: OutdoorAir.parse(demoAirQuality))));
            }
          }));
    } else if (pg == 'astro' || pg == 'widgets' || pg == 'astroset') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => switch (pg) {
                      'astro' => AstroPage(station: widget.station),
                      'astroset' => AstroSettingsPage(station: widget.station),
                      _ => WidgetsPage(station: widget.station),
                    }));
          }));
    } else if (pg == 'where' || pg == 'wheremap') {
      // ?demo=1&page=where — «Де я — мікроклімат» (Мітки → Де я): брелок і спальня поруч, трек доби;
      // &page=wheremap&mp=wx.pm25_out — карта треку (кольором за параметром); &md=7 — діб на карті,
      // &mday=1 — день, що був стільки діб тому, &msel=5 — одразу зупинка чи дорога з таким номером, &mpt=120 — точка,
      // &names=1 — місця з власними назвами («Зал», «Робота», «Дім»); &log=1 — журнал запису з вечором у режимі «Точно»
      // &off=1 — «Де я» вимкнено, трек порожній (що бачить людина, яка ще не вмикала)
      // &gaps=1 — без дозволу «Завжди» й з економією батареї: точки без місця, перерва, підказка «Чому»
      // &one=1 — одна-єдина точка з місцем
      final off = Uri.base.queryParameters['off'] == '1';
      Whereabouts.fake = off ? (_, _, _) async => {'rows': <Object>[]} : whereDemo;
      if (Uri.base.queryParameters['gaps'] == '1') {
        Whereabouts.healthProbe = () async => const WhereHealth(perm: LocationPermission.whileInUse, battery: false);
      }
      if (!off) Whereabouts.now.value = whereDemoNow();
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () async {
            await (WhereCfg(on: !off)..applyPreset(Uri.base.queryParameters['preset'] ?? 'balanced')).save();
            if (Uri.base.queryParameters['names'] == '1') await WherePlaces.save(whereDemoPlaces());
            if (Uri.base.queryParameters['log'] == '1') await whereDemoLog();
            if (mounted) {
              Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => pg == 'wheremap'
                      ? WhereMapPage(
                          param: Uri.base.queryParameters['mp'] ?? 'src',
                          station: widget.station,
                          days: int.tryParse(Uri.base.queryParameters['md'] ?? '') ?? 1,
                          day: DateTime.now().subtract(Duration(days: int.tryParse(Uri.base.queryParameters['mday'] ?? '') ?? 0)),
                          select: int.tryParse(Uri.base.queryParameters['msel'] ?? ''),
                          point: int.tryParse(Uri.base.queryParameters['mpt'] ?? ''),
                        )
                      : WhereaboutsPage(station: widget.station)));
            }
          }));
    } else if (pg == 'report' || pg == 'reportset') {
      // ?demo=1&page=report&rep=morning|day|week|month|year — «Звіти про повітря»
      AirReports.fake = airReportDemo;
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => pg == 'reportset'
                    ? NotificationsPage(station: widget.station)
                    : AirReportPage(station: widget.station, initial: Uri.base.queryParameters['rep'])));
          }));
    } else if (pg == 'rooms' || pg == 'room') {
      // ?demo=1&page=rooms — «Кімнати дому» (що в якій кімнаті); &page=room&name=Вітальня — одна кімната
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            pg == 'rooms'
                ? openRooms(context, widget.station)
                : openRoom(context, widget.station, Uri.base.queryParameters['name'] ?? 'Вітальня');
          }));
    } else if (pg == 'msgs' || pg == 'notif' || pg == 'bell') {
      // ?demo=1&page=msgs — «Повідомлення»: як після тапу по сповіщенню (верхнє — повністю);
      // &page=notif — «Сповіщення» (дзвіночок у шапці); &page=bell — Головна з двома новими на дзвіночку
      final n = DateTime.now();
      NotifLog.fake = [
        NotifEntry(key: 'd1', at: n.subtract(const Duration(minutes: 3)), channel: 'diary', target: 'diary',
            title: '⚡ Сьогодні магнітна буря',
            body: 'Kp до 6 після обіду — у вас у такі дні частіше болить голова (5 з 7 разів). '
                'Пийте більше води, не плануйте важкого на вечір і провітрюйте кімнату. '
                'Також: сухе повітря в спальні (вологість 28 %), тиск падає.'),
        NotifEntry(key: 'd2', at: n.subtract(const Duration(hours: 20)), channel: 'diary', target: 'diary',
            title: 'Тиждень самопочуття',
            body: '6 записів, у середньому 3.8 з 5 (минулого тижня 3.4). Найчастіше: втома (3 рази). '
                'Схоже, гірше, коли CO₂ у кімнаті вище 1200 ppm — середня сила зв\'язку.'),
        NotifEntry(key: 'a1', at: n.subtract(const Duration(days: 2)), channel: 'air_alerts',
            title: 'AirStation: якість повітря погіршилась', body: 'CO₂ 1350 ppm (поріг 1200). Провітріть приміщення.'),
        NotifEntry(key: 's1', at: n.subtract(const Duration(days: 3)), channel: 'station',
            title: 'AirStation офлайн',
            body: 'Станція не на зв\'язку 25 хв. Сервер працює — перевірте живлення і Wi-Fi станції.'),
      ];
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            if (pg == 'bell') {
              NotifLog.unread.value = 2;
              return;
            }
            Diary.fake = demoDiary; // рядок щоденника — як у налаштованого
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => pg == 'notif'
                    ? NotificationsPage(station: widget.station)
                    : MessagesPage(station: widget.station, focus: Uri.base.queryParameters['focus'] ?? 'd1')));
          }));
    } else if (pg == 'battcalc') {
      // ?demo=1&page=battcalc — «Калькулятор батарейки»; &goal=2 — одразу «Підібрати» на 2 роки
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => BattCalcPage(
                    station: widget.station, goalYears: double.tryParse(Uri.base.queryParameters['goal'] ?? ''))));
          }));
    } else if (pg == 'pult') {
      // ?demo=1&page=pult — «Пульт станції»
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (mounted) _openControl();
          }));
    } else if (pg == 'navmenu') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (mounted) showNavMenuEditor(context, widget.station);
          }));
    } else if (pg == 'linkmap') {
      // ?demo=1&page=linkmap — «Хто з ким з'єднаний» (тап по схемі в шапці), з мітками
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (mounted) showLinkMapSheet(context, widget.station);
          }));
    } else if (pg == 'homeorder') {
      // ?demo=1&page=homeorder&focus=air — аркуш «Картки Головної» (як після довгого натискання на картку)
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (mounted) showHomeOrderEditor(context, focus: Uri.base.queryParameters['focus']);
          }));
    } else if (pg == 'drawer') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 1), () {
            if (mounted) _scaffold.currentState?.openDrawer();
          }));
    } else if (pg == 'tagmenu') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            final macs = orderedMacs();
            if (mounted && macs.length > 1) showTagMenu(context, widget.station, macs[1]);
          }));
    } else if (pg == 'tagsetup' || pg == 'place' || pg == 'tagsnow') {
      // ?demo=1&page=tagsetup — тап по «Мітки» на Головній; &page=place&kind=room|outdoor|carry — вибір місця;
      // &page=tagsnow — «Мітки зараз» (тап по міткам у шапці)
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            switch (pg) {
              case 'tagsetup':
                showTagsSetup(context, widget.station);
              case 'tagsnow':
                showTagsNow(context, widget.station);
              default:
                pickPlace(context, group: 'Спальня', kind: Uri.base.queryParameters['kind'] ?? 'room', title: 'Спальня');
            }
          }));
    } else if (pg == 'tag' || pg == 'tags' || pg == 'tagsadd' || pg == 'tagsorder' || pg == 'mode' || pg == 'homelook') {
      WidgetsBinding.instance.addPostFrameCallback((_) => Future.delayed(const Duration(seconds: 2), () {
            if (!mounted) return;
            final st = widget.station;
            final macs = orderedMacs();
            Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => switch (pg) {
                      // &i=N — N-та мітка; &i=st — сторінка станції (вона гортається разом із мітками)
                      'tag' => TagPage(
                          station: st,
                          mac: Uri.base.queryParameters['i'] == 'st'
                              ? kStationSensor
                              : (macs.isEmpty ? '' : macs[(int.tryParse(Uri.base.queryParameters['i'] ?? '') ?? 0).clamp(0, macs.length - 1)])),
                      'tagsadd' => TagsAddPage(station: st),
                      'tagsorder' => TagsManagePage(station: st),
                      'mode' => AppModePage(station: st),
                      'homelook' => HomeLookPage(station: st),
                      _ => TagsAllPage(station: st),
                    }));
          }));
    } else if (pg == 'people') {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountPage(station: widget.station))));
    } else if (pg == 'about') {
      WidgetsBinding.instance.addPostFrameCallback(
          (_) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AboutPage())));
    } else if (pg == 'updates') {
      WidgetsBinding.instance.addPostFrameCallback((_) =>
          Navigator.of(context).push(MaterialPageRoute(builder: (_) => UpdatesPage(station: widget.station))));
    } else if (pg != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final st = widget.station;
        final (title, Widget Function() body) = switch (pg) {
          'look' => ('Вигляд на станції', () => LookPage(station: st)),
          'screens' => ('Екрани станції', () => ScreensPage(station: st)),
          'schedule' => ('Яскравість і розклад', () => ScheduleTab(station: st)),
          _ => ('Налаштування', () => SettingsHome(station: st, initial: Uri.base.queryParameters['stab'])),
        };
        Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => Scaffold(
              appBar: AppBar(title: Text(title)),
              body: ListenableBuilder(listenable: st, builder: (_, _) => body()),
            ),
          ),
        );
      });
    }
  }

  /// Графіки — окремою сторінкою (з плиток Головної або кнопкою вгорі).
  void _openChart(String k) {
    _chartKey = k;
    _chartGen++;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Графіки')),
          body: ChartsView(key: ValueKey('$_chartKey/$_chartGen'), station: widget.station, initial: _chartKey),
        ),
      ),
    );
  }

  void _openControl() => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('Пульт станції')),
        body: ListenableBuilder(
          listenable: widget.station,
          builder: (_, _) => ControlTab(station: widget.station),
        ),
      ),
    ),
  );

  void _openSensors() => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => Scaffold(
        appBar: AppBar(title: const Text('Усі датчики')),
        body: ListenableBuilder(
          listenable: widget.station,
          builder: (_, _) => DashboardTab(
            station: widget.station,
            onOpenChart: _openChart,
            full: true,
          ),
        ),
      ),
    ),
  );

  static const _allIds = ['home', 'photo', 'astro', 'well'];

  /// Вкладки внизу — як людина склала (затиснути меню — переставити, прибрати, додати), лише доречні зараз:
  /// «Фото» — коли є фоторамка, «Мітки» — коли є мітки, «Графіки» й «Пульт» — зі станцією.
  List<DrawerTab> _tabs(Station st) => AppMode.simple.value
      ? [
          for (final id in _simpleIds(st)) DrawerTab(id, _simpleItems[id]!.$1, _simpleItems[id]!.$2),
        ]
      : [
        for (final id in NavMenu.ids.value)
          if (navAvailable(id, st)) DrawerTab(id, navItems[id]!.$1, navItems[id]!.$2),
      ];

  static const _simpleItems = <String, (IconData, String)>{
    'air': (Icons.air, 'Повітря'),
    'rooms': (Icons.meeting_room_outlined, 'Кімнати'),
    'wx': (Icons.wb_sunny_outlined, 'Погода'),
    'photo': (Icons.photo_library_outlined, 'Фото'),
    'more': (Icons.more_horiz, 'Ще'),
  };

  /// Простий режим: Повітря · Кімнати · Погода · Фото · Ще — лише те, що є.
  List<String> _simpleIds(Station st) => [
        if (AppMode.hasStation(st) && !AppMode.tagsOnly(st)) 'air',
        if (AppMode.showTags(st) || AppMode.tagsOnly(st) || AppMode.hasStation(st)) 'rooms',
        'wx',
        if (AppMode.showFrame(st)) 'photo',
        'more',
      ];

  Widget _simplePage(String id, Station st) {
    return switch (id) {
      'air' => SimpleAirPage(
          station: st,
          onChart: _openChart,
          onRooms: () => _tabs(st).any((t) => t.id == 'rooms') ? _go('rooms') : openTagsAll(context, st),
        ),
      'rooms' => SimpleRoomsPage(station: st, onTag: (v) => openTag(context, st, v.meta.mac), onChart: _openChart),
      'wx' => SimpleWeatherPage(station: st),
      // «Ще» — те саме меню, що й бокова панель у повному вигляді (app_menu.dart)
      _ => MenuCards(
          sections: appMenu(
            context,
            st,
            tabs: _simpleIds(st).toSet(),
            onChart: () => _openChart(_chartKey),
            onSensors: _openSensors,
            onPult: _openControl,
          ),
        ),
    };
  }

  /// Перейти на вкладку (кнопкою внизу, з бокової панелі, з Головної): сусідню — гортанням, дальню — одразу.
  void _go(String id) {
    final ids = [for (final t in _tabs(widget.station)) t.id];
    final i = ids.indexOf(id), cur = ids.indexOf(_tab);
    if (i < 0) return;
    setState(() => _tab = id);
    final pc = _pc;
    if (pc == null || !pc.hasClients) return;
    if ((i - cur).abs() == 1) {
      pc.animateToPage(i, duration: const Duration(milliseconds: 280), curve: Curves.easeOutCubic);
    } else {
      pc.jumpToPage(i);
    }
  }

  AppBar _appBar(Station st) => AppBar(
        // простий вигляд: меню — вкладка «Ще», бокової панелі немає
        automaticallyImplyLeading: false,
        leading: AppMode.simple.value
            ? null
            : IconButton(
                tooltip: 'Меню',
                icon: const Icon(Icons.menu),
                onPressed: () => _scaffold.currentState?.openDrawer(),
              ),
        titleSpacing: AppMode.simple.value ? null : 0,
        title: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(st.state?['name']?.toString() ?? 'AirStation',
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 18)),
            Row(mainAxisSize: MainAxisSize.min, children: [
              LinkBadge(station: st),
              // мітки схемою: хто їх чує (станція / телефон / ніхто); тап — список і пошук нових
              if (AppMode.showTags(st) && TagStore.views(st).isNotEmpty)
                Flexible(child: TagsHeaderBadge(station: st))
              else if (st.state?['ver'] != null)
                Flexible(
                  child: Text('  v${st.state!['ver']}',
                      maxLines: 1, softWrap: false, overflow: TextOverflow.fade,
                      style: const TextStyle(fontSize: 12, color: kMuted)),
                ),
            ]),
          ],
        ),
        actions: [
          // швидкі кнопки лише в повному вигляді й лише те, чого немає вкладкою внизу
          if (!AppMode.simple.value && AppMode.hasStation(st)) ...[
            if (!NavMenu.ids.value.contains('charts'))
              IconButton(tooltip: 'Графіки', onPressed: () => _openChart(_chartKey), icon: const Icon(Icons.show_chart)),
            if (!NavMenu.ids.value.contains('control'))
              IconButton(tooltip: 'Пульт станції', onPressed: _openControl, icon: const Icon(Icons.settings_remote_outlined)),
          ],
          // дзвіночок: усі сповіщення й історія одним тапом, крапка — коли прийшло нове
          NotifBell(station: st, compact: !AppMode.simple.value && AppMode.hasStation(st)),
          IconButton(
            tooltip: 'Налаштування',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => openSettings(context, st, initial: AppMode.hasStation(st) ? 'station' : 'app'),
          ),
        ],
      );

  /// Одна вкладка: своя шапка і плашки зв'язку — гортається разом зі сторінкою.
  Widget _page(String id, Station st) {
    if (id == 'well') return const DiaryPage(); // має свою шапку
    if (AppMode.simple.value && _simpleItems.containsKey(id) && id != 'photo') {
      return Scaffold(
        appBar: _appBar(st),
        body: Column(
          children: [
            if (st.offline) _OfflineBanner(station: st),
            if (st.stationOffline) _StationDownBanner(station: st),
            Expanded(child: _simplePage(id, st)),
          ],
        ),
      );
    }
    if (id == 'tags') {
      return Scaffold(
        appBar: _appBar(st),
        floatingActionButton: FloatingActionButton.extended(
          heroTag: null,
          onPressed: () => openTagsSearch(context, st),
          icon: const Icon(Icons.bluetooth_searching),
          label: const Text('Шукати мітки'),
        ),
        body: RefreshIndicator(
          onRefresh: TagStore.rescan,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
            children: [TagsSection(station: st, page: true, all: true)],
          ),
        ),
      );
    }
    final body = switch (id) {
      'photo' => PhotosPage(station: st, embedded: true),
      'astro' => AstroTab(station: st),
      'charts' => ChartsView(key: ValueKey('tab/$_chartKey/$_chartGen'), station: st, initial: _chartKey),
      'control' => ControlTab(station: st),
      // поки Головна на екрані, телефон слухає мітки, яких станція зараз не чує
      _ => TagsEar(
          station: st,
          child: DashboardTab(
            station: st,
            onOpenChart: _openChart,
            onAll: _openSensors,
            onWell: () => _go('well'),
            onControl: _openControl,
          ),
        ),
    };
    return Scaffold(
      appBar: _appBar(st),
      body: Column(
        children: [
          if (st.offline) _OfflineBanner(station: st),
          if (st.stationOffline) _StationDownBanner(station: st),
          if (st.error != null && !st.offline)
            MaterialBanner(
              backgroundColor: const Color(0xFF3B1D24),
              content: Text(st.error!),
              actions: [TextButton(onPressed: st.clearError, child: const Text('OK'))],
            ),
          Expanded(child: body),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _pc?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    return ListenableBuilder(
      listenable: Listenable.merge([st, AppMode.simple, AppMode.mode, AppMode.frame, AppMode.homeFirst, TagStore.tags, HomeLayout.layout, HomeLayout.tiles, NavMenu.ids]),
      builder: (context, _) {
        final tabs = _tabs(st);
        final ids = [for (final t in tabs) t.id];
        if (!ids.contains(_tab)) _tab = ids.first;
        final pc = _pc ??= PageController(initialPage: ids.indexOf(_tab));
        // склад вкладок змінився (сховали «Фото») — лишаємось на тій самій вкладці
        final sig = ids.join(',');
        if (_ids != null && _ids != sig) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (pc.hasClients) pc.jumpToPage(ids.indexOf(_tab));
          });
        }
        _ids = sig;
        return PopScope(
          canPop: false,
          // «Назад»: з іншої вкладки — на Головну; на Головній згортає додаток (Bluetooth не рветься)
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (_scaffold.currentState?.isDrawerOpen == true) {
              _scaffold.currentState?.closeDrawer();
            } else if (_tab != ids.first) {
              _go(ids.first);
            } else {
              BleKeeper.minimize();
            }
          },
          child: Scaffold(
            key: _scaffold,
            drawerEdgeDragWidth: 28,
            drawer: AppMode.simple.value
                ? null
                : AppDrawer(
              station: st,
              tabs: tabs,
              current: _tab,
              onTab: _go,
              onChart: () => _openChart(_chartKey),
              onControl: _openControl,
              onSensors: _openSensors,
              onEditMenu: () => showNavMenuEditor(context, st),
            ),
            // свайп уліво/вправо — сусідня вкладка; управо на Головній — бокова панель
            body: NotificationListener<OverscrollNotification>(
              onNotification: (n) {
                if (n.depth == 0 &&
                    n.metrics.axis == Axis.horizontal &&
                    n.overscroll < -6 &&
                    n.dragDetails != null &&
                    ids.indexOf(_tab) == 0 &&
                    !AppMode.simple.value &&
                    _scaffold.currentState?.isDrawerOpen != true) {
                  _scaffold.currentState?.openDrawer();
                }
                return false;
              },
              child: PageView(
                controller: pc,
                onPageChanged: (i) => setState(() => _tab = ids[i]),
                children: [for (final id in ids) _page(id, st)],
              ),
            ),
            // затиснути меню — налаштувати під себе: переставити, прибрати, додати вкладки
            bottomNavigationBar: GestureDetector(
              onLongPress: AppMode.simple.value ? null : () => showNavMenuEditor(context, st),
              child: NavigationBar(
                selectedIndex: ids.indexOf(_tab),
                onDestinationSelected: (i) => _go(ids[i]),
                destinations: [
                  // без підказки на довге натискання: воно відкриває налаштування меню
                  for (final t in tabs) NavigationDestination(icon: Icon(t.icon), label: t.label, tooltip: ''),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Немає зв'язку: показано архівні дані, підключення пробується у фоні.
class _OfflineBanner extends StatelessWidget {
  const _OfflineBanner({required this.station});
  final Station station;
  @override
  Widget build(BuildContext context) {
    final at = station.cachedAt;
    String two(int v) => v.toString().padLeft(2, '0');
    final now = DateTime.now();
    final when = at == null
        ? ''
        : (at.day == now.day && at.month == now.month
              ? ' від ${two(at.hour)}:${two(at.minute)}'
              : ' від ${two(at.day)}.${two(at.month)} ${two(at.hour)}:${two(at.minute)}');
    return ValueListenableBuilder<LinkDiag?>(
      valueListenable: connector.diag,
      builder: (_, d, _) => Material(
      color: d?.problem == LinkProblem.stationOffline ? const Color(0xFF3B1D24) : const Color(0xFF3A2A12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 6),
        child: ValueListenableBuilder<String?>(
          valueListenable: connector.status,
          builder: (_, s, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    switch (d?.problem) {
                      LinkProblem.stationOffline => Icons.power_off,
                      LinkProblem.noInternet => Icons.signal_wifi_off,
                      _ => Icons.cloud_off,
                    },
                    color: d?.problem == LinkProblem.stationOffline ? kBad : kWarn,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      d == null
                          ? 'Немає зв\'язку зі станцією. Показано дані$when.'
                          : '${LinkDiag(d.problem, since: d.since ?? station.stateAt, host: d.host).title}.',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              if (d != null)
                Padding(
                  padding: const EdgeInsets.only(left: 30, top: 2),
                  child: Text(
                    '${d.detail}${d.problem == LinkProblem.stationOffline ? '' : ' Показано дані$when.'}',
                    style: const TextStyle(color: kMuted, fontSize: 12),
                  ),
                ),
              Row(
                children: [
                  if (s != null) ...[
                    const SizedBox(width: 30),
                    const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(s, style: const TextStyle(color: kMuted, fontSize: 12)),
                    ),
                  ] else ...[
                    Expanded(
                      child: ValueListenableBuilder<String?>(
                        valueListenable: connector.cloudError,
                        builder: (_, e, _) => e == null
                            ? const SizedBox.shrink()
                            : Padding(
                                padding: const EdgeInsets.only(left: 30),
                                child: Text('Інтернет: $e',
                                    maxLines: 2, overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: kMuted, fontSize: 11)),
                              ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WifiPage(station: station))),
                      child: const Text('Wi-Fi'),
                    ),
                    TextButton(onPressed: station.leaveOffline, child: const Text('Інша станція')),
                    const SizedBox(width: 4),
                    FilledButton.tonal(onPressed: () => connector.run(manual: true), child: const Text('Підключити')),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

/// Телефон на зв'язку із сервером, а станція — ні (LWT або давні дані): червона плашка з часом останніх даних.
class _StationDownBanner extends StatelessWidget {
  const _StationDownBanner({required this.station});
  final Station station;
  @override
  Widget build(BuildContext context) {
    final d = LinkDiag(LinkProblem.stationOffline, since: station.stateAt);
    return Material(
      color: const Color(0xFF3B1D24),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.power_off, color: kBad, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${d.title}.', style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Text(d.detail, style: const TextStyle(color: kMuted, fontSize: 12)),
            ]),
          ),
        ]),
      ),
    );
  }
}

// ─────────────────────────────── Огляд ───────────────────────────────
class DashboardTab extends StatelessWidget {
  const DashboardTab({
    super.key,
    required this.station,
    required this.onOpenChart,
    this.full = false,
    this.onAll,
    this.onWell,
    this.onControl,
    this.layout,
  });

  /// Тап по блоку «Самопочуття» на Головній.
  final VoidCallback? onWell;

  /// Сторінка «Пульт станції» (для кнопок станції на Головній).
  final VoidCallback? onControl;

  /// Вигляд Головної; null — як вибрала людина (HomeLayout).
  final String? layout;
  final Station station;
  final ValueChanged<String> onOpenChart;

  /// false — головна (лише ключові показники), true — вкладка «Датчики» (усе за групами).
  final bool full;
  final VoidCallback? onAll;

  static const keyMetrics = ['temperature', 'humidity', 'co2', 'pm2_5'];

  Widget _tile(Metric m, Map<String, dynamic> s, {String view = 'gauge', VoidCallback? onLongPress}) => _MetricTile(
    m: m,
    view: view,
    day: (station.day[m.key] ?? const []).map((p) => p[1]).toList(),
    onLongPress: onLongPress,
    v: s[m.key] as num?,
    spark: station.sparks[m.key],
    fixed: m.key == 'pressure' ? _pressureScale(station.settings) : null,
    style: gaugeStyleOf(station.settings['gauge_style']),
    band: m.key == 'pressure' ? station.pressureBand : null,
    bandLabel: m.key == 'pressure' && station.pressureBand != null
        ? '${station.pressureBand!.$1.toStringAsFixed(0)}–${station.pressureBand!.$2.toStringAsFixed(0)} / ${_spanName(station.pressureSpan)}'
        : null,
    ranges: station.scanRanges(m.key),
    onTap: () => onOpenChart(m.key),
  );

  Widget _grid(List<Widget> children) => GridView.count(
    crossAxisCount: 2,
    shrinkWrap: true,
    physics: const NeverScrollableScrollPhysics(),
    mainAxisSpacing: 10,
    crossAxisSpacing: 10,
    childAspectRatio: 0.98,
    children: children,
  );

  @override
  Widget build(BuildContext context) {
    final l = layout ?? HomeLayout.layout.value;
    if (!full && l != 'overview') {
      return HomeBody(station: station, layout: l, onOpenChart: onOpenChart, onAll: onAll, onWell: onWell, onControl: onControl);
    }
    final s = (station.state?['sensors'] as Map?)?.cast<String, dynamic>() ?? {};
    final out = (station.state?['outdoor'] as Map?)?.cast<String, dynamic>();
    return RefreshIndicator(
      onRefresh: () async {
        await station.refreshAll().catchError((_) {});
        await station.loadSparks();
      },
      // порядок і сховані картки — одразу, ще поки відкритий аркуш «Картки Головної»
      child: ListenableBuilder(
        listenable: Listenable.merge([HomeOrder.order, HomeOrder.hidden]),
        builder: (context, _) =>
            ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 24), children: full ? _full(s) : _home(s, out)),
      ),
    );
  }

  List<Widget> _home(Map<String, dynamic> s, Map<String, dynamic>? out) {
    // мітки: окремий розділ по кімнатах; «Надворі» — теж мітка (поки міток немає — картка «Надворі»).
    // Порядок і що сховано — як налаштувала людина (HomeOrder, аркуш «Картки Головної»).
    final tags = AppMode.showTags(station) && TagStore.tags.value.any((t) => !t.hidden);
    final off = HomeOrder.hidden.value;
    Widget? card(String id) => switch (id) {
      'tags' => tags
          ? TagsSection(station: station)
          : Builder(
              builder: (context) => _OutdoorCard(
                out: out,
                onAdd: AppMode.mode.value == 'station' ? null : () => openTagsSearch(context, station),
              ),
            ),
      'air' => _SummaryCard(sensors: s, onChart: onOpenChart),
      'well' => onWell == null ? null : WellCard(onTap: onWell!),
      'norm' => _NormStrip(sensors: s, onTap: onOpenChart),
      'day' => _DayBarsCard(station: station, onTap: onOpenChart),
      'tiles' => Column(children: [
          ValueListenableBuilder<List<HomeCard>>(
            valueListenable: HomeCards.cards,
            builder: (context, cards, _) => _grid([
              for (final (i, c) in cards.indexed)
                if (metricByKey(c.key) != null)
                  _tile(metricByKey(c.key)!, s, view: c.view, onLongPress: () => _cardMenu(context, i, s)),
              _AddCard(onTap: () => _addCard(context, s)),
            ]),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('Затисніть показник, щоб змінити його, вигляд чи порядок',
                textAlign: TextAlign.center, style: TextStyle(color: kMuted, fontSize: 11)),
          ),
        ]),
      _ => null,
    };
    return [
      CloudLinkBanner(station: station),
      for (final id in HomeOrder.order.value)
        if (!off.contains(id))
          if (card(id) case final w?) _HomeSlot(key: ValueKey('home/$id'), id: id, child: w),
      Wrap(
        key: const ValueKey('home/actions'),
        alignment: WrapAlignment.center,
        children: [
          if (onAll != null) TextButton.icon(onPressed: onAll, icon: const Icon(Icons.sensors), label: const Text('Усі датчики')),
          Builder(
            builder: (context) => TextButton.icon(
              onPressed: () => showHomeOrderEditor(context),
              icon: const Icon(Icons.swap_vert),
              label: const Text('Переставити картки'),
            ),
          ),
        ],
      ),
      Text(
        key: const ValueKey('home/updated'),
        _ago(station.state?['ts']),
        style: const TextStyle(color: kMuted, fontSize: 12),
        textAlign: TextAlign.center,
      ),
    ];
  }

  List<Widget> _full(Map<String, dynamic> s) => [
    for (final g in Group.values)
      if (metrics.any((m) => m.group == g && s[m.key] != null)) ...[
        SectionTitle(groupTitles[g]!),
        if (g == Group.dust)
          _DustCard(sensors: s, onTap: onOpenChart)
        else
          _grid([for (final m in metrics.where((m) => m.group == g && s[m.key] != null)) _tile(m, s)]),
      ],
    if (AppMode.showTags(station) && TagStore.tags.value.isNotEmpty) TagsSection(station: station, all: true),
    const SizedBox(height: 14),
    Text(
      _ago(station.state?['ts']),
      style: const TextStyle(color: kMuted, fontSize: 12),
      textAlign: TextAlign.center,
    ),
  ];

  static const _views = [('gauge', 'Шкала', Icons.speed), ('bars', 'Стовпчики', Icons.bar_chart), ('line', 'Графік', Icons.show_chart), ('number', 'Число', Icons.pin_outlined)];

  void _cardMenu(BuildContext context, int i, Map<String, dynamic> s) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => ValueListenableBuilder<List<HomeCard>>(
        valueListenable: HomeCards.cards,
        builder: (ctx, cards, _) {
          if (i >= cards.length) return const SizedBox.shrink();
          final c = cards[i];
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Картка: ${metricByKey(c.key)?.title ?? c.key}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                const SizedBox(height: 12),
                const Text('Що показувати', style: TextStyle(color: kMuted, fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final m in metrics.where((m) => s[m.key] != null))
                    ChoiceChip(label: Text(m.label), selected: m.key == c.key, onSelected: (_) => HomeCards.update(i, key: m.key)),
                ]),
                const SizedBox(height: 12),
                const Text('Вигляд', style: TextStyle(color: kMuted, fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  for (final (v, l, ic) in _views)
                    ChoiceChip(avatar: Icon(ic, size: 16), label: Text(l), selected: c.view == v, onSelected: (_) => HomeCards.update(i, view: v)),
                ]),
                const SizedBox(height: 12),
                Row(children: [
                  OutlinedButton.icon(
                    onPressed: i == 0 ? null : () { Navigator.pop(ctx); HomeCards.move(i, -1); },
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('Раніше'),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: i == cards.length - 1 ? null : () { Navigator.pop(ctx); HomeCards.move(i, 1); },
                    icon: const Icon(Icons.arrow_forward),
                    label: const Text('Пізніше'),
                  ),
                  const Spacer(),
                  TextButton.icon(
                    onPressed: () {
                      HomeCards.remove(i);
                      Navigator.pop(ctx);
                    },
                    icon: const Icon(Icons.visibility_off_outlined, color: kBad),
                    label: const Text('Сховати', style: TextStyle(color: kBad)),
                  ),
                ]),
                TextButton(
                  onPressed: () {
                    HomeCards.reset();
                    Navigator.pop(ctx);
                  },
                  child: const Text('Повернути показники як було спочатку'),
                ),
                TextButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    showHomeOrderEditor(context, focus: 'tiles');
                  },
                  icon: const Icon(Icons.swap_vert, size: 18),
                  label: const Text('Переставити картки Головної'),
                ),
              ]),
            ),
          );
        },
      ),
    );
  }

  void _addCard(BuildContext context, Map<String, dynamic> s) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Додати картку', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final m in metrics.where((m) => s[m.key] != null))
                ActionChip(
                  avatar: Icon(m.icon, size: 16, color: m.line),
                  label: Text(m.label),
                  onPressed: () {
                    HomeCards.add(m.key);
                    Navigator.pop(ctx);
                  },
                ),
            ]),
          ]),
        ),
      ),
    );
  }

  static String _spanName(int h) => switch (h) {
    1 => 'год',
    48 => '2 доби',
    _ => 'доба',
  };

  static (double, double)? _pressureScale(Map<String, String> st) {
    if (st['gauge_p_mode'] != 'manual') return null;
    final lo = double.tryParse(st['gauge_p_min'] ?? ''), hi = double.tryParse(st['gauge_p_max'] ?? '');
    return (lo != null && hi != null && hi > lo) ? (lo, hi) : null;
  }

  static String _ago(dynamic ts) {
    if (ts is! num) return '';
    final d = DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());
    String two(int v) => v.toString().padLeft(2, '0');
    return 'Оновлено ${two(d.hour)}:${two(d.minute)}:${two(d.second)} · торкніться показника — графік';
  }
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.sensors, required this.onChart});
  final Map<String, dynamic> sensors;
  final ValueChanged<String> onChart;
  @override
  Widget build(BuildContext context) {
    final v = airVerdict(sensors), ix = airIndex(sensors);
    if (v == null || ix == null) return const SizedBox.shrink();
    final (:title, :hint, :color, :icon) = v;
    final t = sensors['temperature'] as num?, h = sensors['humidity'] as num?;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(colors: [color.withValues(alpha: 0.28), kCard], begin: Alignment.topLeft, end: Alignment.bottomRight),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
       Row(
        children: [
          Icon(icon, size: 46, color: color),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: color),
                ),
                const SizedBox(height: 2),
                Text(hint, style: const TextStyle(color: kMuted)),
              ],
            ),
          ),
          if (t != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${t.toStringAsFixed(1)}°', style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
                if (h != null) Text('${h.toStringAsFixed(0)} %', style: const TextStyle(color: kMuted)),
              ],
            ),
        ],
       ),
       // загальний індекс за найгіршим показником — під оцінкою, торкнутись — графік цього показника
       Padding(
         padding: const EdgeInsets.only(left: 60, top: 8),
         child: AqiLine(index: ix, onTap: () => onChart(ix.culprit.key), info: culpritInfo(ix, sensors, onChart)),
       ),
      ]),
    );
  }
}

/// Картка Головної на своєму місці (порядок — HomeOrder; ключ — щоб стан картки їхав разом із нею).
/// Затиснути — аркуш «Картки Головної».
/// Мітки й показники мають своє довге натискання (перетягнути мітку, меню показника) — їх не чіпаємо.
class _HomeSlot extends StatelessWidget {
  const _HomeSlot({super.key, required this.id, required this.child});
  final String id;
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final w = Padding(padding: const EdgeInsets.only(bottom: 10), child: child);
    if (id == 'tags' || id == 'tiles') return w;
    return GestureDetector(
      onLongPress: () {
        Feedback.forLongPress(context);
        showHomeOrderEditor(context, focus: id);
      },
      child: w,
    );
  }
}

class _AddCard extends StatelessWidget {
  const _AddCard({required this.onTap});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Card(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: const Center(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.add_circle_outline, size: 32, color: kMuted),
              SizedBox(height: 6),
              Text('Додати картку', style: TextStyle(color: kMuted)),
            ]),
          ),
        ),
      );
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    this.view = 'gauge',
    this.day = const [],
    this.onLongPress,
    required this.m,
    required this.v,
    required this.spark,
    required this.onTap,
    this.fixed,
    this.style = GaugeStyle.scan,
    this.band,
    this.bandLabel,
    this.ranges,
  });
  final Metric m;
  final List<(double, double, int)>? ranges;
  final (double, double)? fixed;
  final GaugeStyle style;
  final (double, double)? band;
  final String? bandLabel;
  final num? v;
  final List<double>? spark;
  final VoidCallback onTap;
  final String view;
  final List<double> day;
  final VoidCallback? onLongPress;

  Widget _body() {
    final lv = normLevel(m.key, v) ?? 0;
    final col = m.key == 'pressure' ? Colors.white : normColors[lv];
    final num = FittedBox(
      fit: BoxFit.scaleDown,
      child: Text.rich(TextSpan(children: [
        TextSpan(text: m.fmt(v), style: TextStyle(fontSize: view == 'number' ? 40 : 26, fontWeight: FontWeight.w700, color: col)),
        if (m.unit.isNotEmpty) TextSpan(text: ' ${m.unit}', style: const TextStyle(fontSize: 13, color: kMuted)),
      ])),
    );
    switch (view) {
      case 'bars':
        return Column(children: [
          num,
          const SizedBox(height: 6),
          Expanded(child: day.length > 1 ? MiniBars(values: day, metric: m.key) : const SizedBox()),
          const Text('за добу', style: TextStyle(color: kMuted, fontSize: 10)),
        ]);
      case 'line':
        final sp = spark ?? const <double>[];
        return Column(children: [
          num,
          const SizedBox(height: 6),
          Expanded(child: sp.length > 1 ? Sparkline(sp, color: m.line) : const SizedBox()),
          const Text('за 6 год', style: TextStyle(color: kMuted, fontSize: 10)),
        ]);
      case 'number':
        final zi = m.zone(v);
        return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          num,
          if (zi != null) ...[
            const SizedBox(height: 6),
            Text(zoneNames[zi], style: TextStyle(color: zoneColors[zi], fontWeight: FontWeight.w600)),
          ],
          if (day.length > 1) ...[
            const SizedBox(height: 6),
            Text('доба: ${m.fmt(day.reduce(min))}–${m.fmt(day.reduce(max))}', style: const TextStyle(color: kMuted, fontSize: 11)),
          ],
        ]);
      default:
        return ArcGauge(m: m, value: v, history: spark, fixed: fixed, style: style, band: band, bandLabel: bandLabel, ranges: ranges);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sp = spark;
    String? trend;
    if (sp != null && sp.length > 3 && v != null) {
      final d = v! - sp[sp.length ~/ 2];
      final eps = m.digits == 0 ? 1 : 0.1;
      trend = d.abs() < eps ? '→' : (d > 0 ? '↗' : '↘');
    }
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            children: [
              Row(
                children: [
                  Icon(m.icon, size: 16, color: m.line),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      m.label,
                      style: const TextStyle(color: kMuted, fontSize: 13),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (trend != null) Text(trend, style: const TextStyle(color: kMuted)),
                ],
              ),
              const SizedBox(height: 4),
              Expanded(child: _body()),
            ],
          ),
        ),
      ),
    );
  }
}

/// Усі показники одним поглядом: крапка-світлофор + значення.
/// «Поза нормою»: згорнуто — заголовок і лише проблемні показники; тап — усі, акуратно по групах.
class _NormStrip extends StatefulWidget {
  const _NormStrip({required this.sensors, required this.onTap});
  final Map<String, dynamic> sensors;
  final ValueChanged<String> onTap;
  @override
  State<_NormStrip> createState() => _NormStripState();
}

class _NormStripState extends State<_NormStrip> {
  bool _open = Uri.base.queryParameters['norm'] == '1'; // ?norm=1 — розгорнуто (скріншоти демо)
  static const _levelNames = ['норма', 'увага', 'погано'];

  Widget _row(Metric m) {
    final v = widget.sensors[m.key] as num?;
    final lv = normLevel(m.key, v) ?? 0;
    final c = normColors[lv];
    return InkWell(
      onTap: () => widget.onTap(m.key),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 10),
          Expanded(
            child: Row(children: [
              Flexible(child: Text(m.label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14))),
              // поза нормою — пояснення: що це, звідки, на що впливає, що робити
              if (lv > 0) MetricInfoButton(metric: m, value: v, onChart: widget.onTap),
            ]),
          ),
          SizedBox(
            width: 64,
            child: Text(_levelNames[lv],
                textAlign: TextAlign.right, style: TextStyle(fontSize: 11, color: lv == 0 ? kMuted : c)),
          ),
          SizedBox(
            width: 96,
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: m.fmt(v), style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: lv == 0 ? null : c)),
                if (m.unit.isNotEmpty) TextSpan(text: ' ${m.unit}', style: const TextStyle(color: kMuted, fontSize: 11)),
              ]),
              textAlign: TextAlign.right,
            ),
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ms = metrics.where((m) => widget.sensors[m.key] != null && m.key != 'pm1_0' && m.key != 'pm4_0').toList();
    final badMs = ms.where((m) => (normLevel(m.key, widget.sensors[m.key] as num?) ?? 0) > 0).toList();
    final bad = badMs.length;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => _open = !_open),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(bad == 0 ? Icons.verified_outlined : Icons.info_outline, size: 18, color: bad == 0 ? kGood : kWarn),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  bad == 0 ? 'Усе в нормі · ${ms.length} показників' : 'Поза нормою: $bad з ${ms.length}',
                  style: TextStyle(fontWeight: FontWeight.w600, color: bad == 0 ? kGood : kWarn),
                ),
              ),
              Text(_open ? 'згорнути' : 'усі', style: const TextStyle(color: kMuted, fontSize: 12)),
              Icon(_open ? Icons.expand_less : Icons.expand_more, color: kMuted),
            ]),
            AnimatedSize(
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topCenter,
              child: !_open
                  ? (badMs.isEmpty
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Column(children: [for (final m in badMs) _row(m)]),
                        ))
                  : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      for (final g in Group.values)
                        if (ms.any((m) => m.group == g)) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 10, bottom: 2, left: 2),
                            child: Text(groupTitles[g]!.toUpperCase(),
                                style: const TextStyle(color: kMuted, fontSize: 11, letterSpacing: 1.1)),
                          ),
                          for (final (i, m) in ms.where((m) => m.group == g).indexed) ...[
                            if (i > 0) Divider(height: 1, color: kMuted.withValues(alpha: 0.12)),
                            _row(m),
                          ],
                        ],
                    ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Доба одним поглядом: для кожного головного показника — погодинні середні стовпчиками
/// кольору норми, останній стовпчик — значення зараз (той самий колір, що й число), поточне значення і частка часу в нормі.
class _DayBarsCard extends StatelessWidget {
  const _DayBarsCard({required this.station, required this.onTap});
  final Station station;
  final ValueChanged<String> onTap;
  static const keys = ['co2', 'pm2_5', 'voc_index', 'temperature', 'humidity', 'pressure'];

  @override
  Widget build(BuildContext context) {
    final s = (station.state?['sensors'] as Map?) ?? {};
    final rows = [
      for (final k in keys)
        if (s[k] != null && (station.day[k]?.length ?? 0) > 2) k,
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    final first = station.day[rows.first]!.first[0];
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(Icons.bar_chart, size: 18, color: kAccent),
                SizedBox(width: 6),
                Expanded(
                  child: Text('Остання доба', style: TextStyle(fontWeight: FontWeight.w600)),
                ),
                _Dot(kGood, 'норма'),
                SizedBox(width: 8),
                _Dot(kWarn, 'увага'),
                SizedBox(width: 8),
                _Dot(kBad, 'погано'),
              ],
            ),
            const SizedBox(height: 8),
            for (final k in rows) _row(k, (s[k] as num).toDouble()),
            Padding(
              padding: const EdgeInsets.only(top: 2, left: _lw, right: _vw),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_hh(first), style: const TextStyle(color: kMuted, fontSize: 10)),
                  const Text('зараз', style: TextStyle(color: kMuted, fontSize: 10)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static const double _lw = 78, _vw = 84;

  static String _hh(double ts) => '${DateTime.fromMillisecondsSinceEpoch((ts * 1000).round()).hour.toString().padLeft(2, '0')}:00';

  Widget _row(String k, double v) {
    final m = metricByKey(k)!;
    final vals = [...station.day[k]!.map((p) => p[1]), v];
    final lv = normLevel(k, v) ?? 0;
    final lo = vals.reduce(min), hi = vals.reduce(max);
    return InkWell(
      onTap: () => onTap(k),
      child: SizedBox(
        height: 40,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            SizedBox(
              width: _lw,
              child: Text(
                m.label,
                style: const TextStyle(color: kMuted, fontSize: 12),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: MiniBars(values: vals, metric: k),
              ),
            ),
            SizedBox(
              width: _vw,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: m.fmt(v),
                          style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14, color: k == 'pressure' ? null : normColors[lv]),
                        ),
                        if (m.unit.isNotEmpty)
                          TextSpan(
                            text: ' ${m.unit}',
                            style: const TextStyle(color: kMuted, fontSize: 10),
                          ),
                      ],
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                  ),
                  Text('${m.fmt(lo)}–${m.fmt(hi)}', maxLines: 1, softWrap: false, style: const TextStyle(color: kMuted, fontSize: 10)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.c, this.t);
  final Color c;
  final String t;
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(color: c, shape: BoxShape.circle),
      ),
      const SizedBox(width: 3),
      Text(t, style: const TextStyle(color: kMuted, fontSize: 10)),
    ],
  );
}

/// Пил: усі фракції однією карткою зі шкалами.
class _DustCard extends StatelessWidget {
  const _DustCard({required this.sensors, required this.onTap});
  final Map<String, dynamic> sensors;
  final ValueChanged<String> onTap;
  @override
  Widget build(BuildContext context) {
    final ms = metrics.where((m) => m.group == Group.dust && sensors[m.key] != null).toList();
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          children: [
            for (final m in ms)
              InkWell(
                onTap: () => onTap(m.key),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 56,
                        child: Text(m.label, style: const TextStyle(color: kMuted)),
                      ),
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: (((sensors[m.key] as num).toDouble()) / (m.levels![1] * 1.4)).clamp(0.02, 1.0),
                            minHeight: 8,
                            color: m.color(sensors[m.key] as num),
                            backgroundColor: const Color(0x22FFFFFF),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 96,
                        child: Text(
                          '${m.fmt(sensors[m.key] as num)} ${m.unit}',
                          textAlign: TextAlign.right,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _OutdoorCard extends StatelessWidget {
  const _OutdoorCard({required this.out, this.onAdd});
  final Map<String, dynamic>? out;

  /// Мітки ще немає — торкнутися, щоб знайти.
  final VoidCallback? onAdd;
  @override
  Widget build(BuildContext context) {
    final o = out;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
      onTap: o == null ? onAdd : null,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Icons.park_outlined, size: 34, color: o == null ? kMuted : kGood),
            const SizedBox(width: 14),
            Expanded(
              child: o == null
                  ? Text(
                      onAdd == null
                          ? 'Надворі: зовнішній датчик ще не підключено'
                          : 'Надворі: мітку ще не додано — торкніться, щоб знайти',
                      style: const TextStyle(color: kMuted))
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('Надворі', style: TextStyle(color: kMuted)),
                        Text(
                          '${(o['temperature'] as num?)?.toStringAsFixed(1) ?? '—'} °C   '
                          '${(o['humidity'] as num?)?.toStringAsFixed(0) ?? '—'} %',
                          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
                        ),
                        Text(
                          [
                            if (o['pressure'] != null) '${(o['pressure'] as num).toStringAsFixed(0)} гПа',
                            if (o['battery'] != null) 'батарея ${o['battery']}%',
                            if (o['rssi'] != null) '${o['rssi']} dBm',
                            if (o['age'] != null) '${o['age']} с тому',
                          ].join(' · '),
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      ),
    );
  }
}

// ─────────────────────── Пульт станції (було «Керування») ───────────────────────
class ControlTab extends StatefulWidget {
  const ControlTab({super.key, required this.station});
  final Station station;
  @override
  State<ControlTab> createState() => _ControlTabState();
}

String _schedSummary(Map<String, String> s) {
  final b = switch (s['bright_mode']) {
    'schedule' =>
      'яскравість ${s['bright_day'] ?? 100}% / ${s['bright_night'] ?? 30}% вночі ${s['bright_from'] ?? '23:00'}–${s['bright_to'] ?? '07:00'}',
    'daynight' => 'яскравість за сходом/заходом',
    _ => 'яскравість постійна',
  };
  final o = s['screen_off'] == '1' ? ', екран вимк. ${s['screen_off_from']}–${s['screen_off_to']}' : '';
  return '$b$o';
}

class _ControlTabState extends State<ControlTab> {
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final st = widget.station;
    final on = st.state?['display_on'] != false;
    final br = (_drag ?? (st.state?['brightness'] as num?)?.toDouble() ?? 80).clamp(5, 100).toDouble();
    final cur = st.state?['screen']?.toString();
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const SectionTitle('Екран'),
        Card(
          child: SwitchListTile(
            secondary: Icon(on ? Icons.monitor : Icons.desktop_access_disabled, color: on ? kAccent : kMuted),
            title: Text(on ? 'Екран увімкнено' : 'Екран вимкнено'),
            subtitle: const Text('Розклад продовжить діяти з наступного вікна'),
            value: on,
            onChanged: (v) => st.command('display', {'on': v}),
          ),
        ),
        const SizedBox(height: 10),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.brightness_6, color: kAccent),
                    const SizedBox(width: 12),
                    const Expanded(child: Text('Яскравість')),
                    Text('${br.round()} %', style: const TextStyle(fontWeight: FontWeight.w600)),
                  ],
                ),
                Slider(
                  value: br,
                  min: 5,
                  max: 100,
                  divisions: 19,
                  label: '${br.round()} %',
                  onChanged: (v) => setState(() => _drag = v),
                  onChangeEnd: (v) async {
                    await st.command('brightness', {'v': v.round()});
                    if (mounted) setState(() => _drag = null);
                  },
                ),
                const Text('Ручне значення вмикає режим «постійна». Розклад — у налаштуваннях станції (внизу).', style: TextStyle(color: kMuted, fontSize: 12)),
              ],
            ),
          ),
        ),
        const SectionTitle('Екрани станції'),
        // простий режим станції: великі «Повітря» й «Метеостанція» по черзі, вночі — нічний годинник
        if (st.settings.containsKey('simple_mode')) ...[
          Card(
            child: SwitchListTile(
              secondary: const Icon(Icons.auto_awesome_outlined, color: kAccent),
              title: const Text('Простий режим'),
              subtitle: Text(
                st.settings['simple_mode'] == '1'
                    ? '«Повітря» й «Метеостанція» по черзі'
                        '${st.settings['night_clock'] == '1' ? ', вночі годинник ${st.settings['night_from'] ?? ''}–${st.settings['night_to'] ?? ''}' : ''}'
                    : 'Великі «Повітря» й «Метеостанція», нічний годинник',
                style: const TextStyle(color: kMuted, fontSize: 12),
              ),
              value: st.settings['simple_mode'] == '1',
              onChanged: (v) => st.saveSettings({'simple_mode': v ? '1' : '0'}),
            ),
          ),
          const SizedBox(height: 10),
        ],
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                IconButton.filledTonal(onPressed: () => st.command('screen', {'to': 'prev'}), icon: const Icon(Icons.chevron_left)),
                Expanded(
                  child: Text(
                    cur == null ? '—' : screenName(cur),
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton.filledTonal(onPressed: () => st.command('screen', {'to': 'next'}), icon: const Icon(Icons.chevron_right)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in st.allScreenIds)
              ChoiceChip(label: Text(screenName(s)), selected: s == cur, onSelected: (_) => st.command('screen', {'to': s})),
          ],
        ),
        const SectionTitle('Автопрокрутка'),
        Card(
          child: SwitchListTile(
            secondary: const Icon(Icons.slideshow, color: kAccent),
            title: const Text('Перемикати екрани автоматично'),
            subtitle: Text('кожні ${st.settings['slideshow_sec'] ?? '15'} с'),
            value: st.settings['slideshow'] == '1',
            onChanged: (v) => st.saveSettings({'slideshow': v ? '1' : '0'}),
          ),
        ),
        const SizedBox(height: 16),
        // усе, що налаштовується надовго (розклад, екрани, вигляд, Wi-Fi, оновлення), — в одному місці
        Card(
          child: ListTile(
            leading: const Icon(Icons.settings_outlined, color: kAccent),
            title: const Text('Налаштування станції'),
            subtitle: Text('Розклад: ${_schedSummary(st.settings)} · екрани, вигляд, Wi-Fi',
                style: const TextStyle(color: kMuted, fontSize: 12)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openSettings(context, st, initial: 'station'),
          ),
        ),
      ],
    );
  }
}

// ─────────────────────────────── Розклад ───────────────────────────────
class ScheduleTab extends StatelessWidget {
  const ScheduleTab({super.key, required this.station});
  final Station station;

  @override
  Widget build(BuildContext context) {
    final s = station.settings;
    final mode = s['bright_mode'] ?? 'const';
    Future<void> time(String key) async {
      final t = await pickHHMM(context, s[key] ?? '00:00');
      if (t != null) await station.saveSettings({key: hhmm(t)});
    }

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const SectionTitle('Яскравість'),
        SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(
              value: 'const',
              label: FittedBox(child: Text('Постійна')),
            ),
            ButtonSegment(
              value: 'daynight',
              label: FittedBox(child: Text('День/ніч')),
            ),
            ButtonSegment(
              value: 'schedule',
              label: FittedBox(child: Text('Розклад')),
            ),
          ],
          selected: {mode},
          onSelectionChanged: (v) => station.saveSettings({'bright_mode': v.first}),
        ),
        const SizedBox(height: 10),
        Card(
          child: Column(
            children: [
              _PercentTile(
                icon: Icons.wb_sunny_outlined,
                title: mode == 'const' ? 'Яскравість' : 'Вдень',
                value: int.tryParse(s['bright_day'] ?? '') ?? 100,
                onChanged: (v) => station.saveSettings(mode == 'const' ? {'bright_day': '$v', 'bright_night': '$v'} : {'bright_day': '$v'}),
              ),
              if (mode != 'const')
                _PercentTile(
                  icon: Icons.nightlight_outlined,
                  title: 'Вночі',
                  value: int.tryParse(s['bright_night'] ?? '') ?? 30,
                  onChanged: (v) => station.saveSettings({'bright_night': '$v'}),
                ),
              if (mode == 'schedule') ...[
                ListTile(
                  leading: const Icon(Icons.bedtime_outlined),
                  title: const Text('Нічна яскравість з'),
                  trailing: Text(s['bright_from'] ?? '23:00', style: const TextStyle(fontSize: 18)),
                  onTap: () => time('bright_from'),
                ),
                ListTile(
                  leading: const Icon(Icons.alarm),
                  title: const Text('до'),
                  trailing: Text(s['bright_to'] ?? '07:00', style: const TextStyle(fontSize: 18)),
                  onTap: () => time('bright_to'),
                ),
              ],
              if (mode == 'daynight')
                const ListTile(
                  dense: true,
                  title: Text('Ніч — від заходу до сходу сонця (за координатами станції)', style: TextStyle(color: kMuted)),
                ),
            ],
          ),
        ),
        const SectionTitle('Вимикати екран'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.power_settings_new),
                title: const Text('Вимикати за розкладом'),
                value: s['screen_off'] == '1',
                onChanged: (v) => station.saveSettings({'screen_off': v ? '1' : '0'}),
              ),
              if (s['screen_off'] == '1') ...[
                ListTile(
                  leading: const Icon(Icons.bedtime_outlined),
                  title: const Text('Вимкнути о'),
                  trailing: Text(s['screen_off_from'] ?? '00:00', style: const TextStyle(fontSize: 18)),
                  onTap: () => time('screen_off_from'),
                ),
                ListTile(
                  leading: const Icon(Icons.alarm),
                  title: const Text('Увімкнути о'),
                  trailing: Text(s['screen_off_to'] ?? '06:00', style: const TextStyle(fontSize: 18)),
                  onTap: () => time('screen_off_to'),
                ),
                ListTile(
                  leading: const Icon(Icons.touch_app_outlined),
                  title: const Text('Дотик будить на'),
                  trailing: DropdownButton<String>(
                    value: const ['15', '30', '60', '120', '300'].contains(s['wake_sec']) ? s['wake_sec'] : '60',
                    underline: const SizedBox(),
                    items: const [
                      DropdownMenuItem(value: '15', child: Text('15 с')),
                      DropdownMenuItem(value: '30', child: Text('30 с')),
                      DropdownMenuItem(value: '60', child: Text('1 хв')),
                      DropdownMenuItem(value: '120', child: Text('2 хв')),
                      DropdownMenuItem(value: '300', child: Text('5 хв')),
                    ],
                    onChanged: (v) => station.saveSettings({'wake_sec': v!}),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SectionTitle('Автопрокрутка екранів'),
        Card(
          child: Column(
            children: [
              SwitchListTile(
                secondary: const Icon(Icons.slideshow),
                title: const Text('Увімкнена'),
                value: s['slideshow'] == '1',
                onChanged: (v) => station.saveSettings({'slideshow': v ? '1' : '0'}),
              ),
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: const Text('Інтервал'),
                trailing: DropdownButton<String>(
                  value: const ['5', '10', '15', '20', '30', '60', '120'].contains(s['slideshow_sec']) ? s['slideshow_sec'] : '15',
                  underline: const SizedBox(),
                  items: [
                    for (final v in const ['5', '10', '15', '20', '30', '60', '120']) DropdownMenuItem(value: v, child: Text('$v с')),
                  ],
                  onChanged: (v) => station.saveSettings({'slideshow_sec': v!}),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PercentTile extends StatefulWidget {
  const _PercentTile({required this.icon, required this.title, required this.value, required this.onChanged});
  final IconData icon;
  final String title;
  final int value;
  final ValueChanged<int> onChanged;
  @override
  State<_PercentTile> createState() => _PercentTileState();
}

class _PercentTileState extends State<_PercentTile> {
  double? _v;
  @override
  Widget build(BuildContext context) {
    final v = (_v ?? widget.value.toDouble()).clamp(5, 100).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: [
          Icon(widget.icon, color: kAccent),
          const SizedBox(width: 12),
          SizedBox(width: 82, child: Text(widget.title)),
          Expanded(
            child: Slider(
              value: v,
              min: 5,
              max: 100,
              divisions: 19,
              onChanged: (x) => setState(() => _v = x),
              onChangeEnd: (x) {
                widget.onChanged(x.round());
                setState(() => _v = null);
              },
            ),
          ),
          SizedBox(width: 44, child: Text('${v.round()}%', textAlign: TextAlign.right)),
        ],
      ),
    );
  }
}


/// Хто з ким з'єднаний — маленька схема в шапці: станція, телефон, сервер і зелені
/// стрілки там, де зв'язок є (сірі пунктирні — немає, жовті — перервався). Тап — подробиці.
class LinkBadge extends StatelessWidget {
  const LinkBadge({super.key, required this.station});
  final Station station;

  @override
  Widget build(BuildContext context) {
    final st = station;
    final m = LinkMapModel.of(st);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => showLinkMapSheet(context, st, extra: [
        if (st.offline) 'Показано збережені дані',
        if (st.offline && connector.diag.value != null) connector.diag.value!.title,
        if (connector.cloudError.value != null && m.ph == Link.off) 'Інтернет: ${connector.cloudError.value}',
      ]),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        child: LinkMapIcon(m),
      ),
    );
  }
}
