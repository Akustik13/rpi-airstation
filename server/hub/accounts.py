"""Облікові записи AirStation: кілька людей на одній станції.

Модель (та сама SQLite, що й історія):
  users          — людина: email + пароль (scrypt), ім'я. id = 'u_' + 10 hex, назавжди.
  sessions       — токени входу (Bearer), по одному на телефон/браузер.
  clients        — телефони й браузери людини (видно власнику станції у веб-панелі).
  members        — хто має доступ до станції: role owner|member, status active|pending|denied.
  groups, group_members — групи людей станції («Сім'я», «Гості») для спільного доступу.
  shares         — хто чим поділився: kind ('diary', …) → target 'user:<id>' | 'group:<id>' | 'station'.

Як людина потрапляє на станцію (максимально просто):
  1. Сканує QR станції в додатку → вводить email і пароль (POST /api/auth/enter: вхід, а якщо
     такого email ще немає — реєстрація).
  2. Додаток надсилає POST /api/<id>/join. Якщо в станції ще немає власника і є доказ
     (пароль станції з QR або старий спільний пароль APP_PASS) — людина стає власником.
     Інакше — запит «очікує», власник бачить його в додатку/веб-панелі і тисне «Дозволити».
Старий спільний пароль APP_PASS працює як раніше (адміністратор усього сервера).

MQTT: міст /mqtt перевіряє логін людини сам (див. MqttGuard) і пускає лише до топіків
станцій, де людина активний учасник.
"""
import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import time

from aiohttp import web

EMAIL_RE = re.compile(r'^[^@\s]{1,64}@[^@\s]{1,190}\.[^@\s]{2,}$')
UID_RE = re.compile(r'^u_[0-9a-f]{10}$')
GID_RE = re.compile(r'^g_[0-9a-f]{8}$')
KIND_RE = re.compile(r'^[a-z_]{1,20}$')
SESSION_DAYS = 365
LEGACY = object()     # вхід старим спільним паролем APP_PASS (адміністратор без акаунта)
RESERVED = {'hub', 'auth', 'me', 'devices', 'diary', 'users', 'stations'}

SCHEMA = '''
CREATE TABLE IF NOT EXISTS users(id TEXT PRIMARY KEY, email TEXT UNIQUE COLLATE NOCASE, name TEXT,
    pw TEXT, created REAL, admin INTEGER DEFAULT 0, disabled INTEGER DEFAULT 0);
CREATE TABLE IF NOT EXISTS sessions(token TEXT PRIMARY KEY, user_id TEXT, created REAL, last_seen REAL,
    client_id TEXT, client_name TEXT);
CREATE TABLE IF NOT EXISTS clients(user_id TEXT, client_id TEXT, name TEXT, platform TEXT, app_ver TEXT,
    first_seen REAL, last_seen REAL, via TEXT, ip TEXT, PRIMARY KEY(user_id, client_id));
CREATE TABLE IF NOT EXISTS members(dev TEXT, user_id TEXT, role TEXT, status TEXT, created REAL,
    decided_by TEXT, decided_at REAL, note TEXT, PRIMARY KEY(dev, user_id));
CREATE TABLE IF NOT EXISTS groups(id TEXT PRIMARY KEY, dev TEXT, name TEXT, owner_id TEXT, created REAL);
CREATE TABLE IF NOT EXISTS group_members(group_id TEXT, user_id TEXT, PRIMARY KEY(group_id, user_id));
CREATE TABLE IF NOT EXISTS invites(code TEXT PRIMARY KEY, dev TEXT, created_by TEXT, created REAL,
    expires REAL, uses_left INTEGER, role TEXT);
CREATE TABLE IF NOT EXISTS shares(owner_id TEXT, kind TEXT, target TEXT, dev TEXT, created REAL,
    PRIMARY KEY(owner_id, kind, target, dev));
'''


def init(conn):
    conn.executescript(SCHEMA)
    conn.commit()


# ── паролі й токени ─────────────────────────────────────────────────────────
def hash_pw(pw, salt=None, n=1 << 14):
    salt = salt or secrets.token_bytes(16)
    h = hashlib.scrypt(pw.encode(), salt=salt, n=n, r=8, p=1, dklen=32)
    return f'scrypt${n}${base64.b64encode(salt).decode()}${base64.b64encode(h).decode()}'


def check_pw(pw, stored):
    try:
        _, n, salt, h = stored.split('$')
        calc = hashlib.scrypt(pw.encode(), salt=base64.b64decode(salt), n=int(n), r=8, p=1, dklen=32)
        return hmac.compare_digest(calc, base64.b64decode(h))
    except Exception:
        return False


def _tok_key(token):
    return hashlib.sha256(token.encode()).hexdigest()       # у базі лише хеш токена


def _row_user(r):
    return {'id': r[0], 'email': r[1], 'name': r[2] or r[1].split('@')[0], 'admin': bool(r[3])}


