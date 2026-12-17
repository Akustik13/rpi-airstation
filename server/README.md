# Свій сервер для AirStation (Docker)

Два контейнери:

| Контейнер | Що робить | Порт |
|-----------|-----------|------|
| `airstation-hub` | веб-панель, REST API, історія метеоданих (SQLite), фото для станції, міст MQTT-over-WebSocket `/mqtt` | **8080** → його й віддавайте назовні через reverse proxy |
| `airstation-mqtt` | брокер Mosquitto (той самий протокол, що й по Bluetooth — `../docs/PROTOCOL.md`) | 1883 — лише локальна мережа |

Назовні потрібен **лише один HTTPS-адрес**: `https://air.ваш-домен` → `http://<ПК>:8080`.
Через нього працюють і веб-панель, і станція, і телефон (MQTT іде всередині WebSocket за адресою `/mqtt`).

## 1. Запуск на ПК
Потрібен Docker (Windows — Docker Desktop, Linux — docker + compose plugin).
```bash
cd server
cp .env.example .env        # відкрийте .env і змініть усі паролі
docker compose up -d --build
docker compose logs -f
```
Перевірка: відкрийте `http://localhost:8080` → логін `APP_USER` / `APP_PASS` з `.env`.

## 1а. NAS (Synology Container Manager) — без копіювання файлів
GitHub сам збирає образи `ghcr.io/akustik13/airstation-hub` і `airstation-mqtt` (amd64/arm64).
1. Container Manager → **Проект → Створити**: назва `airstation`, шлях — нова тека `/docker/airstation`,
   джерело «Створити docker-compose.yml» → вставте вміст `docker-compose.nas.yml`.
2. **Замініть паролі** `change-me-…` на свої → Далі → Готово. Перевірка: `http://<IP NAS>:8080`.
3. Панель керування → Портал входу → Додатково → **Зворотний проксі → Створити**:
   джерело HTTPS, ім'я хоста `akustik.synology.me` (або піддомен), порт, напр. `8443`;
   призначення HTTP `localhost` `8080`. Вкладка «Користувацький заголовок» → Створити → **WebSocket**.
   На роутері прокиньте цей порт на NAS. Адреса для станції/телефону: `https://akustik.synology.me:8443`.
4. Оновлення автоматичні: контейнер `airstation-updater` (Watchtower) раз на годину перевіряє нові образи
   (їх збирає GitHub після кожної зміни `server/` у main) і перезапускає hub/mqtt. Дані в томах зберігаються.

## 2. Reverse proxy
Будь-який проксі, що вміє WebSocket. Головне — передати заголовки `Upgrade`/`Connection`
(для `/mqtt` і `/api/<id>/events`) і дозволити великі завантаження (фото).

**Nginx Proxy Manager:** Proxy Host → Forward `http://<IP ПК>:8080`, увімкнути *Websockets Support*,
SSL → Let's Encrypt, *Force SSL*. В Advanced: `client_max_body_size 64m;`

**nginx вручну:**
```nginx
server {
    server_name air.example.com;
    listen 443 ssl;   # сертифікати certbot
    client_max_body_size 64m;
    location / {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_read_timeout 3600s;
    }
}
```
**Caddy:** `air.example.com { reverse_proxy 127.0.0.1:8080 }` (WebSocket і HTTPS — автоматично).

**Cloudflare Tunnel** теж підходить (WebSocket підтримується): `cloudflared tunnel --url http://localhost:8080`.

## 3. Станція (Pi)
Один раз: `pip3 install --break-system-packages paho-mqtt`.
Далі в додатку по Bluetooth (або в меню станції) → Налаштування → Хмара:

| Поле | Значення |
|------|----------|
| Сервер | `https://air.example.com` (у локальній мережі можна `http://192.168.1.10:8080`) |
| Користувач | `STATION_ID` з `.env` |
| Пароль | `STATION_PASS` |
| ID пристрою | `STATION_ID` (те саме) |
| Хмара (MQTT) | увімкнути |

Порт і TLS для `https://` підставляються самі (443, TLS). Станція шле стан раз на 60 с —
сервер записує його в історію; при підключенні й після кожного завантаження фото
станція сама забирає фото в `~/airstation_photos/cloud/` (їх показує фоторамка).

Старий варіант теж працює: Сервер = IP ПК, порт 1883, TLS вимкнено (лише в локальній мережі).

## 4. Телефон
Підключення → Хмара: логін `APP_USER` / `APP_PASS`, ID станції `STATION_ID`.
Через інтернет — `wss://air.example.com/mqtt` (порт 443); у локальній мережі — IP ПК, порт 1883.

