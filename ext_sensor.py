"""ext_sensor.py — зовнішній BLE-датчик (STM32 AirSensor або будь-який BTHome v2), docs/PROTOCOL.md §7.

Вмикається, коли в налаштуваннях задано ext_mac (MAC датчика, напр. E2:00:E1:16:E7:EB).
Потрібна бібліотека:  pip3 install --break-system-packages bleak
Слухає рекламні пакети (без з'єднання) і передає дані в remote_api.set_outdoor().

Розширюваність: розбирається вся таблиця об'єктів BTHome v2 (https://bthome.io/format/),
тож новий параметр на датчику (CO2, PM2.5, освітленість…) з'являється тут без змін коду.
Датчик AirSensor додатково описує себе в scan response (manufacturer data 0xFFFF "AS"):
модель сенсора, версія прошивки, період, список параметрів, опір газу (BME68x/69x).
Дані з кількох рекламних пакетів (якщо параметрів більше, ніж влазить в один) зливаються.
"""
import asyncio
import atexit
import os
import re
import struct
import sys
import threading
import time

import remote_api

BTHOME_UUID = '0000fcd2-0000-1000-8000-00805f9b34fb'
AS_COMPANY = 0xFFFF

# BTHome v2: id -> (назва, розмір байт, знаковий, множник). Розмір None = змінна довжина.
OBJECTS = {
    0x00: ('packet', 1, False, 1), 0x01: ('battery', 1, False, 1),
    0x02: ('temperature', 2, True, 0.01), 0x03: ('humidity', 2, False, 0.01),
    0x04: ('pressure', 3, False, 0.01), 0x05: ('illuminance', 3, False, 0.01),
    0x06: ('mass_kg', 2, False, 0.01), 0x07: ('mass_lb', 2, False, 0.01),
    0x08: ('dewpoint', 2, True, 0.01), 0x09: ('count', 1, False, 1),
    0x0A: ('energy', 3, False, 0.001), 0x0B: ('power', 3, False, 0.01),
    0x0C: ('voltage', 2, False, 0.001), 0x0D: ('pm2_5', 2, False, 1), 0x0E: ('pm10', 2, False, 1),
    0x12: ('co2', 2, False, 1), 0x13: ('tvoc', 2, False, 1),
    0x14: ('moisture', 2, False, 0.01), 0x2E: ('humidity', 1, False, 1), 0x2F: ('moisture', 1, False, 1),
    0x3A: ('button', 1, False, 1), 0x3C: ('dimmer', 2, False, 1),
    0x3D: ('count', 2, False, 1), 0x3E: ('count', 4, False, 1), 0x3F: ('rotation', 2, True, 0.1),
    0x40: ('distance_mm', 2, False, 1), 0x41: ('distance_m', 2, False, 0.1),
    0x42: ('duration', 3, False, 0.001), 0x43: ('current', 2, False, 0.001),
    0x44: ('speed', 2, False, 0.01), 0x45: ('temperature', 2, True, 0.1),
    0x46: ('uv_index', 1, False, 0.1), 0x47: ('volume', 2, False, 0.1), 0x48: ('volume_ml', 2, False, 1),
    0x49: ('volume_flow_rate', 2, False, 0.001), 0x4A: ('voltage', 2, False, 0.1),
    0x4B: ('gas', 3, False, 0.001), 0x4C: ('gas', 4, False, 0.001), 0x4D: ('energy', 4, False, 0.001),
    0x4E: ('volume', 4, False, 0.001), 0x4F: ('water', 4, False, 0.001), 0x50: ('timestamp', 4, False, 1),
    0x51: ('acceleration', 2, False, 0.001), 0x52: ('gyroscope', 2, False, 0.001),
    0x53: ('text', None, False, 1), 0x54: ('raw', None, False, 1),
    0x55: ('volume_storage', 4, False, 0.001), 0x56: ('conductivity', 2, False, 1),
    0x57: ('temperature', 1, True, 1), 0x58: ('temperature', 1, True, 0.35),
    0x59: ('count', 1, True, 1), 0x5A: ('count', 2, True, 1), 0x5B: ('count', 4, True, 1),
    0x5C: ('power', 4, True, 0.01), 0x5D: ('current', 2, True, 0.001),
    0x5E: ('direction', 2, False, 0.01), 0x5F: ('precipitation', 2, False, 0.1),
    0x60: ('channel', 1, False, 1), 0x61: ('rotational_speed', 2, False, 1),
    0x62: ('speed_signed', 4, True, 0.000001), 0x63: ('acceleration_signed', 4, True, 0.000001),
    0x64: ('light_level', 1, False, 1), 0x65: ('settings_revision', 1, False, 1),
    0x66: ('frequency', 2, False, 0.01), 0x67: ('progress', 1, False, 1),
    0xF0: ('device_type_id', 2, False, 1), 0xF1: ('firmware_version', 4, False, 1),
    0xF2: ('firmware_version', 3, False, 1),
}
for _oid, _n in {0x0F: 'generic_boolean', 0x10: 'power_on', 0x11: 'opening', 0x15: 'battery_low',
                 0x16: 'battery_charging', 0x17: 'carbon_monoxide', 0x18: 'cold', 0x19: 'connectivity',
                 0x1A: 'door', 0x1B: 'garage_door', 0x1C: 'gas_detected', 0x1D: 'heat', 0x1E: 'light',
                 0x1F: 'lock', 0x20: 'moisture_wet', 0x21: 'motion', 0x22: 'moving', 0x23: 'occupancy',
                 0x24: 'plug', 0x25: 'presence', 0x26: 'problem', 0x27: 'running', 0x28: 'safety',
                 0x29: 'smoke', 0x2A: 'sound', 0x2B: 'tamper', 0x2C: 'vibration', 0x2D: 'window'}.items():
    OBJECTS[_oid] = (_n, 1, False, 1)

# біти можливостей дескриптора "AS" (ble_sensor_fw/Core/Inc/params.h)
CAPS = ('battery', 'temperature', 'humidity', 'pressure', 'voltage', 'gas_resistance', 'tvoc', 'co2',
        'illuminance', 'pm2_5', 'pm10', 'dewpoint', 'battery_low')
SENSORS = {0: 'none', 1: 'BME680', 2: 'BME688', 3: 'BME690', 4: 'BME280', 5: 'BMP280',
           6: 'BMP388', 7: 'BMP390', 8: 'BMP581', 9: 'BMP585', 10: 'AHT10'}

_log = print
_thread = None


def parse_bthome(data: bytes) -> dict:
    """Service Data BTHome v2 (без шифрування) -> {назва: значення}. Повтор одного типу -> назва_2.
    Невідомий id — зупинка розбору (так вимагає специфікація: id ідуть за зростанням)."""
    if not data or data[0] & 0x01:          # bit0 = encrypted — не підтримуємо
        return {}
    out, i = {}, 1
    while i < len(data):
        oid = data[i]; i += 1
        if oid not in OBJECTS:
            break
        name, size, signed, mul = OBJECTS[oid]
        if size is None:                    # text / raw: байт довжини + дані
            if i >= len(data):
                break
            size = data[i]; i += 1
            raw = data[i:i + size]; i += size
            v = raw.decode('utf-8', 'replace') if oid == 0x53 else raw.hex()
        else:
            raw = data[i:i + size]; i += size
            if len(raw) < size:
                break
            v = int.from_bytes(raw, 'little', signed=signed)
            v = round(v * mul, 6) if mul != 1 else v
        key, n = name, 2
        while key in out:
            key = f'{name}_{n}'; n += 1
        out[key] = v
    return out


