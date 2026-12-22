import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/tags_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Шапка: кожна мітка — своїм значком місця, зелена на зв'язку, сіра — коли її ніхто не чує.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Color? color(WidgetTester t, IconData i) => t.widget<Icon>(find.byIcon(i)).color;

  testWidgets('значки міток у шапці: зелені й сірі; вузько — без телефона, далі числа', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await TagStore.load();
      await TagStore.setAll([
        TagMeta('A', group: 'Спальня'),
        TagMeta('B', group: 'Ванна'),
        TagMeta('C', group: kOutdoorGroup, kind: 'outdoor'),
        TagMeta('D', group: kCarryGroup, kind: 'carry'),
      ]);
    });
    TagStore.heard.value = {'A': SensorSeen('A'), 'C': SensorSeen('C')};

    Future<void> show(double w) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: w, child: TagsHeaderBadge(station: Station())),
          ),
        ),
      ),
    );

    await show(200);
    expect(color(tester, Icons.bed_outlined), kGood);
    expect(color(tester, Icons.park_outlined), kGood);
    expect(color(tester, Icons.bathtub_outlined), kMuted);
    expect(color(tester, Icons.key_outlined), kMuted);
    expect(find.byIcon(Icons.smartphone), findsOneWidget);

    await show(88);
    expect(find.byIcon(Icons.smartphone), findsNothing);
    expect(find.byIcon(Icons.bed_outlined), findsOneWidget);

    await show(60);
    expect(find.byIcon(Icons.bed_outlined), findsNothing);
    expect(find.text('2'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
