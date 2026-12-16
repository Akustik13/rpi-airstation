"""photo_albums.py — альбоми і «спогади» фоторамки (v6.76).

Що тут є:
  * індекс фото ~/airstation_photos/.index.json: коли знято (EXIF DateTimeOriginal →
    дата в імені файлу → дані з додатка), GPS і камера. Будується ліниво, лише для нових
    або змінених файлів (читаємо тільки заголовок JPEG, без декодування);
  * свої альбоми ~/airstation_photos/.albums.json (створює додаток: op photo_album);
  * авто-альбоми: усі / мої / з сервера / за роками / нещодавні / без дати;
  * спогади (рахуються з індексу щоразу, коли змінилось фото або настав новий день):
      otd          — «У цей день» (±3 дні від сьогодні в попередні роки);
      trip:ДАТА    — поїздка: фото з GPS далі 50 км від дому, без перерви > 36 год;
      day:ДАТА     — подія: ≥ 5 фото за один день (не поїздка);
      season:РІК-s — сезон минулих років (зима/весна/літо/осінь), ≥ 6 фото;
  * що показує рамка — налаштування photo_src:
      all | memories (спогади дня, щодня інші) | mem:<id> | album:<id> | auto:<id>
    playlist() віддає список фото і підписи до них («3 роки тому · 16 грудня 2023»).

Назви місць для поїздок — зворотне геокодування (OpenStreetMap Nominatim), лише для
центру поїздки, кеш .places.json, вимикається photo_geo=0. Без інтернету — «Поїздка · 340 км».
"""
import datetime as _dt
import hashlib
import json
import math
import os
import re
import threading
import time

import photoframe as PF

INDEX_FILE = '.index.json'
ALBUMS_FILE = '.albums.json'
PLACES_FILE = '.places.json'

TRIP_KM = 50          # далі від дому — поїздка
TRIP_GAP_H = 36       # перерва між фото, що рве поїздку
TRIP_MIN = 3
DAY_MIN = 5
SEASON_MIN = 6
OTD_DAYS = 3          # «у цей день» ± днів
MEM_PER_DAY = 4       # скільки спогадів у «спогадах дня»
MEM_PERIOD = {'days': lambda: 1}   # v6.77: добірка змінюється раз на N днів (photo_mem_days)

_lock = threading.RLock()
_idx = {'d': None, 'mt': None, 'dirty': False}
_alb = {'d': None, 'mt': None}
_places = {'d': None, 'busy': False, 'queue': []}
_mem_cache = {'key': None, 'val': None}
_play = {'captions': {}, 'title': '', 'topics': {}}
_rev = [0]


def _p(fn):
    return os.path.join(PF.PHOTO_DIR, fn)


def _load_json(fn, default):
    try:
        with open(_p(fn), encoding='utf-8') as f:
            d = json.load(f)
        return d if isinstance(d, type(default)) else default
    except Exception:
        return default


def _save_json(fn, d):
    p = _p(fn)
    tmp = p + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(d, f, ensure_ascii=False, indent=0)
    os.replace(tmp, p)


def rev():
    return _rev[0]


# ══ EXIF: дата зйомки, GPS, камера (без зовнішніх бібліотек) ═════════════════════
def _tiff_ifd(t, off, bo):
    """Записи IFD: {tag: (type, count, value_bytes)}."""
    out = {}
    if off <= 0 or off + 2 > len(t):
        return out
    n = int.from_bytes(t[off:off + 2], bo)
    size = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8}
    for i in range(min(n, 400)):
        e = t[off + 2 + 12 * i: off + 14 + 12 * i]
        if len(e) < 12:
            break
        tag = int.from_bytes(e[0:2], bo)
        typ = int.from_bytes(e[2:4], bo)
        cnt = int.from_bytes(e[4:8], bo)
        ln = size.get(typ, 1) * cnt
        if ln <= 4:
            val = e[8:8 + ln]
        else:
            vo = int.from_bytes(e[8:12], bo)
            val = t[vo:vo + ln]
        out[tag] = (typ, cnt, val)
    return out


def _ascii(ent):
    try:
        return ent[2].split(b'\x00')[0].decode('utf-8', 'replace').strip()
    except Exception:
        return ''


def _uint(ent, bo):
    typ, _c, v = ent
    return int.from_bytes(v[:2] if typ == 3 else v[:4], bo)


def _rationals(ent, bo):
    _typ, cnt, v = ent
    out = []
    for i in range(cnt):
        a = int.from_bytes(v[8 * i:8 * i + 4], bo)
        b = int.from_bytes(v[8 * i + 4:8 * i + 8], bo)
        out.append(a / b if b else 0.0)
    return out


def _parse_dt(s):
    """'2023:12:16 14:03:22' / '2023-12-16T14:03:22' → datetime або None."""
    m = re.match(r'(\d{4})[:\-.](\d{2})[:\-.](\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?', str(s or '').strip())
    if not m:
        m2 = re.match(r'(\d{4})[:\-.](\d{2})[:\-.](\d{2})$', str(s or '').strip())
        if not m2:
            return None
        m = m2
    try:
        g = [int(x) if x else 0 for x in m.groups()] + [0, 0, 0]
        d = _dt.datetime(g[0], g[1], g[2], g[3], g[4], g[5])
    except ValueError:
        return None
    if not (1980 <= d.year <= _dt.date.today().year + 1):
        return None
    return d


def read_exif(path):
    """{'t': datetime|None, 'lat': float|None, 'lon': float|None, 'cam': str} з JPEG-файлу."""
    res = {'t': None, 'lat': None, 'lon': None, 'cam': ''}
    try:
        with open(path, 'rb') as f:
            if f.read(2) != b'\xff\xd8':
                return res
            while True:
                m = f.read(2)
                if len(m) < 2 or m[0] != 0xFF or m[1] in (0xD9, 0xDA):
                    return res
                ln = int.from_bytes(f.read(2), 'big')
                if m[1] == 0xE1:
                    seg = f.read(ln - 2)
                    if seg[:6] == b'Exif\x00\x00':
                        break
                    continue
                f.seek(ln - 2, 1)
        t = seg[6:]
        bo = 'little' if t[:2] == b'II' else 'big'
        ifd0 = _tiff_ifd(t, int.from_bytes(t[4:8], bo), bo)
        make = _ascii(ifd0[0x010F]) if 0x010F in ifd0 else ''
        model = _ascii(ifd0[0x0110]) if 0x0110 in ifd0 else ''
        res['cam'] = model if make and model.lower().startswith(make.lower().split()[0]) else f'{make} {model}'.strip()
        when = None
        if 0x8769 in ifd0:
            ex = _tiff_ifd(t, _uint(ifd0[0x8769], bo), bo)
            for tag in (0x9003, 0x9004):
                if tag in ex:
                    when = _parse_dt(_ascii(ex[tag]))
                    if when:
                        break
        if when is None and 0x0132 in ifd0:
            when = _parse_dt(_ascii(ifd0[0x0132]))
        res['t'] = when
        if 0x8825 in ifd0:
            g = _tiff_ifd(t, _uint(ifd0[0x8825], bo), bo)
            if 2 in g and 4 in g:
                la, lo = _rationals(g[2], bo), _rationals(g[4], bo)
                if len(la) == 3 and len(lo) == 3:
                    lat = la[0] + la[1] / 60 + la[2] / 3600
                    lon = lo[0] + lo[1] / 60 + lo[2] / 3600
                    if 1 in g and _ascii(g[1]).upper().startswith('S'):
                        lat = -lat
                    if 3 in g and _ascii(g[3]).upper().startswith('W'):
                        lon = -lon
                    if abs(lat) <= 90 and abs(lon) <= 180 and (abs(lat) > 1e-6 or abs(lon) > 1e-6):
                        res['lat'], res['lon'] = round(lat, 6), round(lon, 6)
    except Exception:
        pass
    return res


