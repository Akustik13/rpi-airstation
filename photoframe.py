"""photoframe.py — сховище фото для режиму фоторамки (v6.62).

Без pygame-дисплея: лише файли, приймання фото шматками (BLE/хмара),
нормалізація розміру, мініатюри. Малює фото main.py (екран 'photo').

Фото лежать у ~/airstation_photos (переживають OTA-оновлення).
Тестові пейзажі з теки photos/ репозиторію копіюються туди один раз.

Операції протоколу (docs/PROTOCOL.md §7) обробляє handle_op():
    photo_list, photo_thumb, photo_begin, photo_chunk, photo_end,
    photo_delete, photo_show, photo_fetch
"""
import base64
import hashlib
import io
import os
import random
import re
import shutil
import threading
import time

APP_DIR = os.path.dirname(os.path.abspath(__file__))
SAMPLES_DIR = os.path.join(APP_DIR, 'photos')
PHOTO_DIR = os.path.expanduser(os.environ.get('AIRSTATION_PHOTOS', '~/airstation_photos'))
THUMB_DIR = os.path.join(PHOTO_DIR, '.thumbs')
CLOUD_SUB = 'cloud'
EXTS = ('.jpg', '.jpeg', '.png', '.bmp', '.webp')

MAX_BYTES = 12 * 1024 * 1024      # одне фото до 12 МБ (до стиснення)
MAX_PHOTOS = 300
CHUNK = 3072                      # сирих байтів у шматку → ~4 КБ base64 (буфер BLE 8 КБ)
MAX_W, MAX_H = 1920, 1080         # більші фото зменшуються при збереженні

_lock = threading.Lock()
_uploads = {}                     # tid -> {name, size, path, got, seq, ts, sha}
_rev = [0]                        # росте при кожній зміні списку — main.py перечитує


# ── Налаштування окремого фото (v6.64): ~/airstation_photos/.meta.json ───────
#   rot   — додатковий поворот 0/90/180/270 (за годинниковою)
#   fit   — '' (як для всіх) / auto / cover / fit
#   align — кадр при обрізанні: center / top / bottom / left / right
#   hidden — true: не показувати в рамці (лишається у списку)
META_FILE = '.meta.json'
META_KEYS = {'rot': (0, 90, 180, 270), 'fit': ('', 'auto', 'cover', 'fit'),
             'align': ('center', 'top', 'bottom', 'left', 'right'), 'hidden': (False, True)}
META_DEFAULT = {'rot': 0, 'fit': '', 'align': 'center', 'hidden': False, 'crop': None}
# crop (v6.73): {z 1..8, cx 0..1, cy 0..1} — кадрування з додатка; None = без. Деталі: crop_rect().
_meta_cache = {'mt': None, 'd': {}}


def _meta_all():
    p = os.path.join(PHOTO_DIR, META_FILE)
    try:
        mt = os.path.getmtime(p)
    except Exception:
        return {}
    if _meta_cache['mt'] != mt:
        try:
            import json
            with open(p, encoding='utf-8') as f:
                d = json.load(f)
            _meta_cache['d'] = d if isinstance(d, dict) else {}
        except Exception:
            _meta_cache['d'] = {}
        _meta_cache['mt'] = mt
    return _meta_cache['d']


def meta(name):
    m = dict(META_DEFAULT)
    m.update(_meta_all().get(str(name), {}))
    return m


def set_meta(name, **kw):
    import json
    _path(name)                           # фото має існувати
    with _lock:
        d = dict(_meta_all())
        m = dict(META_DEFAULT); m.update(d.get(name, {}))
        for k, v in kw.items():
            if k == 'crop':
                m['crop'] = norm_crop(v)
                continue
            if k not in META_KEYS or v is None:
                continue
            if k == 'rot':
                v = int(v) % 360
            elif k == 'hidden':
                v = v in (True, 1, '1', 'true')
            else:
                v = str(v)
            if v not in META_KEYS[k]:
                raise ValueError(f'bad_{k}')
            m[k] = v
        m = {k: v for k, v in m.items() if v != META_DEFAULT[k]}
        if m:
            d[name] = m
        else:
            d.pop(name, None)
        p = os.path.join(PHOTO_DIR, META_FILE)
        tmp = p + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump(d, f, ensure_ascii=False, indent=1)
        os.replace(tmp, p)
        _meta_cache['mt'] = None
    _bump()
    return meta(name)


