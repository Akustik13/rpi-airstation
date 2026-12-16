"""ble_dbus.py — BLE GATT-сервер AirStation напряму через BlueZ D-Bus.

Не потребує pip: на Raspberry Pi OS уже є python3-dbus і python3-gi.
(якщо ні: sudo apt install python3-dbus python3-gi)
Nordic UART Service, JSON-рядки з '\n' — див. docs/PROTOCOL.md §6.
"""
import json
import time

import dbus
import dbus.mainloop.glib
import dbus.service
from gi.repository import GLib

# GLib-цикл D-Bus працює в окремому потоці (не в головному, де pygame). Старі
# dbus-python без threads_init() можуть впасти (segfault) на першому ж виклику з потоку.
try:
    dbus.mainloop.glib.threads_init()
except Exception:
    pass

import remote_api

BLUEZ = 'org.bluez'
OM_IFACE = 'org.freedesktop.DBus.ObjectManager'
PROP_IFACE = 'org.freedesktop.DBus.Properties'
GATT_MGR = 'org.bluez.GattManager1'
ADV_MGR = 'org.bluez.LEAdvertisingManager1'
SVC_IFACE = 'org.bluez.GattService1'
CHR_IFACE = 'org.bluez.GattCharacteristic1'
ADV_IFACE = 'org.bluez.LEAdvertisement1'
ADAPTER_IFACE = 'org.bluez.Adapter1'

SERVICE_UUID = '6e400001-b5a3-f393-e0a9-e50e24dcca9e'
RX_UUID = '6e400002-b5a3-f393-e0a9-e50e24dcca9e'
TX_UUID = '6e400003-b5a3-f393-e0a9-e50e24dcca9e'
IDLE_TIMEOUT = 90
BASE = '/org/airstation'


class _Invalid(dbus.exceptions.DBusException):
    _dbus_error_name = 'org.freedesktop.DBus.Error.InvalidArgs'


class Application(dbus.service.Object):
    def __init__(self, bus):
        self.services = []
        super().__init__(bus, BASE)

    @dbus.service.method(OM_IFACE, out_signature='a{oa{sa{sv}}}')
    def GetManagedObjects(self):
        res = {}
        for s in self.services:
            res[dbus.ObjectPath(s.path)] = s.props()
            for c in s.chars:
                res[dbus.ObjectPath(c.path)] = c.props()
        return res


class Service(dbus.service.Object):
    def __init__(self, bus, idx, uuid):
        self.path = f'{BASE}/service{idx}'
        self.uuid = uuid
        self.chars = []
        super().__init__(bus, self.path)

    def props(self):
        return {SVC_IFACE: {
            'UUID': self.uuid, 'Primary': True,
            'Characteristics': dbus.Array([dbus.ObjectPath(c.path) for c in self.chars], signature='o')}}

    @dbus.service.method(PROP_IFACE, in_signature='s', out_signature='a{sv}')
    def GetAll(self, iface):
        if iface != SVC_IFACE:
            raise _Invalid()
        return self.props()[SVC_IFACE]


class Characteristic(dbus.service.Object):
    def __init__(self, bus, idx, uuid, flags, service, on_write=None):
        self.path = f'{service.path}/char{idx}'
        self.uuid, self.flags, self.service = uuid, flags, service
        self.on_write = on_write
        self.on_notify = None
        self.value = b''
        self.notifying = False
        super().__init__(bus, self.path)

    def props(self):
        return {CHR_IFACE: {'Service': dbus.ObjectPath(self.service.path), 'UUID': self.uuid,
                            'Flags': dbus.Array(self.flags, signature='s')}}

    @dbus.service.method(PROP_IFACE, in_signature='s', out_signature='a{sv}')
    def GetAll(self, iface):
        if iface != CHR_IFACE:
            raise _Invalid()
        return self.props()[CHR_IFACE]

    @dbus.service.method(CHR_IFACE, in_signature='a{sv}', out_signature='ay')
    def ReadValue(self, options):
        return dbus.Array(self.value, signature='y')

    @dbus.service.method(CHR_IFACE, in_signature='aya{sv}')
    def WriteValue(self, value, options):
        if self.on_write:
            self.on_write(bytes(value))

    @dbus.service.method(CHR_IFACE)
    def StartNotify(self):
        self.notifying = True
        if self.on_notify:
            self.on_notify(True)

    @dbus.service.method(CHR_IFACE)
    def StopNotify(self):
        self.notifying = False
        if self.on_notify:
            self.on_notify(False)

    @dbus.service.signal(PROP_IFACE, signature='sa{sv}as')
    def PropertiesChanged(self, interface, changed, invalidated):
        pass

    def notify(self, data: bytes):
        self.value = data
        if self.notifying:
            self.PropertiesChanged(CHR_IFACE, {'Value': dbus.Array(data, signature='y')}, [])


