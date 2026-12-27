"""net.py — інтернет для метеостанції: перевірка з'єднання + підтяг даних
з Open-Meteo (безкоштовно, без ключа): вітер, УФ-індекс, прогноз на тиждень.

Все у фоновому потоці з коротким таймаутом; якщо мережі немає — ONLINE=False,
дані лишаються None, а UI показує «—» або офлайн-оцінку. Логіку сенсорів не чіпає.
"""
import threading, time, json, socket, calendar
from urllib.request import urlopen, Request

ONLINE = [False]
_LOCK = threading.Lock()
DATA = {'wind_kmh': None, 'wind_dir': None, 'uv': None, 'daily': [], 'kp': None,
        'kp_hist': [], 'kp_days': [], 'ts': 0.0, 'kp_ts': 0.0, 'loading': False,
        'cur': {}, 'provider': '', 'wx_error': '', 'latlon': None}
_started = [False]
_wake = threading.Event()
_UA = {'User-Agent': 'airstation/1.0'}

def is_online():
    return ONLINE[0]

def get():
    with _LOCK:
        return dict(DATA)

def force_refresh():
    """Примусово розбудити фоновий потік для негайного стягування даних."""
    with _LOCK:
        DATA['loading'] = True
    _wake.set()

def _check_socket():
    # Порт 443 (HTTPS) — практично завжди відкритий за наявності інтернету.
    # (порт 53 часто блокують, тож ним не користуємось.)
    for host in (('1.1.1.1', 443), ('8.8.8.8', 443), ('services.swpc.noaa.gov', 443)):
        try:
            s = socket.create_connection(host, timeout=4); s.close(); return True
        except Exception:
            continue
    return False

# ── Джерела прогнозу (v6.44) ──────────────────────────────────────────────────
# key: (назва, модель Open-Meteo або None для MET Norway)
PROVIDERS = {
    'om_best':  ('Open-Meteo (авто)', None),
    'om_icon':  ('DWD ICON', 'icon_seamless'),
    'om_ecmwf': ('ECMWF IFS', 'ecmwf_ifs025'),
    'om_gfs':   ('NOAA GFS', 'gfs_seamless'),
    'metno':    ('MET Norway', None),
}
PROVIDER_ORDER = ['om_best', 'om_icon', 'om_ecmwf', 'om_gfs', 'metno']
get_provider = lambda: 'om_best'     # main.py підміняє (читає налаштування wx_provider)
get_kp_source = lambda: 'noaa'      # v6.82: kp_source noaa | gfz (main.py підміняє)
_UA_METNO = {'User-Agent': 'airstation/1.0 github.com/Akustik13/rpi-airstation'}


def _get_json(url, headers=None, timeout=8):
    with urlopen(Request(url, headers=headers or _UA), timeout=timeout) as r:
        return json.load(r)


def _fetch_om(lat, lon, model=None):
    url = (f"https://api.open-meteo.com/v1/forecast?latitude={lat:.4f}&longitude={lon:.4f}"
           "&current=temperature_2m,relative_humidity_2m,apparent_temperature,weather_code,"
           "wind_speed_10m,wind_direction_10m,wind_gusts_10m,uv_index,pressure_msl,precipitation"
           "&daily=weather_code,temperature_2m_max,temperature_2m_min,uv_index_max,"
           "precipitation_probability_max,precipitation_sum"
           "&hourly=temperature_2m,weather_code,is_day&forecast_hours=27"
           "&timezone=auto&forecast_days=7&wind_speed_unit=kmh")
    if model:
        url += f"&models={model}"
    j = _get_json(url)
    cur = j.get('current', {}) or {}
    d = j.get('daily', {}) or {}
    def col(k, i):
        v = d.get(k) or []
        return v[i] if i < len(v) else None
    daily = []
    for i in range(min(7, len(d.get('time') or d.get('weather_code') or []))):
        daily.append({'date': col('time', i), 'code': col('weather_code', i), 'hi': col('temperature_2m_max', i),
                      'lo': col('temperature_2m_min', i), 'uv': col('uv_index_max', i),
                      'pop': col('precipitation_probability_max', i), 'rain': col('precipitation_sum', i)})
    hr = j.get('hourly', {}) or {}
    hourly = []
    for i, t in enumerate(hr.get('time') or []):
        def hc(k):
            v = hr.get(k) or []
            return v[i] if i < len(v) else None
        try:
            ts = time.mktime(time.strptime(t[:16], '%Y-%m-%dT%H:%M'))   # timezone=auto → місцевий час
        except Exception:
            continue
        hourly.append({'ts': ts, 'temp': hc('temperature_2m'), 'code': hc('weather_code'), 'day': hc('is_day')})
    return {'temp': cur.get('temperature_2m'), 'hum': cur.get('relative_humidity_2m'),
            'feels': cur.get('apparent_temperature'), 'code': cur.get('weather_code'),
            'wind_kmh': cur.get('wind_speed_10m'), 'wind_dir': cur.get('wind_direction_10m'),
            'gust_kmh': cur.get('wind_gusts_10m'), 'uv': cur.get('uv_index'),
            'pressure': cur.get('pressure_msl'), 'precip': cur.get('precipitation'), 'daily': daily,
            'hourly': hourly}


