import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:airstation_app/services/diary.dart';
import 'package:airstation_app/services/diary_demo.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Diary.fake = demoDiary;
  });

  test('list and insights parse', () async {
    final l = await Diary.list();
    expect(l.entries.length, greaterThan(10));
    expect(l.me, isNull);
    final ins = await Diary.insights();
    expect(ins.ready, isTrue);
    expect(DiaryWidgetSync.tipText(ins), contains('тиск'));
  });

  test('tip before enough entries', () {
    final t = DiaryWidgetSync.tipText(DiaryInsights({'n': 3, 'need': 14, 'ready': false}));
    expect(t, contains('3 з 14'));
  });

  test('body carries time zone and nulls', () {
    final b = Diary.body(well: 4, at: DateTime(2026, 12, 17, 9, 30));
    expect(b['well'], 4);
    expect(b['mood'], isNull);
    expect(b['tz'], DateTime(2026, 12, 17, 9, 30).timeZoneOffset.inMinutes);
  });

  test('symptom label', () {
    expect(symptomLabel('headache'), '🤕 Головний біль');
    expect(symptomLabel('custom'), 'custom');
  });
}
