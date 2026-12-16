import 'package:material_ui/material_ui.dart';

import 'services/alerts.dart';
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
  runApp(const AirStationApp());
}

class AirStationApp extends StatefulWidget {
  const AirStationApp({super.key});
  @override
  State<AirStationApp> createState() => _AirStationAppState();
}

class _AirStationAppState extends State<AirStationApp> {
  final station = Station();

  @override
  void initState() {
    super.initState();
    // Веб-перегляд: ?demo=1 одразу відкриває демо-режим.
    if (Uri.base.queryParameters.containsKey('demo')) station.connect(DemoTransport());
    Updater.check().catchError((_) => null);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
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
        Expanded(child: child!),
      ]),
      home: ListenableBuilder(
        listenable: station,
        builder: (context, _) =>
            station.connected ? HomePage(station: station) : ConnectPage(station: station),
      ),
    );
  }
}
