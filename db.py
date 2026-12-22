"""db.py — SQLite storage, 5-second samples, auto-purge after 7 days."""
import sqlite3, time, threading
from pathlib import Path

DB_PATH = Path(__file__).parent / 'data.db'
# v6.58: ОДНЕ спільне з'єднання для всіх потоків (UI, опитування, BLE/хмара) — тому
# КОЖНЕ звернення під цим замком. Без нього паралельне читання з BLE-потоку давало
# sqlite3.InterfaceError «bad parameter or other API misuse» під час малювання.
_lock   = threading.RLock()
_conn   = None

def _get():
    global _conn
    if _conn is not None:
        return _conn
    with _lock:
        return _init()


def _init():
    global _conn
    if _conn is None:
        _conn = sqlite3.connect(DB_PATH, check_same_thread=False)
        _conn.row_factory = sqlite3.Row
        _conn.execute("PRAGMA journal_mode=WAL")
        _conn.executescript("""
        CREATE TABLE IF NOT EXISTS readings (
            id         INTEGER PRIMARY KEY AUTOINCREMENT,
            ts         REAL,
            temp_bmp   REAL, pressure  REAL,
            co2        REAL, temp_scd  REAL, hum_scd REAL,
            voc_index  REAL, nox_index REAL,
            pm1_0 REAL, pm2_5 REAL, pm4_0 REAL, pm10 REAL,
            pm0_5_n REAL, pm1_0_n REAL, pm2_5_n REAL,
            pm4_0_n REAL, pm10_n  REAL, typ_ps  REAL
        );
        CREATE INDEX IF NOT EXISTS idx_ts ON readings(ts);
        CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT);
        CREATE TABLE IF NOT EXISTS ext_log (
            id INTEGER PRIMARY KEY AUTOINCREMENT, mac TEXT, ts INTEGER, seq INTEGER,
            data TEXT, approx INTEGER, sent INTEGER DEFAULT 0, UNIQUE(mac, seq));
        CREATE INDEX IF NOT EXISTS idx_ext_log ON ext_log(mac, ts);
        """)
        # v5 schema migration for display-mapped values
        for col in ['temperature REAL', 'humidity REAL',
                    'temp_aht REAL', 'hum_aht REAL', 'co2_scd REAL', 'co2_mhz REAL']:    # v7.20
            try:
                _conn.execute('ALTER TABLE readings ADD COLUMN ' + col)
            except Exception:
                pass
        _conn.commit()
    return _conn

def insert(data):
    c = _get()
    cols = ['ts','temperature','humidity','temp_bmp','pressure','co2','temp_scd','hum_scd',
            'voc_index','nox_index','pm1_0','pm2_5','pm4_0','pm10',
            'pm0_5_n','pm1_0_n','pm2_5_n','pm4_0_n','pm10_n','typ_ps',
            'temp_aht','hum_aht','co2_scd','co2_mhz']
    vals = [data.get(c) for c in cols]
    ph   = ','.join(['?']*len(cols))
    with _lock:
        c.execute(f"INSERT INTO readings ({','.join(cols)}) VALUES ({ph})", vals)
        c.commit()

def query(key, hours=24):
    c = _get()
    since = time.time() - hours*3600
    with _lock:
        rows = c.execute(
            f"SELECT ts,{key} FROM readings WHERE ts>=? AND {key} IS NOT NULL ORDER BY ts",
            (since,)).fetchall()
    return [(r['ts'], r[key]) for r in rows]

def cal_offset(key):
    """v6.84: зсув корекції датчика (налаштування cal_<key>), 0 якщо немає."""
    try:
        return float(get_setting('cal_' + key, '0') or 0)
    except Exception:
        return 0.0


def query_cal(key, hours=24):
    """Як query, але з корекцією cal_<key> — для графіків (у БД лишаються сирі значення)."""
    off = cal_offset(key)
    rows = query(key, hours)
    if not off:
        return rows
    return [(t, v + off) for t, v in rows]


def get_setting(k, default=''): 
    c = _get()
    with _lock:
        r = c.execute("SELECT value FROM settings WHERE key=?",(k,)).fetchone()
    return r['value'] if r else default

def set_setting(k, v):
    with _lock:
        _get().execute("INSERT OR REPLACE INTO settings VALUES(?,?)",(k,v))
        _get().commit()

def purge(keep_days=7):
    with _lock:
        _get().execute("DELETE FROM readings WHERE ts<?", (time.time()-keep_days*86400,))
        _get().execute("DELETE FROM ext_log WHERE ts<?", (time.time() - 400 * 86400,))
        _get().commit()


# ── журнал BLE-міток (ext_sensor.py): записи, забрані з flash мітки ──────────
def ext_log_add(rows):
    """rows: [(mac, ts, seq, data_json, approx)]; повтор (mac, seq) замінює старий запис."""
    with _lock:
        _get().executemany("INSERT OR REPLACE INTO ext_log(mac, ts, seq, data, approx, sent) "
                           "VALUES(?,?,?,?,?,0)", rows)
        _get().commit()


def ext_log_unsent(limit=500):
    with _lock:
        return [tuple(r) for r in _get().execute(
            "SELECT id, mac, ts, seq, data, approx FROM ext_log WHERE sent=0 ORDER BY ts LIMIT ?", (limit,))]


def ext_log_mark_sent(ids):
    with _lock:
        _get().executemany("UPDATE ext_log SET sent=1 WHERE id=?", [(i,) for i in ids])
        _get().commit()


def ext_log_events(mac, n=6):
    """Останні події мітки (перезапуски, напруга, датчик): [[ts, код, деталь, додатково], ...]."""
    import json
    with _lock:
        rows = _get().execute("SELECT ts, data FROM ext_log WHERE mac=? AND data LIKE '%\"_ev\"%' "
                              "ORDER BY seq DESC LIMIT ?", (mac, n)).fetchall()
    return [[ts] + list(json.loads(d)['_ev']) for ts, d in rows]


def ext_log_query(mac, hours=24 * 7, limit=5000):
    with _lock:
        return [tuple(r) for r in _get().execute(
            "SELECT ts, data, approx FROM ext_log WHERE mac=? AND ts>=? ORDER BY ts DESC LIMIT ?",
            (mac, time.time() - hours * 3600, limit))][::-1]