def parse_descriptor(md: bytes) -> dict:
    """Manufacturer data 0xFFFF від AirSensor: 'AS' ver fw sensor parts period(u16) caps(u16) gas(u32)."""
    if len(md) < 14 or md[:2] != b'AS' or md[2] != 1:
        return {}
    ver, fw, sens, parts, period, caps, gas = struct.unpack('<BBBBHHI', md[2:14])
    d = {'sensor': SENSORS.get(sens, f'id{sens}'), 'fw': f'{fw >> 4}.{fw & 15}', 'period': period,
         'parts': parts, 'params': [c for b, c in enumerate(CAPS) if caps >> b & 1]}
    if caps >> 5 & 1 and gas:
        d['gas_resistance'] = gas
    return d


def parse_adv(adv) -> dict:
    """Bleak AdvertisementData -> злиті значення та опис пристрою."""
    out = {}
    sd = adv.service_data.get(BTHOME_UUID)
    if sd:
        out.update(parse_bthome(bytes(sd)))
    md = adv.manufacturer_data.get(AS_COMPANY)
    if md:
        out.update(parse_descriptor(bytes(md)))
    return out


# ── Налаштування датчика по GATT (AirSensor fw ≥ 1.2, docs/PROTOCOL.md §7) ───────────────
_BASE = '6e5a{:04x}-7b1c-4f3a-9a52-415253454e53'
U_CFG, U_LIVE, U_CMD, U_INFO, U_LOG = (_BASE.format(i) for i in (1, 2, 3, 4, 5))
CFG_FMT = '<BBHHBBBBHHHH12sBBHHBBBB'     # прошивка ≥ 1.5 (40 байт; profile — з 1.8, batt_type — з 2.2); 1.2–1.4 — перші 32
CFG_FIELDS = ('version', 'led_mode', 'adv_interval_ms', 'meas_period_s', 'tx_power', 'conn_mode',
              'gas_enable', 'conn_window_s', 'batt_min_mv', 'batt_max_mv', 'heater_temp_c',
              'send_mask', 'name', 'batt_low_pct', 'log_period_min',
              'vlow_mv', 'vcrit_mv', 'low_mode', 'vhyst_10mv', 'profile', 'batt_type')

# Режими роботи мітки: вибір режиму ставить одразу ці поля (прошивка ≥ 1.8 ще й запам'ятовує режим
# у байті 38 і сама скидає його в 0 «свої», якщо якесь із полів змінили вручну). Та сама таблиця —
# у прошивці (cfg.c), додатку (air_sensor.dart) і docs/PROTOCOL.md §7.
PROFILES = {
    1: {'meas_period_s': 10, 'adv_interval_ms': 1000, 'tx_power': 0x1F, 'led_mode': 1, 'gas_enable': 1, 'log_period_min': 10},
    2: {'meas_period_s': 60, 'adv_interval_ms': 2000, 'tx_power': 0x1F, 'led_mode': 3, 'gas_enable': 1, 'log_period_min': 10},
    3: {'meas_period_s': 300, 'adv_interval_ms': 5000, 'tx_power': 0x19, 'led_mode': 3, 'gas_enable': 0, 'log_period_min': 15},
    4: {'meas_period_s': 600, 'adv_interval_ms': 10000, 'tx_power': 0x19, 'led_mode': 0, 'gas_enable': 0, 'log_period_min': 30},
}
PROFILE_NAMES = {0: ('Свої', 'Custom'), 1: ('Швидкий', 'Fast'), 2: ('Звичайний', 'Normal'),
                 3: ('Економний', 'Economy'), 4: ('Макс. автономність', 'Max battery')}
V2_FMT = '<BBHHBBBBHHHH12sBB'
V1_FMT = '<BBHHBBBBHHH'
CMDS = {'measure': 1, 'reboot': 2, 'defaults': 3, 'end_config': 4, 'log_clear': 5, 'test_wdg': 6,
        'identify': 7, 'ota': 8, 'batt_new': 9, 'batt_same': 10}   # 0x10 + N/10 — батарейка не нова, лишилось ≈ N % (2.3)

# Тип батарейки (байт 39, прошивка ≥ 2.2): мітка сама ставить діапазон напруги й пороги економії і рахує
# заряд; info "batt": {t, cap мА·год, used мкА·год, ua 0,1 мкА, days, pu?: [мВ до, мВ після] — з 2.3, мітку
# вимикали з живлення і ще не сказали, яка батарейка тепер}. Запис 0 залишає тип як є (так пишуть
# старі станції й додатки), 0x80 вибирає 0 «свій» (лінійно між batt_min_mv і batt_max_mv).
BATT_TYPES = {0: ('Свій діапазон напруги', 'Own voltage range'), 1: ('CR2032', 'CR2032'),
              2: ('2 × AAA лужні', '2 × AAA alkaline'), 3: ('2 × AA лужні', '2 × AA alkaline'),
              4: ('ER14250 (½ AA, 3,6 В)', 'ER14250 (½ AA, 3.6 V)'), 5: ('ER14505 (AA, 3,6 В)', 'ER14505 (AA, 3.6 V)')}
BATT_SET_OWN = 0x80

# ── журнал (логер) мітки, прошивка ≥ 1.3, PROTOCOL.md §7 ─────────────────────
LOG_HDR = '<IIIBBBBII'          # first, next, start, n, rec_size, period_min, flags, uptime_s, unix_now
LOG_REC = '<IhH3sBHBB'          # t, T×100, RH×100, P Pa u24, flags, gas/100 Ом, батарея %, (VDD-1500)/10
F_UNIX, F_TP, F_HUM, F_GAS, F_EVT, F_BOOT = 1, 2, 4, 8, 0x40, 0x80   # F_EVT — подія (прошивка ≥ 1.5)
LOG_KEYS = ('temperature', 'humidity', 'pressure', 'battery', 'voltage', 'gas_resistance')


def parse_log_page(b):
    first, nxt, start, n, rs, per, fl, up, unix = struct.unpack_from(LOG_HDR, bytes(b))
    hdr = dict(first=first, next=nxt, start=start, n=n, period_min=per, clock=bool(fl & 1),
               uptime=up, unix=unix)
    recs = []
    for i in range(n):
        o = 24 + i * rs
        if o + 16 > len(b):
            break
        t, tc, hc, p3, f, g, bp, vd = struct.unpack_from(LOG_REC, bytes(b), o)
        if f == 0xFF:
            continue
        r = {'seq': start + i, 't': t, 'flags': f, 'battery': bp}
        if vd:
            r['voltage'] = round((1500 + vd * 10) / 1000, 2)
        if f & F_EVT:                       # [код, деталь, додатково]: перезапуск, напруга, датчик
            r['_ev'] = [tc, hc, int.from_bytes(p3, 'little')]
            recs.append(r)
            continue
        if f & F_TP:
            r['temperature'] = tc / 100
            r['pressure'] = int.from_bytes(p3, 'little') / 100
        if f & F_HUM:
            r['humidity'] = hc / 100
        if f & F_GAS:
            r['gas_resistance'] = g * 100
        recs.append(r)
    return hdr, recs