def norm_crop(v):
    """None/порожнє/z≈1 по центру → None; інакше {z, cx, cy} в межах."""
    if not v:
        return None
    if not isinstance(v, dict):
        raise ValueError('bad_crop')
    try:
        z = min(8.0, max(1.0, float(v.get('z', 1))))
        cx = min(1.0, max(0.0, float(v.get('cx', 0.5))))
        cy = min(1.0, max(0.0, float(v.get('cy', 0.5))))
    except (TypeError, ValueError):
        raise ValueError('bad_crop')
    return {'z': round(z, 4), 'cx': round(cx, 4), 'cy': round(cy, 4)}


def crop_rect(w, h, crop, aspect=16 / 9):
    """Виріз (x, y, cw, ch) у картинці w×h (уже після EXIF і rot): найбільший 16:9 усередині,
    зменшений у z разів, центр (cx·w, cy·h), притиснутий до меж."""
    if w / h > aspect:
        cw, ch = h * aspect, float(h)
    else:
        cw, ch = float(w), w / aspect
    z = float(crop.get('z', 1)) or 1.0
    cw, ch = cw / z, ch / z
    x = min(max(float(crop.get('cx', .5)) * w - cw / 2, 0), w - cw)
    y = min(max(float(crop.get('cy', .5)) * h - ch / 2, 0), h - ch)
    return int(round(x)), int(round(y)), max(1, int(round(cw))), max(1, int(round(ch)))


def _drop_meta(name):
    try:
        if name in _meta_all():
            set_meta(name, **META_DEFAULT)
    except Exception:
        pass


def rotate_extra(surf, rot):
    import pygame as pg
    return pg.transform.rotate(surf, -int(rot)) if rot else surf


def rev():
    return _rev[0]


def _bump():
    _rev[0] += 1


def ensure_dir():
    """Створює теку і один раз кладе туди тестові пейзажі."""
    try:
        os.makedirs(THUMB_DIR, exist_ok=True)
        marker = os.path.join(PHOTO_DIR, '.seeded')
        if not os.path.exists(marker):
            if os.path.isdir(SAMPLES_DIR):
                for fn in sorted(os.listdir(SAMPLES_DIR)):
                    if fn.lower().endswith(EXTS):
                        dst = os.path.join(PHOTO_DIR, fn)
                        if not os.path.exists(dst):
                            shutil.copy2(os.path.join(SAMPLES_DIR, fn), dst)
            with open(marker, 'w') as f:
                f.write(time.strftime('%Y-%m-%d %H:%M:%S'))
            _bump()
    except Exception as e:
        print('photoframe: ensure_dir', e)


def _safe_name(name, ext='.jpg'):
    base = os.path.basename(str(name or '')).strip()
    stem, e = os.path.splitext(base)
    stem = re.sub(r'[^\w\-. ]+', '_', stem, flags=re.UNICODE).strip(' ._')[:60] or 'photo'
    e = e.lower() if e.lower() in EXTS else ext
    return stem + e


def _unique(name):
    stem, e = os.path.splitext(name)
    n, cand = 1, name
    while os.path.exists(os.path.join(PHOTO_DIR, cand)):
        n += 1
        cand = f'{stem}_{n}{e}'
    return cand


