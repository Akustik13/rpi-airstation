import 'package:airstation_app/services/home_layout.dart';
import 'package:airstation_app/services/rooms.dart';
import 'package:airstation_app/services/tag_store.dart';
import 'package:airstation_app/station.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

TagView tag(String mac, String group, String kind, Map<String, dynamic> vals, {int age = 10}) =>
    TagView(TagMeta(mac)..group = group..kind = kind, vals: vals, age: age, phoneAge: age, phonePeriod: 2);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('станція — джерело у своїй кімнаті; мітки тієї ж кімнати доповнюють її', () {
    final st = Station()
      ..state = {
        'name': 'AirStation',
        'room': 'Вітальня',
        'sensors': {'temperature': 22.0, 'humidity': 40, 'co2': 1400},
      };
    final rooms = Rooms.build([st], tags: [
      tag('AA:00:00:00:00:01', 'вітальня', 'room', {'temperature': 23.5, 'pressure': 1000}),
      tag('AA:00:00:00:00:02', 'Спальня', 'room', {'temperature': 19.0, 'humidity': 65}),
      tag('AA:00:00:00:00:03', '', 'outdoor', {'temperature': -3.0}),
      tag('AA:00:00:00:00:04', '', 'carry', {'temperature': 30.0}),
    ]);
    final names = rooms.map((r) => r.title).toList();
    expect(names.first, 'Вітальня'); // кімната станції — першою
    expect(names, containsAll(['Спальня', 'Надворі', 'З собою']));
    expect(names.last, 'З собою');
    final living = rooms.first;
    expect(living.sources.length, 2);
    expect(living.hasStation, isTrue);
    expect(living.best['co2']!.$1, 1400);
    expect(living.best['pressure']!.$1, 1000); // чого немає в станції — з мітки
    // станція не на зв'язку (тест без транспорту): її CO₂ не оцінюється — найгірша спальня з вологістю 65 %
    final w = Rooms.worst(rooms)!;
    expect(w.$2.title, 'Спальня');
    expect(w.$3, 'humidity');
    expect(Rooms.advice(w.$1, w.$2, w.$3), 'Спальня: Вологість 65% — волого — провітрити');
    // надворі мороз — не «поза нормою кімнати»
    expect(rooms.firstWhere((r) => r.outdoor).worst, isNull);
  });

  test('без кімнати станції — окрема «Без кімнати»', () {
    final st = Station()..state = {'sensors': {'co2': 600}};
    final rooms = Rooms.build([st], tags: const []);
    expect(rooms.single.title, 'Без кімнати');
    expect(rooms.single.hasStation, isTrue);
  });

  test('вигляд «Дім» (кімнати) є серед виглядів Головної', () async {
    await HomeLayout.setLayout('rooms');
    expect(HomeLayout.layout.value, 'rooms');
    expect(HomeLayout.names['rooms'], 'Дім');
  });

  test('стан станції з room запам\'ятовується для фону', () async {
    final st = Station()..state = {'room': 'Кабінет', 'sensors': {}};
    Rooms.attach(st);
    expect(Rooms.supported(st), isTrue);
    expect(Rooms.stationRoom.value, 'Кабінет');
    await Future<void>.delayed(Duration.zero);
    expect((await SharedPreferences.getInstance()).getString('station_room'), 'Кабінет');
  });
}
