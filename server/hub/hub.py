"""AirStation hub — веб-панель, REST API, історія метеоданих і фото для станції.

Працює поруч із Mosquitto (docker-compose.yml). Назовні через reverse proxy віддається
лише цей сервіс (порт 8080):
  /               веб-панель
  /api/...        REST API (Basic auth: APP_USER/APP_PASS; логін можна будь-який/порожній)
  /mqtt           MQTT поверх WebSocket (міст до Mosquitto; логін перевіряє сам брокер)
  /healthz        перевірка живості (без авторизації)

Станція й телефон говорять з брокером тим самим протоколом, що й по Bluetooth
(docs/PROTOCOL.md §5): airstation/<id>/state|status|cmd|resp.
"""
import asyncio
import calendar
import base64
import hashlib
import hmac
import io
import json
import logging
import os
import random
import re
import sqlite3
import time
from pathlib import Path

import aiohttp
import aiomqtt
from aiohttp import web
from PIL import Image, ImageOps

import diary as diary_mod
import diary_advice
import diary_report
import whereabouts
import accounts
import air_report
import mqtt_guard

log = logging.getLogger('hub')

DATA = Path(os.environ.get('DATA_DIR', '/data'))
MQTT_HOST = os.environ.get('MQTT_HOST', 'mosquitto')
MQTT_PORT = int(os.environ.get('MQTT_PORT', '1883'))
MQTT_WS_URL = os.environ.get('MQTT_WS_URL', 'ws://mosquitto:9001')
HUB_MQTT_PASS = os.environ.get('HUB_MQTT_PASS', '')
APP_USER = os.environ.get('APP_USER', '')
APP_PASS = os.environ.get('APP_PASS', '')
STATION_ID = os.environ.get('STATION_ID', '')
STATION_PASS = os.environ.get('STATION_PASS', '')
HISTORY_DAYS = float(os.environ.get('HISTORY_DAYS', '0') or 0)
PHOTO_MAX = int(os.environ.get('PHOTO_MAX', '1280'))      # коротка сторона, px (довга ≤ 2×)
PHOTO_QUALITY = int(os.environ.get('PHOTO_QUALITY', '92'))
PUBLIC_URL = os.environ.get('PUBLIC_URL', '').rstrip('/')   # напр. https://akustik.synology.me:567
CMD_TIMEOUT = 15
STATION_STALE = 150         # с без стану → станція вважається офлайн (публікує раз на 60 с)
# Оновлення сервера з веб-панелі/додатка: версія вшита при збірці образу (GIT_SHA),
# найновіша — з GitHub, оновлення робить Watchtower через свій HTTP API (без docker.sock у хабі).
HUB_SHA = os.environ.get('HUB_SHA', 'dev')
HUB_BUILT = os.environ.get('HUB_BUILT', '')
GH_REPO = os.environ.get('GH_REPO', 'Akustik13/rpi-airstation')
WATCHTOWER_URL = os.environ.get('WATCHTOWER_URL', '').rstrip('/')      # напр. http://updater:8080
WATCHTOWER_TOKEN = os.environ.get('WATCHTOWER_TOKEN', '')

DEV_RE = re.compile(r'^[A-Za-z0-9_.-]{1,60}$')
NAME_RE = re.compile(r'^[0-9a-f]{12,40}\.jpg$')
# власні фото станції (v6.88): ім'я файлу як на станції, без шляху і прихованих файлів
ST_NAME_RE = re.compile(r'^(?!\.)[^/\\\x00-\x1f]{1,200}\.(?i:jpe?g|png|webp|bmp)$')
STATIC = Path(__file__).with_name('static')


