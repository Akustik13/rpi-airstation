"""Звіти «повітря навколо мене»: скільки часу людина провела в яких умовах (день, тиждень, місяць, рік) і
ранковий звіт (ніч, дані браслета, порада дня, помічений зв'язок).

Де людина — з «Де я» (whereabouts.decide), доба ділиться на відрізки по 10 хв:
  • біля станції чи мітки кімнати — удома, повітря станції або цієї мітки;
  • чути лише брелок — температура, вологість і газ брелока; дім чи ні — за координатами, а без них — не вдома;
  • не чути ні станції, ні домашніх міток — не вдома; є координати — пил, пилок і погода з інтернету для того
    місця, немає — лише час;
  • телефон нічого не повідомляв (вимкнений, без Bluetooth і місця) — «невідомо», нічого не домислюємо.
Магнітна буря (Kp) однакова всюди.

Підсумок кожної доби зберігається в air_day, бо трек живе лише 180 днів, а річному звіту треба більше.
Координат у підсумку немає: тільки назви кімнат і «Не вдома». Дані особисті, читає їх лише сама людина.
"""
import calendar
import re
import json
import time

import diary as dm
import diary_advice
import whereabouts as wh

VER = 1
SLOT = 600                 # с: відрізок доби
NEAR = 1800                # с: запис телефона «діє» стільки навколо себе
GAP_DAY = 3 * 3600         # однакове місце до й після розриву — людина звідти не виходила
GAP_NIGHT = 9 * 3600       # уночі Android приспляє перевірки надовго
KEEP_RAW = wh.KEEP_DAYS - 5
MIN_KNOWN = 60             # хв: менше — звіту за день немає про що казати
STATION = 'Біля станції'
HOME = 'Вдома'
AWAY = 'Не вдома'

# показник → межі good | warn | bad (ті самі, що кольорові зони в додатку)
LIMITS = {'co2': (800, 1200), 'voc': (150, 250), 'iaq': (100, 150), 'pm25': (12, 35), 'pm10': (45, 75)}
AIR = tuple(LIMITS)
# ключ показника → ключ станції / мітки в samples
SRC_KEYS = {'t': 'temperature', 'h': 'humidity', 'co2': 'co2', 'voc': 'voc_index', 'iaq': 'iaq', 'pm25': 'pm2_5',
            'pm10': 'pm10'}
LV = ('good', 'warn', 'bad')
POLLEN = ('tree', 'grass', 'weed')
POLLEN_UK = {'tree': 'дерева', 'grass': 'трави', 'weed': 'бур\'яни'}


# ── межі й час ──────────────────────────────────────────────────────────────
def level(key, v):
    lo, hi = LIMITS[key]
    return 0 if v <= lo else 1 if v <= hi else 2


def t_level(t, sleep=False):
    """(рівень 0..2, 'cold'|'hot'|''): у спальні вночі прохолода 16–19 °C — норма."""
    if t < 16:
        return 2, 'cold'
    if t < 19 and not sleep:
        return 1, 'cold'
    return (0, '') if t <= 25 else (1, 'hot') if t <= 28 else (2, 'hot')


def h_level(h):
    if h < 30:
        return (2 if h < 20 else 1), 'dry'
    return (0, '') if h <= 60 else (1, 'damp') if h <= 70 else (2, 'damp')


def day_of(ts, tz):
    return time.strftime('%Y-%m-%d', time.gmtime(ts + tz * 60))


def day_start(day, tz):
    return calendar.timegm(time.strptime(day, '%Y-%m-%d')) - tz * 60


def add_days(day, n):
    return time.strftime('%Y-%m-%d', time.gmtime(calendar.timegm(time.strptime(day, '%Y-%m-%d')) + n * 86400))


def period_days(period, day):
    """Календарний період, у який потрапляє день: (перший, останній)."""
    y, m, d = (int(x) for x in day.split('-'))
    if period == 'week':
        a = add_days(day, -calendar.weekday(y, m, d))
        return a, add_days(a, 6)
    if period == 'month':
        return f'{y}-{m:02d}-01', f'{y}-{m:02d}-{calendar.monthrange(y, m)[1]:02d}'
    if period == 'year':
        return f'{y}-01-01', f'{y}-12-31'
    return day, day


def days_between(a, b):
    out = []
    while a <= b:
        out.append(a)
        a = add_days(a, 1)
    return out


def dur(minutes):
    """«2 год 10 хв», «40 хв»; від 10 год — лише години."""
    m = int(round(minutes))
    h, r = divmod(m, 60)
    if h >= 10:
        return f'{int(round(m / 60))} год'
    return (f'{h} год' + (f' {r} хв' if r else '')) if h else f'{r} хв'


# ── де була людина ──────────────────────────────────────────────────────────
def place(row, cfg, home):
    """Запис телефона → {at: home|away, name, src, mac, extra, loc} або None (невідомо)."""
    d = wh.decide(row, cfg, home)
    heard = row.get('heard') or {}
    loc = (row['lat'], row['lon']) if row.get('lat') is not None else None
    far = bool(loc and home) and wh.dist_m(home, loc) > (cfg.get('home_r') or wh.HOME_R)
    # координати впевнено кажуть «не вдома», лише коли похибка менша за відстань до дому
    sure = far and wh.dist_m(home, loc) - (row.get('acc') or 0) > (cfg.get('home_r') or wh.HOME_R)
    out = {'src': d['src'], 'mac': d['mac'], 'extra': d.get('extra'), 'loc': loc, 'ts': row['ts'], 'sure': sure}
    src = d['src']
    if src in ('bed', 'station', 'room'):
        name = d.get('room') or d.get('name') or (STATION if src == 'station' else 'Кімната')
        return {**out, 'at': 'home', 'name': name}
    if src == 'keyfob':
        near = (loc and home and not far) or any(h.get('k') == 'outdoor' for h in heard.values())
        return {**out, 'at': 'home', 'name': HOME} if near else {**out, 'at': 'away', 'name': AWAY}
    if src == 'away':
        return {**out, 'at': 'away', 'name': AWAY}
    if (loc and home) or any(h.get('k') == 'outdoor' for h in heard.values()):
        return {**out, 'at': 'home', 'name': HOME, 'src': 'station'}
    if row.get('bt') == 1:              # Bluetooth працює, а нічого домашнього не чути
        return {**out, 'at': 'away', 'name': AWAY}
    return None


def steady(places):
    """Одна перевірка «нічого домашнього не чути» між двома домашніми — це пропущений пакет мітки, а не вихід."""
    out = list(places)
    for i in range(1, len(places) - 1):
        a, p, b = places[i - 1], places[i], places[i + 1]
        if p and a and b and p['at'] == 'away' and not p['sure'] and a['at'] == b['at'] == 'home' \
                and b['ts'] - a['ts'] <= 3600:
            out[i] = a
    return out


