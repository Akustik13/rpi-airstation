# AirStation — Android-додаток (Flutter)

Керування метеостанцією AirStation з телефона:
- **Bluetooth LE** — коли телефон поруч зі станцією (без інтернету);
- **Хмара (MQTT)** — з будь-якого місця, через ваш сервер (див. `../server/`);
- **Демо-режим** — подивитися додаток без станції.

Що вміє: показ усіх датчиків + зовнішнього датчика «Надворі», графіки (1 год … тиждень),
вкл/викл екрана, яскравість, розклад яскравості (постійна / схід-захід / за часом),
вимикання екрана за розкладом, автопрокрутка екранів, перемикання екранів,
автомасштаб стрілок і скидання мін/макс, місце та одиниці, хмара, PIN.

Протокол — `../docs/PROTOCOL.md`. Станційна частина — `remote_api.py`, `ble_server.py`, `cloud_link.py`.

## Як отримати APK
- **Найпростіше:** відскануйте QR-код на станції (Меню → Додаток) або відкрийте
  https://github.com/Akustik13/rpi-airstation/releases/latest/download/airstation.apk
  APK збирає GitHub Actions (`.github/workflows/android_apk.yml`) при кожному пуші змін у `android_app/`.
  На телефоні дозвольте «Встановлення з невідомих джерел» для браузера.
- **Самому (Windows):** встановити Flutter + Android Studio, потім
  ```bat
  cd android_app
  flutter pub get
  flutter build apk --release
  ```
  Файл: `build\app\outputs\flutter-apk\app-release.apk`.

## Структура
```
lib/main.dart                 — старт, вибір екрана (підключення / головний)
lib/station.dart              — логіка: запити з id, підписка на стан, налаштування
lib/transport/transport.dart  — інтерфейс «труби»
lib/transport/ble_transport.dart   — BLE (Nordic UART, JSON-рядки)
lib/transport/cloud_io.dart        — MQTT (свій сервер)
lib/transport/demo_transport.dart  — імітація станції
lib/ui/…                      — екрани (Огляд, Керування, Розклад, Налаштування, Графік)
```

## На майбутнє
- **Віджет на домашній екран:** читатиме останній стан станції з хмари
  (retained-топік `airstation/<id>/state`) — та сама модель даних, що й у додатку.
- Сповіщення (наприклад, CO₂ > 1200 ppm) — теж з хмарного стану.

Примітка: бібліотека flutter_blue_plus безкоштовна для особистого/некомерційного використання
(для комерційного продажу потрібна її комерційна ліцензія).
