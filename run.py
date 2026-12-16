#!/usr/bin/env python3
"""Запуск AirStation з «охоронцем» (v6.48).

Examples:
  python3 run.py                 # Raspberry Pi / real sensors
  python3 run.py --demo          # PC test/demo
  python3 run.py --windowed --demo
  python3 run.py --fbdev /dev/fb1

Що робить охоронець:
  1. Перед запуском екрана перевіряє оновлення на GitHub (коротко, ≤ 8 с; без
     мережі — просто йде далі) і, якщо є новіша версія, ставить її.
  2. Запускає програму (main.py) окремим процесом. Якщо вона впала — пише причину
     в ~/airstation_logs/crash.log, знову перевіряє оновлення і перезапускає.
  3. Після 2 швидких падінь поспіль вмикає безпечний режим (без Bluetooth),
     щоб екран і оновлення працювали, навіть якщо винен BLE/D-Bus.
Вихід із програми кнопкою «Вийти» (код 0) — охоронець теж завершується.
"""
import json
import os
import subprocess
import sys
import time

APP = os.path.dirname(os.path.abspath(__file__))
LOG_DIR = os.path.expanduser('~/airstation_logs')
CRASH_LOG = os.path.join(LOG_DIR, 'crash.log')
STATE = os.path.join(LOG_DIR, 'guard_state.json')
FAST = 90          # падіння раніше ніж за 90 с після старту — «швидке»
SAFE_AFTER = 2     # скільки швидких падінь поспіль до безпечного режиму


def _log(msg):
    line = time.strftime('%Y-%m-%d %H:%M:%S ') + msg
    print('[guard] ' + msg, flush=True)
    try:
        os.makedirs(LOG_DIR, exist_ok=True)
        with open(CRASH_LOG, 'a', encoding='utf-8') as f:
            f.write(line + '\n')
    except Exception:
        pass


def _load():
    try:
        with open(STATE, encoding='utf-8') as f:
            return json.load(f)
    except Exception:
        return {'fast_fails': 0}


def _save(st):
    try:
        os.makedirs(LOG_DIR, exist_ok=True)
        with open(STATE, 'w', encoding='utf-8') as f:
            json.dump(st, f)
    except Exception:
        pass


def check_update():
    """Оновлення до старту екрана. True — оновлено (треба перезапустити охоронця)."""
    if '--demo' in sys.argv or os.environ.get('AIRSTATION_NO_OTA') == '1':
        return False
    try:
        sys.path.insert(0, APP)
        import updater
        lv = updater.local_version()
        rv = updater.remote_version(timeout=8)
        if rv is None:
            _log(f'OTA: немає зв\'язку з GitHub, працюю на {lv}')
            return False
        if not updater._newer(rv, lv):
            return False
        _log(f'OTA: є оновлення {lv} → {rv}, ставлю перед запуском')
        ok, msg = updater.download_and_apply('all', log=lambda m: _log('OTA: ' + m))
        _log(f'OTA: {msg}')
        return bool(ok)
    except Exception as e:
        _log(f'OTA: помилка перевірки: {e}')
        return False


def _tail(path, n=40):
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            return ''.join(f.readlines()[-n:])
    except Exception:
        return ''


def guard():
    if check_update():
        os.execv(sys.executable, [sys.executable, os.path.abspath(__file__)] + sys.argv[1:])
    st = _load()
    while True:
        env = dict(os.environ)
        safe = st.get('fast_fails', 0) >= SAFE_AFTER
        if safe:
            env['AIRSTATION_SAFE'] = '1'
            _log(f"безпечний режим: {st.get('fast_fails')} швидких падінь поспіль — Bluetooth вимкнено")
        err_path = os.path.join(LOG_DIR, 'last_stderr.txt')
        os.makedirs(LOG_DIR, exist_ok=True)
        t0 = time.time()
        out_path = os.path.join(LOG_DIR, 'last_stdout.txt')
        with open(err_path, 'w', encoding='utf-8') as errf, open(out_path, 'w', encoding='utf-8') as outf:
            # stderr — і у файл (причина падіння), і далі в консоль не потрібен
            p = subprocess.Popen([sys.executable, '-X', 'faulthandler', os.path.join(APP, 'main.py')] + sys.argv[1:],
                                 cwd=APP, env=dict(env, PYTHONUNBUFFERED='1'), stdout=outf, stderr=errf)
            rc = None
            try:
                while rc is None:
                    try:
                        rc = p.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        if st.get('fast_fails', 0) and time.time() - t0 > FAST:
                            st['fast_fails'] = 0      # працює стабільно — наступний старт уже звичайний
                            _save(st)
            except KeyboardInterrupt:
                p.terminate()
                return
        dt = time.time() - t0
        if rc == 0:
            st['fast_fails'] = 0
            _save(st)
            return                       # звичайний вихід («Вийти» або перезапуск через OTA)
        _log(f'програма впала: код {rc}, пропрацювала {dt:.0f} с{" (безпечний режим)" if safe else ""}\n'
             + '--- stderr ---\n' + _tail(err_path) + '--- останні рядки stdout ---\n' + _tail(out_path, 25))
        st['fast_fails'] = st.get('fast_fails', 0) + 1 if dt < FAST else 0
        st['last_rc'] = rc
        st['last_crash'] = time.strftime('%Y-%m-%d %H:%M:%S')
        _save(st)
        if check_update():
            st['fast_fails'] = 0
            _save(st)
            os.execv(sys.executable, [sys.executable, os.path.abspath(__file__)] + sys.argv[1:])
        time.sleep(3 if st['fast_fails'] < 5 else 30)


if __name__ == '__main__':
    if os.environ.get('AIRSTATION_NO_GUARD') == '1':
        from main import main
        main()
    else:
        guard()
