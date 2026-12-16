"""ble_diag.py — стан і самоперевірка Bluetooth LE станції AirStation.

* INFO / set_state() — поточний стан BLE-сервера для значка на екрані, меню
  «Bluetooth» і додатка (remote_api.STATUS['ble']):
      off | starting | advertising | connected | no_lib | error: <текст>
* selftest() — перевіряє все, що потрібно BLE: бібліотеки, службу bluetoothd,
  rfkill, адаптер, права D-Bus, менеджери GATT/реклами.
* autofix() — виправляє те, що можна без пароля (sudo -n): rfkill unblock,
  запуск служби, увімкнення адаптера, група bluetooth, встановлення бібліотек.
Результат пишеться в ~/airstation_logs/ble_selftest.txt.
Без жодних залежностей: dbus використовується лише якщо він є.
"""
import collections
import getpass
import glob
import os
import subprocess
import threading
import time

LOG_DIR = os.path.expanduser('~/airstation_logs')
LOG_FILE = os.path.join(LOG_DIR, 'ble_selftest.txt')

INFO = {
    'state': 'off',          # див. опис модуля
    'detail': '',            # текст помилки / пояснення
    'hint': '',              # що робити (людською мовою)
    'since': time.time(),    # коли змінився стан
    'adapter': '',           # /org/bluez/hci0
    'address': '',           # MAC адаптера
    'name': '',              # ім'я в рекламі
    'clients': 0,            # підключені телефони
    'last_rx': 0.0,          # остання команда від телефона
    'rx_count': 0,
    'backend': '',           # dbus | bless
    'bluez': '',             # версія BlueZ
    'checks': [],            # результати selftest()
    'checked_at': 0.0,
    'busy': '',              # '' | 'test' | 'fix'
}
LOG = collections.deque(maxlen=40)
_lock = threading.Lock()
_log_fn = print



def close_bus(bus):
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

def log(msg):
    line = time.strftime('%H:%M:%S ') + str(msg)
    LOG.append(line)
    try:
        _log_fn('ble: ' + str(msg))
    except Exception:
        pass


# ── Пояснення типових помилок BlueZ ──────────────────────────────────────────
_HINTS = [
    (('AccessDenied', 'not allowed', 'Rejected send message'),
     'немає прав D-Bus: користувач має бути в групі bluetooth («Виправити», потім перезавантаження)'),
    (('ServiceUnknown', 'org.bluez was not provided', 'org.bluez not'),
     'служба bluetooth не запущена («Виправити»)'),
    (('rfkill', 'Blocked', 'blocked'),
     'Bluetooth заблоковано rfkill («Виправити»)'),
    (('NotReady', 'Not Powered', 'not powered', 'Resource Not Ready'),
     'адаптер вимкнений («Виправити»)'),
    (('Maximum advertisements', 'Maximum number', 'AlreadyExists', 'Already Exists'),
     'зайняті слоти реклами — перезапуск служби bluetooth («Виправити»)'),
    (('адаптер', 'adapter not found', 'No adapter'),
     'адаптер Bluetooth не знайдено (rfkill / вимкнено в config.txt dtoverlay=disable-bt?)'),
    (('Failed to parse', 'InvalidArgs', 'Invalid arguments'),
     'стара версія BlueZ не приймає параметри реклами — пробую спрощену рекламу'),
    (('No module named', 'ImportError'),
     'немає python3-dbus / python3-gi («Виправити» поставить)'),
]


def explain(err):
    s = str(err or '')
    for keys, hint in _HINTS:
        if any(k in s for k in keys):
            return hint
    return ''


def short(err, n=70):
    """Скорочує текст помилки D-Bus до читабельного вигляду."""
    s = str(err or '').replace('org.freedesktop.DBus.Error.', '').replace('org.bluez.Error.', '')
    s = ' '.join(s.split())
    return s if len(s) <= n else s[:n - 1] + '…'


def set_state(state, detail='', **kw):
    """Єдине місце зміни стану. Оновлює і remote_api.STATUS['ble'] для додатка."""
    with _lock:
        if state != INFO['state'] or detail != INFO['detail']:
            INFO['since'] = time.time()
            if state != INFO['state']:
                log(f'state → {state}' + (f' ({short(detail)})' if detail else ''))
        INFO['state'] = state
        INFO['detail'] = detail
        INFO['hint'] = explain(detail) if state in ('error', 'no_lib') else ''
        if state != 'connected':
            INFO['clients'] = 0
        INFO.update(kw)
    try:
        import remote_api
        remote_api.STATUS['ble'] = f'error: {short(detail, 120)}' if state == 'error' else state
    except Exception:
        pass