_NAME_RE = re.compile(r'(?<![0-9a-f])((?:19|20)\d{2})[-_.]?(\d{2})[-_.]?(\d{2})(?:[ _T-]?(\d{2})[-_.]?(\d{2})[-_.]?(\d{2}))?(?!\d)')


def date_from_name(name):
    """IMG_20231216_140322.jpg, PXL_20231216…, Screenshot_2023-12-16-…, signal-2023-12-16-… → datetime."""
    base = os.path.basename(str(name))
    if re.fullmatch(r'[0-9a-f]{16}\.jpg', base):      # імена з сервера (sha1) — не дата
        return None
    for m in _NAME_RE.finditer(base.lower()):
        y, mo, d, hh, mi, ss = m.groups()
        try:
            v = _dt.datetime(int(y), int(mo), int(d), int(hh or 12), int(mi or 0), int(ss or 0))
        except ValueError:
            continue
        if 1990 <= v.year <= _dt.date.today().year:
            return v
    return None


def norm_info(a):
    """Дані з додатка (photo_begin / photo_info): taken (ISO або секунди), lat, lon → dict або None."""
    if not isinstance(a, dict):
        return None
    out = {}
    tk = a.get('taken')
    if tk not in (None, ''):
        d = None
        try:
            if isinstance(tk, (int, float)) or re.fullmatch(r'\d{9,13}', str(tk)):
                v = float(tk)
                d = _dt.datetime.fromtimestamp(v / 1000 if v > 1e11 else v)
            else:
                d = _parse_dt(str(tk).replace('Z', ''))
        except Exception:
            d = None
        if d:
            out['t'] = d.strftime('%Y-%m-%dT%H:%M:%S')
    try:
        lat, lon = float(a.get('lat')), float(a.get('lon'))
        if abs(lat) <= 90 and abs(lon) <= 180 and (abs(lat) > 1e-6 or abs(lon) > 1e-6):
            out['lat'], out['lon'] = round(lat, 6), round(lon, 6)
    except (TypeError, ValueError):
        pass
    return out or None


# ══ Індекс ══════════════════════════════════════════════════════════════════════
def _index():
    p = _p(INDEX_FILE)
    try:
        mt = os.path.getmtime(p)
    except Exception:
        mt = None
    if _idx['d'] is None or (mt != _idx['mt'] and not _idx['dirty']):
        _idx['d'] = _load_json(INDEX_FILE, {})
        _idx['mt'] = mt
    return _idx['d']


def _flush():
    if _idx['dirty']:
        try:
            _save_json(INDEX_FILE, _idx['d'])
            _idx['mt'] = os.path.getmtime(_p(INDEX_FILE))
        except Exception as e:
            print('photo_albums: index save', e)
        _idx['dirty'] = False


def _extract(name, path, mt):
    e = read_exif(path)
    ent = {'mt': mt}
    if e['t']:
        ent['t'] = e['t'].strftime('%Y-%m-%dT%H:%M:%S'); ent['src'] = 'exif'
    else:
        d = date_from_name(name)
        if d:
            ent['t'] = d.strftime('%Y-%m-%dT%H:%M:%S'); ent['src'] = 'name'
    if e['lat'] is not None:
        ent['lat'], ent['lon'] = e['lat'], e['lon']
    if e['cam']:
        ent['cam'] = e['cam'][:40]
    return ent


def remember(name, pre=None, app=None):
    """Після прийому фото: pre — read_exif() ДО зменшення на станції (воно стирає EXIF),
    app — norm_info() з photo_begin. Запис позначається keep — не губиться при перерахунку."""
    path = PF.path_of(name)
    if not path:
        return
    with _lock:
        d = _index()
        ent = {'mt': os.path.getmtime(path), 'keep': 1}
        pre = pre or {}
        if pre.get('t'):
            ent['t'] = pre['t'].strftime('%Y-%m-%dT%H:%M:%S'); ent['src'] = 'exif'
        elif app and app.get('t'):
            ent['t'] = app['t']; ent['src'] = 'app'
        else:
            dn = date_from_name(name)
            if dn:
                ent['t'] = dn.strftime('%Y-%m-%dT%H:%M:%S'); ent['src'] = 'name'
        if pre.get('lat') is not None:
            ent['lat'], ent['lon'] = pre['lat'], pre['lon']
        elif app and 'lat' in app:
            ent['lat'], ent['lon'] = app['lat'], app['lon']
        if pre.get('cam'):
            ent['cam'] = pre['cam'][:40]
        d[name] = ent
        _idx['dirty'] = True
        _flush()
    _changed()


def set_info(name, **kw):
    """Виправити дату/місце вручну (op photo_info з додатка)."""
    PF._path(name)
    app = norm_info(kw) or {}
    with _lock:
        d = _index()
        ent = dict(d.get(name) or {})
        path = PF.path_of(name)
        ent['mt'] = os.path.getmtime(path); ent['keep'] = 1
        if 't' in app:
            ent['t'] = app['t']; ent['src'] = 'app'
        elif kw.get('taken') == '':
            ent.pop('t', None); ent.pop('src', None)
        if 'lat' in app:
            ent['lat'], ent['lon'] = app['lat'], app['lon']
        elif kw.get('lat') == '':
            ent.pop('lat', None); ent.pop('lon', None)
        d[name] = ent
        _idx['dirty'] = True
        _flush()
    _changed()
    return info(name)


def forget(name):
    with _lock:
        d = _index()
        if d.pop(name, None) is not None:
            _idx['dirty'] = True
            _flush()
        a = _albums()
        hit = False
        for al in a['albums']:
            if name in al['photos']:
                al['photos'].remove(name); hit = True
        if hit:
            _save_albums(a)
    _changed()


def refresh(names=None):
    """Додає/оновлює записи для нових і змінених файлів, прибирає зниклі. Повертає індекс."""
    names = PF.photos() if names is None else names
    with _lock:
        d = _index()
        alive = set(names)
        for n in list(d):
            if n not in alive:
                d.pop(n); _idx['dirty'] = True
        for n in names:
            path = PF.path_of(n)
            if not path:
                continue
            try:
                mt = os.path.getmtime(path)
            except Exception:
                continue
            ent = d.get(n)
            if ent and abs(ent.get('mt', 0) - mt) < 1e-3:
                continue
            new = _extract(n, path, mt)
            if ent and ent.get('keep'):
                for k in ('t', 'src', 'lat', 'lon', 'cam'):
                    if k not in new and k in ent:
                        new[k] = ent[k]
                new['keep'] = 1
            d[n] = new
            _idx['dirty'] = True
        _flush()
        return d


