"""deps.py — автоматичне встановлення Python-бібліотек станції.

Встановлює те, чого бракує для BLE/хмари: apt python3-dbus/python3-gi (основний BLE),
pip bless, paho-mqtt, bleak (запасний BLE, хмара, зовнішній сенсор).
Викликається у фоні при старті (main._start_integrations) і після OTA-оновлення
(updater). Будь-яка помилка лише логується: без бібліотек станція працює як раніше.
"""
import importlib
import importlib.util
import os
import site
import subprocess
import sys
import time

# модуль для імпорту -> пакет pip
OPTIONAL = {
    'bless': 'bless',
    'paho.mqtt': 'paho-mqtt',
    'bleak': 'bleak',
    'sensirion_gas_index_algorithm': 'sensirion-gas-index-algorithm',   # офіційні VOC/NOx індекси SGP41
}

# модуль -> пакет apt (основний BLE-бекенд ble_dbus; на Pi OS зазвичай уже є)
APT = {
    'dbus': 'python3-dbus',
    'gi': 'python3-gi',
    'PIL': 'python3-pil',      # v6.75: якісне перекодування фото (photoframe)
}

RETRY_SEC = 3600           # не частіше разу на годину, якщо встановлення не вдалось
PIP_TIMEOUT = 600
_MARK = os.path.join(os.path.dirname(os.path.abspath(__file__)), '.deps_attempt')


def _has(mod):
    try:
        return importlib.util.find_spec(mod) is not None
    except (ImportError, ValueError):
        return False


def missing():
    return [pkg for mod, pkg in OPTIONAL.items() if not _has(mod)]


def missing_apt():
    if not sys.platform.startswith('linux'):
        return []
    return [pkg for mod, pkg in APT.items() if not _has(mod)]


def apt_install(pkgs, log=print):
    """sudo -n apt-get install (без пароля, як у reboot). True, якщо вдалось."""
    if not pkgs:
        return True
    try:
        r = subprocess.run(['sudo', '-n', 'apt-get', 'install', '-y', '-q'] + list(pkgs),
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=PIP_TIMEOUT)
        if r.returncode == 0:
            log('deps: apt installed ' + ' '.join(pkgs))
            importlib.invalidate_caches()
            return True
        log('deps: apt failed: %s' % r.stdout.decode('utf-8', 'replace').strip().splitlines()[-1:])
    except Exception as e:
        log('deps: apt error: %s' % e)
    return False


def _refresh_path():
    """Після `pip --user` тека ~/.local/... могла з'явитися вперше — додаємо в sys.path."""
    try:
        us = site.getusersitepackages()
        if os.path.isdir(us) and us not in sys.path:
            site.addsitedir(us)
    except Exception:
        pass
    importlib.invalidate_caches()


def _recently_tried():
    try:
        return time.time() - os.path.getmtime(_MARK) < RETRY_SEC
    except OSError:
        return False


def _touch_mark():
    try:
        with open(_MARK, 'w') as f:
            f.write(str(time.time()))
    except OSError:
        pass


def pip_install(pkgs, log=print):
    """pip install пакетів; True, якщо хоч одна спроба завершилась успішно."""
    if not pkgs:
        return True
    base = [sys.executable, '-m', 'pip', 'install', '--disable-pip-version-check', '-q']
    variants = []
    if not (hasattr(os, 'geteuid') and os.geteuid() == 0):
        variants.append(['--user', '--break-system-packages'])
    variants += [['--break-system-packages'], []]
    for extra in variants:
        cmd = base + extra + list(pkgs)
        try:
            r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                               timeout=PIP_TIMEOUT)
            if r.returncode == 0:
                log('deps: installed ' + ' '.join(pkgs))
                _refresh_path()
                return True
            log('deps: pip failed (%s): %s' % (' '.join(extra) or 'plain',
                r.stdout.decode('utf-8', 'replace').strip().splitlines()[-1:]))
        except Exception as e:
            log('deps: pip error: %s' % e)
    return False


def ensure(log=print, force=False):
    """Доставляє бракуючі бібліотеки. Повертає список тих, яких досі немає."""
    need, need_apt = missing(), missing_apt()
    if not need and not need_apt:
        return []
    if not force and _recently_tried():
        return need_apt + need
    _touch_mark()
    if need_apt:
        log('deps: apt ' + ' '.join(need_apt))
        apt_install(need_apt, log=log)
    if need:
        log('deps: pip ' + ' '.join(need))
        pip_install(need, log=log)
    return missing_apt() + missing()


if __name__ == '__main__':
    left = ensure(force=True)
    print('missing:', left or 'none')
