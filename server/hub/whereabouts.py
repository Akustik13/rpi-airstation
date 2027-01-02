"""«Де людина зараз» — з чийого повітря брати мікроклімат для щоденника самопочуття (v7.02).

Телефон час від часу (як часто — вирішує людина в додатку) шле, що він чує поруч:
  • свій брелок (мітка, яку носять із собою — kind 'carry');
  • мітки в кімнатах (kind 'room'), окремо — мітку спальні;
  • чи поруч станція (телефон зв'язаний зі станцією по Bluetooth або станція чує брелок);
  • за бажанням — де телефон (координати), щоб брати погоду з інтернету там, де людина.

З цього вибираємо джерело «повітря людини» на будь-який момент:
  1. вночі телефон чує мітку спальні            → спальня (найпривілейованіше);
  2. телефон біля станції                        → станція (точніші CO₂, VOC, пил);
  3. телефон чує мітку кімнати                   → ця кімната (найсильніший сигнал);
     якщо це кімната, де стоїть станція (v7.04, state.room), — станція: людина в тій самій кімнаті;
  4. телефон чує мітку спальні вдень             → спальня;
  5. телефон чує брелок                          → брелок (температура й вологість біля людини);
  6. телефон далеко від дому                     → «не вдома»: погода з інтернету там, де телефон,
                                                    дані кімнат станції людині не підставляємо;
  7. інакше                                      → станція, як і раніше.
Брелок — додаткове джерело: якщо в кімнатній мітці немає, скажімо, вологості, береться з брелока.

Записи (таблиця where_log) — особисті: читає лише сама людина. Зберігаються KEEP_DAYS днів.
"""
import json
import math
import re
import time