def status_text(uk=True):
    """(коротко, довго, ключ кольору) — для значка і меню."""
    st = INFO['state']
    n = INFO['clients']
    tab = {
        'off':         ('BT вимк' if uk else 'BT off', 'вимкнено' if uk else 'off', 'muted'),
        'starting':    ('BT старт' if uk else 'BT start', 'запуск…' if uk else 'starting…', 'yellow'),
        'advertising': ('BT ефір' if uk else 'BT adv', 'реклама (advertising), чекаю телефон' if uk
                        else 'advertising, waiting for phone', 'blue'),
        'connected':   ('BT ' + ('підкл' if uk else 'conn') + (f' {n}' if n > 1 else ''),
                        (f'підключено ({max(n, 1)})' if uk else f'connected ({max(n, 1)})'), 'green'),
        'no_lib':      ('BT lib' if uk else 'BT lib', 'немає бібліотек python3-dbus/gi' if uk
                        else 'python3-dbus/gi missing', 'orange'),
        'error':       ('BT помилка' if uk else 'BT error', ('помилка: ' if uk else 'error: ') + short(INFO['detail']),
                        'red'),
    }
    return tab.get(st, tab['off'])


# ── Самоперевірка ────────────────────────────────────────────────────────────
def _run(cmd, timeout=6):
    try:
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout,
                           input=b'')   # btmgmt висить з /dev/null; pipe з EOF — ні
        return r.returncode, r.stdout.decode('utf-8', 'replace').strip()
    except FileNotFoundError:
        return 127, 'not found'
    except Exception as e:
        return 1, str(e)


def _check(cid, ok, title, detail='', fix=''):
    # ok: True (добре) / False (помилка) / None (попередження, не критично)
    return {'id': cid, 'ok': ok, 'title': title, 'detail': detail, 'fix': fix}


def _rfkill():
    """[(name, soft, hard)] для bluetooth-пристроїв rfkill."""
    out = []
    for d in sorted(glob.glob('/sys/class/rfkill/rfkill*')):
        try:
            if open(os.path.join(d, 'type')).read().strip() != 'bluetooth':
                continue
            soft = open(os.path.join(d, 'soft')).read().strip() == '1'
            hard = open(os.path.join(d, 'hard')).read().strip() == '1'
            out.append((os.path.basename(d), soft, hard))
        except Exception:
            pass
    return out


