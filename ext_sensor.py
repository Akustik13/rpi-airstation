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
import struct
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
        'illuminance', 'pm2_5', 'pm10', 'dewpoint')
SENSORS = {0: 'none', 1: 'BME680', 2: 'BME688', 3: 'BME690', 4: 'BME280', 5: 'BMP280'}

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


async def _scan(mac):
    from bleak import BleakScanner
    state = {'t': 0.0, 'vals': {}, 'pkt': None}

    def cb(dev, adv):
        if dev.address.upper() != mac:
            return
        vals = parse_adv(adv)
        pkt = vals.pop('packet', None)
        if not vals or (pkt is not None and pkt == state['pkt']):
            return
        state['pkt'] = pkt
        state['vals'].update(vals)          # частини з кількох пакетів зливаються
        if time.time() - state['t'] < 5:
            return
        state['t'] = time.time()
        merged = dict(state['vals'])
        merged['rssi'] = adv.rssi
        remote_api.set_outdoor(merged)

    async with BleakScanner(detection_callback=cb, scanning_mode='active'):
        while True:
            await asyncio.sleep(3600)


def _run():
    mac = remote_api.get_setting('ext_mac', '').upper()
    while True:
        try:
            asyncio.run(_scan(mac))
        except ImportError:
            _log('ext_sensor: бібліотека bleak не встановлена')
            return
        except Exception as e:
            _log(f'ext_sensor: {e!r}; retry in 30s')
        time.sleep(30)


def start(log=print):
    global _thread, _log
    _log = log
    if _thread and _thread.is_alive():
        return
    _thread = threading.Thread(target=_run, name='ext_sensor', daemon=True)
    _thread.start()
