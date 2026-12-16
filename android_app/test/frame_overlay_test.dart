import 'package:airstation_app/ui/frame_overlay_page.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