class Advertisement(dbus.service.Object):
    # Варіанти реклами від повного до мінімального. 128-бітний UUID (18 байт) + flags (3) +
    # ім'я "AirStation" (12) = 33 > 31 байт — BlueZ 5.8x відповідає просто
    # "Failed to register advertisement". Тоді пробуємо далі: ім'я — у scan response
    # (Includes local-name), без Discoverable, лише UUID.
    VARIANTS = ('full', 'no_disc', 'name_in_rsp', 'uuid_only')

    def __init__(self, bus, name):
        self.path = f'{BASE}/advertisement0'
        self.name = name
        self.variant = 0
        super().__init__(bus, self.path)

    @property
    def discoverable(self):
        return self.VARIANTS[self.variant] == 'full'

    def props(self):
        v = self.VARIANTS[self.variant]
        p = {
            'Type': 'peripheral',
            'ServiceUUIDs': dbus.Array([SERVICE_UUID], signature='s'),
        }
        if v in ('full', 'no_disc'):
            p['LocalName'] = dbus.String(self.name)
        if v == 'full':
            p['Discoverable'] = dbus.Boolean(True)
        if v == 'name_in_rsp':
            p['Includes'] = dbus.Array(['local-name'], signature='s')
        return {ADV_IFACE: p}

    @dbus.service.method(PROP_IFACE, in_signature='s', out_signature='a{sv}')
    def GetAll(self, iface):
        if iface != ADV_IFACE:
            raise _Invalid()
        return self.props()[ADV_IFACE]

    @dbus.service.method(ADV_IFACE)
    def Release(self):
        pass



def short_err(s, n=60):
    s = str(s).split(':')[-1].strip()
    return s[:n]


def _make_connectable(props, log):
    ok = False
    try:
        props.Set(ADAPTER_IFACE, 'Connectable', dbus.Boolean(True))
        ok = True
    except Exception as e:
        log(f'ble: Adapter.Connectable недоступний ({short_err(e)}), пробую btmgmt')
    try:
        import subprocess
        for cmd in (['btmgmt', 'connectable', 'on'], ['btmgmt', 'le', 'on']):
            r = subprocess.run(['sudo', '-n', 'btmgmt', '--timeout', '5'] + cmd[1:], capture_output=True, text=True, timeout=8,
                           stdin=subprocess.DEVNULL)   # без цього btmgmt чекає stdin і висить
            if r.returncode == 0:
                ok = True
            else:
                log(f'ble: sudo btmgmt {cmd[1]} on: ' + (r.stderr or r.stdout).strip()[:80])
    except Exception as e:
        log(f'ble: btmgmt: {short_err(e)}')
    return ok


MGMT_INSTANCE = '1'   # btmgmt advinfo: Max instances 5 на BCM4345 — 7 давав 0x0d


def _mgmt_adv_data(name):
    import uuid as _uuid
    u = _uuid.UUID(SERVICE_UUID).bytes[::-1].hex()
    adv = '020106' + '11' + '07' + u                     # flags + повний список 128-біт UUID (21 байт)
    nb = name.encode('utf-8')[:29]
    rsp = '%02x09' % (len(nb) + 1) + nb.hex()             # повне ім'я — у scan response
    return adv, rsp