def selftest():
    """Повний тест. Повертає список перевірок і зберігає в INFO['checks']."""
    checks = []
    # 1. бібліотеки
    libs_ok = True
    try:
        import dbus  # noqa: F401
        from gi.repository import GLib  # noqa: F401
        checks.append(_check('libs', True, 'python3-dbus, python3-gi'))
    except Exception as e:
        try:
            import bless  # noqa: F401
            checks.append(_check('libs', None, 'python3-dbus/gi немає, працюю через bless', short(e)))
        except Exception:
            libs_ok = False
            checks.append(_check('libs', False, 'немає python3-dbus / python3-gi', short(e), 'apt'))

    # 2. ядро бачить адаптер
    hci = sorted(os.path.basename(p) for p in glob.glob('/sys/class/bluetooth/hci*'))
    checks.append(_check('hci', bool(hci), 'адаптер у системі: ' + (', '.join(hci) if hci else 'немає'),
                         '' if hci else 'перевірте /boot/firmware/config.txt (dtoverlay=disable-bt) і hciuart'))

    # 3. rfkill
    rf = _rfkill()
    if not rf:
        checks.append(_check('rfkill', None, 'rfkill: bluetooth-пристроїв не видно'))
    else:
        soft = any(s for _n, s, _h in rf)
        hard = any(h for _n, _s, h in rf)
        if hard:
            checks.append(_check('rfkill', False, 'rfkill: апаратне блокування', 'вимикач/перемичка'))
        elif soft:
            checks.append(_check('rfkill', False, 'rfkill: програмно заблоковано', '', 'rfkill'))
        else:
            checks.append(_check('rfkill', True, 'rfkill: не заблоковано'))

    # 4. служба bluetoothd
    rc, out = _run(['systemctl', 'is-active', 'bluetooth'])
    active = out.splitlines()[-1].strip() if out else ''
    if rc == 127:
        checks.append(_check('service', None, 'systemctl недоступний'))
    else:
        checks.append(_check('service', active == 'active', 'служба bluetooth: ' + short(active or '?', 40),
                             '', '' if active == 'active' else 'service'))
    rc, ver = _run(['bluetoothctl', '--version'])
    if rc == 0:
        INFO['bluez'] = ver.split()[-1] if ver else ''
    # 5. групи користувача
    user = getpass.getuser()
    try:
        groups = {g.gr_name for g in __import__('grp').getgrall() if user in g.gr_mem}
        import grp, pwd
        groups.add(grp.getgrgid(pwd.getpwnam(user).pw_gid).gr_name)
    except Exception:
        groups = set()
    if user == 'root' or 'bluetooth' in groups:
        checks.append(_check('group', True, f'користувач {user}: доступ до BlueZ'))
    else:
        checks.append(_check('group', None, f'{user} не в групі bluetooth',
                             'може бути потрібно для D-Bus', 'group'))

    # 6. D-Bus: адаптер, живлення, менеджери GATT і реклами
    if libs_ok:
        try:
            import dbus
            # окреме (private) з'єднання без main loop: спільне dbus.SystemBus(), створене тут,
            # потім дістане ble_dbus і впаде з "must be attached to a main loop"
            bus = dbus.SystemBus(private=True)
            try:
                bus.set_exit_on_disconnect(False)   # інакше розрив з'єднання = _exit(1)
            except Exception:
                pass
            om = dbus.Interface(bus.get_object('org.bluez', '/'), 'org.freedesktop.DBus.ObjectManager')
            objs = om.GetManagedObjects()
            ad = None
            for path, ifaces in objs.items():
                if 'org.bluez.Adapter1' in ifaces:
                    ad = (str(path), ifaces)
                    if 'org.bluez.LEAdvertisingManager1' in ifaces:
                        break
            if not ad:
                checks.append(_check('adapter', False, 'BlueZ: адаптер не знайдено', '', 'rfkill'))
            else:
                path, ifaces = ad
                a = ifaces['org.bluez.Adapter1']
                INFO['adapter'] = path
                INFO['address'] = str(a.get('Address', ''))
                powered = bool(a.get('Powered', False))
                checks.append(_check('adapter', True, f'адаптер {path.rsplit("/", 1)[-1]} {INFO["address"]}'))
                checks.append(_check('power', powered, 'живлення адаптера: ' + ('увімкнено' if powered else 'вимкнено'),
                                     '', '' if powered else 'power'))
                gatt = 'org.bluez.GattManager1' in ifaces
                adv = ifaces.get('org.bluez.LEAdvertisingManager1')
                checks.append(_check('gatt', gatt, 'GATT-сервер BlueZ: ' + ('є' if gatt else 'немає'),
                                     '' if gatt else 'потрібен BlueZ ≥ 5.43'))
                if adv is None:
                    checks.append(_check('adv', False, 'LE-реклама недоступна', 'адаптер без BLE або вимкнений', 'power'))
                else:
                    act = int(adv.get('ActiveInstances', 0)); sup = int(adv.get('SupportedInstances', 0))
                    checks.append(_check('adv', sup > 0 or act > 0, f'слоти реклами: зайнято {act} з {act + sup}',
                                         '' if sup > 0 else 'усі слоти зайняті', '' if sup > 0 else 'service'))
            try:
                close_bus(bus)
            except Exception:
                pass
        except Exception as e:
            s = str(e)
            fix = 'group' if 'AccessDenied' in s else ('service' if 'ServiceUnknown' in s or 'org.bluez' in s else '')
            checks.append(_check('dbus', False, 'D-Bus/BlueZ: ' + short(s, 60), explain(s), fix))

    INFO['checks'] = checks
    INFO['checked_at'] = time.time()
    bad = [c for c in checks if c['ok'] is False]
    log('selftest: ' + ('OK' if not bad else 'помилки: ' + '; '.join(c['title'] for c in bad)))
    _write_log(checks)
    return checks


def ok():
    return bool(INFO['checks']) and not any(c['ok'] is False for c in INFO['checks'])


