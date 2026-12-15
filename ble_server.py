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
            try:
                import ble_diag as D
                D.INFO['rx_count'] += 1
                D.set_state('connected', clients=1, last_rx=time.time())
            except Exception:
                pass

    async def _send(self, obj):
        data = (json.dumps(obj, ensure_ascii=False, separators=(',', ':')) + '\n').encode('utf-8')
        ch = self.server.get_characteristic(TX_UUID)
        for i in range(0, len(data), self.chunk):
            ch.value = bytearray(data[i:i + self.chunk])
            self.server.update_value(SERVICE_UUID, TX_UUID)
            await asyncio.sleep(0.015)       # не переповнювати чергу BlueZ

    async def run_loop(self):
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
            try:
                import ble_diag as D
                if D.INFO['state'] == 'connected' and time.time() - s.last_rx > IDLE_TIMEOUT:
                    D.set_state('advertising', clients=0)
            except Exception:
                pass
            if s.sub_interval and time.time() >= next_push:
                next_push = time.time() + s.sub_interval
                try:
                    await self._send({'ev': 'state', 'data': remote_api.state()})
                except Exception as e:
                    _log(f'ble_server: push failed: {e}')


_KICK = threading.Event()     # перезапуск / зміна налаштувань — не чекати паузу
_bless_srv = [None]


def _run_dbus():
    """Основний шлях: BlueZ D-Bus (python3-dbus + python3-gi, вже є на Pi OS)."""
    import ble_dbus
    ble_dbus.Server(_log).run()


def _run_bless():
    import ble_diag as D
    loop = asyncio.new_event_loop()
    asyncio.set_event_loop(loop)
    D.INFO['backend'] = 'bless'
    try:
        srv = _Server(loop)
        _bless_srv[0] = srv

        async def main():
            await srv.setup()
            D.set_state('advertising')
            await srv.run_loop()
        loop.run_until_complete(main())
    finally:
        _bless_srv[0] = None
        loop.close()


def _enabled():
    return remote_api.get_setting('ble_ctl', '1') == '1'


def _run_forever():
    import ble_diag as D
    delay = 5
    while True:
        _KICK.clear()
        if not _enabled():
            D.set_state('off')
            _KICK.wait(10)
            continue
        try:
            try:
                import dbus, gi  # noqa: F401
                backend = _run_dbus
            except ImportError:
                import bless  # noqa: F401
                backend = _run_bless
        except ImportError as e:
            D.set_state('no_lib', str(e))
            _log('ble_server: немає python3-dbus/python3-gi і немає bless — BLE вимкнено '
                 '(Меню → Bluetooth → «Виправити»)')
            _KICK.wait(600)
            continue
        D.set_state('starting')
        t0 = time.time()
        try:
            backend()
            # нормальне завершення = перезапуск на вимогу
            D.set_state('starting' if _enabled() else 'off')
            delay = 5
            continue
        except Exception as e:
            D.set_state('error', str(e))
            _log(f'ble_server: error {e!r}; retry in {delay}s')
            es = str(e)
            if any(k in es for k in ('ServiceUnknown', 'org.bluez', 'Not Powered', 'rfkill', 'не знайдено')):
                try:     # одразу пробуємо безпечно виправити (rfkill / служба / живлення)
                    D.selftest()
                    if D.autofix(full=False):
                        delay = 3
                except Exception:
                    pass
        if time.time() - t0 > 600:
            delay = 5           # довго пропрацював — не накопичувати паузу
        _KICK.wait(delay)
        delay = min(delay * 2, 120)


def restart():
    """Перезапустити BLE (після зміни імені, вкл/вимк, автовиправлення)."""
    try:
        import ble_dbus
        if ble_dbus.CURRENT is not None:
            ble_dbus.CURRENT.stop()
    except Exception:
        pass
    srv = _bless_srv[0]
    if srv is not None:
        try:
            srv.loop.call_soon_threadsafe(srv.loop.stop)
        except Exception:
            pass
    _KICK.set()


def start(log=print):
    global _thread, _log
    _log = log
    try:
        import ble_diag
        ble_diag._log_fn = log
    except Exception:
        pass
    if _thread and _thread.is_alive():
        _KICK.set()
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
