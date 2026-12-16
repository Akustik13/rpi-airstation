#!/bin/sh
# Генерує логіни й права для Mosquitto зі змінних середовища (.env) і запускає брокер.
set -e
: "${STATION_ID:?STATION_ID не задано в .env}"
: "${STATION_PASS:?STATION_PASS не задано в .env}"
: "${APP_USER:?APP_USER не задано в .env}"
: "${APP_PASS:?APP_PASS не задано в .env}"
: "${HUB_MQTT_PASS:?HUB_MQTT_PASS не задано в .env}"

umask 077
rm -f /tmp/passwd
touch /tmp/passwd
mosquitto_passwd -b /tmp/passwd "$STATION_ID" "$STATION_PASS"
mosquitto_passwd -b /tmp/passwd "$APP_USER" "$APP_PASS"
mosquitto_passwd -b /tmp/passwd hub "$HUB_MQTT_PASS"

cat > /tmp/acl <<ACL
# станція: лише свої топіки
user $STATION_ID
topic readwrite airstation/$STATION_ID/#

# телефон / веб: усі станції
user $APP_USER
topic readwrite airstation/#

# hub (запис історії, команди з веб-панелі)
user hub
topic readwrite airstation/#
ACL

chown mosquitto:mosquitto /tmp/passwd /tmp/acl 2>/dev/null || true
chmod 0700 /tmp/passwd /tmp/acl
exec mosquitto -c /mosquitto/config/mosquitto.conf