def _mgmt_adv_start(name, log):
    import subprocess
    adv, rsp = _mgmt_adv_data(name)
    try:
        subprocess.run(['sudo', '-n', 'btmgmt', '--timeout', '5', 'rm-adv', MGMT_INSTANCE], capture_output=True, timeout=8, stdin=subprocess.DEVNULL)
        r = subprocess.run(['sudo', '-n', 'btmgmt', '--timeout', '5', 'add-adv', '-c', '-d', adv, '-s', rsp, MGMT_INSTANCE],
                           capture_output=True, text=True, timeout=8,
                           stdin=subprocess.DEVNULL)   # без цього btmgmt чекає stdin і висить
        out = (r.stdout + r.stderr).strip()
        if r.returncode == 0 and 'added' in out.lower():
            log('ble: реклама через btmgmt (обхід помилки BlueZ 5.82 Ext Advertising)')
            return True
        log('ble: btmgmt add-adv: ' + out[:100])
    except Exception as e:
        log(f'ble: btmgmt add-adv: {short_err(e)}')
    return False


def _mgmt_adv_stop(log):
    import subprocess
    try:
        subprocess.run(['sudo', '-n', 'btmgmt', '--timeout', '5', 'rm-adv', MGMT_INSTANCE], capture_output=True, timeout=8, stdin=subprocess.DEVNULL)
    except Exception as e:
        log(f'ble: btmgmt rm-adv: {short_err(e)}')


def _close_bus(bus):
    """Закрити власне (private) D-Bus з'єднання. УВАГА: libdbus за замовчуванням має
    exit_on_disconnect=TRUE — закриття з'єднання робить _exit(1) усього процесу без
    жодного повідомлення (так падала v6.46–6.49). Тому спершу вимикаємо це."""
    try:
        bus.set_exit_on_disconnect(False)
    except Exception:
        pass
    try:
        bus.close()
    except Exception:
        pass

def _find_adapter(bus):
    om = dbus.Interface(bus.get_object(BLUEZ, '/'), OM_IFACE)
    for path, ifaces in om.GetManagedObjects().items():
        if GATT_MGR in ifaces and ADV_MGR in ifaces:
            return path
    return None


DEVICE_IFACE = 'org.bluez.Device1'
CURRENT = None     # запущений Server (для перезапуску з ble_server.restart())


