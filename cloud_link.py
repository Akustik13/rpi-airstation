"""cloud_link.py — зв'язок AirStation з хмарою через MQTT (протокол — docs/PROTOCOL.md §5).

Вимкнено, поки в налаштуваннях не задано cloud_enabled=1 і cloud_host.
Потрібна бібліотека:  pip3 install --break-system-packages paho-mqtt
Топіки: airstation/<id>/state (retained), /status (LWT), /cmd (вхід), /resp (вихід).
"""
import json
import socket
import ssl
import threading
import time

import remote_api

STATE_EVERY = 60          # с, як часто публікувати стан
_log = print
_lock = threading.Lock()
_client = None
_pub_thread = None
_stop = threading.Event()


def device_id():
    did = remote_api.get_setting('cloud_device_id', '')
    return did or 'airstation-' + socket.gethostname().lower()


def _topic(part):
    return f'airstation/{device_id()}/{part}'


def _dump(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(',', ':'))


def _on_connect(client, userdata, flags, rc, *a):
    rc_val = getattr(rc, 'value', rc)
    if rc_val != 0:
        remote_api.STATUS['cloud'] = f'error: refused ({rc})'
        _log(f'cloud_link: connect refused rc={rc}')
        return
    remote_api.STATUS['cloud'] = 'connected'
    _log('cloud_link: connected')
    client.subscribe(_topic('cmd'), qos=1)
    client.publish(_topic('status'), 'online', qos=1, retain=True)
    _publish_state()


def _on_disconnect(client, userdata, *a):
    if _client is None:            # зупинено нами
        remote_api.STATUS['cloud'] = 'off'
        return
    rc = a[1] if len(a) >= 2 else (a[0] if a else '?')     # v2: (flags, rc, props), v1: (rc)
    remote_api.STATUS['cloud'] = f'error: connection lost ({rc}), reconnecting'
    _log(f'cloud_link: disconnected rc={rc}')


def _on_connect_fail(client, userdata, *a):
    remote_api.STATUS['cloud'] = 'error: server unreachable, retrying'


def _on_message(client, userdata, msg):
    # окрема сесія на кожне повідомлення: PIN (якщо задано) потрібен у кожній команді
    resp = remote_api.handle(msg.payload, remote_api.Session('cloud'))
    client.publish(_topic('resp'), _dump(resp), qos=1)
    if resp.get('ok'):
        _publish_state()   # одразу показати зміни


def _publish_state():
    c = _client
    if c is None:
        return
    try:
        c.publish(_topic('state'), _dump({'ev': 'state', 'data': remote_api.state()}),
                  qos=0, retain=True)
    except Exception as e:
        _log(f'cloud_link: publish failed: {e}')


def _pub_loop():
    while not _stop.wait(STATE_EVERY):
        _publish_state()


def start(log=print):
    global _client, _pub_thread, _log
    _log = log
    with _lock:
        if _client is not None:
            return
        if remote_api.get_setting('cloud_enabled', '0') != '1':
            remote_api.STATUS['cloud'] = 'off'
            return
        host = remote_api.get_setting('cloud_host', '')
        if not host:
            remote_api.STATUS['cloud'] = 'error: cloud_host not set'
            log('cloud_link: cloud_host not set')
            return
        remote_api.STATUS['cloud'] = 'connecting'
        import paho.mqtt.client as mqtt   # ImportError -> лог у remote_api
        port = int(remote_api.get_setting('cloud_port', '8883') or 8883)
        cid = device_id() + '-station'
        try:   # paho-mqtt 2.x
            c = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id=cid)
        except AttributeError:   # paho-mqtt 1.x
            c = mqtt.Client(client_id=cid)
        user = remote_api.get_setting('cloud_user', '')
        if user:
            c.username_pw_set(user, remote_api.get_setting('cloud_pass', ''))
        if remote_api.get_setting('cloud_tls', '1') == '1':
            c.tls_set(cert_reqs=ssl.CERT_REQUIRED)
        c.will_set(_topic('status'), 'offline', qos=1, retain=True)
        c.on_connect = _on_connect
        c.on_disconnect = _on_disconnect
        try:
            c.on_connect_fail = _on_connect_fail
        except Exception:
            pass
        c.on_message = _on_message
        c.reconnect_delay_set(min_delay=5, max_delay=300)
        _client = c
        _stop.clear()
        c.connect_async(host, port, keepalive=60)
        c.loop_start()
        _pub_thread = threading.Thread(target=_pub_loop, name='cloud_pub', daemon=True)
        _pub_thread.start()
        log(f'cloud_link: connecting to {host}:{port} as {device_id()}')


def stop():
    global _client
    with _lock:
        c, _client = _client, None
        _stop.set()
        remote_api.STATUS['cloud'] = 'off'
        if c is not None:
            try:
                c.publish(_topic('status'), 'offline', qos=1, retain=True)
                c.disconnect()
                c.loop_stop()
            except Exception:
                pass


def restart():
    stop()
    threading.Thread(target=lambda: _safe_start(), daemon=True).start()


def _safe_start():
    time.sleep(1)
    try:
        start(_log)
    except Exception as e:
        _log(f'cloud_link: not started: {e}')
