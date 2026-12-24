import 'package:airstation_app/services/diary_checkin.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('check-in answer is confirmed in the same notification', () {
    expect(DiaryCheckin.confirmText('😐 Так собі', '11:18', Saved.server).$1, 'Записано: 😐 Так собі, 11:18');
    expect(DiaryCheckin.confirmText('😐 Так собі', '11:18', Saved.queued).$1, startsWith('Збережено на телефоні'));
    expect(DiaryCheckin.confirmText('😐 Так собі', '', Saved.failed).$1, 'Не вдалося записати відмітку');
  });
}