class Accounts:
    def __init__(self, conn, station_id='', station_pass='', app_pass=''):
        self.c = conn
        self.station_id, self.station_pass, self.app_pass = station_id, station_pass, app_pass
        init(conn)
        self._pw_cache = {}          # (email, sha256(pw)) -> (uid, t) — щоб не рахувати scrypt щоразу
        self._fails = {}             # ip -> [count, t0]
        self.kick = None             # callback(user_id, dev|None) — розірвати MQTT-з'єднання
        self.online = lambda: set()  # {(user_id, client_id)} — зараз на зв'язку через /mqtt

    # ── користувачі ──
    def user(self, uid):
        r = self.c.execute('SELECT id, email, name, admin FROM users WHERE id=? AND disabled=0', (uid,)).fetchone()
        return _row_user(r) if r else None

    def by_email(self, email):
        return self.c.execute('SELECT id, email, name, admin, pw FROM users WHERE email=? AND disabled=0',
                              (email.strip(),)).fetchone()

    def first_admin(self):
        r = self.c.execute('SELECT id, email, name, admin FROM users WHERE admin=1 AND disabled=0 '
                           'ORDER BY created LIMIT 1').fetchone()
        return _row_user(r) if r else None

    def create_user(self, email, pw, name='', admin=False):
        email = email.strip()
        if not EMAIL_RE.match(email):
            raise web.HTTPBadRequest(text='Невірний email')
        if len(pw) < 6:
            raise web.HTTPBadRequest(text='Пароль має бути щонайменше 6 символів')
        if self.by_email(email):
            raise web.HTTPConflict(text='Такий email уже зареєстрований')
        uid = 'u_' + secrets.token_hex(5)
        self.c.execute('INSERT INTO users(id, email, name, pw, created, admin) VALUES(?,?,?,?,?,?)',
                       (uid, email, (name or '').strip()[:60], hash_pw(pw), time.time(), int(admin)))
        self.c.commit()
        return self.user(uid)

    def verify(self, email, pw):
        """email+пароль → user або None (з кешем, бо scrypt повільний навмисно)."""
        if not email or not pw:
            return None
        key = (email.strip().lower(), hashlib.sha256(pw.encode()).hexdigest())
        hit = self._pw_cache.get(key)
        if hit and time.time() - hit[1] < 600:
            return self.user(hit[0])
        r = self.by_email(email)
        if not r or not check_pw(pw, r[4]):
            return None
        self._pw_cache[key] = (r[0], time.time())
        return _row_user(r)

    def set_password(self, uid, pw):
        if len(pw) < 6:
            raise web.HTTPBadRequest(text='Пароль має бути щонайменше 6 символів')
        self.c.execute('UPDATE users SET pw=? WHERE id=?', (hash_pw(pw), uid))
        self.c.execute('DELETE FROM sessions WHERE user_id=?', (uid,))
        self.c.commit()
        self._pw_cache = {k: v for k, v in self._pw_cache.items() if v[0] != uid}

    # ── сесії ──
    def new_session(self, uid, client_id='', client_name=''):
        token = secrets.token_urlsafe(32)
        now = time.time()
        self.c.execute('INSERT INTO sessions VALUES(?,?,?,?,?,?)',
                       (_tok_key(token), uid, now, now, client_id[:80], client_name[:80]))
        self.c.commit()
        return token

    def legacy_uid(self):
        # сесія старого пароля жива, лише поки APP_PASS не змінили
        return '__legacy__' + hashlib.sha256(('as:' + self.app_pass).encode()).hexdigest()[:12]

    def by_token(self, token):
        k = _tok_key(token)
        r = self.c.execute('SELECT user_id, last_seen FROM sessions WHERE token=?', (k,)).fetchone()
        if not r or time.time() - r[1] > SESSION_DAYS * 86400:
            return None
        if time.time() - r[1] > 600:
            self.c.execute('UPDATE sessions SET last_seen=? WHERE token=?', (time.time(), k))
            self.c.commit()
        if r[0].startswith('__legacy__'):
            return LEGACY if r[0] == self.legacy_uid() else None
        return self.user(r[0])

    def drop_session(self, token):
        self.c.execute('DELETE FROM sessions WHERE token=?', (_tok_key(token),))
        self.c.commit()

    # ── телефони/браузери ──
    def seen_client(self, uid, client_id, name='', platform='', app_ver='', via='http', ip=''):
        if not uid or not client_id:
            return
        now = time.time()
        r = self.c.execute('SELECT last_seen FROM clients WHERE user_id=? AND client_id=?',
                           (uid, client_id[:80])).fetchone()
        if r and now - r[0] < 60:
            return
        self.c.execute(
            'INSERT INTO clients VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(user_id, client_id) DO UPDATE SET '
            'name=COALESCE(NULLIF(excluded.name, \'\'), name), platform=COALESCE(NULLIF(excluded.platform, \'\'), platform), '
            'app_ver=COALESCE(NULLIF(excluded.app_ver, \'\'), app_ver), last_seen=excluded.last_seen, '
            'via=excluded.via, ip=excluded.ip',
            (uid, client_id[:80], name[:80], platform[:40], app_ver[:40], now, now, via, ip[:60]))
        self.c.commit()

    def clients(self, uid):
        on = self.online()
        return [{'id': cid, 'name': n or cid, 'platform': p or '', 'app_ver': v or '', 'first_seen': f,
                 'last_seen': l, 'via': via, 'online': (uid, cid) in on}
                for cid, n, p, v, f, l, via in self.c.execute(
                    'SELECT client_id, name, platform, app_ver, first_seen, last_seen, via FROM clients '
                    'WHERE user_id=? ORDER BY last_seen DESC', (uid,))]

    # ── доступ до станцій ──
    def membership(self, dev, uid):
        r = self.c.execute('SELECT role, status FROM members WHERE dev=? AND user_id=?', (dev, uid)).fetchone()
        return {'role': r[0], 'status': r[1]} if r else None

    def is_owner(self, dev, user):
        if user.get('admin'):
            return True
        m = self.membership(dev, user['id'])
        return bool(m and m['status'] == 'active' and m['role'] == 'owner')

    def can_access(self, dev, user):
        if user.get('admin'):
            return True
        m = self.membership(dev, user['id'])
        return bool(m and m['status'] == 'active')

    def stations_of(self, user):
        """Активні станції людини (адміністратор — усі відомі)."""
        devs = {r[0] for r in self.c.execute(
            "SELECT dev FROM members WHERE user_id=? AND status='active'", (user['id'],))}
        if user.get('admin'):
            devs |= {r[0] for r in self.c.execute('SELECT dev FROM devices')}
            if self.station_id:
                devs.add(self.station_id)
        return devs

    def has_owner(self, dev):
        return self.c.execute("SELECT 1 FROM members WHERE dev=? AND role='owner' AND status='active'",
                              (dev,)).fetchone() is not None

    def set_member(self, dev, uid, role, status, by=None, note=None):
        now = time.time()
        self.c.execute(
            'INSERT INTO members VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(dev, user_id) DO UPDATE SET '
            'role=excluded.role, status=excluded.status, decided_by=excluded.decided_by, '
            'decided_at=excluded.decided_at, note=COALESCE(excluded.note, note)',
            (dev, uid, role, status, now, by, now if by else None, note))
        self.c.commit()

    def members(self, dev, with_pending=False):
        out = []
        q = ('SELECT m.user_id, u.email, u.name, m.role, m.status, m.created, m.note FROM members m '
             'JOIN users u ON u.id=m.user_id WHERE m.dev=? AND u.disabled=0 ' +
             ('' if with_pending else "AND m.status='active' ") + 'ORDER BY m.status, m.created')
        for uid, email, name, role, status, created, note in self.c.execute(q, (dev,)):
            out.append({'id': uid, 'email': email, 'name': name or email.split('@')[0], 'role': role,
                        'status': status, 'since': created, 'note': note or '', 'clients': self.clients(uid)})
        return out

    def pending_for(self, user):
        """Запити на доступ до станцій, де людина власник."""
        devs = [d for d in self.stations_of(user) if self.is_owner(d, user)]
        out = []
        for d in devs:
            out += [dict(m, dev=d) for m in self.members(d, True) if m['status'] == 'pending']
        return out

    # ── групи ──
    def groups(self, dev):
        out = []
        for gid, name, owner, created in self.c.execute(
                'SELECT id, name, owner_id, created FROM groups WHERE dev=? ORDER BY created', (dev,)):
            ids = [r[0] for r in self.c.execute('SELECT user_id FROM group_members WHERE group_id=?', (gid,))]
            out.append({'id': gid, 'name': name, 'owner': owner, 'members': ids})
        return out

    def group(self, gid):
        r = self.c.execute('SELECT id, dev, name, owner_id FROM groups WHERE id=?', (gid,)).fetchone()
        return {'id': r[0], 'dev': r[1], 'name': r[2], 'owner': r[3]} if r else None

    # ── спільний доступ ──
    def shares(self, dev, uid, kind):
        mine = [{'target': t, 'created': c} for t, c in self.c.execute(
            'SELECT target, created FROM shares WHERE owner_id=? AND kind=? AND dev=?', (uid, kind, dev))]
        return mine