def _path(name):
    """name — 'x.jpg' або 'cloud/x.jpg' (теку cloud/ наповнює cloud_photos.py з сервера)."""
    name = str(name).replace('\\', '/').lstrip('/')
    parts = name.split('/')
    if len(parts) == 2 and parts[0] == CLOUD_SUB:
        p = os.path.join(PHOTO_DIR, CLOUD_SUB, os.path.basename(parts[1]))
    else:
        p = os.path.join(PHOTO_DIR, os.path.basename(name))
    if not os.path.isfile(p):
        raise ValueError('no_such_photo')
    return p


def path_of(name):
    try:
        return _path(name)
    except Exception:
        return None


def _list(sub=''):
    d = os.path.join(PHOTO_DIR, sub) if sub else PHOTO_DIR
    try:
        items = [f for f in os.listdir(d) if f.lower().endswith(EXTS) and not f.startswith('.')]
    except Exception:
        return []
    out = []
    for f in items:
        try:
            out.append((os.path.getmtime(os.path.join(d, f)), (sub + '/' + f) if sub else f))
        except Exception:
            pass
    return out


def photos():
    """Імена фото, від найстаріших до найновіших (порядок показу 'seq').
    Свої (надіслані з телефона) + cloud/… (синхронізовані з сервера)."""
    return [n for _t, n in sorted(_list() + _list(CLOUD_SUB))]


def signature():
    """Змінюється, коли в теках щось додали/видалили — main.py тоді перечитує список."""
    sig = [_rev[0]]
    for d in (PHOTO_DIR, os.path.join(PHOTO_DIR, CLOUD_SUB)):
        try:
            sig.append(os.stat(d).st_mtime_ns)
        except Exception:
            sig.append(0)
    return tuple(sig)


def info(name):
    p = path_of(name) or ''
    d = {'name': name, 'size': 0, 'ts': 0, 'cloud': name.startswith(CLOUD_SUB + '/')}
    try:
        st = os.stat(p)
        d['size'] = st.st_size
        d['ts'] = int(st.st_mtime)
    except Exception:
        pass
    return d


def free_mb():
    try:
        return round(shutil.disk_usage(PHOTO_DIR).free / 1048576)
    except Exception:
        return None


# ── EXIF-орієнтація (телефони пишуть фото «боком» + тег, як повернути) ───────
def exif_orientation(path):
    """1..8 з тегу EXIF 0x0112 JPEG-файлу; 1 — якщо немає. Без зовнішніх бібліотек."""
    try:
        with open(path, 'rb') as f:
            if f.read(2) != b'\xff\xd8':
                return 1
            while True:
                m = f.read(2)
                if len(m) < 2 or m[0] != 0xFF:
                    return 1
                if m[1] in (0xD9, 0xDA):          # кінець / початок даних — тегу немає
                    return 1
                ln = int.from_bytes(f.read(2), 'big')
                if m[1] == 0xE1:
                    seg = f.read(ln - 2)
                    if seg[:6] != b'Exif\x00\x00':
                        continue
                    t = seg[6:]
                    bo = 'little' if t[:2] == b'II' else 'big'
                    ifd = int.from_bytes(t[4:8], bo)
                    n = int.from_bytes(t[ifd:ifd + 2], bo)
                    for i in range(n):
                        e = t[ifd + 2 + 12 * i: ifd + 14 + 12 * i]
                        if int.from_bytes(e[0:2], bo) == 0x0112:
                            v = int.from_bytes(e[8:10], bo)
                            return v if 1 <= v <= 8 else 1
                    return 1
                f.seek(ln - 2, 1)
    except Exception:
        return 1


def apply_orientation(surf, o):
    """Повертає surface так, як його треба показувати (EXIF orientation o)."""
    import pygame as pg
    if o in (2, 4):
        surf = pg.transform.flip(surf, o == 2, o == 4)
    elif o == 3:
        surf = pg.transform.rotate(surf, 180)
    elif o == 5:
        surf = pg.transform.rotate(pg.transform.flip(surf, True, False), 90)
    elif o == 6:
        surf = pg.transform.rotate(surf, -90)
    elif o == 7:
        surf = pg.transform.rotate(pg.transform.flip(surf, True, False), -90)
    elif o == 8:
        surf = pg.transform.rotate(surf, 90)
    return surf


