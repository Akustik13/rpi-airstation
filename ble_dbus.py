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

    @dbus.service.method(CHR_IFACE)
    def StopNotify(self):
        self.notifying = False

    @dbus.service.signal(PROP_IFACE, signature='sa{sv}as')
    def PropertiesChanged(self, interface, changed, invalidated):
        pass

    def notify(self, data: bytes):
        self.value = data
        if self.notifying:
            self.PropertiesChanged(CHR_IFACE, {'Value': dbus.Array(data, signature='y')}, [])


class Advertisement(dbus.service.Object):
    def __init__(self, bus, name):
        self.path = f'{BASE}/advertisement0'
        self.name = name
        super().__init__(bus, self.path)

    def props(self):
        return {ADV_IFACE: {
            'Type': 'peripheral',
            'ServiceUUIDs': dbus.Array([SERVICE_UUID], signature='s'),
            'LocalName': dbus.String(self.name),   # BlueZ сам перенесе в scan response, якщо не влізе
            'Discoverable': dbus.Boolean(True),
        }}

    @dbus.service.method(PROP_IFACE, in_signature='s', out_signature='a{sv}')
    def GetAll(self, iface):
        if iface != ADV_IFACE:
            raise _Invalid()
        return self.props()[ADV_IFACE]

    @dbus.service.method(ADV_IFACE)
    def Release(self):
        pass


def _find_adapter(bus):
    om = dbus.Interface(bus.get_object(BLUEZ, '/'), OM_IFACE)
    for path, ifaces in om.GetManagedObjects().items():
        if GATT_MGR in ifaces and ADV_MGR in ifaces:
            return path
    return None


class Server:
    def __init__(self, log):
        self.log = log
        self.rx_buf = bytearray()
        self.session = remote_api.Session('ble')
        self.out = []          # черга шматків на відправку
        self.next_push = 0.0
        try:
            self.chunk = max(20, min(int(remote_api.get_setting('ble_chunk', '180')), 500))
        except ValueError:
            self.chunk = 180

    def run(self):
        dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
        bus = dbus.SystemBus()
        adapter = _find_adapter(bus)
        if not adapter:
            raise RuntimeError('BlueZ: адаптер Bluetooth не знайдено (sudo rfkill unblock bluetooth?)')
        props = dbus.Interface(bus.get_object(BLUEZ, adapter), PROP_IFACE)
        try:
            props.Set(ADAPTER_IFACE, 'Powered', dbus.Boolean(True))
        except Exception as e:
            self.log(f'ble: cannot power adapter: {e}')
        name = remote_api.get_setting('ble_name', remote_api.NAME) or remote_api.NAME
        try:
            props.Set(ADAPTER_IFACE, 'Alias', dbus.String(name))
        except Exception:
            pass

        app = Application(bus)
        svc = Service(bus, 0, SERVICE_UUID)
        self.rx = Characteristic(bus, 0, RX_UUID, ['write', 'write-without-response'], svc, self._on_write)
        self.tx = Characteristic(bus, 1, TX_UUID, ['notify', 'read'], svc)
        svc.chars = [self.rx, self.tx]
        app.services = [svc]
        adv = Advertisement(bus, name)

        loop = GLib.MainLoop()
        err = {}

        def fail(where):
            def cb(e):
                err['e'] = f'{where}: {e}'
                loop.quit()
            return cb

        dbus.Interface(bus.get_object(BLUEZ, adapter), GATT_MGR).RegisterApplication(
            dbus.ObjectPath(BASE), {}, reply_handler=lambda: self.log('ble: GATT registered'),
            error_handler=fail('RegisterApplication'))
        dbus.Interface(bus.get_object(BLUEZ, adapter), ADV_MGR).RegisterAdvertisement(
            dbus.ObjectPath(adv.path), {}, reply_handler=lambda: self.log(f'ble: advertising as "{name}"'),
            error_handler=fail('RegisterAdvertisement'))
        GLib.timeout_add(20, self._tick)
        loop.run()
        if err:
            raise RuntimeError(err['e'])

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
            if time.time() - self.session.last_rx > IDLE_TIMEOUT:
                self.session = remote_api.Session('ble')
            self._queue(remote_api.handle(line, self.session))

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
        except Exception as e:
            self.log(f'ble: tick error {e!r}')
        return True
