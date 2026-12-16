import 'package:airstation_app/services/home_widget_sync.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('віджет: підсумок і показники', () {
    final w = HomeWidgetSync.compose({
      'name': 'AirStation',
      'sensors': {'co2': 1450, 'temperature': 22.36, 'humidity': 41.2, 'pm2_5': 3.0, 'voc_index': 90},
    }, at: DateTime(2026, 12, 16, 9, 5));
    expect(w['w_co2'], '1450');
    expect(w['w_t'], '22.4');
    expect(w['w_h'], '41');
    expect(w['w_time'], '09:05');
    expect(int.parse(w['w_level']!), greaterThan(0));
    expect(w['w_note'], contains('CO'));
  });
  test('віджет: усе в нормі', () {
    final w = HomeWidgetSync.compose({
      'sensors': {'co2': 600, 'temperature': 22, 'humidity': 45},
    });
    expect(w['w_note'], 'Усе в нормі');
    expect(w['w_status'], 'Повітря чисте');
  });
}