## 5. Веб-панель
* **Зараз** — живі показники (оновлюються, щойно станція їх надішле).
* **Історія** — графік за годину/добу/тиждень/місяць/рік (середнє + смуга мін–макс), CSV за 30 днів.
* **Керування** — екрани, вкл/викл екран, яскравість, усі налаштування станції (як у додатку), дії.
  Якщо на станції заданий PIN, введіть його в полі PIN.
* **Фото** — перетягніть фото: сервер зменшить їх (коротка сторона до 1280 px, JPEG, що вже підходить, лишає без перекодування) і станція забере за секунди.

## 5а. Щоденник самопочуття

Вкладка «Самопочуття» у веб-панелі (і сторінка/віджет у додатку): смайл 1–5 для самопочуття й
настрою, симптоми, нотатка. Хаб сам додає до запису «фактори»: тиск і його зміну за 3/24 год,
температуру/вологість (станція або Open-Meteo за координатами станції), CO₂/VOC у кімнаті,
Kp магнітних бур (GFZ Потсдам + NOAA, кешується в SQLite), фазу Місяця й ретроградні планети
(`astro_calc.py` — копія станційного). Після 14 записів `/diary/insights` показує закономірності
(Спірмен, Манн–Уітні, поправка Бенджаміні–Хохберга). Хабу потрібен вихід в інтернет до
`kp.gfz-potsdam.de`, `services.swpc.noaa.gov`, `api.open-meteo.com`, `archive-api.open-meteo.com`.

```
GET    /api/diary/meta                     симптоми, фактори, шкала
GET    /api/<id>/diary?days=60[&person=]   записи з факторами; persons — чиї щоденники доступні
POST   /api/<id>/diary                     {well, mood, tags[], note, ts, tz, [lat, lon], [person]}
PUT    /api/<id>/diary/<n> · DELETE /api/<id>/diary/<n>
GET    /api/<id>/diary/insights?days=365   {n, ready, need, findings[{text, strength, p, q, …}]}
GET    /api/<id>/diary.csv                 експорт
```
З акаунтами (`request['user']`) запис завжди належить користувачу; чужий щоденник видно,
лише якщо власник поділився (accounts.visible_owners, kind='diary').
## 6. Кілька людей: акаунти й доступ
* Кожен має **свій акаунт**: email + пароль. Форма одна — «Увійти»: новий email = новий акаунт.
  Старий спільний пароль `APP_PASS` працює як і раніше (це адміністратор сервера).
* **Перший власник.** Зайдіть у веб-панель старим паролем → 👤 → «Створити акаунт» (стаєте
  адміністратором і власником станції). Або відскануйте QR станції в додатку — якщо у станції ще
  немає власника, перший, хто відсканує її QR, стає власником.
* **Нова людина.** Найпростіше — власник у вкладці «Люди» (веб) або «Люди і акаунт» (додаток)
  тисне «Запросити» і показує QR: людина сканує його в додатку, вводить email і пароль — і одразу
  бачить станцію. Або людина сканує QR самої станції (кнопка «Підключити телефон» на боковій
  панелі) — власник отримує сповіщення і тисне «Дозволити» / «Відхилити».
* У «Люди» видно, хто має доступ і **з яких телефонів/браузерів заходив** (● — на зв'язку зараз).
  Групи («Сім'я», «Гості») — для спільного доступу, напр. до щоденника.
* Забули пароль — адміністратор тисне 🔑 біля людини (тимчасовий пароль). Скидання поштою —
  коли буде поштовий сервер.
* MQTT: людина заходить через `/mqtt` своїм email+паролем або логіном `token` + токен входу;
  хаб сам перевіряє логін і пускає лише до топіків її станцій (`airstation/<id>/state|status|resp`,
  публікувати — `cmd` і `app/<телефон>`). Службові логіни (станція, `APP_USER`) — як раніше.
* API: `POST /api/auth/enter`, `GET /api/me`, `POST /api/<id>/join`, `GET|POST /api/<id>/members[/<user>]`,
  `POST /api/<id>/invites`, `GET|POST|DELETE /api/<id>/groups`, `GET|POST|DELETE /api/<id>/shares`.

## Дані й резервна копія
Усе лежить у docker-томі `hub-data` (`/data/history.sqlite`, `/data/photos/`).
```bash
docker run --rm -v server_hub-data:/data -v "$PWD":/b alpine tar czf /b/hub-backup.tgz -C /data .
```
`HISTORY_DAYS` у `.env` — скільки днів тримати історію (0 = завжди; запис раз на хвилину — приблизно 200–300 МБ на рік).

## Перевірка з консолі
```bash
curl -u slavik:пароль http://localhost:8080/api/devices
curl -u slavik:пароль "http://localhost:8080/api/airstation-pi5/history?key=co2&hours=24"
curl -u slavik:пароль -X POST http://localhost:8080/api/airstation-pi5/cmd -d '{"op":"state"}'
```
