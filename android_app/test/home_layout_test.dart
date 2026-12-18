import 'package:airstation_app/services/home_layout.dart';
import 'package:airstation_app/ui/home_layouts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('HomeLayout: вигляд і плитки зберігаються, порядок — перетягуванням', () async {
    SharedPreferences.setMockInitialValues({});
    await HomeLayout.setLayout('tiles');
    await HomeLayout.setLayout('nonsense');
    expect(HomeLayout.layout.value, 'tiles');

    await HomeLayout.setTiles(['m:co2', 'c:display', 'm:pm2_5', 'c:frame']);
    await HomeLayout.moveTo('c:frame', 'm:co2'); // назад — стає перед ціллю
    expect(HomeLayout.tiles.value, ['c:frame', 'm:co2', 'c:display', 'm:pm2_5']);
    await HomeLayout.moveTo('m:co2', 'm:pm2_5'); // уперед — після цілі
    expect(HomeLayout.tiles.value, ['c:frame', 'c:display', 'm:pm2_5', 'm:co2']);
    await HomeLayout.add('m:co2'); // без дублів
    await HomeLayout.add('c:bright');
    await HomeLayout.remove('c:display');
    expect(HomeLayout.tiles.value, ['c:frame', 'm:pm2_5', 'm:co2', 'c:bright']);

    HomeLayout.layout.value = 'overview';
    HomeLayout.tiles.value = [];
    await HomeLayout.load();
    expect(HomeLayout.layout.value, 'tiles');
    expect(HomeLayout.tiles.value, ['c:frame', 'm:pm2_5', 'm:co2', 'c:bright']);
    await HomeLayout.reset();
    expect(HomeLayout.tiles.value, HomeLayout.defaultTiles);
  });

  test('Оцінка повітря і слово стану показника', () {
    expect(airVerdict({'co2': 600, 'pm2_5': 5})!.title, 'Повітря чисте');
    final bad = airVerdict({'co2': 1500, 'pm2_5': 5})!;
    expect(bad.title, 'Повітря погане');
    expect(bad.hint, contains('CO₂'));
    expect(airVerdict({'temperature': 21}), isNull);
    expect(metricState('temperature', 21)!.$1, 'комфорт');
    expect(metricState('humidity', 25)!.$1, 'сухо');
    expect(metricState('co2', 900)!.$1, 'посередньо');
    expect(metricState('pressure', 1013), isNull);
    expect(metricState('co2', null), isNull);
  });
}
