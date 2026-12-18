"""Read / change AirSensor settings over BLE (device must be in its config window:
first 2 minutes after power-on, or after the reed switch is closed).

    python airsensor_cfg.py                      # find sensor, print config + live data
    python airsensor_cfg.py meas_period_s=60 led_mode=1 name=Balkon tx_power=0x19
    python airsensor_cfg.py --cmd 3              # 1 measure, 2 reboot, 3 defaults, 4 end config, 5 clear log
    python airsensor_cfg.py log_period_min=10    # data logger every 10 min (0 = off), fw >= 1.3
    python airsensor_cfg.py --log log.csv        # download the data logger (also sets the tag clock)
    python airsensor_cfg.py --addr E2:00:E1:16:E7:EB ...
"""
import argparse
import asyncio
import csv
import struct
import time

from bleak import BleakClient, BleakScanner

BASE = '6e5a{:04x}-7b1c-4f3a-9a52-415253454e53'
U_CFG, U_LIVE, U_CMD, U_INFO, U_LOG = (BASE.format(i) for i in (1, 2, 3, 4, 5))
CFG_FMT = '<BBHHBBBBHHHH12sBB'          # firmware >= 1.2 (32 bytes); 1.0/1.1 used the first 16
CFG_FIELDS = ['version', 'led_mode', 'adv_interval_ms', 'meas_period_s', 'tx_power', 'conn_mode',
              'gas_enable', 'conn_window_s', 'batt_min_mv', 'batt_max_mv', 'heater_temp_c',
              'send_mask', 'name', 'batt_low_pct', 'log_period_min']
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


# ── data logger (fw >= 1.3), PROTOCOL.md §7 ──────────────────────────────────
LOG_HDR = '<IIIBBBBII'          # first, next, start, n, rec_size, period_min, flags, uptime_s, unix_now
LOG_REC = '<IhH3sBHBB'          # t, T×100, RH×100, P Pa u24, flags, gas/100 Ohm, batt %, (VDD-1500)/10
F_UNIX, F_TP, F_HUM, F_GAS, F_BOOT = 1, 2, 4, 8, 0x80


def parse_log_page(b):
    first, nxt, start, n, rs, per, fl, up, unix = struct.unpack_from(LOG_HDR, b)
    hdr = dict(first=first, next=nxt, start=start, n=n, period_min=per, clock=bool(fl & 1),
               uptime=up, unix=unix)
    recs = []
    for i in range(n):
        o = 24 + i * rs
        if o + 16 > len(b):
            break
        t, tc, hc, p3, f, g, bp, vd = struct.unpack_from(LOG_REC, b, o)
        if f == 0xFF:                   # incomplete / missing record
            continue
        r = {'seq': start + i, 't': t, 'flags': f, 'battery': bp}
        if vd:
            r['voltage'] = round((1500 + vd * 10) / 1000, 2)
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
    """Unix time for every record: 'ts' and 'approx' (True when the tag clock was not set).
    Records without a clock are counted from boot; the current boot is placed with the
    header (uptime, unix), older boots are placed just before the next known record."""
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
        last = si == len(segs) - 1 and hdr.get('unix')
        # offset (unix - uptime) for this boot: from the header, from the first record with
        # a clock (its uptime ≈ previous record + period), or from the next boot
        off, approx = None, False
        if last:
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


async def read_log(c, since=0, sync=True):
    """All records from seq `since` (and set the tag clock). Returns (header, records)."""
    seq, out, hdr = since, [], None
    while True:
        await c.write_gatt_char(U_LOG, struct.pack('<II', seq, int(time.time()) if sync else 0), response=True)
        hdr, recs = parse_log_page(await c.read_gatt_char(U_LOG))
        out += recs
        seq = hdr['start'] + hdr['n']
        if hdr['n'] == 0 or seq >= hdr['next']:
            return hdr, log_times(out, hdr)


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
        if a.log:
            t0 = time.time()
            hdr, recs = await read_log(c, a.since)
            print(f"log   : {len(recs)} records (seq {hdr['first']}..{hdr['next'] - 1}), "
                  f"every {hdr['period_min']} min, {time.time() - t0:.1f} s")
            cols = ['seq', 'time', 'approx', 'temperature', 'humidity', 'pressure', 'battery', 'voltage',
                    'gas_resistance']
            with open(a.log, 'w', newline='') as f:
                w = csv.writer(f)
                w.writerow(cols)
                for r in recs:
                    tm = time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(r['ts'])) if r.get('ts') else ''
                    w.writerow([r['seq'], tm, int(r['approx'])] + [r.get(k, '') for k in cols[3:]])
            print('saved :', a.log)
        if a.cmd is not None:
            await c.write_gatt_char(U_CMD, bytes([a.cmd]), response=True)
            print('cmd sent', a.cmd)


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--addr')
    ap.add_argument('--cmd', type=int)
    ap.add_argument('--log', metavar='CSV', help='download the data logger to a CSV file')
    ap.add_argument('--since', type=int, default=0, help='first record (seq) to download')
    ap.add_argument('set', nargs='*', help='field=value')
    asyncio.run(main(ap.parse_args()))
