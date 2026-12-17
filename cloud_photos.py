"""cloud_photos.py — забирає фото з власного сервера (server/hub) у ~/airstation_photos/cloud/.

Сервер уже зменшив фото під екран, тож це швидко. Синхронізація:
  * при підключенні до хмари і за командою сервера {"op": "photos_sync"} (cloud_link.py);
  * качає нові файли атомарно (tmp → os.replace), видаляє ті, яких на сервері вже немає.
Фоторамка (photoframe.py) сама помічає зміни в теці.
Адреса сервера береться лише з налаштувань станції (cloud_web або cloud_host), не з команди.

v6.87 — і в зворотний бік: власні фото станції (верхній рівень ~/airstation_photos, тобто
надіслані через Bluetooth, телефоном по MQTT, з флешки) копіюються на сервер у
/api/<id>/station_photos, щоб їх було видно у веб-галереї. Видалені на станції — зникають
і з сервера. Перевірка зміни теки кожні 30 с, повна звірка — раз на 15 хв.
"""
import base64
import json
import os
import threading
import time
import urllib.parse
import urllib.request
from pathlib import Path

import remote_api

DIR = Path.home() / 'airstation_photos' / 'cloud'
_lock = threading.Lock()
_log = print


def base_url():
    """https://домен — з cloud_web, або з cloud_host, якщо там URL (https://…/wss://…)."""
    web = (remote_api.get_setting('cloud_web', '') or '').strip()
    if not web:
        host = (remote_api.get_setting('cloud_host', '') or '').strip()
        u = urllib.parse.urlsplit(host if '://' in host else '')
        if u.scheme in ('https', 'wss'):
            web = f'https://{u.netloc}'
        elif u.scheme in ('http', 'ws'):
            web = f'http://{u.netloc}'
        elif host:
            web = f'http://{host}:8080'      # локальна мережа: hub на порту 8080
    return web.rstrip('/')


def _req(url, method='GET', data=None, timeout=30, ctype=None, headers=None):
    req = urllib.request.Request(url, data=data, method=method, headers=headers or {})
    if ctype:
        req.add_header('Content-Type', ctype)
    user = remote_api.get_setting('cloud_user', '')
    if user:
        tok = base64.b64encode(f"{user}:{remote_api.get_setting('cloud_pass', '')}".encode()).decode()
        req.add_header('Authorization', 'Basic ' + tok)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def _get(url, timeout=30):
    return _req(url, timeout=timeout)


def sync(device_id):
    """Повертає {added, removed, total} або кидає виняток."""
    if not _lock.acquire(blocking=False):
        return {'busy': True}
    try:
        base = base_url()
        if not base:
            raise RuntimeError('cloud server address not set')
        dev = urllib.parse.quote(device_id, safe='')
        lst = json.loads(_get(f'{base}/api/{dev}/photos'))['photos']
        DIR.mkdir(parents=True, exist_ok=True)
        want = {p['name'] for p in lst if '/' not in p['name'] and p['name'].endswith('.jpg')}
        have = {p.name for p in DIR.glob('*.jpg')}
        added = 0
        for name in sorted(want - have):
            data = _get(f'{base}/api/{dev}/photos/{name}', timeout=60)
            tmp = DIR / (name + '.part')
            tmp.write_bytes(data)
            os.replace(tmp, DIR / name)
            added += 1
        removed = 0
        for name in have - want:
            try:
                (DIR / name).unlink()
                removed += 1
            except OSError:
                pass
        if added or removed:
            _log(f'cloud_photos: +{added} -{removed}, total {len(want)}')
        return {'added': added, 'removed': removed, 'total': len(want)}
    finally:
        _lock.release()


def sync_async(device_id, log=print):
    global _log
    _log = log

    def run():
        try:
            sync(device_id)
        except Exception as e:
            _log(f'cloud_photos: sync failed: {e}')
        try:
            push(device_id)
        except Exception as e:
            _log(f'cloud_photos: push failed: {e}')
        start_push(device_id)
    threading.Thread(target=run, name='cloud_photos', daemon=True).start()


# ── станція → сервер (v6.87) ────────────────────────────────────────────────
OWN = Path.home() / 'airstation_photos'
EXTS = ('.jpg', '.jpeg', '.png', '.webp', '.bmp')
_push_lock = threading.Lock()
_loop_started = [False]
_dev_id = ['']


def _own_photos():
    out = {}
    try:
        for p in OWN.iterdir():
            if p.is_file() and not p.name.startswith('.') and p.suffix.lower() in EXTS:
                out[p.name] = p.stat().st_size
    except OSError:
        pass
    return out


def push(device_id):
    """Копіює власні фото станції на сервер. Повертає {uploaded, removed, total}."""
    if not _push_lock.acquire(blocking=False):
        return {'busy': True}
    try:
        base = base_url()
        if not base:
            raise RuntimeError('cloud server address not set')
        dev = urllib.parse.quote(device_id, safe='')
        url = f'{base}/api/{dev}/station_photos'
        remote = {p['name']: p.get('size') for p in json.loads(_get(url))['photos']}
        local = _own_photos()
        up = 0
        for name, size in sorted(local.items()):
            if remote.get(name) == size:
                continue
            f = OWN / name
            data = f.read_bytes()
            _req(f'{url}/{urllib.parse.quote(name, safe="")}', 'PUT', data, timeout=120,
                 ctype='application/octet-stream', headers={'X-Mtime': str(int(f.stat().st_mtime))})
            up += 1
        rm = 0
        for name in set(remote) - set(local):
            try:
                _req(f'{url}/{urllib.parse.quote(name, safe="")}', 'DELETE')
                rm += 1
            except Exception as e:
                _log(f'cloud_photos: remove {name} failed: {e}')
        if up or rm:
            _log(f'cloud_photos: station→server +{up} -{rm}, total {len(local)}')
        return {'uploaded': up, 'removed': rm, 'total': len(local)}
    finally:
        _push_lock.release()


def _dir_sig():
    try:
        return OWN.stat().st_mtime_ns
    except OSError:
        return 0


def _push_loop():
    last_sig, last_full = None, 0.0
    while True:
        time.sleep(30)
        try:
            if remote_api.STATUS.get('cloud') != 'connected':
                continue
            sig = _dir_sig()
            if sig != last_sig or time.time() - last_full > 900:
                push(_dev_id[0])
                last_sig, last_full = sig, time.time()
        except Exception as e:
            _log(f'cloud_photos: push failed: {e}')
            last_full = time.time() - 600     # повтор через ~5 хв


def start_push(device_id):
    _dev_id[0] = device_id
    if _loop_started[0]:
        return
    _loop_started[0] = True
    threading.Thread(target=_push_loop, name='cloud_photos_push', daemon=True).start()
