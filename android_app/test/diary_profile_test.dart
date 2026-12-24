import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:airstation_app/services/diary.dart';
import 'package:airstation_app/services/diary_checkin.dart';
import 'package:airstation_app/services/diary_demo.dart';
import 'package:airstation_app/ui/diary_page.dart';
import 'package:airstation_app/ui/diary_setup_page.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    Diary.fake = demoDiary;
  });

  test('rate always starts with well, max 6, unknown dropped', () {
    expect(DiaryProfile().rate, ['well', 'mood']);
    expect(DiaryProfile({'rate': ['headache', 'sleep']}).rate, ['well', 'headache', 'sleep']);
    expect(DiaryProfile({'rate': ['mood', 'bogus', 'headache', 'sleep', 'joints', 'well', 'eyes', 'irritable']}).rate,
        ['well', 'mood', 'headache', 'sleep', 'joints', 'eyes']);
    expect(DiaryProfile().report, 'off');
    expect(DiaryProfile().remind, isFalse);
  });

  test('allergy group is opt-in', () {
    expect(DiaryProfile().offEff, ['allergy']);
    expect(DiaryProfile({'conditions': ['allergy']}).offEff, isEmpty);
    expect(DiaryProfile({'beliefs': ['dust']}).offEff, isEmpty);
    expect(DiaryProfile({'track_on': ['allergy'], 'track_off': ['moon']}).offEff, ['moon']);
    expect(DiaryProfile({'off_eff': ['planets']}).offEff, ['planets']);
    expect(DiaryProfile({'off_eff': ['x'], 'done': 1}).toJson().containsKey('off_eff'), isFalse);
  });

  test('profile save caches and setupDone', () async {
    expect(await Diary.setupDone(), isFalse);
    final p = await Diary.saveProfile(DiaryProfile({'rate': ['headache'], 'remind': true}));
    expect(p.done, isTrue);
    expect((await Diary.cachedProfile()).rate, ['well', 'headache']);
    expect(await Diary.setupDone(), isTrue);
  });

  test('scores in body and entries', () {
    final b = Diary.body(well: 4, scores: {'headache': 2});
    expect(b['scores'], {'headache': 2});
    final e = DiaryEntry({'well': 4, 'scores': {'headache': 2}, 'tags': ['headache']});
    expect(e.scores, {'headache': 2});
    expect(e.needsAsk, isTrue); // головний біль «сильно» — погано
    expect(diaryScale('headache').$3[5], 'Немає');
  });

  test('reminder only in daytime and not more often than set', () {
    final h = 3600 * 1000;
    final noon = DateTime(2026, 12, 17, 12);
    final n = noon.millisecondsSinceEpoch;
    expect(DiaryNudges.remindDue(now: noon, lastEntryMs: n - 25 * h, lastRemindMs: 0, hours: 24), isTrue);
    expect(DiaryNudges.remindDue(now: noon, lastEntryMs: n - 5 * h, lastRemindMs: 0, hours: 24), isFalse);
    expect(DiaryNudges.remindDue(now: noon, lastEntryMs: n - 30 * h, lastRemindMs: n - 2 * h, hours: 24), isFalse);
    final night = DateTime(2026, 12, 17, 23);
    expect(
        DiaryNudges.remindDue(
            now: night, lastEntryMs: night.millisecondsSinceEpoch - 30 * h, lastRemindMs: 0, hours: 24),
        isFalse);
    expect(DiaryNudges.reportDue(now: noon, mode: 'week', lastReportMs: n - 7 * 24 * h), isTrue);
    expect(DiaryNudges.reportDue(now: noon, mode: 'week', lastReportMs: n - 3 * 24 * h), isFalse);
    expect(DiaryNudges.reportDue(now: noon, mode: 'off', lastReportMs: 0), isFalse);
  });

  test('report text', () {
    final now = DateTime(2026, 12, 17, 12);
    DiaryEntry e(int daysAgo, int w, Map<String, int> sc) => DiaryEntry({
          'ts': now.subtract(Duration(days: daysAgo)).millisecondsSinceEpoch ~/ 1000,
          'well': w,
          'scores': sc,
          'tags': [if ((sc['headache'] ?? 5) <= 3) 'headache'],
        });
    final es = [e(10, 2, {'headache': 2}), e(9, 2, {}), e(3, 4, {'headache': 3}), e(1, 4, {'headache': 5})];
    final (t, b) = DiaryNudges.reportText(es, DiaryInsights({'findings': []}),
        days: 7, now: now, rate: ['well', 'headache']);
    expect(t, 'Самопочуття за тиждень');
    expect(b, contains('Записів: 2.'));
    expect(b, contains('Самопочуття: 4,0 з 5 ↑ (було 2,0)'));
    expect(b, contains('Головний біль: 4,0 з 5'));
    expect(b, contains('головний біль — 1 раз'));
  });

  for (final w in [320.0, 360.0]) {
    testWidgets('diary page fits ${w.toInt()} dp', (t) async {
      t.view.physicalSize = Size(w * 3, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(const MaterialApp(home: DiaryPage()));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Зберегти'), findsOneWidget);
    });
  }

  testWidgets('setup page: condition suggests a scale, save returns profile', (t) async {
    t.view.physicalSize = const Size(360 * 3, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    DiaryProfile? got;
    await t.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => TextButton(
                onPressed: () async => got = await Navigator.push<DiaryProfile>(
                    c, MaterialPageRoute(builder: (_) => DiarySetupPage(initial: DiaryProfile()))),
                child: const Text('go')))));
    await t.tap(find.text('go'));
    for (var i = 0; i < 30 && find.byType(CircularProgressIndicator).evaluate().isNotEmpty; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final sc = find.byType(Scrollable).first;
    await t.scrollUntilVisible(find.text('Кава'), 200, scrollable: sc);
    await t.pumpAndSettle();
    // спорт 3+ разів на тиждень: той «3 і більше», що між «Спорт» і «Кава»
    final y0 = t.getTopLeft(find.text('Спорт, спортзал')).dy, y1 = t.getTopLeft(find.text('Кава')).dy;
    final sport = find.text('3 і більше').evaluate().firstWhere((e) {
      final y = t.getTopLeft(find.byElementPredicate((x) => x == e)).dy;
      return y > y0 && y < y1;
    });
    await t.ensureVisible(find.byElementPredicate((x) => x == sport));
    await t.pumpAndSettle();
    await t.tap(find.byElementPredicate((x) => x == sport));
    await t.pump();
    await t.scrollUntilVisible(find.text('🤕 Мігрені, головний біль'), 200, scrollable: sc);
    await t.pumpAndSettle();
    await t.tap(find.text('🤕 Мігрені, головний біль'));
    await t.pump();
    await t.tap(find.widgetWithText(TextButton, 'Зберегти'));
    for (var i = 0; i < 30 && got == null; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await t.pump();
    }
    await t.pumpAndSettle();
    expect(got?.rate, ['well', 'mood', 'headache']);
    expect(got?.beliefs, containsAll(['pressure', 'weather', 'air']));
    expect(got?.life('life_sport'), '3+');
    expect(got?.toJson()['extras'], ['x_sport']);
    expect(got?.done, isTrue);
  });

  test('reset clears profile cache', () async {
    await Diary.saveProfile(DiaryProfile({'rate': ['sleep']}));
    expect(await Diary.setupDone(), isTrue);
    expect(await Diary.reset(), 0);
    expect(await Diary.setupDone(), isFalse);
  });

  testWidgets('tap own entry fills the form for editing', (t) async {
    t.view.physicalSize = const Size(360 * 3, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: DiaryPage()));
    for (var i = 0; i < 10 && find.textContaining('Відмітки').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
      await t.pump(const Duration(milliseconds: 300));
    }
    final tiles = find.byIcon(Icons.edit_outlined);
    for (var i = 0; i < 20 && tiles.hitTestable().evaluate().isEmpty; i++) {
      await t.drag(find.byType(Scrollable).first, const Offset(0, -300));
      await t.pump(const Duration(milliseconds: 300));
    }
    await t.tap(tiles.hitTestable().first);
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(seconds: 1));
    expect(find.textContaining('Змінити запис', skipOffstage: false), findsOneWidget);
    expect(find.text('Зберегти зміни', skipOffstage: false), findsOneWidget);
  });

  test('widget bars: latest value of each scale today', () {
    final now = DateTime(2026, 12, 18, 15);
    DiaryEntry e(DateTime t, Map<String, dynamic> j) => DiaryEntry({'ts': t.millisecondsSinceEpoch ~/ 1000, ...j});
    final v = DiaryWidgetSync.todayValues([
      e(DateTime(2026, 12, 17, 22), {'well': 1}),
      e(DateTime(2026, 12, 18, 8), {'well': 3, 'scores': {'headache': 2}}),
      e(DateTime(2026, 12, 18, 12), {'well': 4, 'scores': {'sleep': 5}}),
    ], now: now);
    expect(v, {'well': 4, 'headache': 2, 'sleep': 5});
  });

  test('widget risk line: top risks and what to watch', () async {
    final d = await Diary.today();
    expect(d.widgetLine(), '🌡️ Тиск падає (−7,4 гПа за добу) · 🧲 Магнітна буря (Kp 5,7) · стежте: головний біль, втома, запаморочення');
    expect(d.top, 3);
    expect(DiaryToday(const {}).widgetLine(), '');
  });

  test('new entry with a symptom gets maybe-related hints', () async {
    final (e, queued) = await Diary.add(Diary.body(well: 2, tags: ['eyes']));
    expect(queued, false);
    expect(e!.maybe.single.causes.single.what, contains('сухе повітря'));
  });

  testWidgets('setup wizard: intro, steps with explanations, finish saves', (t) async {
    t.view.physicalSize = const Size(360 * 3, 2400);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    DiaryProfile? got;
    await t.pumpWidget(MaterialApp(
        home: Builder(
            builder: (c) => TextButton(
                onPressed: () async => got = await Navigator.push<DiaryProfile>(
                    c, MaterialPageRoute(builder: (_) => DiarySetupPage(initial: DiaryProfile(), wizard: true))),
                child: const Text('go')))));
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(find.text('Щоденник самопочуття'), findsOneWidget);
    await t.tap(find.text('Почнімо'));
    await t.pumpAndSettle();
    expect(find.text('Крок 1 з 11'), findsOneWidget);
    expect(find.textContaining('проактивний'), findsWidgets);
    await t.tap(find.textContaining('Активний'));
    await t.pump();
    for (var i = 0; i < 10; i++) {
      await t.tap(find.text('Далі'));
      await t.pumpAndSettle();
    }
    expect(find.text('Готово'), findsOneWidget);
    await t.tap(find.text('Готово'));
    for (var i = 0; i < 30 && got == null; i++) {
      await t.runAsync(() => Future.delayed(const Duration(milliseconds: 100)));
      await t.pump();
    }
    expect(got?.mode, 'active');
  });

  test('widget: pills taken today, in time order', () {
    final now = DateTime(2026, 12, 20, 21, 0);
    DiaryEntry e(DateTime t, List<String> tags) =>
        DiaryEntry({'ts': t.millisecondsSinceEpoch ~/ 1000, 'tags': tags});
    final m = DiaryWidgetSync.todayMeds([
      e(DateTime(2026, 12, 20, 19, 5), ['m_pain', 'headache']),
      e(DateTime(2026, 12, 20, 8, 30), ['m_allergy']),
      e(DateTime(2026, 12, 19, 22, 0), ['m_sleep']),
    ], now: now);
    expect(m['day'], '2026-12-20');
    expect([for (final i in m['items'] as List) '${i['k']} ${i['t']}'], ['m_allergy 08:30', 'm_pain 19:05']);
  });

  test('check-in: asks once per hour window, not right after an entry', () {
    final now = DateTime(2026, 12, 21, 14, 20);
    expect(DiaryCheckin.dueHour(now, [9, 14, 20], lastEntryMs: 0, asked: {}), 14);
    expect(DiaryCheckin.dueHour(now, [9, 14, 20], lastEntryMs: 0, asked: {'2026-12-21:14'}), isNull);
    final recent = DateTime(2026, 12, 21, 13, 30).millisecondsSinceEpoch;
    expect(DiaryCheckin.dueHour(now, [9, 14, 20], lastEntryMs: recent, asked: {}), isNull);
    expect(DiaryCheckin.dueHour(DateTime(2026, 12, 21, 16, 5), [9, 14, 20], lastEntryMs: 0, asked: {}), isNull);
    final b = DiaryCheckin.body(4, now, 'Slavik');
    expect(b['well'], 4);
    expect(b['src'], 'checkin');
  });

  test('profile: own meds and activities join the chips and names', () {
    final p = DiaryProfile({
      'own': [
        {'key': 'm_u1', 'name': 'Ібупрофен', 'emoji': '💊'},
        {'key': 'a_u1', 'name': 'Басейн', 'emoji': '🏊'},
      ],
      'checkins': [9, 20],
    });
    expect(p.meds.last.$2, 'Ібупрофен');
    expect(p.acts.last.$2, 'Басейн');
    expect(p.checkins, [9, 20]);
    diaryOwnNames['a_u1'] = ('Басейн', '🏊');
    expect(symptomLabel('a_u1'), '🏊 Басейн');
    diaryOwnNames.clear();
  });
}