def load_upright(path):
    """pygame.image.load + поворот за EXIF (фото, зняті вертикально)."""
    pg = _pg()
    s = pg.image.load(path)
    o = exif_orientation(path)
    return apply_orientation(s, o) if o != 1 else s


# ── Зображення (pygame без дисплея) ───────────────────────────────────────────
def _pg():
    import pygame
    if not pygame.image.get_extended():
        raise RuntimeError('pygame без підтримки JPEG')
    return pygame


JPEG_Q = 92                     # v6.75: якість перекодування фото (PIL)


def _save_jpeg(surf, path, quality=None):
    """quality задано → через PIL (quality, без субдискретизації кольору), якщо PIL є;
    інакше pygame (~85, не налаштовується)."""
    pg = _pg()
    tmp = path + '.tmp.jpg'
    done = False
    if quality:
        try:
            from PIL import Image
            img = Image.frombytes('RGB', surf.get_size(), pg.image.tostring(surf, 'RGB'))
            img.save(tmp, 'JPEG', quality=int(quality), subsampling=0, optimize=True)
            done = True
        except Exception:
            done = False
    if not done:
        pg.image.save(surf, tmp)
    os.replace(tmp, path)


def normalize(path):
    """Зменшує завеликі фото до MAX_W×MAX_H і зберігає як JPEG. Повертає (шлях, w, h)."""
    pg = _pg()
    o = exif_orientation(path)
    surf = apply_orientation(pg.image.load(path), o)
    w, h = surf.get_size()
    if w < 16 or h < 16:
        raise ValueError('image_too_small')
    # вертикальні фото: обмежуємо висоту екраном, а не 1920 по ширині
    k = min(1.0, MAX_W / max(w, h), MAX_H / min(w, h)) if h > w else min(1.0, MAX_W / w, MAX_H / h)
    ext = os.path.splitext(path)[1].lower()
    if k < 1.0 or o != 1 or ext not in ('.jpg', '.jpeg'):
        if k < 1.0:
            surf = pg.transform.smoothscale(surf.convert_alpha() if surf.get_bitsize() < 24 else surf,
                                            (max(1, int(w * k)), max(1, int(h * k))))
        if surf.get_bitsize() == 32 or surf.get_flags() & pg.SRCALPHA:
            flat = pg.Surface(surf.get_size())
            flat.fill((0, 0, 0)); flat.blit(surf, (0, 0)); surf = flat
        new = os.path.splitext(path)[0] + '.jpg'
        _save_jpeg(surf, new, quality=JPEG_Q)
        if new != path:
            try:
                os.remove(path)
            except Exception:
                pass
        path = new
        w, h = surf.get_size()
    return path, w, h


def thumb(name, size=200):
    """Мініатюра JPEG (base64) для списку в додатку. Кешується в .thumbs/."""
    size = max(48, min(int(size or 200), 1280))   # v6.77: до 1280 — перегляд «спогадів дня» на телефоні
    p = _path(name)
    rot = meta(name)['rot']
    key = hashlib.sha1(f'{name}|{os.path.getmtime(p)}|{size}|r{rot}'.encode()).hexdigest()[:16]
    tp = os.path.join(THUMB_DIR, key + '.jpg')
    if not os.path.exists(tp):
        pg = _pg()
        s = rotate_extra(load_upright(p), rot)
        w, h = s.get_size()
        k = size / max(w, h)
        s = pg.transform.smoothscale(s, (max(1, int(w * k)), max(1, int(h * k))))
        if s.get_bitsize() == 32:
            flat = pg.Surface(s.get_size()); flat.blit(s, (0, 0)); s = flat
        os.makedirs(THUMB_DIR, exist_ok=True)
        _save_jpeg(s, tp, quality=85 if size > 400 else None)
    with open(tp, 'rb') as f:
        data = f.read()
    return {'name': name, 'b64': base64.b64encode(data).decode('ascii'), 'bytes': len(data)}