def taken(ent):
    try:
        return _dt.datetime.strptime(ent['t'], '%Y-%m-%dT%H:%M:%S') if ent and ent.get('t') else None
    except Exception:
        return None


def info(name):
    ent = _index().get(name) or {}
    out = {}
    if ent.get('t'):
        out['taken'] = ent['t']; out['taken_src'] = ent.get('src', '')
    if ent.get('lat') is not None:
        out['lat'], out['lon'] = ent['lat'], ent['lon']
        pl = place_of(ent['lat'], ent['lon'], ask=False)
        if pl:
            out['place'] = pl
    if ent.get('cam'):
        out['cam'] = ent['cam']
    return out


def _changed():
    _rev[0] += 1
    _mem_cache['key'] = None
    try:
        PF._bump()
    except Exception:
        pass


# ══ Свої альбоми ════════════════════════════════════════════════════════════════
def _albums():
    p = _p(ALBUMS_FILE)
    try:
        mt = os.path.getmtime(p)
    except Exception:
        mt = None
    if _alb['d'] is None or mt != _alb['mt']:
        d = _load_json(ALBUMS_FILE, {})
        lst = d.get('albums') if isinstance(d.get('albums'), list) else []
        d = {'albums': [a for a in lst if isinstance(a, dict) and a.get('id')]}
        for a in d['albums']:
            a['photos'] = [str(x) for x in (a.get('photos') or [])]
            a['name'] = str(a.get('name') or 'Альбом')[:40]
            a['desc'] = str(a.get('desc') or '')[:140]
            a['date'] = a.get('date') if _valid_md(a.get('date')) else ''
            a['theme'] = bool(a.get('theme'))
            a['cat'] = a.get('cat') if a.get('cat') in CAT_IDS else ''
        _alb['d'], _alb['mt'] = d, mt
    return _alb['d']


def _save_albums(d):
    _save_json(ALBUMS_FILE, d)
    _alb['d'] = d
    _alb['mt'] = os.path.getmtime(_p(ALBUMS_FILE))


def _valid_md(v):
    """'MM-DD' або 'YYYY-MM-DD' (рік — з якого року рахувати «N років»)."""
    m = re.fullmatch(r'(?:(\d{4})-)?(\d{2})-(\d{2})', str(v or ''))
    if not m:
        return False
    try:
        _dt.date(int(m.group(1) or 2000), int(m.group(2)), int(m.group(3)))
        return True
    except ValueError:
        return False


def _apply_fields(al, a):
    """Поля теми: name, desc (короткий опис на рамці), date (MM-DD / YYYY-MM-DD — особиста дата:
    у цей день і напередодні рамка крутить саме цю підбірку), theme (інколи вставляти в показ)."""
    if 'name' in a:
        name = str(a.get('name') or '').strip()[:40]
        if not name:
            raise ValueError('bad_name')
        al['name'] = name
    if 'desc' in a:
        al['desc'] = str(a.get('desc') or '').strip()[:140]
    if 'date' in a:
        v = str(a.get('date') or '').strip()
        if v and not _valid_md(v):
            raise ValueError('bad_date')
        al['date'] = v
    if 'theme' in a:
        al['theme'] = a['theme'] in (True, 1, '1', 'true')
    if 'cat' in a:
        v = str(a.get('cat') or '')
        if v and v not in CAT_IDS:
            raise ValueError('bad_cat')
        al['cat'] = v


def album_op(a):
    """{action: create|rename|update|delete|add|remove|set, id?, name?, desc?, date?, theme?, photos?[]}"""
    act = str(a.get('action', ''))
    with _lock:
        d = _albums()
        if act == 'create':
            name = str(a.get('name') or '').strip()[:40]
            if not name:
                raise ValueError('bad_name')
            aid = 'a' + hashlib.sha1(f'{name}{time.time()}'.encode()).hexdigest()[:6]
            al = {'id': aid, 'name': name, 'photos': [], 'ts': int(time.time()), 'desc': '', 'date': '',
                  'theme': False}
            _apply_fields(al, a)
            d['albums'].append(al)
        else:
            al = next((x for x in d['albums'] if x['id'] == str(a.get('id'))), None)
            if al is None:
                raise ValueError('no_such_album')
        have = set(PF.photos())
        ps = [str(x) for x in (a.get('photos') or []) if str(x) in have]
        if act in ('create', 'add'):
            al['photos'] += [x for x in ps if x not in al['photos']]
        elif act == 'remove':
            al['photos'] = [x for x in al['photos'] if x not in ps]
        elif act == 'set':
            al['photos'] = list(dict.fromkeys(ps))
        elif act in ('rename', 'update'):
            _apply_fields(al, a)
        elif act == 'delete':
            d['albums'].remove(al)
        elif act != 'create':
            raise ValueError('bad_action')
        if 'cover' in a and act != 'delete':
            al['cover'] = str(a['cover']) if str(a['cover']) in al['photos'] else ''
        _save_albums(d)
    _changed()
    return {'id': al['id'], 'deleted': act == 'delete', 'album': None if act == 'delete' else _album_view(al)}


def _album_view(al):
    have = set(PF.photos())
    ps = [x for x in al['photos'] if x in have]
    cover = al.get('cover') if al.get('cover') in ps else (ps[0] if ps else '')
    return {'id': al['id'], 'name': al['name'], 'count': len(ps), 'cover': cover, 'photos': ps,
            'desc': al.get('desc', ''), 'date': al.get('date', ''), 'theme': bool(al.get('theme')),
            'cat': album_cat(al)}


# ══ Дати українською ═══════════════════════════════════════════════════════════
_MON_G = ['січня', 'лютого', 'березня', 'квітня', 'травня', 'червня', 'липня', 'серпня', 'вересня',
          'жовтня', 'листопада', 'грудня']
_MON_S = ['січ', 'лют', 'бер', 'квіт', 'трав', 'черв', 'лип', 'серп', 'вер', 'жовт', 'лист', 'груд']
_MON_EN = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
           'October', 'November', 'December']
_SEASONS = {'w': ('Зима', 'Winter'), 'sp': ('Весна', 'Spring'), 's': ('Літо', 'Summer'), 'a': ('Осінь', 'Autumn')}


def years_ago(n, uk=True):
    if not uk:
        return '1 year ago' if n == 1 else f'{n} years ago'
    if n % 10 == 1 and n % 100 != 11:
        w = 'рік'
    elif 2 <= n % 10 <= 4 and not 12 <= n % 100 <= 14:
        w = 'роки'
    else:
        w = 'років'
    return f'{n} {w} тому'


def fmt_date(d, uk=True, year=True):
    if uk:
        s = f'{d.day} {_MON_G[d.month - 1]}'
    else:
        s = f'{d.day} {_MON_EN[d.month - 1]}'
    return f'{s} {d.year}' if year else s


