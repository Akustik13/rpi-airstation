import 'package:material_ui/material_ui.dart';

import 'services/alerts.dart';
import 'services/connector.dart';
import 'services/home_cards.dart';
import 'services/keep_alive.dart';
import 'services/share_in.dart';
import 'ui/settings_home.dart' show loadMenuLevel;
import 'services/update_check.dart';
import 'station.dart';
import 'transport/demo_transport.dart';
import 'ui/common.dart';
import 'ui/connect_page.dart';
import 'ui/home_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  Alerts.init();
  loadMenuLevel();
  HomeCards.load();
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

  @override
  void initState() {
    super.initState();
    connector = Connector(station);
    final q = Uri.base.queryParameters;
    // Веб-перегляд: ?demo=1 одразу відкриває демо-режим, ?offline=1 — архівний режим.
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
      // Спершу показуємо архів (якщо є), паралельно шукаємо станцію: сервер → Bluetooth.
      station.loadCache().then((_) => connector.run());
    }
    ShareIn.init(nav, station);
    WidgetsBinding.instance.addObserver(this);
    Updater.check().catchError((_) => null);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // повернулись у додаток без зв'язку — пробуємо одразу
    if (s == AppLifecycleState.resumed && connector.enabled && (station.offline || station.lost)) connector.run();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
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
          builder: (context, u, _) => u == null
              ? const SizedBox.shrink()
              : Material(
                  color: const Color(0xFF12324A),
                  child: SafeArea(
                    bottom: false,
                    child: ListTile(
                      leading: const Icon(Icons.system_update, color: kAccent),
                      title: Text('Нова версія додатка (збірка ${u.build})'),
                      subtitle: const Text('Завантажте APK і встановіть поверх поточного'),
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        TextButton(onPressed: () => Updater.skip(u), child: const Text('Пізніше')),
                        FilledButton(onPressed: () => Updater.download(u), child: const Text('Оновити')),
                      ]),
                    ),
                  ),
                ),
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
      home: ListenableBuilder(
        listenable: station,
        builder: (context, _) =>
            station.showHome ? HomePage(station: station) : ConnectPage(station: station),
      ),
    );
  }
}