def assign(rows, places, t0, t1, tz):
    """Кожному відрізку доби — індекс запису телефона (або None)."""
    out, j, n = [], 0, len(rows)
    t = t0 + SLOT // 2
    while t < t1:
        while j < n and rows[j]['ts'] <= t:
            j += 1
        prev, nxt = j - 1 if j else None, j if j < n else None
        best = min((i for i in (prev, nxt) if i is not None), key=lambda i: abs(rows[i]['ts'] - t), default=None)
        if best is not None and abs(rows[best]['ts'] - t) > NEAR:
            best = None
        if best is None and prev is not None and nxt is not None and places[prev] and places[nxt]:
            a, b, gap = places[prev], places[nxt], rows[nxt]['ts'] - rows[prev]['ts']
            same = a['at'] == b['at'] == 'home' and a['name'] == b['name']
            night = a['at'] == b['at'] == 'home' and wh.is_night(t, tz)
            if gap <= GAP_DAY and same or gap <= GAP_NIGHT and night:
                best = prev
        out.append(best)
        t += SLOT
    return out


class AirReport:
    def __init__(self, conn, diary, where):
        self.c, self.d, self.w = conn, diary, where
        self.c.execute('CREATE TABLE IF NOT EXISTS air_day(dev TEXT, person TEXT, day TEXT, at INTEGER, n INTEGER, '
                       'miss INTEGER, ver INTEGER, data TEXT, PRIMARY KEY(dev, person, day)) WITHOUT ROWID')
        self.c.commit()

    def forget(self, dev, person):
        self.c.execute('DELETE FROM air_day WHERE dev=? AND person=?', (dev, person or ''))
        self.d.kv_set(f'airguess:{dev}:{person or ""}', {})
        self.c.commit()

    # ── відрізки ────────────────────────────────────────────────────────────
    def _series(self, dev, key, t0, t1):
        """Середнє за кожен відрізок: {номер: значення}."""
        return {int(b): v for b, v in self.c.execute(
            'SELECT (ts-?)/? b, AVG(v) FROM samples WHERE dev=? AND key=? AND ts>=? AND ts<? GROUP BY b',
            (int(t0), SLOT, dev, key, int(t0), int(t1)))}

    def slots(self, dev, person, t0, t1, tz, home, now=None):
        """Відрізки по 10 хв від t0 до t1 (не далі ніж зараз): [{t, p (місце) | None, v {показник: значення}, net}]."""
        now = now or time.time()
        t0, t1 = int(t0), int(min(t1, now))
        if t1 <= t0:
            return []
        rows = self.w.track(dev, person, t0 - GAP_NIGHT, t1 + GAP_NIGHT, limit=50000)
        cfg = self.w.cfg(dev, person)
        places = steady([place(r, cfg, home) for r in rows])
        cache = {}

        def val(prefix, k, i):
            key = prefix + SRC_KEYS[k]
            if key not in cache:
                cache[key] = self._series(dev, key, t0 - 3 * SLOT, t1 + 3 * SLOT)
            s = cache[key]
            for o in (0, -1, 1, -2, 2):          # датчик міг трохи помовчати
                if i + 3 + o in s:
                    return s[i + 3 + o]
            return None

        nets = {}

        def net(loc):
            cell = dm._cell(loc)
            if cell not in nets:
                q = (cell, t0 - 7200, t1 + 7200)
                nets[cell] = (
                    {r[0] // 3600: r[1:] for r in self.c.execute(
                        'SELECT ts, temp, hum, pres FROM wx WHERE cell=? AND ts>=? AND ts<=?', q)},
                    {r[0] // 3600: r[1:] for r in self.c.execute(
                        'SELECT ts, pm25, pm10, tree, grass, weed FROM aq WHERE cell=? AND ts>=? AND ts<=?', q)})
            return nets[cell]

        kp = sorted(self.c.execute('SELECT ts, kp FROM kp WHERE ts>? AND ts<=?', (t0 - 3 * 3600, t1)))
        out = []
        for i, idx in enumerate(assign(rows, places, t0, t1, tz)):
            t = t0 + i * SLOT + SLOT // 2
            p = places[idx] if idx is not None else None
            s = {'t': t, 'p': p, 'v': {}, 'net': False, 'miss': False,
                 'kp': next((k for ts, k in reversed(kp) if ts <= t < ts + 3 * 3600), None)}
            if p:
                v = s['v']
                if p['src'] == 'station':
                    v.update({k: x for k in SRC_KEYS if (x := val('', k, i)) is not None})
                else:
                    heard = rows[idx]['heard'] if abs(rows[idx]['ts'] - t) <= NEAR else {}
                    for mac in (p['mac'], p['extra']):
                        if not mac:
                            continue
                        hv = (heard.get(mac) or {}).get('v') or {}
                        for k, sk in SRC_KEYS.items():
                            if k in v:
                                continue
                            x = val(wh.prefix(mac), k, i)
                            x = hv.get(sk) if x is None else x
                            if x is not None:
                                v[k] = x
                loc = p['loc'] or (home if p['at'] == 'home' else None)
                if loc:
                    w, a = net(loc)
                    w, a = w.get(t // 3600), a.get(t // 3600)
                    s['miss'] = w is None or a is None
                    if w:
                        s['out'] = {'t': w[0], 'h': w[1], 'p': w[2]}
                    if a:
                        s['pollen'] = {k: x for k, x in zip(POLLEN, a[2:]) if x is not None}
                        if p['at'] == 'away':
                            for k, x in (('pm25', a[0]), ('pm10', a[1])):
                                if x is not None and k not in v:
                                    v[k], s['net'] = x, True
            out.append(s)
        return out

    # ── доба ────────────────────────────────────────────────────────────────
    def compute(self, dev, person, day, tz, home, now=None):
        now = now or time.time()
        t0 = day_start(day, tz)
        sl = self.slots(dev, person, t0, t0 + 86400, tz, home, now)
        return digest(sl, tz), sum(1 for s in sl if s['miss'] or s['kp'] is None)

    def _count(self, dev, person, t0, t1):
        return self.c.execute('SELECT COUNT(*) FROM where_log WHERE dev=? AND person=? AND ts>=? AND ts<?',
                              (dev, person or '', int(t0), int(t1))).fetchone()[0]

    def tz_of(self, dev, person, default=0):
        """Часовий пояс людини — з останнього запису телефона."""
        r = self.c.execute('SELECT tz FROM where_log WHERE dev=? AND person=? ORDER BY ts DESC LIMIT 1',
                           (dev, person or '')).fetchone()
        return r[0] if r else default

    def day(self, dev, person, day, tz, home, now=None, force=False):
        """Підсумок доби: збережений або порахований заново, якщо дані могли змінитися. None — людини не було видно."""
        now = now or time.time()
        t0 = day_start(day, tz)
        if t0 > now:
            return None
        r = self.c.execute('SELECT at, n, miss, ver, data FROM air_day WHERE dev=? AND person=? AND day=?',
                           (dev, person or '', day)).fetchone()
        age = now - (t0 + 86400)
        if age > KEEP_RAW * 86400:                # треку вже немає — лише збережене
            return json.loads(r[4]) if r else None
        n = self._count(dev, person, t0, t0 + 86400)
        if n == 0:
            return json.loads(r[4]) if r else None
        if r and not force and r[1] == n and r[3] == VER and age > 0:
            settled = r[0] >= t0 + 86400 + 6 * 3600
            # журнали міток доходять із запізненням; без інтернету дані місця дотягнемо пізніше
            retry = now - r[0] > 6 * 3600 and (age < 3 * 86400 or (r[2] and age < 14 * 86400))
            if settled and not retry:
                return json.loads(r[4])
        data, miss = self.compute(dev, person, day, tz, home, now)
        if home is None:                          # не знаємо, де дім, — порахуємо ще раз, коли дізнаємось
            return data
        self.c.execute('INSERT OR REPLACE INTO air_day VALUES(?,?,?,?,?,?,?,?)',
                       (dev, person or '', day, int(now), n, miss, VER, json.dumps(data, ensure_ascii=False)))
        self.c.commit()
        return data

    async def fetch(self, http, dev, person, t0, t1, home):
        """Погода, пил, пилок і Kp з інтернету для місць, де була людина."""
        if http is None:
            return
        now = time.time()
        t0, t1 = max(t0, now - 90 * 86400), min(t1, now)
        if t0 >= t1:
            return
        await self.d.ensure_kp(http, t0, t1)
        cells = {dm._cell(home): [home, 10 ** 9, t0, t1]} if home else {}
        for lat, lon, ts in self.c.execute('SELECT lat, lon, ts FROM where_log WHERE dev=? AND person=? AND ts>=? AND '
                                           'ts<=? AND lat IS NOT NULL ORDER BY ts', (dev, person or '', int(t0), int(t1))):
            c = cells.setdefault(dm._cell((lat, lon)), [(lat, lon), 0, ts, ts])
            c[1] += 1
            c[2], c[3] = min(c[2], ts), max(c[3], ts)
        for loc, _, a, b in sorted(cells.values(), key=lambda x: -x[1])[:12]:
            await self.d.ensure_wx(http, loc, a, b)
            await self.d.ensure_aq(http, loc, a, b)

    def people(self, since):
        return list(self.c.execute('SELECT DISTINCT dev, person FROM where_log WHERE ts>?', (int(since),)))

    def prev_days(self, dev, person, health, tz, home):
        """Для пошуку зв'язків зі сном: {день: години в задусі й не вдома напередодні}."""
        out = {}
        for k in sorted(health)[-90:]:
            r = self.day(dev, person, add_days(k, -1), tz, home)
            if r and r['home'] + r['away'] >= 12 * 60:
                m = r['m'].get('co2')
                out[k] = {'away_prev': r['away'] / 60, **({'stuffy_prev': (m['warn'] + m['bad']) / 60} if m else {})}
        return out

    def first_day(self, dev, person, tz):
        a = self.c.execute('SELECT MIN(day) FROM air_day WHERE dev=? AND person=?', (dev, person or '')).fetchone()[0]
        b = self.c.execute('SELECT MIN(ts) FROM where_log WHERE dev=? AND person=?', (dev, person or '')).fetchone()[0]
        days = [x for x in (a, day_of(b, tz) if b else None) if x]
        return min(days) if days else None

    # ── період ──────────────────────────────────────────────────────────────
    def period(self, dev, person, period, day, tz, home, now=None):
        now = now or time.time()
        a, b = period_days(period, day)
        first, today = self.first_day(dev, person, tz), day_of(now, tz)

        def load(x, y):
            lo = max(x, first) if first else y
            return [(k, r) for k in (days_between(lo, min(y, today)) if first else [])
                    if (r := self.day(dev, person, k, tz, home, now))]

        got = load(a, b)
        tot = merge([r for _, r in got])
        out = {'period': period, 'from': a, 'to': b, 'today': today, 'first': first, 'tz': tz,
               'days': len(got), 'open': b >= today, 'total': tot}
        if period == 'day':
            out['line'] = got[0][1]['line'] if got else None
        elif period == 'year':
            y = a[:4]
            by = {}
            for k, r in got:
                by.setdefault(k[:7], []).append(r)
            out['bars'] = [_bar(f'{y}-{m:02d}', merge(by.get(f'{y}-{m:02d}') or [])) for m in range(1, 13)]
        else:
            by = dict(got)
            out['bars'] = [_bar(k, by.get(k)) for k in days_between(a, b)]
        pa, pb = period_days(period, add_days(a, -1))
        out['prev'] = _compare(tot, merge([r for _, r in load(pa, pb)])) if first and pb >= first else None
        out.update(texts(out))
        return out


# ── підсумки ────────────────────────────────────────────────────────────────
def _z():
    return {k: 0 for k in LV}


def digest(slots, tz):
    """Відрізки → хвилини за умовами (вигляд — docs/PROTOCOL.md, «Хаб: звіти»)."""
    step = SLOT // 60
    o = {'min': len(slots) * step, 'home': 0, 'away': 0, 'places': {}, 'air': _z(), 'net': 0, 'climate': _z(), 'm': {},
         'dir': {}, 'in': {}, 'storm': _z(), 'kp': None, 'pollen': _z(), 'pollen_max': {}, 'out': None, 'press': None,
         'line': {'air': '', 'at': '', 'names': []}}
    outs, press = [], []
    for s in slots:
        p, v = s['p'], s['v']
        if s['kp'] is not None:                       # буря однакова всюди — рахуємо всю добу
            o['storm'][LV[2 if s['kp'] >= 5 else 1 if s['kp'] >= 4 else 0]] += step
            o['kp'] = max(o['kp'] or 0, s['kp'])
        if not p:
            o['line']['air'] += '-'
            o['line']['at'] += '-'
            continue
        o[p['at']] += step
        pl = o['places'].setdefault(p['name'], {'at': p['at'], 'min': 0, **_z()})
        pl['min'] += step
        names = o['line']['names']
        if p['name'] not in names:
            names.append(p['name'])
        o['line']['at'] += chr(97 + min(names.index(p['name']), 25))
        lv = None
        for k in AIR:
            if k in v:
                _add(o, k, v[k], level(k, v[k]), step, s['t'], p['name'])
                lv = max(lv or 0, level(k, v[k]))
        if lv is None:
            o['line']['air'] += '.'
        else:
            o['line']['air'] += str(lv)
            o['air'][LV[lv]] += step
            pl[LV[lv]] += step
            if s['net']:
                o['net'] += step
        cl = None
        sleep = p['src'] == 'bed' and wh.is_night(s['t'], tz)
        for k, (l, side) in ((k, fn(v[k])) for k, fn in (('t', lambda x: t_level(x, sleep)), ('h', h_level)) if k in v):
            _add(o, k, v[k], l, step, s['t'], p['name'])
            cl = max(cl or 0, l)
            if side:
                o['dir'][side] = o['dir'].get(side, 0) + step
        if cl is not None:
            o['climate'][LV[cl]] += step
        po = s.get('pollen') or {}
        if po:
            m = max(po.values())
            o['pollen'][LV[0 if m < 30 else 1 if m < 100 else 2]] += step
            for k, x in po.items():
                o['pollen_max'][k] = round(max(x, o['pollen_max'].get(k, 0)), 1)
        w = s.get('out') or {}
        if w.get('t') is not None:
            outs.append(w['t'])
        if w.get('p') is not None:
            press.append(w['p'])
    if outs:
        o['out'] = {'min': round(min(outs), 1), 'max': round(max(outs), 1)}
    if press:
        o['press'] = {'min': round(min(press), 1), 'max': round(max(press), 1), 'swing': round(max(press) - min(press), 1)}
    return o


def _add(o, k, v, lv, step, ts, name):
    m = o['m'].setdefault(k, {**_z(), 'sum': 0.0, 'n': 0, 'min': None, 'max': None, 'max_ts': None})
    m[LV[lv]] += step
    m['sum'] = round(m['sum'] + v, 3)
    m['n'] += 1
    m['min'] = round(v, 1) if m['min'] is None else min(m['min'], round(v, 1))
    if m['max'] is None or v > m['max']:
        m['max'], m['max_ts'] = round(v, 1), ts
    if lv:                                             # де саме було погано
        w = o['in'].setdefault(k, {})
        w[name] = w.get(name, 0) + step


def merge(rows):
    """Підсумки діб → підсумок періоду (той самий вигляд, без смуги дня). None — немає жодної."""
    if not rows:
        return None
    o = {'min': 0, 'home': 0, 'away': 0, 'places': {}, 'air': _z(), 'net': 0, 'climate': _z(), 'm': {}, 'dir': {},
         'in': {}, 'storm': _z(), 'storm_days': 0, 'kp': None, 'pollen': _z(), 'pollen_max': {}, 'out': None, 'press': None}
    for r in rows:
        for k in ('min', 'home', 'away', 'net'):
            o[k] += r[k]
        for k in ('air', 'climate', 'storm', 'pollen'):
            for l in LV:
                o[k][l] += r[k][l]
        o['storm_days'] += r.get('storm_days', int(r['storm']['bad'] > 0))
        for n, p in r['places'].items():
            q = o['places'].setdefault(n, {'at': p['at'], 'min': 0, **_z()})
            for k in ('min',) + LV:
                q[k] += p[k]
        for k, m in r['m'].items():
            q = o['m'].setdefault(k, {**_z(), 'sum': 0.0, 'n': 0, 'min': m['min'], 'max': m['max'], 'max_ts': m['max_ts']})
            for x in LV + ('sum', 'n'):
                q[x] += m[x]
            q['min'] = min(q['min'], m['min'])
            if m['max'] > q['max']:
                q['max'], q['max_ts'] = m['max'], m['max_ts']
        for k, x in r['dir'].items():
            o['dir'][k] = o['dir'].get(k, 0) + x
        for k, ps in r['in'].items():
            q = o['in'].setdefault(k, {})
            for n, x in ps.items():
                q[n] = q.get(n, 0) + x
        if r['kp'] is not None:
            o['kp'] = max(o['kp'] or 0, r['kp'])
        for k, x in r['pollen_max'].items():
            o['pollen_max'][k] = max(x, o['pollen_max'].get(k, 0))
        if r['out']:
            o['out'] = {'min': min(r['out']['min'], (o['out'] or r['out'])['min']),
                        'max': max(r['out']['max'], (o['out'] or r['out'])['max'])}
        if r['press']:       # найбільший перепад за одну добу
            q = o['press'] or r['press']
            o['press'] = {'min': min(r['press']['min'], q['min']), 'max': max(r['press']['max'], q['max']),
                          'swing': max(r['press']['swing'], q['swing'])}
    for m in o['m'].values():
        m['avg'] = round(m['sum'] / m['n'], 1) if m['n'] else None
    return o


def _bar(key, r):
    if not r:
        return {'k': key, 'home': 0, 'away': 0, **_z()}
    return {'k': key, 'home': r['home'], 'away': r['away'], **r['air']}


def good_share(r):
    """Частка часу з добрим повітрям, % (з часу, коли повітря відоме); None — замало даних."""
    n = sum(r['air'].values()) if r else 0
    return round(100 * r['air']['good'] / n) if n >= MIN_KNOWN else None


def _compare(cur, prev):
    a, b = good_share(cur), good_share(prev)
    return {'good': b, 'diff': a - b if a is not None else None} if b is not None else None


# ── слова ───────────────────────────────────────────────────────────────────
BAD_UK = {'co2': ('🪟', 'Задуха (CO₂)', 'провітрюйте по 10 хвилин, коли CO₂ підходить до 1000 ppm'),
          'voc': ('🧪', 'Леткі речовини (VOC)', 'провітрюйте після готування й прибирання'),
          'iaq': ('🧪', 'Гази в повітрі (оцінка)', 'провітріть і приберіть джерело запаху'),
          'pm25': ('🌫️', 'Дрібний пил PM2.5', 'витяжка під час готування, вологе прибирання, очищувач'),
          'pm10': ('🌫️', 'Крупний пил PM10', 'вологе прибирання, після вулиці провітрити згодом'),
          'dry': ('🏜️', 'Сухе повітря', 'зволожувач або мокрий рушник на батарею, ціль 40–55 %'),
          'damp': ('💧', 'Волого', 'провітрюйте й не сушіть білизну в кімнаті'),
          'cold': ('🥶', 'Прохолодно', 'підігрійте до 20–22 °C'),
          'hot': ('🥵', 'Жарко', 'менше гріти, провітрити; для сну 18–20 °C')}


# те саме, коли лише трохи вище норми — без страшних слів
MILD_UK = {'co2': 'CO₂ вище норми', 'voc': 'Летких речовин більше норми', 'iaq': 'Гази трохи вище норми (оцінка)',
           'pm25': 'Дрібного пилу PM2.5 більше норми', 'pm10': 'Крупного пилу PM10 більше норми'}


def _where(ps):
    """Де здебільшого: « · Вітальня» (коли там понад половину цього часу)."""
    if not ps:
        return ''
    n, x = max(ps.items(), key=lambda e: e[1])
    return n if x * 2 > sum(ps.values()) else ''


def texts(rep):
    """Заголовок, короткий текст для сповіщення, що було не так і порада."""
    r, period = rep['total'], rep['period']
    known = (r['home'] + r['away']) if r else 0
    if known < MIN_KNOWN:
        return {'ok': False, 'head': '', 'short': '', 'facts': [], 'tip': None}
    per = '' if period == 'day' else ' у середньому за день'
    days = max(1, rep['days'])
    span = (lambda m: dur(m / days)) if period != 'day' else dur
    where = f'{span(r["home"])} удома, {span(r["away"])} не вдома{per}' if r['away'] and r['home'] else \
        f'{span(known)} {"удома" if r["home"] else "не вдома"}{per}'
    facts = []

    def fact(key, emoji, lvl, minutes, text, place=''):
        facts.append({'key': key, 'emoji': emoji, 'level': lvl, 'min': minutes, 'text': text, 'place': place})

    for k in AIR:
        m = r['m'].get(k)
        if m and m['warn'] + m['bad'] >= 20:
            emo, name, _ = BAD_UK[k]
            if m['bad'] < 20:
                name = MILD_UK[k]
            unit = {'co2': ' ppm', 'pm25': ' мкг/м³', 'pm10': ' мкг/м³'}.get(k, '')
            fact(k, emo, 2 if m['bad'] >= 20 else 1, m['warn'] + m['bad'],
                 f'{name}: {dur(m["warn"] + m["bad"])}, до {dm._fmt(m["max"], 0)}{unit}', _where(r['in'].get(k)))
    for k in ('dry', 'damp', 'cold', 'hot'):
        x = r['dir'].get(k, 0)
        if x >= 60:
            m = r['m']['h' if k in ('dry', 'damp') else 't']
            v = m['min'] if k in ('dry', 'cold') else m['max']
            fact(k, BAD_UK[k][0], 2 if m['bad'] >= 60 else 1, x,
                 f'{BAD_UK[k][1]}: {dur(x)}, {"найвище" if k in ("hot", "damp") else "найнижче"} '
                 f'{dm._fmt(v, 0)} {"%" if k in ("dry", "damp") else "°C"}',
                 _where(r['in'].get('h' if k in ('dry', 'damp') else 't')))
    facts.sort(key=lambda f: (-f['level'], -f['min']))
    main = facts[0] if facts else None
    if r['storm']['bad']:
        fact('storm', '🧲', 2 if r['kp'] >= 7 else 1, r['storm']['bad'],
             f'Магнітна буря: {dur(r["storm"]["bad"])}, Kp до {dm._fmt(r["kp"], 1)}'
             + (f', днів: {r["storm_days"]}' if period != 'day' else ''))
    if r['pollen']['warn'] + r['pollen']['bad'] >= 60:
        kinds = ', '.join(POLLEN_UK[k] for k in POLLEN if r['pollen_max'].get(k, 0) >= 30)
        fact('pollen', '🌼', 2 if r['pollen']['bad'] >= 60 else 1, r['pollen']['warn'] + r['pollen']['bad'],
             f'Пилок у вашому місці: {dur(r["pollen"]["warn"] + r["pollen"]["bad"])} ({kinds})')
    if r['press'] and r['press']['swing'] >= 8:
        fact('press', '🌡️', 1, 0, f'Перепад тиску за добу: {dm._fmt(r["press"]["swing"], 0)} гПа')
    g = good_share(r)
    if g is not None:
        head = f'Повітря добре {g} % часу'
    elif sum(r['climate'].values()) >= MIN_KNOWN:
        head = f'Тепло й вологість у нормі {round(100 * r["climate"]["good"] / sum(r["climate"].values()))} % часу'
    else:
        head = 'Ваш час за місцями'
    diff = (rep.get('prev') or {}).get('diff')
    if diff is not None and abs(diff) >= 5:
        base = {'day': 'ніж учора', 'week': 'ніж попереднього тижня', 'month': 'ніж попереднього місяця',
                'year': 'ніж торік'}[period]
        if period == 'day' and rep['from'] != rep['today']:
            base = 'ніж попереднього дня'
        head += f', на {abs(diff)} % {"більше" if diff > 0 else "менше"}, {base}'
    short = head + '. ' + where[0].upper() + where[1:] + '.'
    for f in facts[:2]:
        short += f' {f["text"]}' + (f' ({f["place"]})' if f['place'] else '') + '.'
    tip = None
    if main:
        t = BAD_UK[main['key']][2]
        tip = {'emoji': '💡', 'text': (f'{main["place"]}: ' if main['place'] and main['place'] != AWAY else '')
               + (t if main['place'] and main['place'] != AWAY else t[0].upper() + t[1:]) + '.'}
        if main['place'] == AWAY:       # надворі чи в гостях витяжка й зволожувач не порада
            tip = {'emoji': '💡', 'text': 'Повітря було гіршим не вдома: у такі дні менше часу біля доріг.'} \
                if main['key'].startswith('pm') else None
    return {'ok': True, 'head': head, 'where': where, 'short': short, 'facts': facts, 'tip': tip,
            'push': _air_push(period, g, diff, facts, tip)}


# Сповіщення — жива коротка думка зі значками, а всі числа — на сторінці звіту.
SPAN_UK = {'day': ('Сьогодні', 'вчора'), 'week': ('Цього тижня', 'минулого тижня'),
           'month': ('Цього місяця', 'минулого місяця'), 'year': ('Цього року', 'торік')}
FELT = {'co2': ('бувало душнувато', 'було душно'), 'voc': ('бувало забагато летких речовин', 'було багато летких речовин'),
        'iaq': ('повітря бувало несвіже', 'повітря було несвіже'), 'pm25': ('бувало запилено', 'було дуже запилено'),
        'pm10': ('бувало запилено', 'було дуже запилено'), 'dry': ('бувало сухо', 'було дуже сухо'),
        'damp': ('бувало волого', 'було дуже волого'), 'cold': ('бувало прохолодно', 'було холодно'),
        'hot': ('бувало спекотно', 'було жарко')}


def _air_push(period, g, diff, facts, tip):
    """{title, lines:[{k, text}]} — вечірнє сповіщення."""
    now, before = SPAN_UK[period]
    if g is None:
        title = f'🏠 {now}: де ви були і як там було'
    elif g >= 85:
        title = f'🌿 {now} повітря навколо вас було добрим'
    elif g >= 60:
        title = f'🙂 {now} повітря було здебільшого добрим'
    else:
        title = f'🪟 {now} вам бракувало свіжого повітря'
    lines = []
    if diff is not None and abs(diff) >= 5:
        lines.append({'k': 'diff', 'text': f'📈 Краще, ніж {before}.' if diff > 0 else f'📉 Гірше, ніж {before}.'})
    air = next((f for f in facts if f['key'] in FELT), None)
    if air:
        t = FELT[air['key']][air['level'] > 1] + f', разом {dur(air["min"])}.'
        lines.append({'k': 'air', 'text': f'{air["emoji"]} ' + (f'{air["place"]}: {t}' if air['place'] else t[0].upper() + t[1:])})
    if any(f['key'] == 'storm' for f in facts):
        lines.append({'k': 'storm', 'text': '🧲 Була магнітна буря.'})
    if tip and period == 'day':
        lines.append({'k': 'tip', 'text': f'💡 {tip["text"]}'})
    if not lines:
        lines.append({'k': 'ok', 'text': '✨ Нічого поганого не помічено. Так тримати!'})
    return {'title': title, 'lines': lines}


# ── ранок ───────────────────────────────────────────────────────────────────
def night_of(slots, tz):
    """Ніч людини з відрізків: середні й найгірше за час удома. None — телефон не бачив, де вона."""
    at = [s for s in slots if s['p'] and s['p']['at'] == 'home']
    if len(at) * SLOT < 3 * 3600:
        return None
    d = digest(at, tz)
    name = max(d['places'], key=lambda n: d['places'][n]['min'])
    items = []
    for k, label, unit, nd in (('co2', 'CO₂', 'ppm', 0), ('voc', 'VOC', '', 0), ('iaq', 'Гази (оцінка)', '', 0),
                               ('pm25', 'Пил PM2.5', 'мкг/м³', 0), ('t', 'Температура', '°C', 1), ('h', 'Вологість', '%', 0)):
        m = d['m'].get(k)
        if not m or m['n'] * SLOT < 3600:
            continue
        avg = m['sum'] / m['n']
        lv = level(k, avg) if k in LIMITS else t_level(avg, True)[0] if k == 't' else h_level(avg)[0]
        items.append({'key': k, 'label': label, 'text': dm._fmt(avg, nd, unit), 'zone': LV[lv], 'v': round(avg, 1),
                      'side': (t_level(avg, True)[1] if k == 't' else h_level(avg)[1] if k == 'h' else ''),
                      'max': dm._fmt(m['max'], nd, unit)})
    if not items:
        return None
    bad = [i for i in items if i['zone'] != 'good']
    words = {'co2': ('трохи душно', 'задушливо'), 'voc': ('летких речовин більше норми', 'багато летких речовин'),
             'iaq': ('повітря не зовсім свіже', 'повітря несвіже'), 'pm25': ('трохи запилено', 'запилено')}
    side = {'dry': 'сухо', 'damp': 'волого', 'cold': 'холодно', 'hot': 'жарко'}
    text = f'Вночі ({name}): ' + (', '.join(f'{words[i["key"]][i["zone"] == "bad"] if i["key"] in words else side[i["side"]]} ({i["text"]})'
                                            for i in bad)
                                  if bad else 'усе в нормі') + '.'
    return {'place': name, 'min': d['home'], 'items': items, 'text': text, 'bad': [i['side'] or i['key'] for i in bad if i['zone'] == 'bad'],
            'warn': [i['side'] or i['key'] for i in bad if i['zone'] == 'warn']}


# Звичне для цього дому: медіана ночей за ~2 тижні. «Гірше, ніж зазвичай» — помітно далі від неї
# в поганий бік (а не просто поза загальною нормою).
NIGHT_LKEY = {'co2': 'co2', 'voc': 'voc', 'iaq': 'iaq', 'pm25': 'pm25', 'dry': 'h', 'damp': 'h', 'cold': 't', 'hot': 't'}
DRIFT = {'co2': lambda v, u: v - u >= max(150, 0.2 * u), 'voc': lambda v, u: v - u >= max(40, 0.25 * u),
         'iaq': lambda v, u: v - u >= max(25, 0.25 * u), 'pm25': lambda v, u: v - u >= max(6, 0.4 * u),
         'dry': lambda v, u: u - v >= 6, 'damp': lambda v, u: v - u >= 8,
         'cold': lambda v, u: u - v >= 2, 'hot': lambda v, u: v - u >= 2}
UNIT = {'co2': ' ppm', 'voc': '', 'iaq': '', 'pm25': ' мкг/м³', 'h': ' %', 't': ' °C'}


def night_usual(hist, day, n=14, need=5):
    """hist: {день: {ключ: значення}} → медіана кожного ключа за n попередніх ночей (якщо їх ≥ need)."""
    days = sorted(d for d in hist if d < day)[-n:]
    out = {}
    for k in {k for d in days for k in hist[d]}:
        v = sorted(hist[d][k] for d in days if hist[d].get(k) is not None)
        if len(v) >= need:
            out[k] = v[len(v) // 2] if len(v) % 2 else (v[len(v) // 2 - 1] + v[len(v) // 2]) / 2
    return out


def night_drift(night, usual):
    """{ключ ночі (dry, co2…): звичне значення текстом} — що цієї ночі помітно гірше, ніж зазвичай."""
    vals = {i['key']: i.get('v') for i in (night or {}).get('items') or ()}
    out = {}
    for k in (night or {}).get('bad', []) + (night or {}).get('warn', []):
        ik = NIGHT_LKEY.get(k)
        v, u = vals.get(ik), usual.get(ik)
        if v is not None and u is not None and DRIFT[k](v, u):
            out[k] = f'{u:.0f}{UNIT[ik]}'
    return out


# ── тема ранку: щодня інша, без негативу ───────────────────────────────────
# Спершу те, що справді важливо сьогодні (дощ, мороз, вітер, буря попереду), у тихі дні — легкі теми
# по черзі (спокійне магнітне поле, Місяць, астрологія з усмішкою), не ті, що були останні дні.
MOON_SIGN_TIP = ['почати щось нове', 'неспішних справ і смачної їжі', 'розмов і листування', 'дому й близьких',
                 'творчості й гарного настрою', 'порядку й дрібних справ', 'домовленостей і гостей',
                 'глибоких думок і завершення справ', 'прогулянок і планів на майбутнє', 'роботи й рішень',
                 'друзів і несподіваних ідей', 'відпочинку й мрій']
PLANET_UK = {'mercury': 'Меркурій', 'venus': 'Венера', 'mars': 'Марс', 'jupiter': 'Юпітер', 'saturn': 'Сатурн',
             'uranus': 'Уран', 'neptune': 'Нептун', 'pluto': 'Плутон'}
RETRO_JOKE = {'mercury': 'ретроградний Меркурій: якщо лист не дійшов, тепер є кого звинуватити 😉',
              'venus': 'ретроградна Венера: астрологи радять не міняти зачіску. Ну а ми просто радимо гарно виглядати 😉',
              'mars': 'ретроградний Марс: гарний привід не сперечатися зранку 😉'}


def topic_candidates(fc, kp_ahead, f_now):
    """[(вид, термінове, текст)] з реальних даних: fc — прогноз на сьогодні {t_min, t_max, precip, wind},
    kp_ahead — (найбільший Kp до кінця доби, година) або None, f_now — фактори (Місяць, ретроградні)."""
    out = []
    fc = fc or {}
    p, tmin, tmax, wind = fc.get('precip'), fc.get('t_min'), fc.get('t_max'), fc.get('wind')
    if p is not None and p >= 1:
        snow = tmax is not None and tmax <= 1
        out.append(('rain', True, '🌨️ Сьогодні обіцяють сніг: взуйтеся зручно й тепло.' if snow
                    else '☂️ Сьогодні обіцяють дощ: не забудьте парасольку.'))
    if tmin is not None and tmin <= -5:
        out.append(('frost', True, f'🧣 Сьогодні морозно, до {dm._fmt(tmin, 0, "°C")}. Вдягніться тепліше, '
                                  f'а ввечері заваріть гарячого чаю.'))
    if wind is not None and wind >= 50:
        out.append(('wind', True, '🌬️ Сьогодні сильний вітер: капюшон надійніший за парасольку.'))
    if kp_ahead and kp_ahead[0] >= 5:
        out.append(('storm', True, f'🧲 Близько {kp_ahead[1]}:00 очікують магнітну бурю (Kp {kp_ahead[0]:.0f}). '
                                   f'Добрий привід для спокійного вечора й раннього сну.'))
    elif kp_ahead and kp_ahead[0] >= 4:
        out.append(('storm', False, f'🧲 Близько {kp_ahead[1]}:00 магнітне поле трохи збуриться, нічого серйозного.'))
    elif kp_ahead:
        out.append(('kp_calm', False, '🧲 Магнітне поле сьогодні спокійне весь день.'))
    if p is not None and p < 0.2 and tmax is not None and tmax >= 3 and (wind or 0) < 30:
        out.append(('walk', False, f'🚶 Сьогодні без опадів, до {dm._fmt(tmax, 0, "°C")}: гарний день для прогулянки.'))
    ph = f_now.get('moon_phase')
    if ph in ('full', 'new'):
        out.append(('moon', False, '🌕 Сьогодні повня: гарна ніч, щоб глянути на небо.' if ph == 'full'
                    else '🌑 Сьогодні молодий Місяць: кажуть, добрий час почати щось нове 😉'))
    elif ph:
        out.append(('moon', False, '🌒 Місяць росте: кажуть, усе нове вдається легше 😉' if ph == 'waxing'
                    else '🌘 Місяць спадає: кажуть, гарний час завершувати справи й прибирати зайве 😉'))
    si = f_now.get('moon_sign_idx')
    if si is not None:
        out.append(('astro', False, f'✨ Місяць у знаку {f_now.get("moon_sign")}: за астрологами, день для '
                                    f'{MOON_SIGN_TIP[si]}. Це для настрою, а не наука 😉'))
    for b in f_now.get('retro') or ():
        if b in RETRO_JOKE:
            out.append(('retro', False, f'🪐 Нині {RETRO_JOKE[b]}'))
            break
    return out


def pick_topic(cands, told, day, rest=3):
    """Одна тема ранку: термінове (дощ, мороз, буря) — завжди першим; інакше легка тема,
    якої не було останні rest днів (найдавніша). told: {вид: день}. → (вид, текст) або None."""
    urgent = [c for c in cands if c[1]]
    if urgent:
        return urgent[0][0], urgent[0][2]
    if told.get('_day') == day and told.get('_kind'):
        same = next((c for c in cands if c[0] == told['_kind']), None)
        if same:
            return same[0], same[2]              # той самий ранок — та сама тема (сторінка й сповіщення)
    free = [c for c in cands if told.get(c[0], '') < add_days(day, -rest)]
    if not free:
        return None
    c = min(free, key=lambda c: told.get(c[0], ''))
    return c[0], c[2]


def guess(ins, links, told, day):
    """Один помічений зв'язок на ранок — припущення, а не висновок. told: {ключ: день, коли казали}.
    Нове раніше за вже сказане; те саме — не частіше ніж раз на два тижні. → (ключ, dict) або None."""
    cand = []
    for l in (links or {}).get('links') or ():
        cand.append((f'body:{l["target"]}:{l["factor"]}', l, l['n']))
    for f in (ins or {}).get('findings') or ():
        if f.get('text'):
            cand.append((f'diary:{f.get("target", "")}:{f.get("factor", "")}:{f.get("value", "")}', f, f.get('n')))
    for k, f, n in cand:                     # уже вибране на сьогодні — те саме і в сповіщенні, і на сторінці
        if told.get(k) == day:
            return k, _guess(f, n)
    rank = {'strong': 0, 'medium': 1, 'weak': 2}
    cand = [c for c in cand if c[0] not in told or told[c[0]] <= add_days(day, -14)]
    if not cand:
        return None
    k, f, n = min(cand, key=lambda c: (c[0] in told, rank.get(c[1].get('strength'), 3), c[1].get('p') or 1))
    return k, _guess(f, n)


def _guess(f, n):
    return {'text': f['text'].rstrip('.') + '.', 'strength': f.get('strength'),
            'sure': dm.STRENGTH_UK.get(f.get('strength'), ''), 'n': n}


def day_tip(outlook, night, advice, day):
    """Порада дня: спершу про сьогоднішню умову, далі — що було погано вночі, особисті поради (щодня інша),
    легкі відхилення ночі, загальні."""
    r = next((x for x in outlook.get('risks') or () if x['level'] >= 2), None)
    if r:
        return {'emoji': r['emoji'], 'title': r['what'][0].upper() + r['what'][1:],
                'text': r['tip'][0].upper() + r['tip'][1:] + '.', 'why': 'today', 'key': r['key']}
    own = [a for a in advice or () if a.get('personal')]
    night = night or {'bad': [], 'warn': []}
    k = next(iter(night['bad'] or (() if own else night['warn'])), None)
    if k:
        return {'emoji': BAD_UK[k][0], 'title': 'На цю ніч', 'text': NIGHT_TIP[k], 'why': 'night', 'key': k}
    if advice:
        own = own or advice
        a = own[calendar.timegm(time.strptime(day, '%Y-%m-%d')) // 86400 % len(own)]
        return {'emoji': a['emoji'], 'title': a['title'], 'text': a['text'], 'why': 'own' if a.get('personal') else 'general'}
    return None


NIGHT_TIP = {'co2': 'Перед сном провітріть 10 хвилин або лишіть кватирку прочиненою.',
             'voc': 'Перед сном провітріть і не лишайте в спальні джерел запаху.',
             'iaq': 'Перед сном провітріть і не лишайте в спальні джерел запаху.',
             'pm25': 'Увечері зробіть вологе прибирання, а якщо є очищувач, увімкніть його на ніч.',
             'dry': 'Поставте на ніч зволожувач або покладіть мокрий рушник на батарею.',
             'damp': 'Провітріть перед сном і не сушіть білизну в спальні.',
             'cold': 'Підігрійте спальню до 18–20 °C або візьміть теплішу ковдру.',
             'hot': 'Провітріть перед сном і прикрутіть батарею: найкраще спиться при 18–20 °C.'}
NIGHT_FELT = {'co2': ('трохи душно', 'душно'), 'voc': ('трохи забагато летких речовин', 'багато летких речовин'),
              'iaq': ('не зовсім свіжо', 'несвіже повітря'), 'pm25': ('трохи запилено', 'запилено'),
              'dry': ('трохи сухо', 'дуже сухо'), 'damp': ('трохи волого', 'дуже волого'),
              'cold': ('прохолодно', 'холодно'), 'hot': ('теплувато', 'жарко')}


def _plain(t):
    """Без чисел у дужках і без «6,1 год проти 7,3 год»: подробиці — на сторінці."""
    t = re.sub(r'\s*\([^)]*\)', '', t)
    t = re.sub(r'коли годин (.+?) напередодні більше', r'коли напередодні більше годин \1', t)
    t = t.replace('коли кроків напередодні вище', 'коли напередодні більше кроків')
    return re.sub(r':[^:]*\d[^:]* проти [^:]*$', '', t).rstrip(' .') + '.'


def morning_push(night, factors, body, tip, g, quiet=(), drift=None, topic=None):
    """Ранкове сповіщення: {title, lines:[{k, text}]} — висновок, а не таблиця. Рядок про сон є лише тоді,
    коли сон прийшов; чому його немає, знає телефон і дописує сам. quiet — тривалі умови (сухо щодня),
    про які цього разу мовчимо: казали недавно й нічого не змінилось (сторінка звіту показує все)."""
    zone = {i['key']: i['zone'] for i in body['items']}
    s, norm = factors.get('sleep_h'), factors.get('sleep_norm')
    night = night or {'place': '', 'bad': [], 'warn': [], 'items': []}
    hushed_keys = [k for k in night['bad'] + night['warn'] if k in (quiet or ())]
    hushed = bool(hushed_keys)
    if quiet:
        night = {**night, 'bad': [k for k in night['bad'] if k not in quiet],
                 'warn': [k for k in night['warn'] if k not in quiet]}
        if tip and tip.get('key') in quiet and (tip['why'] == 'night' or tip['key'] == 'dry'):
            tip = None
    lines = []
    if s is not None:
        t = f'😴 Ви спали {dur(round(s * 6) * 10)}'
        d = s - norm if norm else None
        if d is not None:
            t += ', як зазвичай' if abs(d) < 1 else f', на {dur(round(abs(d) * 6) * 10)} {"довше" if d > 0 else "менше"}, ніж зазвичай'
        lines.append({'k': 'sleep', 'text': t + ('.' if zone['sleep'] == 'good' else '. Не перевантажуйтесь і ляжте сьогодні раніше.')})
    if zone.get('rhr', 'good') != 'good':
        lines.append({'k': 'rhr', 'text': '❤️ Пульс спокою вищий, ніж зазвичай. Можливо, тіло ще відновлюється.'})
    off = [NIGHT_FELT[k][1] for k in night['bad']] + [NIGHT_FELT[k][0] for k in night['warn']]
    if off:
        k = (night['bad'] or night['warn'])[0]
        dr = [x for x in night['bad'] + night['warn'] if x in (drift or {})]
        more = f' Це помітно гірше, ніж зазвичай у вас (≈{drift[dr[0]]}).' if dr else ''
        lines.append({'k': 'night', 'text': f'{BAD_UK[k][0]} {night["place"]}: уночі було {" і ".join(off[:2])}.{more}'})
    elif hushed:
        # типове для цього дому (сухо щодня): кілька м'яких слів без поради — порада раз на тиждень,
        # коли стало помітно гірше, ніж зазвичай, або на критичному рівні
        felt = {'dry': 'сухувато', 'damp': 'вологувато', 'cold': 'прохолодно', 'hot': 'теплувато'}
        ks = hushed_keys[:2]
        lines.append({'k': 'night', 'text': f'{BAD_UK[ks[0]][0]} {night["place"]}: показники типові для вас, '
                                            f'як завжди {" і ".join(felt.get(k, NIGHT_FELT[k][0]) for k in ks)}.'})
    elif night['items']:      # «свіжо» — лише коли все в нормі
        air = any(i['key'] in LIMITS for i in night['items'])
        lines.append({'k': 'night', 'text': f'🌿 {night["place"]}: уночі було {"свіжо" if air else "комфортно"}.'})
    if tip:
        t = _plain(f'{tip["title"]}: {dm._low(tip["text"])}') if tip['why'] == 'today' else tip['text']
        lines.append({'k': 'tip', 'text': '💡 ' + ('Сьогодні ' + dm._low(t) if tip['why'] == 'today' else t.replace('≥', 'понад'))})
    if topic and not (topic[0] == 'storm' and tip and tip.get('key') == 'storm'):
        lines.append({'k': 'topic', 'text': topic[1]})
    if g:
        lines.append({'k': 'guess', 'text': '🔎 Здається, ' + dm._low(_plain(g['text']))})
    hi = 'Доброго ранку!'
    if zone.get('sleep', 'good') != 'good':
        title = f'🥱 {hi} Ніч була короткою'
    elif night['bad'] == ['dry'] or not night['bad'] and night['warn'] == ['dry']:
        title = f'💧 {hi} Зверніть увагу: удома {"сухо" if night["bad"] else "сухувато"}'   # м'якше: тривале, не подія
    elif night['bad']:
        title = f'{BAD_UK[night["bad"][0]][0]} {hi} Уночі було {NIGHT_FELT[night["bad"][0]][1]}'
    elif tip and tip['why'] == 'today':
        title = f'{tip["emoji"]} {hi} Сьогодні бережіть себе'
    elif s is not None and s >= 7:
        title = f'☀️ {hi} Ви добре виспались'
    elif s is not None or night['items'] and not night['warn']:
        title = f'☀️ {hi} Ніч минула спокійно'
    else:
        title = f'☀️ {hi}'
    return {'title': title, 'lines': lines}


def morning(day, night, factors, outlook, advice, g, health, quiet=(), drift=None, topic=None):
    """Ранковий звіт одним об'єктом; push — сповіщення, short — його ж рядки одним текстом (старі додатки)."""
    body = diary_advice.body_today(factors)
    tip = day_tip(outlook, night, advice, day)
    push = morning_push(night, factors, body, tip, g, quiet, drift, topic)
    sleep = any(x.get('sleep_h') is not None for k, x in (health or {}).items() if k >= add_days(day, -3))
    return {'day': day, 'night': night, 'body': body if body['items'] else None, 'tip': tip, 'guess': g,
            'risks': [{k: r[k] for k in ('key', 'emoji', 'what', 'level', 'tip')} for r in (outlook.get('risks') or [])[:4]],
            'push': push, 'short': '\n'.join(x['text'] for x in push['lines']),
            'topic': {'kind': topic[0], 'text': topic[1]} if topic else None,
            # годинник дає сон щодня, а сьогоднішнього ще немає — телефон може трохи почекати
            'wait_sleep': sleep and factors.get('sleep_h') is None}
