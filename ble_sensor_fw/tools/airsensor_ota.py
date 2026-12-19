"""Update the AirSensor tag firmware over Bluetooth (fw >= 1.9, tag flashed once with the OTA loader).

    python airsensor_ota.py --addr E2:00:E1:16:E7:EB ../build/AirSensor.bin

1. connect to the tag, command 8: it reboots into the loader, which advertises as "STM_OTA" on the tag
   address with the top byte ^ 0x10 (E2:00:E1:16:E7:EB -> F2:00:E1:16:E7:EB);
2. ST OTA service (0000fe20-cc7a-482a-984a-7f2ed5b3e58f): write "application upload at 0x007000" to
   fe22 (the loader erases the 28 app pages), the image in chunks to fe24, then "upload finished";
   the loader indicates "reboot confirmed" on fe23 and boots the new image;
3. the image ends with a magic word the loader checks: an incomplete upload keeps the tag in the loader,
   so run this again (the loader can also be found by `--loader`). Data log and settings are kept.
The same loader works with ST's "ST BLE Sensor" phone app (Firmware upgrade, address 0x7000).
"""
import argparse
import asyncio
import struct
import time

from bleak import BleakClient, BleakScanner

U_CMD = '6e5a0003-7b1c-4f3a-9a52-415253454e53'
U_INFO = '6e5a0004-7b1c-4f3a-9a52-415253454e53'
OTA_BASE = '0000fe22-8e22-4541-9d4c-21edae82ed19'
OTA_CONF = '0000fe23-8e22-4541-9d4c-21edae82ed19'
OTA_RAW = '0000fe24-8e22-4541-9d4c-21edae82ed19'
CMD_OTA = 8
APP_START, APP_END, MAGIC = 0x08007000, 0x08015000, 0x94448A29
UPLOAD, FINISHED = 0x02, 0x07


def check_image(img):
    """The AirSensor app linked for the loader: vectors at 0x08007000, magic-word pointer at +0x140."""
    if len(img) < 0x200 or len(img) > APP_END - APP_START:
        raise ValueError(f'image size {len(img)} B: must be 512 B .. {APP_END - APP_START} B')
    sp, reset = struct.unpack_from('<II', img, 0)
    ptr, = struct.unpack_from('<I', img, 0x140)
    if not (0x20000000 <= sp <= 0x20030000 and APP_START < reset < APP_START + len(img)):
        raise ValueError('not an image for 0x08007000 (build AirSensor fw >= 1.9: build/AirSensor.bin)')
    off = ptr - APP_START
    if not (0 < off <= len(img) - 4) or struct.unpack_from('<I', img, off)[0] != MAGIC:
        raise ValueError('no OTA magic word in the image')
    return img + b'\xff' * (-len(img) % 8)


def loader_addr(mac):
    b = mac.upper().split(':')
    return ':'.join([f'{int(b[0], 16) ^ 0x10:02X}'] + b[1:])


async def find(addr, timeout):
    want = addr.upper()
    return await BleakScanner.find_device_by_filter(lambda d, ad: d.address.upper() == want, timeout=timeout)


async def enter_loader(mac, log):
    dev = await find(mac, 30)
    if not dev:
        return False
    async with BleakClient(dev, timeout=30) as c:
        try:
            log('tag:', (await c.read_gatt_char(U_INFO)).decode()[:60], '...')
        except Exception:
            pass
        try:
            await c.write_gatt_char(U_CMD, bytes([CMD_OTA]), response=True)
        except Exception as e:                  # the tag may drop the link before the write response
            log('tag: link closed', e)
    log('tag: reboot into the loader')
    return True


async def upload(addr, img, log, pace=0.012):
    for attempt in range(2):
        dev = await find(addr, 40)
        if not dev:
            raise RuntimeError(f'loader {addr} not found')
        if await _send(dev, img, log, pace):
            return
        log('loader dropped the link to erase the app with the radio idle: reconnecting')
        await asyncio.sleep(2)
    raise RuntimeError('loader keeps dropping the link: run again')


async def _send(dev, img, log, pace):
    """False: the loader (v7.11+) dropped the link after the first command to erase; send it again."""
    done = asyncio.Event()
    async with BleakClient(dev, timeout=30) as c:
        await c.start_notify(OTA_CONF, lambda _h, d: d[:1] == b'\x01' and done.set())
        chunk = max(20, min(244, (c.mtu_size or 23) - 3)) // 4 * 4
        await c.write_gatt_char(OTA_BASE, bytes([UPLOAD, 0x00, 0x70, 0x00]), response=False)
        await asyncio.sleep(2.5)                              # an old loader erases 28 pages right here
        if not c.is_connected:
            return False
        t0 = time.time()
        for i in range(0, len(img), chunk):
            await c.write_gatt_char(OTA_RAW, img[i:i + chunk], response=False)
            await asyncio.sleep(pace)
            if i // chunk % 40 == 0:
                log(f'upload: {i * 100 // len(img)} %')
        await asyncio.sleep(0.5)
        await c.write_gatt_char(OTA_BASE, bytes([FINISHED, 0, 0, 0]), response=False)
        try:
            await asyncio.wait_for(done.wait(), 10)
        except asyncio.TimeoutError:
            raise RuntimeError('loader did not confirm (image dropped): run again')
        log(f'upload: {len(img)} B in {time.time() - t0:.1f} s, chunk {chunk} B, tag reboots')
    return True


async def main(a):
    img = check_image(open(a.image, 'rb').read())
    mac = a.addr.upper()
    if not a.loader and not await enter_loader(mac, print):
        raise SystemExit(f'tag {mac} not found')
    await upload(loader_addr(mac), img, print, a.pace)
    await asyncio.sleep(3)
    dev = await find(mac, 40)
    if not dev:
        raise SystemExit('the tag did not come back with the new firmware')
    async with BleakClient(dev, timeout=30) as c:
        print('tag:', (await c.read_gatt_char(U_INFO)).decode()[:80], '...')


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--addr', required=True, help='tag address, e.g. E2:00:E1:16:E7:EB')
    ap.add_argument('--loader', action='store_true', help='the tag already runs the loader (failed update)')
    ap.add_argument('--pace', type=float, default=0.012, help='pause between chunks, s')
    ap.add_argument('image', help='build/AirSensor.bin')
    asyncio.run(main(ap.parse_args()))
