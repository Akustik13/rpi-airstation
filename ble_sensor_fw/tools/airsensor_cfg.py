"""Read / change AirSensor settings over BLE (device must be in its config window:
first 2 minutes after power-on, or after the reed switch is closed).

    python airsensor_cfg.py                      # find sensor, print config + live data
    python airsensor_cfg.py meas_period_s=60 led_mode=1
    python airsensor_cfg.py --cmd 3              # 1 measure, 2 reboot, 3 defaults, 4 end config
    python airsensor_cfg.py --addr E2:00:E1:16:E7:EB ...
"""
import argparse
import asyncio
import struct

from bleak import BleakClient, BleakScanner

BASE = '6e5a{:04x}-7b1c-4f3a-9a52-415253454e53'
U_CFG, U_LIVE, U_CMD, U_INFO = (BASE.format(i) for i in (1, 2, 3, 4))
CFG_FMT = '<BBHHBBBBHHH'
CFG_FIELDS = ['version', 'led_mode', 'adv_interval_ms', 'meas_period_s', 'tx_power', 'conn_mode',
              'gas_enable', 'conn_window_s', 'batt_min_mv', 'batt_max_mv', 'heater_temp_c']
SENS = {0: 'none', 1: 'BME680', 2: 'BME688', 3: 'BME690', 4: 'BME280', 5: 'BMP280'}


def live(b):
    t, fl, tc, hc, p, g, v = struct.unpack('<BBhHIIH', b)
    return {'sensor': SENS.get(t, t), 'valid': bool(fl & 1), 'temp_C': tc / 100, 'hum_%': hc / 100,
            'press_hPa': p / 100, 'gas_ohm': g if fl & 4 else None, 'vdd_V': v / 1000}


async def main(a):
    want = (a.addr or '').upper()
    dev = await BleakScanner.find_device_by_filter(
        lambda d, ad: d.address.upper() == want if want else
        (ad.local_name or d.name or '').startswith('AirSens'), timeout=30)
    if not dev:
        raise SystemExit('AirSensor not found (is it in config window?)')
    print('device:', dev.address, dev.name)
    async with BleakClient(dev, timeout=30) as c:
        cfg = dict(zip(CFG_FIELDS, struct.unpack(CFG_FMT, await c.read_gatt_char(U_CFG))))
        print('config:', cfg)
        print('live  :', live(await c.read_gatt_char(U_LIVE)))
        try:
            print('info  :', (await c.read_gatt_char(U_INFO)).decode())
        except Exception as e:      # firmware < 1.1
            print('info  : n/a', e)
        if a.set:
            for kv in a.set:
                k, v = kv.split('=', 1)
                if k not in cfg:
                    raise SystemExit(f'unknown field {k}')
                cfg[k] = int(v, 0)
            await c.write_gatt_char(U_CFG, struct.pack(CFG_FMT, *(cfg[f] for f in CFG_FIELDS)), response=True)
            await asyncio.sleep(1.0)
            print('saved :', dict(zip(CFG_FIELDS, struct.unpack(CFG_FMT, await c.read_gatt_char(U_CFG)))))
        if a.cmd is not None:
            await c.write_gatt_char(U_CMD, bytes([a.cmd]), response=True)
            print('cmd sent', a.cmd)


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--addr')
    ap.add_argument('--cmd', type=int)
    ap.add_argument('set', nargs='*', help='field=value')
    asyncio.run(main(ap.parse_args()))
