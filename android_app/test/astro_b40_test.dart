import 'package:airstation_app/services/astro_loc.dart';
import 'package:airstation_app/services/kp_phone.dart';
import 'package:airstation_app/services/weather_widget.dart';
import 'package:airstation_app/ui/astro_more.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('NOAA Kp: both array and object formats, forecast per day with slots', () {
    final now = DateTime.utc(2026, 12, 16, 12);
    final arr = [
      ['time_tag', 'Kp', 'a_running', 'station_count'],
      ['2026-12-16 06:00:00.000', '2.33', '9', '8'],
      ['2026-12-16 09:00:00.000', '5.67', '9', '8'],
    ];
    final obj = [
      {'time_tag': '2026-12-16T06:00:00', 'Kp': 2.33},
      {'time_tag': '2026-12-16T09:00:00', 'Kp': 5.67},
    ];
    final fc = [
      ['time_tag', 'kp', 'observed', 'noaa_scale'],
      ['2026-12-15 21:00:00', '3.00', 'observed', null],
      ['2026-12-17 00:00:00', '4.00', 'predicted', null],
      ['2026-12-17 03:00:00', '5.33', 'predicted', 'G1'],
    ];
    for (final rows in [arr, obj]) {
      final k = KpPhone.build(rows, fc, at: now);
      expect(k['now'], closeTo(5.67, 0.01));
      expect(k['storm'], 'G1');
      expect((k['hist'] as List).length, 2);
      final days = k['days'] as List;
      expect(days.length, 1);
      expect(days.first['date'], '2026-12-17');
      expect(days.first['max'], closeTo(5.33, 0.01));
      expect((days.first['slots'] as List).length, 2);
    }
    expect(KpPhone.status(3).$1, 'спокійно');
    expect(KpPhone.status(7.3).$2, 'G3');
    final g = KpPhone.buildGfz({
      'datetime': ['2026-12-16T06:00:00Z', '2026-12-16T09:00:00Z'],
      'Kp': [1.0, 2.0],
    })!;
    expect(g['now'], 2.0);
    expect(g['source'], 'phone_gfz');
  });

  test('location label and args', () {
    expect(AstroLoc.label({}), '📍 Місце станції');
    expect(AstroLoc.label({}, askedPhone: true), contains('6.83'));
    expect(
      AstroLoc.label({
        'location': {'name': 'Київ', 'lat': 50.45, 'lon': 30.52, 'source': 'station'},
      }),
      '📍 Київ · місце станції',
    );
    expect(
      AstroLoc.label({
        'location': {'name': 'Телефон', 'lat': 48.92, 'lon': 24.71, 'source': 'args'},
      }),
      '📍 48.92, 24.71 · місце телефону',
    );
    final a = AstroLoc.argsFor(48.92345, 24.71, const Duration(hours: 2));
    expect(a, {'lat': 48.923, 'lon': 24.71, 'name': 'Телефон', 'tz': 2.0});
  });

  test('storm in the tip + Kp timeline merges history and 3-hour forecast', () {
    final now = DateTime(2026, 12, 16, 12);
    final s = now.millisecondsSinceEpoch ~/ 1000;
    final a = {
      'kp': {
        'now': 3.0,
        'hist': [
          [s - 3 * 3600, 2.0],
          [s, 3.0],
        ],
        'days': [
          {
            'date': '2026-12-17',
            'max': 5.3,
            'slots': [
              {'ts': s - 3600, 'kp': 2.0}, // уже минуло — пропускаємо
              {'ts': s + 3 * 3600, 'kp': 4.0},
              {'ts': s + 6 * 3600, 'kp': 5.3},
            ],
            'storm': {'level': 'G1', 'label': 'Слабка буря', 'advice': 'Більше води'},
          },
        ],
      },
    };
    expect(stormTip(a, at: now), startsWith('🧲 Магнітне поле зараз спокійне, але сьогодні вдень можлива слабка буря G1.'));
    expect(stormTip(a, at: now), contains('Більше води'));
    final ser = KpTimeline.series((a['kp'] as Map).cast<String, dynamic>(), now: now);
    expect(ser.map((e) => e.$3), [false, false, true, true]);
    expect(
      stormTip({
        ...a,
        'storm': {'label': 'Буря', 'advice': 'Спокій'},
      }),
      '🧲 Буря: Спокій',
    );
    expect(
      kpSourceLabel({
        'kp': {'source': 'phone'},
      }),
      contains('телефону'),
    );
    expect(
      kpSourceLabel({
        'sources': {
          'kp': {'selected': 'gfz', 'used': 'noaa'},
        },
      }),
      contains('не відповіло'),
    );
  });

  test('weather widget: 4 day cells and pressure outlook', () {
    final fc = Forecast.parse({
      'daily': {
        'time': ['2026-12-16', '2026-12-17', '2026-12-18', '2026-12-19', '2026-12-20'],
        'weather_code': [0, 61, 3, 71, 0],
        'temperature_2m_max': [3.2, 1.0, -0.4, -2, 0],
        'temperature_2m_min': [-1.0, -2.6, -4, -8, -5],
        'precipitation_probability_max': [5, 80, 30, 60, 0],
        'precipitation_sum': [0, 4.2, 0.2, 12.4, 0],
      },
    });
    final c = WeatherSync.dayCells(fc, DateTime(2026, 12, 16, 10));
    expect(c['x_d0_name'], 'Сьог.');
    expect(c['x_d1_name'], 'Чт 17');
    expect(c['x_d1_pr'], '💧4.2 мм');
    expect(c['x_d2_pr'], '💧30%');
    expect(c['x_d3_pr'], '💧12 мм');
    expect(c['x_d0_pr'], '');
    expect(c.containsKey('x_d4_name'), isFalse);
    expect(WeatherSync.dayCells(null, DateTime(2026))['x_d0_name'], '');
    final t = DateTime(2026, 12, 16, 12);
    final pp = [for (var i = -6; i <= 24; i++) (t.add(Duration(hours: i)), 1010.0 + i * 0.5)];
    expect(WeatherSync.pressureOutlook(pp, t), 'росте ↗');
    expect(WeatherSync.pressureOutlook([for (final e in pp) (e.$1, 1010.0)], t), 'стабільний →');
  });

  test('astro widget: storm ahead goes first in the tip, location shown', () {
    final m = WeatherSync.composeStorm({
      'kp': 3.0,
      'status': 'спокійно',
      'days': [
        {
          'date': '2026-12-17',
          'max': 5.3,
          'storm': {'level': 'G1', 'label': 'Слабка буря', 'advice': 'Більше води'},
        },
      ],
      'tip': 'Провітрюйте',
      'loc': '📍 Київ · місце станції',
      'kpsrc': 'GFZ',
    }, at: DateTime(2026, 12, 16, 12));
    expect(m['k_tip'], startsWith('⚠️ 17.12: Більше води'));
    expect(m['k_tip'], contains('Провітрюйте'));
    expect(m['k_loc'], '📍 Київ · місце станції · Kp: GFZ');
  });
}