def visible_owners(conn, viewer_id, kind='diary', dev=None):
    """Чиї записи виду `kind` може бачити `viewer_id` на станції `dev`:
    він сам + ті, хто поділився з ним особисто ('user:<id>'), з його групою ('group:<id>')
    або з усією станцією ('station'). Ділитися можна лише з активними учасниками станції,
    а видно лише тих, хто досі активний учасник."""
    out = {viewer_id}
    if not viewer_id:
        return out
    dev_q = '' if dev is None else ' AND s.dev=?'
    args = [] if dev is None else [dev]
    groups = [r[0] for r in conn.execute('SELECT group_id FROM group_members WHERE user_id=?', (viewer_id,))]
    targets = ['user:' + viewer_id, 'station'] + ['group:' + g for g in groups]
    ph = ','.join('?' * len(targets))
    rows = conn.execute(
        f'SELECT DISTINCT s.owner_id, s.target, s.dev FROM shares s WHERE s.kind=? AND s.target IN ({ph}){dev_q}',
        [kind] + targets + args).fetchall()
    for owner, target, d in rows:
        if target == 'station':
            # «всій станції» — лише якщо глядач теж її учасник
            ok = conn.execute("SELECT 1 FROM members WHERE dev=? AND user_id=? AND status='active'",
                              (d, viewer_id)).fetchone()
            if not ok:
                continue
        out.add(owner)
    return out


# ── HTTP: визначення людини ─────────────────────────────────────────────────
def client_info(request):
    h = request.headers
    from urllib.parse import unquote
    return {'client_id': h.get('X-Client-Id', '')[:80], 'name': unquote(h.get('X-Client-Name', ''))[:80],
            'platform': h.get('X-Client-Platform', '')[:40], 'app_ver': h.get('X-Client-Ver', '')[:40]}