def log_times(recs, hdr):
    """Час кожного запису: 'ts' (unix) і 'approx'. Без годинника мітка рахує секунди від
    увімкнення: поточне увімкнення ставимо за заголовком (uptime, unix), попередні — за першим
    записом із годинником або впритул перед наступним відомим записом (приблизно)."""
    per = max(1, hdr.get('period_min') or 10) * 60
    segs, cur = [], []
    for r in recs:
        if r['flags'] & F_BOOT and cur:
            segs.append(cur); cur = []
        cur.append(r)
    if cur:
        segs.append(cur)
    nxt_ts = None
    for si in range(len(segs) - 1, -1, -1):
        seg = segs[si]
        off, approx = None, False
        if si == len(segs) - 1 and hdr.get('unix'):
            off = hdr['unix'] - hdr['uptime']
        else:
            for k, r in enumerate(seg):
                if r['flags'] & F_UNIX and k:
                    off, approx = r['t'] - (seg[k - 1]['t'] + per), True
                    break
        if off is None and nxt_ts is not None:
            unc = [r for r in seg if not r['flags'] & F_UNIX]
            if unc:
                off, approx = nxt_ts - per - unc[-1]['t'], True
        for r in seg:
            if r['flags'] & F_UNIX:
                r['ts'], r['approx'] = r['t'], False
            elif off is not None:
                r['ts'], r['approx'] = r['t'] + off, approx
            else:
                r['ts'], r['approx'] = None, True
        known = [r['ts'] for r in seg if r.get('ts')]
        if known:
            nxt_ts = known[0]
    return recs


async def read_log(c, since=0, sync=True, limit=4000):
    """Записи журналу від seq `since` (і заодно виставляє годинник мітки). → (заголовок, записи)."""
    seq, out = since, []
    while True:
        await c.write_gatt_char(U_LOG, struct.pack('<II', seq, int(time.time()) if sync else 0), response=True)
        hdr, recs = parse_log_page(await c.read_gatt_char(U_LOG))
        out += recs
        seq = hdr['start'] + hdr['n']
        if hdr['n'] == 0 or seq >= hdr['next'] or len(out) >= limit:
            return hdr, log_times(out, hdr)


def unpack_cfg(b: bytes) -> dict:
    if len(b) >= 32:
        fmt, n = (CFG_FMT, len(CFG_FIELDS)) if len(b) >= 40 else (V2_FMT, 15)
        d = dict(zip(CFG_FIELDS[:n], struct.unpack(fmt, bytes(b[:struct.calcsize(fmt)]))))
        d['name'] = d['name'].split(b'\0')[0].decode('ascii', 'replace')
    else:                                   # прошивка 1.0/1.1
        d = dict(zip(CFG_FIELDS[:11], struct.unpack(V1_FMT, bytes(b[:16]))))
    d.pop('reserved', None)
    return d


def pack_cfg(d: dict) -> bytes:
    if 'send_mask' not in d:
        return struct.pack(V1_FMT, *(int(d[f]) for f in CFG_FIELDS[:11]))
    v = dict(d, reserved=0)
    bt = v.get('batt_type')                 # None — не змінювати (0); вибір «свій» — 0x80
    v['batt_type'] = 0 if bt is None else (BATT_SET_OWN if int(bt) == 0 else int(bt))
    v['name'] = str(d.get('name') or '').encode('ascii', 'replace')[:11]
    fmt, fields = (CFG_FMT, CFG_FIELDS) if 'vlow_mv' in d else (V2_FMT, CFG_FIELDS[:15])
    return struct.pack(fmt, *(v[f] if f == 'name' else int(v[f]) for f in fields))


def _live(b: bytes) -> dict:
    t, fl, tc, hc, p, g, v = struct.unpack('<BBhHIIH', bytes(b[:16]))
    d = {'sensor': SENSORS.get(t, f'id{t}'), 'valid': bool(fl & 1), 'temperature': tc / 100,
         'pressure': p / 100, 'voltage': v / 1000}
    if fl & 2:
        d['humidity'] = hc / 100
    if fl & 4:
        d['gas_resistance'] = g
    return d


