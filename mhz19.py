"""mhz19.py — датчик CO₂ MH-Z19B/C (UART 9600 8N1) з автовизначенням.

Без сторонніх бібліотек (termios). Окремий потік сам шукає датчик: надсилає команду читання 0x86
і приймає лише відповідь FF 86 … з правильною контрольною сумою, тож «присутній» = «справді відповів».
Поки датчика немає, порти перевіряються раз на хвилину: його можна під'єднати без перезапуску програми.

Порт (налаштування uart_port): auto — UART на GPIO14/15, usb — USB-UART адаптер, off — не шукати.
Порт, на якому Linux тримає системну консоль, не чіпаємо: команди датчика потрапили б у термінал.
"""
import glob
import logging
import os
import select
import subprocess
import threading
import time

try:
    import fcntl
    import termios
except ImportError:          # не Linux (розробка на Windows)
    fcntl = termios = None

log = logging.getLogger(__name__)

CMD_READ = bytes([0xFF, 0x01, 0x86, 0, 0, 0, 0, 0, 0x79])
READ_SEC = 5.0               # період читання
SCAN_SEC = 60.0              # період пошуку, поки датчика немає
REPLY_SEC = 1.0              # скільки чекати відповідь
WARMUP_SEC = 60.0            # прогрів: перші покази після ввімкнення хибні
FAILS_LOST = 3               # стільки мовчань поспіль = датчик відключили
FRESH_SEC = 20.0             # старіший вимір не віддаємо

GPIO_PORTS = ['/dev/ttyAMA0', '/dev/serial0', '/dev/ttyS0'] + ['/dev/ttyAMA%d' % i for i in range(1, 6)]
USB_GLOBS = ['/dev/ttyUSB*', '/dev/ttyACM*']

# state: off | search | no_port | console | no_perm | no_reply | warmup | ok
STATE = {'state': 'off', 'port': '', 'co2': None, 'ts': 0.0, 'since': 0.0, 'error': ''}

_mode = 'auto'
_wake = threading.Event()
_thread = None
_start_lock = threading.Lock()


def checksum(frame):
    """Контрольна сума: доповнення до суми байтів 1…7."""
    return (-sum(frame[1:8])) & 0xFF


def parse(buf):
    """CO₂ (ppm) з буфера або None. Сміття перед кадром пропускаємо."""
    for i in range(len(buf) - 8):
        f = buf[i:i + 9]
        if f[0] == 0xFF and f[1] == 0x86 and f[8] == checksum(f):
            return f[2] << 8 | f[3]
    return None


def _open(path):
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    try:
        fcntl.ioctl(fd, termios.TIOCEXCL)
        a = termios.tcgetattr(fd)
        a[0] = a[1] = a[3] = 0                                   # raw: без перетворень і відлуння
        a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
        a[4] = a[5] = termios.B9600
        termios.tcsetattr(fd, termios.TCSANOW, a)
        return fd
    except Exception:
        os.close(fd)
        raise


def _query(fd):
    termios.tcflush(fd, termios.TCIFLUSH)
    os.write(fd, CMD_READ)
    buf, end = b'', time.monotonic() + REPLY_SEC
    while True:
        left = end - time.monotonic()
        if left <= 0 or not select.select([fd], [], [], left)[0]:
            return None
        chunk = os.read(fd, 64)
        if not chunk:                                            # порт зник
            raise OSError('port closed')
        buf += chunk
        v = parse(buf)
        if v is not None:
            return v


def console_ports():
    """Порти, які ядро використовує як консоль (console=… у cmdline)."""
    try:
        with open('/proc/cmdline') as f:
            words = f.read().split()
    except OSError:
        return set()
    return {os.path.realpath('/dev/' + w[8:].split(',')[0]) for w in words if w.startswith('console=')}


def ports(mode):
    cand = GPIO_PORTS if mode == 'auto' else sorted(p for g in USB_GLOBS for p in glob.glob(g))
    out = []
    for p in cand:
        r = os.path.realpath(p)
        if os.path.exists(r) and r not in out:
            out.append(r)
    return out