_METNO_WMO = [('thunder', 95), ('heavysnow', 75), ('snow', 71), ('sleet', 66), ('heavyrain', 65),
              ('rainshowers', 80), ('lightrain', 61), ('rain', 63), ('fog', 45), ('partlycloudy', 2), ('cloudy', 3),
              ('fair', 1), ('clearsky', 0)]


def _metno_code(sym):
    sym = (sym or '').split('_')[0]
    for k, c in _METNO_WMO:
        if k in sym:
            return c
    return 3


def _fetch_metno(lat, lon):
    j = _get_json(f"https://api.met.no/weatherapi/locationforecast/2.0/complete?lat={lat:.4f}&lon={lon:.4f}",
                  _UA_METNO)
    ts = (j.get('properties') or {}).get('timeseries') or []
    if not ts:
        raise RuntimeError('met.no: empty')
    det = ts[0]['data']['instant']['details']
    nxt = ts[0]['data'].get('next_1_hours') or ts[0]['data'].get('next_6_hours') or {}
    days = {}
    hourly = []
    for t in ts[:27]:
        n1 = t['data'].get('next_1_hours') or t['data'].get('next_6_hours') or {}
        hourly.append({'ts': calendar.timegm(time.strptime(t['time'], '%Y-%m-%dT%H:%M:%SZ')),
                       'temp': t['data']['instant']['details'].get('air_temperature'),
                       'code': _metno_code((n1.get('summary') or {}).get('symbol_code')),
                       'day': 0 if 'night' in ((n1.get('summary') or {}).get('symbol_code') or '') else 1})
    for t in ts:
        tt = time.localtime(calendar.timegm(time.strptime(t['time'], '%Y-%m-%dT%H:%M:%SZ')))
        key = time.strftime('%Y-%m-%d', tt)
        dd = days.setdefault(key, {'date': key, 'hi': None, 'lo': None, 'uv': None, 'code': None, 'pop': None,
                                   'rain': 0.0, '_ch': 99})
        inst = t['data']['instant']['details']
        at = inst.get('air_temperature')
        if at is not None:
            dd['hi'] = at if dd['hi'] is None else max(dd['hi'], at)
            dd['lo'] = at if dd['lo'] is None else min(dd['lo'], at)
        uv = inst.get('ultraviolet_index_clear_sky')
        if uv is not None:
            dd['uv'] = uv if dd['uv'] is None else max(dd['uv'], uv)
        n6 = t['data'].get('next_6_hours')
        if n6:
            # код дня — прогноз біля полудня
            ch = abs(tt.tm_hour - 12)
            if ch < dd['_ch']:
                dd['_ch'] = ch; dd['code'] = _metno_code((n6.get('summary') or {}).get('symbol_code'))
            pp = (n6.get('details') or {}).get('probability_of_precipitation')
            if pp is not None:
                dd['pop'] = pp if dd['pop'] is None else max(dd['pop'], pp)
        n1 = t['data'].get('next_1_hours')
        if n1:
            dd['rain'] += (n1.get('details') or {}).get('precipitation_amount', 0.0) or 0.0
    daily = []
    for k in sorted(days)[:7]:
        dd = days[k]; dd.pop('_ch', None); dd['rain'] = round(dd['rain'], 1)
        if dd['code'] is None:
            dd['code'] = 3
        daily.append(dd)
    ws = det.get('wind_speed')
    gs = det.get('wind_speed_of_gust')
    return {'temp': det.get('air_temperature'), 'hum': det.get('relative_humidity'), 'feels': None,
            'code': _metno_code((nxt.get('summary') or {}).get('symbol_code')),
            'wind_kmh': round(ws * 3.6, 1) if ws is not None else None, 'wind_dir': det.get('wind_from_direction'),
            'gust_kmh': round(gs * 3.6, 1) if gs is not None else None,
            'uv': det.get('ultraviolet_index_clear_sky'), 'pressure': det.get('air_pressure_at_sea_level'),
            'precip': (nxt.get('details') or {}).get('precipitation_amount'), 'daily': daily, 'hourly': hourly}