def _ip(request):
    return (request.headers.get('X-Forwarded-For', '').split(',')[0].strip() or request.remote or '')[:60]


def identify(acc, request, basic_user, basic_pass):
    """Повертає user (dict) або None. Bearer-токен або Basic email:пароль."""
    h = request.headers.get('Authorization', '')
    user = None
    if h.startswith('Bearer '):
        user = acc.by_token(h[7:].strip())
    elif basic_user == 'token' and basic_pass:
        user = acc.by_token(basic_pass)             # додаток: той самий токен, що й для MQTT
    elif basic_user and '@' in basic_user:
        user = acc.verify(basic_user, basic_pass)
    if user is None and not h:
        tok = request.cookies.get('as_token')        # веб-панель (картинки <img> без заголовків)
        if tok:
            user = acc.by_token(tok)
    if user and user is not LEGACY:
        ci = client_info(request)
        if ci['client_id']:
            acc.seen_client(user['id'], ci['client_id'], ci['name'], ci['platform'], ci['app_ver'],
                            'http', _ip(request))
    return user


def _rate_check(acc, request):
    ip = _ip(request)
    n, t0 = acc._fails.get(ip, (0, time.time()))
    if time.time() - t0 > 900:
        n, t0 = 0, time.time()
    if n >= 20:
        raise web.HTTPTooManyRequests(text='Забагато спроб, зачекайте 15 хвилин')
    return ip, n, t0


def _fail(acc, ip, n, t0):
    acc._fails[ip] = (n + 1, t0)


# ── HTTP: маршрути ──────────────────────────────────────────────────────────
routes = web.RouteTableDef()


def _acc(request) -> Accounts:
    return request.app['acc']


def _me(request):
    u = request.get('user')
    if not u:
        raise web.HTTPForbidden(text='Потрібен особистий акаунт (email і пароль)')
    return u


def _session_reply(acc, user, request, body, status=200):
    ci = client_info(request)
    cid = str(body.get('client_id') or ci['client_id'])[:80]
    cname = str(body.get('client_name') or ci['name'])[:80]
    token = acc.new_session(user['id'], cid, cname)
    if cid:
        acc.seen_client(user['id'], cid, cname, str(body.get('platform') or ci['platform']),
                        str(body.get('app_ver') or ci['app_ver']), 'http', _ip(request))
    resp = web.json_response({'token': token, 'user': user, 'created': status == 201}, status=status)
    if body.get('cookie'):
        resp.set_cookie('as_token', token, max_age=SESSION_DAYS * 86400, httponly=True, samesite='Lax',
                        secure=request.secure or request.headers.get('X-Forwarded-Proto') == 'https')
    return resp


@routes.post('/api/auth/enter')
async def auth_enter(request):
    """Одна форма «email + пароль»: вхід, а якщо email новий — реєстрація.
    Тіло: {email, password, name?, client_id?, client_name?, platform?, app_ver?, cookie?}.
    Хто зайшов старим спільним паролем (APP_PASS) і створює акаунт — стає адміністратором."""
    acc = _acc(request)
    body = await request.json()
    if body.get('probe'):
        return web.json_response({'accounts': 1})     # додаток перевіряє, чи сервер уміє акаунти
    email, pw = str(body.get('email') or '').strip(), str(body.get('password') or '')
    ip, n, t0 = _rate_check(acc, request)
    if '@' not in email:
        # лише пароль (або старий логін на кшталт «slavik») — старий спільний пароль
        if acc.app_pass and hmac.compare_digest(pw.encode(), acc.app_pass.encode()):
            token = acc.new_session(acc.legacy_uid(), client_info(request)['client_id'])
            resp = web.json_response({'token': token, 'user': acc.first_admin(), 'legacy': True})
            if body.get('cookie'):
                resp.set_cookie('as_token', token, max_age=SESSION_DAYS * 86400, httponly=True, samesite='Lax',
                                secure=request.secure or request.headers.get('X-Forwarded-Proto') == 'https')
            return resp
        _fail(acc, ip, n, t0)
        if not email:
            raise web.HTTPUnauthorized(text='Невірний пароль')
        raise web.HTTPBadRequest(text='Введіть email (або лише старий пароль сервера)')
    row = acc.by_email(email) if email else None
    # хто знає старий спільний пароль (вхід ним, або додаток передає збережений) — адміністратор
    admin = bool(request.get('legacy')) or _is_app_pass(acc, body.get('admin_pass'))
    if row:
        user = acc.verify(email, pw)
        if not user:
            _fail(acc, ip, n, t0)
            raise web.HTTPUnauthorized(text='Невірний пароль')
        if admin:
            user = _make_admin(acc, user)
        return _session_reply(acc, user, request, body)
    user = acc.create_user(email, pw, str(body.get('name') or ''), admin=admin)
    if admin:
        user = _make_admin(acc, user)
    return _session_reply(acc, user, request, body, status=201)


def _is_app_pass(acc, s):
    return bool(s) and bool(acc.app_pass) and hmac.compare_digest(str(s).encode(), acc.app_pass.encode())


def _make_admin(acc, user):
    """Адміністратор сервера; якщо в головної станції ще немає власника — він і власник."""
    if not user.get('admin'):
        acc.c.execute('UPDATE users SET admin=1 WHERE id=?', (user['id'],))
        acc.c.commit()
    if acc.station_id and not acc.has_owner(acc.station_id):
        acc.set_member(acc.station_id, user['id'], 'owner', 'active', by=user['id'])
    return acc.user(user['id'])


