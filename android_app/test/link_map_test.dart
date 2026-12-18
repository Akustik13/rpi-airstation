import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/link_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('схема «Хто з ким з\'єднаний» показує мітки і хто їх чує', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final st = Station();
    TagStore.attach(st);
    await tester.runAsync(() async {
      await st.connect(DemoTransport());
      for (var i = 0; i < 50 && TagStore.tags.value.length < 5; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    expect(TagStore.inDemo, isTrue);
    // у шапці — як було, без міток (поруч окремі крапки міток)
    expect(LinkMapModel.of(st).tags, 0);
    final m = LinkMapModel.of(st, withTags: true);
    expect(m.tags, greaterThan(1));
    // у демо станція чує не всі прив'язані мітки — жовта стрілка
    expect(m.tagSt, Link.lost);

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    showLinkMapSheet(ctx, st);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('Мітки → станція: чує'), findsOneWidget);
    expect(find.textContaining('Мітки → телефон'), findsOneWidget);
    for (final v in m.tagViews) {
      expect(find.textContaining('${v.title} — '), findsOneWidget);
    }
    expect(find.textContaining('стрілка йде від мітки'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // телефон почув мітку, яку станція загубила, — стрілка до телефона зелена
    final lost = m.tagViews.firstWhere((v) => v.station && !v.stationHears && !v.carry);
    TagStore.demoPhoneHears(lost.mac, {...lost.vals, 'temperature': 22.4});
    await tester.pump(const Duration(milliseconds: 300));
    expect(LinkMapModel.of(st, withTags: true).tagViews.firstWhere((v) => v.mac == lost.mac).phoneHears, isTrue);
    expect(find.textContaining('${lost.title} — лише телефон'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => st.disconnect());
  });
}
