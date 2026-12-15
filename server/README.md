# Свій сервер для AirStation (MQTT у Docker)

Станція (`cloud_link.py`) і додаток підключаються до цього брокера. Протокол — `../docs/PROTOCOL.md` §5.

## Запуск на сервері
```bash
cd server
# 1) логіни (пароль спитає):
docker run --rm -it -v "$PWD/mosquitto/config:/mosquitto/config" eclipse-mosquitto:2 \
    mosquitto_passwd -c /mosquitto/config/passwd airstation-pi5
docker run --rm -it -v "$PWD/mosquitto/config:/mosquitto/config" eclipse-mosquitto:2 \
    mosquitto_passwd /mosquitto/config/passwd airstation-pi5-app
# 2) старт
docker compose up -d
docker logs -f airstation-mqtt
```

## Станція (Pi)
`pip3 install --break-system-packages paho-mqtt`, потім у додатку по Bluetooth → Налаштування → Хмара:
сервер, порт (1883 без TLS / 8883 з TLS), логін `airstation-pi5`, пароль, ID `airstation-pi5`, увімкнути «Станція в хмарі».

## Телефон
Підключення → Хмара: той самий сервер/порт, логін `airstation-pi5-app`, ID станції `airstation-pi5`.

## Інтернет і TLS
Для доступу з інтернету відкрийте порт 8883 і покладіть сертифікати (наприклад, Let's Encrypt через certbot)
у `mosquitto/certs/` (fullchain.pem, privkey.pem), розкоментуйте блок `listener 8883` у `mosquitto.conf`.
Порт 1883 без шифрування в інтернет не відкривайте.

## Перевірка
```bash
mosquitto_sub -h <сервер> -u airstation-pi5-app -P <пароль> -t 'airstation/airstation-pi5/#' -v
mosquitto_pub -h <сервер> -u airstation-pi5-app -P <пароль> -t airstation/airstation-pi5/cmd -m '{"id":1,"op":"state"}'
```

## Далі
Пізніше поруч можна додати контейнер із базою (історія за місяці) і веб-панель — станція й додаток
від цього не зміняться, бо говорять тим самим MQTT-протоколом.