@routes.post('/api/auth/logout')
async def auth_logout(request):
    h = request.headers.get('Authorization', '')
    tok = h[7:].strip() if h.startswith('Bearer ') else request.cookies.get('as_token')
    if tok:
        _acc(request).drop_session(tok)
    resp = web.json_response({'ok': True})
    resp.del_cookie('as_token')
    return resp


@routes.get('/api/me')
async def me(request):
    acc = _acc(request)
    u = request.get('user')
    if not u:
        # старий спільний пароль без акаунта
        return web.json_response({'user': None, 'legacy': True, 'stations': [
            {'id': d, 'role': 'owner', 'status': 'active'} for d in sorted(
                {r[0] for r in acc.c.execute('SELECT dev FROM devices')} | ({acc.station_id} - {''}))],
            'pending': [], 'clients': []})
    st = []
    for d, role, status in acc.c.execute('SELECT dev, role, status FROM members WHERE user_id=? '
                                         'ORDER BY created', (u['id'],)):
        st.append({'id': d, 'role': role, 'status': status})
    if u.get('admin'):
        have = {s['id'] for s in st}
        st += [{'id': d, 'role': 'admin', 'status': 'active'} for d in sorted(acc.stations_of(u) - have)]
    return web.json_response({'user': u, 'legacy': False, 'stations': st,
                              'pending': acc.pending_for(u), 'clients': acc.clients(u['id'])})


@routes.post('/api/me')
async def me_update(request):
    acc, u = _acc(request), _me(request)
    body = await request.json()
    if 'name' in body:
        acc.c.execute('UPDATE users SET name=? WHERE id=?', (str(body['name']).strip()[:60], u['id']))
        acc.c.commit()
    if body.get('new_password'):
        r = acc.by_email(u['email'])
        if not check_pw(str(body.get('password') or ''), r[4]):
            raise web.HTTPForbidden(text='Невірний поточний пароль')
        acc.set_password(u['id'], str(body['new_password']))
        return _session_reply(acc, acc.user(u['id']), request, body)
    return web.json_response({'ok': True, 'user': acc.user(u['id'])})


@routes.delete('/api/me/clients/{cid}')
async def me_client_forget(request):
    acc, u = _acc(request), _me(request)
    cid = request.match_info['cid']
    acc.c.execute('DELETE FROM clients WHERE user_id=? AND client_id=?', (u['id'], cid))
    acc.c.execute('DELETE FROM sessions WHERE user_id=? AND client_id=?', (u['id'], cid))
    acc.c.commit()
    return web.json_response({'ok': True})


def _known_station(acc, dev):
    return dev == acc.station_id or acc.c.execute('SELECT 1 FROM devices WHERE dev=?', (dev,)).fetchone()


@routes.post('/api/{dev}/join')
async def join(request):
    """Запит доступу до станції (після сканування QR).
    Тіло: {note?, proof?, admin_pass?}. proof = пароль станції з QR (поле pass) — якщо в
    станції ще немає власника, людина з доказом стає власником одразу. admin_pass (або proof)
    = старий спільний пароль APP_PASS — людина стає адміністратором і отримує доступ одразу."""
    acc, u = _acc(request), _me(request)
    dev = request.match_info['dev']
    if not _known_station(acc, dev):
        raise web.HTTPNotFound(text='Станцію не знайдено на сервері')
    body = await request.json() if request.can_read_body else {}
    cur = acc.membership(dev, u['id'])
    if cur and cur['status'] == 'active':
        return web.json_response({'status': 'active', 'role': cur['role']})
    invite = str(body.get('invite') or '').strip().upper()
    if invite:
        r = acc.c.execute('SELECT created_by, expires, uses_left, role FROM invites WHERE code=? AND dev=?',
                          (invite, dev)).fetchone()
        if not r or r[1] < time.time() or r[2] <= 0:
            raise web.HTTPGone(text='Запрошення недійсне або прострочене — попросіть нове')
        acc.c.execute('UPDATE invites SET uses_left=uses_left-1 WHERE code=?', (invite,))
        acc.set_member(dev, u['id'], r[3] or 'member', 'active', by=r[0])
        return web.json_response({'status': 'active', 'role': r[3] or 'member'})
    proof = str(body.get('proof') or '')
    if _is_app_pass(acc, body.get('admin_pass')) or _is_app_pass(acc, proof):
        u = _make_admin(acc, u)                  # телефон знає старий пароль сервера
    proven = bool(proof) and dev == acc.station_id and acc.station_pass and \
        hmac.compare_digest(proof.encode(), acc.station_pass.encode())
    if u.get('admin') or (proven and not acc.has_owner(dev)):
        acc.set_member(dev, u['id'], 'owner', 'active', by=u['id'])
        return web.json_response({'status': 'active', 'role': 'owner'})
    if cur and cur['status'] == 'denied' and time.time() - (acc.c.execute(
            'SELECT decided_at FROM members WHERE dev=? AND user_id=?', (dev, u['id'])).fetchone()[0] or 0) < 3600:
        return web.json_response({'status': 'denied'})
    acc.set_member(dev, u['id'], 'member', 'pending', note=str(body.get('note') or '')[:200])
    return web.json_response({'status': 'pending'})