def fetch_provider(key, lat, lon):
    if key == 'metno':
        return _fetch_metno(lat, lon)
    return _fetch_om(lat, lon, PROVIDERS.get(key, PROVIDERS['om_best'])[1])


def _fetch(lat, lon):     # сумісність зі старим кодом
    return fetch_provider('om_best', lat, lon)


def geocode(name, lang='uk', count=6):
    """Пошук міста (Open-Meteo geocoding). [{name, admin, country, lat, lon}]"""
    from urllib.parse import quote
    j = _get_json(f"https://geocoding-api.open-meteo.com/v1/search?name={quote(name)}&count={count}&language={lang}&format=json")
    out = []
    for r in j.get('results') or []:
        out.append({'name': r.get('name'), 'admin': r.get('admin1') or '', 'country': r.get('country_code') or '',
                    'lat': round(r.get('latitude'), 4), 'lon': round(r.get('longitude'), 4)})
    return out


COMPARE = {'ts': 0.0, 'busy': False, 'rows': {}}


def compare_all(lat, lon):
    """Тягне всі джерела (у фоні) — для порівняння в меню."""
    if COMPARE['busy']:
        return
    def job():
        COMPARE['busy'] = True
        rows = {}
        for k in PROVIDER_ORDER:
            try:
                rows[k] = fetch_provider(k, lat, lon)
            except Exception as e:
                rows[k] = {'error': str(e)[:60]}
        COMPARE.update(rows=rows, ts=time.time(), busy=False)
    threading.Thread(target=job, name='wx_compare', daemon=True).start()



_PLACES = {}      # (lat, lon) → {'ts': коли отримано, 'try': коли востаннє пробували, 'cur': …}


def place_weather(lat, lon):
    """Погода зараз в іншому місці: {'temp', 'code'} або None. Не блокує: тягне у фоні раз на 15 хв,
    після помилки пробує знову за хвилину."""
    p = _PLACES.setdefault((lat, lon), {'ts': 0.0, 'try': 0.0, 'cur': None})
    now = time.time()
    if now - p['ts'] > 900 and now - p['try'] > 60:
        p['try'] = now

        def job():
            try:
                w = fetch_provider('om_best', lat, lon)
                if w.get('temp') is not None:
                    p.update(cur={'temp': w['temp'], 'code': w.get('code')}, ts=time.time())
            except Exception as e:
                print('place weather:', e)
        threading.Thread(target=job, name='wx_place', daemon=True).start()
    return p['cur'] if now - p['ts'] < 3 * 3600 else None


def _row_kp(row):
    """Витягує (time_str, kp) з рядка NOAA — байдуже, це dict чи list."""
    try:
        if isinstance(row, dict):
            t = row.get('time_tag') or row.get('time')
            kp = row.get('Kp', row.get('kp', row.get('kp_index')))
            return t, (None if kp is None else float(kp))
        if isinstance(row, (list, tuple)):
            return row[0], float(row[1])   # рядок-заголовок дасть ValueError → пропуститься
    except Exception:
        return None, None
    return None, None

def _fetch_kp():
    """Останній планетарний Kp-індекс з NOAA SWPC (безкоштовно, без ключа)."""
    url = 'https://services.swpc.noaa.gov/products/noaa-planetary-k-index.json'
    with urlopen(Request(url, headers=_UA), timeout=6) as r:
        rows = json.load(r)
    for row in reversed(rows):
        _t, kp = _row_kp(row)
        if kp is not None:
            return kp
    return None

def _parse_ts(s):
    import calendar
    if not s:
        return None
    s = s.split('.')[0].replace('T', ' ')
    try:
        return calendar.timegm(time.strptime(s, '%Y-%m-%d %H:%M:%S'))
    except Exception:
        return None

def _fetch_kp_hist_gfz():
    """Kp з GFZ Потсдам (офіційне джерело індексу Kp, кожні 3 год, без ключа)."""
    now = time.time()
    a = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(now - 2 * 86400))
    b = time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(now))
    url = f'https://kp.gfz-potsdam.de/app/json/?start={a}&end={b}&index=Kp'
    with urlopen(Request(url, headers=_UA), timeout=8) as r:
        js = json.load(r)
    out = []
    for t, k in zip(js.get('datetime') or [], js.get('Kp') or []):
        ts = _parse_ts(str(t).replace('Z', ''))
        if ts is not None and k is not None:
            out.append((ts, float(k)))
    if not out:
        raise ValueError('gfz: no data')
    return out[-8:]


