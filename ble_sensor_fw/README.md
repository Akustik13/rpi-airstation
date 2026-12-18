# AirSensor — BLE-датчик для AirStation (STM32WB1M)

Проста прошивка для плати TX_Beacon (модуль STM32WB1MMC): вимірює повітря датчиком
Bosch на I2C і шле дані як BLE-маячок у форматі **BTHome v2**, який вже розбирає
станція (`ext_sensor.py`).

## Що робить

- **Автодетект датчика** на I2C1 (PB6/PB7), адреси 0x76/0x77:
  - chip id 0x61 + variant 0x00/0x01 → **BME680 / BME688** (Bosch BME68x SensorAPI v4.4.8)
  - chip id 0x61 + variant 0x02 → **BME690** (Bosch BME69x SensorAPI v1.1.0 — нова компенсація T/P)
  - chip id 0x60 / 0x58 → **BME280 / BMP280** (власний драйвер)
  - акселерометр LIS2DW12 (0x19) ігнорується; його живлення PA3 увімкнене, щоб він не навантажував шину.
- **Напруга живлення** — через внутрішній VREFINT (без дільника; PB4 тримає дільник вимкненим).
  Відсоток батареї: лінійно між `batt_min_mv` і `batt_max_mv`.
- **Реклама BTHome v2** (UUID 0xFCD2): packet id, батарея %, температура, вологість,
  тиск, напруга — кожен параметр є стандартним об'єктом BTHome (id = назва, розмір,
  масштаб, одиниця), тож станція розбирає нові параметри без змін коду.
  **Додати параметр**: рядок у `k_params[]` (`Core/Src/params.c`, BTHome id з
  https://bthome.io/format/) + `Meas_Add(&m, id, raw)` у `_measure_and_publish()`.
  Якщо об'єкти не влазять в один пакет (31 B), вони діляться на кілька пакетів, що чергуються кожні 2 с.
- **Самоопис**: scan response = ім'я `AirSens` + manufacturer data 0xFFFF
  `"AS" ver fw sensor parts period(u16) caps(u16) gas_ohm(u32)` — модель датчика, прошивка,
  період і бітова маска параметрів; GATT `info` віддає те саме JSON-ом з одиницями.
  Повний опис формату — `docs/PROTOCOL.md` §7.
- **Режим конекту**: перші `conn_window_s` (120 с) після ввімкнення і після замикання
  геркона (PA0) маячок підключуваний (ADV_IND); далі — лише реклама (ADV_SCAN_IND).
  `conn_mode=1` — завжди підключуваний.
- **Світлодіод** PB0: 3 блимання при ввімкненні; короткий спалах на кожен новий пакет
  (`led_mode`: 0 вимк., 1 старт+передача, 2 тільки старт).
- Налаштування зберігаються у flash (сторінка 0x08021800, з HSEM-синхронізацією з CPU2).
- IWDG 30 с.
- **Енергозбереження**: між подіями CPU1 спить у **Stop1** (найглибший Stop на WB15/WB1M,
  Stop2 тут апаратно немає). Будить RTC (наступний вимір, кінець вікна конекту, LED,
  не рідше ніж раз на 20 с для IWDG), геркон (EXTI) і події BLE від CPU2. Тактування
  CPU1/CPU2 перемикається за схемою ST (HSEM 3/4, HSI після пробудження → HSE).
  Час сну міряється по RTC, тож таймери не «пливуть». Під час BLE-з'єднання — звичайний Sleep.
  CPU2 сам спить між рекламними подіями. Для відладки в Stop: збірка з `-DDEBUG_LOW_POWER`.

## GATT-сервіс налаштувань

Сервіс `6e5a0000-7b1c-4f3a-9a52-415253454e53`:

| UUID | Доступ | Формат |
|------|--------|--------|
| `6e5a0001-…` config | R/W, 16 B | `<BBHHBBBBHHH`: version, led_mode, adv_interval_ms, meas_period_s, tx_power, conn_mode, gas_enable, conn_window_s, batt_min_mv, batt_max_mv, heater_temp_c |
| `6e5a0002-…` live | R, 16 B | `<BBhHIIH`: тип датчика, прапорці, T×100, RH×100, P (Па), газ (Ом), VDD (мВ) |
| `6e5a0003-…` command | W, 1 B | 1 виміряти зараз, 2 перезавантаження, 3 заводські налаштування, 4 вийти з режиму конекту |
| `6e5a0004-…` info | R, JSON | `{"dev","fw","fmt":"bthome2","sensor","i2c","period","adv_ms","params":[[назва, bthome_id, одиниця]…]}` |

Значення за замовчуванням: реклама кожні 1000 мс, вимір кожні 30 с, tx_power 0x1F,
газ увімк. (нагрівач 300 °C, 100 мс), батарея 2.0–3.0 В.

## Збірка і прошивка

Потрібні STM32CubeIDE 1.19 (GCC + make) і STM32Cube_FW_WB_V1.23.0 — шляхи у `Makefile`.

```
make
make flash        # або flash.bat
```

Чип має вже містити FUS 2.1 і BLE full stack 1.23 @0x08022000 (перевірено на цій платі,
RDP Level 0, SFSA=0x44). Для чистого модуля спершу кроки 1–3 з
`TX_Beacon/Prodact/ST_Link_final/flash_production.bat`. Якщо CPU2 стоїть у FUS,
прошивка сама запускає BLE-стек (`SHCI_C2_FUS_StartWs`).

## Перевірка з ПК

```
pip install bleak
python tools/scan_airsensor.py 60          # слухати рекламу
python tools/airsensor_cfg.py              # прочитати налаштування (у вікні конекту)
python tools/airsensor_cfg.py meas_period_s=60 led_mode=2
```

Діагностика по SWD: структура `g_dbg` (є лічильники `stop_count` / `stop_ms`) (адресу дивись у `build/AirSensor.map`),
читати з зупинкою ядра: `STM32_Programmer_CLI -c port=SWD mode=HOTPLUG -halt -r32 <addr> 0x34 -run`.

## Далі

- Заміряти реальний струм (ST-Link V2 цього не вміє — потрібен мультиметр/PPK) і
  підібрати `adv_interval_ms` / `meas_period_s` під батарею.
- Станція: `ext_sensor.py` вже розбирає ці пакети; треба лише задати `ext_mac`
  (адреса маячка, напр. `E2:00:E1:16:E7:EB`).
