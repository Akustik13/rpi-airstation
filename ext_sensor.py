"""ext_sensor.py — зовнішній датчик (STM32 + BLE) у форматі BTHome v2 (docs/PROTOCOL.md §7).

Вмикається, коли в налаштуваннях задано ext_mac (MAC датчика, напр. AA:BB:CC:DD:EE:FF).
Потрібна бібліотека:  pip3 install --break-system-packages bleak
Слухає рекламні пакети (без з'єднання) і передає дані в remote_api.set_outdoor().
"""
import asyncio
import struct
import threading
import time

import remote_api

BTHOME_UUID = '0000fcd2-0000-1000-8000-00805f9b34fb'
# id -> (назва, розмір, знаковий, множник)
OBJECTS = {
    0x00: ('packet', 1, False, 1),
    0x01: ('battery', 1, False, 1),
    0x02: ('temperature', 2, True, 0.01),
    0x03: ('humidity', 2, False, 0.01),
    0x04: ('pressure', 3, False, 0.01),
    0x0C: ('voltage', 2, False, 0.001),
    0x12: ('co2', 2, False, 1),
    0x2E: ('humidity', 1, False, 1),
    0x45: ('temperature', 2, True, 0.1),
}
_log = print
_thread = None


def parse_bthome(data: bytes) -> dict:
    """Розбирає Service Data BTHome v2 (без шифрування). Невідомі id — зупинка розбору."""
    if not data or data[0] & 0x01:          # bit0 = encrypted — не підтримуємо
        return {}
    out, i = {}, 1
    while i < len(data):
        oid = data[i]; i += 1
        if oid not in OBJECTS:
            break
        name, size, signed, mul = OBJECTS[oid]
        raw = data[i:i + size]; i += size
        if len(raw) < size:
            break
        v = int.from_bytes(raw, 'little', signed=signed)
        out[name] = round(v * mul, 3)
    out.pop('packet', None)
    return out


async def _scan(mac):
    from bleak import BleakScanner
    last = {'t': 0.0}

    def cb(dev, adv):
        if dev.address.upper() != mac:
            return
        sd = adv.service_data.get(BTHOME_UUID)
        if not sd:
            return
        vals = parse_bthome(bytes(sd))
        if not vals or time.time() - last['t'] < 5:
            return
        last['t'] = time.time()
        vals['rssi'] = adv.rssi
        remote_api.set_outdoor(vals)

    async with BleakScanner(detection_callback=cb):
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
