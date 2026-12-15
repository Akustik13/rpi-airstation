"""remote_api.py — дистанційне керування AirStation (протокол v1, див. docs/PROTOCOL.md).

Транспорт-незалежний обробник JSON-команд. Ним користуються ble_server.py (Bluetooth LE)
і cloud_link.py (MQTT). Нічого не знає про pygame: усе робить через HOOKS з main.py.

Підключення з main.py (після net.start()):
    try:
        import remote_api; remote_api.start(HOOKS)
    except Exception as e:
        print('remote_api:', e)

Модуль офлайн-стійкий: будь-яка помилка BLE/хмари лише пишеться в лог.
"""
import json
import re
import threading
import time

import db

PROTO = 1
NAME = 'AirStation'

_hooks = {}
# стан модулів (станція, додаток): ble = off/starting/advertising/connected/no_lib/error: …
#                                  cloud = off/connecting/connected/no_lib/error: …
STATUS = {'ble': 'off', 'cloud': 'off'}
_started = False
_log = print

# ── Дозволені для зміни налаштування: ключ -> валідатор (повертає рядок або кидає ValueError)
_HHMM = re.compile(r'^([01]\d|2[0-3]):[0-5]\d$')


def _v_hhmm(v):
    v = str(v).strip()
    if len(v) == 4 and v[1] == ':':
        v = '0' + v
    if not _HHMM.match(v):
        raise ValueError('HH:MM')
    return v


def _v_bool(v):
    if v in (True, 1, '1', 'true', 'on'):
        return '1'
    if v in (False, 0, '0', 'false', 'off'):
        return '0'
    raise ValueError('0/1')


def _v_int(lo, hi):
    def f(v):
        n = int(float(v))
        if not lo <= n <= hi:
            raise ValueError(f'{lo}..{hi}')
        return str(n)
    return f


def _v_float(lo, hi):
    def f(v):
        x = float(v)
        if not lo <= x <= hi:
            raise ValueError(f'{lo}..{hi}')
        return str(x)
    return f


def _v_choice(*opts):
    def f(v):
        if str(v) not in opts:
            raise ValueError('|'.join(opts))
        return str(v)
    return f


def _v_text(maxlen):
    def f(v):
        s = str(v)
        if len(s) > maxlen:
            raise ValueError(f'max {maxlen}')
        return s
    return f


def _v_pin(v):
    s = str(v).strip()
    if s and not (s.isdigit() and 4 <= len(s) <= 8):
        raise ValueError('4-8 digits or empty')
    return s


def _v_carousel(v):
    if isinstance(v, (list, tuple)):
        v = ','.join(str(x) for x in v)
    s = str(v)
    if not re.match(r'^[\w:\-.,]*$', s) or len(s) > 400:
        raise ValueError('csv of screen ids')
    return s


SETTINGS = {
    'bright_mode':     _v_choice('const', 'daynight', 'schedule'),
    'bright_day':      _v_int(5, 100),
    'bright_night':    _v_int(5, 100),
    'bright_from':     _v_hhmm,
    'bright_to':       _v_hhmm,
    'screen_off':      _v_bool,
    'screen_off_from': _v_hhmm,
    'screen_off_to':   _v_hhmm,
    'wake_sec':        _v_int(5, 3600),
    'slideshow':       _v_bool,
    'slideshow_sec':   _v_int(3, 3600),
    'carousel':        _v_carousel,
    'gauge_auto':      _v_bool,
    'gauge_p_mode':    _v_choice('auto', 'manual'),
    'ptrend_h':        _v_choice('1', '2', '3', '6'),
    'gauge_p_span':    _v_choice('1', '24', '48'),
    'gauge_style':     _v_choice('needle', 'arc'),
    'wx_provider':     _v_choice('om_best', 'om_icon', 'om_ecmwf', 'om_gfs', 'metno'),
    'gauge_p_min':     _v_int(850, 1095),
    'gauge_p_max':     _v_int(855, 1100),
    'pressure_unit':   _v_choice('hPa', 'mmHg', 'inHg'),
    'loc_name':        _v_text(40),
    'lat':             _v_float(-90, 90),
    'lon':             _v_float(-180, 180),
    'altitude_m':      _v_int(-500, 9000),
    'cloud_enabled':   _v_bool,
    'cloud_host':      _v_text(120),
    'cloud_port':      _v_int(1, 65535),
    'cloud_tls':       _v_bool,
    'cloud_user':      _v_text(80),
    'cloud_pass':      _v_text(120),
    'cloud_device_id': _v_text(60),
    'remote_pin':      _v_pin,
    'ble_ctl':         _v_bool,
    'ble_name':        _v_text(20),
    'ext_mac':         _v_text(17),
}
SECRET = {'cloud_pass', 'remote_pin'}
DEFAULTS = {
    'bright_mode': 'const', 'bright_day': '100', 'bright_night': '30',
    'bright_from': '23:00', 'bright_to': '07:00', 'screen_off': '0',
    'screen_off_from': '00:00', 'screen_off_to': '06:00', 'wake_sec': '60',
    'slideshow': '0', 'slideshow_sec': '15', 'gauge_auto': '1', 'gauge_p_mode': 'auto', 'gauge_p_min': '990', 'gauge_p_max': '1030', 'ptrend_h': '3', 'gauge_p_span': '24', 'gauge_style': 'needle', 'wx_provider': 'om_best', 'pressure_unit': 'hPa',
    'cloud_enabled': '0', 'cloud_port': '8883', 'cloud_tls': '1', 'ble_ctl': '1',
    'ble_name': NAME,
}
HISTORY_KEYS = {'temperature', 'humidity', 'pressure', 'co2', 'voc_index', 'nox_index',
                'pm1_0', 'pm2_5', 'pm4_0', 'pm10', 'temp_bmp', 'temp_scd', 'hum_scd'}
