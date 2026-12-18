"""gridui.py — сітковий рушій розкладки + бібліотека блоків.

Один і той самий код малює екрани і в застосунку (реальні дані), і в редакторах
(демо-дані). Блоки самі вписуються в свій прямокутник: авто-fit шрифтів, кліп
графіків по межах, згруповані «число+одиниця» — тож нічого не налазить і не вилазить.

Дані передаються ПЛОСКИМ словником `data` (провайдер заповнює його щокадру).
Розкладка — список блоків: {"type","col","row","w","h","p":{...}} у клітинках сітки.
"""
import math, json, os
import pygame
try:
    import config as C
except Exception:
    class C:  # запасні кольори, якщо config недоступний
        W, H = 1280, 720
        BG=(10,15,28); SIDEBAR=(13,20,36); PANEL=(21,30,50); PANEL2=(33,45,70)
        BORDER=(64,78,104); TEXT=(238,244,255); TEXT2=(200,212,232); MUTED=(132,148,174)
        WHITE=(255,255,255); GREEN=(52,211,153); YELLOW=(250,204,21); ORANGE=(251,146,60)
        RED=(248,113,113); CYAN=(34,211,238); PURPLE=(167,139,250); BLUE=(96,165,250)
        ACCENT=(96,165,250); ACCENT_D=(20,55,105)

GRID_COLS = 16
GRID_ROWS = 9
PAD = 8   # відступ між блоками
X0 = 12   # v6.38: лівий відступ сітки — «язичок» бокової панелі не налазить на блоки
HITS = []   # тап-регіони, які реєструють блоки: [(action, pygame.Rect)]

# ── Шрифти з кешем (з курсивом) ───────────────────────────────────────────────
_FC = {}
def font(size, bold=False, italic=False):
    k = (size, bold, italic)
    if k not in _FC:
        got = None
        for name in ['dejavusans', 'freesans', 'liberationsans', 'arial', '']:
            try:
                f = pygame.font.SysFont(name, int(size), bold=bold, italic=italic)
                if f: got = f; break
            except Exception:
                pass
        _FC[k] = got or pygame.font.Font(None, int(size) + 4)
    return _FC[k]

# ── Перевірка гліфа (DejaVu не має частини символів → «квадратики») ────────────
_TOFU = {}
def has_glyph(ch, size=20):
    """True, якщо шрифт реально має символ ch (а не малює порожній квадрат)."""
    if ch in _TOFU:
        return _TOFU[ch]
    try:
        f = font(size)
        m = f.metrics(ch); ref = f.metrics('\uffff')
        ok = bool(m) and m[0] is not None and m != ref
    except Exception:
        ok = False
    _TOFU[ch] = ok
    return ok