def fmt_range(a, b, uk=True):
    mon = _MON_S if uk else [m[:3] for m in _MON_EN]
    if a.date() == b.date():
        return fmt_date(a, uk)
    if (a.year, a.month) == (b.year, b.month):
        return f'{a.day}–{b.day} {mon[a.month - 1]} {a.year}'
    if a.year == b.year:
        return f'{a.day} {mon[a.month - 1]} – {b.day} {mon[b.month - 1]} {a.year}'
    return f'{a.day} {mon[a.month - 1]} {a.year} – {b.day} {mon[b.month - 1]} {b.year}'


def season_of(d):
    """('2023-w', 'Зима 2023/24'): грудень належить до зими наступного року."""
    m = d.month
    if m in (12, 1, 2):
        y = d.year if m == 12 else d.year - 1
        return f'{y}-w', y
    if m in (3, 4, 5):
        return f'{d.year}-sp', d.year
    if m in (6, 7, 8):
        return f'{d.year}-s', d.year
    return f'{d.year}-a', d.year


def season_title(key, uk=True):
    y, s = key.split('-')
    nm = _SEASONS[s][0 if uk else 1]
    return f'{nm} {y}/{str(int(y) + 1)[2:]}' if s == 'w' else f'{nm} {y}'


# ══ Відстань і назви місць ══════════════════════════════════════════════════════
def km(a_lat, a_lon, b_lat, b_lon):
    r = math.radians
    dlat, dlon = r(b_lat - a_lat), r(b_lon - a_lon)
    h = math.sin(dlat / 2) ** 2 + math.cos(r(a_lat)) * math.cos(r(b_lat)) * math.sin(dlon / 2) ** 2
    return 6371.0 * 2 * math.asin(min(1.0, math.sqrt(h)))


def _place_key(lat, lon):
    return f'{round(lat, 1):.1f},{round(lon, 1):.1f}'


def place_of(lat, lon, ask=True):
    """Назва міста з кешу; ask=True — якщо немає, ставить у чергу на фонове геокодування."""
    if _places['d'] is None:
        _places['d'] = _load_json(PLACES_FILE, {})
    k = _place_key(lat, lon)
    v = _places['d'].get(k)
    if v is None and ask and _GEO['enabled']():
        if k not in _places['queue']:
            _places['queue'].append(k)
        _geo_kick()
    return v or ''


_GEO = {'enabled': lambda: True, 'lang': lambda: 'uk'}


def _geo_kick():
    if _places['busy'] or not _places['queue']:
        return
    _places['busy'] = True

    def run():
        try:
            from urllib.request import Request, urlopen
            from urllib.parse import urlencode
            while _places['queue']:
                k = _places['queue'].pop(0)
                if k in _places['d']:
                    continue
                lat, lon = (float(x) for x in k.split(','))
                q = urlencode({'format': 'jsonv2', 'lat': lat, 'lon': lon, 'zoom': 10,
                               'accept-language': _GEO['lang']() or 'uk'})
                name = ''
                try:
                    req = Request('https://nominatim.openstreetmap.org/reverse?' + q,
                                  headers={'User-Agent': 'AirStation-photoframe/6.76 (Raspberry Pi photo frame)'})
                    with urlopen(req, timeout=12) as r:
                        j = json.loads(r.read().decode('utf-8'))
                    ad = j.get('address') or {}
                    name = (ad.get('city') or ad.get('town') or ad.get('village') or ad.get('municipality')
                            or ad.get('county') or ad.get('state') or j.get('name') or '')
                    cc = ad.get('country') or ''
                    if name and cc and _GEO.get('home_cc') not in (None, ad.get('country_code')):
                        name = f'{name}, {cc}'
                except Exception as e:
                    print('photo_albums: geocode', k, e)
                    _places['queue'].insert(0, k)
                    break                       # немає інтернету — спробуємо пізніше
                _places['d'][k] = name or '?'
                try:
                    _save_json(PLACES_FILE, _places['d'])
                except Exception:
                    pass
                _changed()
                time.sleep(1.2)                 # правила Nominatim: не частіше 1 запиту/с
        finally:
            _places['busy'] = False
    threading.Thread(target=run, name='photo_geocode', daemon=True).start()


# ══ Спогади ════════════════════════════════════════════════════════════════════
def _dated(idx):
    out = []
    for n, ent in idx.items():
        t = taken(ent)
        if t:
            out.append((t, n, ent))
    out.sort()
    return out