# ── Приймання фото шматками ───────────────────────────────────────────────────
def _gc():
    now = time.time()
    for tid, u in list(_uploads.items()):
        if now - u['ts'] > 300:          # 5 хв без шматків — кидаємо
            _abort(tid)


def _abort(tid):
    u = _uploads.pop(tid, None)
    if u:
        try:
            os.remove(u['path'])
        except Exception:
            pass


def begin(name, size, sha1=None, info=None):
    ensure_dir()
    size = int(size)
    if size <= 0 or size > MAX_BYTES:
        raise ValueError('bad_size')
    if len(photos()) >= MAX_PHOTOS:
        raise ValueError('too_many_photos')
    fm = free_mb()
    if fm is not None and fm < 50:
        raise ValueError('disk_full')
    with _lock:
        _gc()
        tid = hashlib.sha1(f'{name}{size}{time.time()}{random.random()}'.encode()).hexdigest()[:10]
        path = os.path.join(PHOTO_DIR, f'.upload_{tid}.part')
        open(path, 'wb').close()
        _uploads[tid] = {'name': _safe_name(name), 'size': size, 'path': path, 'got': 0,
                         'seq': -1, 'ts': time.time(), 'sha': (sha1 or '').lower(), 'info': info}
    return {'tid': tid, 'chunk': CHUNK}


def chunk(tid, seq, b64):
    with _lock:
        u = _uploads.get(str(tid))
        if not u:
            raise ValueError('no_upload')
        seq = int(seq)
        if seq == u['seq']:               # повтор того самого шматка (втрачена відповідь)
            return {'got': u['got']}
        if seq != u['seq'] + 1:
            raise ValueError(f'bad_seq expected {u["seq"] + 1}')
        data = base64.b64decode(b64)
        if u['got'] + len(data) > u['size']:
            _abort(tid)
            raise ValueError('too_much_data')
        with open(u['path'], 'ab') as f:
            f.write(data)
        u['got'] += len(data); u['seq'] = seq; u['ts'] = time.time()
        return {'got': u['got']}


def end(tid):
    with _lock:
        u = _uploads.pop(str(tid), None)
    if not u:
        raise ValueError('no_upload')
    try:
        if u['got'] != u['size']:
            raise ValueError(f'incomplete {u["got"]}/{u["size"]}')
        if u['sha']:
            h = hashlib.sha1()
            with open(u['path'], 'rb') as f:
                h.update(f.read())
            if h.hexdigest() != u['sha']:
                raise ValueError('bad_sha1')
        name = _unique(u['name'])
        dst = os.path.join(PHOTO_DIR, name)
        os.replace(u['path'], dst)
    except Exception:
        try:
            os.remove(u['path'])
        except Exception:
            pass
        raise
    pre = None
    try:
        import photo_albums
        pre = photo_albums.read_exif(dst)          # v6.76: до зменшення — воно стирає EXIF
    except Exception as e:
        print('photoframe: exif', e)
    try:
        dst, w, h = normalize(dst)
    except Exception as e:
        try:
            os.remove(dst)
        except Exception:
            pass
        raise ValueError(f'bad_image: {e}')
    _bump()
    try:
        import photo_albums
        photo_albums.remember(os.path.basename(dst), pre, photo_albums.norm_info(u.get('info')))
    except Exception as e:
        print('photoframe: index', e)
    return {'name': os.path.basename(dst), 'w': w, 'h': h, 'size': os.path.getsize(dst)}


def add_bytes(name, data):
    """Додати фото одним шматком (з URL або локально)."""
    r = begin(name, len(data))
    tid = r['tid']
    for i, off in enumerate(range(0, len(data), CHUNK)):
        chunk(tid, i, base64.b64encode(data[off:off + CHUNK]))
    return end(tid)