# ── база історії ─────────────────────────────────────────────────────────────
class DB:
    def __init__(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        self.c = sqlite3.connect(str(path), check_same_thread=False)
        self.c.execute('PRAGMA journal_mode=WAL')
        self.c.executescript('''
            CREATE TABLE IF NOT EXISTS samples(dev TEXT, ts INTEGER, key TEXT, v REAL,
                                               PRIMARY KEY(dev, key, ts)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS devices(dev TEXT PRIMARY KEY, last_ts REAL,
                                               status TEXT, state TEXT);
            CREATE TABLE IF NOT EXISTS tag_seq(dev TEXT, mac TEXT, seq INTEGER, ts INTEGER, via TEXT,
                                               PRIMARY KEY(dev, mac, seq)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS tag_event(dev TEXT, mac TEXT, seq INTEGER, ts INTEGER, code INTEGER,
                                                 detail INTEGER, extra INTEGER,
                                                 PRIMARY KEY(dev, mac, seq)) WITHOUT ROWID;
        ''')
        self.c.commit()

    def add_state(self, dev, st):
        ts = int(st.get('ts') or time.time())
        rows = []
        for group, prefix in (('sensors', ''), ('outdoor', 'out_')):
            if group == 'outdoor' and (st.get('outdoor') or {}).get('link') == 'lost':
                continue                # v7.01: станція не чує мітку «Надворі» — значення застарілі
            for k, v in (st.get(group) or {}).items():
                if isinstance(v, (int, float)) and not isinstance(v, bool) and k not in ('age', 'rssi', 'last'):
                    rows.append((dev, ts, prefix + k, float(v)))
        # інші прив'язані BLE-мітки (state.ext, PROTOCOL.md §7): ключі x<4 останні hex MAC>_<параметр>
        for tag in (st.get('ext') or []):
            if not isinstance(tag, dict) or tag.get('outdoor') or (tag.get('age') or 0) > 600 \
                    or tag.get('link') == 'lost':
                continue
            p = 'x' + str(tag.get('mac', '')).replace(':', '')[-4:].lower() + '_'
            for k, v in (tag.get('vals') or {}).items():
                if isinstance(v, (int, float)) and not isinstance(v, bool):
                    rows.append((dev, ts, p + k, float(v)))
        self.c.executemany('INSERT OR REPLACE INTO samples VALUES(?,?,?,?)', rows)
        self.c.execute('INSERT INTO devices(dev, last_ts, state) VALUES(?,?,?) '
                       'ON CONFLICT(dev) DO UPDATE SET last_ts=excluded.last_ts, state=excluded.state',
                       (dev, time.time(), json.dumps(st, ensure_ascii=False)))
        self.c.commit()
        return len(rows)

    def add_samples(self, dev, rows):
        key_re = re.compile(r'^(out|x[0-9a-f]{4})_[a-z0-9_]{1,30}$')
        now = time.time()
        ok = [(dev, int(r[0]), str(r[1]), float(r[2])) for r in rows[:5000]
              if isinstance(r, (list, tuple)) and len(r) == 3 and key_re.match(str(r[1]))
              and isinstance(r[2], (int, float)) and not isinstance(r[2], bool)
              and isinstance(r[0], (int, float)) and 1.5e9 < r[0] < now + 3600]
        self.c.executemany('INSERT OR REPLACE INTO samples VALUES(?,?,?,?)', ok)
        self.c.commit()
        return len(ok)

    TAG_PREFIX = re.compile(r'^(out|x[0-9a-f]{4})_$')
    TAG_KEY = re.compile(r'^[a-z0-9_]{1,30}$')
    MAC = re.compile(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$')
    LIVE_WINDOW = 30     # с: живі дані станції (раз на 60 с) поруч — запис журналу не дублюємо

    def add_tag_log(self, dev, mac, prefix, rows, via=''):
        """Записи журналу BLE-мітки: [[seq, ts, {параметр: значення}], ...]. Той самий запис
        (mac, seq) від станції й від телефона береться один раз; якщо на цей час уже є живі дані
        станції — значення не дублюються, лише позначаємо seq як отриманий. → кількість нових."""
        mac = str(mac or '').upper()
        if not self.MAC.match(mac) or not self.TAG_PREFIX.match(str(prefix or '')):
            raise ValueError('mac/prefix')
        now = time.time()
        new = 0
        for r in (rows or [])[:5000]:
            if not (isinstance(r, (list, tuple)) and len(r) == 3 and isinstance(r[2], dict)):
                continue
            try:
                seq, ts = int(r[0]), int(r[1])
            except (TypeError, ValueError):
                continue
            if not 1.5e9 < ts < now + 3600:
                continue
            cur = self.c.execute('INSERT OR IGNORE INTO tag_seq VALUES(?,?,?,?,?)', (dev, mac, seq, ts, via[:10]))
            if cur.rowcount != 1:
                continue                                  # уже є від станції чи іншого телефона
            new += 1
            ev = r[2].get('_ev')
            if isinstance(ev, list) and len(ev) == 3 and all(isinstance(x, int) for x in ev):
                self.c.execute('INSERT OR IGNORE INTO tag_event VALUES(?,?,?,?,?,?,?)', (dev, mac, seq, ts, *ev))
            for k, v in r[2].items():
                if not self.TAG_KEY.match(str(k)) or isinstance(v, bool) or not isinstance(v, (int, float)):
                    continue
                key = prefix + k
                near = self.c.execute('SELECT 1 FROM samples WHERE dev=? AND key=? AND ts BETWEEN ? AND ? LIMIT 1',
                                      (dev, key, ts - self.LIVE_WINDOW, ts + self.LIVE_WINDOW)).fetchone()
                if not near:
                    self.c.execute('INSERT OR REPLACE INTO samples VALUES(?,?,?,?)', (dev, ts, key, float(v)))
        self.c.commit()
        return new

    def tag_events(self, dev, mac=None, limit=50):
        q = 'SELECT mac, ts, code, detail, extra FROM tag_event WHERE dev=?' + (' AND mac=?' if mac else '')
        return [list(r) for r in self.c.execute(q + ' ORDER BY ts DESC LIMIT ?',
                                                (dev, str(mac).upper(), limit) if mac else (dev, limit))]

    def set_status(self, dev, status):
        self.c.execute('INSERT INTO devices(dev, status) VALUES(?,?) '
                       'ON CONFLICT(dev) DO UPDATE SET status=excluded.status', (dev, status))
        self.c.commit()

    def devices(self):
        out = []
        for dev, last_ts, status, state in self.c.execute(
                'SELECT dev, last_ts, status, state FROM devices ORDER BY dev'):
            out.append({'id': dev, 'last_ts': last_ts, 'status': status or 'unknown',
                        'state': json.loads(state) if state else None})
        return out

    def keys(self, dev):
        return [r[0] for r in self.c.execute(
            'SELECT DISTINCT key FROM samples WHERE dev=? ORDER BY key', (dev,))]

    def history(self, dev, key, t0, t1, points):
        step = max(1.0, (t1 - t0) / points)
        q = ('SELECT CAST((ts-?)/? AS INTEGER) b, AVG(ts), AVG(v), MIN(v), MAX(v) FROM samples '
             'WHERE dev=? AND key=? AND ts>=? AND ts<=? GROUP BY b ORDER BY b')
        return [[round(t), round(a, 2), round(lo, 2), round(hi, 2)]
                for _, t, a, lo, hi in self.c.execute(q, (t0, step, dev, key, t0, t1))]

    def stats(self, dev, key, t0, t1, tz_sec=0):
        days = [{'day': d, 'min': round(lo, 2), 'max': round(hi, 2), 'avg': round(a, 2), 'n': n}
                for d, lo, hi, a, n in self.c.execute(
                    "SELECT strftime('%Y-%m-%d', ts + ?, 'unixepoch') d, MIN(v), MAX(v), AVG(v), COUNT(*) "
                    'FROM samples WHERE dev=? AND key=? AND ts>=? AND ts<=? GROUP BY d ORDER BY d',
                    (tz_sec, dev, key, t0, t1))]
        r = self.c.execute('SELECT MIN(v), MAX(v), AVG(v), COUNT(*) FROM samples '
                           'WHERE dev=? AND key=? AND ts>=? AND ts<=?', (dev, key, t0, t1)).fetchone()
        out = {'min': None, 'max': None, 'avg': None, 'n': 0, 'min_ts': None, 'max_ts': None, 'last': None}
        if r and r[3]:
            out.update(min=round(r[0], 2), max=round(r[1], 2), avg=round(r[2], 2), n=r[3])
            for name, agg in (('min_ts', 'ASC'), ('max_ts', 'DESC')):
                row = self.c.execute(f'SELECT ts FROM samples WHERE dev=? AND key=? AND ts>=? AND ts<=? '
                                     f'ORDER BY v {agg} LIMIT 1', (dev, key, t0, t1)).fetchone()
                out[name] = row[0] if row else None
            row = self.c.execute('SELECT ts, v FROM samples WHERE dev=? AND key=? ORDER BY ts DESC LIMIT 1',
                                 (dev, key)).fetchone()
            out['last'] = [row[0], row[1]] if row else None
        return days, out

    def raw(self, dev, t0, t1):
        return self.c.execute('SELECT ts, key, v FROM samples WHERE dev=? AND ts>=? AND ts<=? '
                              'ORDER BY ts, key', (dev, t0, t1))

    def prune(self, days):
        if days > 0:
            self.c.execute('DELETE FROM samples WHERE ts<?', (time.time() - days * 86400,))
            self.c.commit()


# ── MQTT: запис історії, команди, живі події ────────────────────────────────
class Bus:
    def __init__(self, db):
        self.db = db
        self.client = None
        self.pending = {}            # (dev, id) -> Future
        self.listeners = {}          # dev -> set(asyncio.Queue)
        self.connected = False
        self.phones = {}             # dev -> {phone_id: {name, on, ble, ts}} (PROTOCOL §5.3)
        self._links_sent = {}        # dev -> останні розіслані links

    def links(self, dev, row=None):
        """Хто з ким з'єднаний — як це бачить сервер. sh: станція↔сервер (status online
        і свіжий стан); ph: хоч один телефон на сервері; sp: станція↔телефон по Bluetooth
        (зі стану станції або з присутності телефона). on | off | unknown."""
        if row is None:
            row = next((d for d in self.db.devices() if d['id'] == dev), None) or {}
        st = row.get('state') or {}
        fresh = bool(row.get('last_ts')) and time.time() - row['last_ts'] < STATION_STALE
        sh = row.get('status') == 'online' and fresh
        phones = [{'id': k, 'name': v.get('name') or 'Телефон', 'ble': bool(v.get('ble'))}
                  for k, v in sorted(self.phones.get(dev, {}).items()) if v.get('on')]
        st_l = st.get('links') if isinstance(st.get('links'), dict) else {}
        if sh and st_l:
            sp = st_l.get('sp') == 'on'
        else:
            sp = any(p['ble'] for p in phones)
        return {'sh': 'on' if sh else 'off',
                'ph': 'on' if phones else 'off',
                'sp': 'on' if sp else ('off' if sh or phones else 'unknown'),
                'phones': phones, 'mqtt': self.connected,
                'station_seen': row.get('last_ts')}

    def emit_links(self, dev, force=False):
        l = self.links(dev)
        key = {k: v for k, v in l.items() if k != 'station_seen'}
        if force or self._links_sent.get(dev) != key:
            self._links_sent[dev] = key
            self._emit(dev, {'ev': 'links', 'data': l})

    async def links_loop(self):
        """Станція могла зникнути без LWT (свіжість стану) — перевірка раз на 15 с."""
        while True:
            await asyncio.sleep(15)
            for dev in list(self.listeners):
                try:
                    self.emit_links(dev)
                except Exception as e:
                    log.warning('links %s: %s', dev, e)

    def _emit(self, dev, ev):
        for q in list(self.listeners.get(dev, ())):
            if q.qsize() < 100:
                q.put_nowait(ev)

    async def run(self):
        while True:
            try:
                async with aiomqtt.Client(MQTT_HOST, MQTT_PORT, username='hub', password=HUB_MQTT_PASS,
                                          identifier=f'hub-{random.randrange(1 << 30)}') as c:
                    self.client, self.connected = c, True
                    log.info('MQTT connected %s:%s', MQTT_HOST, MQTT_PORT)
                    for t in ('state', 'status', 'resp', 'samples'):
                        await c.subscribe(f'airstation/+/{t}', qos=1)
                    self.phones.clear()
                    await c.subscribe('airstation/+/app/+', qos=1)
                    async for m in c.messages:
                        try:
                            self._on_message(str(m.topic), bytes(m.payload))
                        except Exception as e:
                            log.warning('bad message on %s: %s', m.topic, e)
            except aiomqtt.MqttError as e:
                log.warning('MQTT: %s, reconnect in 5 s', e)
            self.client, self.connected = None, False
            await asyncio.sleep(5)

    def _on_message(self, topic, payload):
        parts = topic.split('/')
        if len(parts) == 4 and parts[2] == 'app' and DEV_RE.match(parts[1]):
            self._on_presence(parts[1], parts[3][:40], payload)
            return
        if len(parts) != 3:
            return
        _, dev, kind = parts
        if not DEV_RE.match(dev):
            return
        text = payload.decode('utf-8', 'replace')
        if kind == 'status':
            self.db.set_status(dev, text)
            self._emit(dev, {'ev': 'status', 'data': text})
            self.emit_links(dev)
        elif kind == 'state':
            msg = json.loads(text)
            st = msg.get('data') if isinstance(msg, dict) else None
            if isinstance(st, dict):
                self.db.add_state(dev, st)
                self._emit(dev, {'ev': 'state', 'data': st})
                self.emit_links(dev)
        elif kind == 'samples':           # журнал BLE-міток: [[ts, key, v], ...] (PROTOCOL.md §5)
            msg = json.loads(text)
            n = self.db.add_samples(dev, (msg or {}).get('rows') or [])     # станції 6.96
            for t in (msg or {}).get('tags') or []:
                try:
                    n += self.db.add_tag_log(dev, t.get('mac'), t.get('prefix'), t.get('rows'), 'station')
                except Exception as e:
                    log.warning('%s: tag log: %s', dev, e)
            log.info('%s: %d new samples from tag logs', dev, n)
        elif kind == 'resp':
            msg = json.loads(text)
            fut = self.pending.pop((dev, msg.get('id')), None)
            if fut and not fut.done():
                fut.set_result(msg)

    def _on_presence(self, dev, pid, payload):
        """airstation/<dev>/app/<phone_id> (retained + LWT від телефона)."""
        try:
            d = json.loads(payload) if payload else None
        except Exception:
            d = None
        ph = self.phones.setdefault(dev, {})
        if isinstance(d, dict):
            ph[pid] = {'name': str(d.get('name') or 'Телефон')[:40], 'on': bool(d.get('on')),
                       'ble': bool(d.get('ble')), 'ts': d.get('ts')}
        else:
            ph.pop(pid, None)
        self.emit_links(dev)

    async def command(self, dev, op, args=None, pin=None, wait=True):
        if self.client is None:
            raise web.HTTPServiceUnavailable(text='MQTT broker not connected')
        mid = random.randrange(10**6, 10**9)
        msg = {'id': mid, 'op': op, 'args': args or {}}
        if pin:
            msg['pin'] = str(pin)
        fut = asyncio.get_running_loop().create_future()
        if wait:
            self.pending[(dev, mid)] = fut
        await self.client.publish(f'airstation/{dev}/cmd', json.dumps(msg, ensure_ascii=False), qos=1)
        if not wait:
            return {'id': mid, 'ok': True, 'data': {'sent': True}}
        try:
            return await asyncio.wait_for(fut, CMD_TIMEOUT)
        except asyncio.TimeoutError:
            self.pending.pop((dev, mid), None)
            raise web.HTTPGatewayTimeout(text='station did not answer (offline?)')


# ── фото ─────────────────────────────────────────────────────────────────────
def photo_dir(dev):
    d = DATA / 'photos' / dev
    d.mkdir(parents=True, exist_ok=True)
    return d


def photo_list(dev):
    items = []
    for p in sorted(photo_dir(dev).glob('*.jpg'), key=lambda p: p.stat().st_mtime):
        st = p.stat()
        items.append({'name': p.name, 'size': st.st_size, 'sha1': p.stem, 'ts': int(st.st_mtime)})
    return items


def _photo_limit(w, h):
    """Межа розміру: коротка сторона ≤ PHOTO_MAX, довга ≤ 2×PHOTO_MAX.
    Так вертикальне фото, обрізане рамкою «на весь екран», лишається різким."""
    k = min(1.0, PHOTO_MAX / max(1, min(w, h)), 2 * PHOTO_MAX / max(1, max(w, h)))
    return k


def _keep_exif(im):
    """EXIF для перекодованого фото: дата зйомки, GPS, камера — для альбомів і спогадів на
    станції (photo_albums.py). Поворот уже застосовано, тож Orientation=1."""
    try:
        ex = im.getexif()
        if not ex:
            return None
        ex.get_ifd(0x8769)
        ex.get_ifd(0x8825)
        ex[0x0112] = 1
        return ex.tobytes()
    except Exception:
        return None


def prepare_photo(raw):
    """Готує фото для станції. Якщо це JPEG, що вже влазить у межі і не повернутий
    EXIF-ом, — байти як є (без втрати якості). Інакше: поворот з EXIF, зменшення,
    JPEG quality=PHOTO_QUALITY без субдискретизації кольору."""
    im = Image.open(io.BytesIO(raw))
    try:
        orient = im.getexif().get(0x0112, 1)
    except Exception:
        orient = 1
    if im.format == 'JPEG' and orient in (0, 1) and _photo_limit(*im.size) >= 1.0:
        data = raw
    else:
        exif = _keep_exif(im)
        im = ImageOps.exif_transpose(im)
        if im.mode not in ('RGB', 'L'):
            im = im.convert('RGB')
        k = _photo_limit(*im.size)
        if k < 1.0:
            im = im.resize((max(1, round(im.width * k)), max(1, round(im.height * k))), Image.LANCZOS)
        out = io.BytesIO()
        kw = {'exif': exif} if exif else {}
        im.save(out, 'JPEG', quality=PHOTO_QUALITY, subsampling=0, optimize=True, progressive=True, **kw)
        data = out.getvalue()
    return hashlib.sha1(data).hexdigest()[:16] + '.jpg', data


# ── HTTP ─────────────────────────────────────────────────────────────────────
def _basic(request):
    h = request.headers.get('Authorization', '')
    if not h.startswith('Basic '):
        return None, None
    try:
        u, _, p = base64.b64decode(h[6:]).decode('utf-8').partition(':')
        return u, p
    except Exception:
        return None, None


def _eq(a, b):
    return bool(a) and hmac.compare_digest(a.encode(), b.encode())


def role_of(request):
    u, p = _basic(request)
    if u is None:
        return None
    if _eq(APP_USER, u) and _eq(APP_PASS, p):
        return 'app'
    if _eq(STATION_ID, u) and _eq(STATION_PASS, p):
        return 'station'
    # один пароль: будь-який (або порожній) логін із паролем APP_PASS = APP_USER
    if _eq(APP_PASS, p):
        return 'app'
    return None


PUBLIC_PATHS = {'/', '/healthz', '/mqtt', '/api/auth/enter', '/api/auth/logout'}
REPORT_LINKS = {}   # одноразові посилання на звіт щоденника: token → (dev, person, days, до коли)


@web.middleware
async def auth_mw(request, handler):
    path = request.path
    if path.startswith('/r/'):       # звіт щоденника за тимчасовим посиланням (відкривається в браузері телефона)
        return await handler(request)
    if path in PUBLIC_PATHS or path in PUBLIC_FILES:
        if path.startswith('/api/auth/'):
            _who(request)             # «створити акаунт» зі старим паролем = адміністратор
        return await handler(request)
    role = _who(request)
    if role == 'station':
        # станції дозволено лише читати свої фото
        m = re.match(r'^/api/([^/]+)/photos(/[^/]+)?$', path)
        if request.method == 'GET' and m and m.group(1) == STATION_ID:
            return await handler(request)
        # і керувати копією своїх фото (станція → сервер)
        m = re.match(r'^/api/([^/]+)/station_photos(/[^/]+)?$', path)
        if m and m.group(1) == STATION_ID and request.method in ('GET', 'PUT', 'DELETE'):
            request['role'] = 'station'
            return await handler(request)
        if path.endswith('/provision'):
            raise web.HTTPForbidden(text='app login required')
        role = None
    if role != 'app':
        # без WWW-Authenticate: веб-панель показує власну форму входу замість вікна браузера
        return web.Response(status=401, text='login required')
    accounts.check_access(request.app['acc'], request, path)
    return await handler(request)


def _who(request):
    """Роль запиту: 'station' | 'app' | None; для людини з акаунтом — request['user']."""
    request['user'] = None
    role = role_of(request)
    if role is None:
        u, p = _basic(request)
        user = accounts.identify(request.app['acc'], request, u, p)
        if user is accounts.LEGACY:
            role, request['legacy'] = 'app', True
            request['user'] = request.app['acc'].first_admin()
        elif user:
            role, request['user'] = 'app', user
    elif role == 'app':
        # старий спільний пароль: якщо адміністратор уже має акаунт — це він
        request['user'] = request.app['acc'].first_admin()
        request['legacy'] = True
    request['role'] = role
    return role


def _dev(request):
    dev = request.match_info['dev']
    if not DEV_RE.match(dev):
        raise web.HTTPBadRequest(text='bad device id')
    return dev


routes = web.RouteTableDef()


@routes.get('/healthz')
async def healthz(request):
    return web.json_response({'ok': True, 'mqtt': request.app['bus'].connected})


# ── версія й оновлення самого сервера ───────────────────────────────────────
_latest_cache = {'t': 0.0, 'v': None}
_update_state = {'t': 0, 'state': 'idle', 'error': ''}


async def _gh_json(session, url):
    async with session.get(url, headers={'Accept': 'application/vnd.github+json',
                                         'User-Agent': 'airstation-hub'}) as r:
        if r.status != 200:
            raise RuntimeError(f'GitHub {r.status}')
        return await r.json()


def _build_info(run):
    """Збірка GitHub Actions → {sha, date, msg, build}; build: success | in_progress | failure…"""
    c = run.get('head_commit') or {}
    lines = [x for x in (c.get('message') or '').split('\n') if x.strip()] or ['']
    # «Merge pull request #97 from …» нічого не каже — назва PR іде наступним рядком
    msg = lines[1] if lines[0].startswith('Merge pull request') and len(lines) > 1 else lines[0]
    return {'sha': run['head_sha'], 'date': c.get('timestamp') or run.get('created_at') or '',
            'msg': msg[:120], 'build': run.get('conclusion') or run.get('status')}


async def _latest(force=False):
    """Остання збірка образів сервера на main (кеш 5 хв). Порівнюємо саме зі збіркою, а не з останнім
    комітом у server/: у образ вшито github.sha, а після злиття PR це коміт злиття — інший sha."""
    if not force and _latest_cache['v'] and time.time() - _latest_cache['t'] < 300:
        return _latest_cache['v']
    timeout = aiohttp.ClientTimeout(total=10)
    async with aiohttp.ClientSession(timeout=timeout, trust_env=True) as s:
        runs = (await _gh_json(s, f'https://api.github.com/repos/{GH_REPO}/actions/workflows/'
                                  f'server_images.yml/runs?branch=main&per_page=1'))['workflow_runs']
    if not runs:
        raise RuntimeError('збірок сервера ще немає')
    v = _build_info(runs[0])
    _latest_cache.update(t=time.time(), v=v)
    return v


@routes.get('/api/hub/version')
async def hub_version(request):
    out = {'sha': HUB_SHA, 'built': HUB_BUILT, 'updater': bool(WATCHTOWER_URL and WATCHTOWER_TOKEN),
           'update': dict(_update_state)}
    try:
        lat = await _latest(force=request.query.get('force') == '1')
        out['latest'] = lat
        known = HUB_SHA not in ('', 'dev')
        out['available'] = known and lat['sha'] != HUB_SHA and lat.get('build') in (None, 'success')
        out['building'] = known and lat['sha'] != HUB_SHA and lat.get('build') in ('queued', 'in_progress', 'waiting')
    except Exception as e:
        out['error'] = f'не вдалося спитати GitHub: {e}'
    return web.json_response(out)


@routes.post('/api/hub/update')
async def hub_update(request):
    """Просить Watchtower негайно оновити контейнери хаба й брокера. Хаб при цьому
    перезапуститься, тож відповідаємо одразу, а запит до Watchtower іде у фоні."""
    if not (WATCHTOWER_URL and WATCHTOWER_TOKEN):
        raise web.HTTPServiceUnavailable(
            text='Оновлення з панелі не налаштоване: потрібні WATCHTOWER_URL і WATCHTOWER_TOKEN '
                 '(див. server/docker-compose.nas.yml). Watchtower і так оновлює раз на годину.')
    if _update_state['state'] == 'running' and time.time() - _update_state['t'] < 600:
        return web.json_response({'ok': True, 'state': 'running'})
    _update_state.update(t=int(time.time()), state='running', error='')

    async def run():
        try:
            timeout = aiohttp.ClientTimeout(total=600)
            async with aiohttp.ClientSession(timeout=timeout) as s:
                async with s.post(f'{WATCHTOWER_URL}/v1/update',
                                  headers={'Authorization': f'Bearer {WATCHTOWER_TOKEN}'}) as r:
                    if r.status >= 300:
                        raise RuntimeError(f'Watchtower {r.status}: {(await r.text())[:200]}')
            _update_state.update(state='done')     # нових образів не було (інакше хаб уже б перезапустився)
        except Exception as e:
            _update_state.update(state='error', error=str(e))
            log.warning('hub update: %s', e)
    asyncio.get_running_loop().create_task(run())
    return web.json_response({'ok': True, 'state': 'running'})


@routes.get('/')
async def index(request):
    return web.FileResponse(STATIC / 'index.html', headers={'Cache-Control': 'no-cache'})


PUBLIC_FILES = {'/favicon.ico': 'image/x-icon', '/icon-192.png': 'image/png', '/icon-512.png': 'image/png',
                '/apple-touch-icon.png': 'image/png', '/manifest.webmanifest': 'application/manifest+json'}


@routes.get('/{name:(favicon\\.ico|icon-192\\.png|icon-512\\.png|apple-touch-icon\\.png|manifest\\.webmanifest)}')
async def public_file(request):
    path = '/' + request.match_info['name']
    return web.FileResponse(STATIC / path[1:], headers={'Content-Type': PUBLIC_FILES[path],
                                                        'Cache-Control': 'public, max-age=86400'})


@routes.get('/api/{dev}/provision')
async def provision(request):
    """Хмарні налаштування для станції (лише логіном APP_USER; станції — 403).
    Додаток, підключений до станції по Bluetooth, записує їх через settings_set
    (+ cloud_enabled=1), тож пароль станції руками вводити не треба.
    host — PUBLIC_URL; якщо не задано, поля немає і додаток підставляє адресу,
    якою сам зайшов (проксі може не передати порт)."""
    if request.get('role') != 'app':
        raise web.HTTPForbidden(text='app login required')
    dev = _dev(request)
    if dev != STATION_ID:
        raise web.HTTPNotFound(text='unknown station')
    out = {'id': STATION_ID, 'user': STATION_ID, 'pass': STATION_PASS, 'port': 443, 'tls': 1,
           'app_user': APP_USER}  # логін телефона для Mosquitto (MQTT вимагає ім'я)
    if PUBLIC_URL:
        out['host'] = PUBLIC_URL
    return web.json_response(out)


@routes.get('/api/devices')
async def devices(request):
    bus = request.app['bus']
    devs = accounts.filter_devices(request.app['acc'], request, request.app['db'].devices())
    for d in devs:
        d['links'] = bus.links(d['id'], d)
    return web.json_response({'devices': devs, 'mqtt': bus.connected})


@routes.get('/api/{dev}/keys')
async def keys(request):
    return web.json_response({'keys': request.app['db'].keys(_dev(request))})


@routes.get('/api/{dev}/history')
async def history(request):
    dev = _dev(request)
    q = request.query
    key = q.get('key', 'temperature')
    t1 = float(q.get('to') or time.time())
    t0 = float(q['from']) if q.get('from') else t1 - float(q.get('hours', 24)) * 3600
    points = max(10, min(int(q.get('points', 300)), 5000))
    pts = request.app['db'].history(dev, key, t0, t1, points)
    return web.json_response({'key': key, 'from': t0, 'to': t1, 'pts': pts})


@routes.get('/api/{dev}/stats')
async def stats(request):
    """Мін/макс/середнє по днях і за весь період (для «Аналізу» у веб-панелі)."""
    dev = _dev(request)
    q = request.query
    key = q.get('key', 'temperature')
    t1 = float(q.get('to') or time.time())
    t0 = float(q['from']) if q.get('from') else t1 - float(q.get('days', 30)) * 86400
    tz = max(-14 * 60, min(int(float(q.get('tz', 0))), 14 * 60)) * 60
    days, total = request.app['db'].stats(dev, key, t0, t1, tz)
    return web.json_response({'key': key, 'from': t0, 'to': t1, 'days': days, 'all': total})


@routes.get('/api/{dev}/export.csv')
async def export_csv(request):
    dev = _dev(request)
    q = request.query
    t1 = float(q.get('to') or time.time())
    t0 = float(q['from']) if q.get('from') else t1 - float(q.get('hours', 24 * 30)) * 3600
    resp = web.StreamResponse(headers={
        'Content-Type': 'text/csv; charset=utf-8',
        'Content-Disposition': f'attachment; filename="{dev}.csv"'})
    await resp.prepare(request)
    await resp.write('time,key,value\n'.encode())
    buf = []
    for ts, k, v in request.app['db'].raw(dev, t0, t1):
        buf.append(f'{time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(ts))},{k},{v}\n')
        if len(buf) >= 2000:
            await resp.write(''.join(buf).encode()); buf = []
    await resp.write(''.join(buf).encode())
    await resp.write_eof()
    return resp


@routes.post('/api/{dev}/tag_log')
async def tag_log(request):
    """Журнал BLE-мітки, який забрав телефон: {mac, prefix, rows: [[seq, ts, {…}]]} → {new}.
    Без дублів зі станцією (PROTOCOL.md §7)."""
    dev = _dev(request)
    b = await request.json()
    try:
        n = request.app['db'].add_tag_log(dev, b.get('mac'), b.get('prefix'), b.get('rows'), 'app')
    except ValueError as e:
        raise web.HTTPBadRequest(text=str(e))
    return web.json_response({'new': n})


@routes.get('/api/{dev}/tag_events')
async def tag_events(request):
    """Події BLE-міток (перезапуски, напруга, датчик): [[mac, ts, код, деталь, додатково]]."""
    return web.json_response(request.app['db'].tag_events(_dev(request), request.query.get('mac'),
                                                          min(500, int(request.query.get('limit', 50)))))


@routes.post('/api/{dev}/cmd')
async def cmd(request):
    dev = _dev(request)
    body = await request.json()
    op = body.get('op')
    if not isinstance(op, str) or not op:
        raise web.HTTPBadRequest(text='op required')
    resp = await request.app['bus'].command(dev, op, body.get('args'), body.get('pin'))
    return web.json_response(resp)


@routes.get('/api/{dev}/events')
async def events(request):
    """WebSocket з живими подіями станції: {ev:'state'|'status', data}."""
    dev = _dev(request)
    ws = web.WebSocketResponse(heartbeat=30)
    await ws.prepare(request)
    bus = request.app['bus']
    q = asyncio.Queue()
    bus.listeners.setdefault(dev, set()).add(q)
    try:
        for d in request.app['db'].devices():
            if d['id'] == dev:
                await ws.send_json({'ev': 'status', 'data': d['status']})
                if d['state']:
                    await ws.send_json({'ev': 'state', 'data': d['state']})
                await ws.send_json({'ev': 'links', 'data': bus.links(dev, d)})
        reader = asyncio.ensure_future(ws.receive())
        while not ws.closed:
            getter = asyncio.ensure_future(q.get())
            done, _ = await asyncio.wait({getter, reader}, return_when=asyncio.FIRST_COMPLETED)
            if getter in done:
                await ws.send_json(getter.result())
            else:
                getter.cancel()
                if reader.result().type in (aiohttp.WSMsgType.CLOSE, aiohttp.WSMsgType.CLOSED,
                                            aiohttp.WSMsgType.ERROR):
                    break
                reader = asyncio.ensure_future(ws.receive())
    finally:
        bus.listeners.get(dev, set()).discard(q)
    return ws


@routes.get('/api/{dev}/photos')
async def photos(request):
    return web.json_response({'photos': photo_list(_dev(request))})


@routes.get('/api/{dev}/photos/{name}')
async def photo_get(request):
    dev, name = _dev(request), request.match_info['name']
    if not NAME_RE.match(name):
        raise web.HTTPNotFound()
    p = photo_dir(dev) / name
    if not p.exists():
        raise web.HTTPNotFound()
    w = request.query.get('w')
    if w:
        w = max(64, min(int(w), 1280))
        t = DATA / 'thumbs' / dev / f'{w}_{name}'
        if not t.exists():
            await asyncio.get_running_loop().run_in_executor(None, _make_thumb, p, t, w)
        p = t
    return web.FileResponse(p, headers={'Cache-Control': 'private, max-age=31536000, immutable'})


def _make_thumb(src, dst, w):
    dst.parent.mkdir(parents=True, exist_ok=True)
    im = ImageOps.exif_transpose(Image.open(src))
    if im.mode not in ('RGB', 'L'):
        im = im.convert('RGB')
    im.thumbnail((w, w * 2), Image.LANCZOS)
    tmp = dst.with_suffix('.tmp')
    im.save(tmp, 'JPEG', quality=82, optimize=True)
    os.replace(tmp, dst)


async def _notify_photos(request, dev):
    try:
        await request.app['bus'].command(dev, 'photos_sync', wait=False)
    except web.HTTPException:
        pass   # станція заберe фото при наступному підключенні


@routes.post('/api/{dev}/photos')
async def photo_upload(request):
    dev = _dev(request)
    reader = await request.multipart()
    added, errors = [], []
    loop = asyncio.get_running_loop()
    while True:
        part = await reader.next()
        if part is None:
            break
        if not part.filename:
            continue
        raw = await part.read(decode=False)
        try:
            name, data = await loop.run_in_executor(None, prepare_photo, raw)
        except Exception as e:
            errors.append({'file': part.filename, 'err': f'not an image: {e}'})
            continue
        p = photo_dir(dev) / name
        tmp = p.with_suffix('.tmp')
        tmp.write_bytes(data)
        os.replace(tmp, p)
        added.append({'name': name, 'size': len(data), 'from': part.filename})
    if added:
        await _notify_photos(request, dev)
    return web.json_response({'added': added, 'errors': errors})


@routes.delete('/api/{dev}/photos/{name}')
async def photo_delete(request):
    dev, name = _dev(request), request.match_info['name']
    if not NAME_RE.match(name):
        raise web.HTTPNotFound()
    (photo_dir(dev) / name).unlink(missing_ok=True)
    for t in (DATA / 'thumbs' / dev).glob(f'*_{name}'):
        t.unlink(missing_ok=True)
    await _notify_photos(request, dev)
    return web.json_response({'ok': True})


# ── власні фото станції (копія для веб-галереї, v6.88) ──────────────────────
def st_photo_dir(dev):
    d = photo_dir(dev) / 'station'
    d.mkdir(parents=True, exist_ok=True)
    return d


def _st_name(request):
    name = request.match_info['name']
    if not ST_NAME_RE.match(name) or name in ('.', '..'):
        raise web.HTTPNotFound()
    return name


@routes.get('/api/{dev}/station_photos')
async def st_photos(request):
    items = []
    for p in sorted(st_photo_dir(_dev(request)).iterdir(), key=lambda p: p.stat().st_mtime):
        if p.is_file() and ST_NAME_RE.match(p.name):
            st = p.stat()
            items.append({'name': p.name, 'size': st.st_size, 'ts': int(st.st_mtime)})
    return web.json_response({'photos': items})


@routes.get('/api/{dev}/station_photos/{name}')
async def st_photo_get(request):
    dev, name = _dev(request), _st_name(request)
    p = st_photo_dir(dev) / name
    if not p.is_file():
        raise web.HTTPNotFound()
    w = request.query.get('w')
    if w:
        w = max(64, min(int(w), 1280))
        t = DATA / 'thumbs' / dev / 'station' / f'{w}_{hashlib.sha1(name.encode()).hexdigest()[:16]}.jpg'
        if not t.exists() or t.stat().st_mtime < p.stat().st_mtime:
            await asyncio.get_running_loop().run_in_executor(None, _make_thumb, p, t, w)
        p = t
    return web.FileResponse(p, headers={'Cache-Control': 'private, max-age=300'})


@routes.put('/api/{dev}/station_photos/{name}')
async def st_photo_put(request):
    dev, name = _dev(request), _st_name(request)
    data = await request.read()
    if not data:
        raise web.HTTPBadRequest(text='empty')
    p = st_photo_dir(dev) / name
    tmp = p.with_name('.' + name + '.part')
    tmp.write_bytes(data)
    os.replace(tmp, p)
    try:
        mt = int(request.headers.get('X-Mtime', '0'))
        if 0 < mt < time.time() + 86400:
            os.utime(p, (mt, mt))      # дата як на станції (для сортування в галереї)
    except ValueError:
        pass
    _drop_st_thumbs(dev, name)
    return web.json_response({'ok': True, 'name': name, 'size': len(data)})


def _drop_st_thumbs(dev, name):
    h = hashlib.sha1(name.encode()).hexdigest()[:16]
    for t in (DATA / 'thumbs' / dev / 'station').glob(f'*_{h}.jpg'):
        t.unlink(missing_ok=True)


@routes.delete('/api/{dev}/station_photos/{name}')
async def st_photo_delete(request):
    """Станція прибирає копію (фото видалили на ній). Веб/додаток — спершу видаляє на
    самій станції (вона має бути на зв'язку), потім копію тут."""
    dev, name = _dev(request), _st_name(request)
    if request.get('role') != 'station':
        r = await request.app['bus'].command(dev, 'photo_delete', {'name': name})
        if not r.get('ok') and 'no_such_photo' not in str(r.get('error', '')):
            raise web.HTTPBadGateway(text=str(r.get('error') or 'station refused'))
    (st_photo_dir(dev) / name).unlink(missing_ok=True)
    _drop_st_thumbs(dev, name)
    return web.json_response({'ok': True})


@routes.get('/mqtt')
async def mqtt_ws(request):
    """Міст MQTT-over-WebSocket → Mosquitto. Дає станції й телефону доступ до брокера
    через звичайний HTTPS reverse proxy (wss://<домен>/mqtt).
    Службові логіни йдуть до брокера як є; людину з акаунтом (email + пароль або 'token' +
    токен входу) перевіряє сам хаб і пускає лише до топіків її станцій (mqtt_guard)."""
    ws = web.WebSocketResponse(protocols=('mqtt', 'mqttv3.1'), max_msg_size=0, heartbeat=None)
    await ws.prepare(request)
    session = request.app['http']
    acc = request.app['acc']
    split = mqtt_guard.Splitter()
    guard = None
    first = None
    # 1) чекаємо CONNECT (перший пакет), вирішуємо: напряму чи через охоронця
    try:
        async for m in ws:
            if m.type != aiohttp.WSMsgType.BINARY:
                break
            pkts = split.feed(m.data)
            if pkts:
                first = pkts
                break
    except mqtt_guard.Reject:
        first = None
    if not first or first[0][0] >> 4 != mqtt_guard.CONNECT:
        await ws.close()
        return ws
    h, body = first[0]
    raw_first = bytes([h]) + mqtt_guard._varint(len(body)) + body
    try:
        c = mqtt_guard.parse_connect(body)
    except mqtt_guard.Reject:
        c = None                                         # MQTT 5 тощо — лише службові логіни
    except Exception:
        await ws.close()
        return ws
    login, pw = (c or {}).get('user') or '', (c or {}).get('pw') or ''
    service = (c is None or login in (STATION_ID, 'hub', APP_USER) or _eq(APP_PASS, pw)
               or ('@' not in login and login != 'token'))
    if not service:
        user = acc.verify(login, pw) if '@' in login else acc.by_token(pw)
        if user is accounts.LEGACY:
            service, user = True, None
        elif not user:
            await ws.send_bytes(mqtt_guard.connack(4))
            await ws.close()
            return ws
        if user is not None:
            uid = user['id']
            guard = mqtt_guard.Guard(user, lambda: acc.stations_of(acc.user(uid) or {'id': uid}))
            if not guard.devs():
                await ws.send_bytes(mqtt_guard.connack(5))
                await ws.close()
                return ws
            if c['will_t'] is not None and not mqtt_guard.can_publish(c['will_t'].decode('utf-8', 'replace'),
                                                                     guard.devs()):
                await ws.send_bytes(mqtt_guard.connack(5))
                await ws.close()
                return ws
            raw_first = mqtt_guard.build_connect(c, APP_USER, APP_PASS)
            acc.seen_client(uid, c['cid'].decode('utf-8', 'replace').split('~')[0], via='mqtt',
                            ip=(request.headers.get('X-Forwarded-For', '').split(',')[0].strip()
                                or request.remote or ''))
            ws['as_cid'] = c['cid'].decode('utf-8', 'replace').split('~')[0]
            request.app['mqtt_users'].setdefault(uid, set()).add(ws)
    rest = first[1:]
    try:
        async with session.ws_connect(MQTT_WS_URL, protocols=('mqtt',), max_msg_size=0) as up:
            await up.send_bytes(raw_first)

            async def send_up(pkts):
                for hh, bb in pkts:
                    if guard is not None:
                        why = guard.check(hh, bb)
                        if why:
                            log.warning('mqtt guard: %s denied %s', guard.user['email'], why)
                            return False
                    await up.send_bytes(bytes([hh]) + mqtt_guard._varint(len(bb)) + bb)
                return True

            async def down_to_up():
                if not await send_up(rest):
                    return
                async for m in ws:
                    if m.type == aiohttp.WSMsgType.BINARY:
                        try:
                            if not await send_up(split.feed(m.data)):
                                break
                        except mqtt_guard.Reject:
                            break
                    else:
                        break
                await up.close()

            async def up_to_down():
                async for m in up:
                    if m.type == aiohttp.WSMsgType.BINARY:
                        await ws.send_bytes(m.data)
                    elif m.type == aiohttp.WSMsgType.TEXT:
                        await ws.send_str(m.data)
                    else:
                        break
                await ws.close()

            tasks = [asyncio.ensure_future(down_to_up()), asyncio.ensure_future(up_to_down())]
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for t in tasks:
                t.cancel()
    except aiohttp.ClientError as e:
        log.warning('mqtt bridge: broker unreachable: %s', e)
    finally:
        if guard is not None:
            request.app['mqtt_users'].get(guard.user['id'], set()).discard(ws)
    if not ws.closed:
        await ws.close()
    return ws


# ── щоденник самопочуття (v6.91, diary.py) ──────────────────────────────────
async def _diary_loc(request, dev, e=None):
    """Координати для погоди/Місяця: із запису → збережені → налаштування станції (lat/lon)."""
    d = request.app['diary']
    if e and e.get('lat') is not None:
        loc = [e['lat'], e['lon']]
        d.kv_set('loc_' + dev, loc)
        return tuple(loc)
    loc = d.kv_get('loc_' + dev)
    if loc:
        return tuple(loc)
    try:
        r = await asyncio.wait_for(request.app['bus'].command(dev, 'settings_get', {'keys': ['lat', 'lon']}), 5)
        data = (r or {}).get('data') or {}
        loc = [round(float(data['lat']), 3), round(float(data['lon']), 3)]
        d.kv_set('loc_' + dev, loc)
        return tuple(loc)
    except Exception:
        return None


def _diary_person(request, given=None):
    """Чий це запис: коли є акаунти — завжди власник логіну, інакше — ім'я з запиту."""
    uid = _diary_user(request)
    return uid if uid is not None else given


def _diary_user(request):
    """id користувача, якщо хаб має акаунти (accounts.py кладе request['user']); інакше None."""
    u = request.get('user')
    if isinstance(u, dict) and u.get('id') is not None:
        return str(u['id'])[:30]
    return None


def _diary_adopt(request, dev, uid):
    """Записи, зроблені до появи акаунтів (без імені), переходять адміністратору."""
    u = request.get('user') or {}
    if u.get('admin') and not request.app.get('diary_adopted_' + dev):
        n = request.app['diary'].c.execute("UPDATE diary SET person=? WHERE dev=? AND person=''", (uid, dev)).rowcount
        request.app['diary'].c.commit()
        request.app['diary_adopted_' + dev] = True
        if n:
            log.info('diary: %d old entries adopted by %s', n, uid)


def _diary_visible(request, dev, uid):
    """Чиї щоденники бачить uid: сам + ті, хто поділився (особисто, з групою, з усією станцією).
    Правила доступу веде accounts.py (REST /api/{dev}/shares, kind='diary')."""
    try:
        import accounts
        owners = set(accounts.visible_owners(request.app['db'].c, uid, kind='diary', dev=dev))
    except Exception:
        owners = set()
    owners.add(uid)
    if (request.get('user') or {}).get('admin'):
        # адміністратор бачить і старі щоденники «за іменем» (до появи акаунтів)
        owners.update(p for p in request.app['diary'].persons(dev) if p and not p.startswith('u_'))
    return [uid] + sorted(o for o in owners if o != uid)


def _diary_reader(request, dev):
    """Чий щоденник читати: ?person= (якщо дозволено) або свій. Без акаунтів — як попросили."""
    uid = _diary_user(request)
    want = request.query.get('person')
    if uid is None:
        return want
    _diary_adopt(request, dev, uid)
    if want is None or want == uid:
        return uid
    if want not in _diary_visible(request, dev, uid):
        raise web.HTTPForbidden(text='diary not shared with you')
    return want


def _diary_body_error(ex):
    return web.HTTPBadRequest(text=f'bad entry: {ex}')


@routes.get('/api/diary/meta')
async def diary_meta(request):
    return web.json_response(diary_mod.meta())


@routes.get('/api/{dev}/diary')
async def diary_list(request):
    dev = _dev(request)
    q = request.query
    t1 = float(q.get('to') or time.time() + 600)
    t0 = float(q['from']) if q.get('from') else t1 - float(q.get('days', 90)) * 86400
    d = request.app['diary']
    person = _diary_reader(request, dev)
    ents = d.entries(dev, t0, t1, person)
    if q.get('factors', '1') != '0':
        try:
            await d.refresh(request.app['http'], dev, ents, await _diary_loc(request, dev))
        except Exception as ex:
            log.warning('diary refresh: %s', ex)
    for e in ents:
        e.pop('fts', None)
    uid = _diary_user(request)
    persons = _diary_visible(request, dev, uid) if uid is not None else d.persons(dev)
    return web.json_response({'entries': ents, 'persons': persons, 'me': uid, 'person': person})


@routes.post('/api/{dev}/diary')
async def diary_add(request):
    dev = _dev(request)
    try:
        e = diary_mod.Diary.clean(await request.json())
    except (ValueError, TypeError) as ex:
        raise _diary_body_error(ex)
    e['person'] = _diary_person(request, e['person'])
    d = request.app['diary']
    rid = d.add(dev, e)
    ent = d.entries(dev, e['ts'], e['ts'])
    ent = [x for x in ent if x['id'] == rid]
    # фактори одразу з того, що вже є (без інтернету — віджет чекає лічені секунди),
    # а Kp/погоду дотягнемо у фоні й перерахуємо
    loc = None
    if e['lat'] is not None:
        loc = await _diary_loc(request, dev, e)
    else:
        loc = d.kv_get('loc_' + dev)
        loc = tuple(loc) if loc else None
    try:
        await d.refresh(None, dev, ent, loc)
    except Exception as ex:
        log.warning('diary factors: %s', ex)

    async def later():
        try:
            again = d.entries(dev, e['ts'], e['ts'])
            for x in again:
                x['fts'] = None
            await asyncio.wait_for(d.refresh(request.app['http'], dev, again, await _diary_loc(request, dev)), 120)
        except Exception as ex:
            log.warning('diary factors (bg): %s', ex)
    asyncio.ensure_future(later())
    out = dict(ent[0]) if ent else {'id': rid}
    out.pop('fts', None)
    # «Може бути через…»: симптом + те, що зараз показують станція й погода (сухе повітря → очі тощо)
    if out.get('tags'):
        prof = d.profile(dev, e['person']) or {}
        out['maybe'] = [m for m in diary_mod.maybe_causes(out, prof) if m['causes'] or m['hint']]
    return web.json_response(out)


@routes.put('/api/{dev}/diary/{rid:\\d+}')
async def diary_update(request):
    dev = _dev(request)
    try:
        e = diary_mod.Diary.clean(await request.json())
    except (ValueError, TypeError) as ex:
        raise _diary_body_error(ex)
    owner = _diary_person(request)
    e['person'] = owner if owner is not None else e['person']
    if not request.app['diary'].update(dev, int(request.match_info['rid']), e, owner):
        raise web.HTTPNotFound(text='no such entry')
    return web.json_response({'ok': True})


@routes.delete('/api/{dev}/diary/{rid:\\d+}')
async def diary_delete(request):
    dev = _dev(request)
    if not request.app['diary'].delete(dev, int(request.match_info['rid']), _diary_person(request)):
        raise web.HTTPNotFound(text='no such entry')
    return web.json_response({'ok': True})


@routes.post('/api/{dev}/diary/reset')
async def diary_reset(request):
    """Почати заново: {entries: bool, profile: bool} — лише власні записи й анкета."""
    dev = _dev(request)
    try:
        body = await request.json()
    except ValueError:
        body = {}
    if not isinstance(body, dict):
        raise web.HTTPBadRequest(text='object expected')
    person = _diary_person(request, str(body.get('person') or '')[:30])
    n = request.app['diary'].reset(dev, person, bool(body.get('entries')), bool(body.get('profile')))
    return web.json_response({'ok': True, 'deleted': n})


async def _diary_now(request, dev, person, prof):
    """Поточні фактори (тиск, буря, Місяць, повітря, пилок…) і аналіз записів людини — для прогнозу й питань."""
    d = request.app['diary']
    now = time.time()
    ents = d.entries(dev, now - 365 * 86400, now + 600, person if person is not None else '')
    loc = await _diary_loc(request, dev)
    http = request.app['http']
    try:
        await d.refresh(http, dev, ents, loc)
        if http is not None:
            await d.ensure_kp(http, now, now)
            await d.ensure_wx(http, loc, now, now)
            await d.ensure_aq(http, loc, now, now)
    except Exception as ex:
        log.warning('diary now: %s', ex)
    f_now = d.compute_factors(dev, {'ts': now, 'tz': 0, 'person': person if person is not None else ''}, loc)
    f_now.update(diary_mod.health_factors(d.health(dev, person), now, 0))
    ins = diary_mod.insights(ents, beliefs=prof.get('beliefs'), focus=diary_mod.focus_of(prof),
                                 cycle=diary_mod.cycle_of(prof), health=d.health(dev, person),
                                 names=diary_mod.own_names(prof),
                             track_off=diary_mod.effective_off(prof))
    return now, ents, f_now, ins


@routes.get('/api/{dev}/diary/today')
async def diary_today(request):
    """Прогноз самопочуття на сьогодні: ризики за погодою, бурею, Місяцем, повітрям і пилком —
    загальні й персональні (анкета, підтвердження в записах). Для картки «Сьогодні» і сповіщень."""
    dev = _dev(request)
    person = _diary_person(request, request.query.get('person'))
    prof = request.app['diary'].profile(dev, person) or {}
    now, ents, f_now, ins = await _diary_now(request, dev, person, prof)
    out = diary_mod.outlook(prof, f_now, ins)
    out['now'] = {k: v for k, v in f_now.items() if isinstance(v, (int, float, str))}
    # браслет: сон, пульс спокою, кроки вчора відносно вашої норми — на початок ранкового звіту
    body = diary_advice.body_today(f_now)
    if body['items']:
        out['body'] = body
        out['summary'] = f"{body['text']} {out['summary']}"
    out['advice'] = diary_advice.advice(ins, prof)[:2]
    return web.json_response(out)


async def _body_links(request, dev, person, ents, air=None):
    """З чим пов'язані сон і пульс спокою: ніч (повітря в спальні о 3:00, тиск, буря, Місяць) і напередодні
    (кроки, заняття, стрес). Фактори ночей кешуються (минулі ночі не змінюються)."""
    d = request.app['diary']
    health = d.health(dev, person)
    if not health:
        return {'n': 0, 'need': diary_advice.LINK_NEED, 'ready': False, 'links': []}
    tz = next((e.get('tz') for e in reversed(ents) if e.get('tz') is not None), 0) or 0
    days = sorted(health)[-90:]
    ck = f'dnight:{dev}:{person or ""}'
    cache = d.kv_get(ck) or {}
    today = time.strftime('%Y-%m-%d', time.gmtime(time.time() + tz * 60))
    todo = [x for x in days if x not in cache or x == today]
    if todo:
        loc = await _diary_loc(request, dev)
        http = request.app['http']
        night = lambda day: (calendar.timegm(time.strptime(day, '%Y-%m-%d')) - tz * 60 + 3 * 3600)
        try:
            if http is not None:
                await d.ensure_kp(http, night(todo[0]), night(todo[-1]))
                await d.ensure_wx(http, loc, night(todo[0]), night(todo[-1]))
        except Exception as ex:
            log.warning('diary body nights: %s', ex)
        for day in todo:
            f = d.compute_factors(dev, {'ts': night(day), 'tz': tz, 'person': person or ''}, loc)
            cache[day] = {k: v for k, v in f.items() if k in diary_advice.NIGHT_FACTORS}
        d.kv_set(ck, {k: cache[k] for k in sorted(cache)[-120:]})
    tags = {}
    for e in ents:
        day = time.strftime('%Y-%m-%d', time.gmtime(e['ts'] + (e.get('tz') or 0) * 60))
        tags.setdefault(day, set()).update(e.get('tags') or ())
    return diary_advice.body_links(health, cache, tags, air=air)


@routes.get('/api/{dev}/diary/nudge')
async def diary_nudge(request):
    """Розумне питання (для фонової перевірки додатка й картки у вебі): чи зараз варто спитати людину,
    бо є підозра з її записів, імовірний ризик саме для неї чи особлива погода, а записів таких мало."""
    dev = _dev(request)
    person = _diary_person(request, request.query.get('person'))
    prof = request.app['diary'].profile(dev, person) or {}
    if not prof.get('smart'):
        return web.json_response({'ask': False, 'reason': 'off'})
    now, ents, f_now, ins = await _diary_now(request, dev, person, prof)
    d, key = request.app['diary'], f'lasting:{dev}:{person}'
    told = d.kv_get(key) or {}
    out = diary_mod.nudge(prof, f_now, ents, ins, now, told=told)
    _lasting_update(d, key, told, f_now, prof, ins, now, said={out['lasting']} if out.get('lasting') else set())
    out['now'] = {k: v for k, v in f_now.items() if isinstance(v, (int, float, str))}
    return web.json_response(out)


async def _morning_topic(request, d, dev, person, f_now, day, tz, loc):
    """Тема ранку з реальних даних (прогноз погоди, прогноз Kp, Місяць, ретроградні), щодня інша."""
    try:
        t0 = time.time()
        t1 = air_report.day_start(day, tz) + 86400
        fc = d.wx_ahead(loc, t0, t1)
        ka = await d.kp_ahead(request.app['http'], t0, t1)
        if ka:
            ka = (ka[0], int(time.strftime('%H', time.gmtime(ka[1] + tz * 60))))
        key = f'topic:{dev}:{person}'
        told = d.kv_get(key) or {}
        hit = air_report.pick_topic(air_report.topic_candidates(fc, ka, f_now), told, day)
        if hit and told.get('_day') != day:
            d.kv_set(key, {**{k: v for k, v in told.items() if not k.startswith('_')}, hit[0]: day,
                           '_day': day, '_kind': hit[0]})
        return hit
    except Exception as ex:
        log.warning('morning topic: %s', ex)
        return None


def _lasting_update(d, key, told, f_now, prof, ins, now, said=(), levels=None, day=None):
    """Тривалі умови: позначити, що бачили сьогодні (і про які сказали). levels — {ключ: рівень} замість прогнозу."""
    day = day or time.strftime('%Y-%m-%d', time.gmtime(now))
    if levels is None:
        levels = {r['key']: r['level'] for r in diary_mod.outlook(prof, f_now, ins)['risks']}
    new = told
    for k, lvl in levels.items():
        new = diary_mod.lasting_mark(new, k, lvl, day, k in said)
    if new != told:
        d.kv_set(key, new)
    return new


@routes.get('/api/{dev}/diary/insights')
async def diary_insights(request):
    dev = _dev(request)
    q = request.query
    t1 = time.time() + 600
    t0 = t1 - float(q.get('days', 365)) * 86400
    d = request.app['diary']
    person = _diary_reader(request, dev)
    ents = d.entries(dev, t0, t1, person)
    try:
        await d.refresh(request.app['http'], dev, ents, await _diary_loc(request, dev))
    except Exception as ex:
        log.warning('diary refresh: %s', ex)
    prof = d.profile(dev, person) or {}
    ins = diary_mod.insights(ents, beliefs=prof.get('beliefs'), focus=diary_mod.focus_of(prof),
                             cycle=diary_mod.cycle_of(prof), health=d.health(dev, person),
                             names=diary_mod.own_names(prof), track_off=diary_mod.effective_off(prof))
    try:
        ins['body'] = await _body_links(request, dev, person, ents)
    except Exception as ex:
        log.warning('diary body links: %s', ex)
        ins['body'] = None
    ins['advice'] = diary_advice.advice(ins, prof, ins['body'])
    return web.json_response(ins)


@routes.get('/api/{dev}/diary/profile')
async def diary_profile_get(request):
    """Одноразове налаштування щоденника (що турбує, про що питати, у що вірить людина).
    {} — ще не налаштовано (клієнт пропонує коротке опитування)."""
    dev = _dev(request)
    # профіль приватний: з акаунтами — лише свій (навіть якщо щоденником поділились)
    prof = request.app['diary'].profile(dev, _diary_person(request, request.query.get('person'))) or {}
    # off_eff — які групи факторів фактично не аналізуються (з урахуванням «за потреби», напр. алергія)
    return web.json_response({**prof, 'off_eff': diary_mod.effective_off(prof),
                              'cycle_info': diary_mod.cycle_info(prof.get('cycle'))} if prof else {})


@routes.put('/api/{dev}/diary/profile')
async def diary_profile_put(request):
    dev = _dev(request)
    try:
        prof = diary_mod.clean_profile(await request.json())
    except (ValueError, TypeError, AttributeError) as ex:
        raise web.HTTPBadRequest(text=f'bad profile: {ex}')
    person = _diary_person(request, request.query.get('person'))
    old = request.app['diary'].profile(dev, person) or {}
    if 'cycle' not in prof and old.get('cycle'):
        prof['cycle'] = old['cycle']      # календар веде окремий запит — анкета його не стирає
    for k in ('own', 'checkins'):         # старі версії додатка не знають цих полів — не стирати
        if k not in prof and k in old:
            prof[k] = old[k]
    prof = request.app['diary'].set_profile(dev, person, prof)
    return web.json_response({**prof, 'off_eff': diary_mod.effective_off(prof),
                              'cycle_info': diary_mod.cycle_info(prof.get('cycle'))})


@routes.put('/api/{dev}/diary/cycle')
async def diary_cycle_put(request):
    """Календар місячних: {days: ['2026-12-01', …]} — замінює відмічені дні; приватно, як і анкета."""
    dev = _dev(request)
    try:
        body = await request.json()
        days = diary_mod.clean_profile({'cycle': (body or {}).get('days') or []}).get('cycle', [])
    except (ValueError, TypeError, AttributeError) as ex:
        raise web.HTTPBadRequest(text=f'bad cycle: {ex}')
    person = _diary_person(request, request.query.get('person'))
    d = request.app['diary']
    prof = dict(d.profile(dev, person) or {})
    prof['cycle'] = days
    d.set_profile(dev, person, prof)
    return web.json_response({'cycle': days, 'cycle_info': diary_mod.cycle_info(days)})


@routes.get('/api/{dev}/diary/health')
async def diary_health_get(request):
    """Дані браслета (Health Connect): {days: {day: {sleep_h, steps, rhr, active_min}}} — лише свої."""
    dev = _dev(request)
    person = _diary_person(request, request.query.get('person'))
    return web.json_response({'days': request.app['diary'].health(dev, person)})


@routes.put('/api/{dev}/diary/health')
async def diary_health_put(request):
    """Телефон надсилає сон, кроки, пульс спокою по днях: {days: [{day, sleep_h, steps, rhr}]} — дописує."""
    dev = _dev(request)
    try:
        body = await request.json()
        days = diary_mod.clean_health((body or {}).get('days'))
    except (ValueError, TypeError, AttributeError) as ex:
        raise web.HTTPBadRequest(text=f'bad health: {ex}')
    person = _diary_person(request, str((body or {}).get('person') or request.query.get('person') or '')[:30])
    h = request.app['diary'].merge_health(dev, person, days)
    return web.json_response({'ok': True, 'n': len(days), 'total': len(h)})


async def _report_html(request, dev, person, days):
    d = request.app['diary']
    now = time.time()
    ents = d.entries(dev, now - days * 86400, now + 600, person)
    try:
        await d.refresh(request.app['http'], dev, ents, await _diary_loc(request, dev))
    except Exception as ex:
        log.warning('diary report refresh: %s', ex)
    prof = d.profile(dev, person) or {}
    health = d.health(dev, person)
    ins = diary_mod.insights(ents, beliefs=prof.get('beliefs'), focus=diary_mod.focus_of(prof),
                             cycle=diary_mod.cycle_of(prof), health=health, names=diary_mod.own_names(prof),
                             track_off=diary_mod.effective_off(prof))
    try:
        ins['body'] = await _body_links(request, dev, person, ents)
    except Exception as ex:
        log.warning('diary report body: %s', ex)
    name = person if person and not str(person).startswith('u_') else ''
    return diary_report.build(ents, prof, ins, health, name, days, now)


def _report_days(q):
    try:
        return max(7, min(int(q.get('days', 30)), 365))
    except (TypeError, ValueError):
        return 30


@routes.get('/api/{dev}/diary/report')
async def diary_report_get(request):
    """Звіт для лікаря (HTML для друку / PDF) за ?days=30."""
    dev = _dev(request)
    html_ = await _report_html(request, dev, _diary_reader(request, dev), _report_days(request.query))
    return web.Response(text=html_, content_type='text/html', charset='utf-8')


@routes.post('/api/{dev}/diary/report_link')
async def diary_report_link(request):
    """Тимчасове посилання на звіт (1 год) — щоб відкрити в браузері телефона без пароля і зберегти PDF."""
    dev = _dev(request)
    person = _diary_reader(request, dev)
    now = time.time()
    for k in [k for k, v in REPORT_LINKS.items() if v[3] < now]:
        REPORT_LINKS.pop(k, None)
    tok = base64.urlsafe_b64encode(os.urandom(18)).decode().rstrip('=')
    REPORT_LINKS[tok] = (dev, person, _report_days(request.query), now + 3600)
    return web.json_response({'path': f'/r/{tok}', 'url': (PUBLIC_URL + f'/r/{tok}') if PUBLIC_URL else None,
                              'expires': int(now + 3600)})


@routes.get('/r/{tok}')
async def diary_report_public(request):
    v = REPORT_LINKS.get(request.match_info['tok'])
    if not v or v[3] < time.time():
        raise web.HTTPNotFound(text='Посилання застаріло — створіть звіт ще раз')
    dev, person, days, _ = v
    html_ = await _report_html(request, dev, person, days)
    return web.Response(text=html_, content_type='text/html', charset='utf-8',
                        headers={'Cache-Control': 'no-store', 'X-Robots-Tag': 'noindex'})


# ── «де я»: з чийого повітря брати мікроклімат людини (v7.02, whereabouts.py) ──
def _where_person(request, body=None):
    """Чиї записи: з акаунтами — лише свої (координати особисті), інакше — ім'я з запиту."""
    given = (body or {}).get('person') if isinstance(body, dict) else None
    return _diary_person(request, given if given is not None else request.query.get('person')) or ''


@routes.post('/api/{dev}/whereabouts')
async def where_add(request):
    """Телефон: {cfg?: {wear, bed, home_r}, rows: [{ts, tz, st, sr, lat, lon, acc, heard: {MAC: {r, k, n, g, v}}}]}.
    sr — кімната станції, g — кімната мітки (v7.04)."""
    dev = _dev(request)
    try:
        b = await request.json()
        if not isinstance(b, dict):
            raise ValueError('object')
        w = request.app['where']
        person = _where_person(request, b)
        cfg = w.set_cfg(dev, person, whereabouts.clean_cfg(b['cfg'])) if isinstance(b.get('cfg'), dict) else None
        rows = b.get('rows') or []
        if isinstance(rows, list) and any(isinstance(r, dict) and 'sr' not in r for r in rows):
            # старий додаток не шле кімнату станції (v7.04) — береться з останнього стану станції
            sr = next((str((d.get('state') or {}).get('room') or '') for d in request.app['db'].devices()
                       if d['id'] == dev), '')
            if sr:
                rows = [dict(r, sr=sr) if isinstance(r, dict) and 'sr' not in r else r for r in rows]
        n = w.add(dev, person, rows)
    except (ValueError, TypeError) as ex:
        raise web.HTTPBadRequest(text=f'bad whereabouts: {ex}')
    return web.json_response({'ok': n, **({'cfg': cfg} if cfg is not None else {})})


@routes.get('/api/{dev}/whereabouts/now')
async def where_now(request):
    """Де людина зараз і з чого береться її мікроклімат: {src, name, why, mac, extra, vals, at, bed_guess, cfg}."""
    dev = _dev(request)
    person = _where_person(request)
    d, w = request.app['diary'], request.app['where']
    now = time.time()
    loc = await _diary_loc(request, dev)
    dec, row = w.source(dev, person, now, loc)
    f = d.compute_factors(dev, {'ts': now, 'tz': 0, 'person': person}, loc)
    vals = {k: f[k] for k in whereabouts.INDOOR + ('t_out', 'h_out', 'p') if isinstance(f.get(k), (int, float))}
    return web.json_response({**dec, 'title': whereabouts.SRC_NAME.get(dec['src'], ''), 'vals': vals,
                              'at': row['ts'] if row else None, 'bed_guess': w.bed_guess(dev, person),
                              'cfg': w.cfg(dev, person)})


@routes.get('/api/{dev}/whereabouts')
async def where_track(request):
    """Трек телефона: ?from=&to= (час Unix, с) — саме цей проміжок, день чи тиждень на карті; або ?hours=24 назад
    від «зараз». Не довше 31 доби. &max=1500 точок (до 5000): якщо записів більше, вони рівномірно проріджені
    (total — скільки їх було). Кожна точка — що чув телефон, рішення (src…), air — повітря людини (мітка, брелок
    чи станція); з &wx=1 ще й wx — погода, пил і пилок з інтернету там, де був телефон (для карти).
    → {rows, total, from, to}; відповідь стиснена, якщо клієнт це вміє."""
    dev = _dev(request)
    now = time.time()
    try:
        t0, t1 = whereabouts.window(request.query, now)
        most = max(50, min(int(request.query.get('max', 1500)), 5000))
    except ValueError:
        raise web.HTTPBadRequest(text='hours/from/to/max')
    w, d, person = request.app['where'], request.app['diary'], _where_person(request)
    cfg, home = w.cfg(dev, person), d.kv_get('loc_' + dev)
    rows, total = w.span(dev, person, t0, t1, most)

    def sample(k, t):
        return d._sample(dev, k, t, 900, 900)

    for r in rows:
        dec = whereabouts.decide(r, cfg, tuple(home) if home else None)
        r.update(dec)
        r['air'] = w.air(dec, r, sample)
    if request.query.get('wx') and rows:
        cells = {}
        for r in rows:
            if r.get('lat') is not None:
                c = cells.setdefault(diary_mod._cell((r['lat'], r['lon'])), [(r['lat'], r['lon']), 0])
                c[1] += 1
        http = request.app['http']
        if http is not None and cells:
            async def fetch():
                for loc, _ in sorted(cells.values(), key=lambda x: -x[1])[:6]:
                    await d.ensure_wx(http, loc, rows[0]['ts'], rows[-1]['ts'])
                    await d.ensure_aq(http, loc, rows[0]['ts'], rows[-1]['ts'])
            try:
                await asyncio.wait_for(fetch(), 25)
            except Exception as ex:
                log.warning('whereabouts wx: %s', ex)
        hourly = {}       # погода й пил з інтернету погодинні: точкам однієї години в одній клітинці — одна відповідь
        for r in rows:
            if r.get('lat') is None:
                continue
            cell = diary_mod._cell((r['lat'], r['lon']))
            wx = hourly.get((cell, r['ts'] // 3600))
            if wx is None:
                wx = hourly[(cell, r['ts'] // 3600)] = {}
                x = d._wx_at(cell, r['ts'])
                if x:
                    wx.update({k: v for k, v in zip(('t_out', 'h_out', 'p', 'wind', 'cloud'), x[1:]) if v is not None})
                wx.update({k: round(v, 1) for k, v in d._aq(cell, r['ts']).items() if v is not None})
            if wx:
                r['wx'] = wx
    resp = web.json_response({'rows': rows, 'total': total, 'from': t0, 'to': t1})
    resp.enable_compression()      # день треку — близько мегабайта однакових ключів і назв, стискається в десятки разів
    return resp


@routes.delete('/api/{dev}/whereabouts')
async def where_forget(request):
    """Стерти свій трек «де я» (налаштування брелока й спальні лишаються)."""
    dev = _dev(request)
    person = _where_person(request)
    request.app['air'].forget(dev, person)          # і підсумки звітів: вони пораховані з цього треку
    return web.json_response({'deleted': request.app['where'].forget(dev, person)})


# ── звіти «повітря навколо мене» (air_report.py) ─────────────────────────────
def _tz_arg(request):
    try:
        return max(-840, min(int(request.query.get('tz') or 0), 840))
    except ValueError:
        raise web.HTTPBadRequest(text='tz: minutes')


async def _air_fetch(app, dev, person, t0, t1, home, timeout=25):
    try:
        await asyncio.wait_for(app['air'].fetch(app['http'], dev, person, t0, t1, home), timeout)
    except Exception as ex:
        log.warning('air report net: %s', ex or type(ex).__name__)


@routes.get('/api/{dev}/report/air')
async def report_air(request):
    """Скільки часу людина провела в яких умовах: ?period=day|week|month|year&date=YYYY-MM-DD&tz=хв. Лише свій."""
    dev = _dev(request)
    person, rep = _where_person(request), request.app['air']
    period = request.query.get('period', 'day')
    if period not in ('day', 'week', 'month', 'year'):
        raise web.HTTPBadRequest(text='period: day|week|month|year')
    tz = rep.tz_of(dev, person, _tz_arg(request))
    day = request.query.get('date') or air_report.day_of(time.time(), tz)
    try:
        day = air_report.add_days(day, 0)
        a, b = air_report.period_days(period, day)
        t0, t1 = air_report.day_start(a, tz), air_report.day_start(b, tz) + 86400
    except (ValueError, OverflowError):
        raise web.HTTPBadRequest(text='date: YYYY-MM-DD')
    home = await _diary_loc(request, dev)
    if rep.first_day(dev, person, tz):
        await _air_fetch(request.app, dev, person, t0, t1, home)
    return web.json_response(rep.period(dev, person, period, day, tz, home))


@routes.get('/api/{dev}/report/morning')
async def report_morning(request):
    """Ранковий звіт: ніч (повітря там, де спали), сон і пульс з годинника, порада дня, одне припущення."""
    dev = _dev(request)
    person, rep, d = _where_person(request), request.app['air'], request.app['diary']
    prof = d.profile(dev, person) or {}
    off = diary_mod.mode_of(prof) == 'off'
    now, ents, f_now, ins = await _diary_now(request, dev, person, prof)
    tz = rep.tz_of(dev, person, _tz_arg(request))
    day = air_report.day_of(now, tz)
    health = {} if 'body' in diary_mod.effective_off(prof) else d.health(dev, person)
    f_now = {k: v for k, v in f_now.items() if not k.startswith(('sleep_', 'rhr', 'steps_'))}
    f_now.update(diary_mod.health_factors(health, now, tz))      # за днем людини, а не за UTC
    home = await _diary_loc(request, dev)
    t0 = air_report.day_start(day, tz)
    night = air_report.night_of(rep.slots(dev, person, t0 - 2 * 3600, t0 + 7 * 3600, tz, home), tz)
    links = None
    if health and not off:
        try:
            links = await _body_links(request, dev, person, ents, rep.prev_days(dev, person, health, tz, home))
        except Exception as ex:
            log.warning('morning links: %s', ex)
    g, key = None, f'airguess:{dev}:{person}'
    if not off:
        told = d.kv_get(key) or {}
        hit = air_report.guess(ins if ins.get('ready') else None, links, told, day)
        if hit:
            g = hit[1]
            if told.get(hit[0]) != day:
                d.kv_set(key, {**told, hit[0]: day})
    ol = diary_mod.outlook(prof, f_now, ins)
    topic = None if off else await _morning_topic(request, d, dev, person, f_now, day, tz, home)
    # тривалі умови (сухо щодня) — у сповіщенні раз на тиждень або коли змінилось
    lkey = f'lasting:{dev}:{person}'
    told = d.kv_get(lkey) or {}
    lv = {r['key']: r['level'] for r in ol['risks']}
    nk = lambda k: k if k == 'dry' else 'night_' + k      # сухо вночі = те саме «сухо в кімнаті»
    for i, part in ((1, 'warn'), (2, 'bad')):
        for k in (night or {}).get(part) or ():
            lv[nk(k)] = max(lv.get(nk(k), 0), i)
    # звичне для цього дому: ночі за 2 тижні (kv nights:) → що цієї ночі помітно гірше, ніж зазвичай
    nkey = f'nights:{dev}:{person}'
    hist = d.kv_get(nkey) or {}
    drift = air_report.night_drift(night, air_report.night_usual(hist, day))
    if night and night.get('items'):
        hist = {k: v for k, v in hist.items() if k >= air_report.add_days(day, -30)}
        hist[day] = {i['key']: i['v'] for i in night['items'] if i.get('v') is not None}
        d.kv_set(nkey, hist)
    crit = {nk(k) for k in (night or {}).get('bad') or ()}
    dr = {nk(k) for k in drift}
    hush = {k for k, l in lv.items() if not diary_mod.lasting_fresh(told, k, l, day, k in crit, k in dr)}
    quiet = hush | {k[6:] for k in hush if k.startswith('night_')}
    out = air_report.morning(day, night, f_now, ol,
                             diary_advice.advice(None if off else ins, prof, links), g, health, quiet, drift,
                             topic)
    said = {k for k in lv if k in diary_mod.LASTING and k not in hush}
    _lasting_update(d, lkey, told, f_now, prof, ins, now, said=said, levels=lv, day=day)
    out['learn'] = {'days': ins.get('days', 0), 'need_days': ins.get('need_days', diary_mod.MIN_DAYS),
                    'nights': (links or {}).get('n', 0), 'need_nights': diary_advice.LINK_NEED}
    return web.json_response(out)


async def _air_loop(app):
    """Раз на 3 год підсумувати минулі доби: трек живе 180 днів, а річному звіту треба все."""
    await asyncio.sleep(120)
    while True:
        rep, now = app['air'], time.time()
        for dev, person in rep.people(now - air_report.KEEP_RAW * 86400):
            home = app['diary'].kv_get('loc_' + dev)
            if not home:
                continue
            try:
                tz = rep.tz_of(dev, person)
                today = air_report.day_of(now, tz)
                first = max(rep.first_day(dev, person, tz) or today, air_report.add_days(today, -air_report.KEEP_RAW))
                await _air_fetch(app, dev, person, now - 3 * 86400, now, tuple(home), 120)
                for day in air_report.days_between(first, air_report.add_days(today, -1)):
                    rep.day(dev, person, day, tz, tuple(home))
                    await asyncio.sleep(0)
            except Exception as ex:
                log.warning('air report %s: %s', dev, ex)
        await asyncio.sleep(3 * 3600)


@routes.get('/api/{dev}/diary.csv')
async def diary_csv(request):
    dev = _dev(request)
    d = request.app['diary']
    ents = d.entries(dev, 0, time.time() + 600, _diary_reader(request, dev))
    fkeys = list(diary_mod.FACTORS) + [k for k in diary_mod.CATS if k not in diary_mod.FACTORS]
    lines = [','.join(['time', 'person', 'well', 'mood', 'tags', 'note'] + fkeys)]
    for e in ents:
        f = e['factors'] or {}
        t = time.strftime('%Y-%m-%d %H:%M', time.gmtime(e['ts'] + e['tz'] * 60))
        note = '"' + e['note'].replace('"', '""') + '"'
        lines.append(','.join([t, e['person'], str(e['well'] or ''), str(e['mood'] or ''),
                               ' '.join(e['tags']), note] + [str(f.get(k, '')) for k in fkeys]))
    return web.Response(text='\n'.join(lines) + '\n', content_type='text/csv', charset='utf-8',
                        headers={'Content-Disposition': f'attachment; filename="{dev}-diary.csv"'})
def _kick_mqtt(app):
    """Розірвати MQTT-з'єднання людини (доступ забрали) — додаток перепідключиться
    і отримає лише дозволені станції."""
    def kick(uid, dev=None):
        for w in list(app['mqtt_users'].get(uid, ())):
            asyncio.ensure_future(w.close())
    return kick


async def _prune_loop(app):
    while True:
        try:
            app['db'].prune(HISTORY_DAYS)
        except Exception as e:
            log.warning('prune: %s', e)
        await asyncio.sleep(6 * 3600)


async def _startup(app):
    app['http'] = aiohttp.ClientSession()
    app['tasks'] = [asyncio.ensure_future(app['bus'].run()), asyncio.ensure_future(_prune_loop(app)),
                    asyncio.ensure_future(app['bus'].links_loop()), asyncio.ensure_future(_air_loop(app))]


async def _cleanup(app):
    for t in app['tasks']:
        t.cancel()
    await app['http'].close()


def make_app():
    if not (APP_USER and APP_PASS):
        raise SystemExit('APP_USER / APP_PASS не задані в .env')
    app = web.Application(middlewares=[auth_mw], client_max_size=64 * 1024 * 1024)
    app['db'] = DB(DATA / 'history.sqlite')
    app['bus'] = Bus(app['db'])
    app['diary'] = diary_mod.Diary(app['db'].c)
    app['where'] = app['diary'].where = whereabouts.Where(app['db'].c)
    app['air'] = air_report.AirReport(app['db'].c, app['diary'], app['where'])
    app['acc'] = accounts.Accounts(app['db'].c, STATION_ID, STATION_PASS, APP_PASS)
    app['mqtt_users'] = {}
    app['acc'].kick = _kick_mqtt(app)
    app['acc'].online = lambda: {(uid, w.get('as_cid')) for uid, ws in app['mqtt_users'].items() for w in ws}
    app.add_routes(accounts.routes)     # раніше за /api/{dev}/… — щоб /api/me не сприймалось як станція
    app.add_routes(routes)
    app.router.add_static('/static', STATIC)
    app.on_startup.append(_startup)
    app.on_cleanup.append(_cleanup)
    return app


if __name__ == '__main__':
    logging.basicConfig(level=logging.INFO, format='%(asctime)s %(levelname)s %(message)s')
    logging.getLogger('aiohttp.access').setLevel(logging.WARNING)
    web.run_app(make_app(), port=int(os.environ.get('PORT', '8080')))
