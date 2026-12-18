"""Listen for AirSensor BTHome v2 adverts from a PC (Windows/Linux/macOS).

    pip install bleak
    python scan_airsensor.py [seconds]

Prints name, address, RSSI and decoded values for every AirSens-* advert.
"""
import asyncio
import struct
import sys
import time

from bleak import BleakScanner

BTHOME = '0000fcd2-0000-1000-8000-00805f9b34fb'
OBJ = {0x00: ('packet', 1, False, 1), 0x01: ('battery_%', 1, False, 1),
       0x02: ('temp_C', 2, True, 0.01), 0x03: ('hum_%', 2, False, 0.01),
       0x04: ('press_hPa', 3, False, 0.01), 0x05: ('lux', 3, False, 0.01), 0x08: ('dew_C', 2, True, 0.01),
       0x0C: ('vdd_V', 2, False, 0.001), 0x0D: ('pm2_5', 2, False, 1), 0x0E: ('pm10', 2, False, 1),
       0x12: ('co2', 2, False, 1), 0x13: ('tvoc', 2, False, 1), 0x15: ('batt_low', 1, False, 1)}
CAPS = ('battery', 'temperature', 'humidity', 'pressure', 'voltage', 'gas_resistance', 'tvoc', 'co2',
        'illuminance', 'pm2_5', 'pm10', 'dewpoint', 'battery_low')
SENS = {0: 'none', 1: 'BME680', 2: 'BME688', 3: 'BME690', 4: 'BME280', 5: 'BMP280'}


def bthome(d):
    out, i = {}, 1
    while i < len(d):
        oid = d[i]; i += 1
        if oid not in OBJ:
            out['?'] = d[i - 1:].hex(); break
        n, sz, sg, mul = OBJ[oid]
        out[n] = round(int.from_bytes(d[i:i + sz], 'little', signed=sg) * mul, 3); i += sz
    return out


async def main(secs):
    seen = {}

    def cb(dev, adv):
        sd = adv.service_data.get(BTHOME)
        name = adv.local_name or dev.name or ''
        md = adv.manufacturer_data.get(0xFFFF)
        if not sd and not name.startswith('AirSens') and not (md and md[:2] == b'AS'):
            return
        vals = bthome(bytes(sd)) if sd else {}
        if md and md[:2] == b'AS' and len(md) >= 14 and md[2] == 1:   # self-description, v1
            _, fw, st, parts, period, caps, gas = struct.unpack('<BBBBHHI', md[2:14])
            vals.update(sensor=SENS.get(st, st), fw=f'{fw >> 4}.{fw & 15}', period_s=period, parts=parts,
                        params=[c for b, c in enumerate(CAPS) if caps >> b & 1])
            if caps & 0x20:
                vals['gas_ohm'] = gas
        key = (dev.address, vals.get('packet'))
        if key in seen:
            return
        seen[key] = 1
        print(f'{time.strftime("%H:%M:%S")} {name:14s} {dev.address} rssi={adv.rssi:4d} {vals}', flush=True)

    async with BleakScanner(detection_callback=cb, scanning_mode='active'):
        await asyncio.sleep(secs)
    if not seen:
        print('no AirSensor adverts heard')


if __name__ == '__main__':
    asyncio.run(main(float(sys.argv[1]) if len(sys.argv) > 1 else 40))