KEEP_DAYS = 180
MAX_HOURS = 744        # найдовший проміжок треку за один запит: 31 доба
NEAR = 1800            # с: запис телефона «діє» ±30 хв навколо моменту
LIVE_WINDOW = 30       # с: значення мітки від телефона не дублюють уже наявні дані станції
HOME_R = 300           # м: далі від дому — «не вдома»
MAC = re.compile(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$')
KEY = re.compile(r'^[a-z0-9_]{1,30}$')
KINDS = ('room', 'outdoor', 'carry', '')
ROOM_LEN = 24          # назва кімнати (як station_room і кімнати міток на станції)

SRC_NAME = {
    'bed': 'Спальня',
    'station': 'Біля станції',
    'room': 'Кімната',
    'keyfob': 'Брелок',
    'away': 'Не вдома',
    'home': 'Вдома (станція)',
}

# що беремо з мітки як «повітря людини»: ключ фактора щоденника → ключ мітки
# (iaq — оцінка з газового датчика BME68x: удома її рахує станція, не вдома — телефон)
TAG_KEYS = (('t_in', 'temperature', 1), ('h_in', 'humidity', 0), ('co2', 'co2', 0),
            ('voc', 'voc_index', 0), ('iaq', 'iaq', 0), ('pm1_in', 'pm1_0', 1), ('pm25_in', 'pm2_5', 1), ('pm10_in', 'pm10', 1))
INDOOR = tuple(k for k, _, _ in TAG_KEYS)


def prefix(mac):
    """Префікс ключів мітки в samples (як у hub.DB.add_state): x + останні 4 hex MAC."""
    return 'x' + str(mac).replace(':', '')[-4:].lower() + '_'


def dist_m(a, b):
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 2 * 6371000 * math.asin(min(1, math.sqrt(h)))


def clean_cfg(body):
    """{wear: [MAC…], bed: MAC|'', home_r: м} — які мітки людини що означають."""
    out = {}
    wear = body.get('wear')
    if wear is not None:
        if not isinstance(wear, list) or len(wear) > 8:
            raise ValueError('wear: list of MAC')
        out['wear'] = [str(m).upper() for m in wear if MAC.match(str(m).upper())]
    bed = body.get('bed')
    if bed is not None:
        bed = str(bed).upper()
        out['bed'] = bed if MAC.match(bed) else ''
    if body.get('home_r') is not None:
        try:
            out['home_r'] = max(50, min(int(body['home_r']), 5000))
        except (TypeError, ValueError):
            raise ValueError('home_r: metres')
    return out


def _room(v):
    return ' '.join(v.split())[:ROOM_LEN] if isinstance(v, str) else ''


def same_room(a, b):
    return bool(a) and bool(b) and a.casefold() == b.casefold()


def clean_row(r, now=None):
    """Один запис телефона → dict або None. {ts, tz, st, bt, lat, lon, acc, heard: {MAC: {r, k, n, v}}}.
    bt — чи міг телефон чути мітки (Bluetooth увімкнено); None — старий додаток цього не каже."""
    now = now or time.time()
    if not isinstance(r, dict):
        return None
    try:
        ts = int(r['ts'])
    except (KeyError, TypeError, ValueError):
        return None
    if not now - 14 * 86400 < ts < now + 600:
        return None
    out = {'ts': ts, 'tz': 0, 'st': 1 if r.get('st') else 0, 'lat': None, 'lon': None, 'acc': None, 'heard': {},
           'sr': _room(r.get('sr')),
           'bt': None if r.get('bt') is None else 1 if r['bt'] else 0}
    try:
        out['tz'] = max(-840, min(int(r.get('tz') or 0), 840))
    except (TypeError, ValueError):
        pass
    lat, lon = r.get('lat'), r.get('lon')
    if isinstance(lat, (int, float)) and isinstance(lon, (int, float)) and -90 <= lat <= 90 and -180 <= lon <= 180:
        out['lat'], out['lon'] = round(float(lat), 5), round(float(lon), 5)
        if isinstance(r.get('acc'), (int, float)):
            out['acc'] = round(float(r['acc']))
    heard = r.get('heard') or {}
    if isinstance(heard, dict):
        for mac, h in list(heard.items())[:30]:
            mac = str(mac).upper()
            if not MAC.match(mac) or not isinstance(h, dict):
                continue
            e = {}
            if isinstance(h.get('r'), (int, float)):
                e['r'] = int(h['r'])
            if h.get('k') in KINDS and h.get('k'):
                e['k'] = h['k']
            if isinstance(h.get('n'), str) and h['n']:
                e['n'] = h['n'][:40]
            if _room(h.get('g')):
                e['g'] = _room(h['g'])
            v = h.get('v')
            if isinstance(v, dict):
                e['v'] = {str(k): float(x) for k, x in list(v.items())[:20]
                          if KEY.match(str(k)) and isinstance(x, (int, float)) and not isinstance(x, bool)}
            out['heard'][mac] = e
    return out


def _local_hour(ts, tz):
    return time.gmtime(ts + tz * 60).tm_hour


def is_night(ts, tz):
    h = _local_hour(ts, tz)
    return h >= 22 or h < 7


def decide(row, cfg=None, home=None):
    """Звідки брати «повітря людини» для запису телефона [row]. → {src, mac, name, why, extra}.
    extra — додаткове джерело (брелок), з якого добирається те, чого немає в основному."""
    cfg = cfg or {}
    if row is None:
        return {'src': 'home', 'mac': None, 'name': '', 'why': 'телефон нічого не повідомляв — дані станції'}
    heard = row.get('heard') or {}
    wear = [m for m in cfg.get('wear') or [] if m in heard]
    wear += [m for m, h in heard.items() if h.get('k') == 'carry' and m not in wear and not cfg.get('wear')]
    bed = cfg.get('bed') or ''
    fob = max(wear, key=lambda m: heard[m].get('r', -200)) if wear else None
    night = is_night(row['ts'], row.get('tz') or 0)

    sr = row.get('sr') or ''

    def out(src, mac, why, room=None):
        h = (heard.get(mac) or {}) if mac else {}
        if room is None:
            room = h.get('g') or ('Спальня' if src == 'bed' else (sr if src == 'station' else ''))
        return {'src': src, 'mac': mac, 'name': h.get('n', ''), 'why': why, 'extra': fob if fob != mac else None,
                'room': room}

    if bed and bed in heard and night:
        return out('bed', bed, 'вночі телефон чує мітку спальні')
    if row.get('st'):
        return out('station', None, 'телефон біля станції' + (' з брелоком' if fob else ''))
    rooms = [m for m, h in heard.items() if (h.get('k') == 'room' or m == bed) and m not in wear]
    if rooms:
        m = max(rooms, key=lambda x: heard[x].get('r', -200))
        if m == bed:
            return out('bed', m, 'телефон чує мітку спальні')
        if same_room(heard[m].get('g'), sr):
            return out('station', None, f'телефон чує мітку кімнати станції ({sr})', room=sr)
        return out('room', m, 'телефон чує мітку в кімнаті')
    if fob:
        return out('keyfob', fob, 'телефон чує брелок, інших міток поруч немає')
    if home and row.get('lat') is not None:
        d = dist_m(home, (row['lat'], row['lon']))
        if d > (cfg.get('home_r') or HOME_R):
            r = out('away', None, f'телефон за {d / 1000:.1f} км від дому' if d >= 1000 else f'телефон за {d:.0f} м від дому')
            r['km'] = round(d / 1000, 1)
            return r
    return out('home', None, 'поруч немає міток — дані станції')


class Where:
    def __init__(self, conn):
        self.c = conn
        self.c.executescript('''
            CREATE TABLE IF NOT EXISTS where_log(dev TEXT, person TEXT, ts INTEGER, tz INTEGER, st INTEGER,
                lat REAL, lon REAL, acc REAL, heard TEXT, PRIMARY KEY(dev, person, ts)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT);
        ''')
        if 'sr' not in [c[1] for c in self.c.execute('PRAGMA table_info(where_log)')]:
            self.c.execute("ALTER TABLE where_log ADD COLUMN sr TEXT DEFAULT ''")   # v7.04: кімната станції
        if 'bt' not in [c[1] for c in self.c.execute('PRAGMA table_info(where_log)')]:
            self.c.execute('ALTER TABLE where_log ADD COLUMN bt INTEGER')            # чи був увімкнений Bluetooth
        self.c.commit()
        self._pruned = 0

    # налаштування людини
    def cfg(self, dev, person):
        r = self.c.execute('SELECT v FROM kv WHERE k=?', (f'wcfg:{dev}:{person or ""}',)).fetchone()
        return json.loads(r[0]) if r else {}

    def set_cfg(self, dev, person, cfg):
        cur = self.cfg(dev, person)
        cur.update(cfg)
        self.c.execute('INSERT OR REPLACE INTO kv VALUES(?,?)', (f'wcfg:{dev}:{person or ""}', json.dumps(cur)))
        self.c.commit()
        return cur

    def add(self, dev, person, rows):
        """Записи телефона → where_log; значення почутих міток → samples (якщо станція їх не дала). → кількість."""
        now = time.time()
        n = 0
        for raw in (rows or [])[:2000]:
            r = clean_row(raw, now)
            if r is None:
                continue
            self.c.execute('INSERT OR REPLACE INTO where_log(dev, person, ts, tz, st, lat, lon, acc, heard, sr, bt) '
                           'VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                           (dev, person or '', r['ts'], r['tz'], r['st'], r['lat'], r['lon'], r['acc'],
                            json.dumps(r['heard'], ensure_ascii=False), r['sr'], r['bt']))
            n += 1
            for mac, h in r['heard'].items():
                p = prefix(mac)
                for k, v in (h.get('v') or {}).items():
                    near = self.c.execute('SELECT 1 FROM samples WHERE dev=? AND key=? AND ts BETWEEN ? AND ? LIMIT 1',
                                          (dev, p + k, r['ts'] - LIVE_WINDOW, r['ts'] + LIVE_WINDOW)).fetchone()
                    if not near:
                        self.c.execute('INSERT OR REPLACE INTO samples VALUES(?,?,?,?)', (dev, r['ts'], p + k, v))
        self.c.commit()
        if now - self._pruned > 86400:
            self._pruned = now
            self.c.execute('DELETE FROM where_log WHERE ts<?', (int(now - KEEP_DAYS * 86400),))
            self.c.commit()
        return n

    @staticmethod
    def _row(r):
        return {'ts': r[0], 'tz': r[1], 'st': r[2], 'lat': r[3], 'lon': r[4], 'acc': r[5],
                'heard': json.loads(r[6] or '{}'), 'sr': r[7] or '', 'bt': r[8]}

    def at(self, dev, person, ts, near=NEAR):
        """Найближчий до ts запис телефона (±near с) або None."""
        r = self.c.execute('SELECT ts, tz, st, lat, lon, acc, heard, sr, bt FROM where_log WHERE dev=? AND person=? '
                           'AND ts BETWEEN ? AND ? ORDER BY ABS(ts-?) LIMIT 1',
                           (dev, person or '', int(ts - near), int(ts + near), int(ts))).fetchone()
        return self._row(r) if r else None

    def track(self, dev, person, t0, t1, limit=5000):
        return [self._row(r) for r in self.c.execute(
            'SELECT ts, tz, st, lat, lon, acc, heard, sr, bt FROM where_log WHERE dev=? AND person=? AND ts BETWEEN ? AND ? '
            'ORDER BY ts LIMIT ?', (dev, person or '', int(t0), int(t1), limit))]

    def span(self, dev, person, t0, t1, most=None):
        """Записи з t0 ≤ ts < t1 за часом і скільки їх там усього: → (rows, total).
        most — не більше стількох, рівномірно ([thin]). Проріджуємо ще до розбору записів, тож і місяць у режимі
        «Точно» (десятки тисяч точок) читається швидко й увесь, а не лише його початок."""
        q = ' FROM where_log WHERE dev=? AND person=? AND ts>=? AND ts<? ORDER BY ts'
        a = (dev, person or '', int(t0), int(t1))
        ts = [r[0] for r in self.c.execute('SELECT ts' + q, a)]
        keep = set(thin(ts, most)) if most and len(ts) > most else None
        return [self._row(r) for r in self.c.execute('SELECT ts, tz, st, lat, lon, acc, heard, sr, bt' + q, a)
                if keep is None or r[0] in keep], len(ts)

    def forget(self, dev, person):
        n = self.c.execute('DELETE FROM where_log WHERE dev=? AND person=?', (dev, person or '')).rowcount
        self.c.commit()
        return n

    def bed_guess(self, dev, person, days=14):
        """Мітка кімнати, яку телефон найчастіше чує вночі, — ймовірна спальня."""
        cnt = {}
        names = {}
        for r in self.track(dev, person, time.time() - days * 86400, time.time()):
            if not is_night(r['ts'], r['tz']):
                continue
            for m, h in r['heard'].items():
                if h.get('k') == 'room':
                    cnt[m] = cnt.get(m, 0) + 1
                    names[m] = h.get('n') or names.get(m, '')
        if not cnt:
            return None
        m = max(cnt, key=cnt.get)
        return {'mac': m, 'name': names.get(m, ''), 'nights': cnt[m]} if cnt[m] >= 3 else None

    def source(self, dev, person, ts, home=None):
        """Рішення для моменту ts + запис телефона (для координат)."""
        row = self.at(dev, person, ts)
        return decide(row, self.cfg(dev, person), home), row

    @staticmethod
    def fill(d, row, ts, f, sample):
        """Підставляє у фактори щоденника f «повітря людини» за рішенням d (з [source]).
        sample(key, ts) → середнє з samples або None. Без запису телефона f не змінюється."""
        if row is None:
            return None
        src = d['src']
        f['src'] = src
        if src in ('station', 'home'):
            return d
        got = {}
        for mac in (d['mac'], d.get('extra')):
            if not mac:
                continue
            p = prefix(mac)
            heard = ((row['heard'].get(mac) or {}).get('v')) or {}
            for fk, tk, nd in TAG_KEYS:
                if fk in got:
                    continue
                v = heard.get(tk)              # що телефон почув саме тоді — точніше за середнє
                if v is None:
                    v = sample(p + tk, ts)
                if v is not None:
                    got[fk] = round(v, nd)
        for k in INDOOR:      # повітря станції — не людини, коли вона деінде
            f.pop(k, None)
        f.update(got)
        return d

    STATION_KEYS = (('t_in', 'temperature', 1), ('h_in', 'humidity', 0), ('co2', 'co2', 0), ('voc', 'voc_index', 0),
                    ('pm25_in', 'pm2_5', 1))

    def air(self, d, row, sample):
        """«Повітря людини» в момент запису треку за рішенням d: з мітки/брелока або станції. → {t_in, h_in, …}."""
        if d['src'] in ('station', 'home'):
            out = {}
            for fk, sk, nd in self.STATION_KEYS:
                v = sample(sk, row['ts'])
                if v is not None:
                    out[fk] = round(v, nd)
            return out
        f = {}
        self.fill(d, row, row['ts'], f, sample)
        return {k: v for k, v in f.items() if k in INDOOR}