def memories(today=None, home=None, uk=True):
    """Список спогадів: {id, kind, title, sub, photos[], cover, captions{name: текст}}."""
    today = today or _dt.date.today()
    idx = refresh()
    key = (rev(), PF.rev(), today, home, uk, len(idx))
    if _mem_cache['key'] == key:
        return _mem_cache['val']
    dated = _dated(idx)
    out = []
    # 1) У цей день
    otd = []
    for t, n, _e in dated:
        if t.year >= today.year:
            continue
        try:
            same = _dt.date(today.year, t.month, min(t.day, 28 if t.month == 2 else t.day))
        except ValueError:
            continue
        dd = abs((same - today).days)
        dd = min(dd, 365 - dd)
        if dd <= OTD_DAYS:
            otd.append((t, n))
    if otd:
        yrs = sorted({today.year - t.year for t, _n in otd})
        ys = ', '.join(str(y) for y in yrs[:-1]) + (' і ' if uk else ' and ') + str(yrs[-1]) if len(yrs) > 1 else str(yrs[0])
        out.append({'id': 'otd', 'kind': 'otd', 'title': 'У цей день' if uk else 'On this day',
                    'sub': (f'{ys} ' + ('роки тому' if uk else 'years ago')) if len(yrs) > 1 else years_ago(yrs[0], uk),
                    'photos': [n for _t, n in sorted(otd, key=lambda x: x[0])],
                    'captions': {n: f'{years_ago(today.year - t.year, uk)} · {fmt_date(t, uk)}' for t, n in otd}})
    # 2) Поїздки (GPS далі TRIP_KM від дому)
    in_trip = set()
    if home:
        far = [(t, n, e) for t, n, e in dated if e.get('lat') is not None
               and km(home[0], home[1], e['lat'], e['lon']) > TRIP_KM]
        groups, cur = [], []
        for item in far:
            if cur and (item[0] - cur[-1][0]).total_seconds() > TRIP_GAP_H * 3600:
                groups.append(cur); cur = []
            cur.append(item)
        if cur:
            groups.append(cur)
        for g in groups:
            if len(g) < TRIP_MIN:
                continue
            lat = sum(e['lat'] for _t, _n, e in g) / len(g)
            lon = sum(e['lon'] for _t, _n, e in g) / len(g)
            dist = km(home[0], home[1], lat, lon)
            pl = place_of(lat, lon)
            pl = '' if pl == '?' else pl
            a, b = g[0][0], g[-1][0]
            names = [n for _t, n, _e in g]
            in_trip.update(names)
            ttl = pl or (('Поїздка' if uk else 'Trip') + f' · {dist:.0f} ' + ('км' if uk else 'km'))
            cap = {n: f'{ttl} · {fmt_date(t, uk)}' for t, n, _e in g}
            out.append({'id': 'trip:' + a.strftime('%Y%m%d'), 'kind': 'trip', 'title': ttl,
                        'sub': fmt_range(a, b, uk) + f' · {len(g)} ' + ('фото' if uk else 'photos'),
                        'photos': names, 'captions': cap, 'start': a.strftime('%Y-%m-%d'),
                        'lat': round(lat, 4), 'lon': round(lon, 4), 'km': round(dist)})
    # 3) Події: багато фото за один день
    byday = {}
    for t, n, _e in dated:
        if n not in in_trip:
            byday.setdefault(t.date(), []).append((t, n))
    for d, items in sorted(byday.items()):
        if len(items) >= DAY_MIN and d != today:
            ttl = fmt_date(d, uk)
            out.append({'id': 'day:' + d.strftime('%Y%m%d'), 'kind': 'day', 'title': ttl,
                        'sub': (('Подія' if uk else 'Event') + f' · {len(items)} ' + ('фото' if uk else 'photos')),
                        'photos': [n for _t, n in items],
                        'captions': {n: ttl for _t, n in items}})
    # 4) Сезони минулих років
    cur_season = season_of(_dt.datetime(today.year, today.month, today.day))[0]
    bys = {}
    for t, n, _e in dated:
        k, _y = season_of(t)
        if k != cur_season:
            bys.setdefault(k, []).append((t, n))
    for k, items in sorted(bys.items()):
        if len(items) >= SEASON_MIN:
            ttl = season_title(k, uk)
            out.append({'id': 'season:' + k, 'kind': 'season', 'title': ttl,
                        'sub': f'{len(items)} ' + ('фото' if uk else 'photos'),
                        'photos': [n for _t, n in items],
                        'captions': {n: f'{ttl} · {fmt_date(t, uk)}' for t, n in items}})
    out += holiday_memories(dated, uk)
    for m in out:
        m['count'] = len(m['photos'])
        m['cover'] = m['photos'][len(m['photos']) // 2] if m['photos'] else ''
        m.setdefault('desc', '')
    _mem_cache['key'], _mem_cache['val'] = key, out
    return out


def featured(mems, today=None):
    """Спогади дня: «У цей день» (якщо є) + ще кілька, щодня інші. Перевага — той самий
    сезон / місяць у минулі роки."""
    today = today or _dt.date.today()
    if not mems:
        return []
    try:
        n = max(1, min(30, int(MEM_PERIOD['days']())))
    except Exception:
        n = 1
    if n > 1:                       # та сама добірка весь період (окрім «у цей день» — він завжди свіжий)
        today = _dt.date.fromordinal(today.toordinal() - today.toordinal() % n)
    pick = [m for m in mems if m['kind'] == 'otd']
    rest = [m for m in mems if m['kind'] != 'otd']
    seed = int(hashlib.sha1(today.isoformat().encode()).hexdigest()[:8], 16)
    s_now = season_of(_dt.datetime(today.year, today.month, today.day))[0].split('-')[1]

    def score(m):
        bonus = 0
        if m['kind'] == 'season' and m['id'].endswith('-' + s_now):
            bonus = 3
        elif m['kind'] in ('trip', 'day'):
            d = m['id'].split(':')[1]
            if int(d[4:6]) == today.month:
                bonus = 2
        h = int(hashlib.sha1(f'{seed}{m["id"]}'.encode()).hexdigest()[:6], 16) / 0xFFFFFF
        return bonus + h * 2.5
    rest.sort(key=score, reverse=True)
    return pick + rest[:MEM_PER_DAY - len(pick)]


# ══ Свята й особисті дати ═══════════════════════════════════════════════════════
def easter(y, orthodox=False):
    """Неділя Великодня: західний (григоріанський) або православний (юліанський → +13 днів)."""
    if orthodox:
        a, b, c = y % 4, y % 7, y % 19
        d = (19 * c + 15) % 30
        e = (2 * a + 4 * b - d + 34) % 7
        mo, day = divmod(d + e + 114, 31)
        return _dt.date(y, mo, day + 1) + _dt.timedelta(days=13 if y < 2100 else 14)
    a = y % 19; b, c = divmod(y, 100); d, e = divmod(b, 4)
    f = (b + 8) // 25; g = (b - f + 1) // 3
    h = (19 * a + b - d - g + 15) % 30
    i, k = divmod(c, 4)
    l = (32 + 2 * e + 2 * i - h - k) % 7          # noqa: E741
    m = (a + 11 * h + 22 * l) // 451
    mo, day = divmod(h + l - 7 * m + 114, 31)
    return _dt.date(y, mo, day + 1)


# id: (назва uk, en, опис uk, функція → [(дата-свята, дні фото від, до, показ від, до)])
def _fixed(mo, d, f0=0, f1=0, s0=-1, s1=0):
    return lambda y: [(_dt.date(y, mo, d), f0, f1, s0, s1)]


HOLIDAYS = {
    'newyear': ('Новий рік', 'New Year', 'Новорічні фото за різні роки',
                lambda y: [(_dt.date(y, 1, 1), -1, 0, -2, 0)]),
    'xmas': ('Різдво', 'Christmas', 'Різдвяні свята різних років',
             lambda y: [(_dt.date(y, 12, 25), -1, 1, -1, 0), (_dt.date(y, 1, 7), -1, 1, -1, 0)]),
    'mykolai': ('День святого Миколая', 'St Nicholas Day', 'Подарунки під подушкою',
                lambda y: [(_dt.date(y, 12, 6), 0, 0, -1, 0), (_dt.date(y, 12, 19), 0, 0, -1, 0)]),
    'easter': ('Великдень', 'Easter', 'Паски, крашанки й святковий стіл',
               lambda y: sorted({(easter(y), -1, 1, -1, 0), (easter(y, True), -1, 1, -1, 0)})),
    'valentine': ('День закоханих', "Valentine's Day", 'Ми удвох',
                  _fixed(2, 14)),
    'halloween': ('Гелловін', 'Halloween', 'Гарбузи й костюми', _fixed(10, 31)),
}


def _hol_windows(hid, years):
    fn = HOLIDAYS[hid][3]
    out = []
    for y in years:
        try:
            out += fn(y)
        except ValueError:
            pass
    return out


def holiday_memories(dated, uk=True):
    """Підбірки свят за всі роки (≥ 2 фото)."""
    if not dated:
        return []
    years = range(dated[0][0].year - 1, dated[-1][0].year + 2)
    out = []
    for hid, (nu, ne, desc, _fn) in HOLIDAYS.items():
        wins = _hol_windows(hid, years)
        items = []
        for t, n, _e in dated:
            d = t.date()
            for day, f0, f1, _s0, _s1 in wins:
                if f0 <= (d - day).days <= f1:
                    items.append((t, n, day))
                    break
        if len(items) < 2:
            continue
        nm = nu if uk else ne
        yrs = sorted({day.year for _t, _n, day in items})
        out.append({'id': 'hol:' + hid, 'kind': 'holiday', 'title': nm, 'desc': desc if uk else '',
                    'sub': (f'{len(yrs)} ' + ('р.' if uk else 'yrs') + f' · {len(items)} ' + ('фото' if uk else 'photos'))
                    if len(yrs) > 1 else f'{yrs[0]} · {len(items)} ' + ('фото' if uk else 'photos'),
                    'photos': [n for _t, n, _d in items],
                    'captions': {n: f'{nm} {day.year}' for _t, n, day in items},
                    'yr': {n: day.year for _t, n, day in items}})
    return out


def _md(v):
    m = re.fullmatch(r'(?:(\d{4})-)?(\d{2})-(\d{2})', str(v or ''))
    return (int(m.group(1)) if m.group(1) else None, int(m.group(2)), int(m.group(3))) if m else None


def _on_date(y, mo, d):
    try:
        return _dt.date(y, mo, d)
    except ValueError:                      # 29 лютого в невисокосний рік
        return _dt.date(y, 2, 28)


def date_album_photos(al, idx=None):
    """Фото особистої дати: самі фото альбому + знімки, зроблені в цей день (у роки ≥ року дати)."""
    have = set(PF.photos())
    ps = [x for x in al['photos'] if x in have]
    md = _md(al.get('date'))
    if md:
        y0, mo, d = md
        for t, n, _e in _dated(idx if idx is not None else _index()):
            if n in have and n not in ps and (t.month, t.day) == (mo, d) and (y0 is None or t.year >= y0):
                ps.append(n)
    return ps


def occasions(today=None, uk=True, dated=None):
    """Що за день сьогодні: особисті дати (у день і напередодні) і свята. Перше — головне."""
    today = today or _dt.date.today()
    idx = refresh()
    dated = _dated(idx) if dated is None else dated
    out = []
    for al in _albums()['albums']:
        md = _md(al.get('date'))
        if not md:
            continue
        y0, mo, d = md
        day = _on_date(today.year, mo, d)
        if day < today - _dt.timedelta(days=1):
            day = _on_date(today.year + 1, mo, d)
        delta = (day - today).days
        if delta not in (0, 1):
            continue
        ps = date_album_photos(al, idx)
        if not ps:
            continue
        sub = ''
        if y0 and day.year > y0:
            n = day.year - y0
            sub = (f'{n} ' + years_ago(n).split(' ')[1]) if uk else f'{n} years'
        out.append({'id': 'date:' + al['id'], 'kind': 'date', 'album': al['id'], 'title': al['name'],
                    'desc': al.get('desc', ''), 'sub': sub, 'eve': delta == 1,
                    'when': ('Завтра' if uk else 'Tomorrow') if delta == 1 else ('Сьогодні' if uk else 'Today'),
                    'photos': ps, 'count': len(ps), 'cover': al.get('cover') if al.get('cover') in ps else ps[0],
                    'captions': {}})
    hm = {m['id'][4:]: m for m in holiday_memories(dated, uk)}
    for hid, m in hm.items():
        for day, _f0, _f1, s0, s1 in _hol_windows(hid, (today.year - 1, today.year, today.year + 1)):
            delta = (today - day).days
            if s0 <= delta <= s1:
                o = dict(m)
                o.update({'kind': 'holiday', 'eve': delta < 0,
                          'when': ('Напередодні' if uk else 'Eve') if delta < 0 else ('Сьогодні' if uk else 'Today'),
                          'count': len(m['photos']), 'cover': m['photos'][len(m['photos']) // 2]})
                out.append(o)
                break
    return out


def themes():
    """Теми, які інколи вставляються в показ: альбоми з позначкою theme або з особистою датою."""
    return [al for al in _albums()['albums'] if al.get('theme') or al.get('date')]


# ══ Категорії (відпустки, свята, …) по роках ═══════════════════════════════════
CATS = [('vacation', 'Відпустки', 'Vacations'), ('holiday', 'Свята', 'Holidays'), ('family', "Сім'я", 'Family'),
        ('dates', 'Особливі дати', 'Special dates'), ('hobby', 'Хобі й теми', 'Hobbies & themes'),
        ('other', 'Інше', 'Other')]
CAT_IDS = {c[0] for c in CATS}


def album_cat(al):
    if al.get('cat') in CAT_IDS:
        return al['cat']
    if al.get('date'):
        return 'dates'
    if al.get('theme'):
        return 'hobby'
    return 'other'


def _year_of(photos, idx):
    ys = sorted(t.year for t in (taken(idx.get(n)) for n in photos) if t)
    return ys[len(ys) // 2] if ys else None


def categories(today=None, home=None, uk=True):
    """[{id, title, count, years: [{year, items: [{src, title, sub, count, cover}]}]}] — лише непорожні.
    Відпустки = поїздки з GPS (автоматично) + альбоми категорії «Відпустки»;
    Свята = кожне свято окремо за кожен рік + альбоми «Свята»."""
    idx = refresh()
    mems = memories(today, home, uk)
    have = set(PF.photos())
    buckets = {c[0]: [] for c in CATS}
    for m in mems:
        if m['kind'] == 'trip':
            buckets['vacation'].append((int(m['start'][:4]), {'src': 'mem:' + m['id'], 'title': m['title'],
                                        'sub': m['sub'], 'count': m['count'], 'cover': m['cover'],
                                        'photos': m['photos']}))
        elif m['kind'] == 'holiday':
            per = {}
            for n in m['photos']:
                per.setdefault(m['yr'][n], []).append(n)
            for y, ps in per.items():
                buckets['holiday'].append((y, {'src': f"mem:{m['id']}@{y}", 'title': f"{m['title']} {y}",
                                           'sub': f'{len(ps)} ' + ('фото' if uk else 'photos'),
                                           'count': len(ps), 'cover': ps[len(ps) // 2], 'photos': ps}))
    for al in _albums()['albums']:
        ps = date_album_photos(al, idx) if al.get('date') else [x for x in al['photos'] if x in have]
        if not ps:
            continue
        y = _year_of(ps, idx) or time.localtime(al.get('ts') or time.time()).tm_year
        buckets[album_cat(al)].append((y, {'src': 'album:' + al['id'], 'title': al['name'],
                                           'sub': al.get('desc') or f'{len(ps)} ' + ('фото' if uk else 'photos'),
                                           'count': len(ps), 'cover': al.get('cover') if al.get('cover') in ps else ps[0],
                                           'photos': ps}))
    out = []
    for cid, nu, ne in CATS:
        items = buckets[cid]
        if not items:
            continue
        years = {}
        for y, it in items:
            years.setdefault(y, []).append(it)
        allp = list(dict.fromkeys(n for _y, it in sorted(items, key=lambda x: x[0]) for n in it['photos']))
        out.append({'id': cid, 'title': nu if uk else ne, 'count': len(allp), 'src': 'cat:' + cid,
                    'cover': items[-1][1]['cover'],
                    'years': [{'year': y, 'src': f'cat:{cid}:{y}', 'items': years[y]} for y in sorted(years, reverse=True)]})
    return out


def _cat_playlist(src, today, home, uk):
    parts = src.split(':')
    c = next((x for x in categories(today, home, uk) if x['id'] == parts[1]), None)
    if not c:
        return None, {}, {}, ''
    lst, caps, topics = [], {}, {}
    for yb in sorted(c['years'], key=lambda b: b['year']):
        if len(parts) > 2 and str(yb['year']) != parts[2]:
            continue
        for it in yb['items']:
            for n in it['photos']:
                if n not in caps:
                    lst.append(n)
                    caps[n] = f"{it['title']}" + ('' if str(yb['year']) in it['title'] else f" · {yb['year']}")
                    topics[n] = (c['title'] + (f' {parts[2]}' if len(parts) > 2 else ''), '')
    return lst, caps, topics, c['title'] + (f' {parts[2]}' if len(parts) > 2 else '')


# ══ Авто-альбоми ═══════════════════════════════════════════════════════════════
def auto_albums(uk=True):
    names = PF.photos()
    idx = refresh(names)
    out = [{'id': 'auto:all', 'name': 'Усі фото' if uk else 'All photos', 'photos': names}]
    own = [n for n in names if not n.startswith(PF.CLOUD_SUB + '/')]
    cloud = [n for n in names if n.startswith(PF.CLOUD_SUB + '/')]
    if own and cloud:
        out.append({'id': 'auto:local', 'name': 'Надіслані з телефона' if uk else 'From phone', 'photos': own})
        out.append({'id': 'auto:cloud', 'name': 'З сервера' if uk else 'From server', 'photos': cloud})
    cut = time.time() - 30 * 86400
    recent = []
    for n in names:
        p = PF.path_of(n)
        try:
            if p and os.path.getmtime(p) >= cut:
                recent.append(n)
        except Exception:
            pass
    if recent and len(recent) < len(names):
        out.append({'id': 'auto:recent', 'name': 'Нещодавно додані' if uk else 'Recently added', 'photos': recent})
    years = {}
    nodate = []
    for n in names:
        t = taken(idx.get(n))
        if t:
            years.setdefault(t.year, []).append((t, n))
        else:
            nodate.append(n)
    for y in sorted(years, reverse=True):
        out.append({'id': f'auto:y{y}', 'name': str(y), 'photos': [n for _t, n in sorted(years[y])]})
    gps = [n for n in names if (idx.get(n) or {}).get('lat') is not None]
    if gps:
        out.append({'id': 'auto:gps', 'name': 'З місцем (GPS)' if uk else 'With location', 'photos': gps})
    if nodate and len(nodate) < len(names):
        out.append({'id': 'auto:nodate', 'name': 'Без дати' if uk else 'No date', 'photos': nodate})
    for a in out:
        a['count'] = len(a['photos'])
        a['cover'] = a['photos'][-1] if a['photos'] else ''
    return out


# ══ Що показує рамка ════════════════════════════════════════════════════════════
SRC_RE = re.compile(r'^(all|memories|mem:[\w:\-]{1,40}(@\d{4})?|album:[\w\-]{1,20}|auto:[\w\-]{1,20}'
                    r'|cat:[a-z]{1,12}(:\d{4})?)$')


def valid_src(v):
    v = str(v or 'all').strip()
    if not SRC_RE.match(v):
        raise ValueError('bad_value')
    return v


THEME_RUN = 3          # скільки фото теми вставляти за раз


def playlist(src, home=None, uk=True, today=None, occasion=True, every=20):
    """(імена, підписи, назва джерела). Порожнє / неіснуюче джерело → усі фото.

    Для «Усі фото» і «Спогади дня»: якщо сьогодні (або завтра) особлива дата чи свято —
    показується лише ця підбірка (occasion). Інакше кожні `every` фото вставляються
    THEME_RUN фото з чергової теми (альбоми-теми та особисті дати), щодня інший порядок."""
    names = PF.photos()
    caps, topics, title, lst = {}, {}, '', None
    src = str(src or 'all')
    occ = None
    try:
        if src in ('all', 'memories') and occasion:
            oc = occasions(today, uk)
            if oc:
                occ = oc[0]
                lst = list(occ['photos'])
                caps = {n: occ['captions'].get(n, '') for n in lst}
                head = f"{occ['when']}: {occ['title']}" + (f" · {occ['sub']}" if occ.get('sub') else '')
                topics = {n: (head, occ.get('desc', '')) for n in lst}
                title = occ['title']
        if lst is None and src == 'memories':
            fe = featured(memories(today, home, uk), today)
            lst = []
            for m in fe:
                for n in m['photos']:
                    if n not in caps:
                        lst.append(n)
                        caps[n] = m['captions'].get(n) or m['title']
                        topics[n] = (m['title'], m.get('desc', ''))
            title = 'Спогади дня' if uk else 'Memories of the day'
        elif lst is None and src.startswith('mem:'):
            mid, _, yr = src[4:].partition('@')
            m = next((x for x in memories(today, home, uk) if x['id'] == mid), None)
            if m:
                lst, caps, title = list(m['photos']), dict(m['captions']), m['title']
                if yr and m.get('yr'):
                    lst = [n for n in lst if str(m['yr'].get(n)) == yr]
                    title = f'{title} {yr}'
                topics = {n: (title, m.get('desc', '')) for n in lst}
        elif lst is None and src.startswith('cat:'):
            lst, caps, topics, title = _cat_playlist(src, today, home, uk)
        elif lst is None and src.startswith('album:'):
            al = next((x for x in _albums()['albums'] if x['id'] == src[6:]), None)
            if al:
                lst, title = date_album_photos(al), al['name']
                topics = {n: (al['name'], al.get('desc', '')) for n in lst}
        elif lst is None and src.startswith('auto:'):
            a = next((x for x in auto_albums(uk) if x['id'] == src), None)
            if a:
                lst, title = list(a['photos']), a['name']
    except Exception as e:
        print('photo_albums: playlist', src, e)
        lst = None
    if not lst:
        lst, caps, topics, title = list(names), {}, {}, ''
    # інколи — фото з тем
    if occ is None and src in ('all', 'memories') and every and len(lst) > every:
        th = [t for t in themes() if date_album_photos(t)]
        if th:
            day = today or _dt.date.today()
            seed = int(hashlib.sha1(day.isoformat().encode()).hexdigest()[:8], 16)
            th.sort(key=lambda t: hashlib.sha1(f'{seed}{t["id"]}'.encode()).hexdigest())
            out, k, pos = [], 0, {}
            for i, n in enumerate(lst):
                out.append(n)
                if (i + 1) % every == 0:
                    t = th[k % len(th)]; k += 1
                    ps = date_album_photos(t)
                    j = pos.get(t['id'], seed % len(ps))
                    for r in range(min(THEME_RUN, len(ps))):
                        x = ps[(j + r) % len(ps)]
                        if x not in out[-THEME_RUN - 1:]:
                            out.append(x)
                            topics.setdefault(x, (t['name'], t.get('desc', '')))
                    pos[t['id']] = j + THEME_RUN
            # однакові імена в списку — для main.py це різні позиції, тож підписи беремо за ім'ям
            lst = out
    _play['captions'], _play['title'], _play['topics'] = caps, title, topics
    return lst, caps, title


def topic(name):
    """(заголовок, опис) теми для фото в поточному показі або None."""
    return _play.get('topics', {}).get(name)


def caption(name):
    return _play['captions'].get(name, '')


def date_caption(name, uk=True):
    """Підпис для звичайного показу (photo_caption=1): дата зйомки й місце, якщо відомі."""
    ent = _index().get(name) or {}
    t = taken(ent)
    parts = []
    if ent.get('lat') is not None:
        pl = place_of(ent['lat'], ent['lon'])
        if pl and pl != '?':
            parts.append(pl)
    if t and ent.get('src') != 'mtime':
        parts.append(fmt_date(t, uk))
    return ' · '.join(parts)


def sources(uk=True, home=None):
    """Список для перемикача на станції: [(src, назва)]."""
    out = [('all', 'Усі фото' if uk else 'All photos'), ('memories', 'Спогади дня' if uk else 'Memories')]
    try:
        for c in categories(None, home, uk):
            out.append((c['src'], c['title']))
    except Exception as e:
        print('photo_albums: sources', e)
    for al in _albums()['albums']:
        out.append(('album:' + al['id'], al['name']))
    return out


def src_title(src, uk=True, home=None):
    if src in ('', 'all'):
        return 'Усі фото' if uk else 'All photos'
    if src == 'memories':
        return 'Спогади дня' if uk else 'Memories'
    if src.startswith('album:'):
        al = next((x for x in _albums()['albums'] if x['id'] == src[6:]), None)
        return al['name'] if al else src
    if src.startswith('mem:'):
        mid, _, yr = src[4:].partition('@')
        m = next((x for x in memories(None, home, uk) if x['id'] == mid), None)
        return (m['title'] + (f' {yr}' if yr else '')) if m else src
    if src.startswith('cat:'):
        p = src.split(':')
        c = next((x for x in CATS if x[0] == p[1]), None)
        return ((c[1] if uk else c[2]) + (f' {p[2]}' if len(p) > 2 else '')) if c else src
    if src.startswith('auto:'):
        a = next((x for x in auto_albums(uk) if x['id'] == src), None)
        return a['name'] if a else src
    return src


# ══ Протокол ════════════════════════════════════════════════════════════════════
def _home(get_setting):
    try:
        return float(get_setting('lat', '48.14')), float(get_setting('lon', '11.68'))
    except Exception:
        return None


def handle_op(op, a, get_setting, set_setting, show=None):
    uk = get_setting('lang', 'uk') != 'en'
    _GEO['enabled'] = lambda: get_setting('photo_geo', '1') == '1'
    _GEO['lang'] = lambda: 'uk' if uk else 'en'
    MEM_PERIOD['days'] = lambda: get_setting('photo_mem_days', '1')
    home = _home(get_setting)
    if op == 'photo_albums':
        mems = memories(None, home, uk)
        fe = [m['id'] for m in featured(mems)]
        strip = lambda m: {k: v for k, v in m.items() if k not in ('captions', 'yr')}   # noqa: E731
        with_photos = a.get('photos', True)
        al = [_album_view(x) for x in _albums()['albums']]
        au = auto_albums(uk)
        if not with_photos:
            for x in al + au:
                x.pop('photos', None)
        return {'albums': al, 'auto': au,
                'memories': [strip(m) if with_photos else {k: v for k, v in strip(m).items() if k != 'photos'}
                             for m in mems],
                'featured': fe,
                'cats': [{'id': c[0], 'title': c[1] if uk else c[2]} for c in CATS],
                'categories': [dict(c, years=[dict(y, items=[{k: v for k, v in it.items()
                                                                 if with_photos or k != 'photos'}
                                                                for it in y['items']]) for y in c['years']])
                               for c in categories(None, home, uk)],
                'occasions': [{k: v for k, v in o.items() if k not in ('captions', 'yr') and (with_photos or k != 'photos')}
                              for o in occasions(None, uk)],
                'source': get_setting('photo_src', 'all'),
                'source_title': src_title(get_setting('photo_src', 'all'), uk, home),
                'indexed': sum(1 for e in _index().values() if e.get('t')),
                'with_gps': sum(1 for e in _index().values() if e.get('lat') is not None)}
    if op == 'photo_album':
        return album_op(a)
    if op == 'photo_source':
        src = valid_src(a.get('src', 'all'))
        set_setting('photo_src', src)
        lst, _c, title = playlist(src, home, uk, occasion=get_setting('photo_occasion', '1') == '1')
        if show:
            show(lst[0] if a.get('restart', True) and lst else None)
        return {'source': src, 'title': title or src_title(src, uk, home), 'count': len(lst)}
    if op == 'photo_today':
        # для сповіщення в додатку: що за день і яка підбірка
        oc = occasions(None, uk)
        fe = featured(memories(None, home, uk))
        return {'date': _dt.date.today().isoformat(), 'photo_of_day': photo_of_day(oc, fe, uk),
                'occasions': [{k: o.get(k) for k in ('id', 'kind', 'album', 'title', 'desc', 'sub', 'when', 'eve',
                                                     'count', 'cover')} for o in oc],
                'memories': [{k: m.get(k) for k in ('id', 'kind', 'title', 'sub', 'desc', 'count', 'cover')}
                             for m in fe]}
    if op == 'photo_info':
        if any(k in a for k in ('taken', 'lat', 'lon')):
            return {'name': a['name'], 'info': set_info(a['name'], taken=a.get('taken'), lat=a.get('lat'),
                                                       lon=a.get('lon'))}
        PF._path(a['name'])
        return {'name': a['name'], 'info': info(a['name'])}
    raise ValueError('unknown_op')


def photo_of_day(occ=None, fe=None, uk=True, today=None):
    """Одне фото для віджета «Спогад дня» — є завжди, навіть без дат у фото:
    особливий день → спогад дня → просто фото дня з усіх (щодня інше, з урахуванням photo_mem_days)."""
    today = today or _dt.date.today()
    for src in (occ or []) + (fe or []):
        ps = src.get('photos') or ([src['cover']] if src.get('cover') else [])
        if ps:
            n = src.get('cover') if src.get('cover') in ps else ps[0]
            cap = (src.get('captions') or {}).get(n, '')
            return {'name': n, 'title': (f"{src['when']}: " if src.get('when') else '') + src.get('title', ''),
                    'sub': src.get('sub', ''), 'caption': cap, 'id': src.get('id', ''), 'kind': src.get('kind', '')}
    names = [n for n in PF.photos() if not PF.meta(n).get('hidden')]
    if not names:
        return None
    try:
        days = max(1, min(30, int(MEM_PERIOD['days']())))
    except Exception:
        days = 1
    day = today.toordinal() // days
    n = names[int(hashlib.sha1(str(day).encode()).hexdigest()[:8], 16) % len(names)]
    return {'name': n, 'title': 'Фото дня' if uk else 'Photo of the day', 'sub': '',
            'caption': date_caption(n, uk), 'id': '', 'kind': 'photo'}


OPS = {'photo_albums', 'photo_album', 'photo_source', 'photo_info', 'photo_today'}
WRITE_OPS = {'photo_album', 'photo_source'}