def _find(mode):
    """(fd, port, co2, '') або (None, port, None, причина)."""
    found = ports(mode)
    if not found:
        return None, '', None, 'no_port'
    busy = console_ports()
    why, where = '', ''
    for p in found:
        if p in busy:
            why, where = why or 'console', where or p
            continue
        fd = None
        try:
            fd = _open(p)
            v = _query(fd)
            if v is None:
                v = _query(fd)                                   # перша відповідь могла обірватись
            if v is not None:
                return fd, p, v, ''
            why, where = 'no_reply', p
        except PermissionError:
            why, where = 'no_perm', p
        except Exception as e:
            log.debug('MH-Z19 %s: %s', p, e)
            why, where = why or 'no_reply', where or p
        if fd is not None:
            os.close(fd)
    return None, where, None, why


def _set(state, **kw):
    if state != STATE['state']:
        log.info('MH-Z19: %s %s', state, kw.get('port', STATE['port']))
    STATE.update(state=state, **kw)


def _session(fd, port, co2, mode):
    """Читає датчик, доки він відповідає і режим не змінили."""
    since, fails = time.time(), 0
    STATE['since'] = since
    while _mode == mode:
        if co2 is None:
            fails += 1
            if fails >= FAILS_LOST:
                return
        else:
            fails = 0
            warm = time.time() - since < WARMUP_SEC
            _set('warmup' if warm else 'ok', port=port, co2=None if warm else co2, ts=time.time(), error='')
        _wake.wait(READ_SEC)
        _wake.clear()
        co2 = _query(fd)


def _run():
    while True:
        mode = _mode
        if mode == 'off':
            _set('off', port='', co2=None)
        else:
            fd, port, co2, why = _find(mode)
            if fd is None:
                _set(why, port=port, co2=None)
            else:
                try:
                    _session(fd, port, co2, mode)
                except Exception as e:
                    log.warning('MH-Z19 %s: %s', port, e)
                    STATE['error'] = str(e)
                finally:
                    os.close(fd)
                if mode == _mode:
                    _set('no_reply', port=port, co2=None)
        if mode == _mode:
            _wake.wait(SCAN_SEC)
        _wake.clear()


def start(mode=None):
    """Запустити пошук (повторний виклик безпечний)."""
    global _thread
    if mode is not None:
        configure(mode)
    if termios is None:
        STATE.update(state='no_port')
        return
    with _start_lock:
        if _thread is None:
            STATE['state'] = 'search'
            _thread = threading.Thread(target=_run, daemon=True, name='mhz19')
            _thread.start()


def configure(mode):
    global _mode
    _mode = mode if mode in ('auto', 'usb', 'off') else 'auto'
    _wake.set()


def rescan():
    _wake.set()


def online():
    return STATE['state'] in ('ok', 'warmup')


def value():
    """Свіжий CO₂ (ppm) або None: немає датчика, прогрів, старий чи неможливий вимір."""
    v = STATE['co2']
    if STATE['state'] != 'ok' or not v or v > 10000 or time.time() - STATE['ts'] > FRESH_SEC:
        return None
    return v


def warmup_left():
    if STATE['state'] != 'warmup':
        return 0
    return max(1, int(WARMUP_SEC - (time.time() - STATE['since'])))


def enable_uart():
    """Увімкнути UART на GPIO і прибрати з нього консоль. Діє після перезавантаження Pi. (ok, текст)"""
    try:
        for args in (['do_serial_cons', '1'], ['do_serial_hw', '0']):
            r = subprocess.run(['sudo', '-n', 'raspi-config', 'nonint'] + args, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            if r.returncode:
                return False, r.stdout.decode('utf-8', 'replace').strip()[-60:] or 'raspi-config error'
        return True, 'reboot'
    except Exception as e:
        return False, str(e)[:60]


if __name__ == '__main__':        # перевірка з термінала: python3 mhz19.py [auto|usb]
    import sys
    m = sys.argv[1] if len(sys.argv) > 1 else 'auto'
    print('Порти:', ports(m) or 'немає', '  консоль:', console_ports() or 'немає')
    fd_, port_, co2_, why_ = _find(m)
    print(f'MH-Z19 на {port_}: CO₂ {co2_} ppm (перша хвилина після ввімкнення — прогрів)' if fd_ is not None
          else f'MH-Z19 не знайдено: {why_} {port_}')
