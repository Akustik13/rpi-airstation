import 'package:airstation_app/station.dart';
import 'package:airstation_app/transport/demo_transport.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:airstation_app/ui/frame_overlay_page.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('авто-місця як на станції: дані — той самий край навпроти, попередження — протилежний край по центру', () {
    expect(FrameOverlayPreview.positions({'photo_info_pos': 'bl'}), ('bl', 'br', 'tc'));
    expect(FrameOverlayPreview.positions({'photo_info_pos': 'tr'}), ('tr', 'tl', 'bc'));
    expect(FrameOverlayPreview.positions({'photo_info_pos': 'bl', 'photo_data_pos': 'tl', 'photo_alert_pos': 'br'}), (
      'bl',
      'tl',
      'br',
    ));
  });

  test('набори розпізнаються', () {
    for (final (id, _, _, m) in framePresets) {
      expect(currentPreset(m), id);
    }
    expect(currentPreset({'photo_info': '1', 'photo_alerts': '1'}), isNull);
    expect(frameSummary({'photo_info': '0', 'photo_alerts': '0', 'photo_caption': '0', 'photo_wx': '0'}), 'Лише фото');
    expect(
      frameSummary({'photo_info': '2', 'photo_alerts': '1', 'photo_caption': '0', 'photo_wx': '0'}),
      'годинник і дані · попередження',
    );
  });

  testWidgets('прев\'ю стоїть на місці, поки налаштування гортаються; лежачи — ліворуч', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final st = Station();
    await tester.runAsync(() => st.connect(DemoTransport()));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(),
        home: FrameOverlayPage(station: st),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    final preview = find.byType(FrameOverlayPreview);
    final top = tester.getTopLeft(preview).dy;
    expect(tester.getSize(preview).width, 400 - 32);

    final list = find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first;
    await tester.drag(list, const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.state<ScrollableState>(list).position.pixels, greaterThan(100));
    expect(tester.getTopLeft(preview).dy, top);

    // телефон лежить — прев'ю ліворуч, налаштування праворуч
    tester.view.physicalSize = const Size(900, 420);
    await tester.pump(const Duration(milliseconds: 300));
    final r = tester.getRect(preview);
    expect(r.right, lessThanOrEqualTo(900 * 0.45));
    expect(tester.getRect(find.byType(ListView)).left, greaterThanOrEqualTo(r.right));

    // низьке вікно стоячи — прев'ю вужче, щоб налаштуванням лишалось місце
    tester.view.physicalSize = const Size(420, 520);
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getSize(preview).height, lessThanOrEqualTo((520 - 56) * 0.45 + 1));
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 16));
    await tester.runAsync(() => st.disconnect());
  });
}