def _write_log(checks):
    try:
        os.makedirs(LOG_DIR, exist_ok=True)
        with open(LOG_FILE, 'w', encoding='utf-8') as f:
            f.write(time.strftime('AirStation BLE self-test %Y-%m-%d %H:%M:%S\n'))
            f.write(f"BlueZ {INFO['bluez'] or '?'}  adapter {INFO['adapter']} {INFO['address']}\n\n")
            for c in checks:
                mark = {True: ' OK ', False: 'FAIL', None: 'WARN'}[c['ok']]
                f.write(f"[{mark}] {c['title']}" + (f"  — {c['detail']}" if c['detail'] else '') + '\n')
            f.write('\nstate: ' + INFO['state'] + ((' — ' + INFO['detail']) if INFO['detail'] else '') + '\n')
            f.write('\n'.join(LOG) + '\n')
    except Exception:
        pass


# ── Автовиправлення ──────────────────────────────────────────────────────────
def _sudo(*cmd, timeout=30):
    rc, out = _run(['sudo', '-n'] + list(cmd), timeout=timeout)
    log(('OK ' if rc == 0 else f'FAIL({rc}) ') + ' '.join(cmd) + ('' if rc == 0 else ': ' + short(out, 80)))
    return rc == 0


def autofix(full=True):
    """Виправляє те, що знайшов selftest(). full=False — лише безпечне при старті
    (rfkill, служба, живлення). Повертає список виконаних дій."""
    if not INFO['checks']:
        selftest()
    need = {c['fix'] for c in INFO['checks'] if c['ok'] is not True and c['fix']}
    done = []
    if 'rfkill' in need:
        if _sudo('rfkill', 'unblock', 'bluetooth'):
            done.append('rfkill unblock')
    if 'service' in need:
        if _sudo('systemctl', 'enable', '--now', 'bluetooth') and _sudo('systemctl', 'restart', 'bluetooth'):
            done.append('bluetooth restart')
            time.sleep(2)
    if 'power' in need or 'rfkill' in need:
        try:
            import dbus
            bus = dbus.SystemBus(private=True)
            try:
                bus.set_exit_on_disconnect(False)   # інакше розрив з'єднання = _exit(1)
            except Exception:
                pass
            path = INFO['adapter'] or '/org/bluez/hci0'
            try:
                dbus.Interface(bus.get_object('org.bluez', path), 'org.freedesktop.DBus.Properties').Set(
                    'org.bluez.Adapter1', 'Powered', dbus.Boolean(True))
            finally:
                close_bus(bus)
            done.append('adapter power on')
            log('adapter power on')
        except Exception as e:
            log('power on failed: ' + short(e))
            if _run(['bluetoothctl', 'power', 'on'])[0] == 0:
                done.append('bluetoothctl power on')
    if full and 'group' in need:
        if _sudo('usermod', '-aG', 'bluetooth', getpass.getuser()):
            done.append('group bluetooth (потрібне перезавантаження)')
    if full and 'apt' in need:
        if _sudo('apt-get', 'install', '-y', '-q', 'python3-dbus', 'python3-gi', timeout=600):
            done.append('apt python3-dbus python3-gi')
    if not done:
        log('autofix: нічого не виправлено' + (' (потрібен sudo без пароля)' if need else ''))
    return done


def run_async(kind, after=None):
    """kind: 'test' | 'fix' — у фоновому потоці, щоб не гальмувати екран."""
    if INFO['busy']:
        return False

    def job():
        INFO['busy'] = kind
        try:
            if kind == 'fix':
                autofix(full=True)
            selftest()
            if after:
                after()
        except Exception as e:
            log(f'{kind} failed: {e!r}')
        finally:
            INFO['busy'] = ''
    threading.Thread(target=job, name='ble_diag', daemon=True).start()
    return True


def startup(log_fn=print):
    """При старті станції: тест → безпечне автовиправлення → повторний тест."""
    global _log_fn
    _log_fn = log_fn
    INFO['busy'] = 'test'
    try:
        selftest()
        if not ok():
            if autofix(full=False):
                selftest()
    except Exception as e:
        log(f'startup selftest failed: {e!r}')
    finally:
        INFO['busy'] = ''


def report():
    """Для додатка (op 'diag')."""
    return {
        'state': INFO['state'], 'detail': INFO['detail'], 'hint': INFO['hint'],
        'since': round(INFO['since']), 'adapter': INFO['adapter'], 'address': INFO['address'],
        'clients': INFO['clients'], 'bluez': INFO['bluez'], 'backend': INFO['backend'],
        'checked_at': round(INFO['checked_at']),
        'checks': [{k: c[k] for k in ('id', 'ok', 'title', 'detail')} for c in INFO['checks']],
        'log': list(LOG)[-15:],
    }