def info_icon(surf, cx, cy, r=9, col=None):
    """Векторна іконка «i» у колі (замість символу ⓘ, якого немає у шрифті)."""
    col = col or C.CYAN
    pygame.draw.circle(surf, col, (cx, cy), r, 2)
    pygame.draw.circle(surf, col, (cx, cy - r // 2), 2)
    pygame.draw.line(surf, col, (cx, cy - 1), (cx, cy + r // 2 + 1), 2)

def wrap_lines(text, f, max_w):
    """Перенос за реальною шириною в пікселях."""
    out = ['']
    for wd in str(text).split(' '):
        t = (out[-1] + ' ' + wd).strip()
        if f.size(t)[0] <= max_w or not out[-1]:
            out[-1] = t
        else:
            out.append(wd)
    return [l for l in out if l]

# ── Безпечний текст ───────────────────────────────────────────────────────────
def fit_font(text, max_w, base, bold=False, italic=False, minsize=10):
    """Повертає найбільший шрифт ≤ base, за якого text вміщується в max_w."""
    sz = int(base)
    while sz > minsize:
        f = font(sz, bold, italic)
        if f.size(text)[0] <= max_w:
            return f
        sz -= 2
    return font(minsize, bold, italic)

def draw_text(surf, text, f, col, x, y, a='tl', max_w=None):
    if max_w is not None:
        f = fit_font(text, max_w, f.get_height(), False)  # приблизно; для точності краще передати size
    su = f.render(str(text), True, col); r = su.get_rect()
    setattr(r, {'tl': 'topleft', 'tr': 'topright', 'mc': 'center', 'ml': 'midleft',
                'mr': 'midright', 'bl': 'bottomleft', 'bc': 'midbottom', 'tc': 'midtop',
                'br': 'bottomright'}[a], (x, y))
    surf.blit(su, r); return r

def draw_num_unit(surf, value, unit, x, y, num_size, unit_size, col, unit_col, max_w, bold=True):
    """Малює «число + одиниця» як ЄДИНИЙ блок із гарантованим проміжком, авто-fit
    по ширині max_w. Повертає загальний rect. Одиниця фізично не може налізти."""
    s = str(value)
    uf = font(unit_size, False)
    uw = uf.size(unit)[0] + (8 if unit else 0)
    nf = fit_font(s, max(10, max_w - uw), num_size, bold)
    nr = nf.render(s, True, col); surf.blit(nr, (x, y))
    if unit:
        ur = uf.render(unit, True, unit_col)
        surf.blit(ur, (x + nr.get_width() + 8, y + nr.get_height() - uf.get_height() - 2))
        return pygame.Rect(x, y, nr.get_width() + 8 + ur.get_width(), nr.get_height())
    return pygame.Rect(x, y, nr.get_width(), nr.get_height())

# ── Сітка ─────────────────────────────────────────────────────────────────────
def cell_rect(col, row, w, h, W=None, H=None, cols=GRID_COLS, rows=GRID_ROWS, pad=PAD):
    W = W or C.W; H = H or C.H
    cw = (W - X0) / cols; ch = H / rows
    x = X0 + int(col * cw) + pad
    y = int(row * ch) + pad
    ww = int(w * cw) - 2 * pad
    hh = int(h * ch) - 2 * pad
    return (x, y, max(10, ww), max(10, hh))

def pt_to_cell(px, py, W=None, H=None, cols=GRID_COLS, rows=GRID_ROWS):
    W = W or C.W; H = H or C.H
    return (max(0, min(cols - 1, int((px - X0) / ((W - X0) / cols)))),
            max(0, min(rows - 1, int(py / (H / rows)))))

# ── Картка (заокруглена рамка як у застосунку) ────────────────────────────────
def card(surf, rect, title=None, accent=None, fill=True):
    """v6.38: єдиний стиль карток — тінь, тонка рамка, кольорова «пігулка» перед
    заголовком. Акцентний колір більше не фарбує всю рамку (менше візуального шуму)."""
    x, y, w, h = [int(v) for v in rect]
    accent = accent or C.BORDER
    if fill:
        pygame.draw.rect(surf, getattr(C, 'SHADOW', (4, 7, 14)), (x, y + 3, w, h), border_radius=16)
        pygame.draw.rect(surf, C.PANEL, (x, y, w, h), border_radius=16)
        pygame.draw.line(surf, getattr(C, 'PANEL_HI', C.PANEL2), (x + 16, y + 1), (x + w - 16, y + 1), 1)
    pygame.draw.rect(surf, C.BORDER, (x, y, w, h), 1, border_radius=16)
    if title:
        pygame.draw.rect(surf, accent, (x + 16, y + 17, 4, 16), border_radius=2)
        f = fit_font(title, w - 48, 20, False)
        surf.blit(f.render(title, True, C.TEXT2), (x + 28, y + 25 - f.get_height() // 2))

def _grad_color(t):
    stops = [(0.0, C.GREEN), (0.45, C.YELLOW), (0.72, C.ORANGE), (1.0, (140, 24, 24))]
    t = max(0, min(1, t))
    for i in range(len(stops) - 1):
        t0, c0 = stops[i]; t1, c1 = stops[i + 1]
        if t <= t1:
            f = (t - t0) / max(t1 - t0, 1e-6)
            return tuple(int(c0[j] + (c1[j] - c0[j]) * f) for j in range(3))
    return stops[-1][1]

def grad_bar(surf, rect, frac):
    x, y, w, h = rect
    for i in range(int(w)):
        pygame.draw.line(surf, _grad_color(i / max(w - 1, 1)), (x + i, y), (x + i, y + h))
    pygame.draw.rect(surf, C.BORDER, rect, 1, border_radius=6)
    mx = x + int(w * max(0, min(1, frac)))
    pygame.draw.polygon(surf, C.PURPLE, [(mx, y + h + 2), (mx - 7, y + h + 14), (mx + 7, y + h + 14)])

# ── Дрібні іконки ─────────────────────────────────────────────────────────────
def ic_thermo(surf, cx, cy, col=C.CYAN):
    pygame.draw.rect(surf, col, (cx - 5, cy - 22, 10, 30), border_radius=5, width=3)
    pygame.draw.circle(surf, col, (cx, cy + 14), 10); pygame.draw.circle(surf, C.RED, (cx, cy + 14), 5)
    pygame.draw.line(surf, C.RED, (cx, cy + 14), (cx, cy - 8), 4)
def ic_drop(surf, cx, cy, col=C.BLUE):
    pygame.draw.polygon(surf, col, [(cx, cy - 22), (cx + 15, cy + 8), (cx - 15, cy + 8)])
    pygame.draw.circle(surf, col, (cx, cy + 8), 15); pygame.draw.circle(surf, (150, 200, 255), (cx - 4, cy + 6), 4)
def ic_gauge(surf, cx, cy, col=C.PURPLE):
    pygame.draw.arc(surf, col, (cx - 20, cy - 16, 40, 40), math.radians(20), math.radians(160), 4)
    pygame.draw.line(surf, C.WHITE, (cx, cy + 4), (cx + 10, cy - 10), 3); pygame.draw.circle(surf, C.WHITE, (cx, cy + 4), 3)
def ic_co2(surf, cx, cy, col=C.GREEN):
    pygame.draw.circle(surf, col, (cx - 10, cy), 11); pygame.draw.circle(surf, col, (cx + 6, cy - 6), 14)
    pygame.draw.circle(surf, col, (cx + 16, cy), 10); pygame.draw.rect(surf, col, (cx - 14, cy, 34, 12), border_radius=6)
    surf.blit(font(12, True).render('CO₂', True, (10, 20, 15)), (cx - 12, cy - 6))
_CRATERS = [(-0.35, -0.30, 0.16), (0.25, -0.15, 0.12), (-0.10, 0.30, 0.14),
            (0.40, 0.28, 0.09), (-0.45, 0.10, 0.08), (0.10, -0.45, 0.07), (0.05, 0.05, 0.10)]

def moon_disc(surf, cx, cy, r, illum, wax, lit=(232, 232, 214), craters=False):
    pygame.draw.circle(surf, (18, 24, 40), (cx, cy), r + 3); pygame.draw.circle(surf, (60, 66, 84), (cx, cy), r)
    for yy in range(-r, r + 1):
        hw = int(math.sqrt(max(0, r * r - yy * yy))); tx = int(hw * (1 - 2 * illum))
        x0, x1 = (tx, hw) if wax else (-hw, -tx)
        if x1 > x0: pygame.draw.line(surf, lit, (cx + x0, cy + yy), (cx + x1, cy + yy))
    if craters and r >= 36:
        cs = pygame.Surface((2 * r, 2 * r), pygame.SRCALPHA)
        for (rx, ry, rf) in _CRATERS:
            ccx = int(r + rx * r); ccy = int(r + ry * r); cr = max(3, int(rf * r))
            pygame.draw.circle(cs, (60, 58, 66, 85), (ccx, ccy), cr)
            pygame.draw.circle(cs, (150, 148, 160, 60), (ccx, ccy), cr, 1)
        mask = pygame.Surface((2 * r, 2 * r), pygame.SRCALPHA)
        pygame.draw.circle(mask, (255, 255, 255, 255), (r, r), r)
        cs.blit(mask, (0, 0), special_flags=pygame.BLEND_RGBA_MULT)
        surf.blit(cs, (cx - r, cy - r))
    pygame.draw.circle(surf, (90, 96, 120), (cx, cy), r, 1)
def sun_icon(surf, cx, cy, r, col=C.YELLOW):
    for a in range(0, 360, 45):
        rad = math.radians(a)
        pygame.draw.line(surf, col, (cx + int(math.cos(rad) * r * 1.3), cy + int(math.sin(rad) * r * 1.3)),
                         (cx + int(math.cos(rad) * r * 1.75), cy + int(math.sin(rad) * r * 1.75)), 3)
    pygame.draw.circle(surf, col, (cx, cy), r)
def sunrise_icon(surf, cx, cy, up=True, col=C.YELLOW):
    for a in range(200, 341, 35):
        rad = math.radians(a)
        pygame.draw.line(surf, col, (cx + int(math.cos(rad) * 16), cy + int(math.sin(rad) * 16)),
                         (cx + int(math.cos(rad) * 24), cy + int(math.sin(rad) * 24)), 3)
    pygame.draw.circle(surf, col, (cx, cy), 12)
    pygame.draw.line(surf, C.TEXT2, (cx - 26, cy + 8), (cx + 26, cy + 8), 3)
    ay = cy - 22 if up else cy + 22; d = -1 if up else 1
    pygame.draw.line(surf, col, (cx, cy - 2 * d), (cx, ay), 3)
    pygame.draw.polygon(surf, col, [(cx, ay), (cx - 5, ay + 6 * d), (cx + 5, ay + 6 * d)])
def wx_icon(surf, cx, cy, s, code):
    sun = C.YELLOW; cloud = (200, 212, 232)
    if code in ('sun', 'partly'):
        r = int(s * 0.5); ox, oy = (cx - int(s * 0.25), cy - int(s * 0.25)) if code == 'partly' else (cx, cy)
        sun_icon(surf, ox, oy, r, sun)
    if code in ('partly', 'cloud', 'rain', 'storm'):
        cyy = cy + int(s * 0.15)
        pygame.draw.circle(surf, cloud, (cx - int(s * 0.35), cyy), int(s * 0.32))
        pygame.draw.circle(surf, cloud, (cx + int(s * 0.15), cyy - int(s * 0.12)), int(s * 0.40))
        pygame.draw.circle(surf, cloud, (cx + int(s * 0.5), cyy), int(s * 0.30))
        pygame.draw.rect(surf, cloud, (cx - int(s * 0.6), cyy, int(s * 1.2), int(s * 0.35)), border_radius=8)
    if code in ('rain', 'storm'):
        for dx in (-0.35, 0.0, 0.35):
            x0 = cx + int(s * dx); pygame.draw.line(surf, C.BLUE, (x0, cy + int(s * 0.6)), (x0 - 6, cy + int(s * 0.85)), 3)
    if code == 'storm':
        pygame.draw.polygon(surf, sun, [(cx, cy + int(s * 0.55)), (cx - 10, cy + int(s * 0.85)), (cx, cy + int(s * 0.8)), (cx - 6, cy + int(s * 1.05))])

# ── Метадані показників ───────────────────────────────────────────────────────
META = {
    'co2':         ('CO₂', 'ppm', C.GREEN, (800, 1200)),
    'voc_index':   ('VOC Index', 'idx', C.PURPLE, (150, 250)),
    'nox_index':   ('NOx Index', 'idx', C.ORANGE, (100, 200)),
    'eco2':        ('eCO₂*', 'ppm', C.CYAN, (800, 1200)),
    'aqi':         ('AQI', '', C.BLUE, (50, 100)),
    'iaq':         ('IAQ*', '', C.YELLOW, (100, 200)),
    'pm2_5':       ('PM2.5', 'µg/m³', C.GREEN, (15, 25)),
    'pm10':        ('PM10', 'µg/m³', C.ORANGE, (45, 75)),
    'temperature': ('Температура', '°C', C.CYAN, None),
    'humidity':    ('Вологість', '%', C.BLUE, None),
    'pressure':    ('Тиск', 'hPa', C.PURPLE, None),
}
def _status(key, v):
    th = META.get(key, (None, None, None, None))[3]
    if v is None or th is None:
        return '', C.TEXT2
    g, w = th
    if v <= g: return 'Добре', C.GREEN
    if v <= w: return 'Помірно', C.YELLOW
    return 'Погано', C.RED

def _fmt(v, dig=0):
    if v is None: return '—'
    try: return f'{float(v):.{dig}f}'
    except Exception: return str(v)

# ══════════════════════════ БЛОКИ ════════════════════════════════════════════
# Кожен блок: draw(surf, rect, p, data). p — параметри, data — плоский словник.

def _b_clock(surf, rect, p, data):
    x, y, w, h = rect
    hm = data.get('time_hm', '19:04'); ss = data.get('time_s', '00')
    show_s = p.get('seconds', True)
    reserve = int(w * 0.22) if show_s else 0
    nf = fit_font(hm, w - reserve - 12, h * 0.9, True)
    nr = nf.render(hm, True, C.WHITE)
    surf.blit(nr, (x + (w - reserve - nr.get_width()) // 2, y + (h - nr.get_height()) // 2))
    if show_s:
        sf = font(max(16, int(nf.get_height() * 0.38)), True)
        sr = sf.render(ss, True, C.ACCENT)
        surf.blit(sr, (x + (w - reserve) // 2 + nr.get_width() // 2 + 8,
                       y + (h + nr.get_height()) // 2 - sr.get_height() - 4))

def _b_datetime(surf, rect, p, data):
    x, y, w, h = rect
    draw_text(surf, data.get('weekday', 'Четвер') + ', ' + data.get('date', '02.07.2026'),
              fit_font(data.get('weekday', '') + ', ' + data.get('date', ''), w - 16, min(h * 0.7, 30)),
              C.TEXT2, x + w // 2, y + h // 2, 'mc')

def _b_location(surf, rect, p, data):
    x, y, w, h = rect
    cx = x + 16
    pygame.draw.circle(surf, C.RED, (cx, y + h // 2 - 4), 7)
    pygame.draw.polygon(surf, C.RED, [(cx - 7, y + h // 2 - 1), (cx + 7, y + h // 2 - 1), (cx, y + h // 2 + 10)])
    draw_text(surf, data.get('loc', 'Munich'), fit_font(data.get('loc', ''), w - 44, min(h * 0.8, 26), True),
              C.WHITE, cx + 18, y + h // 2, 'ml')

def _b_metric(surf, rect, p, data):
    key = p.get('key', 'co2')
    lab, unit, col, th = META.get(key, (key, '', C.BLUE, None))
    card(surf, rect, lab, col)
    x, y, w, h = rect
    v = data.get(key)
    if key == 'temperature': unit = data.get('temp_unit', '°C')
    if key == 'pressure': unit = data.get('press_unit', 'hPa')
    st, sc = _status(key, v)
    if st:
        draw_text(surf, st, fit_font(st, w * 0.4, 20), sc, x + w - 14, y + 12, 'tr')
    dig = 1 if key in ('temperature', 'pressure', 'pm2_5', 'pm10') else 0
    if p.get('icon', False):
        ic = {'temperature': ic_thermo, 'humidity': ic_drop, 'pressure': ic_gauge, 'co2': ic_co2}.get(key)
        if ic:
            ic(surf, x + 34, y + h // 2 + 6, col)
            draw_num_unit(surf, _fmt(v, dig), unit, x + 64, y + h // 2 - 24, h * 0.5, 20, C.WHITE, C.TEXT2, w - 80)
            return
    ny = y + 48
    nsz = max(24, min(h * 0.44, (h - 48 - (52 if th and h > 90 else 14))))
    draw_num_unit(surf, _fmt(v, dig), unit, x + 18, ny, nsz, 22, C.WHITE, C.TEXT2, w - 36)
    # міні градієнт-шкала якщо є пороги
    if th and h > 90:
        gmax = th[1] * 1.5
        grad_bar(surf, (x + 18, y + h - 38, w - 36, 14), (v or 0) / gmax)

def _b_aqi_bar(surf, rect, p, data):
    card(surf, rect, 'Якість повітря', C.GREEN)
    x, y, w, h = rect
    v = data.get('aqi'); st, sc = _status('aqi', v)
    draw_text(surf, f'AQI {_fmt(v)}', font(min(int(h*0.30),30), True), C.WHITE, x + 18, y + 44, 'tl')
    draw_text(surf, st, font(20), sc, x + w - 16, y + 48, 'tr')
    grad_bar(surf, (x + 18, y + h - 40, w - 36, 16), (v or 0) / 300.)

def _b_pressure_graph(surf, rect, p, data):
    """v6.38: графік і смуга тренду мають ОКРЕМІ зони — нічого не перекривається."""
    card(surf, rect, 'Тиск за 24 години', C.BLUE)
    x, y, w, h = rect
    prev = surf.get_clip(); surf.set_clip(pygame.Rect(rect))
    rows = data.get('pressure_series', [])
    vals = [v for _, v in rows]
    trend = p.get('trend', True) and h >= 220
    fl = font(13)
    gx, gy = x + 58, y + 50
    gw = w - 58 - 18
    band_h = 64 if trend else 0
    gh = h - 50 - 22 - band_h - (14 if trend else 8)
    if vals:
        lo, hi = min(vals) - 1, max(vals) + 1
    else:
        lo, hi = 996, 1012
    if hi - lo < 1: hi = lo + 1
    # Δ за період стовпчика — у правому верхньому куті
    ph = data.get('ptrend_h', 3)
    if len(rows) > 1:
        t_last = rows[-1][0]
        old = [v for t, v in rows if t <= t_last - ph * 3600]
        if old:
            d3 = rows[-1][1] - old[-1]
            draw_text(surf, f'Δ{ph}год {d3:+.1f}', font(15, True), C.GREEN if d3 >= 0 else C.RED, x + w - 16, y + 25, 'mr')
    for i in range(5):
        yy = gy + gh - int(gh * i / 4)
        draw_text(surf, f'{lo+(hi-lo)*i/4:.0f}', fl, C.MUTED, gx - 8, yy, 'mr')
        pygame.draw.line(surf, getattr(C, 'GRID', (40, 52, 74)), (gx, yy), (gx + gw, yy), 1)
    if len(rows) > 1:
        t0 = rows[0][0]; t1 = rows[-1][0]; span = max(t1 - t0, 1)
        pts = [(gx + int((t - t0) / span * gw), gy + gh - int(gh * (v - lo) / (hi - lo))) for t, v in rows]
        pygame.draw.lines(surf, C.BLUE, False, pts, 3)
        draw_text(surf, '−24 год', fl, C.MUTED, gx, gy + gh + 5, 'tl')
        draw_text(surf, 'зараз', fl, C.MUTED, gx + gw, gy + gh + 5, 'tr')
    if trend and rows:
        _trend_band(surf, (gx, y + h - band_h - 10, gw, band_h), rows, hours=ph)
    surf.set_clip(prev)

def _trend_band(surf, rect, rows, title=None, hours=3):
    """Смуга стовпців за 24 год, кожен = `hours` год (1/2/3/6): висота — сумарна зміна
    тиску за період; ріст — вгору (зелений), спад — вниз (червоний). Масштаб — за
    найбільшою зміною. Підписи — з протилежного боку від осі, лише якщо влазять."""
    x, y, w, h = rect
    hours = hours if hours in (1, 2, 3, 4, 6, 8, 12) else 3
    if title is None:
        title = f'Тренд, кожен стовпець = {hours} год'
    fl = font(12)
    draw_text(surf, title, fl, C.MUTED, x, y, 'tl')
    base = y + 16 + (h - 16) // 2
    half = (h - 16) // 2 - 2
    pygame.draw.line(surf, C.BORDER, (x, base), (x + w, base), 1)
    nb = 24 // hours
    gap = 8 if nb <= 8 else (4 if nb <= 12 else 2)
    bw = max(3, (w - gap * (nb - 1)) // nb)
    t_end = rows[-1][0]
    step = hours * 3600
    t0 = t_end - nb * step
    ds = []
    for b in range(nb):
        a0 = t0 + b * step; a1 = a0 + step
        prev = [v for t, v in rows if t <= a0]
        seg = [v for t, v in rows if a0 < t <= a1]
        if not seg:
            ds.append(None); continue
        start = prev[-1] if prev else seg[0]
        if not prev and len(seg) < 2:
            ds.append(None); continue
        ds.append(seg[-1] - start)
    mx = max([abs(d) for d in ds if d is not None] + [0.5 * hours / 3, 0.3])
    k = half / mx
    show_lbl = bw >= fl.size('-0.0')[0] + 6
    for b, d in enumerate(ds):
        if d is None:
            continue
        col = C.GREEN if d >= 0 else C.RED
        bh = int(min(half, abs(d) * k) + 2); bx = x + b * (bw + gap)
        if d >= 0:
            pygame.draw.rect(surf, col, (bx, base - bh, bw, bh), border_radius=3 if bw > 6 else 1)
            if show_lbl:
                draw_text(surf, f'{d:+.1f}', fl, col, bx + bw // 2, base + 3, 'tc')
        else:
            pygame.draw.rect(surf, col, (bx, base + 1, bw, bh), border_radius=3 if bw > 6 else 1)
            if show_lbl:
                draw_text(surf, f'{d:+.1f}', fl, col, bx + bw // 2, base - 2, 'bc')

# ── v6.41: «приладова» шкала у стилі дозиметричних додатків ────────────────────
# Дуга 240° із сегментів-«світлодіодів»: зони кольором, засвічено до поточного
# значення, решта приглушена; трикутний маркер і світіння на значенні, тонкі
# мітки мін/макс за 24 год, велике число з одиницею і статусом у центрі.
GAUGE_ZONES = {
    # ключ: (межі зон у одиницях, кольори зон) — для величин зі шкодою
    'co2':       ((800, 1200, 2000), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
    'eco2':      ((800, 1200, 2000), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
    'voc_index': ((150, 250, 350), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
    'nox_index': ((20, 150, 300), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
    'pm2_5':     ((12, 35, 55), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
    'pm10':      ((45, 75, 150), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
    'aqi':       ((50, 100, 150), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
    'iaq':       ((100, 200, 300), (C.GREEN, C.YELLOW, C.ORANGE, C.RED)),
}
GAUGE_SCAN = [False]   # v6.46: стиль «RadiaCode Scan» (дані готує main → data['scan'])
GAUGE_NEEDLE = [True]   # стиль шкал: True — стрілка (як RadiaCode Scan), False — лише дуга
GAUGE_FULL = {'co2': (400, 2400), 'eco2': (400, 2400), 'voc_index': (0, 500), 'nox_index': (0, 500),
              'pm2_5': (0, 100), 'pm10': (0, 200), 'aqi': (0, 200), 'iaq': (0, 500)}
# «спокійні» градієнти для величин без шкоди (тиск, температура, вологість)
GAUGE_GRAD = {
    'pressure':    ((96, 165, 250), (167, 139, 250), (236, 72, 153)),
    'temperature': ((96, 165, 250), (52, 211, 153), (250, 204, 21), (248, 113, 113)),
    'humidity':    ((251, 146, 60), (52, 211, 153), (96, 165, 250)),
}


def _lerp3(a, b, t):
    return tuple(int(a[k] + (b[k] - a[k]) * t) for k in range(3))


def _grad_n(stops, t):
    t = max(0.0, min(1.0, t)) * (len(stops) - 1)
    i = min(int(t), len(stops) - 2)
    return _lerp3(stops[i], stops[i + 1], t - i)


def _dim(col, k=0.22):
    bg = C.PANEL
    return _lerp3(bg, col, k)


def gauge_status(key, v):
    z = GAUGE_ZONES.get(key)
    if v is None or not z:
        return '', C.TEXT2
    names = ('Добре', 'Помірно', 'Погано', 'Небезпечно')
    for lim, nm, col in zip(z[0] + (float('inf'),), names, z[1]):
        if v <= lim:
            return nm, col
    return names[-1], z[1][-1]


def rc_gauge(surf, cx, cy, R, value, lo, hi, key='', unit='', dig=0, mm=None, label=None,
             thick=None, nseg=None, status=True, val_font=None, text=None, edge_labels=True, band=None, band_label=None, needle=None):
    """Малює шкалу з центром (cx, cy) і зовнішнім радіусом R. Повертає rect числа."""
    try:
        import pygame.gfxdraw as gfx
    except Exception:
        gfx = None
    if needle is None:
        needle = GAUGE_NEEDLE[0]
    A0, SW = 150.0, 240.0                      # початок (лівий низ) і розмах дуги, за год. стрілкою
    span = (hi - lo) if hi > lo else 1.0
    def frac(v):
        try:
            return max(0.0, min(1.0, (float(v) - lo) / span))
        except Exception:
            return None
    def pol(a_deg, r):
        a = math.radians(a_deg)
        return (cx + math.cos(a) * r, cy + math.sin(a) * r)
    thick = thick or max(8, int(R * 0.16))
    nseg = nseg or max(24, min(60, int(R * 0.55)))
    gap = 1.6 if R > 70 else 2.2                 # градуси між сегментами
    zones = GAUGE_ZONES.get(key)
    grad = GAUGE_GRAD.get(key, (C.BLUE, C.PURPLE))
    fv = frac(value)
    r_out, r_in = R, R - thick
    for i in range(nseg):
        t0 = i / nseg; t1 = (i + 1) / nseg; tm = (t0 + t1) / 2
        if zones:
            vm = lo + tm * span
            col = zones[1][-1]
            for lim, c in zip(zones[0], zones[1]):
                if vm <= lim:
                    col = c; break
        else:
            col = _grad_n(grad, tm)
        lit = fv is not None and tm <= fv
        if not lit:
            col = _dim(col, 0.26)
        a0 = A0 + SW * t0 + gap / 2; a1 = A0 + SW * t1 - gap / 2
        pts = [pol(a0, r_out), pol((a0 + a1) / 2, r_out + 0.5), pol(a1, r_out),
               pol(a1, r_in), pol((a0 + a1) / 2, r_in), pol(a0, r_in)]
        pts = [(int(round(px)), int(round(py))) for px, py in pts]
        pygame.draw.polygon(surf, col, pts)
        if gfx:
            gfx.aapolygon(surf, pts, col)
    # тонка внутрішня орбіта з поділками
    r_t = r_in - max(5, thick // 2)
    for k in range(11):
        a = A0 + SW * k / 10
        big = k % 5 == 0
        p1 = pol(a, r_t); p2 = pol(a, r_t - (7 if big else 4))
        pygame.draw.line(surf, C.TEXT2 if big else C.BORDER, p1, p2, 2 if big else 1)
    # друга (внутрішня) дуга: діапазон значень за період (напр. тиск за добу)
    if band and band[0] is not None and band[1] is not None:
        rb = r_t - (10 if R > 60 else 7)
        wb = 6 if R > 60 else 4
        def arc(f0, f1, col, wdt):
            n = max(2, int(abs(f1 - f0) * 60) + 2)
            pts = [pol(A0 + SW * (f0 + (f1 - f0) * i / (n - 1)), rb) for i in range(n)]
            pygame.draw.lines(surf, col, False, [(int(px), int(py)) for px, py in pts], wdt)
        arc(0.0, 1.0, _dim(C.CYAN, 0.18), wb)
        f0 = frac(band[0]); f1 = frac(band[1])
        if f0 is not None and f1 is not None:
            if f1 - f0 < 0.012:
                f0, f1 = max(0, f0 - 0.006), min(1, f1 + 0.006)
            arc(f0, f1, C.CYAN, wb)
            for f in (f0, f1):
                px, py = pol(A0 + SW * f, rb)
                pygame.draw.circle(surf, C.WHITE, (int(px), int(py)), wb // 2 + 2)
                pygame.draw.circle(surf, C.CYAN, (int(px), int(py)), wb // 2)
        mm = None          # мітки мін/макс замінює дуга
    if mm and mm[0] is not None and mm[1] is not None:
        for v, s in ((mm[0], 'min'), (mm[1], 'max')):
            f = frac(v)
            if f is None:
                continue
            a = A0 + SW * f
            pygame.draw.line(surf, C.CYAN, pol(a, r_out + 3), pol(a, r_out + 10), 3)
    # маркер значення: світіння + трикутник ззовні + крапка на дузі
    if fv is not None:
        a = A0 + SW * fv
        if zones:
            mcol = gauge_status(key, value)[1]
        else:
            mcol = _grad_n(grad, fv)
        glow = pygame.Surface((thick * 4, thick * 4), pygame.SRCALPHA)
        for rr, al in ((thick * 2, 28), (int(thick * 1.4), 55), (thick, 90)):
            pygame.draw.circle(glow, mcol + (al,), (thick * 2, thick * 2), rr)
        gx, gy = pol(a, (r_out + r_in) / 2)
        surf.blit(glow, (int(gx) - thick * 2, int(gy) - thick * 2))
        pygame.draw.circle(surf, C.WHITE, (int(gx), int(gy)), max(3, thick // 2 - 1))
        pygame.draw.circle(surf, mcol, (int(gx), int(gy)), max(2, thick // 2 - 3))
        if not needle:
            tip = pol(a, r_out + 4)
            l = pol(a - 5, r_out + 16); r = pol(a + 5, r_out + 16)
            pygame.draw.polygon(surf, C.WHITE, [(int(tip[0]), int(tip[1])), (int(l[0]), int(l[1])), (int(r[0]), int(r[1]))])
    # підписи країв
    lf = font(max(11, min(15, int(R * 0.13))))
    for v, a, anc in (((lo, A0, 'tr'), (hi, A0 + SW, 'tl')) if edge_labels else ()):
        px, py = pol(a, r_out + 6)
        draw_text(surf, f'{v:g}', lf, C.MUTED, int(px) + (6 if anc == 'tr' else -6), int(py) + 2, anc)
    if needle:
        return _rc_center_needle(surf, cx, cy, R, r_in, fv, A0, SW, pol, value, key, unit, dig, label,
                                 status, val_font, text, band, band_label, zones)
    # центр: назва, число, одиниця, статус
    vf = val_font or font(max(18, min(int(R * (0.34 if band else 0.42)), 64)), True)
    txt = text if text is not None else _fmt(value, dig)
    max_w = int((r_in - 8) * 1.75)
    if vf.size(txt)[0] > max_w:
        vf = fit_font(txt, max_w, vf.get_height(), True)
    if label:
        draw_text(surf, label, fit_font(label, int(r_in * 1.4), max(11, min(16, int(R * 0.14)))), C.MUTED,
                  cx, cy - int(r_in * 0.48), 'mc')
    vr = draw_text(surf, txt, vf, C.WHITE, cx, cy + int(R * 0.02), 'mc')
    uf = font(max(11, min(18, int(R * 0.15))))
    yy = vr.bottom + 2
    if unit:
        ur = draw_text(surf, unit, uf, C.TEXT2, cx, yy, 'tc'); yy = ur.bottom + 2
    if band_label and band and band[0] is not None:
        bf = font(max(10, min(15, int(R * 0.12))))
        br = draw_text(surf, band_label, bf, C.CYAN, cx, yy + 2, 'tc'); yy = br.bottom + 2
    if status:
        st, sc = gauge_status(key, value) if zones else ('', None)
        if st:
            sf = font(max(11, min(16, int(R * 0.13))), True)
            tw, th = sf.size(st)
            pill = pygame.Rect(0, 0, tw + 16, th + 4); pill.midtop = (cx, yy + 2)
            pygame.draw.rect(surf, _dim(sc, 0.3), pill, border_radius=pill.h // 2)
            draw_text(surf, st, sf, sc, pill.centerx, pill.centery, 'mc')
    return vr


def _rc_center_needle(surf, cx, cy, R, r_in, fv, A0, SW, pol, value, key, unit, dig, label,
                      status, val_font, text, band, band_label, zones):
    """Стрілка від осі до значення (як у RadiaCode Scan); число з одиницею — під віссю
    на власній підкладці, тож стрілка ніколи не перекреслює цифри."""
    # стрілка
    if fv is not None:
        a = math.radians(A0 + SW * fv)
        ca, sa = math.cos(a), math.sin(a)
        nx, ny = -sa, ca
        L = r_in - max(4, int(R * 0.05))
        tail = R * 0.14
        bw = max(2.5, R * 0.045)
        tip = (cx + ca * L, cy + sa * L)
        b1 = (cx + nx * bw - ca * tail, cy + ny * bw - sa * tail)
        b2 = (cx - nx * bw - ca * tail, cy - ny * bw - sa * tail)
        shadow = [(px + 2, py + 3) for px, py in (tip, b1, b2)]
        pygame.draw.polygon(surf, getattr(C, 'SHADOW', (4, 7, 14)), [(int(px), int(py)) for px, py in shadow])
        col = gauge_status(key, value)[1] if zones else C.WHITE
        pts = [(int(round(px)), int(round(py))) for px, py in (tip, b1, b2)]
        pygame.draw.polygon(surf, C.WHITE, pts)
        try:
            import pygame.gfxdraw as gfx
            gfx.aapolygon(surf, pts, C.WHITE)
        except Exception:
            pass
        # кольоровий кінчик
        k = 0.72
        m1 = (cx + ca * L * k + nx * bw * 0.35, cy + sa * L * k + ny * bw * 0.35)
        m2 = (cx + ca * L * k - nx * bw * 0.35, cy + sa * L * k - ny * bw * 0.35)
        if zones:
            pygame.draw.polygon(surf, col, [(int(tip[0]), int(tip[1])), (int(m1[0]), int(m1[1])), (int(m2[0]), int(m2[1]))])
    hub = max(5, int(R * 0.075))
    pygame.draw.circle(surf, C.PANEL2, (cx, cy), hub + 2)
    pygame.draw.circle(surf, C.WHITE, (cx, cy), hub, 2)
    pygame.draw.circle(surf, C.TEXT2, (cx, cy), max(2, hub // 3))
    # підписи під віссю
    txt = text if text is not None else _fmt(value, dig)
    if label:
        draw_text(surf, label, fit_font(label, int(r_in * 1.2), max(11, min(15, int(R * 0.13)))), C.MUTED,
                  cx, cy - int(r_in * 0.42), 'mc')
    if not txt:
        return pygame.Rect(cx, cy, 0, 0)
    vf = val_font or font(max(16, min(int(R * 0.27), 54)), True)
    uf = font(max(11, min(17, int(R * 0.13))))
    uw = (uf.size(unit)[0] + 5) if unit else 0
    max_w = int(r_in * 1.55)
    if vf.size(txt)[0] + uw > max_w:
        vf = fit_font(txt, max_w - uw, vf.get_height(), True)
    tw, th = vf.size(txt)
    box = pygame.Rect(0, 0, tw + uw + 18, th + 4)
    box.midtop = (cx, cy + hub + 4)
    pygame.draw.rect(surf, C.PANEL, box, border_radius=8)
    vr = draw_text(surf, txt, vf, C.WHITE, box.x + 9, box.centery, 'ml')
    if unit:
        draw_text(surf, unit, uf, C.TEXT2, vr.right + 5, vr.bottom - max(2, th // 8), 'bl')
    yy = box.bottom
    line = None
    if band_label and band and band[0] is not None:
        line = (band_label, C.CYAN, False)
    elif status and zones:
        st, sc = gauge_status(key, value)
        if st:
            line = (st, sc, True)
    if line and R > 50:
        f2 = font(max(10, min(15, int(R * 0.115))), line[2])
        w2, h2 = f2.size(line[0])
        r2 = pygame.Rect(0, 0, w2 + 14, h2 + 2); r2.midtop = (cx, yy + 1)
        pygame.draw.rect(surf, _dim(line[1], 0.28) if line[2] else C.PANEL, r2, border_radius=r2.h // 2)
        draw_text(surf, line[0], f2, line[1], r2.centerx, r2.centery, 'mc')
    return vr


def _b_gauge(surf, rect, p, data):
    """v6.41: шкала-«прилад» (сегментована дуга 240°) — див. rc_gauge()."""
    key = p.get('key', 'pressure')
    card(surf, rect, META.get(key, (key,))[0], META.get(key, ('', '', C.PURPLE))[2])
    x, y, w, h = rect
    v = data.get(key)
    auto = (data.get('gauge_range') or {}).get(key)
    if key in ('pressure', 'temperature', 'humidity'):
        lo, hi = auto or {'pressure': (980, 1030), 'temperature': (0, 40), 'humidity': (0, 100)}[key]
    else:
        lo, hi = GAUGE_FULL.get(key, (0, 100))
        try:
            if v is not None and float(v) > hi:
                hi = float(v) * 1.15
        except Exception:
            pass
    if hi - lo < 1e-6:
        hi = lo + 1
    sp = (data.get('scan') or {}).get(key) if GAUGE_SCAN[0] else None
    if sp:
        top = y + 44
        R = int(max(34, min((y + h - 10 - top) / 1.9, (w - 40) / 2 / 1.16)))
        scan_gauge(surf, x + w // 2, top + int(R * 1.16), R, sp['val'], sp['lo'], sp['hi'], zones=sp['zones'],
                   unit=sp['unit'], text=sp['text'], ranges=sp['ranges'], step=sp['step'],
                   base_col=sp.get('base'), label_size=max(10, int(R * 0.1)))
        return
    unit = {'pressure': data.get('press_unit', 'hPa'), 'temperature': data.get('temp_unit', '°C')}.get(
        key, META.get(key, ('', ''))[1])
    dig = 1 if key in ('pressure', 'temperature', 'humidity') else 0
    if key == 'humidity':
        dig = 0
    raw = (data.get('gauge_raw') or {}).get(key, v)     # шкала — у базових одиницях
    # вписуємо коло: дуга 240° займає по висоті ≈ R·1.5
    top = y + 44; bottom = y + h - 10
    R = int(min((w - 60) / 2, (bottom - top - 18) / 1.55))
    R = max(34, R)
    cx = x + w // 2
    cy = int(top + 18 + R)
    mm = (data.get('gauge_mm') or {}).get(key)
    band = (data.get('gauge_band') or {}).get(key)
    bl = None
    if band:
        bh = data.get('gauge_band_h', 24)
        bl = f"{band[0]:.0f}–{band[1]:.0f} / {bh} год"
    rc_gauge(surf, cx, cy, R, raw, lo, hi, key, unit, dig, mm=mm, band=band, band_label=bl if R > 70 else None,
             text=_fmt(v, data.get('press_dig', 1) if key == 'pressure' else dig))

def _b_forecast(surf, rect, p, data):
    card(surf, rect, 'Прогноз', C.PURPLE)
    x, y, w, h = rect
    prev = surf.get_clip(); surf.set_clip(pygame.Rect(rect))
    txt = data.get('forecast_text', 'Прогноз недоступний')
    narrow = w < 300
    if narrow:
        s = 15
        wx_icon(surf, x + w - 30, y + 22, s, data.get('forecast_icon', 'cloud'))
        tx = x + 16
    else:
        s = min(int((h - 44) * 0.42), 48)
        wx_icon(surf, x + 22 + s, y + 44 + (h - 44) // 2 - 6, s, data.get('forecast_icon', 'cloud'))
        tx = x + 44 + 2 * s
    tw = x + w - 14 - tx
    for sz in range(min(int(h * 0.16), 22), 11, -1):
        fnt = font(sz); lines = wrap_lines(txt, fnt, tw)
        if len(lines) * int(sz * 1.3) <= h - 54 and all(fnt.size(l)[0] <= tw for l in lines):
            break
    lh = int(sz * 1.3)
    yy = y + 44 + max(0, (h - 50 - len(lines) * lh) // 2)
    for ln in lines:
        draw_text(surf, ln, fnt, C.TEXT, tx, yy, 'tl'); yy += lh
    surf.set_clip(prev)

def _b_moon(surf, rect, p, data):
    x, y, w, h = rect
    r = min(w, h) // 2 - 18
    moon_disc(surf, x + w // 2, y + r + 10, r, data.get('moon_illum', 0.5), data.get('moon_wax', True))
    draw_text(surf, data.get('moon_name', ''), fit_font(data.get('moon_name', ''), w - 8, 18), C.TEXT2,
              x + w // 2, y + h - 16, 'bc')

def _b_suntimes(surf, rect, p, data):
    x, y, w, h = rect
    sunrise_icon(surf, x + 26, y + h // 3, True, C.YELLOW)
    draw_text(surf, data.get('sunrise', '--:--'), font(min(int(h*0.28), 22), True), C.YELLOW, x + 54, y + h // 3, 'ml')
    sunrise_icon(surf, x + 26, y + 2 * h // 3, False, C.ORANGE)
    draw_text(surf, data.get('sunset', '--:--'), font(min(int(h*0.28), 22), True), C.ORANGE, x + 54, y + 2 * h // 3, 'ml')

def _b_uv(surf, rect, p, data):
    card(surf, rect, 'Індекс УФ', C.ORANGE)
    x, y, w, h = rect
    bx = x + 18; bw = w - 36; by = y + h - 26
    for lo, hi, col in [(0, 3, C.GREEN), (3, 6, C.YELLOW), (6, 8, C.ORANGE), (8, 11, C.RED), (11, 14, C.PURPLE)]:
        x0 = bx + int(bw * lo / 14); x1 = bx + int(bw * hi / 14)
        pygame.draw.rect(surf, col, (x0, by, x1 - x0 - 3, 12), border_radius=4)
    uv = data.get('uv')
    if uv is not None:
        px = bx + int(bw * min(13.5, uv + 0.5) / 14)
        pygame.draw.polygon(surf, C.WHITE, [(px, by - 3), (px - 6, by - 12), (px + 6, by - 12)])
    avail = by - 16 - (y + 44)
    vf = font(max(16, min(avail, 46)), True)
    draw_text(surf, ('—' if uv is None else str(uv)) + ('~' if data.get('uv_est') else ''),
              vf, C.WHITE, x + 18, y + 44 + max(0, (avail - vf.get_height()) // 2), 'tl')

def _b_outdoor(surf, rect, p, data):
    live = data.get('out_live', False)
    inet = (not live) and data.get('out_src') == 'inet'
    lnk = data.get('out_link') if live else None      # v7.01: gaps — пропуски, lost — станція не чує мітку
    on = (live or inet) and lnk != 'lost'
    dot = C.GREEN if live else (C.BLUE if inet else C.MUTED)
    if lnk == 'gaps':
        dot = getattr(C, 'YELLOW', C.ORANGE)
    elif lnk == 'lost':
        dot = C.MUTED if data.get('out_carry') else C.ORANGE
    card(surf, rect, data.get('out_title') or ('Надворі · BLE' if not inet else 'Надворі · інтернет'),
         dot if lnk else (C.GREEN if live else (C.BLUE if inet else C.BORDER)))
    x, y, w, h = rect
    pygame.draw.circle(surf, dot, (x + w - 28, y + 22), 7)
    if lnk:
        draw_text(surf, data.get('out_link_txt', ''), font(14), dot, x + w - 14, y + h - 10, 'br')
    ic_thermo(surf, x + 34, y + h // 2 + 4, C.CYAN if on else C.MUTED)
    r = draw_num_unit(surf, data.get('out_temp', '—'), data.get('temp_unit', '°C'), x + 64, y + h // 2 - 22, h * 0.45, 18,
                      C.WHITE if on else C.MUTED, C.TEXT2 if on else C.MUTED, w * 0.5)
    if w > 300 and data.get('out_hum') is not None:
        draw_num_unit(surf, str(data.get('out_hum')), '%', r.right + 28, y + h // 2 - 12, h * 0.30, 16,
                      C.WHITE if on else C.MUTED, C.TEXT2 if on else C.MUTED, w - (r.right - x) - 40)
    if inet:
        draw_text(surf, data.get('out_note', ''), font(14), C.MUTED, x + w - 14, y + h - 10, 'br')
    elif not live:
        draw_text(surf, 'заглушка BLE', font(14), C.MUTED, x + w - 14, y + h - 10, 'br')

def _b_kp_storms(surf, rect, p, data):
    card(surf, rect, 'Магнітні бурі — Kp за добу', C.PURPLE)
    x, y, w, h = rect
    prev = surf.get_clip(); surf.set_clip(pygame.Rect(rect))
    import time as _t
    # кнопка «оновити» + статус (правий верх)
    rb = pygame.Rect(x + w - 44, y + 10, 34, 30)
    pygame.draw.rect(surf, C.PANEL2, rb, border_radius=8); pygame.draw.rect(surf, C.ACCENT, rb, 1, border_radius=8)
    draw_text(surf, '⟳', font(22), C.ACCENT, rb.centerx, rb.centery, 'mc')
    HITS.append(('astro_refresh', rb))
    if data.get('loading'):
        draw_text(surf, 'завантаження…', font(13), C.YELLOW, x + w - 54, y + 24, 'mr')
    elif data.get('kp_ts'):
        draw_text(surf, 'оновлено ' + _t.strftime('%H:%M', _t.localtime(data['kp_ts'])), font(13), C.MUTED, x + w - 54, y + 24, 'mr')
    hist = data.get('kp_hist', [])[-8:]
    gx, gy, gw, gh = x + 36, y + 52, w - 56, int(h * 0.36)
    for i in range(4):
        yy = gy + gh - int(gh * i / 3)
        pygame.draw.line(surf, (60, 55, 90), (gx, yy), (gx + gw, yy), 1)
        draw_text(surf, str(i * 3), font(12), C.MUTED, gx - 6, yy, 'mr')
    if hist:
        bw = gw / max(len(hist), 1)
        for i, item in enumerate(hist):
            try:
                ts, kp = item
            except Exception:
                kp = item; ts = None
            bh = int(gh * max(0.03, min(1.0, kp / 9.0)))
            bx = gx + int(i * bw)
            pygame.draw.rect(surf, _kp_col(kp), (bx + 2, gy + gh - bh, int(bw) - 4, bh), border_radius=3)
            if ts:
                draw_text(surf, _t.strftime('%H', _t.localtime(ts)), font(12), C.MUTED, bx + int(bw / 2), gy + gh + 4, 'tc')
    else:
        if data.get('loading'):
            msg = 'завантаження…'
        elif not data.get('online'):
            msg = 'немає інтернету'
        else:
            msg = 'очікування даних — тапни ⟳'
        draw_text(surf, msg, font(16), C.MUTED, gx + gw // 2, gy + gh // 2, 'mc')
    kp = data.get('kp')
    draw_text(surf, f"Зараз: Kp {'—' if kp is None else f'{kp:.0f}'} · {data.get('kp_label','')}",
              font(min(int(h*0.11),19), True), _kp_col(kp), x + 20, y + gy - y + gh + 26, 'tl')
    # аврора
    au = data.get('aurora', {})
    draw_text(surf, au.get('text', ''), font(15), C.GREEN if au.get('possible') else C.TEXT2,
              x + 20, y + gy - y + gh + 52, 'tl')
    # 3-денний прогноз (міні-стовпчики)
    days = data.get('kp_days', [])
    if days and h > 150:
        draw_text(surf, 'Прогноз (3 дні):', font(15), C.MUTED, x + 20, y + h - 34, 'ml')
        base = y + h - 24; maxh = 26; cw = 58
        bx0 = x + 160
        for i, d in enumerate(days[:3]):
            lab = _weekday_short(d.get('date', '')); mx = d.get('max', 0)
            bx = bx0 + i * cw
            bh = max(3, int(maxh * min(1.0, mx / 9.0)))
            pygame.draw.rect(surf, _kp_col(mx), (bx, base - bh, 26, bh), border_radius=3)
            draw_text(surf, f'{mx:.0f}', font(13, True), _kp_col(mx), bx + 13, base - bh - 9, 'mc')
            draw_text(surf, lab, font(13), C.TEXT2, bx + 13, base + 1, 'tc')
    surf.set_clip(prev)

def _weekday_short(datestr):
    try:
        import datetime as _dt
        wd = _dt.datetime.strptime(datestr, '%Y-%m-%d').weekday()
        return ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'][wd]
    except Exception:
        return '—'

def _b_retro(surf, rect, p, data):
    card(surf, rect, 'Ретроградні планети', C.CYAN)
    x, y, w, h = rect
    prev = surf.get_clip(); surf.set_clip(pygame.Rect(rect))
    retro = data.get('retro_detail', [])
    if not retro:
        draw_text(surf, 'Усі планети в прямому русі', font(20), C.GREEN, x + w // 2, y + h // 2, 'mc')
        surf.set_clip(prev); return
    rowh = min(52, (h - 72) // max(len(retro), 1))
    yy = y + 48
    for d in retro:
        row_rect = pygame.Rect(x + 6, yy, w - 12, rowh)
        HITS.append(('planet:' + d['planet'], row_rect))
        g = d.get('glyph', '•')
        if not has_glyph(g):
            g = d['planet'][:1]
        draw_text(surf, g, font(min(rowh, 30) if g != d['planet'][:1] else min(rowh - 8, 24), True), C.PURPLE, x + 24, yy + rowh // 2, 'mc')
        draw_text(surf, d['planet'], font(min(int(rowh*0.5), 20), True), C.WHITE, x + 50, yy + rowh // 2 - 10, 'ml')
        dt = f"{d['start']}–{d['end']} · ще {d['days_left']} дн ({d['phase']})"
        draw_text(surf, dt, fit_font(dt, w - 50 - 46, 13), C.TEXT2, x + 50, yy + rowh // 2 + 9, 'ml')
        # прогрес-смуга періоду — тонка лінія під текстом (не перекриває дати)
        bx = x + 50; bw = w - 50 - 46; by = yy + rowh - 5
        pygame.draw.rect(surf, C.PANEL2, (bx, by, bw, 4), border_radius=2)
        pygame.draw.rect(surf, C.PURPLE, (bx, by, max(4, int(bw * d['progress'])), 4), border_radius=2)
        info_icon(surf, x + w - 22, yy + rowh // 2, 9, C.CYAN)
        yy += rowh
    draw_text(surf, 'тап по планеті — деталі', font(12), C.MUTED, x + 16, y + h - 14, 'ml')
    surf.set_clip(prev)

def _b_astro_moon(surf, rect, p, data):
    x, y, w, h = rect
    r = max(40, int(min(w, h) * 0.30))          # менший місяць
    cx, cy = x + w // 2, y + r + 22
    # тепле світіння (дуже компактне)
    gr = int(r * 1.15)
    glow = pygame.Surface((gr * 2, gr * 2), pygame.SRCALPHA)
    for i in range(gr, 0, -4):
        a = int(26 * (i / gr))
        pygame.draw.circle(glow, (245, 220, 130, a), (gr, gr), i)
    surf.blit(glow, (cx - gr, cy - gr))
    moon_disc(surf, cx, cy, r, data.get('moon_illum', 0.5), data.get('moon_wax', True), lit=(250, 226, 120), craters=True)
    draw_text(surf, data.get('moon_name', ''), fit_font(data.get('moon_name', ''), w - 12, 24, True),
              (245, 235, 200), cx, cy + r + 22, 'mc')
    draw_text(surf, f"Освітлення {int(data.get('moon_illum',0)*100)}%", font(15), (200, 190, 160),
              cx, cy + r + 48, 'mc')

def _b_astro_forecast(surf, rect, p, data):
    card(surf, rect, 'Прогноз дня', C.PURPLE)
    x, y, w, h = rect
    prev = surf.get_clip(); surf.set_clip(pygame.Rect(rect))
    txt = data.get('astro_forecast', '') or data.get('advice', '')
    area_x, area_y = x + 20, y + 46
    area_w, area_h = w - 40, h - 66            # доступна зона під текст
    target_h = int(area_h * 0.80)              # хочемо ~80% висоти боксу
    # добираємо найбільший шрифт, за якого весь текст влазить у зону
    chosen, chosen_lines = 16, []
    for size in range(46, 13, -2):
        f = font(size)
        words = txt.split(' '); lines = ['']
        for wd in words:
            if f.size((lines[-1] + ' ' + wd).strip())[0] > area_w:
                lines.append(wd)
            else:
                lines[-1] = (lines[-1] + ' ' + wd).strip()
        lines = [l for l in lines if l]
        lh = int(size * 1.35)
        if len(lines) * lh <= area_h:
            chosen, chosen_lines = size, lines
            if len(lines) * lh >= target_h:    # достатньо великий, займає ~80%
                break
    f = font(chosen); lh = int(chosen * 1.35)
    total_h = len(chosen_lines) * lh
    yy = area_y + max(0, (area_h - 18 - total_h) // 2)   # вертикальне центрування
    for ln in chosen_lines:
        draw_text(surf, ln, f, (226, 230, 248), area_x, yy, 'tl'); yy += lh
    draw_text(surf, '* прикмети та традиції — для настрою, не медична порада',
              font(12), C.MUTED, x + 20, y + h - 18, 'tl')
    surf.set_clip(prev)

def _b_label(surf, rect, p, data):
    x, y, w, h = rect
    draw_text(surf, p.get('text', 'Текст'), fit_font(p.get('text', ''), w - 12, min(h*0.7, 28), p.get('bold', True)),
              C.TEXT2, x + w // 2, y + h // 2, 'mc')

def _kp_color(k):
    if k is None: return C.MUTED
    if k < 4: return C.GREEN
    if k < 5: return C.YELLOW
    if k < 7: return C.ORANGE
    return C.RED

def _b_astro(surf, rect, p, data):
    card(surf, rect, 'Астро', C.PURPLE)
    x, y, w, h = rect
    prev = surf.get_clip(); surf.set_clip(pygame.Rect(rect))
    # місяць ліворуч
    mr = min(int(h * 0.28), 46)
    moon_disc(surf, x + 24 + mr, y + 52 + mr, mr, data.get('moon_illum', 0.5), data.get('moon_wax', True))
    draw_text(surf, data.get('moon_name', ''), fit_font(data.get('moon_name', ''), 2 * mr + 20, 16),
              C.TEXT2, x + 24 + mr, y + 52 + 2 * mr + 12, 'mc')
    # права частина
    rx = x + 60 + 2 * mr
    rw = x + w - rx - 16
    # Kp-шкала магнітних бур
    kp = data.get('kp')
    draw_text(surf, 'Магнітні бурі (Kp)', font(15), C.MUTED, rx, y + 44, 'tl')
    bar = (rx, y + 68, rw, 16)
    for i in range(int(rw)):
        kk = i / max(rw - 1, 1) * 9
        pygame.draw.line(surf, _kp_color(kk), (rx + i, bar[1]), (rx + i, bar[1] + bar[3]))
    pygame.draw.rect(surf, C.BORDER, bar, 1, border_radius=5)
    for gk in (5, 6, 7, 8):
        gx = rx + int(rw * gk / 9)
        pygame.draw.line(surf, (12, 18, 30), (gx, bar[1]), (gx, bar[1] + bar[3]), 1)
    if kp is not None:
        mx = rx + int(rw * max(0, min(1, kp / 9.0)))
        pygame.draw.polygon(surf, C.WHITE, [(mx, bar[1] - 3), (mx - 6, bar[1] - 12), (mx + 6, bar[1] - 12)])
    klab = data.get('kp_label', '—')
    kcol = _kp_color(kp)
    draw_text(surf, f"Kp {'—' if kp is None else f'{kp:.0f}'}  ·  {klab}", font(min(int(h*0.14),20), True),
              kcol, rx, y + 92, 'tl')
    # ретроград
    retro = data.get('retro', [])
    rtxt = 'Ретроград: ' + (', '.join(retro) if retro else 'немає')
    draw_text(surf, rtxt, fit_font(rtxt, rw, 18), C.TEXT2, rx, y + 122, 'tl')
    # порада дня
    adv = data.get('advice', '')
    if adv and h > 150:
        words = adv.split(' '); lines = ['']
        af = font(16)
        for wd in words:
            if af.size(lines[-1] + ' ' + wd)[0] > w - 48:
                lines.append(wd)
            else:
                lines[-1] = (lines[-1] + ' ' + wd).strip()
        draw_text(surf, 'Порада дня:', font(15), C.YELLOW, x + 24, y + h - 24 - 22 * min(len(lines), 2), 'tl')
        for i, ln in enumerate(lines[:2]):
            draw_text(surf, ln, af, C.TEXT2, x + 24, y + h - 22 * (min(len(lines), 2) - i) - 2, 'tl')
    surf.set_clip(prev)


# ── v6.46: шкала «RadiaCode Scan» (дрібні поділки 270°, червона тонка стрілка,
#    зелений клин, подвійна зовнішня шкала діапазонів) і проста міні-шкала ────────
SCAN_A0 = 225.0     # кут початку (0 шкали) — знизу ліворуч, градуси (математичні)
SCAN_SW = 270.0     # розмах шкали

def nice_scale(lo, hi, max_div=10):
    """Круглі межі й крок: повертає (lo, hi, step)."""
    lo, hi = float(lo), float(hi)
    if hi - lo < 1e-9:
        hi = lo + 1.0
    raw = (hi - lo) / max_div
    mag = 10 ** math.floor(math.log10(raw))
    for m in (1, 2, 5, 10):
        step = m * mag
        if (math.ceil(hi / step - 1e-9) - math.floor(lo / step + 1e-9)) <= max_div:
            break
    return math.floor(lo / step + 1e-9) * step, math.ceil(hi / step - 1e-9) * step, step


def _scan_pt(cx, cy, r, f):
    a = math.radians(SCAN_A0 - SCAN_SW * max(0.0, min(1.0, f)))
    return (cx + r * math.cos(a), cy - r * math.sin(a))


def _ring_seg(surf, cx, cy, r0, r1, f0, f1, col):
    """Сегмент кільця (r0..r1) між частками шкали f0..f1 — гладкий полігон."""
    f0, f1 = max(0.0, min(1.0, f0)), max(0.0, min(1.0, f1))
    if f1 < f0:
        f0, f1 = f1, f0
    n = max(2, int((f1 - f0) * 90) + 2)
    outer = [_scan_pt(cx, cy, r1, f0 + (f1 - f0) * i / (n - 1)) for i in range(n)]
    inner = [_scan_pt(cx, cy, r0, f0 + (f1 - f0) * i / (n - 1)) for i in reversed(range(n))]
    pts = [(int(round(x)), int(round(y))) for x, y in outer + inner]
    if len(pts) >= 3:
        pygame.draw.polygon(surf, col, pts)
        try:
            import pygame.gfxdraw as gfx
            gfx.aapolygon(surf, pts, col)
        except Exception:
            pass


def _tick_fmt(v, step):
    if abs(step) >= 1 and abs(v - round(v)) < 1e-6:
        return str(int(round(v)))
    d = 1 if step >= 0.1 else 2
    return f'{v:.{d}f}'


def scan_gauge(surf, cx, cy, R, value, lo, hi, zones=None, unit='', text=None,
               ranges=None, base_col=None, label_size=None, num_size=None, step=None, sweep=270):
    """sweep=180 (v6.87) — півкруг з горизонтальною базою через центр (ширша шкала)."""
    global SCAN_A0, SCAN_SW
    keep = (SCAN_A0, SCAN_SW)
    SCAN_SW = float(sweep)
    SCAN_A0 = 90.0 + SCAN_SW / 2
    try:
        return _scan_gauge(surf, cx, cy, R, value, lo, hi, zones, unit, text, ranges, base_col,
                           label_size, num_size, step)
    finally:
        SCAN_A0, SCAN_SW = keep


def _scan_gauge(surf, cx, cy, R, value, lo, hi, zones=None, unit='', text=None,
                ranges=None, base_col=None, label_size=None, num_size=None, step=None):
    """Шкала як у RadiaCode Scan.
    zones  — [(поріг, колір), …, (None, колір)]: колір поділок до порогу;
             None → нейтральні поділки (base_col).
    ranges — [(мін, макс, колір), …] — зовнішні дуги «подвійної шкали» (від
             внутрішньої до зовнішньої); поточне значення — пурпурова крапка.
    Повертає радіус зовнішньої межі (для розкладки)."""
    span = (hi - lo) or 1.0
    if step is None:
        _l, _h, step = nice_scale(lo, hi)
    fv = None
    try:
        if value is not None:
            fv = max(0.0, min(1.0, (float(value) - lo) / span))
    except Exception:
        fv = None
    base_col = base_col or (120, 190, 235)

    def zcol(v):
        if not zones:
            return base_col
        for th, c in zones:
            if th is None or v < th:
                return c
        return zones[-1][1]

    # v6.56: затінення лише вузьким сектором біля стрілки (а не від початку шкали)
    if fv is not None and fv > 0.002:
        wc = zcol(value)
        lay = pygame.Surface(surf.get_size(), pygame.SRCALPHA)
        fs = max(0.0, fv - 0.14)
        n = 12
        rr = R * 0.86
        for i in range(n):
            f0, f1 = fs + (fv - fs) * i / n, fs + (fv - fs) * (i + 1) / n
            al = int(18 + 92 * ((i + 1) / n) ** 1.6)
            pts = [(cx, cy)] + [_scan_pt(cx, cy, rr, f0 + (f1 - f0) * k / 3) for k in range(4)]
            pygame.draw.polygon(lay, (*wc, al), [(int(x), int(y)) for x, y in pts])
        surf.blit(lay, (0, 0))

    # поділки: дрібні кожні step/5, великі з числами кожні step
    minor = step / 5.0
    nmin = int(round(span / minor))
    lw = max(1, int(R / 90))
    lab_f = font(label_size or max(11, min(20, int(R * 0.095))), True)
    for i in range(nmin + 1):
        v = lo + i * minor
        f = (v - lo) / span
        major = (i % 5 == 0)
        L = R * (0.13 if major else 0.075)
        c = zcol(v)
        if not major:
            c = tuple(int(k * 0.82) for k in c)
        p1 = _scan_pt(cx, cy, R, f); p2 = _scan_pt(cx, cy, R - L, f)
        pygame.draw.line(surf, c, (int(p1[0]), int(p1[1])), (int(p2[0]), int(p2[1])), (lw + 2) if major else lw + 1)
        if major:
            ts = _tick_fmt(v, step)
            tw, th_ = lab_f.size(ts)
            # радіус підпису залежить від ширини числа — довгі числа не налазять на поділки
            ang = math.radians(SCAN_A0 - SCAN_SW * f)
            ext = abs(math.cos(ang)) * tw / 2 + abs(math.sin(ang)) * th_ / 2
            tp = _scan_pt(cx, cy, R - L - 5 - ext, f)
            draw_text(surf, ts, lab_f, C.TEXT2, int(tp[0]), int(tp[1]), 'mc')

    # подвійна шкала: дуги діапазонів назовні
    ro = R + max(4, R * 0.04)
    bw = max(5, int(R * 0.055))
    for (a, b, col) in (ranges or []):
        if a is None or b is None:
            continue
        fa = (a - lo) / span; fb = (b - lo) / span
        if fb - fa < 0.012:      # дуже вузький діапазон — мінімальна видима дуга
            m = (fa + fb) / 2; fa, fb = m - 0.006, m + 0.006
        _ring_seg(surf, cx, cy, ro, ro + bw, fa, fb, col)
        ro += bw + 3
    if ranges and fv is not None:
        mid = (R + max(4, R * 0.04) + ro - 3) / 2
        dp = _scan_pt(cx, cy, mid, fv)
        pygame.draw.circle(surf, (20, 10, 30), (int(dp[0]), int(dp[1])), max(5, bw // 2 + 3))
        pygame.draw.circle(surf, (236, 72, 200), (int(dp[0]), int(dp[1])), max(4, bw // 2 + 2))

    # тонка червона стрілка
    if fv is not None:
        a = math.radians(SCAN_A0 - SCAN_SW * fv)
        ca, sa = math.cos(a), -math.sin(a)
        nx, ny = -sa, ca
        L = R * 0.93
        bwn = max(2.0, R * 0.03)
        tail = R * 0.06
        tip = (cx + ca * L, cy + sa * L)
        b1 = (cx + nx * bwn - ca * tail, cy + ny * bwn - sa * tail)
        b2 = (cx - nx * bwn - ca * tail, cy - ny * bwn - sa * tail)
        pts = [(int(round(x)), int(round(y))) for x, y in (tip, b1, b2)]
        pygame.draw.polygon(surf, (4, 7, 14), [(x + 2, y + 2) for x, y in pts])
        pygame.draw.polygon(surf, (214, 48, 49), pts)
        try:
            import pygame.gfxdraw as gfx
            gfx.aapolygon(surf, pts, (240, 90, 90))
        except Exception:
            pass
    hub = max(4, int(R * 0.035))
    pygame.draw.circle(surf, (30, 12, 14), (cx, cy), hub + 2)
    pygame.draw.circle(surf, (240, 90, 90), (cx, cy), hub, 2)

    # число над віссю, одиниця під віссю
    txt = text if text is not None else _fmt(value, 0)
    nsz = num_size or max(22, int(R * 0.27))
    nf = font(nsz, True)
    if nf.size(txt)[0] > R * 0.8:
        nf = fit_font(txt, int(R * 0.8), nsz, True, minsize=16)
    semi = SCAN_SW <= 200
    ny_ = cy - int(R * (0.36 if semi else 0.27))
    draw_text(surf, txt, nf, (4, 7, 14), cx + 2, ny_ + 2, 'mc')
    draw_text(surf, txt, nf, C.WHITE, cx, ny_, 'mc')
    if unit:
        uf = font(max(12, min(22, int(R * 0.105))), True)
        if semi:      # у півкрузі під віссю місця немає — одиниця між числом і віссю
            draw_text(surf, unit, uf, C.TEXT2, cx, cy - int(R * 0.14), 'mc')
        else:
            draw_text(surf, unit, uf, C.TEXT2, cx, cy + int(R * 0.26), 'mc')
    return ro


def simple_gauge(surf, cx, cy, R, frac, col=None, track=None):
    """Проста неяскрава міні-шкала: тонка дуга, кілька поділок, біла стрілка."""
    col = col or C.ACCENT
    track = track or C.PANEL2
    w = max(3, int(R * 0.12))
    _ring_seg(surf, cx, cy, R - w, R, 0.0, 1.0, track)
    if frac is not None:
        f = max(0.0, min(1.0, float(frac)))
        if f > 0.005:
            _ring_seg(surf, cx, cy, R - w, R, 0.0, f, col)
    for i in range(5):
        f = i / 4
        p1 = _scan_pt(cx, cy, R - w - 2, f); p2 = _scan_pt(cx, cy, R - w - max(4, R * 0.14), f)
        pygame.draw.line(surf, C.MUTED, (int(p1[0]), int(p1[1])), (int(p2[0]), int(p2[1])), 1)
    if frac is not None:
        p = _scan_pt(cx, cy, R * 0.74, max(0.0, min(1.0, float(frac))))
        pygame.draw.line(surf, C.WHITE, (cx, cy), (int(p[0]), int(p[1])), 2)
    pygame.draw.circle(surf, C.WHITE, (cx, cy), max(3, int(R * 0.08)))

BLOCKS = {
    'clock': ('Годинник', _b_clock),
    'datetime': ('Дата', _b_datetime),
    'location': ('Локація', _b_location),
    'metric': ('Показник', _b_metric),
    'aqi_bar': ('Якість повітря', _b_aqi_bar),
    'pressure_graph': ('Графік тиску', _b_pressure_graph),
    'gauge': ('Аналог. шкала', _b_gauge),
    'forecast': ('Прогноз', _b_forecast),
    'moon': ('Місяць', _b_moon),
    'suntimes': ('Схід/захід', _b_suntimes),
    'uv': ('УФ-індекс', _b_uv),
    'outdoor': ('Надворі (BLE)', _b_outdoor),
    'astro': ('Астро', _b_astro),
    'kp_storms': ('Магнітні бурі', _b_kp_storms),
    'retro': ('Ретроградні планети', _b_retro),
    'astro_moon': ('Місяць (космос)', _b_astro_moon),
    'astro_forecast': ('Прогноз дня', _b_astro_forecast),
    'label': ('Напис', _b_label),
}

def draw_block(surf, block, data, W=None, H=None, cols=GRID_COLS, rows=GRID_ROWS):
    r = cell_rect(block['col'], block['row'], block['w'], block['h'], W, H, cols, rows)
    fn = BLOCKS.get(block['type'])
    if fn:
        try:
            fn[1](surf, r, block.get('p', {}), data)
        except Exception as e:
            pygame.draw.rect(surf, C.RED, r, 1, border_radius=8)
            draw_text(surf, 'err:' + block['type'], font(14), C.RED, r[0] + 6, r[1] + 6, 'tl')
    return r

def render_layout(surf, layout, data, W=None, H=None):
    W = W or C.W; H = H or C.H
    cols = layout.get('cols', GRID_COLS); rows = layout.get('rows', GRID_ROWS)
    HITS.clear()
    if layout.get('bg') == 'cosmic':
        _draw_cosmic_bg(surf, W, H)
    else:
        surf.fill(C.BG)
    for b in layout.get('blocks', []):
        draw_block(surf, b, data, W, H, cols, rows)

import random as _rnd
def _draw_cosmic_bg(surf, W, H):
    # градієнт індиго → майже чорний
    for y in range(0, H, 2):
        t = y / H
        c = (int(16 + 8 * (1 - t)), int(12 + 6 * (1 - t)), int(34 + 20 * (1 - t)))
        pygame.draw.line(surf, c, (0, y), (W, y)); pygame.draw.line(surf, c, (0, y + 1), (W, y + 1))
    # м'яке світіння-туманність
    for (cx, cy, rr, col) in [(int(W * 0.18), int(H * 0.25), 220, (40, 30, 80)),
                              (int(W * 0.8), int(H * 0.7), 260, (30, 45, 90))]:
        glow = pygame.Surface((rr * 2, rr * 2), pygame.SRCALPHA)
        for i in range(rr, 0, -8):
            a = int(22 * (i / rr))
            pygame.draw.circle(glow, (col[0], col[1], col[2], a), (rr, rr), i)
        surf.blit(glow, (cx - rr, cy - rr))
    # зорі (детерміновані, не мерехтять)
    st = _rnd.Random(42)
    for _ in range(140):
        x = st.randint(0, W); y = st.randint(0, H); b = st.randint(60, 255); s = st.choice([1, 1, 1, 2])
        surf.fill((b, b, min(255, b + 20)), (x, y, s, s))

def _kp_col(kp):
    if kp is None: return C.MUTED
    if kp < 4: return C.GREEN
    if kp < 5: return C.YELLOW
    if kp < 7: return C.ORANGE
    return C.RED

# ── Збереження / завантаження ─────────────────────────────────────────────────
def save_layout(layout, path):
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(layout, f, ensure_ascii=False, indent=2)

def load_layout(path):
    with open(path, 'r', encoding='utf-8') as f:
        return json.load(f)

# ── Демо-дані для редакторів ──────────────────────────────────────────────────
def demo_data():
    import time
    now = time.time()
    return {
        'time_hm': '19:04', 'time_s': '32', 'date': '02.07.2026', 'weekday': 'Четвер', 'loc': 'Munich, Bavaria',
        'temperature': 27.2, 'temp_unit': '°C', 'humidity': 53, 'pressure': 1002.4, 'press_unit': 'hPa',
        'co2': 1250, 'voc_index': 112, 'nox_index': 2, 'eco2': 496, 'aqi': 53, 'iaq': 130, 'pm2_5': 4.2, 'pm10': 60,
        'sunrise': '05:17', 'sunset': '21:17', 'moon_illum': 0.94, 'moon_wax': False, 'moon_name': 'Спадний',
        'forecast_icon': 'rain', 'forecast_text': 'Тиск падає — очікуються опади', 'forecast_rate': -2.0,
        'wind': 12, 'uv': 4, 'uv_est': True, 'online': False, 'out_temp': '13.3',
        'kp': 5.3, 'kp_label': 'буря G1', 'retro': ['Меркурій', 'Сатурн'],
        'kp_hist': [(now - (7 - i) * 10800, [2, 3, 4, 5, 6, 5, 4, 5][i]) for i in range(8)],
        'kp_days': [{'date': '2026-07-08', 'max': 5}, {'date': '2026-07-09', 'max': 4}, {'date': '2026-07-10', 'max': 6}],
        'aurora': {'need': 8, 'possible': False, 'text': 'Аврора — за Kp ≥ 8 (зараз 5)'},
        'kp_ts': now, 'loading': False,
        'retro_detail': [
            {'planet': 'Меркурій', 'glyph': '☿', 'start': '29.06', 'end': '23.07', 'days_left': 8, 'total': 24, 'progress': 0.66, 'phase': 'середина', 'area': 'спілкування', 'advice': ''},
            {'planet': 'Сатурн', 'glyph': '♄', 'start': '13.07', 'end': '28.11', 'days_left': 136, 'total': 138, 'progress': 0.01, 'phase': 'початок', 'area': 'дисципліна', 'advice': ''},
            {'planet': 'Нептун', 'glyph': '♆', 'start': '04.07', 'end': '10.12', 'days_left': 148, 'total': 159, 'progress': 0.06, 'phase': 'початок', 'area': 'мрії', 'advice': ''}],
        'astro_forecast': 'Геомагнітна буря G1 — бережіть режим сну. Ретроград: Меркурій, Сатурн — перевіряйте деталі й не поспішайте з рішеннями.',
        'advice': 'Провітрюйте приміщення — свіже повітря бадьорить і покращує концентрацію.',
        'pressure_series': [(now - (96 - i) * 900, 1008 - i * 0.06 + math.sin(i / 6) * 1.2) for i in range(96)],
    }
