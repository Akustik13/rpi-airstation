# Mosquitto з готовим конфігом AirStation: логіни й ACL генеруються зі змінних середовища.
FROM eclipse-mosquitto:2
COPY config/mosquitto.conf /mosquitto/config/mosquitto.conf
COPY entrypoint.sh /airstation-entrypoint.sh
ENTRYPOINT ["/bin/sh", "/airstation-entrypoint.sh"]
