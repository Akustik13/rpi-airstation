import 'package:material_ui/material_ui.dart';

import '../services/air_sensor.dart';
import 'common.dart';

/// Довідка «Сенсори»: які датчики бувають, що кожен вимірює, що підтримує мітка AirSensor і сама станція,
/// як вибрати і як мітка передає дані. [current] — датчик відкритої мітки (підсвічується).
class SensorHelpPage extends StatelessWidget {
  const SensorHelpPage({super.key, this.current});
  final String? current;

  // (назва, що вимірює, опис, де працює)
  static const _tag = [
    ('BME280', ['T', 'RH', 'P'],
        'Найпоширеніший: температура ±1 °C, вологість ±3 %, тиск ±1 гПа. Дешевий і економний — найкращий вибір для мітки надворі.',
        'мітка'),
    ('BMP280', ['T', 'P'], 'Як BME280, але без вологості.', 'мітка, станція'),
    ('BME680', ['T', 'RH', 'P', 'Газ'],
        'Ще й «газ» — опір нагрітого шару, що падає від летких речовин (запахи, фарби, дим). Нагрівач витрачає '
            'помітно більше енергії, тому газ на мітці можна вимкнути в налаштуваннях.',
        'мітка'),
    ('BME688', ['T', 'RH', 'P', 'Газ'],
        'BME680 з «газовим сканером»: можна навчити розпізнавати конкретні запахи (Bosch AI Studio). У нас працює '
            'як BME680 — показує опір газу.',
        'мітка'),
    ('BME690', ['T', 'RH', 'P', 'Газ'], 'Нове покоління BME68x з точнішою компенсацією температури й тиску.', 'мітка'),
    ('BMP388', ['T', 'P'],
        'Точний барометр: зміну тиску бачить до ±0,08 гПа (близько 0,7 м висоти). Для висотоміра і прогнозу за тиском.',
        'мітка, станція'),
    ('BMP390', ['T', 'P'],
        'Покращений BMP388: зміну тиску бачить до ±0,03 гПа (близько 25 см висоти), дуже малий шум.',
        'мітка, станція'),
    ('BMP581', ['T', 'P'],
        'Найновіший барометр Bosch: абсолютна точність ±0,3 гПа, найменше споживання. Інша адреса на шині — 0x46/0x47.',
        'мітка, станція'),
    ('BMP585', ['T', 'P'],
        'BMP581 у корпусі з отвором і захистом від води — для місць, де датчик може намокнути.', 'мітка, станція'),
    ('AHT10', ['T', 'RH'],
        'Дешевий датчик температури й вологості без тиску (адреса 0x38; AHT20 теж підходить). Між вимірами сам '
            'засинає, тож батарею майже не їсть. На мітці — з прошивки 2.1.',
        'мітка'),
  ];

  static const _station = [
    ('SCD41', ['CO₂', 'T', 'RH'],
        'Справжній CO₂ (оптичний, не «розрахунковий»): показує, наскільки задушно в кімнаті. Адреса 0x62.'),
    ('SGP41', ['VOC', 'NOx'],
        'Індекси летких речовин і оксидів азоту 1–500 відносно звичайного повітря за добу (100 — як зазвичай). Адреса 0x59.'),
    ('SPS30', ['PM1', 'PM2.5', 'PM4', 'PM10'], 'Лазерний лічильник пилу, мкг/м³. Адреса 0x69.'),
    ('Барометр', ['T', 'P'],
        'BMP280, BME280, BMP388, BMP390, BMP581 або BMP585 на 0x76/0x77 чи 0x46/0x47 — станція визначає сама. '
            'Вологість станція бере з SCD41.'),
  ];

  static const _choose = [
    ('🌳 Погода надворі', 'BME280 — температура, вологість і тиск, батарея живе найдовше.'),
    ('🏠 Повітря в кімнаті', 'BME680 / BME688 / BME690 — ще й гази. Краще з живленням від мережі або з рідшими вимірами.'),
    ('⛰️ Точний тиск, висота', 'BMP390 або BMP581. BMP581 — найекономніший.'),
    ('💧 Може намокнути', 'BMP585.'),
    ('❌ Не підтримуються', 'Старі BMP180 / BMP085 і датчики інших виробників (SHT4x, DHT22) — мітка їх не бачить.'),
  ];

