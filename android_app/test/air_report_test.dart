import 'dart:convert';

import 'package:airstation_app/services/air_report.dart';
import 'package:airstation_app/services/air_report_demo.dart';
import 'package:airstation_app/services/diary_health.dart';
import 'package:airstation_app/services/whereabouts.dart';
import 'package:airstation_app/station.dart';
import 'package:airstation_app/ui/air_report_page.dart';
import 'package:airstation_app/ui/common.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() {
    AirReports.fake = null;
    DiaryHealth.fake = null;
    DiaryHealth.fakeBg = null;
  });

  group('коли надсилати', () {
    const w = Duration(hours: 4);
    DateTime t(int h, [int m = 0]) => DateTime(2026, 12, 24, h, m);
    test('раз на день, після своєї години і не надто пізно', () {
      expect(AirReports.due(t(7, 59), '08:00', null, w), isFalse);
      expect(AirReports.due(t(8, 10), '08:00', null, w), isTrue);
      expect(AirReports.due(t(8, 25), '08:00', '2026-12-24', w), isFalse);
      expect(AirReports.due(t(8, 25), '08:00', '2026-12-23', w), isTrue);
      expect(AirReports.due(t(12, 5), '08:00', null, w), isFalse);
    });

    test('увечері — один звіт, за найдовший період, що закінчився', () {
      expect(AirReports.eveningPeriod(DateTime(2026, 12, 24)), 'day');
      expect(AirReports.eveningPeriod(DateTime(2026, 12, 27)), 'week');
      expect(AirReports.eveningPeriod(DateTime(2026, 11, 30)), 'month');
      expect(AirReports.eveningPeriod(DateTime(2027, 1, 31)), 'month'); // неділя й кінець місяця
      expect(AirReports.eveningPeriod(DateTime(2026, 12, 31)), 'year');
    });

    test('ранковий — лише коли є що сказати саме вам', () {
      expect(AirReports.worthMorning({'short': '💡 Сон: 7–9 год', 'tip': {'why': 'general'}}), isFalse);
      expect(AirReports.worthMorning({'short': 'Буря', 'tip': {'why': 'today'}}), isTrue);
      expect(AirReports.worthMorning({'short': 'Вночі душно', 'night': {}}), isTrue);
      expect(AirReports.worthMorning({'short': '', 'night': {}}), isFalse);
    });

    test('сьогоднішній сон ще не прийшов — чекаємо, потім надсилаємо без нього', () async {
      var asked = 0;
      AirReports.fake = (k, q) async {
        asked++;
        return {'short': 'x', 'wait_sleep': true};
      };
      await AirReports.background(now: t(8, 5));
      await AirReports.background(now: t(9, 0));
      expect(asked, 2);
      await AirReports.background(now: t(10, 5));
      await AirReports.background(now: t(10, 20)); // уже надіслано
      expect(asked, 3);
    });
  });

  group('сон у ранковому сповіщенні', () {
    final now = DateTime(2026, 12, 25, 8, 5);
    const r = {
      'push': {
        'title': '☀️ Доброго ранку!',
        'lines': [
          {'k': 'tip', 'text': '💡 Порада'},
        ],
      },
    };
    Future<String?> gap(Map<String, Object> diag, String bg, {String? sleepDay}) {
      SharedPreferences.setMockInitialValues({
        DiaryHealth.onKey: true,
        DiaryHealth.diagKey: jsonEncode(diag),
        if (sleepDay != null) DiaryHealth.daysKey: jsonEncode([{'day': sleepDay, 'sleep_h': 7}]),
      });
      DiaryHealth.fakeBg = bg;
      return DiaryHealth.sleepGap(now: now);
    }

    test('чому його немає', () async {
      expect(await DiaryHealth.sleepGap(now: now), 'off');
      expect(await gap({'sleep_err': true}, 'ask'), 'bg');
      expect(await gap({'sleep_err': true}, 'none'), 'bg_none');
      expect(await gap({'sleep_err': true}, 'ok'), 'err');
      expect(await gap({}, 'ok', sleepDay: '2026-12-24'), 'wait');
      expect(await gap({}, 'ask', sleepDay: '2026-12-25'), isNull);
    });

    test('сповіщення каже про це першим рядком', () {
      expect(AirReports.morningText(r, 'bg').$2, '${AirReports.gapPush['bg']}\n💡 Порада');
      expect(AirReports.morningText(r, 'off').$2, '💡 Порада');
      expect(AirReports.morningText({'short': 'x'}, 'bg'), ('Доброго ранку', 'x')); // старий сервер
      final withSleep = {'push': {'title': 'T', 'lines': [{'k': 'sleep', 'text': '😴 7 год'}]}};
      expect(AirReports.morningText(withSleep, 'wait').$2, '😴 7 год');
    });

    test('після перерви перечитуємо пропущені дні', () {
      int ago(int d) => DiaryHealth.span(now.subtract(Duration(days: d)).millisecondsSinceEpoch, now);
      expect([DiaryHealth.span(0, now), ago(0), ago(5), ago(90)], [30, 3, 7, 30]);
    });
  });

  test('чи працював Bluetooth — іде на сервер', () {
    expect(WhereRow(1, bt: true).toJson()['bt'], 1);
    expect(WhereRow(1, bt: false).toJson()['bt'], 0);
    expect(WhereRow(1).toJson().containsKey('bt'), isFalse);
    expect(WhereRow.fromJson(WhereRow(1, bt: false).toJson()).bt, isFalse);
  });

  test('тривалість', () {
    expect([durText(40), durText(120), durText(130), durText(615)], ['40 хв', '2 год', '2 год 10 хв', '10 год']);
  });

  Future<void> open(WidgetTester t, String tab, {double width = 360}) async {
    t.view.physicalSize = Size(width, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: AirReportPage(station: Station(), initial: tab)));
    await t.pumpAndSettle();
  }

  testWidgets('сну немає: сторінка каже чому і дає кнопку дозволу', (t) async {
    SharedPreferences.setMockInitialValues({DiaryHealth.onKey: true, DiaryHealth.diagKey: '{"err":"x"}'});
    DiaryHealth.fakeBg = 'ask';
    AirReports.fake = (k, q) async => {...await airReportDemo(k, q), 'body': null};
    await open(t, 'morning', width: 320);
    expect(find.textContaining('Не вдалося прочитати сон'), findsOneWidget);
    expect(find.text('Дозволити у фоні'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final w in [320.0, 412.0]) {
    for (final tab in ['morning', ...AirReports.periods]) {
      testWidgets('$tab вміщається на ${w.round()}', (t) async {
        AirReports.fake = airReportDemo;
        await open(t, tab, width: w);
        expect(find.text(tab == 'morning' ? 'Порада дня' : 'Де ви були'.toUpperCase()), findsOneWidget);
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('торкання смуги дня показує час і місце', (t) async {
    AirReports.fake = airReportDemo;
    await open(t, 'day');
    final r = t.getRect(find.byType(DayStrip));
    await t.tapAt(Offset(r.left + 5, r.top + 50));
    await t.pump();
    expect(find.textContaining('00:'), findsWidgets);
    expect(find.textContaining('Спальня · повітря: добре'), findsOneWidget);
  });

  testWidgets('стовпчик тижня відкриває свій день', (t) async {
    final asked = <String>[];
    AirReports.fake = (k, q) {
      asked.add('${q['period']} ${q['date']}');
      return airReportDemo(k, q);
    };
    await open(t, 'week');
    final r = t.getRect(find.byType(AirBars));
    await t.tapAt(Offset(r.left + 45, r.top + 150)); // понеділок
    await t.pump();
    await t.tap(find.text('Відкрити'));
    await t.pumpAndSettle();
    final n = DateTime.now();
    expect(asked.last, 'day ${AirReports.dayKey(DateTime(n.year, n.month, n.day - n.weekday + 1))}');
  });

  testWidgets('немає даних і старий сервер — пояснення, а не порожнеча', (t) async {
    AirReports.fake = (k, q) async => {'ok': false, 'total': null};
    await open(t, 'day');
    expect(find.textContaining('телефон не повідомляв'), findsOneWidget);
    AirReports.fake = (k, q) async => throw const WhereException('old_server');
    await t.tap(find.text('Тиждень'));
    await t.pumpAndSettle();
    expect(find.textContaining('оновіть його'), findsOneWidget);
  });
}
