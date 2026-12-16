"""cloud_photos.py — забирає фото з власного сервера (server/hub) у ~/airstation_photos/cloud/.

Сервер уже зменшив фото під екран, тож це швидко. Синхронізація:
  * при підключенні до хмари і за командою сервера {"op": "photos_sync"} (cloud_link.py);
  * качає нові файли атомарно (tmp → os.replace), видаляє ті, яких на сервері вже немає.
Фоторамка (photoframe.py) сама помічає зміни в теці.
Адреса сервера береться лише з налаштувань станції (cloud_web або cloud_host), не з команди.
"""
import base64
import json
import os
import threading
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


def _get(url, timeout=30):
    req = urllib.request.Request(url)
    user = remote_api.get_setting('cloud_user', '')
    if user:
        tok = base64.b64encode(f"{user}:{remote_api.get_setting('cloud_pass', '')}".encode()).decode()
        req.add_header('Authorization', 'Basic ' + tok)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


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
    threading.Thread(target=run, name='cloud_photos', daemon=True).start()