class Server:
    def __init__(self, log):
        self.log = log
        self.rx_buf = bytearray()
        self.session = remote_api.Session('ble')
        self.session.last_rx = 0.0
        self.out = []          # черга шматків на відправку
        self.next_push = 0.0
        self.loop = None
        self.conn = set()      # шляхи підключених пристроїв (org.bluez.Device1.Connected)
        self.advertising = False
        self.rx_seen = 0.0
        self._last_state = 0.0
        try:
            self.chunk = max(20, min(int(remote_api.get_setting('ble_chunk', '180')), 500))
        except ValueError:
            self.chunk = 180

    def stop(self):
        """Безпечно з будь-якого потоку: завершує GLib-цикл, run() повертається."""
        loop = self.loop
        if loop is not None:
            GLib.idle_add(lambda: (loop.quit(), False)[1])

    def run(self):
        global CURRENT
        import ble_diag as D
        ml = dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
        # власне з'єднання, гарантовано прив'язане до GLib main loop. Спільне SystemBus()
        # могло бути створене раніше без циклу (selftest, інші модулі) — тоді BlueZ 5.8x
        # дає "D-Bus connections must be attached to a main loop".
        bus = dbus.SystemBus(private=True, mainloop=ml)
        try:
            bus.set_exit_on_disconnect(False)   # інакше розрив з'єднання = _exit(1)
        except Exception:
            pass
        self.bus = bus
        adapter = _find_adapter(bus)
        if not adapter:
            _close_bus(bus)
            raise RuntimeError('BlueZ: адаптер Bluetooth не знайдено (rfkill? служба bluetooth?)')
        props = dbus.Interface(bus.get_object(BLUEZ, adapter), PROP_IFACE)
        try:
            props.Set(ADAPTER_IFACE, 'Powered', dbus.Boolean(True))
        except Exception as e:
            self.log(f'ble: cannot power adapter: {e}')
        try:
            if not bool(props.Get(ADAPTER_IFACE, 'Powered')):
                raise RuntimeError('адаптер Not Powered (rfkill?)')
            addr = str(props.Get(ADAPTER_IFACE, 'Address'))
        except RuntimeError:
            raise
        except Exception:
            addr = ''
        name = remote_api.get_setting('ble_name', remote_api.NAME) or remote_api.NAME
        try:
            props.Set(ADAPTER_IFACE, 'Alias', dbus.String(name))
        except Exception:
            pass
        # Контролер у стані «не connectable» (btmgmt: немає connectable у current settings)
        # відкидає рекламу peripheral з "Invalid Parameters (0x0d)" — навіть bluetoothctl advertise.
        _make_connectable(props, self.log)
        D.INFO.update(adapter=str(adapter), address=addr, name=name, backend='dbus', clients=0)

        objs = []
        matches = []
        self.loop = loop = GLib.MainLoop()
        err = {}
        CURRENT = self
        try:
            app = Application(bus)
            svc = Service(bus, 0, SERVICE_UUID)
            self.rx = Characteristic(bus, 0, RX_UUID, ['write', 'write-without-response'], svc, self._on_write)
            self.tx = Characteristic(bus, 1, TX_UUID, ['notify', 'read'], svc)
            self.tx.on_notify = lambda on: self._update_state()
            svc.chars = [self.rx, self.tx]
            app.services = [svc]
            adv = Advertisement(bus, name)
            objs = [app, svc, self.rx, self.tx, adv]

            # вже підключені пристрої + стеження за підключенням/відключенням
            try:
                om = dbus.Interface(bus.get_object(BLUEZ, '/'), OM_IFACE)
                for path, ifaces in om.GetManagedObjects().items():
                    dv = ifaces.get(DEVICE_IFACE)
                    if dv and bool(dv.get('Connected')) and str(path).startswith(str(adapter)):
                        self.conn.add(str(path))
            except Exception:
                pass

            def on_props(iface, changed, invalidated, path=None):
                if iface == DEVICE_IFACE and 'Connected' in changed and str(path).startswith(str(adapter)):
                    if bool(changed['Connected']):
                        self.conn.add(str(path)); self.log(f'ble: client connected {path}')
                    else:
                        self.conn.discard(str(path)); self.log(f'ble: client disconnected {path}')
                    self._update_state()
                elif iface == ADAPTER_IFACE and str(path) == str(adapter) and 'Powered' in changed \
                        and not bool(changed['Powered']):
                    err['e'] = 'адаптер вимкнено (Not Powered)'
                    loop.quit()

            matches.append(bus.add_signal_receiver(on_props, signal_name='PropertiesChanged',
                                                   dbus_interface=PROP_IFACE, bus_name=BLUEZ,
                                                   path_keyword='path'))

            def on_owner(owner):
                if not owner and self.advertising:
                    err['e'] = 'служба bluetooth перезапустилась (org.bluez зник)'
                    loop.quit()
            matches.append(bus.watch_name_owner(BLUEZ, on_owner))

            def fail(where):
                def cb(e):
                    err['e'] = f'{where}: {e}'
                    loop.quit()
                return cb

            adv_mgr = dbus.Interface(bus.get_object(BLUEZ, adapter), ADV_MGR)

            def adv_ok():
                self.advertising = True
                self.log(f'ble: advertising as "{name}" (варіант {adv.VARIANTS[adv.variant]})')
                self._update_state(force=True)

            def adv_err(e):
                s = str(e)
                if adv.variant + 1 < len(adv.VARIANTS) and ('Failed' in s or 'Invalid' in s or 'parse' in s):
                    adv.variant += 1
                    self.log(f'ble: BlueZ не прийняв рекламу ({short_err(s)}) — пробую варіант '
                             f'"{adv.VARIANTS[adv.variant]}"')
                    adv_mgr.RegisterAdvertisement(dbus.ObjectPath(adv.path), {}, reply_handler=adv_ok,
                                                  error_handler=adv_err)
                elif _mgmt_adv_start(name, self.log):
                    # v6.54: BlueZ 5.82 + ядро 6.18 на Pi 5: bluetoothd шле Add Extended Advertising
                    # Data з полем Flags, ядро відповідає Invalid Parameters (0x0d) — навіть для
                    # bluetoothctl. Старий шлях MGMT Add Advertising (btmgmt add-adv) працює,
                    # тож рекламуємо через нього; GATT-сервер лишається у bluetoothd.
                    self.mgmt_adv = True
                    adv_ok()
                else:
                    fail('RegisterAdvertisement')(e)

            dbus.Interface(bus.get_object(BLUEZ, adapter), GATT_MGR).RegisterApplication(
                dbus.ObjectPath(BASE), {}, reply_handler=lambda: self.log('ble: GATT registered'),
                error_handler=fail('RegisterApplication'))
            adv_mgr.RegisterAdvertisement(dbus.ObjectPath(adv.path), {}, reply_handler=adv_ok,
                                          error_handler=adv_err)
            GLib.timeout_add(20, self._tick)
            loop.run()
        finally:
            CURRENT = None
            self.loop = None
            # прибрати все за собою, щоб наступний запуск міг зареєструватись знову
            for m in matches:
                try:
                    m.cancel() if hasattr(m, 'cancel') else m.remove()
                except Exception:
                    pass
            if getattr(self, 'mgmt_adv', False):
                _mgmt_adv_stop(self.log)
                self.mgmt_adv = False
            if self.advertising:
                try:
                    dbus.Interface(bus.get_object(BLUEZ, adapter), ADV_MGR).UnregisterAdvertisement(
                        dbus.ObjectPath(f'{BASE}/advertisement0'))
                except Exception:
                    pass
                try:
                    dbus.Interface(bus.get_object(BLUEZ, adapter), GATT_MGR).UnregisterApplication(
                        dbus.ObjectPath(BASE))
                except Exception:
                    pass
            for o in objs:
                try:
                    o.remove_from_connection()
                except Exception:
                    pass
            self.advertising = False
            D.INFO['clients'] = 0
            try:
                _close_bus(bus)
            except Exception:
                pass
            self.bus = None
        if err:
            raise RuntimeError(err['e'])

    def _update_state(self, force=False):
        import ble_diag as D
        if not self.advertising:
            return
        now = time.time()
        recent = self.rx_seen and now - self.rx_seen < IDLE_TIMEOUT
        n = len(self.conn)
        if n or recent or getattr(self, 'tx', None) is not None and self.tx.notifying:
            D.set_state('connected', clients=max(n, 1), last_rx=self.rx_seen)
        else:
            D.set_state('advertising', clients=0, last_rx=self.rx_seen)

    def _on_write(self, data):
        self.rx_buf += data
        if len(self.rx_buf) > 8192:
            self.rx_buf.clear()
            return
        while b'\n' in self.rx_buf:
            line, _, rest = self.rx_buf.partition(b'\n')
            self.rx_buf = bytearray(rest)
            line = line.strip()
            if not line:
                continue
            if self.session.last_rx and time.time() - self.session.last_rx > IDLE_TIMEOUT:
                self.session = remote_api.Session('ble')
            self.rx_seen = time.time()
            try:
                import ble_diag as D
                D.INFO['rx_count'] += 1
            except Exception:
                pass
            self._queue(remote_api.handle(line, self.session))
            self._update_state()

    def _queue(self, obj):
        data = (json.dumps(obj, ensure_ascii=False, separators=(',', ':')) + '\n').encode('utf-8')
        self.out.extend(data[i:i + self.chunk] for i in range(0, len(data), self.chunk))

    def _tick(self):
        try:
            if self.out:
                self.tx.notify(self.out.pop(0))       # один шматок за 20 мс
            s = self.session
            now = time.time()
            if s.sub_interval and now - s.last_rx > IDLE_TIMEOUT:
                s.sub_interval = 0
            if s.sub_interval and now >= self.next_push and not self.out:
                self.next_push = now + s.sub_interval
                self._queue({'ev': 'state', 'data': remote_api.state()})
            if now - self._last_state > 2:       # раз на 2 с: підключено ↔ ефір
                self._last_state = now
                self._update_state()
        except Exception as e:
            self.log(f'ble: tick error {e!r}')
        return True
