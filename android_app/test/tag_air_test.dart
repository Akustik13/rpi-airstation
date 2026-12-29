import 'dart:convert';

import 'package:airstation_app/services/air_sensor.dart';
import 'package:airstation_app/services/alerts.dart';
import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/services/whereabouts.dart';
import 'package:airstation_app/services/with_me.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Якість повітря з міток BME688 поза карткою «Зі мною»: сторінка мітки, звіти сервера, сповіщення.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const fob = 'AA:BB:CC:DD:B4:0C';
  final now = DateTime.now();
  final ts = now.millisecondsSinceEpoch ~/ 1000;

  SensorSeen heard() => SensorSeen(fob)
    ..seen = DateTime.fromMillisecondsSinceEpoch(ts * 1000)
    ..vals.addAll({'temperature': 17.6, 'humidity': 52, 'gas_resistance': 60000});
  void phone({int? iaq = 170, int? cal, int age = 0}) => WithMe.state.value = WithMeState(
    away: true,
    fob: WithMeFob(fob, ts: ts - age, vals: const {'gas_resistance': 60000}, iaq: iaq, cal: cal),
  );
  Map<String, Map> station(int age) => {
    fob: {
      'mac': fob, 'age': age, 'link': age > 60 ? 'lost' : 'ok',
      'vals': {'temperature': 23.0, 'gas_resistance': 200000, 'iaq': 30, 'eco2': 510, 'iaq_acc': 3},
    },
  };
  TagView view(Map<String, Map> ext) =>
      TagStore.viewsFrom(ext, {fob: heard()}, [TagMeta(fob)..kind = 'carry'], stateLag: 5, now: now).single;

  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => WithMe.state.value = const WithMeState());

  group('сторінка мітки', () {
    test('брелок понесли: оцінка телефона, а не давня станції', () {
      phone();
      final v = view(station(3 * 3600));
      expect([v.fromStation, v.values['iaq'], v.values['eco2']], [false, 170, FobAir.eco2Of(170)]);
    });
    test('телефон ще не має оцінки — давньої станції теж не показуємо', () {
      phone(iaq: null, cal: 0);
      final v = view(station(3 * 3600)).values;
      expect([v.containsKey('iaq'), v['iaq_cal']], [false, 0]);
      phone(age: 3600); // оцінка годинної давнини — не про ці виміри
      expect(view(station(3 * 3600)).values.containsKey('iaq'), isFalse);
    });
    test('станція чула щойно — її оцінка', () {
      phone();
      expect(view(station(30)).values['iaq'], 30);
    });
    test('не прив\'язаний до станції брелок теж має оцінку', () {
      phone();
      expect(view({}).values['iaq'], 170);
    });
  });

  test('на сервер іде оцінка брелока: журнал мітки і трек «Де я»', () {
    phone();
    final row = TagStore.toSend([view(station(3 * 3600))], {fob: heard()}, {}).single.$3;
    expect((row[2] as Map)['iaq'], 170);
    const other = 'AA:BB:CC:DD:00:01';
    final h = Whereabouts.withFobAir({
      fob: WhereHeard(fob, rssi: -50, kind: 'carry', vals: {'temperature': 17.6}),
      other: WhereHeard(other, vals: {'temperature': 20}),
    }, ts);
    expect([h[fob]!.vals['iaq'], h[fob]!.vals['temperature'], h[fob]!.kind, h[fob]!.rssi], [170, 17.6, 'carry', -50]);
    expect(h[other]!.vals, {'temperature': 20});
  });

  group('сповіщення', () {
    test('раз, коли стало погано; не повторює, поки погано; знову — після доброго і через 3 год', () {
      Map<String, dynamic>? s;
      bool step(num q, int t) {
        final (say, n) = Alerts.tagAirStep(s, q, 150, t);
        s = n;
        return say;
      }

      expect(step(120, ts), isFalse);
      expect(step(160, ts + 60), isTrue);
      expect(step(170, ts + 9 * 3600), isFalse, reason: 'і далі погано — уже казали');
      expect(step(140, ts + 9 * 3600 + 60), isFalse);
      expect(step(155, ts + 9 * 3600 + 120), isFalse, reason: 'хитання біля порогу');
      expect(step(100, ts + 10 * 3600), isFalse);
      expect(step(200, ts + 10 * 3600 + 60), isTrue);
      expect(step(100, ts + 10 * 3600 + 120), isFalse);
      expect(step(200, ts + 11 * 3600), isFalse, reason: 'не частіше, ніж раз на 3 год');
    });

    test('стан зберігається; вимкнені сповіщення мовчать', () async {
      await Alerts.checkTagAir('T1', 'Спальня', 180, now: now);
      final p = await SharedPreferences.getInstance();
      expect((jsonDecode(p.getString('alert_tag_air')!) as Map)['T1'], {'a': true, 't': ts});
      await p.setBool('alerts_on', false);
      await Alerts.checkTagAir('T2', 'Кухня', 180, now: now);
      expect((jsonDecode(p.getString('alert_tag_air')!) as Map).containsKey('T2'), isFalse);
    });

    test('лише свіжа відкалібрована мітка; не надворі й не там, де VOC міряє станція', () {
      TagView t(String mac, String room, String kind, Map<String, dynamic> vals, {int age = 10}) => TagView(
        TagMeta(mac)..kind = kind..group = room,
        vals: {'temperature': 20.0, ...vals}, age: age, phoneAge: age, phonePeriod: 2,
      );
      final rooms = Rooms.fromState(
        {'sensors': {'voc_index': 90, 'co2': 600}, 'name': 'Станція'},
        [
          t('B', 'Спальня', 'room', {'iaq': 180}),
          t('C', 'Кухня', 'room', {'iaq': 190, 'iaq_cal': 40}),
          t('D', 'Ванна', 'room', {'iaq': 190}, age: 9000),
          t('E', 'Вітальня', 'room', {'iaq': 190}),
          t('O', 'Надворі', 'outdoor', {'iaq': 190}),
          t('K', '', 'carry', {'iaq': 160}),
        ],
        room: 'Вітальня',
      );
      expect(Rooms.tagAir(rooms).toSet(), {('B', 'Спальня', 180), ('K', 'Біля вас', 160)});
    });
  });
}