def window(q, now):
    """Проміжок треку з параметрів запиту → (t0, t1): записи з t0 ≤ ts < t1 (t0 == t1 — там нічого бути не може).

    ?from=&to= (час Unix, с) — саме цей проміжок: день чи тиждень, які людина вибрала на карті (без to — до «зараз»).
    Давній день тоді приходить увесь, а не проріджений разом з усім, що було після нього.
    Інакше ?hours=24 — стільки годин назад від «зараз» (так питають старіші додатки).
    Не довше [MAX_HOURS] (лишається кінець проміжку) і не давніше, ніж трек зберігається.
    ValueError — не число або to ≤ from."""
    end = int(now) + 600                     # годинник телефона може трохи поспішати
    if q.get('from'):
        t0 = int(q['from'])
        t1 = int(q['to']) if q.get('to') else end
        if t1 <= t0:
            raise ValueError('to <= from')
        t1 = min(t1, end)
        t0 = max(t0, t1 - MAX_HOURS * 3600, int(now) - KEEP_DAYS * 86400)
        return t0, max(t0, t1)
    hours = max(1, min(int(q.get('hours', 24)), MAX_HOURS))
    return int(now) - hours * 3600, end


def thin(rows, n):
    """Не більше n записів рівномірно (перший і останній лишаються)."""
    if len(rows) <= n or n < 2:
        return rows
    step = (len(rows) - 1) / (n - 1)
    return [rows[round(i * step)] for i in range(n)]
