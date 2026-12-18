"""Read / change AirSensor settings over BLE (device must be in its config window:
first 2 minutes after power-on, or after the reed switch is closed).

    python airsensor_cfg.py                      # find sensor, print config + live data
    python airsensor_cfg.py meas_period_s=60 led_mode=1 name=Balkon tx_power=0x19
    python airsensor_cfg.py --cmd 3              # 1 measure, 2 reboot, 3 defaults, 4 end config
    python airsensor_cfg.py --addr E2:00:E1:16:E7:EB ...
"""
import argparse
import asyncio
import struct

from bleak import BleakClient, BleakScanner

BASE = '6e5a{:04x}-7b1c-4f3a-9a52-415253454e53'
U_CFG, U_LIVE, U_CMD, U_INFO = (BASE.format(i) for i in (1, 2, 3, 4))
CFG_FMT = '<BBHHBBBBHHHH12sBB'          # firmware >= 1.2 (32 bytes); 1.0/1.1 used the first 16
CFG_FIELDS = ['version', 'led_mode', 'adv_interval_ms', 'meas_period_s', 'tx_power', 'conn_mode',
              'gas_enable', 'conn_window_s', 'batt_min_mv', 'batt_max_mv', 'heater_temp_c',
              'send_mask', 'name', 'batt_low_pct', 'reserved']
V1_FMT, V1_FIELDS = '<BBHHBBBBHHH', CFG_FIELDS[:11]


def unpack_cfg(b):
    if len(b) >= 32:
        d = dict(zip(CFG_FIELDS, struct.unpack(CFG_FMT, b[:32])))
        d['name'] = d['name'].split(b'\0')[0].decode('ascii', 'replace')
        return d
    return dict(zip(V1_FIELDS, struct.unpack(V1_FMT, b[:16])))


def pack_cfg(d):
    if 'send_mask' not in d:
        return struct.pack(V1_FMT, *(d[f] for f in V1_FIELDS))
    v = dict(d, name=str(d['name']).encode('ascii', 'replace')[:11])
    return struct.pack(CFG_FMT, *(v[f] for f in CFG_FIELDS))
SENS = {0: 'none', 1: 'BME680', 2: 'BME688', 3: 'BME690', 4: 'BME280', 5: 'BMP280'}


def live(b):
    t, fl, tc, hc, p, g, v = struct.unpack('<BBhHIIH', b)
    return {'sensor': SENS.get(t, t), 'valid': bool(fl & 1), 'temp_C': tc / 100, 'hum_%': hc / 100,
            'press_hPa': p / 100, 'gas_ohm': g if fl & 4 else None, 'vdd_V': v / 1000}


async def main(a):
    want = (a.addr or '').upper()
    dev = await BleakScanner.find_device_by_filter(
        lambda d, ad: d.address.upper() == want if want else
        (ad.local_name or d.name or '').startswith('AirSens') or
        ad.manufacturer_data.get(0xFFFF, b'')[:2] == b'AS', timeout=30)
    if not dev:
        raise SystemExit('AirSensor not found (is it in config window?)')
    print('device:', dev.address, dev.name)
    async with BleakClient(dev, timeout=30) as c:
        cfg = unpack_cfg(await c.read_gatt_char(U_CFG))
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
                cfg[k] = v if k == 'name' else int(v, 0)
            await c.write_gatt_char(U_CFG, pack_cfg(cfg), response=True)
            await asyncio.sleep(1.0)
            print('saved :', unpack_cfg(await c.read_gatt_char(U_CFG)))
        if a.cmd is not None:
            await c.write_gatt_char(U_CMD, bytes([a.cmd]), response=True)
            print('cmd sent', a.cmd)


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--addr')
    ap.add_argument('--cmd', type=int)
    ap.add_argument('set', nargs='*', help='field=value')
    asyncio.run(main(ap.parse_args()))