KP_SRC = {'used': 'noaa', 'error': None}


def _fetch_kp_hist():
    """Kp за обраним джерелом (GFZ → при помилці NOAA)."""
    if (get_kp_source() or 'noaa') == 'gfz':
        try:
            h = _fetch_kp_hist_gfz()
            KP_SRC.update(used='gfz', error=None)
            return h
        except Exception as e:
            KP_SRC.update(error=f'gfz: {e}'[:80])
    KP_SRC['used'] = 'noaa'
    return _fetch_kp_hist_noaa()


def _fetch_kp_hist_noaa():
    """Останні ~8 значень Kp по 3 год (доба): список (ts, kp)."""
    url = 'https://services.swpc.noaa.gov/products/noaa-planetary-k-index.json'
    with urlopen(Request(url, headers=_UA), timeout=6) as r:
        rows = json.load(r)
    out = []
    for row in rows:
        t, kp = _row_kp(row)
        if kp is None:
            continue
        ts = _parse_ts(t)
        if ts is not None:
            out.append((ts, kp))
    return out[-8:]

def _fetch_kp_forecast():
    """3-денний прогноз Kp з NOAA: список днів [{'date':'YYYY-MM-DD','max':kp}]."""
    url = 'https://services.swpc.noaa.gov/products/noaa-planetary-k-index-forecast.json'
    with urlopen(Request(url, headers=_UA), timeout=6) as r:
        rows = json.load(r)
    today = time.strftime('%Y-%m-%d', time.gmtime())
    perday, slots = {}, {}
    for row in rows:
        t, kp = _row_kp(row)
        if kp is None or not t:
            continue
        day = t.split('T')[0].split(' ')[0]
        if day < today:
            continue
        perday[day] = max(perday.get(day, 0), kp)
        ts = _parse_ts(t)
        if ts is not None:
            slots.setdefault(day, []).append({'ts': int(ts), 'kp': kp})   # v6.83: 3-год. інтервали (UTC)
    days = sorted(perday.keys())
    return [{'date': d, 'max': perday[d], 'slots': slots.get(d, [])} for d in days[:3]]

def _worker(get_latlon):
    while True:
        on = _check_socket()
        ONLINE[0] = on
        got_any = False
        if on:
            try:
                lat, lon = get_latlon()
                prov = get_provider() or 'om_best'
                try:
                    w = fetch_provider(prov, lat, lon)
                    err = ''
                except Exception as e:
                    err = f'{prov}: {e}'
                    if prov == 'om_best':
                        raise
                    prov = 'om_best'
                    w = fetch_provider(prov, lat, lon)     # запасне джерело
                with _LOCK:
                    DATA.update({'wind_kmh': w.get('wind_kmh'), 'wind_dir': w.get('wind_dir'), 'uv': w.get('uv'),
                                 'daily': w.get('daily') or [], 'hourly': w.get('hourly') or [],
                                 'ts': time.time(),
                                 'cur': {k: w.get(k) for k in ('temp', 'hum', 'feels', 'code', 'gust_kmh',
                                                               'pressure', 'precip')},
                                 'provider': prov, 'wx_error': err, 'latlon': (lat, lon)})
                got_any = True
            except Exception as e:
                with _LOCK:
                    DATA['wx_error'] = str(e)[:80]
            try:
                hist = _fetch_kp_hist()
                days = _fetch_kp_forecast()
                kp = hist[-1][1] if hist else _fetch_kp()
                with _LOCK:
                    DATA['kp'] = kp; DATA['kp_hist'] = hist; DATA['kp_days'] = days; DATA['kp_ts'] = time.time()
                got_any = True
            except Exception:
                pass
        # успішний фетч = точно онлайн (навіть якщо проба сокета збрехала)
        if got_any:
            ONLINE[0] = True
        with _LOCK:
            DATA['loading'] = False
        # переривчастий сон: прокидаємось раніше за force_refresh()
        _wake.clear()
        _wake.wait(timeout=(900 if on else 30))

def start(get_latlon):
    if _started[0]:
        return
    _started[0] = True
    threading.Thread(target=_worker, args=(get_latlon,), daemon=True).start()