def _owner_or_403(acc, dev, u):
    if not acc.is_owner(dev, u):
        raise web.HTTPForbidden(text='Лише власник станції')


@routes.get('/api/{dev}/members')
async def members(request):
    acc, dev = _acc(request), request.match_info['dev']
    u = request.get('user') or {'id': '', 'admin': True}       # старий пароль = адміністратор
    owner = acc.is_owner(dev, u)
    return web.json_response({'members': acc.members(dev, with_pending=owner), 'owner': owner,
                              'groups': acc.groups(dev), 'me': u.get('id')})


@routes.post('/api/{dev}/members')
async def member_add(request):
    """Власник додає людину за email (якщо вона вже зареєстрована)."""
    acc, dev = _acc(request), request.match_info['dev']
    u = request.get('user') or {'id': None, 'admin': True}
    _owner_or_403(acc, dev, u)
    body = await request.json()
    r = acc.by_email(str(body.get('email') or ''))
    if not r:
        raise web.HTTPNotFound(text='Немає акаунта з таким email — хай людина спершу зайде в додатку')
    role = 'owner' if body.get('role') == 'owner' else 'member'
    acc.set_member(dev, r[0], role, 'active', by=u.get('id') or 'admin')
    return web.json_response({'ok': True})


@routes.post('/api/{dev}/members/{uid}')
async def member_action(request):
    """{action: approve|deny|remove|role, role?: owner|member}"""
    acc, dev, uid = _acc(request), request.match_info['dev'], request.match_info['uid']
    u = request.get('user') or {'id': None, 'admin': True}
    body = await request.json()
    action = body.get('action')
    cur = acc.membership(dev, uid)
    if not cur:
        raise web.HTTPNotFound(text='Немає такого учасника')
    self_leave = action == 'remove' and uid == u.get('id')
    if not self_leave:
        _owner_or_403(acc, dev, u)
    by = u.get('id') or 'admin'
    owners = acc.c.execute("SELECT COUNT(*) FROM members WHERE dev=? AND role='owner' AND status='active'",
                           (dev,)).fetchone()[0]
    last_owner = cur['role'] == 'owner' and cur['status'] == 'active' and owners <= 1
    if action == 'approve':
        acc.set_member(dev, uid, body.get('role') if body.get('role') in ('owner', 'member') else 'member',
                       'active', by=by)
    elif action == 'deny':
        if last_owner:
            raise web.HTTPConflict(text='Це єдиний власник станції')
        acc.set_member(dev, uid, cur['role'], 'denied', by=by)
        _kick(request, uid, dev)
    elif action == 'remove':
        if last_owner:
            raise web.HTTPConflict(text='Це єдиний власник станції — спершу призначте іншого')
        acc.c.execute('DELETE FROM members WHERE dev=? AND user_id=?', (dev, uid))
        acc.c.execute('DELETE FROM group_members WHERE user_id=? AND group_id IN '
                      '(SELECT id FROM groups WHERE dev=?)', (uid, dev))
        acc.c.commit()
        _kick(request, uid, dev)
    elif action == 'role':
        role = body.get('role')
        if role not in ('owner', 'member'):
            raise web.HTTPBadRequest(text='role: owner|member')
        if last_owner and role != 'owner':
            raise web.HTTPConflict(text='Це єдиний власник станції')
        acc.set_member(dev, uid, role, cur['status'], by=by)
    else:
        raise web.HTTPBadRequest(text='action: approve|deny|remove|role')
    return web.json_response({'ok': True, 'member': acc.membership(dev, uid)})


def _kick(request, uid, dev):
    k = _acc(request).kick
    if k:
        k(uid, dev)


# ── запрошення: власник показує QR/код, людина сканує — і одразу має доступ ──
INVITE_ALPHABET = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'


@routes.post('/api/{dev}/invites')
async def invite_create(request):
    """{hours?: 24, uses?: 1, role?: member|owner} → {code, expires}. Код вводиться в додатку або
    йде в QR: airstation://join?v=1&host=…&id=<dev>&invite=<code>"""
    acc, dev = _acc(request), request.match_info['dev']
    u = request.get('user') or {'id': None, 'admin': True}
    _owner_or_403(acc, dev, u)
    body = await request.json() if request.can_read_body else {}
    hours = max(1, min(float(body.get('hours') or 24), 24 * 30))
    uses = max(1, min(int(body.get('uses') or 1), 50))
    role = 'owner' if body.get('role') == 'owner' else 'member'
    code = ''.join(secrets.choice(INVITE_ALPHABET) for _ in range(8))
    exp = time.time() + hours * 3600
    acc.c.execute('DELETE FROM invites WHERE expires<? OR uses_left<=0', (time.time(),))
    acc.c.execute('INSERT INTO invites VALUES(?,?,?,?,?,?,?)', (code, dev, u.get('id') or 'admin',
                                                              time.time(), exp, uses, role))
    acc.c.commit()
    return web.json_response({'code': code, 'expires': exp, 'uses': uses, 'role': role,
                              'link': join_link(request, dev, code)})


