"""ble_server.py — BLE-сервер керування AirStation (Nordic UART Service + JSON).

Працює через BlueZ: основний шлях — ble_dbus.py (python3-dbus + python3-gi, вже є на
Raspberry Pi OS, нічого ставити не треба); запасний — бібліотека `bless` (pip).
Телефон пише JSON-рядки (закінчуються '\n') у RX, станція відповідає в TX (notify).
Протокол — docs/PROTOCOL.md. Запускається з remote_api.start() у фоновому потоці.
"""
import asyncio
import json
import threading
import time

import remote_api

SERVICE_UUID = '6e400001-b5a3-f393-e0a9-e50e24dcca9e'
RX_UUID = '6e400002-b5a3-f393-e0a9-e50e24dcca9e'   # телефон -> станція (write)
TX_UUID = '6e400003-b5a3-f393-e0a9-e50e24dcca9e'   # станція -> телефон (notify)

IDLE_TIMEOUT = 90       # без жодного запису за цей час — припиняємо підписку
_log = print
_thread = None


class _Server:
    def __init__(self, loop):
        from bless import BlessServer
        self.loop = loop
        name = remote_api.get_setting('ble_name', remote_api.NAME) or remote_api.NAME
        self.server = BlessServer(name=name, loop=loop)
        self.server.read_request_func = self._on_read
        self.server.write_request_func = self._on_write
        self.rx_buf = bytearray()
        self.session = remote_api.Session('ble')
        self.out_q = asyncio.Queue()
        try:
            self.chunk = max(20, min(int(remote_api.get_setting('ble_chunk', '180')), 500))
        except ValueError:
            self.chunk = 180

    async def setup(self):
        from bless import GATTCharacteristicProperties as P, GATTAttributePermissions as A
        await self.server.add_new_service(SERVICE_UUID)
        await self.server.add_new_characteristic(
            SERVICE_UUID, RX_UUID, P.write | P.write_without_response, None, A.writeable)
        await self.server.add_new_characteristic(
            SERVICE_UUID, TX_UUID, P.notify | P.read, None, A.readable)
        await self.server.start()
        _log(f'ble_server: advertising as "{self.server.name}"')

    # ── BlueZ колбеки (викликаються з потоку bless/dbus) ──
    def _on_read(self, characteristic, **kw):
        return characteristic.value

    def _on_write(self, characteristic, value, **kw):
        if str(characteristic.uuid).lower() != RX_UUID:
            return
        self.loop.call_soon_threadsafe(self._feed, bytes(value))

    def _feed(self, data):
        self.rx_buf += data
        if len(self.rx_buf) > 8192:          # захист від сміття без '\n'
            self.rx_buf.clear()
            return
        while b'\n' in self.rx_buf:
            line, _, rest = self.rx_buf.partition(b'\n')
            self.rx_buf = bytearray(rest)
            line = line.strip()
            if not line:
                continue
            if self.session.last_rx and time.time() - self.session.last_rx > IDLE_TIMEOUT:
                # новий клієнт після довгої паузи — скидаємо авторизацію
                self.session = remote_api.Session('ble')
            resp = remote_api.handle(line, self.session)
            self.out_q.put_nowait(resp)

    async def _send(self, obj):
        data = (json.dumps(obj, ensure_ascii=False, separators=(',', ':')) + '\n').encode('utf-8')
        ch = self.server.get_characteristic(TX_UUID)
        for i in range(0, len(data), self.chunk):
            ch.value = bytearray(data[i:i + self.chunk])
            self.server.update_value(SERVICE_UUID, TX_UUID)
            await asyncio.sleep(0.015)       # не переповнювати чергу BlueZ

    async def run(self):
        await self.setup()
        next_push = 0.0
        while True:
            try:
                obj = await asyncio.wait_for(self.out_q.get(), timeout=0.5)
                await self._send(obj)
            except asyncio.TimeoutError:
                pass
            s = self.session
            if s.sub_interval and time.time() - s.last_rx > IDLE_TIMEOUT:
                s.sub_interval = 0
            if s.sub_interval and time.time() >= next_push:
                next_push = time.time() + s.sub_interval
                try:
                    await self._send({'ev': 'state', 'data': remote_api.state()})
                except Exception as e:
                    _log(f'ble_server: push failed: {e}')


def _run_dbus():
    """Основний шлях: BlueZ D-Bus (python3-dbus + python3-gi, вже є на Pi OS)."""
    import ble_dbus
    ble_dbus.Server(_log).run()


def _run_bless():
    loop = asyncio.new_event_loop()
    asyncio.set_event_loop(loop)
    try:
        loop.run_until_complete(_Server(loop).run())
    finally:
        loop.close()


def _run_forever():
    delay = 5
    while True:
        try:
            try:
                import dbus, gi  # noqa: F401
                backend = _run_dbus
            except ImportError:
                import bless  # noqa: F401
                backend = _run_bless
            remote_api.STATUS['ble'] = 'running'
            backend()
            remote_api.STATUS['ble'] = 'stopped'
        except ImportError:
            remote_api.STATUS['ble'] = 'no_lib'
            _log('ble_server: немає python3-dbus/python3-gi (sudo apt install python3-dbus python3-gi) '
                 'і немає bless — BLE вимкнено')
            return
        except Exception as e:
            remote_api.STATUS['ble'] = f'error: {e}'
            _log(f'ble_server: error {e!r}; retry in {delay}s')
        time.sleep(delay)
        delay = min(delay * 2, 300)


def start(log=print):
    global _thread, _log
    _log = log
    if _thread and _thread.is_alive():
        return
    _thread = threading.Thread(target=_run_forever, name='ble_server', daemon=True)
    _thread.start()


if __name__ == '__main__':
    # Самостійний тест без main.py: python3 ble_server.py  (дані — заглушка)
    import random
    remote_api.start({
        'latest': lambda: {'ts': time.time(), 'temperature': 22 + random.random(),
                           'humidity': 45.0, 'co2': 600 + random.randint(0, 50)},
        'get_screen': lambda: 'air', 'list_screens': lambda: ['air', 'wx1', 'wx2'],
        'set_screen': lambda s: s, 'is_display_on': lambda: True,
        'display_on': lambda on: print('display', on),
        'get_brightness': lambda: 80, 'set_brightness': lambda v: print('brightness', v),
    })
    while True:
        time.sleep(60)
