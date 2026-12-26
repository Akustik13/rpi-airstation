import 'package:airstation_app/services/diary.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('dry air warning: once a week, or when worse, or when it came back', () {
    final d0 = DateTime(2026, 12, 20, 9);
    var t = DiaryNudges.lastingMark({}, 'dry', 1, d0, said: true);
    for (var i = 1; i <= 3; i++) {
      final d = d0.add(Duration(days: i));
      expect(DiaryNudges.lastingFresh(t, 'dry', 1, d), isFalse);
      t = DiaryNudges.lastingMark(t, 'dry', 1, d, said: false);
    }
    expect(DiaryNudges.lastingFresh(t, 'dry', 2, d0.add(const Duration(days: 4))), isTrue);
    expect(DiaryNudges.lastingFresh(t, 'dry', 1, d0.add(const Duration(days: 6))), isTrue); // 2 days unseen
    expect(DiaryNudges.lastingFresh({}, 'storm', 1, d0), isTrue);
    final t3 = DiaryNudges.lastingMark({}, 'dry', 3, d0, said: true);
    // level 3 = likely for this person, not critically dry: still once a week
    expect(DiaryNudges.lastingFresh(t3, 'dry', 3, d0.add(const Duration(days: 1))), isFalse);
    final t4 = DiaryNudges.lastingMark(t3, 'dry', 3, d0.add(const Duration(days: 6)), said: false);
    expect(DiaryNudges.lastingFresh(t4, 'dry', 3, d0.add(const Duration(days: 7))), isTrue);
  });
}
