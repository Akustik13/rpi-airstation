"""wifi_ctl.py — Wi-Fi станції через NetworkManager (nmcli), для додатка по BLE (v6.71).

Ops у remote_api: wifi_status, wifi_scan, wifi_connect (PIN), wifi_forget (PIN).
Підключення йде у фоні (може обірвати поточну мережу), результат — у wifi_status['last'].
Усі виклики nmcli — з input='' (без stdin інструменти BlueZ/NM можуть зависати) і з
повтором через `sudo -n`, якщо бракує прав.
"""
import subprocess
import threading
import time

LAST = {'state': 'idle', 'ssid': '', 'msg': '', 'at': 0.0}
_busy = threading.Lock()


def _nm(args, timeout=25):
    """-> (rc, stdout). Спершу без sudo, при відмові в правах — sudo -n."""
    for pre in ([], ['sudo', '-n']):
        try:
            r = subprocess.run(pre + ['nmcli'] + args, capture_output=True, text=True,
                               timeout=timeout, input='')
        except FileNotFoundError:
            return 127, 'nmcli не знайдено (NetworkManager не встановлено)'
        except subprocess.TimeoutExpired:
            return 124, 'nmcli: тайм-аут'
        out = (r.stdout or '') + (r.stderr or '')
        if r.returncode == 0:
            return 0, r.stdout
        low = out.lower()
        if not pre and ('not authorized' in low or 'insufficient privileges' in low or 'permission' in low):
            continue
        return r.returncode, out.strip()
    return 1, 'немає прав (потрібен sudo без пароля)'


def _split(line):
    """nmcli -t екранує ':' як '\\:'."""
    out, cur, esc = [], '', False
    for ch in line:
        if esc:
            cur += ch; esc = False
        elif ch == '\\':
            esc = True
        elif ch == ':':
            out.append(cur); cur = ''
        else:
            cur += ch
    out.append(cur)
    return out


def _device():
    rc, out = _nm(['-t', '-f', 'DEVICE,TYPE,STATE,CONNECTION', 'device'])
    if rc != 0:
        return None
    for ln in out.splitlines():
        f = _split(ln)
        if len(f) >= 4 and f[1] == 'wifi':
            return {'device': f[0], 'state': f[2], 'connection': f[3]}
    return None


def saved():
    """{ssid: назва з'єднання}. Назва може відрізнятися від SSID (напр. 'preconfigured' з Raspberry Pi Imager)."""
    rc, out = _nm(['-t', '-f', 'NAME,TYPE', 'connection', 'show'])
    if rc != 0:
        return {}
    res = {}
    for ln in out.splitlines():
        f = _split(ln)
        if len(f) < 2 or 'wireless' not in f[1]:
            continue
        rc2, ss = _nm(['-g', '802-11-wireless.ssid', 'connection', 'show', 'id', f[0]])
        res[(ss.strip() if rc2 == 0 and ss.strip() else f[0])] = f[0]
    return res


def status():
    d = _device()
    res = {'available': d is not None, 'connected': False, 'ssid': '', 'ip': '', 'signal': None,
           'device': (d or {}).get('device', ''), 'last': dict(LAST)}
    if not d:
        rc, out = _nm(['-t', 'general'])
        res['error'] = out if rc != 0 else 'Wi-Fi адаптер не знайдено'
        return res
    res['connected'] = d['state'] == 'connected'
    rc, out = _nm(['-t', '-f', 'ACTIVE,SSID,SIGNAL', 'device', 'wifi', 'list', '--rescan', 'no'])
    if rc == 0:
        for ln in out.splitlines():
            f = _split(ln)
            if len(f) >= 3 and f[0] == 'yes':
                res['ssid'] = f[1]
                try:
                    res['signal'] = int(f[2])
                except ValueError:
                    pass
    rc, out = _nm(['-t', '-g', 'IP4.ADDRESS', 'device', 'show', d['device']])
    if rc == 0 and out.strip():
        res['ip'] = out.strip().splitlines()[0].split('/')[0]
    return res


def scan():
    rc, out = _nm(['-t', '-f', 'IN-USE,SSID,SIGNAL,SECURITY', 'device', 'wifi', 'list', '--rescan', 'yes'], timeout=30)
    if rc != 0:
        raise RuntimeError(out or 'scan failed')
    known = set(saved())
    best = {}
    for ln in out.splitlines():
        f = _split(ln)
        if len(f) < 4 or not f[1]:
            continue
        ssid = f[1]
        try:
            sig = int(f[2])
        except ValueError:
            sig = 0
        e = best.get(ssid)
        if e is None or sig > e['signal'] or f[0] == '*':
            best[ssid] = {'ssid': ssid, 'signal': sig, 'security': f[3] or '',
                          'open': f[3] in ('', '--'), 'saved': ssid in known,
                          'active': f[0] == '*' or (e or {}).get('active', False)}
    return sorted(best.values(), key=lambda e: (not e['active'], -e['signal']))


def connect(ssid, password='', hidden=False):
    """Фонове підключення. Результат — LAST (state connecting → ok | error)."""
    ssid = str(ssid or '').strip()
    if not ssid:
        raise ValueError('ssid')
    if not _busy.acquire(blocking=False):
        raise RuntimeError('busy')
    LAST.update(state='connecting', ssid=ssid, msg='', at=time.time())

    def _go():
        try:
            known = saved()
            if password == '' and ssid in known:
                rc, out = _nm(['connection', 'up', 'id', known[ssid]], timeout=45)
            else:
                args = ['device', 'wifi', 'connect', ssid]
                if password:
                    args += ['password', password]
                if hidden:
                    args += ['hidden', 'yes']
                rc, out = _nm(args, timeout=45)
            if rc == 0:
                LAST.update(state='ok', msg=status().get('ip', ''), at=time.time())
            else:
                LAST.update(state='error', msg=(out or f'rc {rc}')[-160:], at=time.time())
        except Exception as e:
            LAST.update(state='error', msg=str(e)[:160], at=time.time())
        finally:
            _busy.release()
    threading.Thread(target=_go, name='wifi_connect', daemon=True).start()
    return {'started': True, 'ssid': ssid}


def forget(ssid):
    ssid = str(ssid)
    rc, out = _nm(['connection', 'delete', 'id', saved().get(ssid, ssid)])
    if rc != 0:
        raise RuntimeError(out or 'forget failed')
    return {'forgot': ssid}