def join_link(request, dev, code):
    host = os.environ.get('PUBLIC_URL', '').rstrip('/')
    if not host:
        proto = request.headers.get('X-Forwarded-Proto') or request.scheme
        host = f"{proto}://{request.headers.get('X-Forwarded-Host') or request.host}"
    from urllib.parse import urlencode
    return 'airstation://join?' + urlencode({'v': 1, 'host': host, 'id': dev, 'invite': code})


def qr_svg(text):
    import qrcodegen
    q = qrcodegen.QrCode.encode_text(text, qrcodegen.QrCode.Ecc.MEDIUM)
    n, b = q.get_size(), 3
    path = ''.join(f'M{x + b},{y + b}h1v1h-1z' for y in range(n) for x in range(n) if q.get_module(x, y))
    return (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {n + 2 * b} {n + 2 * b}" shape-rendering="crispEdges">'
            f'<rect width="100%" height="100%" fill="#fff"/><path d="{path}" fill="#000"/></svg>')


@routes.get('/api/{dev}/invites/{code}/qr.svg')
async def invite_qr(request):
    acc, dev = _acc(request), request.match_info['dev']
    u = request.get('user') or {'id': None, 'admin': True}
    _owner_or_403(acc, dev, u)
    code = request.match_info['code']
    if not acc.c.execute('SELECT 1 FROM invites WHERE dev=? AND code=?', (dev, code)).fetchone():
        raise web.HTTPNotFound()
    return web.Response(text=qr_svg(join_link(request, dev, code)), content_type='image/svg+xml',
                        headers={'Cache-Control': 'no-store'})


@routes.get('/api/{dev}/invites')
async def invite_list(request):
    acc, dev = _acc(request), request.match_info['dev']
    u = request.get('user') or {'id': None, 'admin': True}
    _owner_or_403(acc, dev, u)
    rows = acc.c.execute('SELECT code, expires, uses_left, role FROM invites WHERE dev=? AND expires>? '
                         'AND uses_left>0 ORDER BY created DESC', (dev, time.time())).fetchall()
    return web.json_response({'invites': [{'code': c, 'expires': e, 'uses': n, 'role': r,
                                           'link': join_link(request, dev, c)} for c, e, n, r in rows]})


@routes.delete('/api/{dev}/invites/{code}')
async def invite_delete(request):
    acc, dev = _acc(request), request.match_info['dev']
    u = request.get('user') or {'id': None, 'admin': True}
    _owner_or_403(acc, dev, u)
    acc.c.execute('DELETE FROM invites WHERE dev=? AND code=?', (dev, request.match_info['code']))
    acc.c.commit()
    return web.json_response({'ok': True})


# ── групи ──
@routes.get('/api/{dev}/groups')
async def groups(request):
    return web.json_response({'groups': _acc(request).groups(request.match_info['dev'])})


@routes.post('/api/{dev}/groups')
async def group_create(request):
    acc, dev = _acc(request), request.match_info['dev']
    u = request.get('user') or {'id': 'admin', 'admin': True}
    body = await request.json()
    name = str(body.get('name') or '').strip()[:40]
    if not name:
        raise web.HTTPBadRequest(text='Назва групи?')
    gid = 'g_' + secrets.token_hex(4)
    acc.c.execute('INSERT INTO groups VALUES(?,?,?,?,?)', (gid, dev, name, u['id'], time.time()))
    for m in body.get('members') or []:
        if acc.can_access(dev, {'id': m, 'admin': False}):
            acc.c.execute('INSERT OR IGNORE INTO group_members VALUES(?,?)', (gid, m))
    acc.c.commit()
    return web.json_response({'ok': True, 'group': next(g for g in acc.groups(dev) if g['id'] == gid)})


@routes.post('/api/{dev}/groups/{gid}')
async def group_edit(request):
    """{name?, add?: [uid], remove?: [uid]} — автор групи або власник станції."""
    acc, dev, gid = _acc(request), request.match_info['dev'], request.match_info['gid']
    u = request.get('user') or {'id': 'admin', 'admin': True}
    g = acc.group(gid)
    if not g or g['dev'] != dev:
        raise web.HTTPNotFound()
    if g['owner'] != u['id'] and not acc.is_owner(dev, u):
        raise web.HTTPForbidden(text='Лише автор групи або власник станції')
    body = await request.json()
    if body.get('name'):
        acc.c.execute('UPDATE groups SET name=? WHERE id=?', (str(body['name']).strip()[:40], gid))
    for m in body.get('add') or []:
        if acc.can_access(dev, {'id': m, 'admin': False}):
            acc.c.execute('INSERT OR IGNORE INTO group_members VALUES(?,?)', (gid, m))
    for m in body.get('remove') or []:
        acc.c.execute('DELETE FROM group_members WHERE group_id=? AND user_id=?', (gid, m))
    acc.c.commit()
    return web.json_response({'ok': True, 'group': next(x for x in acc.groups(dev) if x['id'] == gid)})


@routes.delete('/api/{dev}/groups/{gid}')
async def group_delete(request):
    acc, dev, gid = _acc(request), request.match_info['dev'], request.match_info['gid']
    u = request.get('user') or {'id': 'admin', 'admin': True}
    g = acc.group(gid)
    if not g or g['dev'] != dev:
        raise web.HTTPNotFound()
    if g['owner'] != u['id'] and not acc.is_owner(dev, u):
        raise web.HTTPForbidden(text='Лише автор групи або власник станції')
    acc.c.execute('DELETE FROM groups WHERE id=?', (gid,))
    acc.c.execute('DELETE FROM group_members WHERE group_id=?', (gid,))
    acc.c.execute("DELETE FROM shares WHERE target=?", ('group:' + gid,))
    acc.c.commit()
    return web.json_response({'ok': True})


