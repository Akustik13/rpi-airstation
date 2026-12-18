# AirStation — протокол дистанційного керування (v1)

Один і той самий JSON-протокол працює через **Bluetooth LE** (телефон поруч)
і через **хмару (MQTT)** (телефон будь-де). Додаток Android (`android_app/`)
і станція (`remote_api.py`) говорять однаковими повідомленнями, змінюється
лише «труба» (transport).

```
 Телефон (Flutter)                         Raspberry Pi 5 (AirStation)
 ┌──────────────┐   BLE (Nordic UART)     ┌───────────────┐
 │ BleTransport │◄───────────────────────►│ ble_server.py │──┐
 └──────────────┘                         └───────────────┘  │   ┌──────────────┐
 ┌──────────────┐   MQTT over TLS         ┌───────────────┐  ├──►│ remote_api.py│──► HOOKS у main.py
 │CloudTransport│◄──► брокер (хмара) ◄───►│ cloud_link.py │──┘   └──────────────┘    (екран, яскравість,
 └──────────────┘                         └───────────────┘                        сенсори, db)
                                                 ▲
 STM32 + BLE (зовнішній датчик) ── BTHome-реклама┘  (ext_sensor.py, план — див. §6)
```

## 1. Формат повідомлень

Кожне повідомлення — один JSON-об'єкт UTF-8.

**Запит (телефон → станція):**
```json
{"id": 17, "op": "settings_set", "args": {"values": {"bright_mode": "schedule"}}, "pin": "1234"}
```
- `id` — довільне ціле, станція повертає його у відповіді.
- `op` — операція (таблиця нижче).
- `args` — аргументи (може бути відсутнє).
- `pin` — лише якщо на станції задано `remote_pin` (див. §4). Можна один раз зробити `auth`.

**Відповідь (станція → телефон):**
```json
{"id": 17, "ok": true, "data": {...}}
{"id": 17, "ok": false, "err": "bad_pin"}
```

**Подія (станція → телефон, без запиту):**
```json
{"ev": "state", "data": { ...як у op=state... }}
```

## 2. Операції

