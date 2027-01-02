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
import os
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

# Телефони, що зараз на сервері (retained-топік airstation/<id>/app/<phone_id> з LWT,
# docs/PROTOCOL.md §5.3). Заповнює cloud_link; поки станція не в хмарі — невідомо.
PEERS = {}          # phone_id -> {'name', 'on', 'ble', 'ts'}


def links():
    """Хто з ким з'єднаний — так, як це бачить станція.
    sp: станція↔телефон по Bluetooth; sh: станція↔сервер; ph: телефон↔сервер
    (on | off | unknown — невідомо, бо станція сама не на сервері)."""
    ble = STATUS.get('ble') == 'connected'
    cloud = STATUS.get('cloud') == 'connected'
    phones = [dict(id=k, **{x: v.get(x) for x in ('name', 'ble')})
              for k, v in sorted(PEERS.items()) if v.get('on')] if cloud else []
    return {'sp': 'on' if ble else 'off',
            'sh': 'on' if cloud else 'off',
            'ph': ('on' if phones else 'off') if cloud else 'unknown',
            'phones': phones}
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


def _v_tag_show(v):
    """Поле «Надворі» на станції: outdoor — мітка «Надворі», rotate — усі мітки по черзі, MAC — одна."""
    v = str(v or '').strip()
    if v in ('outdoor', 'rotate'):
        return v
    if re.match(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$', v):
        return v.upper()
    raise ValueError('outdoor | rotate | MAC')


def _v_macs(v):
    if isinstance(v, (list, tuple)):
        v = ','.join(str(x) for x in v)
    lst = [m.strip().upper() for m in str(v).split(',') if m.strip()]
    if len(lst) > 8 or not all(re.match(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$', m) for m in lst):
        raise ValueError('csv of up to 8 MACs')
    return ','.join(lst)


def _v_carousel(v):
    if isinstance(v, (list, tuple)):
        v = ','.join(str(x) for x in v)
    s = str(v)
    if not re.match(r'^[\w:\-.,]*$', s) or len(s) > 400:
        raise ValueError('csv of screen ids')
    return s


PHOTO_SENSOR_KEYS = ('temperature', 'humidity', 'pressure', 'co2', 'voc_index', 'nox_index', 'pm2_5', 'pm10', 'outdoor')


def _v_photo_sensors(v):
    if isinstance(v, (list, tuple)):
        v = ','.join(str(x) for x in v)
    keys = [k for k in str(v).split(',') if k]
    keys = [k.upper().replace('TAG_', 'tag_') if k.lower().startswith('tag_') else k for k in keys]
    bad = [k for k in keys if k not in PHOTO_SENSOR_KEYS and not _TAG_KEY.match(k)]
    if bad:
        raise ValueError('unknown: ' + ','.join(bad))
    return ','.join(dict.fromkeys(keys))


# v7.03: мітка на фоторамці — ключ tag_<MAC без двокрапок>; що з неї показувати — photo_tag_vals
_TAG_KEY = re.compile(r'^tag_[0-9A-F]{12}$')
PHOTO_TAG_VALS = ('temperature', 'feels', 'humidity', 'pressure')


def _v_photo_tag_vals(v):
    if isinstance(v, (list, tuple)):
        v = ','.join(str(x) for x in v)
    keys = [k for k in str(v).split(',') if k]
    bad = [k for k in keys if k not in PHOTO_TAG_VALS]
    if bad:
        raise ValueError('unknown: ' + ','.join(bad))
    return ','.join(k for k in PHOTO_TAG_VALS if k in keys)   # порядок завжди однаковий


# v7.12: «Своя розкладка» фоторамки — віджети на сітці 32×18 (опис полів — у main.py, розділ v7.12)
_PG_KINDS = ('clock', 'date', 'wx', 'val', 'alerts')
_PG_VALS = ('temperature', 'humidity', 'pressure', 'co2', 'voc_index', 'nox_index', 'pm2_5', 'pm10', 'outdoor')


def _v_photo_grid(v):
    import json
    lst = json.loads(v) if isinstance(v, str) and v.strip() else (v if isinstance(v, list) else [])
    if not isinstance(lst, list) or len(lst) > 24:
        raise ValueError('list of up to 24 widgets')
    out = []
    for w in lst:
        if not isinstance(w, dict) or w.get('k') not in _PG_KINDS:
            raise ValueError('k: ' + '|'.join(_PG_KINDS))
        x, y = int(w.get('x', 0)), int(w.get('y', 0))
        if not (0 <= x < 32 and 0 <= y < 18):
            raise ValueError('x 0..31, y 0..17')
        e = {'k': w['k'], 'x': x, 'y': y, 'w': max(1, min(32 - x, int(w.get('w', 4)))),
             'h': max(1, min(18 - y, int(w.get('h', 2))))}
        if w['k'] == 'val':
            val = str(w.get('v', 'temperature'))
            if val.lower().startswith('tag_'):
                val = 'tag_' + val[4:].upper()
            if val not in _PG_VALS and not _TAG_KEY.match(val):
                raise ValueError('v: unknown ' + val)
            e['v'] = val
            if w.get('f') in ('t', 'feels', 'hum', 'p'):
                e['f'] = w['f']
        if w.get('s') in ('auto', 'tag', 'net', 'icon'):
            e['s'] = w['s']
        for key in ('l', 'p'):
            if key in w:
                e[key] = 1 if str(w[key]) in ('1', 'True', 'true') else 0
        if w.get('a') in ('l', 'c', 'r'):
            e['a'] = w['a']
        out.append(e)
    return json.dumps(out, ensure_ascii=False, separators=(',', ':'))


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
    'gauge_style':     _v_choice('scan', 'needle', 'arc'),
    'wx_provider':     _v_choice('om_best', 'om_icon', 'om_ecmwf', 'om_gfs', 'metno'),
    'kp_source':       _v_choice('noaa', 'gfz'),
    'gauge_shape':     _v_choice('auto', 'semi', 'full'),
    'astro_astrology': _v_bool,
    'astro_zodiac':    _v_choice('tropical', 'sidereal'),
    'astro_retro_src': _v_choice('calc', 'table'),
    'astro_aspects':   _v_bool,
    'astro_orb':       _v_choice('4', '6', '8'),
    'gauge_p_min':     _v_int(850, 1095),
    'gauge_p_max':     _v_int(855, 1100),
    'pressure_unit':   lambda v: _v_choice('hpa', 'mmhg', 'inhg')(str(v).lower()),
    'loc_name':        _v_text(40),
    'lat':             _v_float(-90, 90),
    'cal_temperature': _v_float(-20, 20),
    'cal_humidity':    _v_float(-50, 50),
    'cal_pressure':    _v_float(-100, 100),
    'cal_co2':         _v_float(-2000, 2000),
    'cal_voc_index':   _v_float(-200, 200),
    'cal_nox_index':   _v_float(-200, 200),
    'lon':             _v_float(-180, 180),
    'altitude_m':      _v_int(-500, 9000),
    'cloud_enabled':   _v_bool,
    'cloud_host':      _v_text(120),
    'cloud_port':      _v_int(1, 65535),
    'cloud_tls':       _v_bool,
    'cloud_user':      _v_text(80),
    'cloud_pass':      _v_text(120),
    'cloud_device_id': _v_text(60),
    'cloud_web':       _v_text(120),
    'remote_pin':      _v_pin,
    'ble_ctl':         _v_bool,
    'ble_name':        _v_text(20),
    'station_room':    _v_text(24),        # v7.04: у якій кімнаті стоїть станція
    'ext_mac':         _v_text(17),
    'ext_macs':        lambda v: _v_macs(v),
    'tag_show':        lambda v: _v_tag_show(v),
    'tag_rotate_s':    _v_int(3, 120),
    'ext_gap_n':       _v_int(2, 50),
    'ext_lost_n':      _v_int(3, 200),
    # v6.45: усе з меню станції
    'lang':            _v_choice('uk', 'en'),
    'temp_unit':       _v_choice('c', 'f'),
    'pressure_mode':   _v_choice('abs', 'sea'),
    'temp_source':     _v_choice('bmp280', 'scd41', 'aht10'),
    # v7.20: AHT10/AHT20 і MH-Z19C
    'hum_source':      _v_choice('scd41', 'aht10'),
    'co2_source':      _v_choice('scd41', 'mhz19'),
    'uart_port':       _v_choice('auto', 'usb', 'off'),
    'poll_sec':        _v_int(1, 600),
    # v7.02: продувка датчика пилу SPS30
    'pm_clean_days':   _v_int(0, 30),
    'pm_clean_hour':   _v_int(-1, 23),
    'pm_clean_settle': _v_int(10, 600),
    'graph_hours':     _v_choice('1', '3', '6', '12', '24', '48', '72', '168'),
    'screen_id':       _v_text(60),
    'main_graph':      _v_choice('co2', 'voc_index', 'nox_index', 'pm2_5', 'pm10', 'temperature', 'humidity', 'pressure'),
    'main_graph_style': _v_choice('bars', 'line', 'gauge'),
    'metric_style':    _v_choice('bars', 'gradient'),
    # v6.46: вигляд кожного елемента головного екрана (довге натискання на станції)
    'box1_style':      _v_choice('', 'bars', 'line', 'gauge', 'gradient'),
    'box2_style':      _v_choice('', 'bars', 'line', 'gauge', 'gradient'),
    'box3_style':      _v_choice('', 'bars', 'line', 'gauge', 'gradient'),
    'env_t_style':     _v_choice('line', 'bars', 'gauge', 'none'),
    'env_h_style':     _v_choice('line', 'bars', 'gauge', 'none'),
    'env_p_style':     _v_choice('gauge', 'line', 'bars', 'none'),
    'box1':            _v_choice(*'co2 voc_index nox_index eco2 aqi iaq pm2_5 pm10 temperature humidity'.split()),
    'box2':            _v_choice(*'co2 voc_index nox_index eco2 aqi iaq pm2_5 pm10 temperature humidity'.split()),
    'box3':            _v_choice(*'co2 voc_index nox_index eco2 aqi iaq pm2_5 pm10 temperature humidity'.split()),
    'auto_hide':       _v_bool,
    'hide_sec':        _v_int(3, 600),
    'show_header':     _v_bool,
    'show_net_mark':   _v_bool,
    'outdoor_src':     _v_choice('ble', 'co2', 'off'),
    'time_mode':       _v_choice('network', 'manual'),
    'i2c_bus':         _v_int(0, 20),
    # v6.62: фоторамка
    'photo_frame':     _v_bool,
    # v6.65: що показувати після запуску і рівень меню станції
    'start_mode':      _v_choice('station', 'photo'),
    'menu_level':      _v_choice('simple', 'advanced'),
    'ota_after':       _v_choice('restart', 'reboot'),
    # v7.15: простий режим (екрани «Повітря» / «Метеостанція») і нічний годинник
    'simple_mode':     _v_bool,
    'guest_mode':      _v_bool,       # v7.31: релігійна тема
    'night_style':     _v_choice('outline', 'warm'),
    'simple_rot_s':    _v_int(10, 3600),
    'amb_strip':       _v_choice('bars', 'blocks'),
    'night_clock':     _v_bool,
    'night_from':      _v_hhmm,
    'night_to':        _v_hhmm,
    'photo_sec':       _v_int(5, 3600),
    'photo_fit':       _v_choice('auto', 'cover', 'fit'),
    'photo_info_pos':  _v_choice('bl', 'br', 'tl', 'tr'),
    # v6.66
    'photo_sensors':   _v_photo_sensors,
    'photo_tag_vals':  _v_photo_tag_vals,
    'photo_style':     _v_choice('classic', 'mini', 'grid'),
    'photo_grid':      lambda v: _v_photo_grid(v),
    'photo_wx':        _v_bool,
    'photo_layout':    _v_choice('big', 'row', 'col', 'card'),
    'photo_data_pos':  _v_choice('auto', 'bl', 'br', 'tl', 'tr'),
    'photo_alert_style': _v_choice('compact', 'full', 'stack', 'dots'),
    'photo_alert_pos': _v_choice('auto', 'tl', 'tc', 'tr', 'bl', 'bc', 'br'),
    'photo_alerts':    _v_bool,
    'photo_fit_land':  _v_choice('cover', 'fit'),
    'photo_fit_port':  _v_choice('cover', 'fit'),
    'photo_info':      _v_choice('0', '1', '2'),
    'photo_order':     _v_choice('seq', 'shuffle'),
    'photo_fx':        _v_choice('fade', 'none'),
    # v6.76: альбоми і спогади (photo_albums.py)
    'photo_src':       lambda v: __import__('photo_albums').valid_src(v),
    'photo_occasion':  _v_bool,
    'photo_theme_every': _v_int(0, 200),
    'photo_caption':   _v_bool,
    'photo_caption_pos': _v_choice('tl', 'tc', 'tr', 'bl', 'bc', 'br'),
    'photo_clock':     _v_bool,
    'photo_time_fmt':  _v_choice('24', '12'),
    'photo_date_fmt':  _v_choice('full', 'short', 'date', 'off'),
    'photo_clock_size': _v_choice('s', 'm', 'l'),
    'photo_geo':       _v_bool,
    'photo_mem_days':  _v_int(1, 30),
}
# Налаштування, що застосовуються лише після перезапуску програми станції
RESTART_KEYS = {'i2c_bus', 'temp_source', 'poll_sec', 'time_mode'}
SECRET = {'cloud_pass', 'remote_pin'}
DEFAULTS = {
    'bright_mode': 'const', 'bright_day': '100', 'bright_night': '30',
    'bright_from': '23:00', 'bright_to': '07:00', 'screen_off': '0',
    'screen_off_from': '00:00', 'screen_off_to': '06:00', 'wake_sec': '60',
    'slideshow': '0', 'slideshow_sec': '15', 'gauge_auto': '1', 'gauge_p_mode': 'auto', 'gauge_p_min': '990', 'gauge_p_max': '1030', 'ptrend_h': '3', 'gauge_p_span': '24', 'gauge_style': 'scan', 'wx_provider': 'om_best', 'kp_source': 'noaa', 'gauge_shape': 'auto', 'cal_temperature': '0', 'cal_humidity': '0', 'cal_pressure': '0', 'cal_co2': '0', 'cal_voc_index': '0', 'cal_nox_index': '0', 'astro_astrology': '0', 'astro_zodiac': 'tropical', 'astro_retro_src': 'calc', 'astro_aspects': '1', 'astro_orb': '6', 'pressure_unit': 'hpa',
    'cloud_enabled': '0', 'cloud_port': '8883', 'cloud_tls': '1', 'ble_ctl': '1',
    'ble_name': NAME, 'lang': 'uk', 'temp_unit': 'c', 'pressure_mode': 'abs', 'temp_source': 'bmp280',
    'hum_source': 'scd41', 'co2_source': 'scd41', 'uart_port': 'auto',
    'pm_clean_days': '7', 'pm_clean_hour': '3', 'pm_clean_settle': '60',
    'poll_sec': '5', 'graph_hours': '24', 'screen_id': 'air', 'main_graph': 'co2', 'main_graph_style': 'bars',
    'metric_style': 'bars', 'box1_style': '', 'box2_style': '', 'box3_style': '',
    'env_t_style': 'line', 'env_h_style': 'line', 'env_p_style': 'gauge', 'box1': 'co2', 'box2': 'voc_index', 'box3': 'nox_index', 'auto_hide': '1',
    'hide_sec': '10', 'show_header': '1', 'show_net_mark': '1', 'outdoor_src': 'ble', 'time_mode': 'network',
    'start_mode': 'station', 'menu_level': 'simple', 'ota_after': 'restart', 'photo_frame': '0', 'photo_sec': '20', 'photo_fit': 'auto', 'photo_info_pos': 'bl', 'photo_info': '1', 'photo_sensors': 'temperature,humidity,co2', 'photo_tag_vals': 'temperature,feels', 'photo_style': 'classic', 'photo_wx': '1', 'photo_layout': 'big', 'photo_alerts': '1', 'photo_data_pos': 'auto', 'photo_alert_style': 'compact', 'photo_alert_pos': 'auto', 'photo_fit_land': 'cover', 'photo_fit_port': 'fit', 'photo_order': 'seq', 'photo_fx': 'fade',
    'photo_src': 'all', 'photo_occasion': '1', 'photo_theme_every': '20', 'photo_caption': '1', 'photo_caption_pos': 'tc', 'photo_clock': '1', 'photo_time_fmt': '24', 'photo_date_fmt': 'full', 'photo_clock_size': 'm', 'photo_geo': '1', 'photo_mem_days': '1',
    'station_room': '', 'simple_mode': '0', 'guest_mode': '0', 'simple_rot_s': '30', 'amb_strip': 'bars', 'night_clock': '1', 'night_style': 'outline', 'night_from': '22:30',
    'night_to': '06:30',
    'i2c_bus': '1', 'altitude_m': '520', 'loc_name': 'Munich, Bavaria', 'lat': '48.14', 'lon': '11.68',
}
# v6.69: власний сервер на Synology (server/docker-compose.nas.yml). Записуються в налаштування
# один раз, лише якщо поле ще порожнє; пароль і «увімкнути хмару» користувач задає сам.
CLOUD_SEED = {'cloud_host': 'https://akustik.synology.me:567',
              'cloud_user': 'airstation-pi5', 'cloud_device_id': 'airstation-pi5'}


def _seed_cloud():
    try:
        for k, v in CLOUD_SEED.items():
            if not get_setting(k, ''):
                set_setting(k, v)
                _log(f'remote_api: {k} = {v} (default server)')
    except Exception as e:
        _log(f'remote_api: cloud seed failed: {e}')


HISTORY_KEYS = {'temperature', 'humidity', 'pressure', 'co2', 'voc_index', 'nox_index',
                'pm1_0', 'pm2_5', 'pm4_0', 'pm10', 'temp_bmp', 'temp_scd', 'hum_scd',
                'temp_aht', 'hum_aht', 'co2_scd', 'co2_mhz'}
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


def clear_outdoor():
    """Мітку «Надворі» перенесли в кімнату (v7.16): забути її дані «надворі»."""
    _outdoor.update(data=None, ts=0.0)
    _hook('clear_outdoor')


def _num(v):
    try:
        x = float(v)
        return round(x, 2) if x != int(x) else int(x)
    except (TypeError, ValueError):
        return None


def _ext_summary():
    """Прив'язані зовнішні датчики (PROTOCOL.md §7) або None, якщо їх немає."""
    if not (get_setting('ext_mac', '') or get_setting('ext_macs', '')):
        return None
    try:
        import ext_sensor
        return ext_sensor.summary()
    except Exception:
        return None


def state():
    lat = _hook('latest', default={}) or {}
    sensors = {k: _num(lat.get(k)) for k in SENSOR_KEYS if lat.get(k) is not None}
    pm_clean = None
    try:                                            # v7.02: продувка SPS30 — PM не надсилати
        import sensors as _sens
        pm_clean = _sens.pm_clean_state()
    except Exception:
        pass
    if pm_clean:
        for k in ('pm1_0', 'pm2_5', 'pm4_0', 'pm10', 'aqi'):
            sensors.pop(k, None)
    out = None
    if _outdoor['data'] and time.time() - _outdoor['ts'] < 600:
        out = dict(_outdoor['data'])
        out['age'] = int(time.time() - _outdoor['ts'])
        try:                                        # v7.01: чи станція зараз чує мітку «Надворі»
            import ext_sensor
            mac = (get_setting('ext_mac', '') or '').upper()
            if mac:
                ln = ext_sensor.link(mac)
                out['link'], out['last'] = ln['link'], ln['last']
        except Exception:
            pass
    elif isinstance(lat.get('outdoor'), dict):      # main.py сам тримає свіжі outdoor-дані
        out = dict(lat['outdoor'])
    return {
        'ts': round(lat.get('ts') or time.time(), 1),
        'ver': version(),
        'name': get_setting('ble_name', NAME) or NAME,
        'room': ' '.join((get_setting('station_room', '') or '').split())[:24],   # v7.04
        'screen': _hook('get_screen', default=None),
        'display_on': bool(_hook('is_display_on', default=True)),
        'brightness': _hook('get_brightness', default=None),
        'sensors': sensors,
        'pm_clean': pm_clean,
        'outdoor': out,
        'ext': _ext_summary(),
        'status': dict(STATUS),
        'links': links(),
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
    if 'ext_mac' in applied or 'ext_macs' in applied:
        try:
            import ext_sensor
            ext_sensor.reload_macs()
            if applied.get('ext_mac') or applied.get('ext_macs'):
                ext_sensor.start(log=_log)
        except Exception as e:
            _log(f'remote_api: ext sensor not started: {e}')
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
    rows = db.query_cal(key, hours)       # v6.84: з корекцією cal_<key>, як на головній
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


# ── v6.45: опис усіх налаштувань для додатка (рендериться універсально) ──────
_SENS = [['co2', 'CO₂'], ['voc_index', 'VOC'], ['nox_index', 'NOx'], ['eco2', 'eCO₂'], ['aqi', 'AQI'],
         ['iaq', 'IAQ'], ['pm2_5', 'PM2.5'], ['pm10', 'PM10'], ['temperature', 'Температура'], ['humidity', 'Вологість']]
_BOXSTY = [['', 'як у Вигляді'], ['bars', 'Гістограма'], ['line', 'Графік'], ['gauge', 'Стрілка'], ['gradient', 'Шкала-градієнт']]
_ENVSTY = [['line', 'Графік'], ['bars', 'Гістограма'], ['gauge', 'Стрілка'], ['none', 'Лише число']]


def _S(key, group, title, typ, **kw):
    d = {'key': key, 'group': group, 'title': title, 'type': typ}
    d.update(kw)
    return d


SCHEMA = [
    # Головні
    # v7.24: простий режим — у групі «Екран», щоб його було видно там, де перемикають екран (вебпанель, пульт)
    _S('simple_mode', 'Екран', 'Простий режим', 'bool',
       hint='Екрани «Повітря» і «Метеостанція» по черзі, вночі — нічний годинник'),
    _S('guest_mode', 'Екран', 'Релігійна тема', 'bool',
       hint='Картини й біблійні вірші на пергаменті. Після вимкнення станція повертається до звичного вигляду'),
    _S('simple_rot_s', 'Екран', 'Простий режим: змінювати екран кожні', 'int', min=10, max=3600, step=5, unit='с'),
    _S('amb_strip', 'Екран', 'Простий режим: якість повітря за добу', 'choice',
       options=[['bars', 'Стовпчики'], ['blocks', 'Квадратики']]),
    _S('night_clock', 'Екран', 'Нічний годинник (у простому режимі)', 'bool'),
    _S('night_from', 'Екран', 'Нічний годинник з', 'time'),
    _S('night_to', 'Екран', 'Нічний годинник до', 'time'),
    _S('night_style', 'Екран', 'Нічний годинник: вигляд', 'choice',
       options=[['outline', 'Сині цифри контуром'], ['warm', 'Тонкі теплі цифри']]),
    _S('start_mode', 'Головні', 'Після запуску показувати', 'choice', options=[['station', 'Станцію'], ['photo', 'Фоторамку']]),
    _S('station_room', 'Головні', 'Кімната, де стоїть станція', 'text', max=24,
       hint='Вітальня, Спальня, Кухня… Порожньо — не задано. Мітки в тій самій кімнаті доповнюють станцію'),
    _S('lang', 'Головні', 'Мова', 'choice', options=[['uk', 'Українська'], ['en', 'English']]),
    _S('temp_unit', 'Головні', 'Одиниці температури', 'choice', options=[['c', '°C'], ['f', '°F']]),
    _S('pressure_unit', 'Головні', 'Одиниці тиску', 'choice', options=[['hpa', 'hPa'], ['mmhg', 'мм рт. ст.'], ['inhg', 'inHg']]),
    _S('pressure_mode', 'Головні', 'Тиск', 'choice', options=[['abs', 'абсолютний (станція)'], ['sea', 'приведений до рівня моря']]),
    _S('altitude_m', 'Головні', 'Висота над рівнем моря', 'int', min=-500, max=9000, step=10, unit='м'),
    _S('graph_hours', 'Головні', 'Період графіків', 'choice',
       options=[[x, x + ' год'] for x in ('1', '3', '6', '12', '24', '48', '72', '168')]),
    # Вигляд
    _S('screen_id', 'Вигляд', 'Екран за замовчуванням', 'screen'),
    _S('gauge_style', 'Вигляд', 'Вигляд шкал', 'choice', options=[['scan', 'Скан (RadiaCode, подвійна шкала)'], ['needle', 'Стрілка'], ['arc', 'Дуга']]),
    _S('main_graph', 'Вигляд', 'Великий графік на головному', 'choice', options=_SENS[:3] + _SENS[6:8] + [['temperature', 'Температура'], ['humidity', 'Вологість'], ['pressure', 'Тиск']]),
    _S('main_graph_style', 'Вигляд', 'Стиль графіка на головному', 'choice', options=[['bars', 'Гістограма'], ['line', 'Графік'], ['gauge', 'Стрілка (RadiaCode)']]),
    _S('gauge_shape', 'Вигляд', 'Форма великої стрілкової шкали', 'choice', options=[['auto', 'Авто (півкруг у широкій картці)'], ['semi', 'Півкруг 180°'], ['full', 'Коло 270°']]),
    _S('metric_style', 'Вигляд', 'CO₂/VOC/NOx у боксах', 'choice', options=[['bars', 'Стовпчики'], ['gradient', 'Градієнт-шкала']]),
    _S('box1', 'Вигляд', 'Бокс 1', 'choice', options=_SENS),
    _S('box2', 'Вигляд', 'Бокс 2', 'choice', options=_SENS),
    _S('box3', 'Вигляд', 'Бокс 3', 'choice', options=_SENS),
    _S('box1_style', 'Вигляд', 'Бокс 1: вигляд', 'choice', options=_BOXSTY),
    _S('box2_style', 'Вигляд', 'Бокс 2: вигляд', 'choice', options=_BOXSTY),
    _S('box3_style', 'Вигляд', 'Бокс 3: вигляд', 'choice', options=_BOXSTY),
    _S('env_t_style', 'Вигляд', 'Температура: вигляд', 'choice', options=_ENVSTY),
    _S('env_h_style', 'Вигляд', 'Вологість: вигляд', 'choice', options=_ENVSTY),
    _S('env_p_style', 'Вигляд', 'Тиск: вигляд', 'choice', options=_ENVSTY),
    _S('auto_hide', 'Вигляд', 'Автоприховування панелі', 'bool'),
    _S('hide_sec', 'Вигляд', 'Сховати панель через', 'int', min=3, max=600, step=1, unit='с'),
    _S('show_header', 'Вигляд', 'Верхній напис', 'bool'),
    _S('show_net_mark', 'Вигляд', 'Позначати дані з інтернету', 'bool'),
    _S('slideshow', 'Вигляд', 'Автопрокрутка екранів', 'bool'),
    _S('slideshow_sec', 'Вигляд', 'Інтервал автопрокрутки', 'int', min=3, max=3600, step=1, unit='с'),
    _S('carousel', 'Вигляд', 'Екрани в автопрокрутці', 'screens', hint='id екранів через кому в потрібному порядку; порожньо = усі'),
    # Барометр і шкали
    _S('gauge_p_mode', 'Барометр', 'Шкала барометра', 'choice', options=[['auto', 'Авто'], ['manual', 'Вручну']]),
    _S('gauge_p_min', 'Барометр', 'Мінімум шкали', 'int', min=850, max=1095, step=5, unit='hPa', hint='лише «Вручну»'),
    _S('gauge_p_max', 'Барометр', 'Максимум шкали', 'int', min=855, max=1100, step=5, unit='hPa', hint='лише «Вручну»'),
    _S('gauge_p_span', 'Барометр', 'Внутрішня дуга: хід тиску за', 'choice', options=[['1', '1 год'], ['24', 'доба'], ['48', '2 доби']]),
    _S('ptrend_h', 'Барометр', 'Стовпчик гістограми тиску', 'choice', options=[[x, x + ' год'] for x in ('1', '2', '3', '6')]),
    _S('gauge_auto', 'Барометр', 'Шкали температури й вологості', 'choice', options=[['1', 'Авто'], ['0', 'Фіксовані']]),
    _S('gauge_reset', 'Барометр', 'Скинути пам\'ять мін/макс шкал', 'action', confirm=True),
    # Екран
    _S('bright_mode', 'Екран', 'Режим яскравості', 'choice', options=[['const', 'Постійна'], ['daynight', 'День/ніч'], ['schedule', 'За розкладом']]),
    _S('bright_day', 'Екран', 'Яскравість (вдень)', 'int', min=5, max=100, step=5, unit='%'),
    _S('bright_night', 'Екран', 'Яскравість (вночі)', 'int', min=5, max=100, step=5, unit='%'),
    _S('bright_from', 'Екран', 'Ніч з', 'time'),
    _S('bright_to', 'Екран', 'Ніч до', 'time'),
    _S('screen_off', 'Екран', 'Вимикати екран за розкладом', 'bool'),
    _S('screen_off_from', 'Екран', 'Вимкнути о', 'time'),
    _S('screen_off_to', 'Екран', 'Увімкнути о', 'time'),
    _S('wake_sec', 'Екран', 'Дотик будить на', 'int', min=5, max=3600, step=5, unit='с'),
    # Фоторамка (v6.62)
    _S('photo_frame', 'Фоторамка', 'Режим фоторамки (лише фото)', 'bool'),
    _S('photo_sec', 'Фоторамка', 'Змінювати фото кожні', 'int', min=5, max=3600, step=5, unit='с'),
    _S('photo_fit', 'Фоторамка', 'Розміщення фото', 'choice', options=[['auto', 'Окремо для горизонтальних і вертикальних'], ['cover', 'Усі — на весь екран (обрізати краї)'], ['fit', 'Усі — повністю (розмитий фон)']]),
    _S('photo_fit_land', 'Фоторамка', 'Горизонтальні фото', 'choice', options=[['cover', 'На весь екран'], ['fit', 'Повністю']], hint='коли розміщення «окремо»'),
    _S('photo_fit_port', 'Фоторамка', 'Вертикальні фото', 'choice', options=[['fit', 'Повністю'], ['cover', 'На весь екран (сильно обріже)']], hint='коли розміщення «окремо»'),
    _S('photo_info', 'Фоторамка', 'Поверх фото', 'choice', options=[['0', 'Нічого'], ['1', 'Годинник'], ['2', 'Годинник + датчики']]),
    _S('photo_sensors', 'Фоторамка', 'Які дані показувати', 'csv', hint='temperature, humidity, pressure, co2, voc_index, nox_index, pm2_5, pm10, outdoor, tag_<MAC>'),
    _S('photo_style', 'Фоторамка', 'Стиль написів', 'choice', options=[['classic', 'Звичайний'], ['mini', 'Фоторамка: великий годинник, під ним дата й погода'], ['grid', 'Своя розкладка (розставляється в додатку)']]),
    _S('photo_tag_vals', 'Фоторамка', 'Мітки на рамці показують', 'csv', hint='temperature, feels (відчувається як, лише надворі), humidity, pressure'),
    _S('photo_wx', 'Фоторамка', 'Погода з інтернету', 'bool'),
    _S('photo_layout', 'Фоторамка', 'Компоновка даних', 'choice', options=[['big', 'Температура велика, решта дрібно'], ['row', 'Усе в один рядок'], ['col', 'Стовпчиком'], ['card', 'Стовпчиком на панелі']]),
    _S('photo_data_pos', 'Фоторамка', 'Де дані сенсорів', 'choice', options=[['auto', 'Авто (навпроти годинника)'], ['bl', 'Знизу ліворуч'], ['br', 'Знизу праворуч'], ['tl', 'Вгорі ліворуч'], ['tr', 'Вгорі праворуч']]),
    _S('photo_alerts', 'Фоторамка', 'Попередження, коли показник не в нормі', 'bool'),
    _S('photo_alert_style', 'Фоторамка', 'Вигляд попереджень', 'choice', options=[['compact', 'Коротко, в рядок'], ['full', 'В рядок з порадою'], ['stack', 'Стовпчиком з порадою'], ['dots', 'Крапки без фону']]),
    _S('photo_alert_pos', 'Фоторамка', 'Де попередження', 'choice', options=[['auto', 'Авто (протилежний край)'], ['tl', 'Вгорі ліворуч'], ['tc', 'Вгорі по центру'], ['tr', 'Вгорі праворуч'], ['bl', 'Знизу ліворуч'], ['bc', 'Знизу по центру'], ['br', 'Знизу праворуч']]),
    _S('photo_info_pos', 'Фоторамка', 'Де годинник і дата', 'choice', options=[['bl', 'Знизу ліворуч'], ['br', 'Знизу праворуч'], ['tl', 'Вгорі ліворуч'], ['tr', 'Вгорі праворуч']], hint='датчики — у протилежному куті'),
    _S('photo_order', 'Фоторамка', 'Порядок', 'choice', options=[['seq', 'По черзі'], ['shuffle', 'Випадково']]),
    _S('photo_fx', 'Фоторамка', 'Перехід', 'choice', options=[['fade', 'Плавний'], ['none', 'Миттєвий']]),
    # v6.76: альбоми і спогади
    _S('photo_occasion', 'Фоторамка', 'Особливі дні й свята — показувати їхню підбірку', 'bool',
       hint='у день дати (і напередодні) рамка крутить лише цю підбірку'),
    _S('photo_theme_every', 'Фоторамка', 'Вставляти фото тем кожні', 'int', min=0, max=200, step=5, unit='фото',
       hint='0 = не вставляти'),
    _S('photo_mem_days', 'Фоторамка', 'Нова добірка «Спогади дня» кожні', 'choice',
       options=[['1', 'день'], ['2', '2 дні'], ['3', '3 дні'], ['7', 'тиждень'], ['14', '2 тижні'], ['30', 'місяць']]),
    _S('photo_caption', 'Фоторамка', 'Підписи на фото (тема спогаду, дата й місце)', 'bool',
       hint='вимкнено — на фото нічого, крім вибраного годинника й даних'),
    _S('photo_caption_pos', 'Фоторамка', 'Де підпис фото (тема, дата, місце)', 'choice', options=[['tl', 'Вгорі ліворуч'], ['tc', 'Вгорі по центру'], ['tr', 'Вгорі праворуч'], ['bl', 'Знизу ліворуч'], ['bc', 'Знизу по центру'], ['br', 'Знизу праворуч']]),
    _S('photo_clock', 'Фоторамка', 'Годинник на фото', 'bool'),
    _S('photo_time_fmt', 'Фоторамка', 'Формат часу', 'choice', options=[['24', '24 години (14:05)'], ['12', '12 годин (2:05)']]),
    _S('photo_date_fmt', 'Фоторамка', 'Формат дати', 'choice', options=[['full', 'Середа, 16.12.2026'], ['short', 'Ср, 16.12'], ['date', '16.12.2026'], ['off', 'Без дати']]),
    _S('photo_clock_size', 'Фоторамка', 'Розмір годинника', 'choice', options=[['s', 'Малий'], ['m', 'Середній'], ['l', 'Великий']]),
    _S('photo_geo', 'Фоторамка', 'Назви місць за GPS (OpenStreetMap)', 'bool',
       hint='координати центру поїздки надсилаються на nominatim.openstreetmap.org'),
    # Корекція датчиків (v6.84): зсув додається до показів, графіків та історії в додатку
    _S('cal_temperature', 'Корекція датчиків', 'Температура', 'float', min=-20, max=20, step=0.1, unit='°C', hint='+ якщо датчик занижує, − якщо завищує'),
    _S('cal_humidity', 'Корекція датчиків', 'Вологість', 'float', min=-50, max=50, step=1, unit='%'),
    _S('cal_pressure', 'Корекція датчиків', 'Тиск', 'float', min=-100, max=100, step=0.1, unit='hPa'),
    _S('cal_co2', 'Корекція датчиків', 'CO₂', 'float', min=-2000, max=2000, step=5, unit='ppm'),
    _S('cal_voc_index', 'Корекція датчиків', 'VOC індекс', 'float', min=-200, max=200, step=1),
    _S('cal_nox_index', 'Корекція датчиків', 'NOx індекс', 'float', min=-200, max=200, step=1),
    # Астро (v6.82)
    _S('kp_source', 'Астро', 'Джерело Kp (магнітні бурі)', 'choice', options=[['noaa', 'NOAA SWPC (США) — Kp + прогноз на 3 дні'], ['gfz', 'GFZ Потсдам — офіційний Kp (прогноз — NOAA)']]),
    _S('astro_astrology', 'Астро', 'Астрологія (знаки, асцендент, аспекти, тлумачення)', 'bool', hint='типово вимкнено: лише астрономія — планети, сузір\'я, Місяць, Kp'),
    _S('astro_zodiac', 'Астро', 'Зодіак', 'choice', options=[['tropical', 'Тропічний (західна астрологія)'], ['sidereal', 'Сидеричний (ведичний, Лахірі)']]),
    _S('astro_retro_src', 'Астро', 'Ретрогради', 'choice', options=[['calc', 'Розрахунок на станції (будь-який рік)'], ['table', 'Таблиця 2026']]),
    _S('astro_aspects', 'Астро', 'Аспекти між планетами', 'bool'),
    _S('astro_orb', 'Астро', 'Орбіс аспектів', 'choice', options=[['4', '4° (лише точні)'], ['6', '6°'], ['8', '8° (більше аспектів)']]),
    # Погода і місце
    _S('wx_provider', 'Погода', 'Джерело прогнозу', 'choice',
       options=[['om_best', 'Open-Meteo (авто)'], ['om_icon', 'DWD ICON'], ['om_ecmwf', 'ECMWF IFS'],
                ['om_gfs', 'NOAA GFS'], ['metno', 'MET Norway']]),
    _S('loc_name', 'Погода', 'Назва місця', 'text', max=40),
    _S('lat', 'Погода', 'Широта', 'float', min=-90, max=90, step=0.01),
    _S('lon', 'Погода', 'Довгота', 'float', min=-180, max=180, step=0.01),
    _S('outdoor_src', 'Погода', 'Картка «Надворі»', 'choice',
       options=[['ble', 'BLE-датчик (або інтернет)'], ['co2', 'CO₂'], ['off', 'Вимкнено']]),
    _S('wx_refresh', 'Погода', 'Оновити погоду зараз', 'action'),
    # Сенсори
    _S('temp_source', 'Сенсори', 'Джерело температури', 'choice', options=[['bmp280', 'BMP280'], ['scd41', 'SCD41'], ['aht10', 'AHT10']], restart=True),
    _S('hum_source', 'Сенсори', 'Джерело вологості', 'choice', options=[['scd41', 'SCD41'], ['aht10', 'AHT10']],
       hint='якщо вибраний датчик мовчить понад хвилину, станція бере інший'),
    _S('co2_source', 'Сенсори', 'Джерело CO₂', 'choice', options=[['scd41', 'SCD41'], ['mhz19', 'MH-Z19C']],
       hint='якщо вибраний датчик мовчить понад хвилину, станція бере інший'),
    _S('uart_port', 'Сенсори', 'MH-Z19C: де шукати', 'choice',
       options=[['auto', 'GPIO14/15'], ['usb', 'USB-UART адаптер'], ['off', 'Не шукати']]),
    _S('sens_scan', 'Сенсори', 'Шукати AHT10 і MH-Z19C зараз', 'action'),
    _S('uart_enable', 'Сенсори', 'Увімкнути UART на GPIO', 'action', confirm=True,
       hint='потрібно один раз для MH-Z19C; діє після перезавантаження Raspberry Pi'),
    _S('poll_sec', 'Сенсори', 'Опитування сенсорів', 'int', min=1, max=600, step=1, unit='с', restart=True),
    _S('i2c_bus', 'Сенсори', 'Шина I2C', 'int', min=0, max=20, step=1, restart=True),
    _S('time_mode', 'Сенсори', 'Час', 'choice', options=[['network', 'З мережі'], ['manual', 'Вручну']], restart=True),
    _S('pm_clean_days', 'Сенсори', 'Продувка датчика пилу: кожні', 'int', min=0, max=30, step=1, unit='діб',
       hint='SPS30 продуває вентилятор ~10 с; 0 = лише вручну'),
    _S('pm_clean_hour', 'Сенсори', 'Продувка: о котрій годині', 'int', min=-1, max=23, step=1, unit='год',
       hint='-1 = будь-коли'),
    _S('pm_clean_settle', 'Сенсори', 'Продувка: стабілізація після', 'int', min=10, max=600, step=10, unit='с',
       hint='Виміри пилу під час продувки і стабілізації не зберігаються, не надсилаються і не дають тривог'),
    _S('pm_clean', 'Сенсори', 'Продути датчик пилу зараз', 'action', confirm=True),
    # Bluetooth
    _S('ble_ctl', 'Bluetooth', 'Bluetooth на станції', 'bool'),
    _S('ble_name', 'Bluetooth', 'Ім\'я в ефірі', 'text', max=20),
    _S('remote_pin', 'Bluetooth', 'PIN для керування', 'secret', hint='Лише для Bluetooth. 4–8 цифр; порожньо = без PIN (типово)'),
    _S('ext_mac', 'Bluetooth', 'MAC зовнішнього датчика «Надворі»', 'text', max=17, hint='AA:BB:CC:DD:EE:FF'),
    _S('ext_macs', 'Bluetooth', 'Інші прив\'язані датчики (MAC через кому)', 'text', max=160),
    _S('tag_show', 'Bluetooth', 'Картка «Надворі» на станції: яку мітку показувати', 'text', max=17,
       hint='outdoor — мітку «Надворі», rotate — усі мітки по черзі, або MAC однієї мітки'),
    _S('tag_rotate_s', 'Bluetooth', 'Мітки по черзі: кожні', 'int', min=3, max=120, step=1, unit='с'),
    _S('ext_gap_n', 'Bluetooth', 'Мітка: «пропуски» після', 'int', min=2, max=50, step=1, unit='пакетів',
       hint='Скільки пакетів поспіль станція не почула, щоб показати жовту позначку'),
    _S('ext_lost_n', 'Bluetooth', 'Мітка: «немає зв\'язку» після', 'int', min=3, max=200, step=1, unit='пакетів',
       hint='Після стількох пропущених пакетів дані мітки вважаються застарілими'),
    _S('ble_test', 'Bluetooth', 'Самоперевірка BLE', 'action'),
    _S('ble_fix', 'Bluetooth', 'Виправити BLE автоматично', 'action', confirm=True),
    _S('ble_restart', 'Bluetooth', 'Перезапустити BLE', 'action', confirm=True),
    # Хмара
    _S('cloud_enabled', 'Хмара', 'Хмара (MQTT)', 'bool'),
    _S('cloud_host', 'Хмара', 'Сервер', 'text', max=120,
       hint='https://ваш-домен (свій сервер за проксі) або ім\'я/IP брокера MQTT'),
    _S('cloud_port', 'Хмара', 'Порт', 'int', min=1, max=65535, step=1),
    _S('cloud_tls', 'Хмара', 'TLS', 'bool'),
    _S('cloud_user', 'Хмара', 'Користувач', 'text', max=80),
    _S('cloud_pass', 'Хмара', 'Пароль', 'secret'),
    _S('cloud_device_id', 'Хмара', 'ID пристрою', 'text', max=60, hint='порожньо = airstation-<hostname>'),
    _S('cloud_web', 'Хмара', 'Адреса веб-сервера (фото)', 'text', max=120,
       hint='порожньо = з поля «Сервер»; напр. http://192.168.1.10:8080'),
    # Система
    _S('menu_level', 'Система', 'Меню на станції', 'choice', options=[['simple', 'Просте'], ['advanced', 'Розширене']]),
    _S('ota_check', 'Система', 'Перевірити оновлення станції', 'action'),
    _S('ota_apply', 'Система', 'Оновити станцію', 'action', confirm=True,
       hint='після оновлення програма сама перезапуститься за кілька секунд'),
    _S('ota_after', 'Система', 'Після оновлення', 'choice',
       options=[['restart', 'Перезапустити програму (швидко)'], ['reboot', 'Перезавантажити Raspberry Pi']]),
    _S('restart', 'Система', 'Перезапустити програму станції', 'action', confirm=True),
    _S('reboot', 'Система', 'Перезавантажити Raspberry Pi', 'action', confirm=True),
]
ACTIONS = {d['key'] for d in SCHEMA if d['type'] == 'action'}


# v6.65: «просте» меню (додаток і станція) — основне для користувача; решта — «розширене»
SIMPLE_KEYS = {
    'simple_mode', 'guest_mode', 'simple_rot_s', 'amb_strip', 'night_clock', 'night_style', 'night_from', 'night_to',
    'start_mode', 'station_room', 'lang', 'temp_unit', 'pressure_unit', 'loc_name', 'gauge_style', 'main_graph',
    'slideshow', 'slideshow_sec', 'carousel', 'bright_mode', 'bright_day', 'bright_night', 'bright_from',
    'bright_to', 'screen_off', 'screen_off_from', 'screen_off_to', 'photo_frame', 'photo_sec', 'photo_info', 'photo_info_pos', 'photo_sensors', 'photo_tag_vals', 'photo_style', 'photo_grid', 'photo_wx', 'photo_layout',
    'photo_data_pos', 'photo_alerts', 'photo_alert_style', 'photo_alert_pos', 'photo_caption', 'photo_caption_pos',
    'photo_clock', 'photo_time_fmt', 'photo_date_fmt', 'photo_clock_size',
    'kp_source', 'astro_astrology',
    'ble_name', 'remote_pin', 'wx_refresh', 'ota_check', 'ota_apply', 'ota_after', 'restart', 'menu_level',
}


def settings_schema():
    out = []
    for d in SCHEMA:
        e = dict(d)
        e['level'] = 'simple' if e['key'] in SIMPLE_KEYS else 'advanced'
        if e['type'] != 'action':
            if e['key'] not in SETTINGS:
                continue
            e['restart'] = e.get('restart', e['key'] in RESTART_KEYS)
            v = get_setting(e['key'], DEFAULTS.get(e['key'], ''))
            e['value'] = '***' if e['key'] in SECRET and v else v
        if e['type'] == 'screen':
            e['type'] = 'choice'
            e['options'] = [[x, x] for x in (_hook('list_screens', default=[]) or [])]
        elif e['type'] == 'screens':      # v6.59: carousel — список екранів з назвами
            e['options'] = [[x['id'], x['name']] for x in (_hook('screens_all', default=[]) or [])]
        out.append(e)
    return out


WRITE_OPS = {'screen', 'display', 'brightness', 'settings_set', 'gauge_reset', 'action',
             'photo_begin', 'photo_chunk', 'photo_end', 'photo_delete', 'photo_show', 'photo_fetch', 'photo_meta',
             'photo_album', 'photo_source', 'photo_info', 'wifi_connect', 'wifi_forget', 'touch',
             'ext_write', 'ext_cmd', 'ext_bind', 'ext_unbind', 'ext_ota', 'ext_meta'}
CAPS = ['screen', 'display', 'brightness', 'settings', 'history', 'subscribe', 'gauge_reset', 'diag', 'status', 'astro', 'settings_schema', 'action', 'screen_shot', 'screens_all', 'photo', 'wifi', 'albums', 'touch', 'ext_sensor', 'sensors']


class Session:
    """Стан одного з'єднання (BLE-клієнт або хмара)."""

    def __init__(self, kind):
        self.kind = kind
        # v6.72: хмара (MQTT) — логін уже перевірив брокер (ACL), тож PIN там не питаємо.
        # remote_pin діє лише на BLE; типово порожній = без PIN.
        self.authed = (kind == 'cloud')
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
        return {'current': _hook('get_screen'), 'list': _hook('list_screens', default=[]) or [],
                'all': _hook('screens_all', default=[]) or []}
    if op == 'wifi_status':
        import wifi_ctl
        return wifi_ctl.status()
    if op == 'wifi_scan':
        import wifi_ctl
        return {'nets': wifi_ctl.scan()[:int(a.get('max', 25))]}
    if op == 'wifi_connect':
        import wifi_ctl
        return wifi_ctl.connect(a['ssid'], str(a.get('pass', '') or ''), bool(a.get('hidden')))
    if op == 'wifi_forget':
        import wifi_ctl
        return wifi_ctl.forget(a['ssid'])
    if op == 'screen_shot':
        w = max(80, min(int(a.get('w', 320)), 640))
        res = _hook('screen_shot', a.get('id'), w)
        if not res:
            raise ValueError('screen_shot_failed')
        return res
    if op == 'touch':
        # v6.85: дотик з веб-панелі (x, y — частки кадру 0..1)
        kind = str(a.get('kind', 'tap'))
        if kind not in ('tap', 'hold', 'swipe'):
            raise ValueError('bad_kind')
        r = _hook('touch', a['x'], a['y'], kind, a.get('x2'), a.get('y2'))
        if r is None:
            raise ValueError('touch_unavailable')
        return r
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
        return {'key': a['key'], 'pts': _history(a['key'], a.get('hours', 24), a.get('points', 120)),
                'cal': db.cal_offset(a['key'])}   # поле cal = корекцію вже враховано
    if op == 'subscribe':
        session.sub_interval = max(2, min(int(a.get('interval', 5)), 60))
        return {'interval': session.sub_interval}
    if op == 'sensors':                             # v7.20: які датчики знайдено
        import sensors
        return {'items': sensors.status()}
    if op == 'unsubscribe':
        session.sub_interval = 0
        return {}
    if op == 'gauge_reset':
        set_setting('gauge_reset', str(time.time()))
        return {}
    if op == 'settings_schema':
        return {'items': settings_schema()}
    if op == 'action':
        name = str(a['name'])
        if name not in ACTIONS:
            raise ValueError('unknown_action')
        if name == 'gauge_reset':
            set_setting('gauge_reset', str(time.time()))
            return {'done': name}
        if name == 'pm_clean':
            import sensors
            ok, msg = sensors.sps30_fan_clean('remote')
            if not ok:
                raise ValueError(msg)
            return {'done': name, 'result': sensors.pm_clean_state()}
        if name in ('ble_restart', 'ble_test', 'ble_fix'):
            import ble_diag, ble_server
            if name == 'ble_restart':
                ble_server.restart()
            elif name == 'ble_test':
                ble_diag.selftest()
                return {'done': name, 'diag': ble_diag.report()}
            else:
                ble_diag.run_async('fix', after=ble_server.restart)
            return {'done': name}
        r = _hook('action', name)
        if r is None:
            raise ValueError('action_unavailable')
        return {'done': name, 'result': r}
    if op == 'astro':
        # v6.83: {lat, lon, name?, tz?} — порахувати місцезалежне для локації телефона
        loc = None
        if a.get('lat') is not None and a.get('lon') is not None:
            lat, lon = float(a['lat']), float(a['lon'])
            if not (-90 <= lat <= 90 and -180 <= lon <= 180):
                raise ValueError('bad_latlon')
            loc = {'lat': lat, 'lon': lon, 'name': str(a.get('name') or '')[:60],
                   'tz': (float(a['tz']) if a.get('tz') is not None else None)}
        d = _hook('astro', loc) if loc else _hook('astro')
        if d is None:
            raise ValueError('astro_unavailable')
        return d
    if op == 'photo_now':
        # v6.77: що зараз на рамці (рахує main.py — там поточний список показу)
        r = _hook('photo_now', a.get('limit', 300))
        if r is None:
            raise ValueError('photo_now_unavailable')
        return r
    if op.startswith('photo_'):
        # v6.62: фоторамка — фото з телефона шматками (BLE/хмара), див. PROTOCOL.md §7
        import photoframe
        return photoframe.handle_op(op, a, get_setting, set_setting,
                                    show=lambda name=None: _hook('photo_show', name))
    if op.startswith('ext_'):
        # зовнішній BLE-датчик (AirSensor): пошук і налаштування по GATT, PROTOCOL.md §7.
        # З'єднання з датчиком триває секунди — тому ext_read/ext_write/ext_cmd лише ставлять
        # завдання і повертають {job}; результат — через ext_job.
        import ext_sensor
        if op == 'ext_scan':
            return ext_sensor.scan(a.get('secs', 20))
        if op == 'ext_read':
            return {'job': ext_sensor.request('read', a.get('mac') or get_setting('ext_mac', ''))}
        if op == 'ext_write':
            if not isinstance(a.get('cfg'), dict):
                raise ValueError('cfg')
            return {'job': ext_sensor.request('write', a.get('mac') or get_setting('ext_mac', ''), cfg=a['cfg'])}
        if op == 'ext_cmd':
            return {'job': ext_sensor.request('cmd', a.get('mac') or get_setting('ext_mac', ''), cmd=a['cmd'])}
        if op == 'ext_ota':           # оновити прошивку мітки по Bluetooth (завдання, як ext_read)
            return {'job': ext_sensor.request('ota', a.get('mac') or get_setting('ext_mac', ''))}
        if op == 'ext_job':
            return ext_sensor.job(a['job'])
        if op == 'ext_bind':
            return ext_sensor.bind(a['mac'], bool(a.get('outdoor')), a.get('room'), a.get('kind'))
        if op == 'ext_meta':          # v7.01: кімната / тип мітки (room | outdoor | carry); v7.36: label — назва
            return ext_sensor.set_meta(a['mac'], a.get('room'), a.get('kind'), a.get('label'))
        if op == 'ext_unbind':
            return ext_sensor.unbind(a['mac'])
        if op == 'ext_list':
            return {'list': ext_sensor.summary()}
        if op == 'ext_log':           # забрати журнал з мітки зараз (завдання, як ext_read)
            return {'job': ext_sensor.request('log', a.get('mac') or get_setting('ext_mac', ''))}
        if op == 'ext_log_get':       # записи журналу, вже збережені на станції
            mac = a.get('mac') or get_setting('ext_mac', '')
            return {'mac': mac.upper(), 'rows': ext_sensor.log_rows(mac, float(a.get('hours', 24 * 7)),
                                                                     int(a.get('limit', 5000)))}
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
    _seed_cloud()
    if os.environ.get('AIRSTATION_SAFE') == '1':
        # v6.48: безпечний режим після кількох падінь поспіль — Bluetooth не запускаємо
        STATUS['ble'] = 'error: безпечний режим (програма падала) — BLE вимкнено'
        log('remote_api: SAFE MODE, BLE skipped')
        try:
            import ble_diag
            ble_diag.set_state('error', 'безпечний режим: програма падала при старті — BLE не запускався')
        except Exception:
            pass
    else:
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
    if get_setting('ext_mac', '') or get_setting('ext_macs', ''):
        try:
            import ext_sensor
            ext_sensor.start(log=log)
        except Exception as e:
            log(f'remote_api: ext sensor not started: {e}')