  @override
  Widget build(BuildContext context) {
    final cur = (current ?? '').toUpperCase();
    return Scaffold(
      appBar: AppBar(title: const Text('Сенсори')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          const SectionTitle('Мітка AirSensor (Bluetooth)'),
          _note('Мітка сама визначає один датчик Bosch або AHT10 на I2C (SCL — PB6, SDA — PB7, живлення 3,3 В) при ввімкненні '
              'або при наступному вимірі. BMP388 / BMP390 / BMP581 / BMP585 — з прошивки 1.7.'),
          for (final s in _tag) _sensor(s.$1, s.$2, s.$3, s.$4, s.$1 == cur),
          const SectionTitle('Станція (Raspberry Pi)'),
          for (final s in _station) _sensor(s.$1, s.$2, s.$3, 'станція', false),
          const SectionTitle('Що вибрати'),
          for (final c in _choose) _row(c.$1, c.$2),
          const SectionTitle('Автономність мітки'),
          _note('Режим роботи вибирається в налаштуваннях мітки одним натисканням і ставить разом, як часто міряти й '
              'слати пакет, потужність, світлодіод, газ і журнал. Що найбільше їсть батарею: нагрівач газового '
              'датчика (BME68x), часті пакети, висока потужність і світлодіод.'),
          for (final p in tagProfiles) _row(p.name, p.about),
          _note('Коли батарея сідає, мітка ще й сама економить: нижче порогу «низька» вимикає газ і світлодіод та міряє '
              'рідше, нижче «критично» міряє раз на 10 хв і не пише в пам\'ять.'),
          const SectionTitle('Як мітка передає дані'),
          _note('Мітка — Bluetooth-маячок: щосекунди (налаштовується) розсилає пакет BTHome з вимірами всім, хто слухає. '
              'Станція і телефон нічого не підключають, тому одну мітку чують одразу кілька пристроїв, а батарея '
              'витрачається найменше. Підключення буває лише коротко: прочитати чи змінити налаштування, забрати журнал, '
              'виставити годинник. Режим «лише після ввімкнення або магніту» взагалі закриває підключення до мітки.'),
          const SectionTitle('Оновлення прошивки мітки'),
          _note('З прошивки 1.9 мітку можна оновити по Bluetooth з телефона або через станцію: кнопка «Оновити прошивку» '
              'в картці мітки. Мітка на хвилину переходить в режим оновлення (ім\'я STM_OTA), приймає новий образ і '
              'перезапускається з ним. Журнал і налаштування лишаються. Якщо зв\'язок обірвався, оновлення можна повторити; '
              'якщо оновлення так і не почалось, мітка за 3 хв сама повертається до старої прошивки. '
              'Мітки з прошивкою до 1.9 один раз прошивають кабелем (ST-Link).'),
          const SizedBox(height: 8),
          _row('T · RH · P', 'температура · відносна вологість · атмосферний тиск'),
        ],
      ),
    );
  }

  Widget _sensor(String name, List<String> what, String text, String where, bool mine) => Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: kCard,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: mine ? kGood : Colors.white12, width: mine ? 2 : 1),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text(name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            if (mine) ...[
              const SizedBox(width: 8),
              const Text('на цій мітці', style: TextStyle(color: kGood, fontSize: 12)),
            ],
            const Spacer(),
            Text(where, style: const TextStyle(color: kMuted, fontSize: 12)),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 4, children: [
            for (final w in what)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                    color: kAccent.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
                child: Text(w, style: const TextStyle(color: kAccent, fontSize: 12)),
              ),
          ]),
          const SizedBox(height: 6),
          Text(text, style: const TextStyle(fontSize: 13, height: 1.35)),
        ]),
      );

  Widget _row(String a, String b) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 150, child: Text(a, style: const TextStyle(fontWeight: FontWeight.w600))),
          Expanded(child: Text(b, style: const TextStyle(fontSize: 13, height: 1.35))),
        ]),
      );

  Widget _note(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
        child: Text(t, style: const TextStyle(color: kMuted, fontSize: 13, height: 1.35)),
      );
}