# ── Стан модуля ─────────────────────────────────────────────────────────────────────────
SEEN = {}            # mac -> {'name', 'rssi', 'ts', 'vals'} — усі AirSensor / BTHome поблизу
_jobs = {}           # id -> {'state': 'queued'|'running'|'done'|'error', 'result'|'err', 'ts'}
_queue = None        # asyncio.Queue у потоці модуля
_loop = None
_scan_until = 0.0    # без ext_mac сканер працює лише після запиту ext_scan
_log = print
_thread = None
_lock = threading.Lock()
_mac_cache = {'v': '', 'all': [], 't': 0.0}
CFG_CACHE = {}       # mac -> {'cfg', 'info', 'live', 'ts'} — останнє прочитане по GATT
CFG_MAX_AGE = 6 * 3600
MAC_RE = re.compile(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$')


def _refresh_macs():
    if time.time() - _mac_cache['t'] > 10:
        main = (remote_api.get_setting('ext_mac', '') or '').upper()
        more = [m.strip().upper() for m in (remote_api.get_setting('ext_macs', '') or '').split(',')]
        allm = [main] if main else []
        allm += [m for m in more if MAC_RE.match(m) and m not in allm]
        _mac_cache.update(v=main, all=allm, t=time.time())


def _ext_mac():
    """Датчик «Надворі» (налаштування ext_mac)."""
    _refresh_macs()
    return _mac_cache['v']


def bound():
    """Усі прив'язані датчики: ext_mac першим, далі ext_macs."""
    _refresh_macs()
    return list(_mac_cache['all'])


def reload_macs():
    _mac_cache['t'] = 0.0
    _meta_cache['t'] = 0.0


# ── v7.01: зв'язок з міткою і призначення (кімната / надворі / брелок), PROTOCOL.md §7 ─────────
# Станція пам'ятає, коли востаннє чула кожну прив'язану мітку (і після перезапуску, налаштування
# ext_last), і рахує пропущені пакети: час, коли станція справді слухала ефір (під час з'єднання з
# міткою скан стоїть, це не пропуски), поділений на інтервал пакетів. Інтервал — з налаштувань мітки
# (adv_interval_ms) або як часто станція її реально чує (медіана), що більше. Пропущено ≥ ext_gap_n
# (типово 3) — «пропуски», ≥ ext_lost_n (10) — «немає зв'язку», дані застарілі.
KINDS = ('room', 'outdoor', 'carry')          # у кімнаті / надворі / брелок, який носять із собою
ROOMS = ('Вітальня', 'Спальня', 'Дитяча', 'Кухня', 'Кабінет', 'Ванна', 'Надворі', 'Балкон',
         'Теплиця', 'Гараж', 'Підвал', 'Дача')  # ті самі підказки, що в додатку
_scan_iv = []            # [[початок, кінець | None]] — коли станція слухала ефір
_LAST = {}               # mac -> unix-час останнього пакета прив'язаної мітки
_last_io = {'saved': 0.0, 'loaded': False}
_meta_cache = {'v': {}, 't': 0.0}
_thr_cache = {'v': (3, 10), 't': 0.0}


def _scan_mark(on):
    now = time.time()
    if on:
        if not _scan_iv or _scan_iv[-1][1] is not None:
            _scan_iv.append([now, None])
            del _scan_iv[:-300]
    elif _scan_iv and _scan_iv[-1][1] is None:
        _scan_iv[-1][1] = now


def listened(since, now=None):
    """Скільки секунд станція слухала ефір після `since`. Час до першого скану цього запуску теж
    рахується: попередній запуск станції востаннє чув мітку саме в `since`."""
    now = now or time.time()
    if not _scan_iv:
        return max(0.0, now - since)
    s = max(0.0, _scan_iv[0][0] - since)
    for a, b in _scan_iv:
        b = now if b is None else b
        if b > since:
            s += b - max(a, since)
    return s


def _load_last():
    if _last_io['loaded']:
        return
    _last_io['loaded'] = True
    try:
        import json
        d = json.loads(remote_api.get_setting('ext_last', '') or '{}')
        for k, v in (d.items() if isinstance(d, dict) else ()):
            if MAC_RE.match(str(k)) and isinstance(v, (int, float)):
                _LAST.setdefault(str(k), float(v))
        # останні значення міток: після перезапуску далека мітка показує їх як застарілі, а не «немає даних»
        d = json.loads(remote_api.get_setting('ext_vals', '') or '{}')
        for k, v in (d.items() if isinstance(d, dict) else ()):
            if MAC_RE.match(str(k)) and isinstance(v, dict) and isinstance(v.get('vals'), dict) and str(k) not in SEEN:
                SEEN[str(k)] = {'vals': dict(v['vals']), 'airsensor': True, 'name': str(v.get('name') or ''),
                                'rssi': None, 'ts': float(v.get('ts') or 0)}
    except Exception:
        pass


def _save_last(force=False):
    """Раз на 5 хв (і при зупинці) — щоб після перезапуску станція знала, коли чула мітку."""
    now = time.time()
    if not _LAST or (not force and now - _last_io['saved'] < 300):
        return
    _last_io['saved'] = now
    b = set(bound())
    try:
        import json
        import db
        db.set_setting('ext_last', json.dumps({k: int(v) for k, v in _LAST.items() if k in b}))
        if _GAS:
            _gas_save()
        db.set_setting('ext_vals', json.dumps(
            {k: {'vals': e['vals'], 'name': e.get('name') or '', 'ts': int(e.get('ts') or 0)}
             for k, e in SEEN.items() if k in b and e.get('vals')}, default=str))
    except Exception:
        pass


def _heard(e, mac, now):
    """Пакет прив'язаної мітки: час і проміжки між пакетами (для інтервалу, який станція реально чує)."""
    lt = _LAST.get(mac)
    if lt is not None:
        dt = now - lt
        if 0.08 <= dt < 600 and listened(lt, now) >= dt * 0.9:   # увесь проміжок слухали
            iv = e.setdefault('iv', [])
            iv.append(dt)
            del iv[:-24]
        if dt > 600:
            e['gap_from'], e['gap'] = lt, dt                     # → забрати журнал мітки
    _LAST[mac] = now


def pkt_interval(mac):
    """Очікуваний інтервал між пакетами мітки, с: як часто мітка шле (adv_interval_ms) або як часто
    станція її реально чує (75-й процентиль останніх 24 проміжків), що більше. Поки проміжків менше
    5 — щонайменше 5 с, щоб одразу після старту не було хибних «пропусків»."""
    c = CFG_CACHE.get(mac) or {}
    adv = ((c.get('cfg') or {}).get('adv_interval_ms') or (c.get('info') or {}).get('adv_ms') or 0) / 1000
    iv = sorted((SEEN.get(mac) or {}).get('iv') or [])
    obs = iv[(len(iv) * 3) // 4] if len(iv) >= 5 else 5.0
    return round(min(120.0, max(0.1, adv, obs)), 1)


def _thresholds():
    if time.time() - _thr_cache['t'] > 10:
        def num(k, d):
            try:
                return int(remote_api.get_setting(k, str(d)) or d)
            except (TypeError, ValueError):
                return d
        g = max(2, min(num('ext_gap_n', 3), 50))
        _thr_cache.update(v=(g, max(g + 1, min(num('ext_lost_n', 10), 200))), t=time.time())
    return _thr_cache['v']


def link(mac, now=None):
    """Зв'язок станції з міткою: {last, age, pkt_s, miss, link: ok|gaps|lost|none}."""
    _load_last()
    now = now or time.time()
    p = pkt_interval(mac)
    last = _LAST.get(mac)
    if last is None:
        return {'last': None, 'age': None, 'pkt_s': p, 'miss': None, 'link': 'none'}
    miss = int(max(0.0, listened(last, now) - p * 0.25) // p)     # чверть інтервалу — на затримку в ефірі
    g, lost = _thresholds()
    st = 'ok' if miss < g else ('gaps' if miss < lost else 'lost')
    return {'last': int(last), 'age': int(max(0, now - last)), 'pkt_s': p, 'miss': miss, 'link': st}


def _meta_all():
    if time.time() - _meta_cache['t'] > 10:
        try:
            import json
            d = json.loads(remote_api.get_setting('ext_meta', '') or '{}')
        except Exception:
            d = {}
        _meta_cache.update(v=d if isinstance(d, dict) else {}, t=time.time())
    return _meta_cache['v']


def meta(mac):
    """Призначення мітки {room, kind}. Без збереженого: мітка «Надворі» — outdoor / «Надворі», інші — room."""
    m = _meta_all().get(mac)
    if not isinstance(m, dict):
        return ({'room': 'Надворі', 'kind': 'outdoor'} if mac == _ext_mac() else {'room': '', 'kind': 'room'})
    kind = m.get('kind') if m.get('kind') in KINDS else 'room'
    out = {'room': str(m.get('room') or '')[:24], 'kind': kind}
    if isinstance(m.get('label'), str):     # v7.36: назва, яку дала людина ('' — прибрала, немає ключа — ще не давала)
        out['label'] = m['label'][:24]
    return out


_FACTORY_NAME = re.compile(r'(AirSens(or)?|ATC)([-_ ]?[0-9A-F]{4,6})?', re.I)


def nice_name(mac, name=''):
    """Назва мітки для людини: дана в додатку, інакше своя з самої мітки; '' — лише заводська («AirSens-EB86»)."""
    label = meta(mac).get('label')
    if label:
        return label
    name = str(name or '').strip()
    return '' if _FACTORY_NAME.fullmatch(name) else name


def outdoor_mac():
    """Мітка, що справді «Надворі»: ext_mac, якщо її не перенесли в кімнату чи «з собою» (v7.16)."""
    main = _ext_mac()
    return main if main and meta(main)['kind'] == 'outdoor' else ''


def _save_meta(allm):
    import json
    remote_api.set_setting('ext_meta', json.dumps(allm, ensure_ascii=False))
    _meta_cache.update(v=dict(allm), t=time.time())


def set_meta(mac, room=None, kind=None, label=None):
    """Змінити кімнату, тип і/або назву (label) мітки. Мітка, яку позначили «надворі», стає міткою «Надворі»
    станції, якщо там зараз мітка не надворі; і навпаки."""
    mac = str(mac or '').upper()
    if mac not in bound():
        raise ValueError('not_bound')
    if kind is not None and kind not in KINDS:
        raise ValueError('kind: room|outdoor|carry')
    allm = {x: meta(x) for x in bound()}        # типові значення фіксуємо, щоб не «переїхали» з ext_mac
    m = allm[mac]
    if room is not None:
        m['room'] = ' '.join(str(room).split())[:24]
    if kind is not None:
        m['kind'] = kind
    if label is not None:
        m['label'] = ' '.join(str(label).split())[:24]
    _save_meta(allm)
    main = _ext_mac()
    if m['kind'] == 'outdoor' and mac != main and allm.get(main, {}).get('kind') != 'outdoor':
        bind(mac, outdoor=True)
    elif mac == main and m['kind'] != 'outdoor':
        other = next((x for x in bound() if x != mac and allm[x]['kind'] == 'outdoor'), None)
        if other:
            bind(other, outdoor=True)
        else:
            remote_api.clear_outdoor()      # надворі мітки більше немає — не показувати кімнату як «Надворі»
    return dict(mac=mac, **meta(mac), ext_mac=_ext_mac())


def _cap_base(k):
    """'temperature_2' -> 'temperature'."""
    b, _, n = k.rpartition('_')
    return b if b and n.isdigit() else k


def _merge_vals(cur, new):
    """Злити частини пакетів мітки. Мітка змінила сенсор або набір параметрів (дескриптор 'AS':
    sensor/params) — старі значення скидаються, а виміри, яких у params немає, прибираються:
    інакше після заміни BME280 на BMP280 «залипали» б вологість і «відчувається як»."""
    if ('sensor' in new and cur.get('sensor') not in (None, new['sensor'])) or             ('params' in new and cur.get('params') not in (None, new['params'])):
        cur.clear()
    cur.update(new)
    params = cur.get('params')
    if isinstance(params, list):
        for k in [k for k in cur if _cap_base(k) in CAPS and _cap_base(k) not in params]:
            del cur[k]
    if 'params' in new and 'gas_resistance' in params and 'gas_resistance' not in new:
        cur.pop('gas_resistance', None)     # газ 0 (ще гріється / вимкнено) — не тримати старе


# ── Якість повітря з опору газу BME68x (v7.08): своя оцінка, поки немає Bosch BSEC ─────────────────
# Опір газового шару падає, коли в повітрі більше летких органічних речовин (VOC). «Чисте» повітря для
# конкретного датчика — найбільший опір за останні дні (базова лінія: максимум погодинних максимумів за
# 72 год). Оцінка якості: 75 % — газ відносно базової лінії (√ відношення), 25 % — вологість відносно 40 %.
#   iaq  — індекс 0…500 (0–50 добре, 51–100 помірно, 101–150 погірш., 151–200 погано, 201–300 дуже погано, >300 шкідливо)
#   eco2 — еквівалент CO₂, ppm (оцінка з VOC, не справжній CO₂!)
#   iaq_acc — точність: 0 калібрується (<30 хв), 1 низька (<12 год), 2 середня (<72 год), 3 висока
# Шкала й назви як у Bosch BSEC, щоб пізніше його можна було підставити замість цієї оцінки.
_GAS = {}               # mac -> {'s': сенсор, 't0': початок, 'h': [[година, макс. опір], ...]}
_GAS_IO = {'loaded': False}
GAS_HOURS = 72


def _gas_load():
    if _GAS_IO['loaded']:
        return
    _GAS_IO['loaded'] = True
    try:
        import json
        d = json.loads(remote_api.get_setting('ext_gas', '') or '{}')
        for k, v in (d.items() if isinstance(d, dict) else ()):
            if MAC_RE.match(str(k)) and isinstance(v, dict) and isinstance(v.get('h'), list):
                _GAS.setdefault(str(k), v)
    except Exception:
        pass


def _gas_save():
    try:
        import json
        import db
        b = set(bound())
        db.set_setting('ext_gas', json.dumps({k: v for k, v in _GAS.items() if k in b}))
    except Exception:
        pass


# Ідентифікатори чипів, які відповідають на 0x76/0x77 (регістр 0xD0), — підказка, що за плата насправді.
_CHIPS = {0x55: 'BMP180/BMP085 (старий барометр, прошивка його не підтримує)',
          0x56: 'BMP280 (рання партія)', 0x57: 'BMP280 (рання партія)', 0x58: 'BMP280',
          0x60: 'BME280', 0x61: 'BME680/688', 0x50: 'BMP388', 0x00: 'нічого (шина мовчить або чип у режимі SPI)'}


def chip_hint(chip, i2c=None):
    """Пояснення, чому датчик не знайдено, за тим, що відповіло на шині."""
    try:
        c = int(str(chip), 16)
    except (TypeError, ValueError):
        return None
    if c == 0 and (not i2c or str(i2c) in ('0x00', '0')):
        return 'Жоден датчик не відповідає на шині I2C: перевірте живлення, SDA/SCL і на BMP280 з 6 виводами — CSB на VCC (інакше чип у режимі SPI).'
    if str(i2c) == '0x38':
        return 'На 0x38 відповідає AHT10/AHT20 (температура й вологість) — його бере прошивка мітки з 2.1, оновіть мітку.'
    name = _CHIPS.get(c)
    return (f'На {i2c} відповідає чип 0x{c:02X}' + (f' — {name}' if name else ' — невідомий') +
            '. Якщо це BMP280, а прошивка його не взяла — оновіть мітку до 2.0.')


def iaq_estimate(gas, base, hum):
    """(iaq 0…500, eco2 ppm) з опору газу, базової лінії й вологості."""
    gas_score = min(1.0, gas / base) ** 0.5 * 75.0 if base > 0 else 0.0   # √: половина опору — помірно, не «погано»
    if hum is None:
        hum_score = 25.0
    elif 38.0 <= hum <= 42.0:
        hum_score = 25.0
    elif hum < 38.0:
        hum_score = 25.0 * max(0.0, hum) / 40.0
    else:
        hum_score = 25.0 * max(0.0, 100.0 - hum) / 60.0
    iaq = max(0.0, min(500.0, (100.0 - gas_score - hum_score) * 5.0))
    eco2 = 400.0 + 3.2 * iaq + 0.012 * iaq * iaq
    return int(round(iaq)), int(round(eco2 / 10.0) * 10)


def _air_quality(mac, v):
    """Додати до значень мітки iaq / eco2 / iaq_acc / iaq_cal (лише прив'язані мітки з газовим датчиком).
    iaq_cal — скільки відсотків калібрування позаду (72 год = 100 %, тоді поля немає)."""
    gas = v.get('gas_resistance')
    if mac not in bound() or not isinstance(gas, (int, float)) or gas <= 0:
        for k in ('iaq', 'eco2', 'iaq_acc', 'iaq_cal'):
            v.pop(k, None)
        return
    _gas_load()
    now = time.time()
    sens = str(v.get('sensor') or '')
    g = _GAS.get(mac)
    if not g or (sens and g.get('s') and g['s'] != sens):
        g = _GAS[mac] = {'s': sens, 't0': int(now), 'h': []}   # новий датчик — калібрування з нуля
    elif sens and not g.get('s'):
        g['s'] = sens
    hr = int(now // 3600)
    h = g['h']
    if h and h[-1][0] == hr:
        h[-1][1] = max(h[-1][1], float(gas))
    else:
        h.append([hr, float(gas)])
        del h[:-GAS_HOURS]
        _gas_save()
    h[:] = [x for x in h if x[0] > hr - GAS_HOURS]
    run = now - g['t0']
    cal = min(100, int(run * 100 // (GAS_HOURS * 3600)))
    if cal < 100:
        v['iaq_cal'] = cal
    else:
        v.pop('iaq_cal', None)
    if run < 1800:
        for k in ('iaq', 'eco2'):
            v.pop(k, None)
        v['iaq_acc'] = 0
        return
    base = max(x[1] for x in h)
    v['iaq'], v['eco2'] = iaq_estimate(float(gas), base, v.get('humidity'))
    v['iaq_acc'] = 1 if run < 12 * 3600 else (2 if run < GAS_HOURS * 3600 else 3)


def _on_adv(dev, adv, st):
    vals = parse_adv(adv)
    md = adv.manufacturer_data.get(AS_COMPANY)
    is_as = bool(md and bytes(md[:2]) == b'AS')
    if not vals and not is_as:
        return
    mac = dev.address.upper()
    name = adv.local_name or dev.name or ''
    if is_as and name in ('', 'AirSens'):   # shortened name of "AirSens-XXXX": the end of the address, as in the tag's GAP name
        name = 'AirSens-' + mac.replace(':', '')[-4:]
    pkt = vals.pop('packet', None)
    e = SEEN.setdefault(mac, {'vals': {}, 'airsensor': False})
    e.update(name=name or e.get('name', ''), rssi=adv.rssi, ts=time.time())
    e['airsensor'] = e['airsensor'] or is_as
    _merge_vals(e['vals'], vals)
    if 'gas_resistance' in vals or 'params' in vals:
        _air_quality(mac, e['vals'])
    if mac not in bound():
        return
    _load_last()
    _heard(e, mac, time.time())
    if mac != outdoor_mac():
        return
    if not vals or (pkt is not None and pkt == st['pkt']):
        return
    st['pkt'] = pkt
    if time.time() - st['t'] < 5:
        return
    st['t'] = time.time()
    merged = dict(e['vals'])                # частини з кількох пакетів зливаються
    merged['rssi'] = adv.rssi
    if e.get('name'):
        merged['name'] = e['name']
    remote_api.set_outdoor(merged)


# ── оновлення прошивки мітки по Bluetooth (прошивка ≥ 1.9 із завантажувачем), PROTOCOL.md §7 ──
# Образ — ble_sensor_fw/release/AirSensor-X.Y.bin (приходить на станцію разом з оновленням коду).
# Команда 8: мітка перезапускається в завантажувач ST BLE_Ota (ім'я STM_OTA, адреса — перший байт ^ 0x10),
# той приймає образ у службу 0000fe20 і запускає його; журнал і налаштування мітки лишаються.
FW_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'ble_sensor_fw', 'release')
OTA_BASE = '0000fe22-8e22-4541-9d4c-21edae82ed19'
OTA_CONF = '0000fe23-8e22-4541-9d4c-21edae82ed19'
OTA_RAW = '0000fe24-8e22-4541-9d4c-21edae82ed19'
OTA_APP, OTA_END, OTA_MAGIC = 0x08007000, 0x08015000, 0x94448A29
OTA_MIN_FW = (1, 9)


def _ver(s):
    return tuple(int(x) for x in re.findall(r'\d+', str(s or ''))) or (0,)


def fw_image():
    """(версія, шлях) найновішого образу прошивки мітки або (None, None)."""
    best = (None, None)
    try:
        for f in os.listdir(FW_DIR):
            m = re.match(r'AirSensor-(\d+(?:\.\d+)+)\.bin$', f)
            if m and (best[0] is None or _ver(m.group(1)) > _ver(best[0])):
                best = (m.group(1), os.path.join(FW_DIR, f))
    except OSError:
        pass
    return best


def ota_image(img):
    """Перевірити образ (вектори з 0x08007000, вказівник на «магічне» слово на +0x140) і доповнити до 8 байт."""
    if not 0x200 <= len(img) <= OTA_END - OTA_APP:
        raise ValueError('image_size')
    sp, reset = struct.unpack_from('<II', img, 0)
    off = struct.unpack_from('<I', img, 0x140)[0] - OTA_APP
    if not (0x20000000 <= sp <= 0x20030000 and OTA_APP < reset < OTA_APP + len(img)) or \
            not 0 < off <= len(img) - 4 or struct.unpack_from('<I', img, off)[0] != OTA_MAGIC:
        raise ValueError('not_ota_image')
    return img + b'\xff' * (-len(img) % 8)


def loader_addr(mac):
    b = mac.upper().split(':')
    return ':'.join([f'{int(b[0], 16) ^ 0x10:02X}'] + b[1:])


async def _upload(dev, img, job):
    """Передати образ завантажувачу. None: завантажувач розірвав зв'язок після першої команди —
    стирає сторінки (для цього потрібно ≥25 мс без радіо), тож підключитися ще раз і повторити."""
    from bleak import BleakClient
    done = asyncio.Event()
    async with BleakClient(dev, timeout=20) as c:
        acq = getattr(getattr(c, '_backend', None), '_acquire_mtu', None)
        if acq:                                 # BlueZ: справжній MTU, інакше шматки по 20 байт
            try:
                await acq()
            except Exception:
                pass
        await c.start_notify(OTA_CONF, lambda _h, d: bytes(d[:1]) == b'\x01' and done.set())
        n = max(20, min(244, (c.mtu_size or 23) - 3)) // 4 * 4
        await c.write_gatt_char(OTA_BASE, bytes([2, 0x00, 0x70, 0x00]), response=False)
        await asyncio.sleep(2.5)                # старий завантажувач стирає 28 сторінок тут же
        if not c.is_connected:
            return None
        for i in range(0, len(img), n):
            await c.write_gatt_char(OTA_RAW, img[i:i + n], response=False)
            await asyncio.sleep(0.012)
            job['progress'] = min(100, (i + n) * 100 // len(img))
        await asyncio.sleep(0.5)
        await c.write_gatt_char(OTA_BASE, bytes([7, 0, 0, 0]), response=False)
        try:
            await asyncio.wait_for(done.wait(), 10)
        except asyncio.TimeoutError:
            raise RuntimeError('not_confirmed')
    return n


async def _ota(job):
    from bleak import BleakClient, BleakScanner
    ver, path = fw_image()
    if not path:
        raise RuntimeError('no_image')
    with open(path, 'rb') as f:
        img = ota_image(f.read())
    mac, la = job['mac'], loader_addr(job['mac'])
    job.update(phase='loader', progress=0, to=ver)
    dev = await BleakScanner.find_device_by_address(la, timeout=4)     # уже в завантажувачі (збій раніше)
    if dev is None:
        dev = await BleakScanner.find_device_by_address(mac, timeout=15)
        async with BleakClient(dev or mac, timeout=20) as c:
            try:
                await c.write_gatt_char(U_CMD, bytes([CMDS['ota']]), response=True)
            except Exception:
                pass                            # мітка розриває зв'язок одразу
        dev = await BleakScanner.find_device_by_address(la, timeout=30)
        if dev is None:
            raise RuntimeError('no_loader')     # прошивка < 1.9: завантажувача ще немає
    job['phase'] = 'upload'
    n = await _upload(dev, img, job)
    if n is None:                               # завантажувач розірвав зв'язок, щоб стерти пам'ять без радіо
        job.update(phase='erase', progress=0)
        await asyncio.sleep(2)
        dev = await BleakScanner.find_device_by_address(la, timeout=20)
        if dev is None:
            raise RuntimeError('no_loader')
        job['phase'] = 'upload'
        n = await _upload(dev, img, job)
        if n is None:
            raise RuntimeError('not_erased')
    _log(f'ext_sensor: {mac} прошивка {ver}: {len(img)} Б передано шматками по {n} Б')
    job['phase'] = 'reboot'
    for _ in range(4):                          # мітка перезапускається з новою прошивкою
        await asyncio.sleep(4)
        try:
            out = await _gatt(dict(job, action='read'))
            out['ota'] = ver
            return out
        except Exception:
            pass
    raise RuntimeError('no_return')


async def _gatt(job):
    """Підключитися до датчика і прочитати / записати налаштування."""
    from bleak import BleakClient, BleakScanner
    mac = job['mac'].upper()
    if job['action'] == 'ota':
        return await _ota(job)
    dev = await BleakScanner.find_device_by_address(mac, timeout=15)
    async with BleakClient(dev or mac, timeout=20) as c:    # BlueZ знає адресу з кешу
        if job['action'] == 'write':
            cur = unpack_cfg(await c.read_gatt_char(U_CFG))
            new = dict(cur)
            want = dict(job.get('cfg') or {})
            p = want.get('profile')
            if isinstance(p, int) and p in PROFILES:       # режим: його поля (якщо їх не задали явно)
                for k, v in PROFILES[p].items():
                    want.setdefault(k, v)
            for k, v in want.items():
                if k in cur and k != 'version':
                    new[k] = v
            await c.write_gatt_char(U_CFG, pack_cfg(new), response=True)
            await asyncio.sleep(2.0)            # датчик пише flash і оновлює info
        elif job['action'] == 'cmd':
            n = CMDS.get(job.get('cmd'), job.get('cmd'))
            await c.write_gatt_char(U_CMD, bytes([int(n)]), response=True)
            return {'cmd': n}
        out = {'mac': mac, 'cfg': unpack_cfg(await c.read_gatt_char(U_CFG)),
               'live': _live(await c.read_gatt_char(U_LIVE))}
        has_log = any(ch.uuid == U_LOG for s in c.services for ch in s.characteristics)
        if has_log:
            if job['action'] in ('log', 'sync'):
                out['log'] = await _download_log(c, mac)
            else:                               # годинник мітки + стан журналу
                hdr, _ = await read_log(c, since=0xFFFFFFFF)
                out['log'] = _log_state(mac, hdr)
        try:
            import json
            out['info'] = json.loads(bytes(await c.read_gatt_char(U_INFO)).decode('utf-8', 'replace'))
        except Exception:
            out['info'] = None              # прошивка < 1.1
        return out


async def _main():
    global _queue, _loop
    from bleak import BleakScanner
    _queue, _loop = asyncio.Queue(), asyncio.get_running_loop()
    st = {'t': 0.0, 'pkt': None}
    scanner = None
    while True:
        want = bool(bound()) or time.time() < _scan_until
        _auto_read()
        _push_unsent()
        _save_last()
        if want and scanner is None:
            kw = {}
            if sys.platform.startswith('linux'):   # BlueZ: кожен пакет, а не лише змінені дані
                kw['bluez'] = {'filters': {'DuplicateData': True}}
            scanner = BleakScanner(detection_callback=lambda d, a: _on_adv(d, a, st), scanning_mode='active', **kw)
            await scanner.start()
            _scan_mark(True)
        elif not want and scanner is not None:
            await scanner.stop(); scanner = None
            _scan_mark(False)
        try:
            jid = await asyncio.wait_for(_queue.get(), timeout=2)
        except asyncio.TimeoutError:
            continue
        job = _jobs[jid]
        job['state'] = 'running'
        if scanner is not None:             # BlueZ: не сканувати під час з'єднання
            await scanner.stop(); scanner = None
            _scan_mark(False)
        try:
            job['result'] = await asyncio.wait_for(
                _gatt(job), timeout=360 if job['action'] in ('log', 'sync', 'ota') else 60)
            job['state'] = 'done'
            r = job['result']
            if isinstance(r, dict) and r.get('cfg'):
                CFG_CACHE[job['mac']] = {'cfg': r['cfg'], 'info': r.get('info'), 'live': r.get('live'),
                                         'log': r.get('log'), 'ts': time.time()}
        except Exception as e:
            job['err'] = str(e) or type(e).__name__
            job['state'] = 'error'
        job['ts'] = time.time()


def _run():
    while True:
        try:
            asyncio.run(_main())
        except ImportError:
            _log('ext_sensor: бібліотека bleak не встановлена')
            return
        except Exception as e:
            _scan_mark(False)
            _log(f'ext_sensor: {e!r}; retry in 30s')
        time.sleep(30)


def start(log=print):
    global _thread, _log
    _log = log
    with _lock:
        if _thread and _thread.is_alive():
            return
        _thread = threading.Thread(target=_run, name='ext_sensor', daemon=True)
        _thread.start()
        atexit.register(_save_last, True)


# ── API для remote_api (не блокує: з'єднання виконується у потоці модуля) ──────────────
def scan(secs=20):
    """Почати / продовжити пошук і повернути знайдені датчики (найсвіжіші першими)."""
    global _scan_until
    _scan_until = max(_scan_until, time.time() + max(5, min(int(secs), 120)))
    start(_log)
    now = time.time()
    lst = [dict(mac=m, name=e.get('name', ''), rssi=e.get('rssi'), age=int(now - e['ts']),
                airsensor=e['airsensor'], vals=e['vals'])
           for m, e in SEEN.items() if now - e['ts'] < 300]
    lst.sort(key=lambda x: (not x['airsensor'], x['age']))
    return {'scanning': True, 'ext_mac': _ext_mac(), 'bound': bound(), 'list': lst}


def request(action, mac, **kw):
    """action: read | write (cfg={поля}) | cmd (cmd=measure|reboot|defaults|end_config|log_clear)
    | log (забрати журнал). Повертає id завдання."""
    if action not in ('read', 'write', 'cmd', 'log', 'ota'):
        raise ValueError('action: read|write|cmd|log|ota')
    if not re.match(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$', str(mac or '')):
        raise ValueError('mac')
    start(_log)
    for _ in range(50):                     # потік щойно стартував — чекаємо на чергу
        if _loop is not None:
            break
        time.sleep(0.1)
    if _loop is None:
        raise RuntimeError('ext_sensor not running')
    jid = f'{int(time.time() * 1000) % 10**9:x}'
    _jobs[jid] = dict(kw, action=action, mac=str(mac).upper(), state='queued', ts=time.time())
    for k in [k for k, j in _jobs.items() if time.time() - j['ts'] > 600]:
        _jobs.pop(k, None)
    _loop.call_soon_threadsafe(_queue.put_nowait, jid)
    return jid


def _auto_read():
    """Раз на 6 год (і одразу після прив'язки) читаємо налаштування кожного прив'язаного датчика,
    щоб станція, додаток і сервер бачили режими роботи. По одному, коли черга порожня."""
    if _queue is None or not _queue.empty() or any(j['state'] in ('queued', 'running') for j in _jobs.values()):
        return
    now = time.time()
    for mac in bound():
        c = CFG_CACHE.get(mac)
        tried = _auto_tried.get(mac, 0)
        seen = SEEN.get(mac)
        if not seen or now - seen.get('ts', 0) > 120 or now - tried < 600:   # не чути — не пробуємо
            continue
        # журнал: мітка мала перерву у зв'язку (> 20 хв) або минуло 6 год від останнього
        lg = (c or {}).get('log') or {}
        gap = seen.get('gap_from') and seen.get('gap', 0) > 600
        log_due = lg.get('period_min') and now - lg.get('ts', 0) > CFG_MAX_AGE
        if not c or now - c['ts'] > CFG_MAX_AGE or gap or log_due:
            _auto_tried[mac] = now
            seen.pop('gap_from', None)
            jid = f'auto{int(now) % 10**6:x}'
            _jobs[jid] = dict(action='sync', mac=mac, state='queued', ts=now)
            _queue.put_nowait(jid)
            return


_auto_tried = {}


def summary():
    """Прив'язані датчики для state.ext: дані, сигнал, налаштування (з кешу GATT)."""
    _load_last()                            # після перезапуску — останні збережені значення (застарілі)
    now = time.time()
    out = []
    for mac in bound():
        e = SEEN.get(mac) or {}
        v = dict(e.get('vals') or {})
        c = CFG_CACHE.get(mac) or {}
        cfg = dict(c.get('cfg') or {})
        info = c.get('info') or {}
        d = {'mac': mac, 'name': e.get('name') or cfg.get('name') or '', 'outdoor': mac == outdoor_mac(),
             'sensor': v.pop('sensor', None) or info.get('sensor'), 'fw': v.pop('fw', None) or info.get('fw'),
             'rssi': e.get('rssi'),
             'vals': {k: x for k, x in v.items() if k not in ('params', 'parts', 'period')},
             'params': v.get('params') or [p[0] for p in info.get('params') or []]}
        d.update(link(mac, now))            # last, age, pkt_s, miss, link
        d.update(dict({'label': None}, **meta(mac)))    # room, kind, label (null — назву ще не давали)
        if cfg:
            d['cfg'] = cfg
            d['cfg_age'] = int(now - c['ts'])
        if c.get('log'):
            d['log'] = {k: c['log'].get(k) for k in ('n', 'cap', 'period_min', 'clock', 'got', 'ts', 'new')}
        fv = fw_image()[0]
        if fv:                              # прошивка для оновлення по Bluetooth (мітки ≥ 1.9)
            d['fw_avail'] = fv
        if info.get('chip'):                # прошивка ≥ 2.0: що відповіло на шині (діагностика датчика)
            d['chip'], d['i2c'] = info.get('chip'), info.get('i2c')
            if (d.get('sensor') or 'none') == 'none':
                d['chip_hint'] = chip_hint(info.get('chip'), info.get('i2c'))
        if isinstance(info.get('batt'), dict):   # прошивка ≥ 2.2: тип батарейки, витрачено, прогноз
            d['batt'] = info['batt']
        if info.get('pwr'):                 # прошивка ≥ 1.5: живлення і причина перезапуску
            d['pwr'], d['rst'] = info.get('pwr'), info.get('rst')
        try:
            import db
            ev = db.ext_log_events(mac, 6)
            if ev:
                d['events'] = ev            # [[ts, код, деталь, додатково], ...] новіші першими
        except Exception:
            pass
        out.append(d)
    return out


def live_tags(max_age=600):
    """Прив'язані мітки з даними за max_age (для картки «Надворі» по черзі):
    [{mac, name, title, outdoor, vals, ts, link, room, kind}]; title — назва для екрана (nice_name); ts — коли станція востаннє чула мітку."""
    now, outm, out = time.time(), outdoor_mac(), []
    for mac in bound():
        e = SEEN.get(mac) or {}
        if e.get('ts') and now - e['ts'] < max_age and e.get('vals'):
            c = (CFG_CACHE.get(mac) or {}).get('cfg') or {}
            ln = link(mac, now)
            name = e.get('name') or c.get('name') or ''
            out.append(dict(meta(mac), mac=mac, name=name, title=nice_name(mac, name), outdoor=mac == outm,
                            vals=dict(e['vals']), ts=e['ts'], link=ln['link'], miss=ln['miss']))
    return out


def bind(mac, outdoor=False, room=None, kind=None):
    """Прив'язати датчик. Перший або з outdoor=True — стає «Надворі». room / kind — одразу призначення."""
    mac = str(mac or '').upper()
    if not MAC_RE.match(mac):
        raise ValueError('mac')
    if kind is not None and kind not in KINDS:
        raise ValueError('kind: room|outdoor|carry')
    cur = bound()
    allm = {x: meta(x) for x in cur}       # типові призначення фіксуємо до зміни ext_mac
    main = _ext_mac()
    if outdoor or not main:
        main = mac
    more = [m for m in cur if m != main]
    if mac != main and mac not in more:
        more.append(mac)
    m = allm.setdefault(mac, {'room': '', 'kind': 'room'})
    if mac == main and (outdoor or mac not in cur):     # мітка «Надворі» — надворі
        m['kind'] = 'outdoor'
        m['room'] = m['room'] or 'Надворі'
    if kind is not None:
        m['kind'] = kind
    if room is not None:
        m['room'] = ' '.join(str(room).split())[:24]
    remote_api.set_setting('ext_mac', main)
    remote_api.set_setting('ext_macs', ','.join(more[:8]))
    _save_meta(allm)
    reload_macs()
    start(_log)
    return {'ext_mac': _ext_mac(), 'bound': bound()}


def unbind(mac):
    mac = str(mac or '').upper()
    cur = [m for m in bound() if m != mac]
    main = _ext_mac()
    if main == mac:
        main = cur[0] if cur else ''
    remote_api.set_setting('ext_mac', main)
    remote_api.set_setting('ext_macs', ','.join(m for m in cur if m != main))
    reload_macs()
    CFG_CACHE.pop(mac, None)
    _LAST.pop(mac, None)
    if mac in _meta_all():
        _save_meta({k: v for k, v in _meta_all().items() if k != mac})
    return {'ext_mac': main, 'bound': bound()}


# ── журнал: зберігання на станції і досилання на сервер ─────────────────────
def _cursors():
    import json
    try:
        return json.loads(remote_api.get_setting('ext_log_cur', '') or '{}')
    except Exception:
        return {}


def _log_state(mac, hdr, new=0):
    return {'n': hdr['next'] - hdr['first'], 'cap': 3302, 'period_min': hdr['period_min'],
            'clock': hdr['clock'], 'first': hdr['first'], 'next': hdr['next'],
            'got': _cursors().get(mac, 0), 'new': new, 'ts': time.time()}


async def _download_log(c, mac):
    """Забрати з мітки записи, яких станція ще не має, і зберегти їх (ext_log у data.db)."""
    import json
    import db
    cur = _cursors()
    since = int(cur.get(mac, 0))
    hdr, _ = await read_log(c, since=0xFFFFFFFF)          # годинник + межі журналу
    if since > hdr['next'] or since < hdr['first']:
        since = hdr['first'] if since > hdr['next'] else since   # мітку стерли / перепрошили
    hdr, recs = await read_log(c, since=since)
    # «старі» записи без часу, які не прив'язати до годинника, пропускаємо
    rows = [(mac, int(r['ts']), r['seq'], json.dumps({k: r[k] for k in LOG_KEYS + ('_ev',) if k in r}),
             int(r['approx'])) for r in recs if r.get('ts')]
    for r in recs:
        if r.get('_ev') and r['_ev'][0] != 1:
            _log(f'ext_sensor: {mac} подія {r["_ev"]}')
    db.ext_log_add(rows)
    cur = _cursors()
    cur[mac] = hdr['next']
    remote_api.set_setting('ext_log_cur', json.dumps(cur))
    _log(f'ext_sensor: {mac} журнал: +{len(rows)} записів (seq {since}..{hdr["next"] - 1})')
    return _log_state(mac, hdr, new=len(rows))


_push = {'t': 0.0}


def _push_unsent():
    """Раз на 2 хв: недосланні записи журналу → сервер (cloud_link, топік samples)."""
    if time.time() - _push['t'] < 120:
        return
    _push['t'] = time.time()
    try:
        import db
        import cloud_link
        rows = db.ext_log_unsent(500)
        if not rows:
            return
        main = _ext_mac()
        tags = {}
        import json
        for rid, mac, ts, seq, data, approx in rows:
            t = tags.setdefault(mac, {'mac': mac, 'rows': [],
                                      'prefix': 'out_' if mac == main else 'x' + mac.replace(':', '')[-4:].lower() + '_'})
            t['rows'].append([seq, ts, json.loads(data)])
        if cloud_link.publish_samples(tags=list(tags.values())):
            db.ext_log_mark_sent([r[0] for r in rows])
            _push['t'] = 0.0 if len(rows) == 500 else _push['t']
    except Exception as e:
        _log(f'ext_sensor: push log: {e}')


def log_rows(mac, hours=24 * 7, limit=5000):
    """Записи журналу мітки зі станції: [[ts, {параметри}, approx], ...]."""
    import json
    import db
    return [[ts, json.loads(d), bool(a)] for ts, d, a in db.ext_log_query(str(mac).upper(), hours, limit)]


def job(jid):
    j = _jobs.get(str(jid))
    if not j:
        raise ValueError('unknown_job')
    return {k: j[k] for k in ('state', 'result', 'err', 'action', 'mac', 'phase', 'progress', 'to') if k in j}