SENSOR_KEYS = ('temperature', 'humidity', 'pressure', 'co2', 'voc_index', 'nox_index',
               'pm1_0', 'pm2_5', 'pm4_0', 'pm10', 'aqi')

# outdoor-дані, якщо main.py не має власного зберігання (ext_sensor.py пише сюди теж)
_outdoor = {'data': None, 'ts': 0.0}


def _hook(name, *a, default=None):
    f = _hooks.get(name)
    if f is None:
        return default
    try:
        return f(*a)
    except Exception as e:
        _log(f'remote_api: hook {name} failed: {e}')
        return default


def get_setting(k, default=''):
    if 'get_setting' in _hooks:
        return _hook('get_setting', k, default, default=default)
    return db.get_setting(k, default)


def set_setting(k, v):
    if 'set_setting' in _hooks:
        _hook('set_setting', k, v)
    else:
        db.set_setting(k, v)


def version():
    v = _hook('version')
    if v:
        return str(v)
    try:
        from pathlib import Path
        return (Path(__file__).parent / 'VERSION').read_text().strip()
    except Exception:
        return '?'


def set_outdoor(d):
    """Викликається ext_sensor.py. Передає в main.py, і пам'ятає для state()."""
    _outdoor['data'] = dict(d)
    _outdoor['ts'] = time.time()
    _hook('set_outdoor', dict(d))


def _num(v):
    try:
        x = float(v)
        return round(x, 2) if x != int(x) else int(x)
    except (TypeError, ValueError):
        return None


def state():
    lat = _hook('latest', default={}) or {}
    sensors = {k: _num(lat.get(k)) for k in SENSOR_KEYS if lat.get(k) is not None}
    out = None
    if _outdoor['data'] and time.time() - _outdoor['ts'] < 600:
        out = dict(_outdoor['data'])
        out['age'] = int(time.time() - _outdoor['ts'])
    elif isinstance(lat.get('outdoor'), dict):      # main.py сам тримає свіжі outdoor-дані
        out = dict(lat['outdoor'])
    return {
        'ts': round(lat.get('ts') or time.time(), 1),
        'ver': version(),
        'name': get_setting('ble_name', NAME) or NAME,
        'screen': _hook('get_screen', default=None),
        'display_on': bool(_hook('is_display_on', default=True)),
        'brightness': _hook('get_brightness', default=None),
        'sensors': sensors,
        'outdoor': out,
        'status': dict(STATUS),
    }


def _settings_get(keys=None):
    keys = keys or list(SETTINGS)
    res = {}
    for k in keys:
        if k not in SETTINGS:
            continue
        v = get_setting(k, DEFAULTS.get(k, ''))
        if k in SECRET and v:
            v = '***'
        res[k] = v
    return res


def _settings_set(values):
    applied, rejected = {}, {}
    for k, v in (values or {}).items():
        if k not in SETTINGS:
            rejected[k] = 'unknown'
            continue
        if k in SECRET and v == '***':
            continue  # не змінено в додатку
        try:
            sv = SETTINGS[k](v)
        except (ValueError, TypeError) as e:
            rejected[k] = str(e) or 'bad value'
            continue
        set_setting(k, sv)
        applied[k] = '***' if k in SECRET and sv else sv
    if any(k in ('ble_ctl', 'ble_name') for k in applied):
        try:
            import ble_server
            ble_server.restart()
        except Exception as e:
            _log(f'remote_api: BLE restart failed: {e}')
    if any(k in ('wx_provider', 'lat', 'lon') for k in applied):
        try:
            import net
            net.force_refresh()
        except Exception:
            pass
    if any(k.startswith('cloud_') for k in applied):
        try:
            import cloud_link
            cloud_link.restart()
        except Exception as e:
            _log(f'remote_api: cloud restart failed: {e}')
    return {'applied': applied, 'rejected': rejected}


