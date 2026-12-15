"""display_ctl.py — керування яскравістю та живленням екрана (Raspberry Pi).

Порядок спроб:
  1. sysfs-підсвітка /sys/class/backlight/* (офіційний DSI Touch Display та
     більшість DSI-панелей) — справжня яскравість і повне вимкнення підсвітки.
     Потрібне право запису: install.sh ставить udev-правило
     /etc/udev/rules.d/99-airstation-backlight.rules.
  2. Програмне затемнення (будь-який екран, зокрема HDMI): кадр накривається
     напівпрозорим чорним, «вимкнений» екран малюється чорним.

Якщо файл підсвітки є, але без прав запису, пробуємо `sudo -n tee` (на Raspberry
Pi OS користувач pi зазвичай має sudo без пароля) — тоді працює й без udev-правила.
Усе безпечно: жодних винятків назовні.
"""
import glob, os, subprocess

_STATE = {'path': None, 'max': 255, 'writable': False, 'checked': False, 'sudo': None}


def _detect():
    if _STATE['checked']:
        return _STATE
    _STATE['checked'] = True
    for d in sorted(glob.glob('/sys/class/backlight/*')):
        b = os.path.join(d, 'brightness')
        if not os.path.exists(b):
            continue
        _STATE['path'] = d
        try:
            with open(os.path.join(d, 'max_brightness')) as f:
                _STATE['max'] = max(1, int(f.read().strip()))
        except Exception:
            _STATE['max'] = 255
        _STATE['writable'] = os.access(b, os.W_OK)
        break
    return _STATE


def _sudo_ok():
    """Чи можна писати у файл підсвітки через sudo без пароля (перевіряється раз)."""
    if _STATE['sudo'] is None:
        try:
            cur = open(os.path.join(_STATE['path'], 'brightness')).read().strip()
            r = subprocess.run(['sudo', '-n', 'tee', os.path.join(_STATE['path'], 'brightness')],
                               input=cur.encode(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)
            _STATE['sudo'] = (r.returncode == 0)
        except Exception:
            _STATE['sudo'] = False
    return _STATE['sudo']


def backend():
    """'sysfs' — апаратна підсвітка; 'sysfs-ro' — є, але без прав (потрібне
    udev-правило); 'soft' — лише програмне затемнення."""
    st = _detect()
    if st['path'] and (st['writable'] or _sudo_ok()):
        return 'sysfs'
    if st['path']:
        return 'sysfs-ro'
    return 'soft'


def describe():
    b = backend()
    if b == 'sysfs':
        return 'підсвітка: ' + os.path.basename(_STATE['path'])
    if b == 'sysfs-ro':
        return 'підсвітка без прав (запустіть install.sh)'
    return 'програмне затемнення'


def _write(name, val):
    path = os.path.join(_STATE['path'], name)
    try:
        with open(path, 'w') as f:
            f.write(str(int(val)))
        return True
    except Exception:
        pass
    if _STATE['sudo']:
        try:
            r = subprocess.run(['sudo', '-n', 'tee', path], input=str(int(val)).encode(),
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=3)
            return r.returncode == 0
        except Exception:
            return False
    return False


def set_level(pct):
    """Встановити яскравість 1..100 %. True, якщо застосовано апаратно."""
    if backend() != 'sysfs':
        return False
    pct = max(1, min(100, int(pct)))
    raw = max(1, int(round(_STATE['max'] * pct / 100.0)))
    return _write('brightness', raw)


def set_power(on):
    """Увімкнути/вимкнути підсвітку. True, якщо застосовано апаратно."""
    if backend() != 'sysfs':
        return False
    if os.path.exists(os.path.join(_STATE['path'], 'bl_power')):
        return _write('bl_power', 0 if on else 4)
    return True if on else _write('brightness', 0)