| op | args | data у відповіді | Пише? |
|----|------|------------------|-------|
| `hello` | — | `{proto:1, name, ver, caps:[...], auth_required:bool, status:{ble, cloud}}` | ні |
| `auth` | `{pin}` | `{}` (далі в цьому з'єднанні PIN не потрібен) | ні |
| `state` | — | знімок стану (§3) | ні |
| `screens` | — | `{current, list:[...]}` | ні |
| `screen` | `{to: "air" \| "next" \| "prev"}` | `{current}` | так |
| `display` | `{on: true/false}` | `{on}` | так |
| `brightness` | `{v: 5..100}` | `{v}` (ставить `bright_mode=const`) | так |
| `settings_get` | `{keys:[...]}` (необов.) | `{key: value, ...}` — лише дозволені ключі | ні |
| `settings_set` | `{values:{key: value}}` | `{applied:{...}, rejected:{key: reason}}` | так |
| `history` | `{key:"co2", hours:24, points:120}` | `{key, pts:[[ts, v], ...]}` | ні |
| `subscribe` | `{interval: 2..60}` | `{interval}` — станція шле `ev:state` | ні |
| `unsubscribe` | — | `{}` | ні |
| `gauge_reset` | — | `{}` — скинути запам'ятовані мін/макс стрілок | так |
| `ping` | — | `{t}` | ні |
| `astro` | — | `{moon:{illum %, age_d, phase 0..1, idx, name, waxing}, sun:{rise, set}, kp:{now, status, storm, hist:[[ts,kp]], days:[{date,max}], updated}, aurora:{possible, need_kp, text}, retro:[{planet, glyph, from, to, days_left, progress, phase, area, advice}], forecast, tip, disclaimer}` | ні |
| `settings_schema` | — | `{items:[{key, group, title, type: choice\|bool\|int\|float\|text\|time\|secret\|csv\|action, options:[[v, label]], min, max, step, unit, hint, restart, confirm, value}]}` у порядку меню (v6.45) | ні |
| `action` | `{name}` — `gauge_reset`, `wx_refresh`, `ble_test`, `ble_fix`, `ble_restart`, `ota_check`, `ota_apply`, `reboot` | `{done, result?}` | так |
| `diag` | `{run:true}` (необов. — заново виконати самоперевірку) | `{ble:{state, detail, hint, address, clients, bluez, checks:[{id, ok, title, detail}], log:[...]}, status}` | ні |

`subscribe` по BLE діє, поки телефон пише хоч щось раз на 90 с (додаток шле `ping` кожні 30 с).

## 3. Знімок стану (`state`)

```json
{
  "ts": 1765826400.0,
  "ver": "6.39",
  "name": "AirStation",
  "screen": "air",
  "display_on": true,
  "brightness": 80,
  "sensors": {"temperature": 22.4, "humidity": 41.0, "pressure": 1013.2, "co2": 612,
              "voc_index": 98, "nox_index": 1, "pm1_0": 2.1, "pm2_5": 3.4, "pm4_0": 3.9, "pm10": 4.2},
  "outdoor": {"temperature": -3.1, "humidity": 80, "battery": 92, "rssi": -71, "age": 12},
  "status": {"ble": "connected", "cloud": "off"}
}
```
`outdoor` — `null`, поки немає свіжих (< 10 хв) даних від зовнішнього датчика.

`status` (v6.41) — стан модулів зв'язку станції:
* `ble`: `off` (вимкнено, `ble_ctl=0`) · `starting` · `advertising` (реклама, чекає телефон) ·
  `connected` (є підключений клієнт або команда за останні 90 с) · `no_lib` · `error: <текст>`
* `cloud`: `off` · `connecting` · `connected` · `no_lib` · `error: <текст>`

Нові налаштування v6.41: `gauge_p_mode` (`auto`/`manual`), `gauge_p_min`, `gauge_p_max` (hPa),
`ptrend_h` (`1`/`2`/`3`/`6` — скільки годин в одному стовпчику гістограми тиску),
`gauge_p_span` (`1`/`24`/`48` — за скільки годин внутрішня дуга барометра показує мін–макс тиску),
`wx_provider` (`om_best` / `om_icon` DWD ICON / `om_ecmwf` / `om_gfs` / `metno` MET Norway — джерело прогнозу погоди; v6.44),
`gauge_style` (`needle` — стрілка як у RadiaCode Scan / `arc` — лише сегментована дуга; v6.42).

Нові в v6.46:
* `gauge_style` += `scan` (типово) — шкала як у RadiaCode Scan: дрібні поділки 270°, червона тонка стрілка,
  клин від нуля до стрілки, подвійна шкала (синя дуга = мін–макс за доба/`gauge_p_span`, бірюзова = за 1 год,
  пурпурова крапка = зараз). Шкала й числа — в одиницях відображення (мм рт. ст., °F).
* `main_graph_style`: `bars` (гістограма) / `line` (графік) / `gauge` (стрілка-скан).
* `box1_style`…`box3_style`: `''` (як `metric_style`) / `bars` / `line` / `gauge` / `gradient`.
* `env_t_style`, `env_h_style` (типово `line`), `env_p_style` (типово `gauge`): `line` / `bars` / `gauge` / `none`.
  На станції ті самі налаштування відкриваються довгим натисканням (1,5 с) на елемент головного екрана.

## 4. Налаштування, які можна міняти (`settings_*`)

| Ключ | Значення | Що робить |
|------|----------|-----------|
| `bright_mode` | `const` / `daynight` / `schedule` | режим яскравості |
| `bright_day`, `bright_night` | `5..100` | яскравість день / ніч (%) |
| `bright_from`, `bright_to` | `HH:MM` | нічне вікно для режиму `schedule` (може переходити через північ) |
| `screen_off` | `0`/`1` | вимикати екран за розкладом |
| `screen_off_from`, `screen_off_to` | `HH:MM` | коли екран вимкнений |
| `wake_sec` | `5..3600` | на скільки секунд дотик будить екран у «нічний» час |
| `slideshow` | `0`/`1` | автопрокрутка екранів |
| `slideshow_sec` | `3..3600` | інтервал автопрокрутки |
| `carousel` | `air,wx1,...` | порядок/набір екранів |
| `gauge_auto` | `0`/`1` | автомасштаб стрілочних індикаторів |
| `pressure_unit` | `hPa` / `mmHg` / `inHg` | одиниці тиску |
| `loc_name`, `lat`, `lon`, `altitude_m` | текст / число | місце (погода, схід/захід) |
| `cloud_enabled`, `cloud_host`, `cloud_port`, `cloud_tls`, `cloud_user`, `cloud_pass`, `cloud_device_id` | | хмара (§5) |
| `remote_pin` | `""` або 4–8 цифр | PIN для команд, що змінюють стан, **лише по BLE** (v6.72: через хмару PIN не потрібен — логін перевіряє брокер). Порожній (типово) = без PIN |
| `ble_ctl` | `0`/`1` | вмикає BLE-сервер керування (за замовч. `1`) |

`cloud_pass` і `remote_pin` при `settings_get` повертаються як `"***"` (якщо задані).

## 5. Хмара (MQTT)

Сервер — **свій Docker-сервер** (`server/docker-compose.yml`, інструкція в `server/README.md`):
Mosquitto + `hub` (веб-панель, REST API, історія метеоданих у SQLite, фото). Назовні через
reverse proxy віддається лише `hub` (один порт, HTTPS). За потреби підійде й будь-який інший
MQTT-брокер — протокол той самий.

**Підключення (v6.61).** `cloud_host` може бути:
* ім'я/IP брокера → MQTT по TCP (`cloud_port`, `cloud_tls`) — як раніше;
* `https://домен` → MQTT через WebSocket `wss://домен/mqtt` (порт 443, TLS) — працює через
  будь-який HTTPS-проксі; `http://192.168.1.10:8080` → те саме без TLS у локальній мережі.
  Телефон може так само (mqtt_client: `useWebSocket`, сервер `wss://домен/mqtt`, порт 443).

**Команда від сервера** `{"op":"photos_sync"}` у `cmd`: станція (`cloud_photos.py`) забирає список
`GET <web>/api/<id>/photos` і нові файли `GET <web>/api/<id>/photos/<name>` (Basic auth
`cloud_user`/`cloud_pass`) у `~/airstation_photos/cloud/`, зайві видаляє. Те саме — при кожному
підключенні. `<web>` = `cloud_web` або виводиться з `cloud_host`; з команди адреса не береться.

**REST API hub** (Basic auth логіном телефону `APP_USER`): `GET /api/devices`,
`GET /api/<id>/history?key=co2&hours=24&points=300` → `{pts:[[ts, avg, min, max]]}`
(ключі як у `sensors`, зовнішні — з префіксом `out_`), `GET /api/<id>/keys`, `GET /api/<id>/provision` → `{id, user, pass, port:443, tls:1, host?, app_user}` (`app_user` — логін телефона для MQTT; REST приймає будь-який/порожній логін із паролем APP_PASS) — хмарні налаштування для станції; додаток записує їх по BLE (`cloud_user`, `cloud_pass`, `cloud_device_id`, `cloud_host` = `host` або адреса, якою зайшов сам, `cloud_enabled=1`); логін станції → 403, чужий id → 404, `POST /api/<id>/cmd` `{op, args, pin?}` → відповідь станції,
`WS /api/<id>/events` → `{ev:'state'|'status', data}`, `GET|POST /api/<id>/photos` (multipart,
сервер зменшує до 1280 px JPEG), `DELETE /api/<id>/photos/<name>`.

Топіки (`<id>` = `cloud_device_id`, за замовч. `airstation-<hostname>`):

| Топік | Хто пише | Що |
|-------|----------|----|
| `airstation/<id>/state` | станція, retained, раз на 60 с | `ev:state` |
| `airstation/<id>/status` | станція (LWT), retained | `online` / `offline` |
| `airstation/<id>/cmd` | телефон | запит (§1) |
| `airstation/<id>/resp` | станція | відповідь (§1) |
| `airstation/<id>/samples` | станція, QoS 1 | журнали BLE-міток: `{"tags": [{"mac", "prefix", "rows": [[seq, ts, {параметр: значення}], …]}]}`, prefix — `out_` (мітка «Надворі») або `x<4 hex MAC>_` (§7); станції 6.96 слали `{"rows": [[ts, key, value], …]}` |
| `airstation/<id>/app/<phone_id>` | телефон (LWT), retained | присутність телефона (§5.3, v6.89) |

Безпека: TLS (8883 або wss через проксі) + окремий логін/пароль брокера; ACL брокера дозволяє
цьому логіну лише `airstation/<id>/#`. `remote_pin` діє і тут.

## 6. BLE-транспорт (Nordic UART Service)

| | UUID |
|-|------|
| Сервіс | `6E400001-B5A3-F393-E0A9-E50E24DCCA9E` |
| RX (телефон пише, Write / Write w/o resp) | `6E400002-B5A3-F393-E0A9-E50E24DCCA9E` |
| TX (станція, Notify) | `6E400003-B5A3-F393-E0A9-E50E24DCCA9E` |

- Ім'я в рекламі: `AirStation` (налаштування `ble_name`).
- Кожне JSON-повідомлення закінчується `\n`; довгі повідомлення ріжуться на шматки
  по `ble_chunk` байт (за замовч. 180). Приймач збирає байти до `\n`.
- Телефон просить MTU 247+ (Android `requestMtu(512)`).
- Перевірити без додатку можна будь-яким «BLE UART» терміналом (nRF Connect,
  Serial Bluetooth Terminal): надіслати `{"id":1,"op":"state"}` + перевід рядка.

## 7. Зовнішній датчик на STM32 (AirSensor, `ble_sensor_fw/`)

Плата STM32WB1M + датчик Bosch (BME280 / BMP280 / BME680 / BME688 / BME690 — визначається
при старті). Формат даних — **BTHome v2** (https://bthome.io/format/), без з'єднання.

**Рекламний пакет (ADV)** — Service Data UUID `0xFCD2`, байт інформації `0x40`, далі
об'єкти за зростанням id. Кожен параметр — стандартний об'єкт BTHome, тож новий датчик
(CO₂, PM2.5, освітленість…) не вимагає змін на станції: `ext_sensor.py` знає всю таблицю.

| Параметр | ID | Тип | Масштаб |
|----------|----|-----|---------|
| packet id | `0x00` | uint8 | — |
| battery % | `0x01` | uint8 | 1 |
| temperature °C | `0x02` | sint16 | 0.01 |
| humidity % | `0x03` | uint16 | 0.01 |
| pressure hPa | `0x04` | uint24 | 0.01 |
| voltage V (VDD, внутрішній VREFINT) | `0x0C` | uint16 | 0.001 |
| battery_low (1 = розряджена, поріг `batt_low_pct`) | `0x15` | uint8 | — |
| pm2.5 / pm10 µg/m³ | `0x0D` / `0x0E` | uint16 | 1 |
| CO₂ ppm / TVOC µg/m³ | `0x12` / `0x13` | uint16 | 1 |

Якщо параметрів більше, ніж влазить у 31 байт, датчик ділить їх на кілька пакетів
(кожен зі своїм packet id) і чергує їх; станція зливає частини.

Які параметри слати, вибирає `send_mask` у налаштуваннях датчика.

**Самоопис (scan response)** — ім'я (налаштовується, до 11 знаків; типово `AirSens`) + Manufacturer data `0xFFFF`:

| Байт | Поле |
|------|------|
| 0–1 | `"AS"` |
| 2 | версія дескриптора (1) |
| 3 | прошивка (старші 4 біти major, молодші minor) |
| 4 | сенсор: 0 немає, 1 BME680, 2 BME688, 3 BME690, 4 BME280, 5 BMP280 |
| 5 | кількість рекламних пакетів (частин) |
| 6–7 | період виміру, с (u16 LE) |
| 8–9 | біти параметрів (u16 LE): 0 battery, 1 temperature, 2 humidity, 3 pressure, 4 voltage, 5 gas_resistance, 6 tvoc, 7 co2, 8 illuminance, 9 pm2_5, 10 pm10, 11 dewpoint, 12 battery_low |
| 10–13 | опір газового сенсора, Ом (u32 LE; 0 = немає) — для BME68x/69x |

`ext_sensor.py` (bleak, активний скан, фільтр за MAC `ext_mac`) розбирає обидва пакети і
викликає `HOOKS['set_outdoor']({...})` з усіма параметрами та полями `sensor`, `fw`,
`period`, `params`. Станція віддає це в `state.outdoor` — додаток бачить, який датчик
і які параметри є:

```json
"outdoor": {"temperature": 21.8, "humidity": 33.7, "pressure": 944.7, "battery": 100,
            "voltage": 3.03, "sensor": "BME280", "fw": "1.1", "period": 30,
            "params": ["battery", "temperature", "humidity", "pressure", "voltage"], "rssi": -60}
```

**Налаштування по BLE (GATT)** — сервіс `6e5a0000-7b1c-4f3a-9a52-415253454e53`. З прошивки 1.2
датчик типово приймає з'єднання завжди (`conn_mode` = 1); з `conn_mode` = 0 — лише 2 хв після
ввімкнення або піднесення магніту (геркон).

| Характеристика | UUID …000X | Доступ | Вміст |
|----------------|------------|--------|-------|
| config | 1 | R/W | 32 байти налаштувань (нижче); запис 16 байт (формат 1.0/1.1) теж приймається |
| live | 2 | R | останній вимір, 16 байт `<BBhHIIH`: сенсор, прапорці, T×100, RH×100, P Па, газ Ом, VDD мВ |
| command | 3 | W | 1 виміряти, 2 перезавантаження, 3 заводські, 4 закрити вікно / відключитись, 5 очистити журнал |
| info | 4 | R | JSON: `{"dev","fw","fmt","name","sensor","i2c","period","adv_ms","tx","avail","mask","params":[[назва, bthome_id, одиниця]…]}`; `avail` — що датчик уміє, `mask` — що шле |
| log | 5 | R/W | журнал (логер), прошивка ≥ 1.3 — нижче |

Налаштування (`config`, little-endian, 32 байти):

| Зсув | Поле | Опис |
|------|------|------|
| 0 | version u8 | 2 |
| 1 | led_mode u8 | 0 вимк., 1 блимає при кожній передачі, 2 лише при ввімкненні |
| 2 | adv_interval_ms u16 | 100…10000 — як часто слати пакет |
| 4 | meas_period_s u16 | 5…3600 — як часто міряти |
| 6 | tx_power u8 | код PA 0x00…0x1F: 0x00 −40, 0x01 −20, 0x06 −15, 0x0A −10, 0x0F −5, 0x19 0, 0x1B +2, 0x1D +4, 0x1F +6 дБм |
| 7 | conn_mode u8 | 1 з'єднання завжди, 0 лише у вікні |
| 8 | gas_enable u8 | газовий сенсор BME68x/69x |
| 9 | conn_window_s u8 | тривалість вікна, с |
| 10 / 12 | batt_min_mv / batt_max_mv u16 | напруга 0 % / 100 % |
| 14 | heater_temp_c u16 | 200…400 |
| 16 | send_mask u16 | біти параметрів (як у дескрипторі), які передавати |
| 18 | name char[12] | назва в ефірі, ASCII до 11 знаків, `\0` = типова |
| 30 | batt_low_pct u8 | поріг прапорця «батарея розряджена» |
| 31 | log_period_min u8 | журнал: запис у flash кожні N хв, 0 = вимк. (прошивка ≥ 1.3, типово 10) |

**Журнал (логер), прошивка ≥ 1.3.** Мітка пише виміри у flash (0x08014000…0x080217FF, 27 сторінок
по 2 КБ, 127 записів на сторінку; щонайменше 3302 записи) кожні `log_period_min` хвилин — і коли
зв'язку немає, і після зняття батареї записи лишаються. Коли пам'ять повна, стирається найстаріша
сторінка. Кожен запис має номер `seq`, який лише зростає (і після очищення), тож читач забирає лише нове.
При 10 хв пам'яті вистачає на ~23 дні, при 30 хв — на ~69 днів, при 1 год — на ~4.5 місяця.

Читання: записати в `log` 8 байт `<II` — з якого `seq` читати і поточний unix-час (0 = не міняти
годинник; станція й додаток так виставляють годинник мітки при кожному з'єднанні), потім прочитати
`log`: заголовок 24 байти `<IIIBBBBII` — first, next (seq наступного запису), start, n, розмір запису (16),
log_period_min, прапорці (біт 0 — годинник виставлено), uptime с, unix зараз (0 = не виставлено); далі
до 13 записів по 16 байт `<IhH3sBHBB`:

| Поле | Опис |
|------|------|
| t u32 | unix-час, якщо прапорець 0x01; інакше секунди від увімкнення |
| T i16, RH u16 | ×100 |
| P u24 | Па |
| flags u8 | 0x01 час unix, 0x02 T і P є, 0x04 RH є, 0x08 газ є, 0x80 перший запис після увімкнення; 0xFF — запис неповний, пропустити |
| gas u16 | опір газу / 100 Ом |
| battery u8 | % |
| vdd u8 | (мВ − 1500) / 10, 0 = невідомо |

Годинник мітки йде від RTC на кварці 32 кГц. З прошивки 1.4 він переживає перезавантаження
(команда, watchdog, кнопка reset): зсув до unix-часу лежить у резервних регістрах RTC, і скидається
лише при втраті живлення (заміна батареї). Записи без годинника (мітку ввімкнули, а станція ще не
підключалась) переводяться в unix-час так:
поточне увімкнення — за заголовком (`unix − uptime`), попередні — за першим записом із годинником
або впритул перед наступним відомим записом (позначаються `approx`).
Команда 5 очищує журнал. `info` має `"log":{"per","n","cap","clk"}`.

**Через станцію** (Pi підключається до датчика сам — коли телефон далеко). Операції протоколу:

| op | args | Відповідь |
|----|------|-----------|
| `ext_scan` | `{secs?: 20}` | `{scanning, ext_mac, list: [{mac, name, rssi, age, airsensor, vals}]}` — станція шукає `secs` секунд; викликати повторно, щоб оновити |
| `ext_read` | `{mac?}` | `{job}` |
| `ext_write` 🔒 | `{mac?, cfg: {поля config за назвою}}` | `{job}` — змінює лише передані поля |
| `ext_cmd` 🔒 | `{mac?, cmd: measure\|reboot\|defaults\|end_config\|log_clear}` | `{job}` |
| `ext_log` | `{mac?}` | `{job}` — забрати з мітки нові записи журналу на станцію; `result.log` — `{n, cap, period_min, clock, got, new}` |
| `ext_log_get` | `{mac?, hours?: 168, limit?: 5000}` | `{mac, rows: [[ts, {параметр: значення}, approx], …]}` — записи журналу, збережені на станції |
| `ext_job` | `{job}` | `{state: queued\|running\|done\|error, result?, err?}`; `result` для read/write — `{mac, cfg, live, info}` |

| `ext_bind` 🔒 | `{mac, outdoor?: bool}` | `{ext_mac, bound}` — прив'язати мітку; перша або з `outdoor` стає «Надворі» |
| `ext_unbind` 🔒 | `{mac}` | `{ext_mac, bound}` |
| `ext_list` | — | `{list}` — те саме, що `state.ext` |

`mac` за замовчуванням — `ext_mac`. 🔒 — потребує PIN, якщо він заданий. `caps` у `hello` містить `ext_sensor`.

**Кілька міток.** До станції можна прив'язати до 9 міток: `ext_mac` — мітка «Надворі» (її дані йдуть у
`state.outdoor` і картку «Надворі»), `ext_macs` — інші через кому. Прив'язати можна з меню станції
(вкладка «Датчик» → «Шукати» → «Прив'язати»), з додатка або через `ext_bind`.

`state.ext` — список прив'язаних міток (або `null`, якщо їх немає); його бачать додаток і сервер:

```json
"ext": [{"mac": "E2:00:E1:16:E7:EB", "name": "Balkon", "outdoor": true, "sensor": "BME280", "fw": "1.2",
         "rssi": -60, "age": 12, "vals": {"temperature": 21.8, "humidity": 33.9, "battery": 100, "battery_low": 0},
         "params": ["battery", "temperature", "humidity", "pressure", "voltage", "battery_low"],
         "cfg": {"meas_period_s": 30, "adv_interval_ms": 1000, "tx_power": 31, "conn_mode": 1, "...": "..."},
         "cfg_age": 3600}]
```

`cfg` — налаштування з GATT: станція читає їх одразу після прив'язки і далі раз на 6 год
(та після кожного `ext_read` / `ext_write`). Разом із ними станція забирає журнал мітки — а також
щойно мітка знову з'являється після перерви у зв'язку понад 20 хв. Записи журналу зберігаються
на станції (`data.db`, таблиця `ext_log`, 400 днів) і досилаються на сервер топіком `samples` (§5);
`state.ext[].log` — `{n, cap, period_min, clock, got, ts, new}`.

**Телефон теж забирає журнали (v6.98).** Додаток пам'ятає прив'язані мітки зі `state.ext` і, коли
станція мітку не чує (понад 10 хв), а телефон поруч — на екрані або у фоні раз на ~15 хв — сам
читає з неї нові записи (від `max(свій курсор, state.ext[].log.got)`), виставляє годинник і шле
на сервер `POST /api/<id>/tag_log` `{mac, prefix, rows: [[seq, ts, {…}]]}` → `{new}`.

**Без дублів.** Сервер приймає кожен запис журналу (мітка, seq) один раз (таблиця `tag_seq`), хоч би
хто його дослав — станція чи кілька телефонів. Якщо на час запису вже є живі дані станції (±30 с),
значення не дублюються. Сервер пише історію додаткових міток під ключами
`x<останні 4 hex MAC>_<параметр>` (напр. `xe7eb_temperature`), мітки «Надворі» — `out_<параметр>`.

Утиліта для ПК: `ble_sensor_fw/tools/airsensor_cfg.py`.

### v6.59: екрани для додатка
* `screens` → `{current, list, all: [{id, name, on}]}` — `all` у порядку каруселі, вимкнені в кінці.
* `screen_shot` `{id?: str, w?: int = 320 (80–640)}` → `{id, mime: 'image/jpeg', w, h, b64}`. Без PIN.
  Без `id` — знімок поточного екрана. З `id` — екран малюється на окремій поверхні в головному
  потоці, дисплей не змінюється. JPEG q≈60, 320×180 ≈ 8–15 КБ.
* `settings_schema`: `carousel` має тип `screens` з `options` = [[id, назва], …]; значення — csv id у потрібному порядку.

## 8. Фоторамка (v6.62, `caps` містить `photo`)

Фото зберігаються на станції в `~/airstation_photos/` (свої, з телефона) і
`~/airstation_photos/cloud/` (синхронізує сервер, `cloud_photos.py`; ім'я в протоколі
`cloud/<файл>`, видаляти їх можна лише на сервері). Показує їх екран `photo`
(у каруселі) або **режим фоторамки** `photo_frame=1` — лише фото, свайп гортає фото.

| op | args | data | Пише? |
|----|------|------|-------|
| `photo_list` | — | `{list:[{name, size, ts, cloud}], current, frame, free_mb, max_bytes, chunk, max_w, max_h}` | ні |
| `photo_thumb` | `{name, size: 48..400}` | `{name, b64, bytes}` — JPEG-мініатюра (≈5 КБ при 200 px) | ні |
| `photo_begin` | `{name, size, sha1?}` | `{tid, chunk}` — почати передачу файлу `size` байт (≤ 12 МБ) | так |
| `photo_chunk` | `{tid, seq, b64}` | `{got}` — шматок №`seq` (0, 1, 2…), ≤ `chunk` сирих байтів у base64 | так |
| `photo_end` | `{tid, show?}` | `{name, w, h, size}` — перевірка sha1, зменшення до 1920×1080, JPEG | так |
| `photo_delete` | `{name}` | `{deleted}` | так |
| `photo_show` | `{name?, frame?}` | `{current, frame}` — показати фото; `frame:true/false` вмикає/вимикає режим фоторамки | так |
| `photo_meta` | `{name, rot?, fit?, align?, hidden?, show?}` | `{name, meta}` — налаштування цього фото (v6.64); без полів — лише читання | так |
| `photo_fetch` | `{url, show?}` | як `photo_end` — станція сама завантажує фото з http(s) (для хмари) | так |

Передача по BLE: `chunk` = 3072 байти → рядок JSON ≈ 4,2 КБ (буфер станції 8 КБ).
Шматки шлються по черзі, кожен чекає відповіді; повтор того самого `seq` безпечний
(якщо загубилась відповідь). Незавершена передача видаляється через 5 хв.
Додатку краще одразу зменшувати фото до ~1280×720, JPEG 80–85 % (≈150 КБ ≈ 10–20 с по BLE).

Налаштування (`settings_*`, група «Фоторамка»): `photo_frame` `0/1`, `photo_sec` `5..3600`,
`photo_fit` `cover` (на весь екран) / `fit` (повністю, розмитий фон), `photo_info`
`0` нічого / `1` годинник / `2` годинник + датчики, `photo_order` `seq`/`shuffle`,
`photo_fx` `fade`/`none`. `photo_cur` — поточне фото (лише читання).
Вибір екрана `screen {to: <не photo>}` вимикає режим фоторамки.

**Налаштування окремого фото (v6.64)** — `~/airstation_photos/.meta.json`, у `photo_list` кожен елемент має `meta`:
`rot` `0/90/180/270` (додатковий поворот за годинниковою, після EXIF), `fit` `''` (як для всіх) / `auto` / `cover` / `fit`,
`align` `center/top/bottom/left/right` (яку частину лишити при обрізанні), `hidden` `true` — не показувати в автопрокрутці
(вручну — показується). Мініатюри враховують `rot`. Нові глобальні налаштування v6.63: `photo_fit` += `auto`
(типово: вертикальні фото — повністю), `photo_info_pos` `bl/br/tl/tr` — кут для годинника й дати.
Фото з телефона повертаються за EXIF-орієнтацією ще при прийманні.

### v6.65: старт і рівні меню
* `start_mode`: `station` (типово) / `photo` — що показувати після запуску станції.
* `menu_level`: `simple` (типово) / `advanced` — рівень меню на самій станції (додаток тримає свій окремо).
* У `settings_schema` кожен елемент має `level`: `simple` (основне для користувача) або `advanced`.

**v6.66 — дані на фоторамці й правила вписування:**
`photo_sensors` — csv із `temperature, humidity, pressure, co2, voc_index, nox_index, pm2_5, pm10, outdoor` (порядок = порядок показу),
`photo_wx` `0/1` — погода з інтернету (іконка + температура), `photo_layout` `big` (температура велика, решта дрібно) / `row`,
`photo_alerts` `0/1` — попередження лише коли показник поза нормою (CO₂, PM, VOC/NOx за порогами, вологість <30/>70 %, температура <16/>28 °C).
`photo_fit` `auto` тепер означає «окремо за орієнтацією»: `photo_fit_land` (типово `cover`) і `photo_fit_port` (типово `fit`).

### v6.70: QR автопідключення
Станція (Меню → Основне / Додаток → «QR: підключити телефон», 2 хв) показує
`airstation://pair?v=1&name=<ble_name>&mac=<BT MAC>&pin=<remote_pin>&ip=<LAN IP,…>`
+ якщо хмара увімкнена: `&id=<device_id>&host=&port=&tls=&user=&pass=` (URL-encoded).

### v6.71: Wi-Fi станції через BLE (нова мережа)
CAPS += `wifi`. Працює через NetworkManager (`nmcli`, при потребі `sudo -n nmcli`).
* `wifi_status` → `{available, connected, ssid, ip, signal, device, last}`;
  `last` = `{state: idle|connecting|ok|error, ssid, msg, at}` — результат останнього `wifi_connect`.
* `wifi_scan {max?=25}` → `{nets: [{ssid, signal 0..100, security, open, saved, active}]}`, активна першою, далі за сигналом. Сканування триває 3–10 с.
* `wifi_connect {ssid, pass?, hidden?}` (PIN) → `{started: true, ssid}` одразу; підключення йде у фоні.
  Без `pass` для збереженої мережі — просто перепідключення. Під час переходу станція може втратити стару мережу
  (хмара/LAN зв'язок обірветься), тому додаток має робити це по BLE і опитувати `wifi_status` кожні 2 с, доки `last.state` не стане `ok` (msg = IP) або `error` (msg = причина, напр. невірний пароль). Повторний виклик під час підключення → `err: busy`.
* `wifi_forget {ssid}` (PIN) — видалити збережене з'єднання.
Хмара (`cloud_link`) перепідключається сама, щойно з'явиться нова мережа.

### v6.72: один пароль
Команди через хмару (MQTT) виконуються без `remote_pin`: доступ уже перевірив брокер (логін + ACL на `airstation/<id>/#`).
`remote_pin` лишається тільки для BLE і типово порожній. Тож користувачу потрібен лише один пароль — від хмари (веб-панелі).

### v6.73: кадрування фото
`photo_meta {name, crop: {z, cx, cy} | null}` — `meta.crop` (у `photo_meta` і `photo_list` завжди є ключ `crop`, `null` = без кадрування;
так додаток визначає підтримку). Картинка береться після EXIF і `rot`; базовий виріз — найбільший 16:9 усередині
(w/h > 16/9 → cw=h·16/9, ch=h; інакше cw=w, ch=w·9/16), далі cw/=z, ch/=z (z 1..8), центр (cx·w, cy·h) притискається, щоб виріз
не виходив за межі; виріз розтягується на весь екран, `fit` і `align` при crop ігноруються. Мініатюри — без crop.

### v6.74: фоторамка — як показувати дані й попередження
Нові налаштування (група «Фоторамка», у `settings_schema`, рівень simple):
* `photo_layout` += `col` (стовпчик «назва — значення»), `card` (те саме на напівпрозорій панелі).
* `photo_data_pos` `auto` (навпроти годинника) / `bl` / `br` / `tl` / `tr` — де дані сенсорів.
* `photo_alert_style` `compact` (типово: коротко, пілюлі в рядок) / `full` (в рядок з порадою) / `stack` (стовпчиком з порадою) / `dots` (крапка + текст без фону). Вимкнути — `photo_alerts 0`.
* `photo_alert_pos` `auto` (протилежний від годинника край, по центру) / `tl` `tc` `tr` `bl` `bc` `br`.
Попередження автоматично обходять годинник і дані (не налазять). На станції: Меню → «Фоторамка».

### v6.76: альбоми, категорії, спогади (`caps` містить `albums`, модуль photo_albums.py)
Станція веде індекс фото `~/airstation_photos/.index.json`: дата зйомки (EXIF DateTimeOriginal →
дата в імені файлу → дані з додатка), GPS, камера. EXIF читається ДО зменшення фото на станції.
Додаток може передати дані й сам: `photo_begin {…, taken: "2023-12-16T14:03:00" | мс, lat, lon}`.
`photo_list` → кожне фото має ще `taken`, `taken_src` (exif|name|app), `lat`, `lon`, `place`, `cam`; і `source`.

| op | args | відповідь |
|---|---|---|
| `photo_albums` | `{photos?: bool=true}` | `{albums[], auto[], memories[], featured[], cats[], categories[], occasions[], source, source_title, indexed, with_gps}` |
| `photo_album` * | `{action: create\|update\|rename\|delete\|add\|remove\|set, id?, name?, desc?, date?, theme?, cat?, cover?, photos?[]}` | `{id, deleted, album}` |
| `photo_source` * | `{src, restart?=true}` | `{source, title, count}` |
| `photo_today` | — | `{date, occasions[], memories[]}` — для щоденного сповіщення в додатку |
| `photo_info` (*для зміни) | `{name, taken?, lat?, lon?}` (`""` — стерти) | `{name, info}` |

Альбом: `desc` — короткий опис теми (на рамці під назвою), `date` — `MM-DD` або `YYYY-MM-DD`
(особиста дата, напр. весілля: у цей день і напередодні рамка крутить лише цю підбірку + фото,
зняті в цей день; з роком — «11 років»), `theme` — інколи вставляти в показ, `cat` —
`vacation|holiday|family|dates|hobby|other`.

Джерело показу `photo_src`: `all` · `memories` (спогади дня) · `cat:<cat>[:<рік>]` · `album:<id>` ·
`mem:<id>[@<рік>]` · `auto:<id>`. Спогади: `otd` (у цей день ±3 дні), `trip:YYYYMMDD` (GPS > 50 км
від lat/lon станції), `day:YYYYMMDD` (≥ 5 фото за день), `season:YYYY-w|sp|s|a`, `hol:newyear|xmas|
mykolai|easter|valentine|halloween`. Категорії: відпустки = поїздки + альбоми `vacation`, свята =
кожне свято за кожен рік + альбоми `holiday`, решта — альбоми за `cat`. Налаштування:
`photo_occasion` (1), `photo_theme_every` (20, 0 = не вставляти), `photo_caption` (1), `photo_geo` (1 —
назви місць через nominatim.openstreetmap.org, кеш `.places.json`).

### v6.77: що зараз на рамці
`photo_now {limit?=300}` → `{source, title, source_title, current, idx, count, list: [{name, caption, topic, desc, hidden}], frame, on_screen, sec, next_in, order}` — список показу саме в тому порядку, як його крутить рамка (особливий день, спогади, вставки тем; ім'я може повторюватись). Приховані фото є в списку з `hidden: true` — рамка їх пропускає.
`photo_thumb` приймає `size` до 1280 (було 400) — для перегляду підбірки на телефоні; великі (>400) кодуються з quality 85. По BLE це ~100–200 КБ на фото, тож краще через хмару.
Налаштування `photo_mem_days` (1–30, типово 1): «Спогади дня» змінюються раз на N днів (той самий набір увесь період; «У цей день» і особливі дати — завжди свої дні).

### v6.79: фото дня
`photo_today` додатково віддає `photo_of_day: {name, title, sub, caption, id, kind}` — є завжди, навіть коли спогадів немає (фото без дат): особливий день → спогад дня → «Фото дня» з усіх фото (змінюється раз на `photo_mem_days` днів). Для віджета «Спогад дня».

### v6.80: фоторамка — довгий затиск на написі, формати
На станції: затиск 1,5 с на годиннику / даних / попередженнях / підписі фото → налаштування лише цього елемента;
на порожньому місці фото → загальне вікно (що видно, перейти до окремого елемента, меню фоторамки, скинути вигляд).
Нові ключі (група «Фоторамка», simple):
* `photo_caption_pos` `tl/tc/tr/bl/bc/br` (типово `tc`) — де підпис фото (тема спогаду, дата й місце зйомки). Підпис обходить інші написи.
* `photo_clock` `1/0` — годинник окремо від даних (дані: `photo_info` `2`).
* `photo_time_fmt` `24` / `12`; `photo_date_fmt` `full` (Середа, 16.12.2026) / `short` (Ср, 16.12) / `date` / `off`; `photo_clock_size` `s/m/l`.

### v6.81: astro — що очікувати в магнітні бурі
`astro` уже мав `tip` (порада дня) і `forecast` (короткий прогноз). Нове:
* `storm` — для поточного Kp: `{level: unsettled|G1|G2|G3|G4, label, expect, advice}` або `null` (спокійно, Kp < 4);
* `kp.days[]` = `{date, max, storm}` — те саме для кожного дня прогнозу (3 дні).
`expect` — самопочуття й тиск, `advice` — що робити. Мова — за мовою станції. Не медична порада (`disclaimer`).

### v6.82: астро — розрахунок неба на станції, джерела, астрологія окремо
Ефемериди рахуються локально (`astro_calc.py`, елементи Schlyter, точність ~0.1°, без інтернету).
`astro` нові поля:
* `sky.astrology` — чи ввімкнена астрологія; `sky.bodies[]` = `{key, name, glyph, lon, constellation, speed °/добу, retro}` — Сонце, Місяць, планети в **справжніх сузір'ях** (з Змієносцем);
  `sky.next_retro[]` = `{key, planet, glyph, start_date, in_days}` — наступні ретрогради Меркурія/Венери/Марса.
* Лише якщо `astro_astrology=1`: `sky.zodiac`, `sun_sign`, `moon_sign {sign, glyph, deg, text}`, `asc`, `mc`, `lunar_day`, `planets[]` (знак, градус, стихія), `aspects[] {a_name, b_name, name, glyph, kind soft|hard|neutral, orb, text}`, `elements`.
* `retro` тепер рахується на будь-який рік (`astro_retro_src calc`); `area`/`advice` — лише з астрологією.
* `sources` = `{kp: {selected, used, error, options}, kp_forecast, ephemeris, retro}`.
Налаштування (група «Астро»): `astro_astrology` 0/1 (типово 0), `kp_source` `noaa`/`gfz` (GFZ Потсдам; при помилці — NOAA; прогноз завжди NOAA),
`astro_zodiac` `tropical`/`sidereal`, `astro_retro_src` `calc`/`table`, `astro_aspects` 0/1, `astro_orb` `4/6/8`.

### v6.83: astro для локації телефона, Kp по 3 год, довідка, порада гороскопа
* `astro {lat?, lon?, name?, tz?}` — якщо передані lat/lon, місцезалежне (схід/захід Сонця, аврора, asc/mc) рахується для них
  (`tz` — зміщення від UTC у годинах, інакше — як на станції). Kp — глобальний. Поза діапазоном → `err: bad_latlon`.
* `location` = `{name, lat, lon, source: station|args}`.
* `kp.days[]` = `{date, max, slots: [{ts (UTC, початок 3-год. інтервалу), kp}], storm}`.
* `help[]` = `{key, title, text}` — коротка довідка: Kp, ретроград, сузір'я vs знаки, місячний день, асцендент, аспекти.
* `tip_astro` — порада «за гороскопом» (Місяць у знаку, найточніший аспект, ретроград), лише при `astro_astrology=1`; тоді ж додається до `tip`.

### v6.84: корекція датчиків у графіках
* `history` віддає точки **з корекцією** `cal_<key>` (як на головній) і поле `cal` — застосований зсув. Є поле `cal` → додаток нічого не додає.
* Графіки на самій станції теж тепер з корекцією (раніше — сирі з БД). У БД зберігаються сирі значення.
* `cal_temperature`, `cal_humidity`, `cal_pressure`, `cal_co2`, `cal_voc_index`, `cal_nox_index` — у `settings_get/set` і SCHEMA (група «Корекція датчиків», тип float).

### v6.85: дисплей мишкою (веб-панель)
`touch {x, y, kind?=tap|hold|swipe, x2?, y2?}` (*пише) — `x, y` частки кадру `screen_shot` (0..1).
Станція кладе в чергу pygame подію дотику пальцем (FINGERDOWN/UP), тож працює як справжній дотик:
`tap` — короткий, `hold` — довгий затиск (LONG_PRESS_SEC + 0,3 с, відкриває вікно налаштувань елемента),
`swipe` — від (x, y) до (x2, y2) за 0,25 с. `caps` містить `touch`. Після дотику варто через ~0,5 с
взяти новий `screen_shot`.

Сервер (hub) для веб-панелі: `GET /api/<id>/stats?key&days=30&tz=<хв від UTC>` → `{key, days:[{day, min, max, avg, n}],
all:{min, max, avg, n, min_ts, max_ts, last}}`; `GET /api/<id>/photos/<name>?w=320` — мініатюра (кеш на сервері).

### v6.86: зони VOC як у додатку
VOC Index: до 150 — норма, 150–250 — посередньо, понад 250 — погано (100 = звичайний рівень за Sensirion).
Діє на статуси, кольори, шкали (зони 150/250/350) і попередження «провітріть» у фоторамці.

### v6.87: велика стрілкова шкала півкругом
`gauge_shape` `auto` (типово: півкруг 180° з базою по горизонталі, коли картка широка) / `semi` / `full` (270°). Група «Вигляд».
### v6.88: власні фото станції → сервер
`cloud_photos.py` копіює фото з верхнього рівня `~/airstation_photos` (Bluetooth, телефон, флешка; без `cloud/`) на хаб:
- `GET /api/<id>/station_photos` → `{photos:[{name,size,ts}]}`;
- `PUT /api/<id>/station_photos/<name>` (сире тіло, заголовок `X-Mtime`), `DELETE …/<name>`.

Станція має на це право лише для свого `<id>`. Звірка відбувається при підключенні, коли змінюється тека (перевірка кожні 30 с), і раз на 15 хв. Якщо `DELETE` надсилає веб або додаток, хаб спершу шле станції `photo_delete {name}`, тож станція має бути на зв'язку. Фото з `cloud/` і далі приходять тільки з сервера (`/photos`).
### v6.89: хто з ким з'єднаний (§5.3)
Телефон при «живому» підключенні через сервер публікує retained `airstation/<id>/app/<phone_id>`
`{"on":1,"name":"Samsung SM-S918B","ble":0,"ts":…}`, а LWT того ж топіка — `{"on":0,…}` (брокер шле
його, якщо телефон зник без відключення); при закритті — сам `{"on":0}`. Порожнє тіло = прибрати.
Фонові підключення віджетів себе не оголошують. Станція й хаб підписані на `airstation/<id>/app/+`.

У стані станції нове поле `links` = `{sp, sh, ph, phones:[{id,name,ble}]}`: `sp` телефон⇄станція
по Bluetooth, `sh` станція⇄сервер, `ph` телефон⇄сервер — `on` | `off` | `unknown` (станція не на
сервері й не знає). Станція публікує `state` одразу (≤3 с), коли змінюється BLE/хмара/телефони.
Хаб: `links` у `GET /api/devices` і подія `{ev:'links', data}` у `WS /api/<id>/events` (станція
вважається на зв'язку, якщо `status=online` і стан свіжіший за 150 с; поле `mqtt` — хаб бачить брокер).
Схема (станція вгорі, телефон зліва, сервер справа; зелена стрілка — є зв'язок, сіра пунктирна —
немає) — у бічній панелі станції (тап → Меню → Bluetooth), у шапці веб-панелі й додатка.
