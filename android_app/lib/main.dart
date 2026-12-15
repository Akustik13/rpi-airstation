import 'package:material_ui/material_ui.dart';

import 'station.dart';
import 'transport/demo_transport.dart';
import 'ui/common.dart';
import 'ui/connect_page.dart';
import 'ui/home_page.dart';

void main() {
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
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AirStation',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: ListenableBuilder(
        listenable: station,
        builder: (context, _) =>
            station.connected ? HomePage(station: station) : ConnectPage(station: station),
      ),
    );
  }
}