def fetch(url, timeout=20):
    """Завантажити фото з http(s)-адреси (для хмари / власного сервера)."""
    url = str(url)
    if not re.match(r'^https?://', url):
        raise ValueError('bad_url')
    from urllib.request import Request, urlopen
    with urlopen(Request(url, headers={'User-Agent': 'airstation-photoframe'}), timeout=timeout) as r:
        data = r.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ValueError('bad_size')
    name = os.path.basename(url.split('?')[0]) or 'photo.jpg'
    return add_bytes(name, data)


def delete(name):
    if str(name).startswith(CLOUD_SUB + '/'):
        raise ValueError('cloud_photo')      # їх власник — сервер, видаляти там
    p = _path(name)
    os.remove(p)
    _drop_meta(str(name))
    try:
        import photo_albums
        photo_albums.forget(str(name))
    except Exception:
        pass
    _bump()
    return {'deleted': os.path.basename(p)}


# ── Протокол ──────────────────────────────────────────────────────────────────
WRITE_OPS = {'photo_begin', 'photo_chunk', 'photo_end', 'photo_delete', 'photo_show', 'photo_fetch', 'photo_meta',
             'photo_album', 'photo_source', 'photo_info'}


def _with_info(n):
    d = dict(info(n), meta=meta(n))
    try:
        import photo_albums
        d.update(photo_albums.info(n))
    except Exception:
        pass
    return d


def handle_op(op, a, get_setting, set_setting, show=None):
    """Викликається з remote_api._dispatch. show(name|None) — показати фото на станції."""
    ensure_dir()
    import photo_albums
    if op in photo_albums.OPS:
        return photo_albums.handle_op(op, a, get_setting, set_setting, show)
    if op == 'photo_list':
        names = photos()
        try:
            photo_albums.refresh(names)
        except Exception as e:
            print('photoframe: index', e)
        return {'list': [_with_info(n) for n in names], 'source': get_setting('photo_src', 'all'), 'current': get_setting('photo_cur', ''),
                'frame': get_setting('photo_frame', '0') == '1', 'free_mb': free_mb(),
                'max_bytes': MAX_BYTES, 'chunk': CHUNK, 'max_w': MAX_W, 'max_h': MAX_H}
    if op == 'photo_thumb':
        return thumb(a['name'], a.get('size', 200))
    if op == 'photo_begin':
        return begin(a.get('name', 'photo.jpg'), a['size'], a.get('sha1'),
                     {k: a[k] for k in ('taken', 'lat', 'lon') if k in a} or None)
    if op == 'photo_chunk':
        return chunk(a['tid'], a['seq'], a['b64'])
    if op == 'photo_end':
        r = end(a['tid'])
        if a.get('show'):
            set_setting('photo_cur', r['name'])
            if show:
                show(r['name'])
        return r
    if op == 'photo_meta':
        # {name} — прочитати; {name, rot?, fit?, align?, hidden?} — змінити
        kw = {k: a[k] for k in list(META_KEYS) + ['crop'] if k in a}
        m = set_meta(a['name'], **kw) if kw else meta(a['name'])
        if kw and show and a.get('show'):
            set_setting('photo_cur', str(a['name']))
            show(str(a['name']))
        return {'name': a['name'], 'meta': m}
    if op == 'photo_delete':
        return delete(a['name'])
    if op == 'photo_show':
        name = a.get('name')
        if name:
            _path(name)
            set_setting('photo_cur', str(name))
        if 'frame' in a:
            set_setting('photo_frame', '1' if a['frame'] in (True, 1, '1', 'true') else '0')
        if show:
            show(name)
        return {'current': get_setting('photo_cur', ''), 'frame': get_setting('photo_frame', '0') == '1'}
    if op == 'photo_fetch':
        r = fetch(a['url'])
        if a.get('show'):
            set_setting('photo_cur', r['name'])
            if show:
                show(r['name'])
        return r
    raise ValueError('unknown_op')
