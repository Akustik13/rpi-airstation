"""cloud_link.py — зв'язок AirStation з хмарою через MQTT (протокол — docs/PROTOCOL.md §5).

Вимкнено, поки в налаштуваннях не задано cloud_enabled=1 і cloud_host.
Потрібна бібліотека:  pip3 install --break-system-packages paho-mqtt
Топіки: airstation/<id>/state (retained), /status (LWT), /cmd (вхід), /resp (вихід).

cloud_host може бути:
  * ім'я/IP брокера (MQTT по TCP, порт cloud_port, TLS за cloud_tls) — як раніше;
  * URL власного сервера за reverse proxy: https://air.example.com  → MQTT через
    WebSocket wss://air.example.com/mqtt (порт 443, TLS); http://192.168.1.10:8080 → ws без TLS.
"""
import json
import socket
import ssl
import threading
import time
import urllib.parse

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


def _stale(client):
    """Колбек від старого клієнта (після restart) — не чіпає стан нового."""
    return _client is not None and client is not _client


def _on_connect(client, userdata, flags, rc, *a):
    if _stale(client):
        return
    rc_val = getattr(rc, 'value', rc)
    if rc_val != 0:
        remote_api.STATUS['cloud'] = f'error: refused ({rc})'
        _log(f'cloud_link: connect refused rc={rc}')
        return
    remote_api.STATUS['cloud'] = 'connected'
    _log('cloud_link: connected')
    client.subscribe(_topic('cmd'), qos=1)
    remote_api.PEERS.clear()
    client.subscribe(_topic('app/+'), qos=1)      # присутність телефонів (§5.3)
    client.publish(_topic('status'), 'online', qos=1, retain=True)
    _publish_state()
    _photos_sync()


def _photos_sync():
    try:
        import cloud_photos
        cloud_photos.sync_async(device_id(), log=_log)
    except Exception as e:
        _log(f'cloud_link: photos sync not started: {e}')


def parse_host(host, port, tls):
    """-> (transport, host, port, tls, ws_path)"""
    host = (host or '').strip()
    if '://' not in host:
        return 'tcp', host, port, tls, None
    u = urllib.parse.urlsplit(host)
    secure = u.scheme in ('https', 'wss', 'mqtts')
    if u.scheme in ('mqtt', 'mqtts', 'tcp'):
        return 'tcp', u.hostname, u.port or (8883 if secure else 1883), secure, None
    path = u.path if u.path not in ('', '/') else '/mqtt'
    return 'websockets', u.hostname, u.port or (443 if secure else 80), secure, path


def _on_disconnect(client, userdata, *a):
    if _stale(client):
        return
    remote_api.PEERS.clear()       # без сервера не знаємо, хто з телефонів онлайн
    if _client is None:            # зупинено нами
        remote_api.STATUS['cloud'] = 'off'
        return
    rc = a[1] if len(a) >= 2 else (a[0] if a else '?')     # v2: (flags, rc, props), v1: (rc)
    remote_api.STATUS['cloud'] = f'error: connection lost ({rc}), reconnecting'
    _log(f'cloud_link: disconnected rc={rc}')


def _on_connect_fail(client, userdata, *a):
    if _stale(client):
        return
    remote_api.STATUS['cloud'] = 'error: server unreachable, retrying'


def _on_presence(topic, payload):
    """airstation/<id>/app/<phone_id>: {"on":1,"name":..,"ble":0|1,"ts":..}; порожньо = прибрати."""
    pid = topic.rsplit('/', 1)[-1][:40]
    try:
        d = json.loads(payload) if payload else None
    except Exception:
        d = None
    if not isinstance(d, dict):
        remote_api.PEERS.pop(pid, None)
        return
    remote_api.PEERS[pid] = {'name': str(d.get('name') or 'Телефон')[:40], 'on': bool(d.get('on')),
                             'ble': bool(d.get('ble')), 'ts': d.get('ts') or time.time()}


def _on_message(client, userdata, msg):
    if '/app/' in msg.topic:
        _on_presence(msg.topic, msg.payload)
        return
    try:
        req = json.loads(msg.payload)
    except Exception:
        req = None
    if isinstance(req, dict) and req.get('op') == 'photos_sync':     # від server/hub
        _photos_sync()
        client.publish(_topic('resp'), _dump({'id': req.get('id'), 'ok': True, 'data': {'started': True}}), qos=1)
        return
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


def publish_samples(rows=None, tags=None):
    """Журнали BLE-міток на сервер, топік samples: tags=[{mac, prefix, rows: [[seq, ts, {…}]]}]
    (сервер відкидає записи, які вже має, наприклад від телефона). True — передано брокеру (QoS 1)."""
    c = _client
    if c is None or not c.is_connected() or not (rows or tags):
        return False
    try:
        info = c.publish(_topic('samples'), _dump({'rows': rows or [], 'tags': tags or []}), qos=1)
        return info.rc == 0
    except Exception as e:
        _log(f'cloud_link: samples: {e}')
        return False


def _links_sig():
    return repr((sorted(remote_api.STATUS.items()), remote_api.links()))


def _pub_loop():
    """Стан — раз на STATE_EVERY с, а при зміні зв'язків (BLE/хмара/телефони) — одразу,
    щоб схема з'єднань у веб-панелі й додатку оновлювалась за секунди."""
    last, sig = time.time(), _links_sig()
    while not _stop.wait(3):
        s = _links_sig()
        if s != sig or time.time() - last >= STATE_EVERY:
            sig, last = s, time.time()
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
        tls = remote_api.get_setting('cloud_tls', '1') == '1'
        transport, host, port, tls, ws_path = parse_host(host, port, tls)
        cid = device_id() + '-station'
        try:   # paho-mqtt 2.x
            c = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id=cid, transport=transport)
        except AttributeError:   # paho-mqtt 1.x
            c = mqtt.Client(client_id=cid, transport=transport)
        if ws_path:
            c.ws_set_options(path=ws_path)
        user = remote_api.get_setting('cloud_user', '')
        if user:
            c.username_pw_set(user, remote_api.get_setting('cloud_pass', ''))
        if tls:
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
        log(f'cloud_link: connecting to {host}:{port} ({transport}{ws_path or ""}, '
            f'tls={int(tls)}) as {device_id()}')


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
    """Перепідключення з новими налаштуваннями без перезапуску програми. Відкладено на
    ~1 с: якщо зміну прислали через саму хмару, відповідь (resp) встигає піти старим
    з'єднанням, а додаток далі чекає status.cloud=connected."""
    def _go():
        time.sleep(1.0)
        stop()
        _safe_start()
    threading.Thread(target=_go, name='cloud_restart', daemon=True).start()


def _safe_start():
    time.sleep(0.5)
    try:
        start(_log)
    except ImportError as e:
        remote_api.STATUS['cloud'] = 'no_lib'
        _log(f'cloud_link: not started: {e}')
    except Exception as e:
        remote_api.STATUS['cloud'] = f'error: {e}'
        _log(f'cloud_link: not started: {e}')