def _history(key, hours=24, points=120):
    if key not in HISTORY_KEYS:
        raise ValueError('bad key')
    hours = max(0.1, min(float(hours), 24 * 7))
    points = max(10, min(int(points), 500))
    rows = db.query(key, hours)
    if not rows:
        return []
    # усереднення по відрізках часу
    t0 = time.time() - hours * 3600
    step = hours * 3600 / points
    buckets = {}
    for ts, v in rows:
        b = int((ts - t0) // step)
        s = buckets.setdefault(b, [0.0, 0, 0.0])
        s[0] += v; s[1] += 1; s[2] += ts
    return [[round(s[2] / s[1]), round(s[0] / s[1], 2)] for _, s in sorted(buckets.items())]


WRITE_OPS = {'screen', 'display', 'brightness', 'settings_set', 'gauge_reset'}
CAPS = ['screen', 'display', 'brightness', 'settings', 'history', 'subscribe', 'gauge_reset', 'diag', 'status', 'astro']


class Session:
    """Стан одного з'єднання (BLE-клієнт або хмара)."""

    def __init__(self, kind):
        self.kind = kind
        self.authed = False
        self.sub_interval = 0
        self.last_rx = time.time()


def handle(msg, session):
    """msg: dict або bytes/str JSON. Повертає dict-відповідь."""
    if isinstance(msg, (bytes, bytearray)):
        msg = msg.decode('utf-8', 'replace')
    if isinstance(msg, str):
        try:
            msg = json.loads(msg)
        except Exception:
            return {'id': None, 'ok': False, 'err': 'bad_json'}
    if not isinstance(msg, dict):
        return {'id': None, 'ok': False, 'err': 'bad_msg'}
    session.last_rx = time.time()
    mid = msg.get('id')
    op = msg.get('op', '')
    args = msg.get('args') or {}
    try:
        pin = get_setting('remote_pin', '')
        if op in WRITE_OPS and pin and not session.authed and str(msg.get('pin', '')) != pin:
            return {'id': mid, 'ok': False, 'err': 'bad_pin'}
        data = _dispatch(op, args, session, pin)
        return {'id': mid, 'ok': True, 'data': data}
    except KeyError as e:
        return {'id': mid, 'ok': False, 'err': f'missing {e}'}
    except Exception as e:
        return {'id': mid, 'ok': False, 'err': str(e) or type(e).__name__}


def _dispatch(op, a, session, pin):
    if op == 'hello':
        return {'proto': PROTO, 'name': get_setting('ble_name', NAME) or NAME,
                'ver': version(), 'caps': CAPS, 'auth_required': bool(pin), 'status': dict(STATUS)}
    if op == 'auth':
        if pin and str(a.get('pin', '')) != pin:
            raise ValueError('bad_pin')
        session.authed = True
        return {}
    if op == 'ping':
        return {'t': time.time()}
    if op == 'state':
        return state()
    if op == 'screens':
        return {'current': _hook('get_screen'), 'list': _hook('list_screens', default=[]) or []}
    if op == 'screen':
        return {'current': _hook('set_screen', str(a['to']))}
    if op == 'display':
        on = _v_bool(a['on']) == '1'
        _hook('display_on', on)
        return {'on': on}
    if op == 'brightness':
        v = int(_v_int(5, 100)(a['v']))
        _hook('set_brightness', v)
        return {'v': v}
    if op == 'settings_get':
        return _settings_get(a.get('keys'))
    if op == 'settings_set':
        return _settings_set(a.get('values'))
    if op == 'history':
        return {'key': a['key'], 'pts': _history(a['key'], a.get('hours', 24), a.get('points', 120))}
    if op == 'subscribe':
        session.sub_interval = max(2, min(int(a.get('interval', 5)), 60))
        return {'interval': session.sub_interval}
    if op == 'unsubscribe':
        session.sub_interval = 0
        return {}
    if op == 'gauge_reset':
        set_setting('gauge_reset', str(time.time()))
        return {}
    if op == 'astro':
        d = _hook('astro')
        if d is None:
            raise ValueError('astro_unavailable')
        return d
    if op == 'diag':
        import ble_diag
        if a.get('run'):
            ble_diag.selftest()
        return {'ble': ble_diag.report(), 'status': dict(STATUS)}
    raise ValueError('unknown_op')


def start(hooks=None, log=print):
    """Запускає BLE-сервер і хмару у фонових потоках. Безпечно викликати один раз."""
    global _started, _log
    _hooks.update(hooks or {})
    _log = log
    if _started:
        return
    _started = True
    try:    # потік стартує завжди; при ble_ctl=0 просто чекає (стан 'off')
        import ble_server
        ble_server.start(log=log)
    except Exception as e:
        STATUS['ble'] = f'error: {e}'
        log(f'remote_api: BLE not started: {e}')
    try:
        import cloud_link
        cloud_link.start(log=log)
    except ImportError as e:
        STATUS['cloud'] = 'no_lib'
        log(f'remote_api: cloud not started: {e}')
    except Exception as e:
        STATUS['cloud'] = f'error: {e}'
        log(f'remote_api: cloud not started: {e}')
    if get_setting('ext_mac', ''):
        try:
            import ext_sensor
            ext_sensor.start(log=log)
        except Exception as e:
            log(f'remote_api: ext sensor not started: {e}')