# ── спільний доступ (щоденник тощо) ──
def _kind(request):
    k = request.query.get('kind', 'diary')
    if not KIND_RE.match(k):
        raise web.HTTPBadRequest(text='bad kind')
    return k


@routes.get('/api/{dev}/shares')
async def shares(request):
    """Моє: з ким я поділився (`mine`) і хто поділився зі мною (`with_me`, список user)."""
    acc, dev, u, kind = _acc(request), request.match_info['dev'], _me(request), _kind(request)
    others = visible_owners(acc.c, u['id'], kind, dev) - {u['id']}
    with_me = [x for x in (acc.user(o) for o in sorted(others)) if x]
    return web.json_response({'kind': kind, 'mine': acc.shares(dev, u['id'], kind), 'with_me': with_me})


def _target(acc, dev, t):
    t = str(t or '')
    if t == 'station':
        return t
    if t.startswith('user:') and UID_RE.match(t[5:]) and acc.can_access(dev, {'id': t[5:], 'admin': False}):
        return t
    if t.startswith('group:') and GID_RE.match(t[6:]):
        g = acc.group(t[6:])
        if g and g['dev'] == dev:
            return t
    raise web.HTTPBadRequest(text="target: 'station' | 'user:<id>' (учасник станції) | 'group:<id>'")


@routes.post('/api/{dev}/shares')
async def share_add(request):
    """{kind: 'diary', target: 'station'|'user:<id>'|'group:<id>'}"""
    acc, dev, u = _acc(request), request.match_info['dev'], _me(request)
    body = await request.json()
    kind = str(body.get('kind') or 'diary')
    if not KIND_RE.match(kind):
        raise web.HTTPBadRequest(text='bad kind')
    t = _target(acc, dev, body.get('target'))
    acc.c.execute('INSERT OR IGNORE INTO shares VALUES(?,?,?,?,?)', (u['id'], kind, t, dev, time.time()))
    acc.c.commit()
    return web.json_response({'ok': True, 'mine': acc.shares(dev, u['id'], kind)})


@routes.delete('/api/{dev}/shares')
async def share_del(request):
    """?kind=diary&target=… (без target — перестати ділитися з усіма)"""
    acc, dev, u, kind = _acc(request), request.match_info['dev'], _me(request), _kind(request)
    t = request.query.get('target')
    if t:
        acc.c.execute('DELETE FROM shares WHERE owner_id=? AND kind=? AND dev=? AND target=?', (u['id'], kind, dev, t))
    else:
        acc.c.execute('DELETE FROM shares WHERE owner_id=? AND kind=? AND dev=?', (u['id'], kind, dev))
    acc.c.commit()
    return web.json_response({'ok': True, 'mine': acc.shares(dev, u['id'], kind)})


@routes.post('/api/users/{uid}/password')
async def admin_reset_pw(request):
    """Адміністратор сервера задає людині тимчасовий пароль (поки немає пошти для скидання)."""
    acc = _acc(request)
    u = request.get('user')
    if not (request.get('role') == 'app' and (u is None or u.get('admin'))):
        raise web.HTTPForbidden(text='Лише адміністратор сервера')
    uid = request.match_info['uid']
    if not acc.user(uid):
        raise web.HTTPNotFound()
    pw = secrets.token_urlsafe(6)
    acc.set_password(uid, pw)
    if acc.kick:
        acc.kick(uid, None)
    return web.json_response({'ok': True, 'password': pw})


# ── доступ у middleware ─────────────────────────────────────────────────────
# Маршрути /api/<dev>/… доступні будь-якій людині з акаунтом (членство не потрібне):
OPEN_FOR_USER = re.compile(r'^/api/[^/]+/join$')


def check_access(acc, request, path):
    """Викликається з auth_mw для role 'app'. Кидає 403/404, якщо людина не має доступу."""
    u = request.get('user')
    if u is None or u.get('admin'):
        return                                   # старий спільний пароль або адміністратор
    m = re.match(r'^/api/([^/]+)(/.*)?$', path)
    if not m:
        return
    dev = m.group(1)
    if dev in RESERVED:
        if dev == 'hub' and request.method != 'GET':
            raise web.HTTPForbidden(text='Лише адміністратор сервера')
        if dev == 'users':
            raise web.HTTPForbidden(text='Лише адміністратор сервера')
        return
    if OPEN_FOR_USER.match(path):
        return
    if not acc.can_access(dev, u):
        mem = acc.membership(dev, u['id'])
        raise web.HTTPForbidden(text='Очікує дозволу власника' if mem and mem['status'] == 'pending'
                                else 'Немає доступу до цієї станції')
    if path.endswith('/provision') and not acc.is_owner(dev, u):
        raise web.HTTPForbidden(text='Лише власник станції')


def filter_devices(acc, request, devices):
    u = request.get('user')
    if u is None or u.get('admin'):
        return devices
    allowed = acc.stations_of(u)
    return [d for d in devices if d['id'] in allowed]


def dumps(x):
    return json.dumps(x, ensure_ascii=False)
