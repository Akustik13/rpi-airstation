#!/usr/bin/env python3
"""
RPi Zero Air Quality & Weather Station
Display: MPI3501 3.5" SPI  480×320
Sensors: BMP280, SCD41, SGP41, SPS30 (all I2C bus 1)

Run:  python main.py [--demo]
      python main.py --bus 3    # use different I2C bus
"""

import sys, os, time, threading, math, argparse, glob
from datetime import datetime
from collections import deque

sys.path.insert(0, os.path.dirname(__file__))

import pygame
import pygame.gfxdraw
from pygame.locals import *

import config as C
import sensors as S
import db
import i18n
from i18n import T
import wx
import net
import gridui as GUI
import updater

# ── Args ──────────────────────────────────────────────────────────────────────
parser = argparse.ArgumentParser()
parser.add_argument('--demo',  action='store_true', help='Force stub/demo mode')
parser.add_argument('--bus',   type=int, default=1,  help='I2C bus number')
parser.add_argument('--nodb',  action='store_true',  help='Skip SQLite')
parser.add_argument('--windowed', action='store_true', help='Run in a normal desktop window instead of Linux framebuffer')
parser.add_argument('--fullscreen', action='store_true', help='Run fullscreen on desktop/X11/Wayland')
parser.add_argument('--fbdev', default=None, help='Framebuffer device, e.g. /dev/fb1 for MPI3501')
parser.add_argument('--video-driver', default='auto', choices=['auto','fbcon','kmsdrm','x11','wayland','dummy'],
                    help='SDL video driver. auto chooses desktop when DISPLAY/WAYLAND is available, otherwise framebuffer on Raspberry Pi')
args = parser.parse_args()

if args.demo:
    S.STUB_MODE = True

# ── Data globals ──────────────────────────────────────────────────────────────
latest: dict = {}
history = {k: deque(maxlen=2000) for k in list(C.CHANNELS) + ['temperature','humidity','pressure','temp_bmp','temp_scd','hum_scd',
                                          'temp_aht','hum_aht','co2_scd','co2_mhz']}
data_lock = threading.Lock()

# Load persisted display mapping
try:
    S.SOURCE_MAP['temperature'] = db.get_setting('temp_source', getattr(C, 'DEFAULT_SOURCE_MAP', {}).get('temperature','bmp280'))
except Exception:
    S.SOURCE_MAP['temperature'] = 'bmp280'
try:                                                    # v7.20: AHT10 і MH-Z19C
    S.SOURCE_MAP['humidity'] = db.get_setting('hum_source', 'scd41')
    S.SOURCE_MAP['co2'] = db.get_setting('co2_source', 'scd41')
    S.mhz19.configure(db.get_setting('uart_port', 'auto'))
except Exception:
    pass

# ── Pygame init ───────────────────────────────────────────────────────────────
# SDL vars MUST be set before pygame.init().
# Old version forced fbcon + /dev/fb1, which is convenient over SSH but breaks
# when the app is started directly from a desktop Python session.  This block
# now auto-detects the environment and falls back cleanly.
def _running_on_raspberry_pi():
    try:
        txt = open('/proc/device-tree/model', 'rb').read().decode('utf-8', 'ignore').lower()
        return 'raspberry pi' in txt
    except Exception:
        return False

def _choose_sdl_driver():
    if args.video_driver != 'auto':
        return args.video_driver
    if args.windowed or os.environ.get('DISPLAY') or os.environ.get('WAYLAND_DISPLAY'):
        return None       # let SDL/pygame use the normal desktop backend
    if _running_on_raspberry_pi():
        return 'fbcon'    # direct console start on Raspberry Pi touchscreen
    return None

_driver = _choose_sdl_driver()
if _driver:
    os.environ['SDL_VIDEODRIVER'] = _driver
if args.fbdev:
    os.environ['SDL_FBDEV'] = args.fbdev
elif os.environ.get('SDL_VIDEODRIVER') == 'fbcon':
    os.environ.setdefault('SDL_FBDEV', '/dev/fb1')

os.environ.setdefault('SDL_NOMOUSE', '0')  # v6: keep cursor/touch pointer visible
os.environ.setdefault('SDL_MOUSE_RELATIVE', '0')

pygame.init()
pygame.display.init()

def _make_screen():
    flags = pygame.DOUBLEBUF
    if not args.windowed:
        flags |= pygame.NOFRAME
    if args.fullscreen or os.environ.get('SDL_VIDEODRIVER') == 'fbcon':
        flags |= pygame.FULLSCREEN
    try:
        return pygame.display.set_mode((C.W, C.H), flags)
    except Exception:
        try:
            return pygame.display.set_mode((C.W, C.H), pygame.NOFRAME if not args.windowed else 0)
        except Exception:
            return pygame.display.set_mode((C.W, C.H))

screen = _make_screen()
pygame.display.set_caption('RPi Zero Air Station')

try: pygame.mouse.set_visible(True)   # v6: cursor visible for touch debugging
except: pass

clock_fps = pygame.time.Clock()

# Clear to black immediately — critical for fbcon on RPi
screen.fill((0, 0, 0))
pygame.display.update()
# Second update needed on some fbcon configs
screen.fill((0, 0, 0))
pygame.display.update()

# ── Fonts ─────────────────────────────────────────────────────────────────────
def _font(size, bold=False):
    for name in ['dejavusans','freesans','liberationsans','arial','']:
        try:
            f = pygame.font.SysFont(name, size, bold=bold)
            if f: return f
        except: pass
    return pygame.font.Font(None, size+4)

FNT_TINY   = _font(11)
FNT_SMALL  = _font(13)
FNT_MED    = _font(16)
FNT_BIG    = _font(22, bold=True)
FNT_HUGE   = _font(38, bold=True)
FNT_CLOCK  = _font(40, bold=True)

# ── Screen state ──────────────────────────────────────────────────────────────
class State:
    MAIN    = 'main'
    CHART   = 'chart'
    MENU    = 'menu'
    INIT    = 'init'
    I2CSCAN = 'i2cscan'
    GRAPHSEL= 'graphsel'
    DATA    = 'data'
    ABOUT   = 'about'
    EDITOR  = 'editor'

state       = State.INIT
chart_key   = None
menu_scroll = 0
init_status = []   # [(sensor_key, status_str)]
scan_result = []   # [(addr_hex, desc)]


# ══════════════════════════════════════════════════════════════════════════════
#  Drawing helpers
# ══════════════════════════════════════════════════════════════════════════════

def fill_rect(surf, color, rect, radius=0):
    # border_radius only available in pygame >= 2.0
    try:
        if radius > 0:
            pygame.draw.rect(surf, color, rect, border_radius=radius)
        else:
            pygame.draw.rect(surf, color, rect)
    except TypeError:
        pygame.draw.rect(surf, color, rect)

def stroke_rect(surf, color, rect, w=1, radius=0):
    try:
        if radius > 0:
            pygame.draw.rect(surf, color, rect, w, border_radius=radius)
        else:
            pygame.draw.rect(surf, color, rect, w)
    except TypeError:
        pygame.draw.rect(surf, color, rect, w)

def text_at(surf, txt, font, color, x, y, anchor='tl'):
    s = font.render(str(txt), True, color)
    r = s.get_rect()
    if   anchor == 'tl': r.topleft   = (x, y)
    elif anchor == 'tc': r.midtop    = (x, y)
    elif anchor == 'tr': r.topright  = (x, y)
    elif anchor == 'ml': r.midleft   = (x, y)
    elif anchor == 'mc': r.center    = (x, y)
    elif anchor == 'bl': r.bottomleft= (x, y)
    elif anchor == 'bc': r.midbottom = (x, y)
    elif anchor == 'br': r.bottomright=(x,y)
    surf.blit(s, r)
    return r

def gradient_bar_surf(w, h, col_bot, col_top):
    """Create a vertical gradient surface."""
    surf = pygame.Surface((w, h), pygame.SRCALPHA)
    for y in range(h):
        t = y / max(h-1, 1)
        col = C.lerp_color(col_top, col_bot, t)
        pygame.draw.line(surf, col, (0, y), (w, y))
    return surf

def clickable_rects() -> dict:
    """Returns {key: pygame.Rect} for touch detection."""
    rects = {}
    # Bar chart areas
    for i, key in enumerate(C.BAR_KEYS):
        x = C.RIGHT_X + C.BAR_GAP + i*(C.BAR_W + C.BAR_GAP)
        rects[key] = pygame.Rect(x, 0, C.BAR_W + C.BAR_GAP, C.H)
    # Left panel values
    for i, (k, unit, label, col) in enumerate(C.LEFT_CHANNELS):
        y = 92 + i * 62
        rects[k] = pygame.Rect(0, y, C.LEFT_W, 56)
    # Menu button (bottom-left)
    rects['__menu__'] = pygame.Rect(2, C.H-36, 90, 34)
    return rects


# ══════════════════════════════════════════════════════════════════════════════
#  INIT screen
# ══════════════════════════════════════════════════════════════════════════════

def draw_init():
    screen.fill(C.BG)
    text_at(screen, "Initialising sensors…", FNT_BIG, C.CYAN, C.W//2, 30, 'tc')
    y = 70
    for key, status in init_status:
        ok = status == 'OK'
        col = C.GREEN if ok else (C.RED if status == 'FAIL' else C.YELLOW)
        name = S.REGISTRY[key].name
        addr = S.REGISTRY[key].addr
        text_at(screen, f"  {name:8s} {addr}  →  {status}", FNT_MED,
                col, C.W//2, y, 'tc')
        y += 26

    if init_status and all(s != '…' for _,s in init_status):
        n_ok = sum(1 for _,s in init_status if s=='OK')
        n_all = sum(1 for _,s in init_status if s != '—')
        mode = 'STUB/DEMO' if S.STUB_MODE else f'{n_ok}/{n_all} sensors'
        col  = C.YELLOW if S.STUB_MODE else C.GREEN
        text_at(screen, f"Mode: {mode} — starting…", FNT_BIG, col, C.W//2, y+10,'tc')
    pygame.display.update()


# ══════════════════════════════════════════════════════════════════════════════
#  MAIN screen
# ══════════════════════════════════════════════════════════════════════════════

def draw_main():
    screen.fill(C.BG)
    data = latest.copy()

    # ── Left panel background ─────────────────────────────────────────────────
    fill_rect(screen, C.PANEL, (0, 0, C.LEFT_W, C.H), radius=0)

    # Clock
    now = datetime.now()
    text_at(screen, now.strftime('%H:%M'), FNT_CLOCK, C.WHITE,
            C.LEFT_W//2, 8, 'tc')
    text_at(screen, now.strftime('%d.%m.%Y'), FNT_SMALL, C.MUTED,
            C.LEFT_W//2, 56, 'tc')

    # Divider line after clock
    pygame.draw.line(screen, C.BORDER, (6, 74), (C.LEFT_W-6, 74), 1)

    # STUB badge
    if S.STUB_MODE:
        fill_rect(screen, C.YELLOW_D, (4, 76, 80, 16), radius=4)
        text_at(screen, 'DEMO', FNT_TINY, C.YELLOW, 8, 78)

    # Sensor online dots
    # Sensor online dots with tiny labels
    dot_x = C.LEFT_W - 8
    for i, key in enumerate(['bmp280','scd41','sgp41','sps30']):
        ok  = S.REGISTRY[key].online
        col = C.GREEN if ok else C.RED
        pygame.draw.circle(screen, col, (dot_x, 82 + i*9), 3)

    # Left channel values
    for i, (key, unit, label, col) in enumerate(C.LEFT_CHANNELS):
        y = 92 + i * 62
        val = data.get(key)

        # Card background
        active = val is not None
        bg = C.PANEL2 if active else C.PANEL
        fill_rect(screen, bg, (4, y-2, C.LEFT_W-8, 54), radius=6)
        stroke_rect(screen, col if active else C.BORDER,
                    (4, y-2, C.LEFT_W-8, 54), 1, radius=6)

        # Left accent bar
        fill_rect(screen, col if active else C.MUTED,
                  (4, y-2, 3, 54), radius=2)

        # Label
        
        src_suffix = ''
        if key == 'temperature':
            src_suffix = '  [' + S.SOURCE_MAP.get('temperature','bmp280').upper() + ']'
        text_at(screen, label + src_suffix, FNT_TINY, C.MUTED, 12, y, 'tl')

        # Value
        if val is not None:
            txt = f"{val:.1f}" if isinstance(val, float) else str(val)
            text_at(screen, txt, FNT_BIG, col, 12, y+14, 'tl')
        else:
            text_at(screen, '—', FNT_BIG, C.MUTED, 12, y+14, 'tl')

        # Unit
        text_at(screen, unit, FNT_SMALL, C.MUTED, C.LEFT_W-10, y+14, 'tr')

    # Menu button
    fill_rect(screen, C.PANEL2, (2, C.H-36, 90, 34), radius=6)
    stroke_rect(screen, C.BORDER, (2, C.H-36, 90, 34), 1, radius=6)
    text_at(screen, '⚙ Menu', FNT_MED, C.TEXT2, 48, C.H-18, 'mc')

    # ── Divider ───────────────────────────────────────────────────────────────
    pygame.draw.line(screen, C.BORDER,
                     (C.LEFT_W, 0), (C.LEFT_W, C.H), C.DIVIDER)

    # ── Right panel — bar charts ──────────────────────────────────────────────
    _draw_bars(data)

    pygame.display.update()


def _draw_bars(data):
    # Right panel background
    fill_rect(screen, C.BG, (C.RIGHT_X, 0, C.RIGHT_W, C.H), radius=0)

    # Small legend/header at the top, not at the cropped right edge.
    text_at(screen, 'Air quality', FNT_SMALL, C.TEXT2, C.RIGHT_X + 8, 6, 'tl')
    lx = C.RIGHT_X + 92
    for i, (lbl, col) in enumerate([('Good',C.GREEN),('Mod',C.YELLOW),('Poor',C.ORANGE),('Bad',C.RED)]):
        x = lx + i * 44
        fill_rect(screen, col, (x, 8, 8, 8), radius=2)
        text_at(screen, lbl, FNT_TINY, C.TEXT2, x + 10, 5, 'tl')

    groups = [
        ('Gases', [0,1,2]),
        ('Particulates  µg/m³', [3,4,5,6]),
    ]

    # Draw group backgrounds and labels.
    for glabel, indices in groups:
        x0 = C.RIGHT_X + C.BAR_GAP + indices[0]*(C.BAR_W + C.BAR_GAP) - 2
        x1 = C.RIGHT_X + C.BAR_GAP + (indices[-1]+1)*(C.BAR_W + C.BAR_GAP)
        gw = x1 - x0
        fill_rect(screen, C.PANEL, (x0, 24, gw, C.H-26), radius=4)
        stroke_rect(screen, C.BORDER, (x0, 24, gw, C.H-26), 1, radius=4)
        text_at(screen, glabel, FNT_TINY, C.MUTED, (x0+x1)//2, C.H-4, 'bc')

    # Draw each bar.
    for i, key in enumerate(C.BAR_KEYS):
        ch = C.CHANNELS[key]
        x = C.RIGHT_X + C.BAR_GAP + i*(C.BAR_W + C.BAR_GAP)
        val = data.get(key)
        online = _key_sensor_online(key)

        fill_rect(screen, C.PANEL2, (x, C.BAR_TOP, C.BAR_W, C.BAR_H), radius=4)

        if val is not None and online:
            frac = min(float(val) / float(ch['max']), 1.0)
            bh = max(2, int(C.BAR_H * frac))
            y_top = C.BAR_BOT - bh
            col_bot = C.gradient_color(key, val)
            col_top = C.lerp_color(col_bot, C.GREEN_D, 0.55)
            bar_surf = gradient_bar_surf(C.BAR_W, bh, col_bot, col_top)
            screen.blit(bar_surf, (x, y_top))
            pygame.draw.line(screen, _bright(col_bot), (x, y_top), (x+C.BAR_W-1, y_top), 2)
            fmt = f"{val:.0f}" if val >= 10 else f"{val:.1f}"
            text_at(screen, fmt, FNT_SMALL, _bright(col_bot), x + C.BAR_W//2, max(26, y_top - 4), 'bc')
        else:
            for yy in range(C.BAR_TOP + 5, C.BAR_BOT - 4, 9):
                pygame.draw.line(screen, C.BORDER, (x+3, yy), (x+C.BAR_W-4, yy), 1)

        lbl_col = ch['color'] if (val is not None and online) else C.MUTED
        text_at(screen, ch['label'], FNT_TINY, lbl_col, x + C.BAR_W//2, C.BAR_BOT + 4, 'tc')
        text_at(screen, ch['unit'], FNT_TINY, C.MUTED, x + C.BAR_W//2, C.BAR_BOT + 16, 'tc')


def _bright(col):
    return tuple(min(255, int(c*1.4)) for c in col)

def _key_sensor_online(key):
    ch = C.CHANNELS[key]
    g  = ch['group']
    if g == 'air' and key == 'co2':      return S.REGISTRY['scd41'].online
    if g == 'air':                        return S.REGISTRY['sgp41'].online
    if g == 'pm':                         return S.REGISTRY['sps30'].online
    return True


# ══════════════════════════════════════════════════════════════════════════════
#  CHART screen
# ══════════════════════════════════════════════════════════════════════════════

def draw_chart(key: str):
    screen.fill(C.BG)
    ch  = C.CHANNELS.get(key) or {'label':key,'unit':'','color':C.ACCENT,'max':100,'zones':[]}
    col = ch['color']
    hrs = float(db.get_setting('graph_hours', '24'))

    # Title
    text_at(screen, f"{ch['label']} — last {int(hrs)}h", FNT_BIG, col, C.W//2, 6, 'tc')

    # Load data
    rows = db.query_cal(key, hrs)
    if not rows:
        # Use in-memory history
        rows = [(i*5, v) for i, v in enumerate(history.get(key, []))]
    
    # Back button
    fill_rect(screen, C.PANEL2, (2, 2, 56, 26), radius=5)
    text_at(screen, '← Back', FNT_SMALL, C.TEXT2, 30, 14, 'mc')

    if len(rows) < 2:
        text_at(screen, 'Not enough data yet', FNT_BIG, C.MUTED, C.W//2, C.H//2, 'mc')
        pygame.display.update()
        return

    # Chart area
    cx, cy = 42, 34
    cw, ch_ = C.W - cx - 10, C.H - cy - 40

    # Value range
    vals = [v for _, v in rows]
    mn, mx = min(vals), max(vals)
    pad = (mx-mn)*0.1 or 1
    lo, hi = mn-pad, mx+pad

    # Grid + Y labels
    for i in range(5):
        t    = i/4
        yv   = lo + (hi-lo)*t
        yp   = cy + ch_ - int(ch_*t)
        pygame.draw.line(screen, C.BORDER, (cx, yp), (cx+cw, yp), 1)
        text_at(screen, f"{yv:.0f}", FNT_TINY, C.MUTED, cx-3, yp, 'mr')

    # X axis
    pygame.draw.line(screen, C.BORDER, (cx, cy+ch_), (cx+cw, cy+ch_), 1)
    pygame.draw.line(screen, C.BORDER, (cx, cy),     (cx, cy+ch_),     1)

    # Plot line + fill
    t0 = rows[0][0];  t1 = rows[-1][0]
    dt = max(t1-t0, 1)

    pts = []
    for ts, v in rows:
        px = cx + int((ts-t0)/dt * cw)
        py = cy + ch_ - int(((v-lo)/(hi-lo))*ch_)
        pts.append((px, py))

    # Fill under line
    if len(pts) > 1:
        fill_pts = [(cx, cy+ch_)] + pts + [(cx+cw, cy+ch_)]
        fill_col = tuple(int(c*0.35) for c in col)
        pygame.draw.polygon(screen, fill_col, fill_pts)
        pygame.draw.lines(screen, col, False, pts, 2)

    # Stats
    avg = sum(vals)/len(vals)
    txt = f"Min:{mn:.1f}  Max:{mx:.1f}  Avg:{avg:.1f}  n={len(vals)}"
    text_at(screen, txt, FNT_TINY, C.TEXT2, C.W//2, C.H-12, 'bc')

    # Threshold lines
    for limit, label, lcol in ch.get('zones',[]):
        if lo <= limit <= hi:
            yp = cy + ch_ - int(((limit-lo)/(hi-lo))*ch_)
            pygame.draw.line(screen, lcol, (cx, yp), (cx+cw, yp), 1)
            text_at(screen, label, FNT_TINY, lcol, cx+cw-2, yp-2, 'br')

    # Time labels
    if rows:
        def _fmt(ts):
            try: return datetime.fromtimestamp(ts).strftime('%H:%M')
            except: return ''
        text_at(screen, _fmt(rows[0][0]),   FNT_TINY, C.MUTED, cx,    cy+ch_+3, 'tl')
        text_at(screen, _fmt(rows[-1][0]),  FNT_TINY, C.MUTED, cx+cw, cy+ch_+3, 'tr')

    pygame.display.update()


# ══════════════════════════════════════════════════════════════════════════════
#  MENU / Settings screen
# ══════════════════════════════════════════════════════════════════════════════

# Menu state vars
_menu_bus   = [int(db.get_setting('i2c_bus','1'))]
_menu_poll  = [int(db.get_setting('poll_sec','5'))]
_menu_hours = [int(db.get_setting('graph_hours','24'))]
_menu_msg   = ['']
_menu_tab   = [db.get_setting('menu_tab','general')]
_menu_source_buttons = []
_menu_buttons_extra  = []

# Time settings.  Network time means normal Raspberry/NTP behaviour.
_time_mode = [db.get_setting('time_mode','network')]  # network | manual
_manual_h  = [int(db.get_setting('manual_hour','12'))]
_manual_m  = [int(db.get_setting('manual_min','00'))]
_manual_d  = [int(db.get_setting('manual_day','29'))]
_manual_mo = [int(db.get_setting('manual_month','6'))]
_manual_y  = [int(db.get_setting('manual_year','2026'))]

TABS = [
    ('general', 'General'),
    ('sensors', 'Sensors'),
    ('time',    'Time'),
]

def _tab_button(x, key, label):
    sel = (_menu_tab[0] == key)
    col = C.ACCENT if sel else C.PANEL2
    fill_rect(screen, col, (x, 30, 86, 24), radius=5)
    stroke_rect(screen, C.ACCENT if sel else C.BORDER, (x, 30, 86, 24), 1, radius=5)
    text_at(screen, label, FNT_TINY, C.WHITE if sel else C.TEXT2, x+43, 42, 'mc')
    return (key, pygame.Rect(x,30,86,24))

def _small_button(label, rect, col=C.ACCENT):
    fill_rect(screen, tuple(int(c*0.28) for c in col), rect, radius=5)
    stroke_rect(screen, col, rect, 1, radius=5)
    text_at(screen, label, FNT_TINY, col, rect[0]+rect[2]//2, rect[1]+rect[3]//2, 'mc')
    return (label, col, rect)

def draw_menu():
    global _menu_source_buttons, _menu_buttons_extra
    _menu_source_buttons = []
    _menu_buttons_extra = []
    screen.fill(C.BG)
    fill_rect(screen, C.PANEL, (0, 0, C.W, C.H))

    text_at(screen, 'AirStation Menu', FNT_BIG, C.CYAN, C.W//2, 4, 'tc')
    fill_rect(screen, C.PANEL2, (2, 2, 58, 24), radius=4)
    text_at(screen, '< Back', FNT_SMALL, C.TEXT2, 31, 14, 'mc')

    tab_rects = []
    x = 8
    for key, label in TABS:
        tab_rects.append(_tab_button(x, key, label))
        x += 92

    pygame.draw.line(screen, C.BORDER, (8, 60), (C.W-8, 60), 1)

    if _menu_tab[0] == 'general':
        _draw_menu_general()
    elif _menu_tab[0] == 'sensors':
        _draw_menu_sensors()
    elif _menu_tab[0] == 'time':
        _draw_menu_time()

    # bottom persistent actions
    by = 286
    base_buttons = [
        _small_button('Save', (322, by, 68, 28), C.GREEN),
        _small_button('Re-init', (396, by, 76, 28), C.YELLOW),
    ]
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_TINY, C.YELLOW, 10, C.H-11, 'bl')

    pygame.display.update()
    return [('__tab__', tab_rects, None)] + _menu_buttons_extra + base_buttons


def _draw_menu_general():
    y = 72
    text_at(screen, 'Basic settings', FNT_SMALL, C.TEXT2, 14, y)
    y += 24

    text_at(screen, 'I2C bus', FNT_TINY, C.MUTED, 20, y)
    text_at(screen, str(_menu_bus[0]), FNT_MED, C.TEXT, 116, y-2)
    _menu_buttons_extra.append(_small_button('bus-', (160, y-5, 44, 24), C.ORANGE))
    _menu_buttons_extra.append(_small_button('bus+', (210, y-5, 44, 24), C.GREEN))

    y += 34
    text_at(screen, 'Poll sec', FNT_TINY, C.MUTED, 20, y)
    text_at(screen, str(_menu_poll[0]), FNT_MED, C.TEXT, 116, y-2)
    _menu_buttons_extra.append(_small_button('poll-', (160, y-5, 44, 24), C.ORANGE))
    _menu_buttons_extra.append(_small_button('poll+', (210, y-5, 44, 24), C.GREEN))

    y += 34
    text_at(screen, 'Graph window', FNT_TINY, C.MUTED, 20, y)
    for j, h in enumerate([6,12,24,48]):
        bx = 128 + j*54
        sel = (_menu_hours[0] == h)
        col = C.ACCENT if sel else C.PANEL2
        fill_rect(screen, col, (bx, y-5, 46, 24), radius=4)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, (bx, y-5, 46, 24), 1, radius=4)
        text_at(screen, '%sh' % h, FNT_TINY, C.WHITE if sel else C.TEXT2, bx+23, y+7, 'mc')
        _menu_buttons_extra.append(('graph:%s'%h, C.ACCENT, (bx, y-5, 46, 24)))

    y += 44
    text_at(screen, 'Display mapping', FNT_SMALL, C.TEXT2, 14, y)
    y += 26
    text_at(screen, 'Temperature from', FNT_TINY, C.MUTED, 20, y)
    t_src = S.SOURCE_MAP.get('temperature','bmp280')
    for j, src in enumerate(['bmp280','scd41']):
        bx = 160 + j*86
        sel = (t_src == src)
        rect = (bx, y-6, 78, 26)
        fill_rect(screen, C.ACCENT if sel else C.PANEL2, rect, radius=4)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=4)
        text_at(screen, src.upper(), FNT_TINY, C.WHITE if sel else C.TEXT2, bx+39, y+7, 'mc')
        _menu_source_buttons.append((src, rect))

    y += 36
    text_at(screen, 'Cursor', FNT_TINY, C.MUTED, 20, y)
    text_at(screen, 'visible / pointer shown', FNT_TINY, C.GREEN, 160, y)


def _draw_menu_sensors():
    y = 72
    text_at(screen, 'Sensor technical status', FNT_SMALL, C.TEXT2, 14, y)
    y += 24
    text_at(screen, 'Name', FNT_TINY, C.MUTED, 16, y)
    text_at(screen, 'Addr', FNT_TINY, C.MUTED, 86, y)
    text_at(screen, 'Status', FNT_TINY, C.MUTED, 150, y)
    text_at(screen, 'Last read', FNT_TINY, C.MUTED, 226, y)
    text_at(screen, 'Error', FNT_TINY, C.MUTED, 310, y)
    y += 17
    for key in ['bmp280','scd41','sgp41','sps30']:
        info = S.REGISTRY[key]
        col = C.GREEN if info.online else C.RED
        lu = datetime.fromtimestamp(info.last_read).strftime('%H:%M:%S') if info.last_read else '-'
        err = (info.error_msg or '')[:22]
        fill_rect(screen, C.PANEL2, (8, y-3, C.W-16, 22), radius=4)
        text_at(screen, info.name, FNT_TINY, col, 16, y)
        text_at(screen, info.addr, FNT_TINY, C.TEXT2, 86, y)
        text_at(screen, 'OK' if info.online else 'OFF', FNT_TINY, col, 150, y)
        text_at(screen, lu, FNT_TINY, C.MUTED, 226, y)
        text_at(screen, err, FNT_TINY, C.YELLOW if err else C.MUTED, 310, y)
        y += 26

    _menu_buttons_extra.append(_small_button('Scan I2C', (14, 228, 96, 32), C.CYAN))
    _menu_buttons_extra.append(_small_button('Restart SCD41', (120, 228, 122, 32), C.YELLOW))
    _menu_buttons_extra.append(_small_button('Restart SPS30', (252, 228, 122, 32), C.YELLOW))
    _menu_buttons_extra.append(_small_button('Purge DB', (384, 228, 82, 32), C.RED))

    # Raw diagnostic readout — helps tell apart "sensor not reacting" (code bug)
    # from "air is genuinely clean / stable" (no bug, just low variance).
    with data_lock:
        d = latest.copy()
    sraw_voc = d.get('sraw_voc')
    sraw_nox = d.get('sraw_nox')
    voc_idx  = d.get('voc_index')
    nox_idx  = d.get('nox_index')
    sgp_state = d.get('sgp41_state')
    sgp_algo  = d.get('sgp41_algo')
    pm_str = "  ".join(
        f"{lbl}={d.get(k):.2f}" if d.get(k) is not None else f"{lbl}=-"
        for lbl, k in [('PM1',  'pm1_0'), ('PM2.5','pm2_5'),
                       ('PM4',  'pm4_0'), ('PM10', 'pm10')]
    )
    diag1 = f"SGP41 raw: SRAW_VOC={sraw_voc}  SRAW_NOX={sraw_nox}  ->  idx VOC={voc_idx} NOx={nox_idx}  {sgp_state or ''}/{sgp_algo or ''}"
    diag2 = f"SPS30 raw: {pm_str}"
    text_at(screen, diag1, FNT_TINY, C.CYAN,   14, 250)
    text_at(screen, diag2, FNT_TINY, C.CYAN,   14, 262)

    text_at(screen, 'Tip: if graph freezes touch, press ESC/Back and use Touch -> Calibrate.', FNT_TINY, C.MUTED, 14, 282)


def _draw_menu_time():
    y = 72
    text_at(screen, 'Time source', FNT_SMALL, C.TEXT2, 14, y)
    y += 30
    for j, mode in enumerate(['network','manual']):
        bx = 24 + j*122
        sel = (_time_mode[0] == mode)
        fill_rect(screen, C.ACCENT if sel else C.PANEL2, (bx, y-8, 112, 28), radius=5)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, (bx, y-8, 112, 28), 1, radius=5)
        mark = '✓ ' if sel else '□ '
        text_at(screen, mark + mode.upper(), FNT_TINY, C.WHITE if sel else C.TEXT2, bx+56, y+6, 'mc')
        _menu_buttons_extra.append(('time:'+mode, C.ACCENT, (bx, y-8, 112, 28)))

    y += 40
    text_at(screen, 'Manual date/time', FNT_SMALL, C.TEXT2, 14, y)
    y += 26

    # v7: compact 2-row layout. Old x positions overlapped on 480x320
    # because each field used 90 px value + two 28 px buttons.
    fields = [
        ('year', _manual_y, 2020, 2099, 18,  y),
        ('month',_manual_mo,1,12,   172, y),
        ('day',  _manual_d, 1,31,   326, y),
        ('hour', _manual_h, 0,23,   18,  y+48),
        ('min',  _manual_m, 0,59,   172, y+48),
    ]
    value_w, btn_w, gap = 74, 24, 3
    for name, ref, lo, hi, x, yy in fields:
        text_at(screen, name, FNT_TINY, C.MUTED, x, yy-15)
        fill_rect(screen, C.PANEL2, (x, yy, value_w, 27), radius=5)
        text_at(screen, str(ref[0]).zfill(2) if name!='year' else str(ref[0]), FNT_MED, C.TEXT, x+value_w//2, yy+14, 'mc')
        minus_rect = (x+value_w+gap, yy, btn_w, 27)
        plus_rect  = (x+value_w+gap+btn_w+gap, yy, btn_w, 27)
        _menu_buttons_extra.append((name+'-', C.ORANGE, minus_rect))
        _menu_buttons_extra.append((name+'+', C.GREEN, plus_rect))
        _small_button('-', minus_rect, C.ORANGE)
        _small_button('+', plus_rect, C.GREEN)

    text_at(screen, 'Network mode uses Raspberry Pi / NTP. Manual mode disables NTP.', FNT_TINY, C.MUTED, 18, 231)
    _menu_buttons_extra.append(_small_button('Apply manual time', (282, 250, 178, 30), C.GREEN))


def _draw_menu_touch():
    y = 72
    text_at(screen, 'Touchscreen', FNT_SMALL, C.TEXT2, 14, y)
    y += 28
    text_at(screen, 'Cursor is visible in v6. App does not hide it anymore.', FNT_TINY, C.GREEN, 18, y)
    y += 24
    text_at(screen, 'Calibration opens external xinput_calibrator.', FNT_TINY, C.TEXT2, 18, y)
    y += 18
    text_at(screen, 'After calibration reboot Raspberry Pi.', FNT_TINY, C.MUTED, 18, y)

    _menu_buttons_extra.append(_small_button('Calibrate touch', (22, 146, 150, 36), C.CYAN))
    _menu_buttons_extra.append(_small_button('Open terminal', (188, 146, 130, 36), C.YELLOW))
    _menu_buttons_extra.append(_small_button('Test touch dots', (334, 146, 124, 36), C.ACCENT))

    text_at(screen, 'Manual command:', FNT_TINY, C.MUTED, 18, 210)
    text_at(screen, 'DISPLAY=:0.0 xinput_calibrator', FNT_TINY, C.TEXT2, 18, 228)
    text_at(screen, 'Config: /etc/X11/xorg.conf.d/99-calibration.conf', FNT_TINY, C.TEXT2, 18, 246)


def _apply_manual_time():
    import subprocess
    cmd = 'sudo timedatectl set-ntp false; sudo date -s "%04d-%02d-%02d %02d:%02d:00"' % (
        _manual_y[0], _manual_mo[0], _manual_d[0], _manual_h[0], _manual_m[0])
    try:
        subprocess.call(['/bin/bash','-lc', cmd])
        _menu_msg[0] = 'Manual time applied'
    except Exception as e:
        _menu_msg[0] = 'Time error: ' + str(e)[:24]

def _set_time_mode(mode):
    import subprocess
    _time_mode[0] = mode
    try:
        if mode == 'network':
            subprocess.call(['/bin/bash','-lc','sudo timedatectl set-ntp true'])
            _menu_msg[0] = 'Network time enabled'
        else:
            subprocess.call(['/bin/bash','-lc','sudo timedatectl set-ntp false'])
            _menu_msg[0] = 'Manual time mode'
    except Exception as e:
        _menu_msg[0] = 'NTP error: ' + str(e)[:24]

def _launch_touch_calibration():
    import subprocess, os
    _menu_msg[0] = 'Launching calibrator...'
    script = os.path.join(os.path.dirname(__file__), 'touch_calibrate.sh')
    try:
        subprocess.Popen(['/bin/bash', script])
        pygame.event.post(pygame.event.Event(pygame.QUIT, {}))
    except Exception as e:
        _menu_msg[0] = 'Calib error: ' + str(e)[:24]

def menu_hit(pos, buttons):
    global state, chart_key
    # Back
    if pygame.Rect(2,2,58,24).collidepoint(pos):
        state = State.MAIN; return

    # Tabs
    for item in buttons:
        if item[0] == '__tab__':
            for key, rect in item[1]:
                if rect.collidepoint(pos):
                    _menu_tab[0] = key
                    db.set_setting('menu_tab', key)
                    return

    # Source mapping buttons
    for src, rect in _menu_source_buttons:
        if pygame.Rect(rect).collidepoint(pos):
            S.SOURCE_MAP['temperature'] = src
            _menu_msg[0] = 'Temperature <- ' + src.upper()
            return

    for label, col, rect in buttons:
        if label == '__tab__':
            continue
        if not pygame.Rect(rect).collidepoint(pos):
            continue

        if label == 'Save':
            db.set_setting('i2c_bus',     str(_menu_bus[0]))
            db.set_setting('poll_sec',    str(_menu_poll[0]))
            db.set_setting('graph_hours', str(_menu_hours[0]))
            db.set_setting('temp_source', S.SOURCE_MAP.get('temperature','bmp280'))
            db.set_setting('time_mode',   _time_mode[0])
            db.set_setting('manual_hour', str(_manual_h[0]))
            db.set_setting('manual_min',  str(_manual_m[0]))
            db.set_setting('manual_day',  str(_manual_d[0]))
            db.set_setting('manual_month',str(_manual_mo[0]))
            db.set_setting('manual_year', str(_manual_y[0]))
            _menu_msg[0] = 'Saved'
        elif label == 'Re-init':
            def _do():
                _menu_msg[0] = 'Re-init all...'
                S.init_all(bus_num=_menu_bus[0])
                _menu_msg[0] = 'Done'
            threading.Thread(target=_do, daemon=True).start()
        elif label == 'bus-': _menu_bus[0] = max(0, _menu_bus[0]-1)
        elif label == 'bus+': _menu_bus[0] = min(9, _menu_bus[0]+1)
        elif label == 'poll-': _menu_poll[0] = max(1, _menu_poll[0]-1)
        elif label == 'poll+': _menu_poll[0] = min(60, _menu_poll[0]+1)
        elif label.startswith('graph:'):
            _menu_hours[0] = int(label.split(':')[1])
        elif label == 'Scan I2C':
            scan_result.clear(); state = State.I2CSCAN
        elif label == 'Restart SCD41':
            def _do_scd():
                _menu_msg[0] = 'Restarting SCD41...'
                try:
                    S.REGISTRY['scd41'].online = False
                    ok = S.restart_scd41('manual menu')
                    _menu_msg[0] = 'SCD41 OK' if ok else 'SCD41 still OFF'
                except Exception as e:
                    _menu_msg[0] = 'SCD err: ' + str(e)[:20]
            threading.Thread(target=_do_scd, daemon=True).start()
        elif label == 'Restart SPS30':
            def _do_sps():
                _menu_msg[0] = 'Restarting SPS30...'
                try:
                    S.REGISTRY['sps30'].online = False
                    ok = S.restart_sps30(_menu_bus[0])
                    _menu_msg[0] = 'SPS30 OK' if ok else 'SPS30 OFF'
                except Exception as e:
                    _menu_msg[0] = 'SPS err: ' + str(e)[:20]
            threading.Thread(target=_do_sps, daemon=True).start()
        elif label == 'Purge DB':
            db.purge(7); _menu_msg[0] = 'DB purged'
        elif label.startswith('time:'):
            _set_time_mode(label.split(':')[1])
        elif label in ['year-','year+','month-','month+','day-','day+','hour-','hour+','min-','min+']:
            fields = {'year':(_manual_y,2020,2099),'month':(_manual_mo,1,12),'day':(_manual_d,1,31),'hour':(_manual_h,0,23),'min':(_manual_m,0,59)}
            name = label[:-1]; op = label[-1]
            ref, lo, hi = fields[name]
            ref[0] = max(lo, min(hi, ref[0] + (1 if op=='+' else -1)))
        elif label == 'Apply manual time':
            threading.Thread(target=_apply_manual_time, daemon=True).start()
        elif label == 'Calibrate touch':
            _launch_touch_calibration()
        elif label == 'Open terminal':
            import subprocess
            subprocess.Popen(['/bin/bash','-lc','lxterminal || x-terminal-emulator || xterm'])
        elif label == 'Test touch dots':
            _menu_msg[0] = 'Touch test: use cursor/touch and watch pointer'
        return


# ══════════════════════════════════════════════════════════════════════════════
#  I2C SCAN screen
# ══════════════════════════════════════════════════════════════════════════════

KNOWN_ADDRS = {
    0x76:'BMP280/BME280/BMP390', 0x77:'BMP280/BME280/BMP390', 0x46:'BMP581', 0x47:'BMP581', 0x62:'SCD41', 0x38:'AHT10/AHT20',
    0x59:'SGP41',  0x69:'SPS30',  0x3C:'OLED',
    0x48:'ADS1115',0x68:'MPU6050/DS3231',
}

def draw_i2cscan():
    screen.fill(C.BG)
    fill_rect(screen, C.PANEL, (0,0,C.W,C.H))
    text_at(screen, f'I2C Bus {_menu_bus[0]} Scan', FNT_BIG, C.CYAN, C.W//2, 8,'tc')
    fill_rect(screen, C.PANEL2, (2,2,56,22), radius=4)
    text_at(screen, '← Back', FNT_SMALL, C.TEXT2, 30,12,'mc')

    if not scan_result:
        text_at(screen, 'Scanning…', FNT_BIG, C.YELLOW, C.W//2, C.H//2,'mc')
    elif scan_result == [(-1, 'error')]:
        text_at(screen, 'I2C bus error', FNT_BIG, C.RED, C.W//2, C.H//2,'mc')
    else:
        y = 36
        text_at(screen, f'Found {len(scan_result)} device(s):', FNT_MED, C.TEXT, 16, y)
        y += 22
        for addr, desc in scan_result:
            col = C.GREEN if desc != '?' else C.MUTED
            text_at(screen, f"  0x{addr:02X}  {desc}", FNT_MED, col, 24, y)
            y += 20
        if not scan_result:
            text_at(screen, '  No devices found', FNT_MED, C.RED, 24, y)

    pygame.display.update()


# ══════════════════════════════════════════════════════════════════════════════
#  Sensor data callback + history
# ══════════════════════════════════════════════════════════════════════════════

def on_data(data: dict):
    global latest
    with data_lock:
        latest = data.copy()
    for k, v in data.items():
        if k in history and v is not None:
            history[k].append(v)
    if not args.nodb:
        try: db.insert(data)
        except: pass
    # Signal main loop to redraw
    try:
        pygame.event.post(pygame.event.Event(pygame.USEREVENT, {}))
    except: pass


# ══════════════════════════════════════════════════════════════════════════════
#  Main loop
# ══════════════════════════════════════════════════════════════════════════════

def run_init():
    global state, init_status
    init_status = []
    draw_init()

    def _init_thread():
        def _progress(key):
            init_status.append((key, '…'))
            pygame.event.post(pygame.event.Event(pygame.USEREVENT, {}))

        results = S.init_all(
            bus_num=args.bus if args.bus is not None else int(db.get_setting('i2c_bus','1')),
            on_progress=_progress)

        # Update status entries
        new = []
        for key, ok in results.items():
            new.append((key, 'OK' if ok else ('—' if key in S.OPTIONAL else 'FAIL')))
        init_status.clear()
        init_status.extend(new)
        pygame.event.post(pygame.event.Event(pygame.USEREVENT, {}))
        time.sleep(1.5)
        state_holder[0] = State.MAIN

    state_holder = [None]
    t = threading.Thread(target=_init_thread, daemon=True)
    t.start()

    # Wait until init done
    while state_holder[0] is None:
        for ev in pygame.event.get():
            if ev.type == pygame.QUIT: sys.exit(0)
            if ev.type == pygame.USEREVENT: draw_init()
        clock_fps.tick(10)
    return state_holder[0]


def main():
    global state, chart_key, scan_result

    # Init screen
    state = run_init()

    # Start sensor polling
    poll_interval = int(db.get_setting('poll_sec', str(C.POLL_INTERVAL)))
    poller = S.Poller(interval=poll_interval)
    poller.set_callback(on_data)
    poller.start()
    # Фоновий інтернет-модуль (перевірка з'єднання + Open-Meteo). Безпечно офлайн.
    try:
        net.start(lambda: (float(db.get_setting('lat', '48.14')), float(db.get_setting('lon', '11.68'))))
    except Exception:
        pass
    # v39: яскравість/розклад екрана + BLE/хмара (remote_api, необов'язково)
    try:
        _start_integrations()
    except Exception:
        pass

    # NOTE: no extra direct S.read_all() call here. The Poller's _run() loop
    # already performs an immediate first read as soon as the thread starts
    # (see sensors.py Poller._run — it reads, sleeps, repeats). Calling
    # read_all() again right here used to fire a second full 4-sensor sweep
    # at almost the exact same instant as the Poller's own first sweep. Both
    # were lock-protected so they never truly overlapped, but the second
    # sweep would start the moment the first one released the lock — i.e.
    # back-to-back with zero gap, on a 10kHz bus that needs settle time
    # between full sweeps. This produced the SGP41 "Remote I/O error" that
    # was 100% reproducible inside the running app but never reproduced in
    # any standalone test, because no standalone test was doing two
    # consecutive full sweeps with zero gap.

    _menu_buttons = []

    _last_state   = None
    _last_data_ts = 0.0
    _needs_redraw = True
    _last_clock_sec = -1
    _FINGERDOWN   = getattr(pygame, 'FINGERDOWN', None)
    _FINGERUP     = getattr(pygame, 'FINGERUP', None)
    _FINGERMOTION = getattr(pygame, 'FINGERMOTION', None)
    _touch_start  = None
    _swallow_up   = False

    while True:
        _dirty = False
        if _tick_display():
            _dirty = True

        for ev in pygame.event.get():
            if ev.type == QUIT:
                poller.stop(); pygame.quit(); sys.exit(0)

            if ev.type == pygame.USEREVENT:
                _dirty = True   # sensor data or scan result arrived

            if ev.type == KEYDOWN:
                if ev.key == K_ESCAPE:
                    if state in (State.CHART, State.MENU, State.I2CSCAN, State.GRAPHSEL, State.DATA, State.ABOUT):
                        state = State.MAIN
                    else:
                        poller.stop(); pygame.quit(); sys.exit(0)
                if ev.key == K_m: state = State.MENU
                if ev.key == K_q:
                    poller.stop(); pygame.quit(); sys.exit(0)
                _dirty = True

            if ev.type == MOUSEBUTTONDOWN or (_FINGERDOWN and ev.type == _FINGERDOWN):
                # v39: дотик по вимкненому екрану лише будить його
                if _display_touch():
                    _touch_start = None; _swallow_up = True; _dirty = True
                    continue
                _ui_last_touch[0] = time.time()
                if _FINGERDOWN and ev.type == _FINGERDOWN:
                    pos = (int(ev.x * C.W), int(ev.y * C.H))
                else:
                    pos = ev.pos

                if _kbd['active']:
                    _kbd_hit(pos); _dirty = True
                elif state == State.EDITOR:
                    _editor_down(pos); _dirty = True
                elif state == State.MAIN and _lp_is_open():
                    # v46: відкрите вікно налаштувань елемента
                    _lp_hit(pos); _touch_start = None; _swallow_up = True
                    if globals().get('_PF', {}).get('want_menu'):
                        _PF['want_menu'] = False
                        _menu_tab[0] = 'photo'; state = State.MENU
                elif state == State.MAIN:
                    # На головному екрані рішення приймаємо на відпусканні (UP),
                    # щоб розрізнити тап, свайп-вправо (панель) і свайп-вліво (режим).
                    _touch_start = (pos, time.time())
                    _lp_down(pos, 'f' if (_FINGERDOWN and ev.type == _FINGERDOWN) else 'm')

                elif state == State.CHART:
                    if pygame.Rect(2,2,180,74).collidepoint(pos):
                        state = State.MAIN

                elif state == State.GRAPHSEL:
                    hit = graph_select_hit(pos)
                    if hit == '__back__':
                        state = State.MAIN
                    elif hit:
                        chart_key = hit
                        state = State.CHART

                elif state in (State.DATA, State.ABOUT):
                    if pygame.Rect(2,2,180,74).collidepoint(pos):
                        state = State.MAIN
                    elif state == State.ABOUT:
                        _about_hit(pos)

                elif state == State.MENU:
                    menu_hit(pos, _menu_buttons)
                    poller.interval = _menu_poll[0]

                elif state == State.I2CSCAN:
                    if pygame.Rect(2,2,180,74).collidepoint(pos):
                        state = State.MENU
                _dirty = True

            if (_FINGERMOTION and ev.type == _FINGERMOTION) or ev.type == MOUSEMOTION:
                if state == State.MAIN and _touch_start is not None:
                    if _FINGERMOTION and ev.type == _FINGERMOTION:
                        _lp_motion((int(ev.x * C.W), int(ev.y * C.H)), 'f')
                    else:
                        _lp_motion(ev.pos, 'm')
                if state == State.EDITOR and not _kbd['active']:
                    if _FINGERMOTION and ev.type == _FINGERMOTION:
                        _mp = (int(ev.x * C.W), int(ev.y * C.H))
                    else:
                        _mp = ev.pos
                    if _editor_motion(_mp):
                        _dirty = True

            if ev.type == MOUSEBUTTONUP or (_FINGERUP and ev.type == _FINGERUP):
                if _swallow_up:
                    _swallow_up = False
                    continue
                if _FINGERUP and ev.type == _FINGERUP:
                    up_pos = (int(ev.x * C.W), int(ev.y * C.H))
                else:
                    up_pos = ev.pos
                if state == State.EDITOR and not _kbd['active']:
                    _editor_up(up_pos); _dirty = True
                elif state == State.MAIN and _touch_start is not None:
                    (sx, sy), _st = _touch_start
                    _touch_start = None
                    _lp_cancel()
                    dx = up_pos[0] - sx
                    dy = up_pos[1] - sy
                    SW = 70
                    if (time.time() - _st >= LONG_PRESS_SEC and abs(dx) <= SW and abs(dy) <= SW
                            and _lp_open_at(up_pos)):
                        # v6.51: довге натискання, розпізнане на відпусканні (надійно на будь-якому тачі)
                        _dirty = True
                    elif abs(dx) > SW and abs(dx) > abs(dy):
                        # свайп → перелистування дизайнів. Бокова панель НЕ виїжджає.
                        _astro_detail[0] = None
                        _page_screen(1 if dx < 0 else -1)
                        _slideshow_last[0] = time.time()   # не зсовуємо авто одразу після ручного
                        if _ui_shown[0] and _auto_hide_enabled():
                            _ui_shown[0] = False
                        _dirty = True
                    else:
                        # тап біля лівого краю — показати/сховати панель; інакше картка/меню
                        if sx < 40 and not _panel_item_at(up_pos):
                            if _ui_shown[0] and _auto_hide_enabled():
                                _ui_shown[0] = False
                            else:
                                _reveal_ui()
                        else:
                            # відкритий оверлей деталей планети — тап закриває
                            if _astro_detail[0]:
                                _astro_detail[0] = None
                            else:
                                # тап-регіони grid-екрана (оновити бурі / планета)
                                _grid_hit = None
                                for act, rect in list(GUI.HITS):
                                    if rect.collidepoint(up_pos):
                                        _grid_hit = act; break
                                if _grid_hit == 'astro_refresh':
                                    _astro_do_refresh()
                                elif _grid_hit and _grid_hit.startswith('planet:'):
                                    _astro_detail[0] = _grid_hit.split(':', 1)[1]
                                elif _grid_hit and _grid_hit.startswith('photo:'):
                                    _photo_tap(_grid_hit)   # v6.62 фоторамка
                                else:
                                    if _ui_shown[0] or not _auto_hide_enabled():
                                        _reveal_ui()
                                    for key, rect in clickable_rects().items():
                                        if rect.collidepoint(up_pos):
                                            if key == '__bt__':
                                                _menu_tab[0] = 'bt'; state = State.MENU
                                            elif key == '__pair__':
                                                _pair_open(); state = State.MENU     # v6.90 швидке підключення
                                            elif key == '__photo__':
                                                _pf_toggle_frame(); state = State.MAIN   # v6.63
                                            elif key == '__menu__' or key == '__hburger__':
                                                state = State.MENU
                                            elif key == '__exit__':
                                                poller.stop(); pygame.quit(); sys.exit(0)
                                            elif key == '__main__':
                                                if _pf_active():
                                                    _pf_toggle_frame()   # v6.63: «Головна» з фоторамки
                                                state = State.MAIN
                                            elif key == '__graphs__':
                                                state = State.GRAPHSEL
                                            elif key == '__data__':
                                                state = State.DATA
                                            elif key == '__about__':
                                                state = State.ABOUT
                                            else:
                                                chart_key = key.split('#')[0]
                                                state = State.CHART
                                            break
                        _dirty = True

        # v46: довге утримання на елементі головного екрана → вікно налаштувань
        if state == State.MAIN and _touch_start is not None and _lp_due():
            _touch_start = None; _swallow_up = True; _dirty = True
        if state != State.MAIN and _lp_is_open():
            _lp_close()

        # Redraw if state changed
        if state != _last_state:
            _dirty = True
            if state == State.MAIN:
                _reveal_ui()        # повертаючись на головний, завжди показуємо панель
            if state == State.ABOUT:
                _about_scroll[0] = 0
                _ota_auto_check_on_open()
            if state != State.MENU:
                _dropdown[0] = None
            if state != State.MAIN:
                _astro_detail[0] = None
                _THEMES['open'] = False         # v7.33
            _last_state = state

        # Автоприховування бокової панелі / напису після N секунд без дотиків
        if state == State.MAIN:
            _prev_shown = _ui_shown[0]
            _tick_autohide()
            if _ui_shown[0] != _prev_shown:
                _dirty = True

        # Автопрокрутка слайдів
        if state == State.MAIN:
            if _tick_slideshow():
                _dirty = True

        # Redraw main if new data arrived
        with data_lock:
            ts = latest.get('ts', 0)
        if ts != _last_data_ts:
            _last_data_ts = ts
            if state == State.MAIN:
                _dirty = True

        # Clock seconds tick every second. Sensor polling interval stays unchanged.
        now_sec = int(time.time())
        if now_sec != _last_clock_sec:
            _last_clock_sec = now_sec
            if state in (State.MAIN, State.DATA):
                _dirty = True
            if state == State.ABOUT and _ota['busy']:
                _dirty = True

        if _dirty or _needs_redraw:
            _needs_redraw = False

            if state == State.MAIN:
                _draw_current_screen()

            elif state == State.CHART and chart_key:
                draw_chart(chart_key)

            elif state == State.MENU:
                _menu_buttons = draw_menu()

            elif state == State.GRAPHSEL:
                draw_graph_select()

            elif state == State.DATA:
                draw_data_screen()

            elif state == State.ABOUT:
                draw_about_screen()

            elif state == State.EDITOR:
                draw_editor()

            elif state == State.I2CSCAN:
                if not scan_result:
                    def _scan():
                        found = S.scan_i2c_bus(_menu_bus[0])
                        scan_result.clear()
                        if not found:
                            pass
                        elif found == [(-1,'error')]:
                            scan_result.append((-1, 'error'))
                        else:
                            for a in found:
                                scan_result.append((a, KNOWN_ADDRS.get(a, '?')))
                        pygame.event.post(pygame.event.Event(pygame.USEREVENT, {}))
                    threading.Thread(target=_scan, daemon=True).start()
                draw_i2cscan()

        clock_fps.tick(C.FPS)



# ══════════════════════════════════════════════════════════════════════════════
#  v11 — 7" landscape UI override (graphics only; I2C/sensor logic untouched)
# ══════════════════════════════════════════════════════════════════════════════

# Larger fonts for 1280×720 landscape touch display
FNT_TINY   = _font(16)
FNT_SMALL  = _font(20)
FNT_MED    = _font(24)
FNT_BIG    = _font(34, bold=True)
FNT_HUGE   = _font(54, bold=True)
FNT_CLOCK  = _font(86, bold=True)
FNT_CLOCK_S= _font(36, bold=True)
FNT_TITLE  = _font(30, bold=True)

MAIN_RECTS = {}

def _v11_card(rect, title=None, border=None):
    x,y,w,h = rect
    fill_rect(screen, C.PANEL, rect, radius=14)
    stroke_rect(screen, border or C.BORDER, rect, 1, radius=14)
    # subtle top highlight
    pygame.draw.line(screen, (32, 45, 66), (x+12, y+1), (x+w-12, y+1), 1)
    if title:
        text_at(screen, title, FNT_SMALL, C.TEXT2, x+20, y+16, 'tl')

def _v11_status_text(value, key=None):
    if value is None:
        return '—', C.MUTED
    try:
        v = float(value)
    except Exception:
        return '—', C.MUTED
    if key == 'co2':
        if v <= 800: return 'Добре', C.GREEN
        if v <= 1200: return 'Провітрити', C.YELLOW
        return 'Погано', C.RED
    if key == 'voc_index':                      # v6.86: index 100 = звичайний рівень (Sensirion)
        if v <= 150: return 'Добре', C.GREEN
        if v <= 250: return 'Помірно', C.YELLOW
        return 'Погано', C.RED
    if key == 'nox_index':
        if v <= 100: return 'Добре', C.GREEN
        if v <= 200: return 'Помірно', C.YELLOW
        return 'Погано', C.RED
    return '', C.GREEN

def _v11_fmt(v, digits=1):
    if v is None: return '—'
    try:
        return f'{float(v):.{digits}f}' if digits else f'{float(v):.0f}'
    except Exception:
        return str(v)

def _v11_trend(key):
    vals = [float(v) for v in list(history.get(key, []))[-30:] if v is not None]
    if len(vals) < 3:
        return '', C.MUTED
    d = vals[-1] - vals[0]
    if abs(d) < 0.05:
        return '→ стабільно', C.MUTED
    arrow = '↑' if d > 0 else '↓'
    col = C.GREEN if d > 0 else C.BLUE
    if key == 'pressure':
        unit = 'hPa'
    elif key == 'humidity':
        unit = '%'
    elif key == 'temperature':
        unit = '°C'
    elif key == 'co2':
        unit = 'ppm'
    else:
        unit = 'idx'
    return f'{arrow} {abs(d):.1f} {unit}', col

def _v11_hist(rect, key, col, max_val=None, baseline=True, n=36):
    x,y,w,h = rect
    vals = [float(v) for v in list(history.get(key, []))[-n:] if v is not None]
    if not vals:
        vals = [0]
    if max_val is None:
        max_val = max(max(vals)*1.15, 1)
    if baseline:
        pygame.draw.line(screen, (35,45,60), (x, y+h), (x+w, y+h), 1)
    count = max(1, min(n, len(vals)))
    gap = 3 if w > 180 else 2
    bw = max(3, (w - gap*(count-1)) // count)
    start = x + max(0, (w - (bw*count + gap*(count-1)))//2)
    for i, v in enumerate(vals[-count:]):
        frac = max(0, min(1, v / max_val))
        bh = max(2, int(h * frac))
        bx = start + i*(bw+gap)
        by = y + h - bh
        pygame.draw.rect(screen, col, (bx, by, bw, bh), border_radius=2)

def _v11_line(rect, key, col, max_val=None, n=80):
    x,y,w,h = rect
    vals = [float(v) for v in list(history.get(key, []))[-n:] if v is not None]
    if len(vals) < 2:
        return
    mn, mx = min(vals), max(vals)
    if max_val is not None:
        mn = 0; mx = max_val
    if abs(mx-mn) < 1e-6:
        mx = mn + 1
    pts=[]
    for i,v in enumerate(vals):
        px = x + int(i/(len(vals)-1)*w)
        py = y + h - int((v-mn)/(mx-mn)*h)
        pts.append((px,py))
    pygame.draw.lines(screen, col, False, pts, 3)

def _v11_metric_card(rect, title, key, unit, color, digits=0, max_val=None):
    val = latest.get(key)
    _v11_card(rect, title, color)
    x,y,w,h = rect
    text_at(screen, _v11_fmt(val, digits), FNT_HUGE, C.WHITE, x+38, y+54, 'tl')
    text_at(screen, unit, FNT_MED, C.TEXT2, x+w-28, y+78, 'tr')
    status, scol = _v11_status_text(val, key)
    if status:
        text_at(screen, status, FNT_MED, scol, x+w-28, y+56, 'tr')
    trend, tcol = _v11_trend(key)
    if trend:
        text_at(screen, trend, FNT_SMALL, tcol, x+w-28, y+104, 'tr')
    _v11_hist((x+24, y+h-82, w-48, 52), key, color, max_val=max_val, n=34)

def _v11_pressure_card(rect):
    val = latest.get('pressure')
    _v11_card(rect, 'Тиск', C.PURPLE)
    x,y,w,h = rect
    text_at(screen, _v11_fmt(val,1), FNT_HUGE, C.WHITE, x+42, y+52, 'tl')
    text_at(screen, 'hPa', FNT_MED, C.TEXT2, x+w-30, y+78, 'tr')
    # barometer semicircle 960..1060 hPa
    cx, cy = x + w//2, y + h - 56
    r = min(w//2-42, 78)
    for a in range(200, 341, 5):
        rad=math.radians(a)
        p1=(cx+int(math.cos(rad)*r), cy+int(math.sin(rad)*r))
        p2=(cx+int(math.cos(rad)*(r-14)), cy+int(math.sin(rad)*(r-14)))
        pygame.draw.line(screen, C.PURPLE if a<275 else C.BLUE, p1, p2, 2)
    try:
        frac = max(0, min(1, (float(val)-960)/100))
    except Exception:
        frac = 0.5
    ang = math.radians(200 + frac*140)
    end=(cx+int(math.cos(ang)*(r-24)), cy+int(math.sin(ang)*(r-24)))
    pygame.draw.line(screen, C.WHITE, (cx,cy), end, 5)
    pygame.draw.circle(screen, C.WHITE, (cx,cy), 8)
    trend, tcol = _v11_trend('pressure')
    text_at(screen, trend or '→ стабільно', FNT_MED, tcol, x+32, y+h-36, 'tl')
    text_at(screen, 'за 1 год', FNT_SMALL, C.MUTED, x+w-30, y+h-34, 'tr')

def _v11_clock_card(rect):
    _v11_card(rect, None, C.BORDER)
    x,y,w,h = rect
    now = datetime.now()
    text_at(screen, now.strftime('%H:%M'), FNT_CLOCK, C.WHITE, x+38, y+38, 'tl')
    text_at(screen, now.strftime('%S'), FNT_CLOCK_S, C.TEXT2, x+w-60, y+90, 'tr')
    days = ['Понеділок','Вівторок','Середа','Четвер','П’ятниця','Субота','Неділя']
    text_at(screen, f"{days[now.weekday()]}, {now.strftime('%d.%m.%Y')}", FNT_MED, C.MUTED, x+w//2, y+h-42, 'tc')

def _v11_env_card(rect):
    _v11_card(rect, None, C.BORDER)
    x,y,w,h = rect
    thirds = [x, x+w//3, x+2*w//3]
    items = [('Температура','temperature','°C',C.CYAN,1), ('Вологість','humidity','%',C.BLUE,1)]
    for i,(lab,key,unit,col,dig) in enumerate(items):
        xx = thirds[i]
        text_at(screen, lab, FNT_SMALL, C.TEXT2, xx+28, y+20, 'tl')
        text_at(screen, _v11_fmt(latest.get(key),dig), FNT_HUGE, C.WHITE, xx+28, y+54, 'tl')
        text_at(screen, unit, FNT_MED, C.TEXT2, xx+170, y+78, 'tl')
        trend,tcol=_v11_trend(key)
        text_at(screen, trend, FNT_SMALL, tcol, xx+28, y+112, 'tl')
        _v11_line((xx+28, y+h-52, w//3-56, 30), key, col, n=40)
        if i < 1:
            pygame.draw.line(screen, C.BORDER, (x+w//3, y+18), (x+w//3, y+h-18), 1)
    pygame.draw.line(screen, C.BORDER, (x+2*w//3, y+18), (x+2*w//3, y+h-18), 1)
    _v11_pressure_card((x+2*w//3+1, y, w//3-1, h))

def _v11_pm_card(rect):
    _v11_card(rect, 'Частинки (µg/m³)', C.BORDER)
    x,y,w,h = rect
    keys=[('PM1.0','pm1_0',C.GREEN,100),('PM2.5','pm2_5',C.GREEN,150),('PM4.0','pm4_0',C.YELLOW,200),('PM10','pm10',C.ORANGE,300)]
    colw=(w-40)//4
    for i,(lab,key,col,maxv) in enumerate(keys):
        xx=x+20+i*colw
        text_at(screen, lab, FNT_SMALL, C.TEXT2, xx+colw//2, y+58, 'tc')
        text_at(screen, _v11_fmt(latest.get(key),0), FNT_BIG, C.WHITE, xx+colw//2, y+90, 'tc')
        _v11_hist((xx+10, y+128, colw-20, 60), key, col, max_val=maxv, n=18)
        if i:
            pygame.draw.line(screen, C.BORDER, (xx, y+48), (xx, y+h-30), 1)

def _v11_big_graph(rect, key='co2'):
    _v11_card(rect, 'Графік CO₂ (ppm)', C.BORDER)
    x,y,w,h=rect
    plot=(x+46,y+70,w-76,h-104)
    px,py,pw,ph=plot
    for i in range(4):
        lab = str(int(maxv*i/3))
        yy=py+ph-int(i/3*ph)
        pygame.draw.line(screen, (35,45,60), (px,yy), (px+pw,yy), 1)
        text_at(screen, lab, FNT_TINY, C.TEXT2, px-10, yy, 'mr')
    _v11_hist((px, py, pw, ph), key, (25,120,55), max_val=2000, baseline=False, n=80)
    _v11_line((px, py, pw, ph), key, C.GREEN, max_val=2000, n=80)
    text_at(screen, '1 год', FNT_SMALL, C.WHITE, x+w-250, y+24, 'mc')
    text_at(screen, '6 год', FNT_SMALL, C.TEXT2, x+w-170, y+24, 'mc')
    text_at(screen, '24 год', FNT_SMALL, C.TEXT2, x+w-85, y+24, 'mc')

def clickable_rects() -> dict:
    return MAIN_RECTS.copy()

def draw_main():
    global MAIN_RECTS
    screen.fill(C.BG)
    MAIN_RECTS = {}

    # Sidebar
    fill_rect(screen, (6,15,27), (0,0,C.LEFT_W,C.H), radius=0)
    pygame.draw.line(screen, C.BORDER, (C.LEFT_W,0), (C.LEFT_W,C.H), 1)
    text_at(screen, '≋ AIRSTATION', FNT_TITLE, C.WHITE, 28, 30, 'tl')

    nav=[('⌂','Головна'),('▥','Графіки'),('▦','Дані'),('⚙','Налаштування'),('ⓘ','Про пристрій')]
    y=92
    for i,(ico,lab) in enumerate(nav):
        active=i==0
        rect=(14,y,194,54)
        fill_rect(screen, (10,55,96) if active else (6,15,27), rect, radius=12)
        if active: stroke_rect(screen, C.ACCENT, rect, 1, radius=12)
        text_at(screen, ico, FNT_BIG, C.BLUE if active else C.TEXT2, 36, y+27, 'mc')
        text_at(screen, lab, FNT_MED, C.BLUE if active else C.TEXT2, 74, y+27, 'ml')
        if lab=='Налаштування': MAIN_RECTS['__menu__']=pygame.Rect(rect)
        y+=70

    exit_rect=pygame.Rect(20, C.H-132, 180, 54)
    fill_rect(screen, (35,10,12), exit_rect, radius=12)
    stroke_rect(screen, C.RED, exit_rect, 2, radius=12)
    text_at(screen, '↪  Вийти', FNT_MED, C.RED, exit_rect.centerx, exit_rect.centery, 'mc')
    MAIN_RECTS['__exit__']=exit_rect
    now=datetime.now()
    text_at(screen, now.strftime('%H:%M:%S'), FNT_SMALL, C.TEXT2, 40, C.H-48, 'tl')
    text_at(screen, now.strftime('%d.%m.%Y'), FNT_SMALL, C.TEXT2, 40, C.H-24, 'tl')

    # Header / online
    rx=C.LEFT_W+24
    text_at(screen, 'ГОЛОВНА', FNT_TITLE, C.WHITE, rx, 22, 'tl')
    ok_any = any(S.REGISTRY[k].online for k in ['bmp280','scd41','sgp41','sps30'])
    pygame.draw.circle(screen, C.GREEN if ok_any else C.RED, (C.W-164, 36), 7)
    text_at(screen, 'Онлайн' if ok_any else 'Офлайн', FNT_MED, C.GREEN if ok_any else C.RED, C.W-148, 36, 'ml')
    text_at(screen, '☰', FNT_BIG, C.WHITE, C.W-42, 32, 'mc')

    # Layout cards
    env=(rx,70,690,165); clockr=(rx+705,70,331,165)
    _v11_env_card(env); _v11_clock_card(clockr)

    y2=250; cardw=(C.W-rx-24-24)//3; gap=12
    co2r=(rx,y2,cardw,180); vocr=(rx+cardw+gap,y2,cardw,180); noxr=(rx+2*(cardw+gap),y2,cardw,180)
    _v11_metric_card(co2r,'CO₂','co2','ppm',C.GREEN,0,2000)
    _v11_metric_card(vocr,'VOC Index','voc_index','idx',C.PURPLE,0,500)
    _v11_metric_card(noxr,'NOx Index','nox_index','idx',C.ORANGE,0,500)
    MAIN_RECTS['co2']=pygame.Rect(co2r); MAIN_RECTS['voc_index']=pygame.Rect(vocr); MAIN_RECTS['nox_index']=pygame.Rect(noxr)

    bottom_y=448
    pmr=(rx,bottom_y,430,230); gr=(rx+445,bottom_y,C.W-(rx+445)-24,230)
    _v11_pm_card(pmr); _v11_big_graph(gr,'co2')
    for k in ['pm1_0','pm2_5','pm4_0','pm10']:
        MAIN_RECTS[k]=pygame.Rect(pmr)

    pygame.display.update()



# ══════════════════════════════════════════════════════════════════════════════
#  v12 — compact 7" landscape UI override, no I2C/sensor logic changes
# ══════════════════════════════════════════════════════════════════════════════

# v15: більші шрифти — на реальній 7" 1280×720 панелі 12–16 px нечитабельні.
FNT_TINY   = _font(16)
FNT_SMALL  = _font(21)
FNT_MED    = _font(24)
FNT_BIG    = _font(32, bold=True)
FNT_HUGE   = _font(50, bold=True)
FNT_CLOCK  = _font(76, bold=True)
FNT_CLOCK_S= _font(34, bold=True)
FNT_TITLE  = _font(30, bold=True)

# мова інтерфейсу з налаштувань
i18n.set_lang(db.get_setting('lang', 'uk'))

MAIN_RECTS = {}

# Пороги зон для міні-графіків: (норма, підвищено).
#   value <= норма      → базовий колір каналу (зелений/фіолетовий/…)
#   value <= підвищено  → жовтий
#   value >  підвищено  → червоний
_ZONE_THRESHOLDS = {
    'co2':       (800, 1200),
    'voc_index': (150, 250),       # v6.86: 100 = звичайний рівень, до 150 — норма
    'nox_index': (100, 200),
    'pm1_0':     (10, 20),
    'pm2_5':     (15, 25),
    'pm4_0':     (30, 55),
    'pm10':      (45, 75),
}

def _zone_col(key, v, base):
    """Колір стовпчика залежно від того, чи значення в нормі."""
    th = _ZONE_THRESHOLDS.get(key)
    if th is None or v is None:
        return base
    good, warn = th
    if v <= good: return base
    if v <= warn: return C.YELLOW
    return C.RED


def _v12_card(rect, title=None, border=None):
    x,y,w,h = rect
    fill_rect(screen, C.PANEL, rect, radius=10)
    stroke_rect(screen, border or C.BORDER, rect, 1, radius=10)
    if title:
        text_at(screen, title, FNT_SMALL, C.TEXT2, x+14, y+10, 'tl')

def _v12_fmt(v, digits=1):
    if v is None: return '—'
    try: return f'{float(v):.{digits}f}' if digits else f'{float(v):.0f}'
    except Exception: return str(v)

def _v12_status(value, key=None):
    if value is None: return '—', C.MUTED
    try: v = float(value)
    except Exception: return '—', C.MUTED
    if key == 'co2':
        if v <= 800: return T('status_good'), C.GREEN
        if v <= 1200: return T('status_vent'), C.YELLOW
        return T('status_bad'), C.RED
    if key in ('voc_index','nox_index'):
        good, warn = _ZONE_THRESHOLDS[key]
        if v <= good: return T('status_good'), C.GREEN
        if v <= warn: return T('status_mod'), C.YELLOW
        return T('status_bad'), C.RED
    if key in ('pm1_0','pm2_5','pm4_0','pm10'):
        good, warn = _ZONE_THRESHOLDS[key]
        if v <= good: return T('status_good'), C.GREEN
        if v <= warn: return T('status_mod'), C.YELLOW
        return T('status_bad'), C.RED
    return '', C.GREEN

def _v12_trend(key):
    vals = [float(v) for v in list(history.get(key, []))[-30:] if v is not None]
    if len(vals) < 3: return '', C.MUTED
    d = vals[-1] - vals[0]
    if abs(d) < 0.05: return T('stable'), C.MUTED
    unit = {'pressure':'hPa','humidity':'%','temperature':'°C','co2':'ppm'}.get(key,'idx')
    return f"{'↑' if d>0 else '↓'} {abs(d):.1f} {unit}", (C.GREEN if d>0 else C.BLUE)

def _v12_hist(rect, key, col, max_val=None, n=30):
    x,y,w,h = rect
    vals = [float(v) for v in list(history.get(key, []))[-n:] if v is not None]
    if not vals: vals = [0]
    if max_val is None: max_val = max(max(vals)*1.15, 1)
    count = max(1, min(n, len(vals)))
    gap = 3 if w > 180 else 2
    bw = max(3, (w-gap*(count-1))//count)
    start = x + max(0, (w-(bw*count+gap*(count-1)))//2)
    pygame.draw.line(screen, (35,45,60), (x,y+h), (x+w,y+h), 1)
    for i,v in enumerate(vals[-count:]):
        bh = max(2, int(h*max(0,min(1,v/max_val))))
        pygame.draw.rect(screen, col, (start+i*(bw+gap), y+h-bh, bw, bh), border_radius=2)

def _v12_line(rect, key, col, max_val=None, n=50):
    x,y,w,h = rect
    vals = [float(v) for v in list(history.get(key, []))[-n:] if v is not None]
    if len(vals) < 2: return
    mn, mx = (0, max_val) if max_val else (min(vals), max(vals))
    if abs(mx-mn) < 1e-6: mx = mn+1
    pts=[]
    for i,v in enumerate(vals):
        pts.append((x+int(i/(len(vals)-1)*w), y+h-int((v-mn)/(mx-mn)*h)))
    pygame.draw.lines(screen, col, False, pts, 2)

def _v12_env_card(rect):
    _v12_card(rect, None, C.BORDER)
    x,y,w,h = rect
    colw=w//3
    for i,(lab,key,unit,col,dig) in enumerate([
        ('Температура','temperature','°C',C.CYAN,1),
        ('Вологість','humidity','%',C.BLUE,1),
    ]):
        xx=x+i*colw
        text_at(screen, lab, FNT_SMALL, C.TEXT2, xx+16, y+12, 'tl')
        text_at(screen, _v12_fmt(latest.get(key),dig), FNT_HUGE, C.WHITE, xx+16, y+44, 'tl')
        text_at(screen, unit, FNT_SMALL, C.TEXT2, xx+135, y+62, 'tl')
        tr,tc=_v12_trend(key)
        text_at(screen, tr, FNT_TINY, tc, xx+16, y+96, 'tl')
        _v12_line((xx+16,y+h-42,colw-32,24), key, col, n=40)
        pygame.draw.line(screen, C.BORDER, (x+colw*(i+1), y+12), (x+colw*(i+1), y+h-12), 1)
    _v12_pressure((x+2*colw+1,y,colw-1,h))

def _v12_pressure(rect):
    x,y,w,h=rect
    val=latest.get('pressure')
    text_at(screen, 'Тиск', FNT_SMALL, C.TEXT2, x+16, y+12, 'tl')
    text_at(screen, _v12_fmt(val,1), FNT_BIG, C.WHITE, x+16, y+42, 'tl')
    text_at(screen, 'hPa', FNT_TINY, C.TEXT2, x+w-16, y+52, 'tr')
    cx,cy=x+w//2,y+h-48; r=min(w//2-24,62)
    for a in range(200,341,7):
        rad=math.radians(a)
        p1=(cx+int(math.cos(rad)*r),cy+int(math.sin(rad)*r))
        p2=(cx+int(math.cos(rad)*(r-10)),cy+int(math.sin(rad)*(r-10)))
        pygame.draw.line(screen, C.PURPLE if a<275 else C.BLUE, p1,p2,2)
    try: frac=max(0,min(1,(float(val)-960)/100))
    except Exception: frac=.5
    ang=math.radians(200+frac*140)
    end=(cx+int(math.cos(ang)*(r-18)),cy+int(math.sin(ang)*(r-18)))
    pygame.draw.line(screen,C.WHITE,(cx,cy),end,4)
    pygame.draw.circle(screen,C.WHITE,(cx,cy),6)
    tr,tc=_v12_trend('pressure')
    text_at(screen, tr or T('stable'), FNT_TINY, tc, x+16, y+h-24, 'tl')

def _v12_clock(rect):
    _v12_card(rect, None, C.BORDER)
    x,y,w,h=rect; now=datetime.now()
    text_at(screen, now.strftime('%H:%M'), FNT_CLOCK, C.WHITE, x+26, y+30, 'tl')
    text_at(screen, now.strftime('%S'), FNT_CLOCK_S, C.TEXT2, x+w-28, y+82, 'tr')
    days=['Понеділок','Вівторок','Середа','Четвер','П’ятниця','Субота','Неділя']
    text_at(screen, f"{days[now.weekday()]}, {now.strftime('%d.%m.%Y')}", FNT_SMALL, C.MUTED, x+w//2, y+h-32, 'tc')

def _v12_metric(rect,title,key,unit,color,max_val):
    val=latest.get(key)
    _v12_card(rect,title,color)
    x,y,w,h=rect
    text_at(screen,_v12_fmt(val,0),FNT_HUGE,C.WHITE,x+24,y+48,'tl')
    text_at(screen,unit,FNT_SMALL,C.TEXT2,x+w-20,y+68,'tr')
    st,sc=_v12_status(val,key)
    text_at(screen,st,FNT_SMALL,sc,x+w-20,y+42,'tr')
    tr,tc=_v12_trend(key)
    if tr: text_at(screen,tr,FNT_TINY,tc,x+w-20,y+92,'tr')
    # Зонні кольори + насічки порогів; шкала прив'язана до порога норми.
    _v14_bars((x+20,y+h-62,w-40,44),key,color,max_val=None,n=28,min_visible=2)

def _v12_pm(rect):
    _v12_card(rect,'Частинки (µg/m³)',C.BORDER)
    x,y,w,h=rect
    keys=[('PM1.0','pm1_0',C.GREEN,80),('PM2.5','pm2_5',C.GREEN,100),('PM4.0','pm4_0',C.YELLOW,150),('PM10','pm10',C.ORANGE,200)]
    colw=(w-28)//4
    for i,(lab,key,col,maxv) in enumerate(keys):
        xx=x+14+i*colw
        text_at(screen,lab,FNT_TINY,C.TEXT2,xx+colw//2,y+48,'tc')
        text_at(screen,_v12_fmt(latest.get(key),0),FNT_BIG,C.WHITE,xx+colw//2,y+75,'tc')
        _v12_hist((xx+10,y+120,colw-20,48),key,col,max_val=maxv,n=14)
        if i: pygame.draw.line(screen,C.BORDER,(xx,y+40),(xx,y+h-20),1)

def _v12_graph(rect,key='co2'):
    meta = {
        'co2': ('Графік CO₂ (ppm)', 2000, C.GREEN),
        'voc_index': ('Графік VOC Index', 500, C.PURPLE),
        'nox_index': ('Графік NOx Index', 500, C.ORANGE),
        'pm2_5': ('Графік PM2.5 (µg/m³)', 150, C.GREEN),
        'pm10': ('Графік PM10 (µg/m³)', 300, C.ORANGE),
    }
    title, maxv, col = meta.get(key, meta['co2'])
    _v12_card(rect,title,C.BORDER)
    x,y,w,h=rect; px,py,pw,ph=x+44,y+58,w-68,h-84
    for i in range(4):
        lab = str(int(maxv*i/3))
        yy=py+ph-int(i/3*ph)
        pygame.draw.line(screen,(35,45,60),(px,yy),(px+pw,yy),1)
        text_at(screen,lab,FNT_TINY,C.TEXT2,px-8,yy,'mr')
    _v12_hist((px,py,pw,ph),key,col,max_val=maxv,n=70)
    _v12_line((px,py,pw,ph),key,col,max_val=maxv,n=70)
    text_at(screen,'1 год   6 год   24 год',FNT_SMALL,C.TEXT2,x+w-180,y+20,'mc')

def clickable_rects() -> dict:
    return MAIN_RECTS.copy()

def draw_main():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS={}
    left=210
    fill_rect(screen,(6,15,27),(0,0,left,C.H),radius=0)
    pygame.draw.line(screen,C.BORDER,(left,0),(left,C.H),1)
    text_at(screen,'≋ AIRSTATION',FNT_TITLE,C.WHITE,24,28,'tl')
    nav=[('__main__','⌂','Головна'),('__graphs__','▥','Графіки'),('__data__','▦','Дані'),('__menu__','⚙','Налаштування'),('__about__','ⓘ','Про пристрій')]
    y=88
    for i,(key,ico,lab) in enumerate(nav):
        rect=pygame.Rect(12,y,186,48)
        active=(key=='__main__')
        fill_rect(screen,(10,55,96) if active else (6,15,27),rect,radius=10)
        if active: stroke_rect(screen,C.ACCENT,rect,1,radius=10)
        text_at(screen,ico,FNT_MED,C.BLUE if active else C.TEXT2,34,y+24,'mc')
        text_at(screen,lab,FNT_SMALL,C.BLUE if active else C.TEXT2,66,y+24,'ml')
        MAIN_RECTS[key]=rect
        y+=62
    exit_rect=pygame.Rect(18,C.H-120,170,48)
    fill_rect(screen,(35,10,12),exit_rect,radius=10); stroke_rect(screen,C.RED,exit_rect,2,radius=10)
    text_at(screen,'↪  Вийти',FNT_SMALL,C.RED,exit_rect.centerx,exit_rect.centery,'mc')
    MAIN_RECTS['__exit__']=exit_rect
    now=datetime.now()
    text_at(screen,now.strftime('%H:%M:%S'),FNT_TINY,C.TEXT2,36,C.H-46,'tl')
    text_at(screen,now.strftime('%d.%m.%Y'),FNT_TINY,C.TEXT2,36,C.H-24,'tl')

    rx=left+18; rw=C.W-rx-18
    text_at(screen,'ГОЛОВНА',FNT_TITLE,C.WHITE,rx,20,'tl')
    ok_any=any(S.REGISTRY[k].online for k in ['bmp280','scd41','sgp41','sps30'])
    pygame.draw.circle(screen,C.GREEN if ok_any else C.RED,(C.W-120,34),6)
    text_at(screen,'Онлайн' if ok_any else 'Офлайн',FNT_SMALL,C.GREEN if ok_any else C.RED,C.W-108,34,'ml')
    text_at(screen,'☰',FNT_BIG,C.WHITE,C.W-28,32,'mc')

    env=(rx,64,680,132); clockr=(rx+694,64,rw-694,132)
    _v12_env_card(env); _v12_clock(clockr)

    y2=210; gap=12; cardw=(rw-2*gap)//3
    r1=(rx,y2,cardw,156); r2=(rx+cardw+gap,y2,cardw,156); r3=(rx+2*(cardw+gap),y2,cardw,156)
    _v12_metric(r1,'CO₂','co2','ppm',C.GREEN,2000)
    _v12_metric(r2,'VOC Index','voc_index','idx',C.PURPLE,500)
    _v12_metric(r3,'NOx Index','nox_index','idx',C.ORANGE,500)
    MAIN_RECTS['co2']=pygame.Rect(r1); MAIN_RECTS['voc_index']=pygame.Rect(r2); MAIN_RECTS['nox_index']=pygame.Rect(r3)

    bottom=384; pmw=430
    pmr=(rx,bottom,pmw,C.H-bottom-28); gr=(rx+pmw+14,bottom,rw-pmw-14,C.H-bottom-28)
    _v12_pm(pmr); _v12_graph(gr, db.get_setting('main_graph','co2'))
    for k in ['pm1_0','pm2_5','pm4_0','pm10']:
        MAIN_RECTS[k]=pygame.Rect(pmr)
    pygame.display.update()


# ══════════════════════════════════════════════════════════════════════════════
#  v13 — settings/data/about/graph selector + cleaner barometer
#  Graphics/control UI only. Sensor/I2C polling code is unchanged.
# ══════════════════════════════════════════════════════════════════════════════

GRAPH_CHOICES = [
    ('co2', 'CO₂', 'ppm', C.GREEN),
    ('voc_index', 'VOC Index', 'idx', C.PURPLE),
    ('nox_index', 'NOx Index', 'idx', C.ORANGE),
    ('pm2_5', 'PM2.5', 'µg/m³', C.GREEN),
    ('pm10', 'PM10', 'µg/m³', C.ORANGE),
]

_graph_buttons = []
_menu_buttons_v13 = []

def _screen_header(title, subtitle=''):
    screen.fill(C.BG)
    fill_rect(screen, (6,15,27), (0,0,C.W,C.H), radius=0)
    fill_rect(screen, (12,22,38), (18,18,110,42), radius=10)
    stroke_rect(screen, C.BORDER, (18,18,110,42), 1, radius=10)
    text_at(screen, '← Назад', FNT_SMALL, C.TEXT2, 73, 39, 'mc')
    text_at(screen, title, FNT_TITLE, C.WHITE, 150, 20, 'tl')
    if subtitle:
        text_at(screen, subtitle, FNT_SMALL, C.MUTED, 150, 52, 'tl')

def _v12_pressure(rect):
    # Override v12: keep value away from the dial so numbers never overlap the scale.
    x,y,w,h=rect
    val=latest.get('pressure')
    text_at(screen, 'Тиск', FNT_SMALL, C.TEXT2, x+16, y+12, 'tl')
    text_at(screen, _v12_fmt(val,1), FNT_BIG, C.WHITE, x+16, y+34, 'tl')
    text_at(screen, 'hPa', FNT_TINY, C.TEXT2, x+128, y+48, 'tl')
    tr,tc=_v12_trend('pressure')
    text_at(screen, tr or T('stable'), FNT_TINY, tc, x+16, y+h-24, 'tl')

    cx,cy=x+w-76,y+h-46
    r=min(52, max(34, w//4))
    for a in range(205,336,8):
        rad=math.radians(a)
        p1=(cx+int(math.cos(rad)*r),cy+int(math.sin(rad)*r))
        p2=(cx+int(math.cos(rad)*(r-9)),cy+int(math.sin(rad)*(r-9)))
        pygame.draw.line(screen, C.PURPLE if a<270 else C.BLUE, p1,p2,2)
    try: frac=max(0,min(1,(float(val)-960)/100))
    except Exception: frac=.5
    ang=math.radians(205+frac*130)
    end=(cx+int(math.cos(ang)*(r-16)),cy+int(math.sin(ang)*(r-16)))
    pygame.draw.line(screen,C.WHITE,(cx,cy),end,4)
    pygame.draw.circle(screen,C.WHITE,(cx,cy),5)

def graph_select_hit(pos):
    for key, rect in _graph_buttons:
        if rect.collidepoint(pos):
            return key
    if pygame.Rect(18,18,110,42).collidepoint(pos):
        return '__back__'
    return None

def draw_graph_select():
    global _graph_buttons
    _graph_buttons=[]
    _screen_header('ГРАФІКИ', 'Вибери, який графік побудувати')
    x0,y0=150,105; gap=18; bw=330; bh=150
    for i,(key,label,unit,col) in enumerate(GRAPH_CHOICES):
        x=x0+(i%3)*(bw+gap); y=y0+(i//3)*(bh+gap)
        rect=pygame.Rect(x,y,bw,bh)
        _graph_buttons.append((key,rect))
        _v12_card(rect, label, col)
        text_at(screen, _v12_fmt(latest.get(key),0), FNT_HUGE, C.WHITE, x+24, y+48, 'tl')
        text_at(screen, unit, FNT_SMALL, C.TEXT2, x+bw-24, y+68, 'tr')
        _v12_hist((x+22,y+96,bw-44,36), key, col, max_val={'co2':2000,'voc_index':500,'nox_index':500,'pm2_5':150,'pm10':300}.get(key,500), n=28)
    text_at(screen, 'Натисни картку — відкриється повний графік.', FNT_SMALL, C.MUTED, 150, C.H-46, 'tl')
    pygame.display.update()

def draw_data_screen():
    _screen_header('ДАНІ', 'Поточні сирі значення з датчиків і статус підключення')
    now=datetime.now()
    text_at(screen, 'Останнє оновлення: ' + now.strftime('%H:%M:%S'), FNT_SMALL, C.TEXT2, C.W-40, 32, 'tr')
    cards=[
        ('BMP280 / барометр', [('Температура BMP', 'temp_bmp', '°C'), ('Тиск', 'pressure', 'hPa')], C.PURPLE),
        ('SCD41 / CO₂', [('CO₂', 'co2', 'ppm'), ('Температура SCD', 'temp_scd', '°C'), ('Вологість SCD', 'hum_scd', '%')], C.GREEN),
        ('SGP41 / гази', [('VOC Index', 'voc_index', 'idx'), ('NOx Index', 'nox_index', 'idx')], C.ORANGE),
        ('SPS30 / частинки', [('PM1.0', 'pm1_0', 'µg/m³'), ('PM2.5', 'pm2_5', 'µg/m³'), ('PM4.0', 'pm4_0', 'µg/m³'), ('PM10', 'pm10', 'µg/m³')], C.CYAN),
    ]
    x0,y0=150,95; bw=520; bh=240; gap=22
    for i,(title,rows,col) in enumerate(cards):
        x=x0+(i%2)*(bw+gap); y=y0+(i//2)*(bh+gap)
        _v12_card((x,y,bw,bh), title, col)
        online_key=['bmp280','scd41','sgp41','sps30'][i]
        ok=S.REGISTRY[online_key].online
        pygame.draw.circle(screen, C.GREEN if ok else C.RED, (x+bw-32,y+24), 7)
        text_at(screen, 'OK' if ok else 'OFF', FNT_TINY, C.GREEN if ok else C.RED, x+bw-46, y+42, 'tr')
        yy=y+62
        for lab,key,unit in rows:
            text_at(screen, lab, FNT_SMALL, C.TEXT2, x+24, yy, 'tl')
            text_at(screen, _v12_fmt(latest.get(key),1 if key in ['temp_bmp','temp_scd','hum_scd','pressure'] else 0), FNT_BIG, C.WHITE, x+300, yy-8, 'tl')
            text_at(screen, unit, FNT_SMALL, C.MUTED, x+bw-24, yy, 'tr')
            yy+=42
    pygame.display.update()

def draw_about_screen():
    _screen_header('ПРО ПРИСТРІЙ', 'Сенсори, показники та коротка довідка')
    x,y=150,95
    lines = [
        ('Сенсори', C.CYAN),
        ('Барометр BMP280 / BME280 / BMP388 / BMP390 / BMP581: температура та тиск.', C.TEXT2),
        ('SCD41: справжній CO₂, температура, вологість.', C.TEXT2),
        ('SGP41: VOC Index та NOx Index. Це індекси Sensirion, не ppb.', C.TEXT2),
        ('SPS30: частинки PM1.0, PM2.5, PM4.0, PM10 у µg/m³.', C.TEXT2),
        ('', C.TEXT2),
        ('Що показує головний екран', C.CYAN),
        ('CO₂: вентиляція/люди в кімнаті. >800 ppm — бажано провітрити.', C.TEXT2),
        ('VOC Index: леткі органічні сполуки — запахи, хімія, аерозолі, кухня.', C.TEXT2),
        ('NOx Index: оксиди азоту — газова плита, вулиця, вихлопи, дим.', C.TEXT2),
        ('PM2.5/PM10: пил та дрібні частинки.', C.TEXT2),
        ('Барометр: стрілка + тренд показує, куди змінився тиск за останній час.', C.TEXT2),
        ('', C.TEXT2),
        ('Прибрано', C.ORANGE),
        ('eCO₂, AQI, IAQ не показуються, бо це розраховані/умовні індекси.', C.TEXT2),
        ('На екрані залишені прямі показники з реальних сенсорів.', C.TEXT2),
    ]
    for txt,col in lines:
        if txt=='':
            y+=16; continue
        text_at(screen, txt, FNT_MED if col in (C.CYAN,C.ORANGE) else FNT_SMALL, col, x, y, 'tl')
        y+=34 if col in (C.CYAN,C.ORANGE) else 28
    pygame.display.update()

def draw_menu():
    global _menu_buttons_v13
    _menu_buttons_v13=[]
    _screen_header('НАЛАШТУВАННЯ', 'Опитування сенсорів окремо, годинник тікає щосекунди')
    x,y=150,100
    _v12_card((x,y,500,150), 'Інтервал опитування сенсорів', C.ACCENT)
    text_at(screen, f'{_menu_poll[0]} сек', FNT_HUGE, C.WHITE, x+30, y+58, 'tl')
    for label,rx in [('poll-',x+260),('poll+',x+370)]:
        rect=pygame.Rect(rx,y+62,84,42); _menu_buttons_v13.append((label, rect))
        fill_rect(screen, C.ORANGE if label.endswith('-') else C.GREEN, rect, radius=10)
        text_at(screen, '−' if label.endswith('-') else '+', FNT_BIG, C.WHITE, rect.centerx, rect.centery, 'mc')

    _v12_card((690,y,440,150), 'I²C', C.CYAN)
    text_at(screen, f'Bus: {_menu_bus[0]}', FNT_BIG, C.WHITE, 720, y+58, 'tl')
    for label,rx in [('bus-',850),('bus+',940),('Scan I2C',1030)]:
        rect=pygame.Rect(rx,y+62,80 if label!='Scan I2C' else 90,42); _menu_buttons_v13.append((label, rect))
        fill_rect(screen, C.PANEL2, rect, radius=10); stroke_rect(screen, C.CYAN, rect, 1, radius=10)
        text_at(screen, '−' if label=='bus-' else ('+' if label=='bus+' else 'Scan'), FNT_SMALL, C.TEXT2, rect.centerx, rect.centery, 'mc')

    y2=290
    _v12_card((x,y2,980,230), 'Графік на головному екрані', C.PURPLE)
    current=db.get_setting('main_graph','co2')
    bx=x+28; by=y2+70
    for key,label,unit,col in GRAPH_CHOICES:
        rect=pygame.Rect(bx,by,170,58); _menu_buttons_v13.append(('main_graph:'+key, rect))
        fill_rect(screen, (20,60,100) if key==current else C.PANEL2, rect, radius=10)
        stroke_rect(screen, col if key==current else C.BORDER, rect, 2 if key==current else 1, radius=10)
        text_at(screen, label, FNT_SMALL, C.WHITE if key==current else C.TEXT2, rect.centerx, by+15, 'tc')
        text_at(screen, unit, FNT_TINY, C.MUTED, rect.centerx, by+38, 'tc')
        bx+=186
    text_at(screen, 'Це не міняє опитування датчиків — тільки який великий графік видно на головному екрані.', FNT_SMALL, C.MUTED, x+28, y2+160, 'tl')

    save=pygame.Rect(C.W-190,C.H-78,150,46); _menu_buttons_v13.append(('Save', save))
    fill_rect(screen, C.GREEN, save, radius=10); text_at(screen,'Зберегти',FNT_SMALL,C.WHITE,save.centerx,save.centery,'mc')
    pygame.display.update()
    return _menu_buttons_v13

def menu_hit(pos, buttons):
    global state, scan_result
    for label, rect in _menu_buttons_v13:
        if not rect.collidepoint(pos):
            continue
        if label=='poll-':
            _menu_poll[0]=max(1,_menu_poll[0]-1); db.set_setting('poll_sec', str(_menu_poll[0]))
        elif label=='poll+':
            _menu_poll[0]=min(3600,_menu_poll[0]+1); db.set_setting('poll_sec', str(_menu_poll[0]))
        elif label=='bus-':
            _menu_bus[0]=max(0,_menu_bus[0]-1); db.set_setting('i2c_bus', str(_menu_bus[0]))
        elif label=='bus+':
            _menu_bus[0]=min(9,_menu_bus[0]+1); db.set_setting('i2c_bus', str(_menu_bus[0]))
        elif label=='Scan I2C':
            scan_result.clear(); state=State.I2CSCAN
        elif label.startswith('main_graph:'):
            db.set_setting('main_graph', label.split(':',1)[1])
        elif label=='Save':
            db.set_setting('poll_sec', str(_menu_poll[0])); db.set_setting('i2c_bus', str(_menu_bus[0])); state=State.MAIN
        break


# ══════════════════════════════════════════════════════════════════════════════
#  v14 — UI fixes requested for 7" 1280×720 landscape
#  Only drawing/menu behaviour changed. Sensor/I2C read logic is untouched.
# ══════════════════════════════════════════════════════════════════════════════

GRAPH_CHOICES = [
    ('co2', 'CO₂', 'ppm', C.GREEN),
    ('voc_index', 'VOC Index', 'idx', C.PURPLE),
    ('nox_index', 'NOx Index', 'idx', C.ORANGE),
    ('pm2_5', 'PM2.5', 'µg/m³', C.GREEN),
    ('pm10', 'PM10', 'µg/m³', C.ORANGE),
    ('temperature', 'Температура', '°C', C.CYAN),
    ('humidity', 'Вологість', '%', C.BLUE),
    ('pressure', 'Тиск', 'hPa', C.PURPLE),
]

_GRAPH_META = {
    'co2':         ('Графік: CO₂ (ppm)',          2000, C.GREEN, 0),
    'voc_index':   ('Графік: VOC Index (idx)',     500, C.PURPLE, 0),
    'nox_index':   ('Графік: NOx Index (idx)',     500, C.ORANGE, 0),
    'pm2_5':       ('Графік: PM2.5 (µg/m³)',       150, C.GREEN, 1),
    'pm10':        ('Графік: PM10 (µg/m³)',        300, C.ORANGE, 1),
    'temperature': ('Графік: температура (°C)',     None, C.CYAN, 1),
    'humidity':    ('Графік: вологість (%)',        100, C.BLUE, 1),
    'pressure':    ('Графік: тиск (hPa)',           None, C.PURPLE, 1),
}

_menu_buttons_v14 = []

# Compact Russian/Ukrainian labels for returned settings tabs. Old technical tabs are back.
TABS = [
    ('general', 'Головні'),
    ('display', 'Вигляд'),
    ('screens', 'Екрани'),
    ('boxes', 'Бокси'),
    ('calib', 'Калібр.'),
    ('sensors', 'Сенсори'),
    ('time', 'Час'),
]


def _hist_values(key, n=40):
    vals=[]
    try:
        for v in list(history.get(key, []))[-n:]:
            if v is not None:
                vals.append(float(v))
    except Exception:
        vals=[]
    if not vals:
        try:
            v = latest.get(key)
            if v is not None:
                vals=[float(v)]
        except Exception:
            pass
    return vals


def _trend_compact(key, digits=1):
    vals = _hist_values(key, 30)
    if len(vals) < 3:
        return '', C.MUTED
    d = vals[-1] - vals[0]
    eps = 0.05 if key != 'pressure' else 0.02
    if abs(d) < eps:
        return T('stable'), C.MUTED
    unit = {'pressure':'hPa','temperature':'°C','humidity':'%','co2':'ppm','voc_index':'idx','nox_index':'idx'}.get(key,'')
    arrow = '↑' if d > 0 else '↓'
    col = C.GREEN if d > 0 else C.BLUE
    return f'({arrow} {abs(d):.{digits}f} {unit})'.replace('  ', ' '), col


def _v14_bars(rect, key, col, max_val=None, n=30, min_visible=3, zones=True, notches=True):
    """Міні-гістограма, завжди прив'язана до низу прямокутника.
    zones=True  → колір кожного стовпчика залежить від зони значення
                  (норма → базовий колір, підвищено → жовтий, високо → червоний).
    notches=True → пунктирні насічки-лінії на рівнях порогів норми/підвищення,
                  щоб було видно, в якому діапазоні лежить величина."""
    x,y,w,h = rect
    vals = _hist_values(key, n)
    if not vals:
        vals=[0.0]
    th = _ZONE_THRESHOLDS.get(key)
    if max_val is None:
        vmax=max(vals) if vals else 1.0
        if th:
            # Шкала прив'язана до порога норми: лінія "норма" ≈ 62% висоти,
            # тож і чисте повітря (PM 1..3), і перевищення видно наочно.
            max_val=max(th[0]*1.6, vmax*1.25)
        elif key == 'temperature':
            max_val=max(max(vals)*1.05, 40)
        elif key == 'pressure':
            max_val=max(max(vals)*1.02, 1050)
        else:
            max_val=max(vmax*1.2, 1.0)
    max_val = max(float(max_val), 1.0)
    pygame.draw.line(screen, (45,55,70), (x, y+h), (x+w, y+h), 1)
    count=max(1,min(n,len(vals)))
    vals=vals[-count:]
    gap=3 if w>130 else 2
    bw=max(3,(w-gap*(count-1))//count)
    start=x+max(0,(w-(bw*count+gap*(count-1)))//2)
    for i,v in enumerate(vals):
        frac=max(0.0,min(1.0,float(v)/max_val))
        bh=int(h*frac)
        if v > 0:
            bh=max(min_visible,bh)
        bh=min(h,bh)
        bx=start+i*(bw+gap)
        by=y+h-bh
        bcol=_zone_col(key, v, col) if zones else col
        pygame.draw.rect(screen, bcol, (bx, by, bw, bh), border_radius=2)
    # Насічки порогів поверх стовпчиків: жовта — межа норми, червона — високий рівень.
    if notches and th:
        for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
            if 0 < lim < max_val:
                yy=y+h-int(h*float(lim)/max_val)
                dim=tuple(int(c*0.6) for c in lc)
                dx=0
                while dx < w-2:
                    pygame.draw.line(screen, dim, (x+dx, yy), (x+min(dx+4, w), yy), 1)
                    dx+=9
                pygame.draw.line(screen, lc, (x, yy), (x+4, yy), 2)
                pygame.draw.line(screen, lc, (x+w-4, yy), (x+w, yy), 2)
                if w >= 170:
                    text_at(screen, f'{lim:g}', FNT_TINY, dim, x+w-6, yy-2, 'br')


def _v14_line(rect, key, col, max_val=None, n=50):
    x,y,w,h=rect
    vals=_hist_values(key,n)
    if len(vals)<2:
        return
    if max_val is not None:
        mn, mx = 0.0, float(max_val)
    else:
        mn, mx = min(vals), max(vals)
        if key == 'pressure':
            pad=max(0.8,(mx-mn)*0.4)
            mn-=pad; mx+=pad
        elif key == 'temperature':
            pad=max(0.5,(mx-mn)*0.4)
            mn-=pad; mx+=pad
        elif key == 'humidity':
            pad=max(1.0,(mx-mn)*0.4)
            mn=max(0,mn-pad); mx=min(100,mx+pad)
    if abs(mx-mn)<1e-6:
        mx=mn+1
    pts=[]
    for i,v in enumerate(vals):
        pts.append((x+int(i/(len(vals)-1)*w), y+h-int((v-mn)/(mx-mn)*h)))
    pygame.draw.lines(screen, col, False, pts, 2)


def _v12_env_card(rect):
    _v12_card(rect, None, C.BORDER)
    x,y,w,h=rect
    colw=w//3
    for i,(lab,key,unit,col,dig) in enumerate([
        ('Температура','temperature','°C',C.CYAN,1),
        ('Вологість','humidity','%',C.BLUE,1),
    ]):
        xx=x+i*colw
        tr,tc=_trend_compact(key, 1)
        # trend in one line with label, top-right inside the small window
        text_at(screen, lab, FNT_SMALL, C.TEXT2, xx+14, y+12, 'tl')
        if tr:
            text_at(screen, tr, FNT_TINY, tc, xx+colw-14, y+15, 'tr')
        text_at(screen, _v12_fmt(latest.get(key),dig), FNT_HUGE, C.WHITE, xx+16, y+44, 'tl')
        text_at(screen, unit, FNT_SMALL, C.TEXT2, xx+136, y+62, 'tl')
        _v14_line((xx+16,y+h-42,colw-32,24), key, col, n=40)
        pygame.draw.line(screen, C.BORDER, (x+colw*(i+1), y+12), (x+colw*(i+1), y+h-12), 1)
    _v12_pressure((x+2*colw+1,y,colw-1,h))


def _v12_pressure(rect):
    # Bigger barometer scale; numeric pressure is below the dial to avoid overlap.
    x,y,w,h=rect
    val=latest.get('pressure')
    tr,tc=_trend_compact('pressure',1)
    text_at(screen, 'Тиск', FNT_SMALL, C.TEXT2, x+14, y+10, 'tl')
    if tr:
        text_at(screen, tr.replace('(', '').replace(')', ''), FNT_TINY, tc, x+w-14, y+13, 'tr')

    cx,cy=x+w//2,y+78
    r=min(w//2-18,70)
    # major/minor ticks 920..1040 hPa
    for p in range(920,1041,5):
        frac=(p-920)/120
        a=math.radians(200+frac*140)
        major=(p % 30 == 0)
        outer=(cx+int(math.cos(a)*r), cy+int(math.sin(a)*r))
        inner=(cx+int(math.cos(a)*(r-(14 if major else 8))), cy+int(math.sin(a)*(r-(14 if major else 8))))
        pygame.draw.line(screen, C.PURPLE if p<980 else C.BLUE, outer, inner, 2 if major else 1)
        if major:
            tx=cx+int(math.cos(a)*(r-28)); ty=cy+int(math.sin(a)*(r-28))
            text_at(screen, str(p), FNT_TINY, C.TEXT2, tx, ty, 'mc')
    try:
        frac=max(0,min(1,(float(val)-920)/120))
    except Exception:
        frac=.5
    ang=math.radians(200+frac*140)
    end=(cx+int(math.cos(ang)*(r-24)), cy+int(math.sin(ang)*(r-24)))
    pygame.draw.line(screen,C.WHITE,(cx,cy),end,4)
    pygame.draw.circle(screen,C.WHITE,(cx,cy),6)
    # small numeric line below scale
    text_at(screen, _v12_fmt(val,1), FNT_MED, C.WHITE, x+w//2-10, y+h-28, 'tr')
    text_at(screen, 'hPa', FNT_TINY, C.TEXT2, x+w//2-4, y+h-26, 'tl')


def _v12_pm(rect):
    _v12_card(rect,'Частинки (µg/m³)',C.BORDER)
    x,y,w,h=rect
    # 4 відтінки зеленого (світлий → темний); при перевищенні норми стовпчики
    # самі стають жовтими/червоними через зонні кольори у _v14_bars.
    keys=[('PM1.0','pm1_0',(110,231,183)),
          ('PM2.5','pm2_5',( 52,211,153)),
          ('PM4.0','pm4_0',( 16,185,129)),
          ('PM10','pm10', (  5,150,105))]
    colw=(w-28)//4
    for i,(lab,key,col) in enumerate(keys):
        xx=x+14+i*colw
        val=latest.get(key)
        text_at(screen,lab,FNT_TINY,C.TEXT2,xx+colw//2,y+38,'tc')
        # 1 decimal for PM: if the air is clean, 2.1/2.4 is more useful than four identical "2".
        text_at(screen,_v12_fmt(val,1),FNT_BIG,C.WHITE,xx+colw//2,y+64,'tc')
        # Графік прив'язаний до НИЗУ картки (над рядком статусу), а не завислий
        # посередині: верх на y+108, низ на y+h-44.
        chart_h=max(30, h-108-44)
        _v14_bars((xx+10,y+h-44-chart_h,colw-20,chart_h),key,col,max_val=None,n=16,min_visible=2)
        st,sc=_v12_status(val,key)
        if not st:
            st='Добре'; sc=C.GREEN
        text_at(screen,st,FNT_TINY,sc,xx+colw//2,y+h-22,'tc')
        if i:
            pygame.draw.line(screen,C.BORDER,(xx,y+36),(xx,y+h-28),1)


def _v12_graph(rect,key='co2'):
    title, maxv, col, digits = _GRAPH_META.get(key, _GRAPH_META['co2'])
    _v12_card(rect,title,C.BORDER)
    x,y,w,h=rect
    px,py,pw,ph=x+46,y+58,w-70,h-86
    vals=_hist_values(key,70)
    if maxv is None:
        if vals:
            mn,mx=min(vals),max(vals)
            pad=max((mx-mn)*0.15, 1.0 if key!='pressure' else 0.8)
            lo,hi=mn-pad,mx+pad
        else:
            lo,hi=(0,1)
    else:
        lo,hi=0,float(maxv)
    if abs(hi-lo)<1e-6: hi=lo+1
    for i in range(4):
        t=i/3
        yv=lo+(hi-lo)*t
        yy=py+ph-int(t*ph)
        pygame.draw.line(screen,(35,45,60),(px,yy),(px+pw,yy),1)
        text_at(screen,f'{yv:.0f}' if abs(yv)>=10 else f'{yv:.1f}',FNT_TINY,C.TEXT2,px-8,yy,'mr')
    # main graph: bars anchored to bottom plus line. For temperature/pressure only line is clearer.
    if key not in ('temperature','pressure','humidity'):
        _v14_bars((px,py,pw,ph),key,col,max_val=maxv,n=70,min_visible=2)
    _v14_line((px,py,pw,ph),key,col,max_val=maxv,n=70)
    text_at(screen,'1 год   6 год   24 год',FNT_SMALL,C.TEXT2,x+w-180,y+20,'mc')


def draw_chart(key: str):
    screen.fill(C.BG)
    title, default_max, col, digits = _GRAPH_META.get(key, (key, None, C.ACCENT, 1))
    hrs = float(db.get_setting('graph_hours', '24'))
    text_at(screen, f"{title} — {int(hrs)} год", FNT_BIG, col, C.W//2, 8, 'tc')
    fill_rect(screen, C.PANEL2, (2,2,70,34), radius=5)
    text_at(screen, '← Back', FNT_SMALL, C.TEXT2, 37, 19, 'mc')
    try:
        rows=db.query_cal(key, hrs)
    except Exception:
        rows=[]
    if not rows:
        rows=[(time.time()-(len(_hist_values(key,200))-i)*C.POLL_INTERVAL, v) for i,v in enumerate(_hist_values(key,200))]
    if len(rows)<2:
        text_at(screen,'Ще недостатньо даних',FNT_BIG,C.MUTED,C.W//2,C.H//2,'mc')
        pygame.display.update(); return
    cx,cy=58,54; cw,ch_=C.W-cx-22,C.H-cy-50
    vals=[float(v) for _,v in rows if v is not None]
    if default_max is None:
        mn,mx=min(vals),max(vals); pad=(mx-mn)*0.12 or (0.8 if key=='pressure' else 1.0); lo,hi=mn-pad,mx+pad
    else:
        lo,hi=0,float(default_max)
    if abs(hi-lo)<1e-6: hi=lo+1
    for i in range(5):
        t=i/4; yv=lo+(hi-lo)*t; yp=cy+ch_-int(ch_*t)
        pygame.draw.line(screen,C.BORDER,(cx,yp),(cx+cw,yp),1)
        text_at(screen,f'{yv:.0f}' if abs(yv)>=10 else f'{yv:.1f}',FNT_TINY,C.MUTED,cx-6,yp,'mr')
    pygame.draw.line(screen,C.BORDER,(cx,cy+ch_),(cx+cw,cy+ch_),1)
    pygame.draw.line(screen,C.BORDER,(cx,cy),(cx,cy+ch_),1)
    t0=rows[0][0]; t1=rows[-1][0]; dt=max(t1-t0,1)
    pts=[]
    for ts,v in rows:
        if v is None: continue
        px=cx+int((ts-t0)/dt*cw)
        py=cy+ch_-int(((float(v)-lo)/(hi-lo))*ch_)
        pts.append((px,py))
    if key not in ('temperature','pressure','humidity'):
        # full-screen histogram anchored to bottom
        bar_count=min(90,len(rows)); vals2=[float(v) for _,v in rows[-bar_count:] if v is not None]
        gap=2; bw=max(3,(cw-gap*(len(vals2)-1))//max(1,len(vals2)))
        start=cx+max(0,(cw-(bw*len(vals2)+gap*(len(vals2)-1)))//2)
        for i,v in enumerate(vals2):
            bh=max(2,int(ch_*max(0,min(1,(v-lo)/(hi-lo)))))
            bcol=tuple(max(0,int(c*0.55)) for c in _zone_col(key, v, col))
            pygame.draw.rect(screen, bcol, (start+i*(bw+gap), cy+ch_-bh, bw, bh), border_radius=2)
        # Насічки порогів норми/підвищення на повноекранному графіку
        th=_ZONE_THRESHOLDS.get(key)
        if th:
            for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
                if lo < lim < hi:
                    yy=cy+ch_-int(ch_*(lim-lo)/(hi-lo))
                    dim=tuple(int(c*0.6) for c in lc)
                    dx=0
                    while dx < cw-3:
                        pygame.draw.line(screen, dim, (cx+dx, yy), (cx+min(dx+6, cw), yy), 1)
                        dx+=13
                    text_at(screen, f'{lim:g}', FNT_TINY, lc, cx+cw-4, yy-2, 'br')
    if len(pts)>1:
        pygame.draw.lines(screen,col,False,pts,3)
    avg=sum(vals)/len(vals)
    text_at(screen,f"Min:{min(vals):.{digits}f}  Max:{max(vals):.{digits}f}  Avg:{avg:.{digits}f}  n={len(vals)}",FNT_TINY,C.TEXT2,C.W//2,C.H-14,'bc')
    try:
        text_at(screen,datetime.fromtimestamp(rows[0][0]).strftime('%H:%M'),FNT_TINY,C.MUTED,cx,cy+ch_+5,'tl')
        text_at(screen,datetime.fromtimestamp(rows[-1][0]).strftime('%H:%M'),FNT_TINY,C.MUTED,cx+cw,cy+ch_+5,'tr')
    except Exception:
        pass
    pygame.display.update()


def draw_graph_select():
    global _graph_buttons
    _graph_buttons=[]
    _screen_header('ГРАФІКИ', 'Вибери, який графік побудувати')
    x0,y0=150,95; gap=14; bw=250; bh=126
    for i,(key,label,unit,col) in enumerate(GRAPH_CHOICES):
        x=x0+(i%4)*(bw+gap); y=y0+(i//4)*(bh+gap)
        rect=pygame.Rect(x,y,bw,bh)
        _graph_buttons.append((key,rect))
        _v12_card(rect,label,col)
        digits=1 if key in ('temperature','humidity','pressure','pm2_5','pm10') else 0
        text_at(screen,_v12_fmt(latest.get(key),digits),FNT_BIG,C.WHITE,x+18,y+45,'tl')
        text_at(screen,unit,FNT_TINY,C.TEXT2,x+bw-18,y+62,'tr')
        if key in ('temperature','humidity','pressure'):
            _v14_line((x+18,y+88,bw-36,24),key,col,n=28)
        else:
            _v14_bars((x+18,y+86,bw-36,26),key,col,max_val=_GRAPH_META.get(key,('',None,col,0))[1],n=28)
    text_at(screen,'Натисни картку — відкриється повний графік.',FNT_SMALL,C.MUTED,150,C.H-40,'tl')
    pygame.display.update()


def draw_main():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS={}
    left=210
    fill_rect(screen,(6,15,27),(0,0,left,C.H),radius=0)
    pygame.draw.line(screen,C.BORDER,(left,0),(left,C.H),1)
    text_at(screen,'≋ AIRSTATION',FNT_TITLE,C.WHITE,24,28,'tl')
    nav=[('__main__','⌂','Головна'),('__graphs__','▥','Графіки'),('__data__','▦','Дані'),('__menu__','⚙','Налаштування'),('__about__','ⓘ','Про пристрій')]
    y=88
    for i,(key,ico,lab) in enumerate(nav):
        rect=pygame.Rect(12,y,186,48)
        active=(key=='__main__')
        fill_rect(screen,(10,55,96) if active else (6,15,27),rect,radius=10)
        if active: stroke_rect(screen,C.ACCENT,rect,1,radius=10)
        text_at(screen,ico,FNT_MED,C.BLUE if active else C.TEXT2,34,y+24,'mc')
        text_at(screen,lab,FNT_SMALL,C.BLUE if active else C.TEXT2,66,y+24,'ml')
        MAIN_RECTS[key]=rect
        y+=62
    exit_rect=pygame.Rect(18,C.H-120,170,48)
    fill_rect(screen,(35,10,12),exit_rect,radius=10); stroke_rect(screen,C.RED,exit_rect,2,radius=10)
    text_at(screen,'↪  Вийти',FNT_SMALL,C.RED,exit_rect.centerx,exit_rect.centery,'mc')
    MAIN_RECTS['__exit__']=exit_rect
    now=datetime.now()
    text_at(screen,now.strftime('%H:%M:%S'),FNT_TINY,C.TEXT2,36,C.H-46,'tl')
    text_at(screen,now.strftime('%d.%m.%Y'),FNT_TINY,C.TEXT2,36,C.H-24,'tl')
    text_at(screen,'Ver. 6.15',FNT_TINY,C.MUTED,20,C.H-16,'bl')

    rx=left+18; rw=C.W-rx-18
    text_at(screen,'ГОЛОВНА',FNT_TITLE,C.WHITE,rx,20,'tl')
    ok_any=any(S.REGISTRY[k].online for k in ['bmp280','scd41','sgp41','sps30'])
    pygame.draw.circle(screen,C.GREEN if ok_any else C.RED,(C.W-120,34),6)
    text_at(screen,'Онлайн' if ok_any else 'Офлайн',FNT_SMALL,C.GREEN if ok_any else C.RED,C.W-108,34,'ml')
    text_at(screen,'☰',FNT_BIG,C.WHITE,C.W-28,32,'mc')

    env=(rx,64,680,132); clockr=(rx+694,64,rw-694,132)
    _v12_env_card(env); _v12_clock(clockr)

    y2=210; gap=12; cardw=(rw-2*gap)//3
    r1=(rx,y2,cardw,156); r2=(rx+cardw+gap,y2,cardw,156); r3=(rx+2*(cardw+gap),y2,cardw,156)
    _v12_metric(r1,'CO₂','co2','ppm',C.GREEN,2000)
    _v12_metric(r2,'VOC Index','voc_index','idx',C.PURPLE,500)
    _v12_metric(r3,'NOx Index','nox_index','idx',C.ORANGE,500)
    MAIN_RECTS['co2']=pygame.Rect(r1); MAIN_RECTS['voc_index']=pygame.Rect(r2); MAIN_RECTS['nox_index']=pygame.Rect(r3)

    bottom=384; pmw=430
    pmr=(rx,bottom,pmw,C.H-bottom-28); gr=(rx+pmw+14,bottom,rw-pmw-14,C.H-bottom-28)
    _v12_pm(pmr); _v12_graph(gr, db.get_setting('main_graph','co2'))
    for k in ['pm1_0','pm2_5','pm4_0','pm10']:
        MAIN_RECTS[k]=pygame.Rect(pmr)

    # bottom status line
    text_at(screen,'Останнє оновлення:',FNT_TINY,C.MUTED,rx+10,C.H-18,'tl')
    text_at(screen,now.strftime('%H:%M:%S'),FNT_TINY,C.TEXT2,rx+138,C.H-18,'tl')
    text_at(screen,'Інтервал опитування:',FNT_TINY,C.MUTED,rx+280,C.H-18,'tl')
    text_at(screen,f"{db.get_setting('poll_sec', str(C.POLL_INTERVAL))} сек",FNT_TINY,C.TEXT2,rx+435,C.H-18,'tl')
    current=db.get_setting('main_graph','co2')
    label=next((lbl for k,lbl,u,c in GRAPH_CHOICES if k==current), current)
    text_at(screen,'Графік на головному:',FNT_TINY,C.MUTED,rx+560,C.H-18,'tl')
    text_at(screen,label,FNT_TINY,C.TEXT2,rx+724,C.H-18,'tl')
    pygame.display.update()


def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14=[]; _menu_buttons_v13=[]; _menu_source_buttons=[]
    screen.fill(C.BG)
    fill_rect(screen,(6,15,27),(0,0,C.W,C.H),radius=0)
    fill_rect(screen,C.PANEL2,(18,18,110,42),radius=10)
    stroke_rect(screen,C.BORDER,(18,18,110,42),1,radius=10)
    text_at(screen,'← Назад',FNT_SMALL,C.TEXT2,73,39,'mc')
    text_at(screen,'НАЛАШТУВАННЯ',FNT_TITLE,C.WHITE,150,20,'tl')
    text_at(screen,'Повернуті вкладки: головні / сенсори / час. Калібровка дисплея прибрана.',FNT_SMALL,C.MUTED,150,52,'tl')

    # tabs
    tx=150
    for key,label in TABS:
        rect=pygame.Rect(tx,82,150,40); _menu_buttons_v14.append(('tab:'+key,rect))
        sel=_menu_tab[0]==key
        fill_rect(screen,(10,55,96) if sel else C.PANEL2,rect,radius=9)
        stroke_rect(screen,C.ACCENT if sel else C.BORDER,rect,1,radius=9)
        text_at(screen,label,FNT_SMALL,C.WHITE if sel else C.TEXT2,rect.centerx,rect.centery,'mc')
        tx+=164

    if _menu_tab[0]=='general':
        _draw_menu_general_v14()
    elif _menu_tab[0]=='sensors':
        _draw_menu_sensors_v14()
    elif _menu_tab[0]=='time':
        _draw_menu_time_v14()
    if _menu_msg[0]:
        text_at(screen,_menu_msg[0],FNT_TINY,C.YELLOW,150,C.H-20,'tl')
    pygame.display.update()
    return _menu_buttons_v14


def _v14_button(label, rect, color=C.ACCENT, text=None):
    _menu_buttons_v14.append((label, pygame.Rect(rect)))
    fill_rect(screen, tuple(int(c*0.25) for c in color), rect, radius=8)
    stroke_rect(screen, color, rect, 1, radius=8)
    text_at(screen, text or label, FNT_TINY, color, rect[0]+rect[2]//2, rect[1]+rect[3]//2, 'mc')


def _draw_menu_general_v14():
    x,y=150,140
    _v12_card((x,y,490,160),'Опитування та шина I²C',C.ACCENT)
    text_at(screen,'I²C bus',FNT_SMALL,C.MUTED,x+24,y+52,'tl')
    text_at(screen,str(_menu_bus[0]),FNT_BIG,C.WHITE,x+150,y+43,'tl')
    _v14_button('bus-',(x+230,y+48,62,34),C.ORANGE,'−')
    _v14_button('bus+',(x+302,y+48,62,34),C.GREEN,'+')
    text_at(screen,'Poll sec',FNT_SMALL,C.MUTED,x+24,y+104,'tl')
    text_at(screen,str(_menu_poll[0]),FNT_BIG,C.WHITE,x+150,y+95,'tl')
    _v14_button('poll-',(x+230,y+100,62,34),C.ORANGE,'−')
    _v14_button('poll+',(x+302,y+100,62,34),C.GREEN,'+')

    _v12_card((660,y,430,160),'Вікно графіка',C.CYAN)
    bx=690; by=y+70
    for h in [1,6,24,48]:
        rect=(bx,by,82,42); sel=_menu_hours[0]==h
        _menu_buttons_v14.append((f'graph:{h}', pygame.Rect(rect)))
        fill_rect(screen,(10,55,96) if sel else C.PANEL2,rect,radius=8)
        stroke_rect(screen,C.ACCENT if sel else C.BORDER,rect,1,radius=8)
        text_at(screen,f'{h} год',FNT_TINY,C.WHITE if sel else C.TEXT2,bx+41,by+21,'mc')
        bx+=94

    y2=326
    _v12_card((x,y2,940,210),'Графік на головному екрані',C.PURPLE)
    current=db.get_setting('main_graph','co2')
    bx=x+22; by=y2+62
    for key,label,unit,col in GRAPH_CHOICES:
        rect=pygame.Rect(bx,by,142,50); _menu_buttons_v14.append(('main_graph:'+key,rect))
        fill_rect(screen,(20,60,100) if key==current else C.PANEL2,rect,radius=8)
        stroke_rect(screen,col if key==current else C.BORDER,rect,2 if key==current else 1,radius=8)
        text_at(screen,label,FNT_TINY,C.WHITE if key==current else C.TEXT2,rect.centerx,by+16,'tc')
        text_at(screen,unit,FNT_TINY,C.MUTED,rect.centerx,by+35,'tc')
        bx+=152
        if bx+142 > x+920:
            bx=x+22; by+=62
    text_at(screen,'Додано: температура, вологість, тиск. Це не міняє I²C — тільки великий графік на головному.',FNT_TINY,C.MUTED,x+22,y2+178,'tl')

    y3=558
    _v12_card((x,y3,490,92),'Джерело температури',C.BLUE)
    t_src=S.SOURCE_MAP.get('temperature','bmp280')
    bx=x+220
    for src in ['bmp280','scd41']:
        rect=pygame.Rect(bx,y3+34,100,36); _menu_buttons_v14.append(('temp_source:'+src,rect))
        fill_rect(screen,(10,55,96) if src==t_src else C.PANEL2,rect,radius=8)
        stroke_rect(screen,C.ACCENT if src==t_src else C.BORDER,rect,1,radius=8)
        text_at(screen,src.upper(),FNT_TINY,C.WHITE if src==t_src else C.TEXT2,rect.centerx,rect.centery,'mc')
        bx+=112
    _v14_button('Save',(C.W-190,C.H-78,150,46),C.GREEN,'Зберегти')


def _draw_menu_sensors_v14():
    x,y=150,140
    _v12_card((x,y,1060,360),'Статус сенсорів',C.CYAN)
    headers=[('Сенсор',x+24),('Addr',x+220),('Статус',x+320),('Last read',x+430),('Error',x+570)]
    for txt,xx in headers: text_at(screen,txt,FNT_TINY,C.MUTED,xx,y+42,'tl')
    yy=y+72
    for key in ['bmp280','scd41','sgp41','sps30']:
        info=S.REGISTRY[key]; col=C.GREEN if info.online else C.RED
        fill_rect(screen,C.PANEL2,(x+18,yy-8,1020,38),radius=6)
        lu=datetime.fromtimestamp(info.last_read).strftime('%H:%M:%S') if info.last_read else '-'
        text_at(screen,info.name,FNT_SMALL,col,x+24,yy,'tl')
        text_at(screen,info.addr,FNT_SMALL,C.TEXT2,x+220,yy,'tl')
        text_at(screen,'OK' if info.online else 'OFF',FNT_SMALL,col,x+320,yy,'tl')
        text_at(screen,lu,FNT_SMALL,C.MUTED,x+430,yy,'tl')
        text_at(screen,(info.error_msg or '')[:52],FNT_TINY,C.YELLOW if info.error_msg else C.MUTED,x+570,yy+3,'tl')
        yy+=48
    _v14_button('Scan I2C',(x+24,y+286,110,42),C.CYAN,'Scan I²C')
    _v14_button('Restart SCD41',(x+148,y+286,150,42),C.YELLOW,'Restart SCD41')
    _v14_button('Restart SPS30',(x+312,y+286,150,42),C.YELLOW,'Restart SPS30')
    _v14_button('Purge DB',(x+476,y+286,110,42),C.RED,'Purge DB')
    with data_lock:
        d=latest.copy()
    raw = 'PM raw: ' + '  '.join(f"{lbl}={d.get(k):.2f}" if d.get(k) is not None else f"{lbl}=-" for lbl,k in [('PM1','pm1_0'),('PM2.5','pm2_5'),('PM4','pm4_0'),('PM10','pm10')])
    text_at(screen,raw,FNT_SMALL,C.CYAN,x,y+395,'tl')
    text_at(screen,f"SGP41 raw: SRAW_VOC={d.get('sraw_voc')}  SRAW_NOX={d.get('sraw_nox')}  VOC={d.get('voc_index')}  NOx={d.get('nox_index')}",FNT_SMALL,C.CYAN,x,y+428,'tl')


def _draw_menu_time_v14():
    x,y=150,140
    _v12_card((x,y,900,330),'Час',C.BLUE)
    text_at(screen,'Network mode використовує системний час Raspberry Pi / NTP.',FNT_SMALL,C.TEXT2,x+24,y+48,'tl')
    bx=x+24; by=y+88
    for mode in ['network','manual']:
        rect=pygame.Rect(bx,by,140,44); _menu_buttons_v14.append(('time:'+mode,rect))
        sel=_time_mode[0]==mode
        fill_rect(screen,(10,55,96) if sel else C.PANEL2,rect,radius=8)
        stroke_rect(screen,C.ACCENT if sel else C.BORDER,rect,1,radius=8)
        text_at(screen,('✓ ' if sel else '')+mode.upper(),FNT_TINY,C.WHITE if sel else C.TEXT2,rect.centerx,rect.centery,'mc')
        bx+=154
    fields=[('year',_manual_y,2020,2099,x+24,y+178),('month',_manual_mo,1,12,x+198,y+178),('day',_manual_d,1,31,x+372,y+178),('hour',_manual_h,0,23,x+546,y+178),('min',_manual_m,0,59,x+720,y+178)]
    for name,ref,lo,hi,xx,yy in fields:
        text_at(screen,name,FNT_TINY,C.MUTED,xx,yy-20,'tl')
        fill_rect(screen,C.PANEL2,(xx,yy,80,38),radius=7)
        text_at(screen,str(ref[0]).zfill(2) if name!='year' else str(ref[0]),FNT_SMALL,C.TEXT,xx+40,yy+19,'mc')
        _v14_button(name+'-',(xx+88,yy,34,38),C.ORANGE,'−')
        _v14_button(name+'+',(xx+128,yy,34,38),C.GREEN,'+')
    _v14_button('Apply manual time',(x+24,y+260,190,44),C.GREEN,'Apply manual time')
    _v14_button('Save',(C.W-190,C.H-78,150,46),C.GREEN,'Зберегти')


def menu_hit(pos, buttons):
    global state, chart_key
    if pygame.Rect(18,18,110,42).collidepoint(pos) or pygame.Rect(2,2,58,24).collidepoint(pos):
        state=State.MAIN; return
    for label, rect in list(_menu_buttons_v14):
        if not pygame.Rect(rect).collidepoint(pos):
            continue
        if label.startswith('tab:'):
            _menu_tab[0]=label.split(':',1)[1]; db.set_setting('menu_tab',_menu_tab[0]); return
        if label == 'Save':
            db.set_setting('i2c_bus',str(_menu_bus[0])); db.set_setting('poll_sec',str(_menu_poll[0])); db.set_setting('graph_hours',str(_menu_hours[0])); db.set_setting('temp_source',S.SOURCE_MAP.get('temperature','bmp280')); db.set_setting('time_mode',_time_mode[0]); db.set_setting('manual_hour',str(_manual_h[0])); db.set_setting('manual_min',str(_manual_m[0])); db.set_setting('manual_day',str(_manual_d[0])); db.set_setting('manual_month',str(_manual_mo[0])); db.set_setting('manual_year',str(_manual_y[0])); _menu_msg[0]='Saved'; return
        if label=='bus-': _menu_bus[0]=max(0,_menu_bus[0]-1); return
        if label=='bus+': _menu_bus[0]=min(9,_menu_bus[0]+1); return
        if label=='poll-': _menu_poll[0]=max(1,_menu_poll[0]-1); db.set_setting('poll_sec',str(_menu_poll[0])); return
        if label=='poll+': _menu_poll[0]=min(3600,_menu_poll[0]+1); db.set_setting('poll_sec',str(_menu_poll[0])); return
        if label.startswith('graph:'): _menu_hours[0]=int(label.split(':')[1]); db.set_setting('graph_hours',str(_menu_hours[0])); return
        if label.startswith('main_graph:'): db.set_setting('main_graph',label.split(':',1)[1]); return
        if label.startswith('temp_source:'):
            src=label.split(':',1)[1]; S.SOURCE_MAP['temperature']=src; db.set_setting('temp_source',src); _menu_msg[0]='Temperature <- '+src.upper(); return
        if label=='Scan I2C': scan_result.clear(); state=State.I2CSCAN; return
        if label=='Restart SCD41':
            def _do_scd():
                _menu_msg[0]='Restarting SCD41...'
                try:
                    S.REGISTRY['scd41'].online=False
                    ok=S.restart_scd41('manual menu')
                    _menu_msg[0]='SCD41 OK' if ok else 'SCD41 still OFF'
                except Exception as e: _menu_msg[0]='SCD err: '+str(e)[:20]
            threading.Thread(target=_do_scd,daemon=True).start(); return
        if label=='Restart SPS30':
            def _do_sps():
                _menu_msg[0]='Restarting SPS30...'
                try:
                    S.REGISTRY['sps30'].online=False
                    ok=S.restart_sps30(_menu_bus[0])
                    _menu_msg[0]='SPS30 OK' if ok else 'SPS30 OFF'
                except Exception as e: _menu_msg[0]='SPS err: '+str(e)[:20]
            threading.Thread(target=_do_sps,daemon=True).start(); return
        if label=='Purge DB': db.purge(7); _menu_msg[0]='DB purged'; return
        if label.startswith('time:'): _set_time_mode(label.split(':',1)[1]); return
        if label in ['year-','year+','month-','month+','day-','day+','hour-','hour+','min-','min+']:
            fields={'year':(_manual_y,2020,2099),'month':(_manual_mo,1,12),'day':(_manual_d,1,31),'hour':(_manual_h,0,23),'min':(_manual_m,0,59)}
            name=label[:-1]; op=label[-1]; ref,lo,hi=fields[name]; ref[0]=max(lo,min(hi,ref[0]+(1 if op=='+' else -1))); return
        if label=='Apply manual time': threading.Thread(target=_apply_manual_time,daemon=True).start(); return




# ══════════════════════════════════════════════════════════════════════════════
#  v16 — читабельний 7" UI: великі шрифти, двомовність укр/eng, оновлена палітра.
#  Перевизначає екрани v14. Логіка сенсорів/I²C не змінюється.
# ══════════════════════════════════════════════════════════════════════════════

def _glabel(key):
    return T('lbl_' + key)

def _trend_short(key, digits=1):
    """Компактний тренд без дужок/одиниць — для вузьких колонок."""
    vals = _hist_values(key, 30)
    if len(vals) < 3:
        return '', C.MUTED
    d = vals[-1] - vals[0]
    eps = 0.05 if key != 'pressure' else 0.02
    if abs(d) < eps:
        return '→', C.MUTED
    return ('↑' if d > 0 else '↓') + f' {abs(d):.{digits}f}', (C.GREEN if d > 0 else C.BLUE)

_BACK_RECT = pygame.Rect(16, 14, 140, 50)

def _back_btn():
    fill_rect(screen, C.PANEL2, _BACK_RECT, radius=10)
    stroke_rect(screen, C.BORDER, _BACK_RECT, 1, radius=10)
    text_at(screen, T('back'), FNT_SMALL, C.TEXT2, _BACK_RECT.centerx, _BACK_RECT.centery, 'mc')

def _screen_header(title, subtitle=''):
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, title, FNT_TITLE, C.WHITE, 176, 16, 'tl')
    if subtitle:
        text_at(screen, subtitle, FNT_TINY, C.MUTED, 176, 52, 'tl')

# ── Картки головного екрана ───────────────────────────────────────────────────

def _v12_env_card(rect):
    _v12_card(rect, None, C.BORDER)
    x,y,w,h = rect
    colw = w//3
    for i,(lab_key,key,unit,col,dig) in enumerate([
        ('temp','temperature','°C',C.CYAN,1),
        ('humidity','humidity','%',C.BLUE,1),
    ]):
        xx = x + i*colw
        text_at(screen, T(lab_key), FNT_SMALL, C.TEXT2, xx+18, y+14, 'tl')
        tr,tc = _trend_short(key, 1)
        if tr:
            text_at(screen, tr, FNT_TINY, tc, xx+colw-16, y+18, 'tr')
        r = text_at(screen, _v12_fmt(latest.get(key),dig), FNT_HUGE, C.WHITE, xx+18, y+42, 'tl')
        text_at(screen, unit, FNT_SMALL, C.TEXT2, r.right+10, r.bottom-26, 'tl')
        _v14_line((xx+18, y+h-36, colw-36, 22), key, col, n=40)
        pygame.draw.line(screen, C.BORDER, (x+colw*(i+1), y+14), (x+colw*(i+1), y+h-14), 1)
    _v12_pressure((x+2*colw+1, y, colw-1, h))

def _v12_pressure(rect):
    x,y,w,h = rect
    val = latest.get('pressure')
    text_at(screen, T('pressure'), FNT_SMALL, C.TEXT2, x+16, y+14, 'tl')
    r = text_at(screen, _v12_fmt(val,1), FNT_BIG, C.WHITE, x+16, y+46, 'tl')
    text_at(screen, 'hPa', FNT_TINY, C.TEXT2, r.right+8, r.bottom-20, 'tl')
    tr,tc = _trend_short('pressure', 1)
    text_at(screen, (tr+' hPa') if tr and tr != '→' else T('stable'), FNT_TINY, tc, x+16, y+h-34, 'tl')
    cx,cy = x+w-62, y+h-46
    rr = 44
    for a in range(205, 336, 8):
        rad = math.radians(a)
        p1 = (cx+int(math.cos(rad)*rr), cy+int(math.sin(rad)*rr))
        p2 = (cx+int(math.cos(rad)*(rr-9)), cy+int(math.sin(rad)*(rr-9)))
        pygame.draw.line(screen, C.PURPLE if a < 270 else C.BLUE, p1, p2, 2)
    try: frac = max(0, min(1, (float(val)-960)/100))
    except Exception: frac = .5
    ang = math.radians(205+frac*130)
    end = (cx+int(math.cos(ang)*(rr-15)), cy+int(math.sin(ang)*(rr-15)))
    pygame.draw.line(screen, C.WHITE, (cx,cy), end, 4)
    pygame.draw.circle(screen, C.WHITE, (cx,cy), 5)

def _v12_clock(rect):
    _v12_card(rect, None, C.BORDER)
    x,y,w,h = rect
    now = datetime.now()
    hm = now.strftime('%H:%M'); ss = now.strftime('%S')
    reserve = int(w * 0.20)                       # місце під секунди
    nf = GUI.fit_font(hm, w - reserve - 40, 76, True)
    nr = text_at(screen, hm, nf, C.WHITE, x+24, y+14, 'tl')
    sf = GUI.font(max(20, int(nf.get_height() * 0.42)), True)
    text_at(screen, ss, sf, C.TEXT2, x+w-26, nr.bottom-10, 'br')
    text_at(screen, f"{i18n.weekdays()[now.weekday()]}, {now.strftime('%d.%m.%Y')}",
            FNT_TINY, C.MUTED, x+w//2, y+h-12, 'bc')

def _v12_metric(rect, title, key, unit, color, max_val):
    val = latest.get(key)
    _v12_card(rect, title, color)
    x,y,w,h = rect
    st,sc = _v12_status(val, key)
    text_at(screen, st, FNT_SMALL, sc, x+w-18, y+10, 'tr')
    r = text_at(screen, _v12_fmt(val,0), FNT_HUGE, C.WHITE, x+22, y+42, 'tl')
    text_at(screen, unit, FNT_SMALL, C.TEXT2, r.right+10, r.bottom-26, 'tl')
    tr,tc = _v12_trend(key)
    if tr:
        text_at(screen, tr, FNT_TINY, tc, x+w-18, y+44, 'tr')
    _v14_bars((x+20, y+h-56, w-40, 42), key, color, max_val=None, n=26, min_visible=2)

def _v12_pm(rect):
    _v12_card(rect, T('pm_card'), C.BORDER)
    x,y,w,h = rect
    # 4 відтінки зеленого, світлий → темний; зони перефарбовують у жовтий/червоний.
    keys = [('PM1.0','pm1_0',(134,239,172)),
            ('PM2.5','pm2_5',( 74,222,128)),
            ('PM4.0','pm4_0',( 34,197, 94)),
            ('PM10', 'pm10', ( 22,163, 74))]
    colw = (w-28)//4
    for i,(lab,key,col) in enumerate(keys):
        xx = x+14+i*colw
        val = latest.get(key)
        text_at(screen, lab, FNT_TINY, C.TEXT2, xx+colw//2, y+44, 'tc')
        text_at(screen, _v12_fmt(val,1), FNT_BIG, C.WHITE, xx+colw//2, y+68, 'tc')
        chart_top = y+116; chart_bot = y+h-48
        _v14_bars((xx+8, chart_top, colw-16, max(30, chart_bot-chart_top)),
                  key, col, max_val=None, n=14, min_visible=2)
        st,sc = _v12_status(val, key)
        text_at(screen, st, FNT_TINY, sc, xx+colw//2, y+h-32, 'tc')
        if i:
            pygame.draw.line(screen, C.BORDER, (xx, y+40), (xx, y+h-24), 1)

def _v12_graph(rect, key='co2'):
    _t, maxv, col, digits = _GRAPH_META.get(key, _GRAPH_META['co2'])
    _v12_card(rect, T('gt_'+key), C.BORDER)
    x,y,w,h = rect
    hrs = int(float(db.get_setting('graph_hours','24')))
    text_at(screen, f"{hrs} {T('hour_short')}", FNT_SMALL, C.ACCENT, x+w-18, y+10, 'tr')
    px,py,pw,ph = x+64, y+54, w-90, h-86
    vals = _hist_values(key, 60)
    if maxv is None:
        if vals:
            mn,mx = min(vals), max(vals)
            pad = max((mx-mn)*0.15, 1.0 if key != 'pressure' else 0.8)
            lo,hi = mn-pad, mx+pad
        else:
            lo,hi = 0,1
    else:
        lo,hi = 0, float(maxv)
    if abs(hi-lo) < 1e-6: hi = lo+1
    for i in range(4):
        t = i/3
        yv = lo+(hi-lo)*t
        yy = py+ph-int(t*ph)
        pygame.draw.line(screen, (40,52,74), (px,yy), (px+pw,yy), 1)
        text_at(screen, f'{yv:.0f}' if abs(yv) >= 10 else f'{yv:.1f}', FNT_TINY, C.MUTED, px-10, yy, 'mr')
    if key not in ('temperature','pressure','humidity'):
        _v14_bars((px,py,pw,ph), key, col, max_val=maxv, n=60, min_visible=2)
    _v14_line((px,py,pw,ph), key, col, max_val=maxv, n=60)

# ── Головний екран ────────────────────────────────────────────────────────────

def draw_main():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    left = 248
    fill_rect(screen, C.SIDEBAR, (0,0,left,C.H), radius=0)
    pygame.draw.line(screen, C.BORDER, (left,0), (left,C.H), 1)
    text_at(screen, '≋ AIRSTATION', FNT_TITLE, C.WHITE, 22, 26, 'tl')
    nav = [('__main__','⌂',T('nav_home')), ('__graphs__','▥',T('nav_graphs')),
           ('__data__','▦',T('nav_data')), ('__menu__','⚙',T('nav_settings')),
           ('__about__','ⓘ',T('nav_about'))]
    y = 94
    for key,ico,lab in nav:
        rect = pygame.Rect(14, y, left-28, 56)
        active = (key == '__main__')
        fill_rect(screen, C.ACCENT_D if active else C.SIDEBAR, rect, radius=12)
        if active:
            stroke_rect(screen, C.ACCENT, rect, 1, radius=12)
        text_at(screen, ico, FNT_MED, C.BLUE if active else C.TEXT2, 42, y+28, 'mc')
        text_at(screen, lab, FNT_SMALL, C.WHITE if active else C.TEXT2, 72, y+28, 'ml')
        MAIN_RECTS[key] = rect
        y += 68
    exit_rect = pygame.Rect(20, C.H-160, left-40, 56)
    fill_rect(screen, (48,14,18), exit_rect, radius=12)
    stroke_rect(screen, C.RED, exit_rect, 2, radius=12)
    text_at(screen, '↪  '+T('nav_exit'), FNT_SMALL, C.RED, exit_rect.centerx, exit_rect.centery, 'mc')
    MAIN_RECTS['__exit__'] = exit_rect
    now = datetime.now()
    text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, 24, C.H-82, 'tl')
    text_at(screen, now.strftime('%d.%m.%Y'), FNT_TINY, C.TEXT2, 24, C.H-54, 'tl')
    text_at(screen, 'Ver. 6.16', FNT_TINY, C.MUTED, left-24, C.H-54, 'tr')

    rx = left+18; rw = C.W-rx-16
    text_at(screen, T('home_title'), FNT_TITLE, C.WHITE, rx, 14, 'tl')
    ok_any = any(S.REGISTRY[k].online for k in ['bmp280','scd41','sgp41','sps30'])
    st_lab = T('online') if ok_any else T('offline')
    st_col = C.GREEN if ok_any else C.RED
    r = text_at(screen, st_lab, FNT_SMALL, st_col, C.W-64, 22, 'tr')
    pygame.draw.circle(screen, st_col, (r.left-16, r.centery), 7)
    text_at(screen, '☰', FNT_BIG, C.WHITE, C.W-30, 32, 'mc')

    clockw = 330
    env = (rx, 58, rw-clockw-14, 152); clockr = (rx+rw-clockw, 58, clockw, 152)
    _v12_env_card(env); _v12_clock(clockr)

    y2 = 222; gap = 12; cardw = (rw-2*gap)//3
    r1 = (rx, y2, cardw, 168)
    r2 = (rx+cardw+gap, y2, cardw, 168)
    r3 = (rx+2*(cardw+gap), y2, cardw, 168)
    _v12_metric(r1, 'CO₂', 'co2', 'ppm', C.GREEN, 2000)
    _v12_metric(r2, 'VOC Index', 'voc_index', 'idx', C.PURPLE, 500)
    _v12_metric(r3, 'NOx Index', 'nox_index', 'idx', C.ORANGE, 500)
    MAIN_RECTS['co2'] = pygame.Rect(r1); MAIN_RECTS['voc_index'] = pygame.Rect(r2)
    MAIN_RECTS['nox_index'] = pygame.Rect(r3)

    y3 = 402; pmw = 432
    pmr = (rx, y3, pmw, C.H-y3-34)
    gr  = (rx+pmw+14, y3, rw-pmw-14, C.H-y3-34)
    _v12_pm(pmr); _v12_graph(gr, db.get_setting('main_graph','co2'))
    for k in ['pm1_0','pm2_5','pm4_0','pm10']:
        MAIN_RECTS[k] = pygame.Rect(pmr)

    yb = C.H-6
    r = text_at(screen, T('last_update'), FNT_TINY, C.MUTED, rx+6, yb, 'bl')
    r = text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, r.right+10, yb, 'bl')
    r = text_at(screen, T('poll_int'), FNT_TINY, C.MUTED, r.right+40, yb, 'bl')
    r = text_at(screen, f"{db.get_setting('poll_sec', str(C.POLL_INTERVAL))} {T('sec')}", FNT_TINY, C.TEXT2, r.right+10, yb, 'bl')
    r = text_at(screen, T('main_graph'), FNT_TINY, C.MUTED, r.right+40, yb, 'bl')
    text_at(screen, _glabel(db.get_setting('main_graph','co2')), FNT_TINY, C.TEXT2, r.right+10, yb, 'bl')
    pygame.display.update()

# ── Повноекранний графік ──────────────────────────────────────────────────────

def draw_chart(key: str):
    screen.fill(C.BG)
    _t, default_max, col, digits = _GRAPH_META.get(key, (key, None, C.ACCENT, 1))
    hrs = float(db.get_setting('graph_hours', '24'))
    text_at(screen, f"{T('gt_'+key)} — {int(hrs)} {T('hour_short')}", FNT_BIG, col, C.W//2, 14, 'tc')
    _back_btn()
    try:
        rows = db.query_cal(key, hrs)
    except Exception:
        rows = []
    if not rows:
        rows = [(time.time()-(len(_hist_values(key,200))-i)*C.POLL_INTERVAL, v)
                for i,v in enumerate(_hist_values(key,200))]
    if len(rows) < 2:
        text_at(screen, T('not_enough'), FNT_BIG, C.MUTED, C.W//2, C.H//2, 'mc')
        pygame.display.update(); return
    cx,cy = 92, 80; cw,ch_ = C.W-cx-28, C.H-cy-64
    vals = [float(v) for _,v in rows if v is not None]
    if default_max is None:
        mn,mx = min(vals), max(vals)
        pad = (mx-mn)*0.12 or (0.8 if key == 'pressure' else 1.0)
        lo,hi = mn-pad, mx+pad
    else:
        lo,hi = 0, float(default_max)
    if abs(hi-lo) < 1e-6: hi = lo+1
    for i in range(5):
        t = i/4; yv = lo+(hi-lo)*t; yp = cy+ch_-int(ch_*t)
        pygame.draw.line(screen, C.BORDER, (cx,yp), (cx+cw,yp), 1)
        text_at(screen, f'{yv:.0f}' if abs(yv) >= 10 else f'{yv:.1f}', FNT_TINY, C.MUTED, cx-8, yp, 'mr')
    pygame.draw.line(screen, C.BORDER, (cx,cy+ch_), (cx+cw,cy+ch_), 1)
    pygame.draw.line(screen, C.BORDER, (cx,cy), (cx,cy+ch_), 1)
    t0 = rows[0][0]; t1 = rows[-1][0]; dt = max(t1-t0, 1)
    pts = []
    for ts,v in rows:
        if v is None: continue
        px = cx+int((ts-t0)/dt*cw)
        py = cy+ch_-int(((float(v)-lo)/(hi-lo))*ch_)
        pts.append((px,py))
    if key not in ('temperature','pressure','humidity'):
        bar_count = min(90, len(rows))
        vals2 = [float(v) for _,v in rows[-bar_count:] if v is not None]
        gap = 2; bw = max(3, (cw-gap*(len(vals2)-1))//max(1, len(vals2)))
        start = cx+max(0, (cw-(bw*len(vals2)+gap*(len(vals2)-1)))//2)
        for i,v in enumerate(vals2):
            bh = max(2, int(ch_*max(0, min(1, (v-lo)/(hi-lo)))))
            bcol = tuple(max(0, int(c*0.55)) for c in _zone_col(key, v, col))
            pygame.draw.rect(screen, bcol, (start+i*(bw+gap), cy+ch_-bh, bw, bh), border_radius=2)
        th = _ZONE_THRESHOLDS.get(key)
        if th:
            for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
                if lo < lim < hi:
                    yy = cy+ch_-int(ch_*(lim-lo)/(hi-lo))
                    dim = tuple(int(c*0.6) for c in lc)
                    dx = 0
                    while dx < cw-3:
                        pygame.draw.line(screen, dim, (cx+dx, yy), (cx+min(dx+6, cw), yy), 1)
                        dx += 13
                    text_at(screen, f'{lim:g}', FNT_TINY, lc, cx+cw-6, yy-2, 'br')
    if len(pts) > 1:
        pygame.draw.lines(screen, col, False, pts, 3)
    avg = sum(vals)/len(vals)
    text_at(screen, f"Min:{min(vals):.{digits}f}   Max:{max(vals):.{digits}f}   Avg:{avg:.{digits}f}   n={len(vals)}",
            FNT_SMALL, C.TEXT2, C.W//2, C.H-10, 'bc')
    try:
        text_at(screen, datetime.fromtimestamp(rows[0][0]).strftime('%H:%M'), FNT_TINY, C.MUTED, cx, cy+ch_+6, 'tl')
        text_at(screen, datetime.fromtimestamp(rows[-1][0]).strftime('%H:%M'), FNT_TINY, C.MUTED, cx+cw, cy+ch_+6, 'tr')
    except Exception:
        pass
    pygame.display.update()

# ── Екран вибору графіків ─────────────────────────────────────────────────────

def graph_select_hit(pos):
    for key, rect in _graph_buttons:
        if rect.collidepoint(pos):
            return key
    if pygame.Rect(2, 2, 170, 72).collidepoint(pos):
        return '__back__'
    return None

def draw_graph_select():
    global _graph_buttons
    _graph_buttons = []
    _screen_header(T('graphs_title'), T('graphs_sub'))
    x0,y0 = 150, 106; gap = 16; bw = 262; bh = 172
    for i,(key,_lbl,unit,col) in enumerate(GRAPH_CHOICES):
        x = x0+(i%4)*(bw+gap); y = y0+(i//4)*(bh+gap)
        rect = pygame.Rect(x, y, bw, bh)
        _graph_buttons.append((key, rect))
        _v12_card(rect, _glabel(key), col)
        digits = 1 if key in ('temperature','humidity','pressure','pm2_5','pm10') else 0
        text_at(screen, _v12_fmt(latest.get(key),digits), FNT_BIG, C.WHITE, x+20, y+44, 'tl')
        text_at(screen, unit, FNT_TINY, C.TEXT2, x+bw-18, y+56, 'tr')
        if key in ('temperature','humidity','pressure'):
            _v14_line((x+20, y+108, bw-40, 44), key, col, n=26)
        else:
            _v14_bars((x+20, y+104, bw-40, 48), key, col, max_val=None, n=20, min_visible=2)
    text_at(screen, T('graphs_hint'), FNT_SMALL, C.MUTED, 150, C.H-52, 'tl')
    pygame.display.update()

# ── Екран "Дані" ──────────────────────────────────────────────────────────────

def draw_data_screen():
    _screen_header(T('data_title'), T('data_sub'))
    now = datetime.now()
    text_at(screen, T('last_update')+' '+now.strftime('%H:%M:%S'), FNT_SMALL, C.TEXT2, C.W-32, 26, 'tr')
    cards = [
        (T('d_bmp'), [(T('r_temp_bmp'),'temp_bmp','°C'), (T('pressure'),'pressure','hPa')], C.PURPLE),
        (T('d_scd'), [('CO₂','co2','ppm'), (T('r_temp_scd'),'temp_scd','°C'), (T('r_hum_scd'),'hum_scd','%')], C.GREEN),
        (T('d_sgp'), [('VOC Index','voc_index','idx'), ('NOx Index','nox_index','idx')], C.ORANGE),
        (T('d_sps'), [('PM1.0','pm1_0','µg/m³'), ('PM2.5','pm2_5','µg/m³'), ('PM4.0','pm4_0','µg/m³'), ('PM10','pm10','µg/m³')], C.CYAN),
    ]
    # v7.20: додаткові датчики — рядками в картках «барометр» і CO₂, лише якщо їх знайдено
    if S.REGISTRY['aht10'].last_read:
        nm = S.REGISTRY['aht10'].name
        cards[0][1].extend([(T('r_temp')+' '+nm, 'temp_aht', '°C'), (T('r_hum')+' '+nm, 'hum_aht', '%')])
    if S.REGISTRY['mhz19'].last_read:
        cards[1][1][0] = ('CO₂ SCD41', 'co2_scd', 'ppm')
        cards[1][1].insert(1, ('CO₂ MH-Z19C', 'co2_mhz', 'ppm'))
    x0,y0 = 150, 100; bw = 545; bh = 286; gap = 20
    for i,(title,rows,col) in enumerate(cards):
        x = x0+(i%2)*(bw+gap); y = y0+(i//2)*(bh+gap)
        _v12_card((x,y,bw,bh), title, col)
        online_key = ['bmp280','scd41','sgp41','sps30'][i]
        ok = S.REGISTRY[online_key].online
        pygame.draw.circle(screen, C.GREEN if ok else C.RED, (x+bw-34, y+26), 8)
        text_at(screen, 'OK' if ok else 'OFF', FNT_TINY, C.GREEN if ok else C.RED, x+bw-50, y+18, 'tr')
        yy = y+66
        for lab,key,unit in rows:
            text_at(screen, lab, FNT_SMALL, C.TEXT2, x+24, yy, 'tl')
            text_at(screen, _v12_fmt(latest.get(key), 1 if key in ['temp_bmp','temp_scd','hum_scd','pressure','temp_aht','hum_aht'] else 0),
                    FNT_BIG, C.WHITE, x+330, yy-8, 'tl')
            text_at(screen, unit, FNT_SMALL, C.MUTED, x+bw-24, yy, 'tr')
            yy += 52
    pygame.display.update()

# ── Екран "Про пристрій" ──────────────────────────────────────────────────────

def draw_about_screen():
    _screen_header(T('about_title'), T('about_sub'))
    x,y = 150, 102
    for txt,kind in i18n.about_lines():
        if txt == '':
            y += 14; continue
        if kind == 'h':
            col,f,step = C.CYAN, FNT_MED, 40
        elif kind == 'w':
            col,f,step = C.ORANGE, FNT_MED, 40
        else:
            col,f,step = C.TEXT2, FNT_SMALL, 33
        text_at(screen, txt, f, col, x, y, 'tl')
        y += step
    pygame.display.update()

# ── Налаштування ──────────────────────────────────────────────────────────────

def _v14_button(label, rect, color=C.ACCENT, text=None):
    _menu_buttons_v14.append((label, pygame.Rect(rect)))
    fill_rect(screen, tuple(int(c*0.28) for c in color), rect, radius=10)
    stroke_rect(screen, color, rect, 1, radius=10)
    s = str(text or label)
    f = GUI.fit_font(s, rect[2] - 14, 21, False)
    text_at(screen, s, f, color, rect[0]+rect[2]//2, rect[1]+rect[3]//2, 'mc')

def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14 = []; _menu_buttons_v13 = []; _menu_source_buttons = []
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, T('menu_title'), FNT_TITLE, C.WHITE, 176, 16, 'tl')
    text_at(screen, T('menu_sub'), FNT_TINY, C.MUTED, 176, 52, 'tl')
    tx = 150
    for key,_lab in TABS:
        rect = pygame.Rect(tx, 92, 190, 50)
        _menu_buttons_v14.append(('tab:'+key, rect))
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        text_at(screen, T('tab_'+key), FNT_SMALL, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        tx += 204
    if _menu_tab[0] == 'general':
        _draw_menu_general_v14()
    elif _menu_tab[0] == 'sensors':
        _draw_menu_sensors_v14()
    elif _menu_tab[0] == 'time':
        _draw_menu_time_v14()
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H-8, 'bl')
    pygame.display.update()
    return _menu_buttons_v14

def _draw_menu_general_v14():
    x,y = 150, 158
    _v12_card((x, y, 540, 178), T('card_poll'), C.ACCENT)
    text_at(screen, 'I²C bus', FNT_SMALL, C.MUTED, x+24, y+58, 'tl')
    text_at(screen, str(_menu_bus[0]), FNT_BIG, C.WHITE, x+190, y+50, 'tl')
    _v14_button('bus-', (x+282, y+52, 70, 44), C.ORANGE, '−')
    _v14_button('bus+', (x+362, y+52, 70, 44), C.GREEN, '+')
    text_at(screen, 'Poll sec', FNT_SMALL, C.MUTED, x+24, y+122, 'tl')
    text_at(screen, str(_menu_poll[0]), FNT_BIG, C.WHITE, x+190, y+114, 'tl')
    _v14_button('poll-', (x+282, y+116, 70, 44), C.ORANGE, '−')
    _v14_button('poll+', (x+362, y+116, 70, 44), C.GREEN, '+')

    _v12_card((710, y, 440, 178), T('card_window'), C.CYAN)
    bx = 736; by = y+86
    for hh in [1, 6, 24, 48]:
        rect = (bx, by, 92, 52); sel = _menu_hours[0] == hh
        _menu_buttons_v14.append((f'graph:{hh}', pygame.Rect(rect)))
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=9)
        text_at(screen, f'{hh} {T("hour_short")}', FNT_SMALL, C.WHITE if sel else C.TEXT2, bx+46, by+26, 'mc')
        bx += 100

    y2 = 352
    _v12_card((x, y2, 1000, 236), T('card_maingraph'), C.PURPLE)
    current = db.get_setting('main_graph', 'co2')
    bx = x+22; by = y2+52
    for key,_lbl,unit,col in GRAPH_CHOICES:
        rect = pygame.Rect(bx, by, 180, 62)
        _menu_buttons_v14.append(('main_graph:'+key, rect))
        fill_rect(screen, C.ACCENT_D if key == current else C.PANEL2, rect, radius=9)
        stroke_rect(screen, col if key == current else C.BORDER, rect, 2 if key == current else 1, radius=9)
        text_at(screen, _glabel(key), FNT_TINY, C.WHITE if key == current else C.TEXT2, rect.centerx, by+9, 'tc')
        text_at(screen, unit, FNT_TINY, C.MUTED, rect.centerx, by+34, 'tc')
        bx += 190
        if bx+180 > x+990:
            bx = x+22; by += 72
    text_at(screen, T('maingraph_hint'), FNT_TINY, C.MUTED, x+22, y2+204, 'tl')

    y3 = 602
    _v12_card((x, y3, 470, 92), T('card_tempsrc'), C.BLUE)
    t_src = S.SOURCE_MAP.get('temperature', 'bmp280')
    bx = x+212
    for src in ['bmp280', 'scd41', 'aht10']:
        rect = pygame.Rect(bx, y3+38, 78, 42)
        _menu_buttons_v14.append(('temp_source:'+src, rect))
        fill_rect(screen, C.ACCENT_D if src == t_src else C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.ACCENT if src == t_src else C.BORDER, rect, 1, radius=9)
        text_at(screen, src.upper(), FNT_TINY, C.WHITE if src == t_src else C.TEXT2, rect.centerx, rect.centery, 'mc')
        bx += 84

    _v12_card((640, y3, 300, 92), T('card_lang'), C.GREEN)
    cur = i18n.get_lang()
    bx = 640+152
    for code,lab in [('uk','УКР'), ('en','ENG')]:
        rect = pygame.Rect(bx, y3+38, 64, 42)
        _menu_buttons_v14.append(('lang:'+code, rect))
        sel = cur == code
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.GREEN if sel else C.BORDER, rect, 2 if sel else 1, radius=9)
        text_at(screen, lab, FNT_TINY, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        bx += 72

    _v14_button('Save', (C.W-300, y3+20, 160, 56), C.GREEN, T('save'))

def _draw_menu_sensors_v14():
    x,y = 150, 158
    _v12_card((x, y, 1080, 372), T('sens_status'), C.CYAN)
    headers = [(T('col_sensor'),x+24), (T('col_addr'),x+300), (T('col_status'),x+436),
               (T('col_last'),x+560), (T('col_error'),x+760)]
    for txt,xx in headers:
        text_at(screen, txt, FNT_TINY, C.MUTED, xx, y+44, 'tl')
    yy = y+76
    for key in ['bmp280','scd41','sgp41','sps30','aht10','mhz19']:
        info = S.REGISTRY[key]
        st, err, col = _sensor_row_status(key)
        fill_rect(screen, C.PANEL2, (x+18, yy-4, 1044, 34), radius=8)
        lu = datetime.fromtimestamp(info.last_read).strftime('%H:%M:%S') if info.last_read else '-'
        text_at(screen, info.name, FNT_SMALL, col, x+24, yy, 'tl')
        text_at(screen, info.addr, FNT_SMALL, C.TEXT2, x+300, yy, 'tl')
        text_at(screen, st, FNT_SMALL, col, x+436, yy, 'tl')
        text_at(screen, lu, FNT_SMALL, C.MUTED, x+560, yy, 'tl')
        text_at(screen, err[:30], FNT_TINY, C.YELLOW, x+760, yy+3, 'tl')
        yy += 38
    _v14_button('Scan I2C', (x+24, y+308, 140, 50), C.CYAN, 'Scan I²C')
    _v14_button('Restart SCD41', (x+180, y+308, 190, 50), C.YELLOW, 'Restart SCD41')
    _v14_button('Restart SPS30', (x+386, y+308, 190, 50), C.YELLOW, 'Restart SPS30')
    _v14_button('Purge DB', (x+592, y+308, 140, 50), C.RED, 'Purge DB')
    with data_lock:
        d = latest.copy()
    raw = 'PM raw:  ' + '   '.join(f"{lbl}={d.get(k):.2f}" if d.get(k) is not None else f"{lbl}=-"
                                   for lbl,k in [('PM1','pm1_0'),('PM2.5','pm2_5'),('PM4','pm4_0'),('PM10','pm10')])
    text_at(screen, raw, FNT_SMALL, C.CYAN, x, y+392, 'tl')
    text_at(screen, f"SGP41 raw:  SRAW_VOC={d.get('sraw_voc')}   SRAW_NOX={d.get('sraw_nox')}   VOC={d.get('voc_index')}   NOx={d.get('nox_index')}",
            FNT_SMALL, C.CYAN, x, y+426, 'tl')

def _draw_menu_time_v14():
    x,y = 150, 158
    _v12_card((x, y, 1000, 400), T('time_card'), C.BLUE)
    text_at(screen, T('time_hint'), FNT_TINY, C.TEXT2, x+24, y+44, 'tl')
    bx = x+24; by = y+84
    for mode in ['network', 'manual']:
        rect = pygame.Rect(bx, by, 170, 50)
        _menu_buttons_v14.append(('time:'+mode, rect))
        sel = _time_mode[0] == mode
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=9)
        text_at(screen, ('✓ ' if sel else '')+mode.upper(), FNT_TINY, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        bx += 184
    fields = [('year',_manual_y,2020,2099,x+24), ('month',_manual_mo,1,12,x+216),
              ('day',_manual_d,1,31,x+408), ('hour',_manual_h,0,23,x+600), ('min',_manual_m,0,59,x+792)]
    yy = y+206
    for name,ref,lo,hi,xx in fields:
        text_at(screen, name, FNT_TINY, C.MUTED, xx, yy-28, 'tl')
        fill_rect(screen, C.PANEL2, (xx, yy, 90, 46), radius=8)
        text_at(screen, str(ref[0]).zfill(2) if name != 'year' else str(ref[0]), FNT_SMALL, C.TEXT, xx+45, yy+23, 'mc')
        _v14_button(name+'-', (xx+96, yy, 40, 46), C.ORANGE, '−')
        _v14_button(name+'+', (xx+142, yy, 40, 46), C.GREEN, '+')
    _v14_button('Apply manual time', (x+24, y+300, 240, 54), C.GREEN, T('apply_time'))
    _v14_button('Save', (C.W-320, y+300, 160, 54), C.GREEN, T('save'))

def menu_hit(pos, buttons):
    global state, chart_key
    if pygame.Rect(2, 2, 170, 72).collidepoint(pos):
        state = State.MAIN; return
    for label, rect in list(_menu_buttons_v14):
        if not pygame.Rect(rect).collidepoint(pos):
            continue
        if label.startswith('tab:'):
            _menu_tab[0] = label.split(':',1)[1]; db.set_setting('menu_tab', _menu_tab[0]); return
        if label.startswith('lang:'):
            code = label.split(':',1)[1]
            i18n.set_lang(code); db.set_setting('lang', code)
            _menu_msg[0] = T('saved'); return
        if label == 'Save':
            db.set_setting('i2c_bus', str(_menu_bus[0])); db.set_setting('poll_sec', str(_menu_poll[0]))
            db.set_setting('graph_hours', str(_menu_hours[0]))
            db.set_setting('temp_source', S.SOURCE_MAP.get('temperature','bmp280'))
            db.set_setting('lang', i18n.get_lang())
            db.set_setting('time_mode', _time_mode[0])
            db.set_setting('manual_hour', str(_manual_h[0])); db.set_setting('manual_min', str(_manual_m[0]))
            db.set_setting('manual_day', str(_manual_d[0])); db.set_setting('manual_month', str(_manual_mo[0]))
            db.set_setting('manual_year', str(_manual_y[0]))
            _menu_msg[0] = T('saved'); return
        if label == 'bus-': _menu_bus[0] = max(0, _menu_bus[0]-1); return
        if label == 'bus+': _menu_bus[0] = min(9, _menu_bus[0]+1); return
        if label == 'poll-': _menu_poll[0] = max(1, _menu_poll[0]-1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label == 'poll+': _menu_poll[0] = min(3600, _menu_poll[0]+1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label.startswith('graph:'): _menu_hours[0] = int(label.split(':')[1]); db.set_setting('graph_hours', str(_menu_hours[0])); return
        if label.startswith('main_graph:'): db.set_setting('main_graph', label.split(':',1)[1]); return
        if label.startswith('temp_source:'):
            src = label.split(':',1)[1]; S.SOURCE_MAP['temperature'] = src
            db.set_setting('temp_source', src); _menu_msg[0] = 'Temperature <- '+src.upper(); return
        if label == 'Scan I2C': scan_result.clear(); state = State.I2CSCAN; return
        if label == 'Restart SCD41':
            def _do_scd():
                _menu_msg[0] = 'Restarting SCD41...'
                try:
                    S.REGISTRY['scd41'].online = False
                    ok = S.restart_scd41('manual menu')
                    _menu_msg[0] = 'SCD41 OK' if ok else 'SCD41 still OFF'
                except Exception as e: _menu_msg[0] = 'SCD err: '+str(e)[:20]
            threading.Thread(target=_do_scd, daemon=True).start(); return
        if label == 'Restart SPS30':
            def _do_sps():
                _menu_msg[0] = 'Restarting SPS30...'
                try:
                    S.REGISTRY['sps30'].online = False
                    ok = S.restart_sps30(_menu_bus[0])
                    _menu_msg[0] = 'SPS30 OK' if ok else 'SPS30 OFF'
                except Exception as e: _menu_msg[0] = 'SPS err: '+str(e)[:20]
            threading.Thread(target=_do_sps, daemon=True).start(); return
        if label == 'Purge DB': db.purge(7); _menu_msg[0] = 'DB purged'; return
        if label.startswith('time:'): _set_time_mode(label.split(':',1)[1]); return
        if label in ['year-','year+','month-','month+','day-','day+','hour-','hour+','min-','min+']:
            fields = {'year':(_manual_y,2020,2099),'month':(_manual_mo,1,12),'day':(_manual_d,1,31),
                      'hour':(_manual_h,0,23),'min':(_manual_m,0,59)}
            name = label[:-1]; op = label[-1]; ref,lo,hi = fields[name]
            ref[0] = max(lo, min(hi, ref[0]+(1 if op == '+' else -1))); return


# ══════════════════════════════════════════════════════════════════════════════
#  v17 — авто-приховування панелі/напису, аналоговий гейдж, градієнт-шкала,
#        графік з фіксованим вікном часу + проріджування. Логіку сенсорів
#        та I²C не змінює; лише перевизначає рендер і додає вкладку "Вигляд".
# ══════════════════════════════════════════════════════════════════════════════

# ── Стан UI показу/приховування ───────────────────────────────────────────────
_ui_shown      = [True]
_ui_last_touch = [time.time()]

def _auto_hide_enabled():
    return db.get_setting('auto_hide', '1') == '1'

def _header_pref():
    return db.get_setting('show_header', '1') == '1'

def _reveal_ui():
    _ui_shown[0] = True
    _ui_last_touch[0] = time.time()

def _tick_autohide():
    if not _auto_hide_enabled():
        _ui_shown[0] = True
        return
    try:
        sec = int(float(db.get_setting('hide_sec', '10')))
    except Exception:
        sec = 10
    if _ui_shown[0] and (time.time() - _ui_last_touch[0]) > max(2, sec):
        _ui_shown[0] = False

# ── Дані для графіків: фіксоване вікно + проріджування ─────────────────────────

def _window_series(key, hours):
    """Повертає (now, t0, rows) де rows=[(ts,value)…] за останні `hours` годин,
    з реальними мітками часу. Вісь X фіксована на [now-hours, now], тож поки
    даних менше за період — вони заповнюють графік зліва, а не розтягуються."""
    now = time.time()
    t0 = now - hours * 3600
    rows = []
    if not args.nodb:
        try:
            rows = db.query_cal(key, hours)
        except Exception:
            rows = []
    if not rows:
        vals = _hist_values(key, 2000)
        if vals:
            try:
                step = max(1, int(float(db.get_setting('poll_sec', str(C.POLL_INTERVAL)))))
            except Exception:
                step = C.POLL_INTERVAL
            n = len(vals)
            rows = [(now - (n - 1 - i) * step, float(v)) for i, v in enumerate(vals)]
            rows = [r for r in rows if r[0] >= t0]
    return now, t0, rows

def _decimate(rows, target):
    """Проріджує rows до ~target точок усередненням по кошиках — швидше рендериться
    на довгих періодах (24/48 год) без втрати форми кривої."""
    n = len(rows)
    if target < 1 or n <= target:
        return rows
    out = []
    for b in range(target):
        s = b * n // target
        e = (b + 1) * n // target
        if e <= s:
            continue
        chunk = rows[s:e]
        ts = chunk[len(chunk) // 2][0]
        avg = sum(v for _, v in chunk) / len(chunk)
        out.append((ts, avg))
    return out

def _scale_lohi(key, maxv, vals):
    if maxv is not None:
        return 0.0, float(maxv)
    if vals:
        mn, mx = min(vals), max(vals)
        pad = max((mx - mn) * 0.15, 0.8 if key == 'pressure' else 1.0)
        return mn - pad, mx + pad
    return 0.0, 1.0

def _plot_fixed(px, py, pw, ph, key, col, hours, bars=True, line=True):
    """Малює графік із фіксованою віссю часу [now-hours, now] у прямокутнику."""
    _t, maxv, _c, _d = _GRAPH_META.get(key, ('', None, col, 0))
    now, t0, rows = _window_series(key, hours)
    span = max(now - t0, 1.0)
    vals_all = [v for _, v in rows]
    lo, hi = _scale_lohi(key, maxv, vals_all)
    if abs(hi - lo) < 1e-6:
        hi = lo + 1
    # сітка + підписи Y
    for i in range(4):
        t = i / 3
        yv = lo + (hi - lo) * t
        yy = py + ph - int(t * ph)
        pygame.draw.line(screen, (40, 52, 74), (px, yy), (px + pw, yy), 1)
        text_at(screen, f'{yv:.0f}' if abs(yv) >= 10 else f'{yv:.1f}',
                FNT_TINY, C.MUTED, px - 10, yy, 'mr')
    if not rows:
        text_at(screen, T('not_enough'), FNT_SMALL, C.MUTED, px + pw // 2, py + ph // 2, 'mc')
        return
    def _x(ts):
        return px + int((ts - t0) / span * pw)
    def _y(v):
        return py + ph - int(max(0.0, min(1.0, (float(v) - lo) / (hi - lo))) * ph)
    # стовпчики (для нелінійних каналів)
    if bars and key not in ('temperature', 'pressure', 'humidity'):
        brows = _decimate(rows, max(16, pw // 7))
        bw = max(2, int(pw / max(len(brows), 1)) - 1)
        for ts, v in brows:
            bx = _x(ts)
            bh = max(2, (py + ph) - _y(v))
            bcol = _zone_col(key, v, col)
            pygame.draw.rect(screen, bcol, (bx, py + ph - bh, bw, bh), border_radius=2)
        # насічки порогів
        th = _ZONE_THRESHOLDS.get(key)
        if th:
            for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
                if lo < lim < hi:
                    yy = _y(lim)
                    dim = tuple(int(c * 0.6) for c in lc)
                    dx = 0
                    while dx < pw - 2:
                        pygame.draw.line(screen, dim, (px + dx, yy), (px + min(dx + 5, pw), yy), 1)
                        dx += 11
                    text_at(screen, f'{lim:g}', FNT_TINY, lc, px + pw - 4, yy - 2, 'br')
    # лінія
    if line:
        lrows = _decimate(rows, max(30, pw // 3))
        pts = [(_x(ts), _y(v)) for ts, v in lrows]
        if len(pts) > 1:
            pygame.draw.lines(screen, col, False, pts, 2)
    # мітки часу знизу
    try:
        text_at(screen, datetime.fromtimestamp(t0).strftime('%H:%M'), FNT_TINY, C.MUTED, px, py + ph + 4, 'tl')
        text_at(screen, datetime.fromtimestamp(now).strftime('%H:%M'), FNT_TINY, C.MUTED, px + pw, py + ph + 4, 'tr')
    except Exception:
        pass

# ── Аналоговий гейдж (як стрілка барометра) ───────────────────────────────────

def _v12_gauge(rect, key='co2'):
    _t, maxv, col, digits = _GRAPH_META.get(key, _GRAPH_META['co2'])
    _v12_card(rect, T('gt_' + key), C.BORDER)
    x, y, w, h = rect
    val = latest.get(key)
    th = _ZONE_THRESHOLDS.get(key)
    gmax = float(maxv) if maxv else (th[1] * 1.6 if th else 100.0)
    cx = x + w // 2
    cy = y + h - 54
    R = int(min(w / 2 - 34, h - 96))
    R = max(60, R)

    def pt(frac, rad):
        ang = math.radians(180 + 180 * max(0.0, min(1.0, frac)))
        return (cx + int(math.cos(ang) * rad), cy + int(math.sin(ang) * rad))

    # кольорові зони по дузі
    gf = (th[0] / gmax) if th else 0.5
    wf = (th[1] / gmax) if th else 0.8
    seg = 60
    for i in range(seg):
        f0 = i / seg
        p1 = pt(f0, R)
        p2 = pt((i + 1) / seg, R)
        c = C.GREEN if f0 < gf else (C.YELLOW if f0 < wf else C.RED)
        pygame.draw.line(screen, c, p1, p2, 10)
    # риски 0 і max
    text_at(screen, '0', FNT_TINY, C.MUTED, *pt(0.0, R + 16), 'mc')
    text_at(screen, f'{gmax:g}', FNT_TINY, C.MUTED, *pt(1.0, R + 16), 'mc')

    # стрілка
    try:
        frac = max(0.0, min(1.0, float(val) / gmax))
    except Exception:
        frac = 0.0
    end = pt(frac, R - 14)
    pygame.draw.line(screen, C.WHITE, (cx, cy), end, 4)
    pygame.draw.circle(screen, C.WHITE, (cx, cy), 7)
    pygame.draw.circle(screen, col, (cx, cy), 4)

    # значення + статус усередині дуги
    text_at(screen, _v12_fmt(val, 0), FNT_HUGE, C.WHITE, cx, cy - int(R * 0.34), 'mc')
    st, sc = _v12_status(val, key)
    if st:
        text_at(screen, st, FNT_SMALL, sc, cx, cy - int(R * 0.34) + 34, 'mc')
    hrs = int(float(db.get_setting('graph_hours', '24')))
    text_at(screen, f"{hrs} {T('hour_short')}", FNT_TINY, C.ACCENT, x + w - 16, y + 10, 'tr')

# ── Горизонтальна градієнт-шкала поточного значення ───────────────────────────

def _grad_color(t):
    """t∈[0,1] → зелений → жовтий → помаранчевий → темно-червоний."""
    stops = [(0.0, (52, 211, 153)), (0.45, (250, 204, 21)),
             (0.72, (251, 146, 60)), (1.0, (140, 24, 24))]
    t = max(0.0, min(1.0, t))
    for i in range(len(stops) - 1):
        t0, c0 = stops[i]
        t1, c1 = stops[i + 1]
        if t <= t1:
            f = (t - t0) / max(t1 - t0, 1e-6)
            return tuple(int(c0[j] + (c1[j] - c0[j]) * f) for j in range(3))
    return stops[-1][1]

def _grad_bar(rect, key, value):
    """Горизонтальна шкала з градієнтом зелений→темно-червоний і маркером
    поточного значення. Заміна міні-гістограми у боксах CO₂/VOC/NOx."""
    x, y, w, h = rect
    th = _ZONE_THRESHOLDS.get(key)
    _t, maxv, _c, _d = _GRAPH_META.get(key, ('', None, C.ACCENT, 0))
    gmax = (th[1] * 1.5) if th else (float(maxv) if maxv else 100.0)
    # градієнт по ширині
    for i in range(w):
        c = _grad_color(i / max(w - 1, 1))
        pygame.draw.line(screen, c, (x + i, y), (x + i, y + h))
    stroke_rect(screen, C.BORDER, (x, y, w, h), 1, radius=6)
    # позначки порогів
    if th:
        for lim in th:
            if 0 < lim < gmax:
                mx = x + int(w * lim / gmax)
                pygame.draw.line(screen, (12, 18, 30), (mx, y), (mx, y + h), 1)
    # маркер поточного значення
    try:
        frac = max(0.0, min(1.0, float(value) / gmax))
        mx = x + int(w * frac)
        pygame.draw.line(screen, C.WHITE, (mx, y - 3), (mx, y + h + 3), 3)
        pygame.draw.circle(screen, C.WHITE, (mx, y + h + 6), 4)
    except Exception:
        pass

# ── Перевизначені бокси метрик (стиль стовпчики / градієнт) ────────────────────

def _v12_metric(rect, title, key, unit, color, max_val):
    val = latest.get(key)
    _v12_card(rect, title, color)
    x, y, w, h = rect
    st, sc = _v12_status(val, key)
    text_at(screen, st, FNT_SMALL, sc, x + w - 18, y + 10, 'tr')
    r = text_at(screen, _v12_fmt(val, 0), FNT_HUGE, C.WHITE, x + 22, y + 42, 'tl')
    text_at(screen, unit, FNT_SMALL, C.TEXT2, r.right + 10, r.bottom - 26, 'tl')
    tr, tc = _v12_trend(key)
    if tr:
        text_at(screen, tr, FNT_TINY, tc, x + w - 18, y + 44, 'tr')
    if db.get_setting('metric_style', 'bars') == 'gradient':
        _grad_bar((x + 22, y + h - 40, w - 44, 20), key, val)
    else:
        _v14_bars((x + 20, y + h - 56, w - 40, 42), key, color, max_val=None, n=26, min_visible=2)

# ── Графік на головному екрані: фіксоване вікно або аналог ─────────────────────

def _v12_graph(rect, key='co2'):
    if db.get_setting('main_graph_style', 'bars') == 'gauge':
        _v12_gauge(rect, key)
        return
    _t, maxv, col, digits = _GRAPH_META.get(key, _GRAPH_META['co2'])
    _v12_card(rect, T('gt_' + key), C.BORDER)
    x, y, w, h = rect
    hrs = int(float(db.get_setting('graph_hours', '24')))
    text_at(screen, f"{hrs} {T('hour_short')}", FNT_SMALL, C.ACCENT, x + w - 18, y + 10, 'tr')
    px, py, pw, ph = x + 64, y + 50, w - 90, h - 92
    _prevclip = screen.get_clip(); screen.set_clip(pygame.Rect(x + 2, y + 2, w - 4, h - 4))
    _plot_fixed(px, py, pw, ph, key, col, hrs, bars=True, line=True)
    screen.set_clip(_prevclip)

# ── Повноекранний графік: фіксоване вікно + проріджування ─────────────────────

def draw_chart(key: str):
    screen.fill(C.BG)
    _tt, default_max, col, digits = _GRAPH_META.get(key, (key, None, C.ACCENT, 1))
    hrs = float(db.get_setting('graph_hours', '24'))
    text_at(screen, f"{T('gt_'+key)} — {int(hrs)} {T('hour_short')}", FNT_BIG, col, C.W // 2, 14, 'tc')
    _back_btn()
    now, t0, rows = _window_series(key, hrs)
    if len(rows) < 2:
        text_at(screen, T('not_enough'), FNT_BIG, C.MUTED, C.W // 2, C.H // 2, 'mc')
        pygame.display.update(); return
    cx, cy = 92, 80
    cw, ch_ = C.W - cx - 28, C.H - cy - 64
    span = max(now - t0, 1.0)
    vals = [float(v) for _, v in rows if v is not None]
    lo, hi = _scale_lohi(key, default_max, vals)
    if abs(hi - lo) < 1e-6:
        hi = lo + 1

    def _x(ts):
        return cx + int((ts - t0) / span * cw)

    def _y(v):
        return cy + ch_ - int(max(0.0, min(1.0, (float(v) - lo) / (hi - lo))) * ch_)

    for i in range(5):
        t = i / 4
        yv = lo + (hi - lo) * t
        yp = cy + ch_ - int(ch_ * t)
        pygame.draw.line(screen, C.BORDER, (cx, yp), (cx + cw, yp), 1)
        text_at(screen, f'{yv:.0f}' if abs(yv) >= 10 else f'{yv:.1f}', FNT_TINY, C.MUTED, cx - 8, yp, 'mr')
    pygame.draw.line(screen, C.BORDER, (cx, cy + ch_), (cx + cw, cy + ch_), 1)
    pygame.draw.line(screen, C.BORDER, (cx, cy), (cx, cy + ch_), 1)

    if key not in ('temperature', 'pressure', 'humidity'):
        brows = _decimate(rows, max(40, cw // 8))
        bw = max(2, int(cw / max(len(brows), 1)) - 1)
        for ts, v in brows:
            bh = max(2, (cy + ch_) - _y(v))
            bcol = tuple(max(0, int(c * 0.55)) for c in _zone_col(key, v, col))
            pygame.draw.rect(screen, bcol, (_x(ts), cy + ch_ - bh, bw, bh), border_radius=2)
        th = _ZONE_THRESHOLDS.get(key)
        if th:
            for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
                if lo < lim < hi:
                    yy = _y(lim)
                    dim = tuple(int(c * 0.6) for c in lc)
                    dx = 0
                    while dx < cw - 3:
                        pygame.draw.line(screen, dim, (cx + dx, yy), (cx + min(dx + 6, cw), yy), 1)
                        dx += 13
                    text_at(screen, f'{lim:g}', FNT_TINY, lc, cx + cw - 6, yy - 2, 'br')

    lrows = _decimate(rows, max(60, cw // 3))
    pts = [(_x(ts), _y(v)) for ts, v in lrows]
    if len(pts) > 1:
        pygame.draw.lines(screen, col, False, pts, 3)

    avg = sum(vals) / len(vals)
    text_at(screen, f"Min:{min(vals):.{digits}f}   Max:{max(vals):.{digits}f}   Avg:{avg:.{digits}f}   n={len(vals)}",
            FNT_SMALL, C.TEXT2, C.W // 2, C.H - 10, 'bc')
    try:
        text_at(screen, datetime.fromtimestamp(t0).strftime('%d.%m %H:%M'), FNT_TINY, C.MUTED, cx, cy + ch_ + 6, 'tl')
        text_at(screen, datetime.fromtimestamp(now).strftime('%d.%m %H:%M'), FNT_TINY, C.MUTED, cx + cw, cy + ch_ + 6, 'tr')
    except Exception:
        pass
    pygame.display.update()

# ── Головний екран з авто-приховуванням панелі/напису ─────────────────────────

def draw_main():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    ah = _auto_hide_enabled()
    revealed = _ui_shown[0] or not ah
    sidebar_shown = revealed
    header_shown = _header_pref() and revealed

    left = 248 if sidebar_shown else 0

    if sidebar_shown:
        fill_rect(screen, C.SIDEBAR, (0, 0, left, C.H), radius=0)
        pygame.draw.line(screen, C.BORDER, (left, 0), (left, C.H), 1)
        text_at(screen, '≋ AIRSTATION', FNT_TITLE, C.WHITE, 22, 26, 'tl')
        nav = [('__main__', '⌂', T('nav_home')), ('__graphs__', '▥', T('nav_graphs')),
               ('__data__', '▦', T('nav_data')), ('__menu__', '⚙', T('nav_settings')),
               ('__about__', 'ⓘ', T('nav_about'))]
        yy = 94
        for key, ico, lab in nav:
            rect = pygame.Rect(14, yy, left - 28, 56)
            active = (key == '__main__')
            fill_rect(screen, C.ACCENT_D if active else C.SIDEBAR, rect, radius=12)
            if active:
                stroke_rect(screen, C.ACCENT, rect, 1, radius=12)
            text_at(screen, ico, FNT_MED, C.BLUE if active else C.TEXT2, 42, yy + 28, 'mc')
            text_at(screen, lab, FNT_SMALL, C.WHITE if active else C.TEXT2, 72, yy + 28, 'ml')
            MAIN_RECTS[key] = rect
            yy += 68
        exit_rect = pygame.Rect(20, C.H - 160, left - 40, 56)
        fill_rect(screen, (48, 14, 18), exit_rect, radius=12)
        stroke_rect(screen, C.RED, exit_rect, 2, radius=12)
        text_at(screen, '↪  ' + T('nav_exit'), FNT_SMALL, C.RED, exit_rect.centerx, exit_rect.centery, 'mc')
        MAIN_RECTS['__exit__'] = exit_rect
        now = datetime.now()
        text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, 24, C.H - 82, 'tl')
        text_at(screen, now.strftime('%d.%m.%Y'), FNT_TINY, C.TEXT2, 24, C.H - 54, 'tl')
        text_at(screen, 'Ver. 6.17', FNT_TINY, C.MUTED, left - 24, C.H - 54, 'tr')

    now = datetime.now()
    rx = left + 18
    rw = C.W - rx - 16

    if header_shown:
        text_at(screen, T('home_title'), FNT_TITLE, C.WHITE, rx, 14, 'tl')
        ok_any = any(S.REGISTRY[k].online for k in ['bmp280', 'scd41', 'sgp41', 'sps30'])
        st_lab = T('online') if ok_any else T('offline')
        st_col = C.GREEN if ok_any else C.RED
        r = text_at(screen, st_lab, FNT_SMALL, st_col, C.W - 64, 22, 'tr')
        pygame.draw.circle(screen, st_col, (r.left - 16, r.centery), 7)
        hb = text_at(screen, '☰', FNT_BIG, C.WHITE, C.W - 30, 32, 'mc')
        MAIN_RECTS['__hburger__'] = pygame.Rect(hb.left - 12, hb.top - 12, hb.width + 24, hb.height + 24)
        top = 58
    else:
        top = 14

    # Розкладка карток. Коли панель/напис приховані — картки ширші й вищі.
    status_h = 22
    env_h = 152
    metric_h = 168
    gap = 12
    y_env = top
    clockw = 330
    env = (rx, y_env, rw - clockw - 14, env_h)
    clockr = (rx + rw - clockw, y_env, clockw, env_h)
    _v12_env_card(env); _v12_clock(clockr)

    y2 = y_env + env_h + gap
    cardw = (rw - 2 * gap) // 3
    r1 = (rx, y2, cardw, metric_h)
    r2 = (rx + cardw + gap, y2, cardw, metric_h)
    r3 = (rx + 2 * (cardw + gap), y2, cardw, metric_h)
    _v12_metric(r1, 'CO₂', 'co2', 'ppm', C.GREEN, 2000)
    _v12_metric(r2, 'VOC Index', 'voc_index', 'idx', C.PURPLE, 500)
    _v12_metric(r3, 'NOx Index', 'nox_index', 'idx', C.ORANGE, 500)
    MAIN_RECTS['co2'] = pygame.Rect(r1); MAIN_RECTS['voc_index'] = pygame.Rect(r2)
    MAIN_RECTS['nox_index'] = pygame.Rect(r3)

    y3 = y2 + metric_h + gap
    pmw = 432
    pm_h = C.H - y3 - status_h - 8
    pmr = (rx, y3, pmw, pm_h)
    gr = (rx + pmw + 14, y3, rw - pmw - 14, pm_h)
    _v12_pm(pmr); _v12_graph(gr, db.get_setting('main_graph', 'co2'))
    for k in ['pm1_0', 'pm2_5', 'pm4_0', 'pm10']:
        MAIN_RECTS[k] = pygame.Rect(pmr)

    yb = C.H - 6
    r = text_at(screen, T('last_update'), FNT_TINY, C.MUTED, rx + 6, yb, 'bl')
    r = text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, r.right + 10, yb, 'bl')
    r = text_at(screen, T('poll_int'), FNT_TINY, C.MUTED, r.right + 40, yb, 'bl')
    r = text_at(screen, f"{db.get_setting('poll_sec', str(C.POLL_INTERVAL))} {T('sec')}", FNT_TINY, C.TEXT2, r.right + 10, yb, 'bl')
    r = text_at(screen, T('main_graph'), FNT_TINY, C.MUTED, r.right + 40, yb, 'bl')
    text_at(screen, _glabel(db.get_setting('main_graph', 'co2')), FNT_TINY, C.TEXT2, r.right + 10, yb, 'bl')

    # Коли панель прихована — тонкий «язичок» біля лівого краю (торкнутися/свайп)
    if not sidebar_shown:
        fill_rect(screen, C.ACCENT_D, (0, 0, 6, C.H), radius=0)
        tab_h = 96
        ty = C.H // 2 - tab_h // 2
        fill_rect(screen, C.ACCENT_D, (0, ty, 16, tab_h), radius=8)
        text_at(screen, '›', FNT_BIG, C.ACCENT, 8, C.H // 2, 'mc')

    pygame.display.update()

# ── Меню: маршрутизація вкладки "Вигляд" ──────────────────────────────────────

def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14 = []; _menu_buttons_v13 = []; _menu_source_buttons = []
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, T('menu_title'), FNT_TITLE, C.WHITE, 176, 16, 'tl')
    text_at(screen, T('menu_sub'), FNT_TINY, C.MUTED, 176, 52, 'tl')
    tx = 150
    for key, _lab in TABS:
        rect = pygame.Rect(tx, 92, 150, 50)
        _menu_buttons_v14.append(('tab:' + key, rect))
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        text_at(screen, T('tab_' + key), FNT_SMALL, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        tx += 162
    if _menu_tab[0] == 'general':
        _draw_menu_general_v14()
    elif _menu_tab[0] == 'display':
        _draw_menu_display_v14()
    elif _menu_tab[0] == 'sensors':
        _draw_menu_sensors_v14()
    elif _menu_tab[0] == 'time':
        _draw_menu_time_v14()
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    pygame.display.update()
    return _menu_buttons_v14

def _seg_toggle(x, y, w, h, label_pairs, current, prefix):
    """Малює групу кнопок-перемикачів; повертає нічого, лише реєструє хіт-зони."""
    bw = w // len(label_pairs)
    for i, (val, lab) in enumerate(label_pairs):
        rect = pygame.Rect(x + i * bw, y, bw - 8, h)
        _menu_buttons_v14.append((prefix + ':' + val, rect))
        sel = current == val
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 2 if sel else 1, radius=9)
        text_at(screen, lab, FNT_SMALL, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')

def _draw_menu_display_v14():
    x, y = 150, 158
    # Авто-приховування + секунди
    _v12_card((x, y, 640, 150), T('card_autohide'), C.ACCENT)
    _seg_toggle(x + 24, y + 54, 240, 50,
                [('1', T('opt_on')), ('0', T('opt_off'))],
                db.get_setting('auto_hide', '1'), 'auto_hide')
    text_at(screen, T('card_hidesec'), FNT_SMALL, C.MUTED, x + 300, y + 40, 'tl')
    try:
        hs = int(float(db.get_setting('hide_sec', '10')))
    except Exception:
        hs = 10
    text_at(screen, str(hs), FNT_BIG, C.WHITE, x + 470, y + 58, 'mc')
    _v14_button('hide-', (x + 300, y + 60, 60, 44), C.ORANGE, '−')
    _v14_button('hide+', (x + 520, y + 60, 60, 44), C.GREEN, '+')

    # Верхній напис
    _v12_card((810, y, 340, 150), T('card_header'), C.CYAN)
    _seg_toggle(834, y + 54, 300, 50,
                [('1', T('opt_show')), ('0', T('opt_hide'))],
                db.get_setting('show_header', '1'), 'show_header')

    # Стиль графіка на головному
    y2 = y + 170
    _v12_card((x, y2, 640, 150), T('card_mgstyle'), C.PURPLE)
    _seg_toggle(x + 24, y2 + 54, 590, 56,
                [('bars', T('style_bars')), ('gauge', T('style_gauge'))],
                db.get_setting('main_graph_style', 'bars'), 'mgstyle')

    # Стиль боксів CO2/VOC/NOx
    _v12_card((810, y2, 340, 150), T('card_metricstyle'), C.GREEN)
    _seg_toggle(834, y2 + 54, 300, 56,
                [('bars', T('style_bars')), ('gradient', T('style_gradient'))],
                db.get_setting('metric_style', 'bars'), 'metricstyle')

    # Прев'ю градієнт-шкали
    y3 = y2 + 170
    _v12_card((x, y3, 1000, 120), None, C.BORDER)
    text_at(screen, 'CO₂', FNT_SMALL, C.TEXT2, x + 24, y3 + 16, 'tl')
    _grad_bar((x + 24, y3 + 54, 940, 24), 'co2', latest.get('co2'))

    text_at(screen, T('display_hint'), FNT_TINY, C.MUTED, x, y3 + 132, 'tl')
    _v14_button('Save', (C.W - 300, y + 50, 160, 56), C.GREEN, T('save'))

# ── Обробник кліків меню з новими опціями вигляду ─────────────────────────────

def menu_hit(pos, buttons):
    global state, chart_key
    if pygame.Rect(2, 2, 170, 72).collidepoint(pos):
        state = State.MAIN; return
    for label, rect in list(_menu_buttons_v14):
        if not pygame.Rect(rect).collidepoint(pos):
            continue
        # ── нові перемикачі вигляду ──
        if label.startswith('auto_hide:'):
            db.set_setting('auto_hide', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('show_header:'):
            db.set_setting('show_header', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('mgstyle:'):
            db.set_setting('main_graph_style', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('metricstyle:'):
            db.set_setting('metric_style', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label == 'hide-':
            try: hs = int(float(db.get_setting('hide_sec', '10')))
            except Exception: hs = 10
            db.set_setting('hide_sec', str(max(3, hs - 1))); return
        if label == 'hide+':
            try: hs = int(float(db.get_setting('hide_sec', '10')))
            except Exception: hs = 10
            db.set_setting('hide_sec', str(min(120, hs + 1))); return
        # ── існуючі ──
        if label.startswith('tab:'):
            _menu_tab[0] = label.split(':', 1)[1]; db.set_setting('menu_tab', _menu_tab[0]); return
        if label.startswith('lang:'):
            code = label.split(':', 1)[1]
            i18n.set_lang(code); db.set_setting('lang', code); _menu_msg[0] = T('saved'); return
        if label == 'Save':
            db.set_setting('i2c_bus', str(_menu_bus[0])); db.set_setting('poll_sec', str(_menu_poll[0]))
            db.set_setting('graph_hours', str(_menu_hours[0]))
            db.set_setting('temp_source', S.SOURCE_MAP.get('temperature', 'bmp280'))
            db.set_setting('lang', i18n.get_lang())
            db.set_setting('time_mode', _time_mode[0])
            db.set_setting('manual_hour', str(_manual_h[0])); db.set_setting('manual_min', str(_manual_m[0]))
            db.set_setting('manual_day', str(_manual_d[0])); db.set_setting('manual_month', str(_manual_mo[0]))
            db.set_setting('manual_year', str(_manual_y[0]))
            _menu_msg[0] = T('saved'); return
        if label == 'bus-': _menu_bus[0] = max(0, _menu_bus[0] - 1); return
        if label == 'bus+': _menu_bus[0] = min(9, _menu_bus[0] + 1); return
        if label == 'poll-': _menu_poll[0] = max(1, _menu_poll[0] - 1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label == 'poll+': _menu_poll[0] = min(3600, _menu_poll[0] + 1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label.startswith('graph:'): _menu_hours[0] = int(label.split(':')[1]); db.set_setting('graph_hours', str(_menu_hours[0])); return
        if label.startswith('main_graph:'): db.set_setting('main_graph', label.split(':', 1)[1]); return
        if label.startswith('temp_source:'):
            src = label.split(':', 1)[1]; S.SOURCE_MAP['temperature'] = src
            db.set_setting('temp_source', src); _menu_msg[0] = 'Temperature <- ' + src.upper(); return
        if label == 'Scan I2C': scan_result.clear(); state = State.I2CSCAN; return
        if label == 'Restart SCD41':
            def _do_scd():
                _menu_msg[0] = 'Restarting SCD41...'
                try:
                    S.REGISTRY['scd41'].online = False
                    ok = S.restart_scd41('manual menu')
                    _menu_msg[0] = 'SCD41 OK' if ok else 'SCD41 still OFF'
                except Exception as e: _menu_msg[0] = 'SCD err: ' + str(e)[:20]
            threading.Thread(target=_do_scd, daemon=True).start(); return
        if label == 'Restart SPS30':
            def _do_sps():
                _menu_msg[0] = 'Restarting SPS30...'
                try:
                    S.REGISTRY['sps30'].online = False
                    ok = S.restart_sps30(_menu_bus[0])
                    _menu_msg[0] = 'SPS30 OK' if ok else 'SPS30 OFF'
                except Exception as e: _menu_msg[0] = 'SPS err: ' + str(e)[:20]
            threading.Thread(target=_do_sps, daemon=True).start(); return
        if label == 'Purge DB': db.purge(7); _menu_msg[0] = 'DB purged'; return
        if label.startswith('time:'): _set_time_mode(label.split(':', 1)[1]); return
        if label in ['year-', 'year+', 'month-', 'month+', 'day-', 'day+', 'hour-', 'hour+', 'min-', 'min+']:
            fields = {'year': (_manual_y, 2020, 2099), 'month': (_manual_mo, 1, 12), 'day': (_manual_d, 1, 31),
                      'hour': (_manual_h, 0, 23), 'min': (_manual_m, 0, 59)}
            name = label[:-1]; op = label[-1]; ref, lo, hi = fields[name]
            ref[0] = max(lo, min(hi, ref[0] + (1 if op == '+' else -1))); return


# ══════════════════════════════════════════════════════════════════════════════
#  v18 — калібровка + одиниці + компенсація тиску, вибір показників у боксах
#        (з eCO₂/AQI/IAQ), метеостанція (адаптований дизайн старого проєкту),
#        BLE-заглушка, прогноз за трендом тиску, виправлення діапазону гейджа.
# ══════════════════════════════════════════════════════════════════════════════

# Пороги для похідних показників (для кольору/статусу гейджа й боксів)
_ZONE_THRESHOLDS.update({'aqi': (50, 100), 'iaq': (100, 200), 'eco2': (800, 1200)})

METRIC_ORDER = ['co2', 'voc_index', 'nox_index', 'eco2', 'aqi', 'iaq',
                'pm2_5', 'pm10', 'temperature', 'humidity']

# ── Калібровка та одиниці ─────────────────────────────────────────────────────

def _cal(key):
    try:
        return float(db.get_setting('cal_' + key, '0'))
    except Exception:
        return 0.0

def cget(key):
    """Калібрований показник (сирий + зсув). Не змінює збережені в БД дані."""
    v = latest.get(key)
    if v is None:
        return None
    try:
        return float(v) + _cal(key)
    except Exception:
        return None

def temp_unit():
    return wx.temp_unit_label(db.get_setting('temp_unit', 'c'))

def temp_disp(key='temperature'):
    v = cget(key)
    return wx.temp_convert(v, db.get_setting('temp_unit', 'c'))

def pressure_unit_lbl():
    return wx.pressure_unit_label(db.get_setting('pressure_unit', 'hpa'))

def pressure_disp():
    v = cget('pressure')
    if v is None:
        return None
    if db.get_setting('pressure_mode', 'abs') == 'sea':
        try:
            alt = float(db.get_setting('altitude_m', '520'))
        except Exception:
            alt = 520.0
        v = wx.sea_level_pressure(v, alt, cget('temperature'))
    return wx.pressure_convert(v, db.get_setting('pressure_unit', 'hpa'))

# Калібровка застосовується і до історії графіків
def _hist_values(key, n=40):
    off = _cal(key)
    vals = []
    try:
        for v in list(history.get(key, []))[-n:]:
            if v is not None:
                vals.append(float(v) + off)
    except Exception:
        vals = []
    if not vals:
        v = cget(key)
        if v is not None:
            vals = [float(v)]
    return vals

# ── Похідні показники ─────────────────────────────────────────────────────────

def derived_value(key):
    if key == 'aqi':
        return wx.aqi_from_pm(cget('pm2_5'), cget('pm10'))
    if key == 'iaq':
        return wx.iaq_index(cget('co2'), cget('voc_index'), cget('pm2_5'))
    if key == 'eco2':
        return wx.eco2_estimate(cget('voc_index'), cget('co2'))
    return cget(key)

def _metric_meta(key):
    m = {
        'co2':         ('CO₂', 'ppm', C.GREEN, 0),
        'voc_index':   ('VOC Index', 'idx', C.PURPLE, 0),
        'nox_index':   ('NOx Index', 'idx', C.ORANGE, 0),
        'eco2':        (T('lbl_eco2'), 'ppm', C.CYAN, 0),
        'aqi':         (T('lbl_aqi'), '', C.BLUE, 0),
        'iaq':         (T('lbl_iaq'), '', C.YELLOW, 0),
        'pm2_5':       ('PM2.5', 'µg/m³', C.GREEN, 1),
        'pm10':        ('PM10', 'µg/m³', C.ORANGE, 1),
        'temperature': (T('lbl_temperature'), '°C', C.CYAN, 1),
        'humidity':    (T('lbl_humidity'), '%', C.BLUE, 1),
    }
    return m.get(key)

def _metric_status(key, v):
    if v is None:
        return '—', C.MUTED
    th = _ZONE_THRESHOLDS.get(key)
    if not th:
        return '', C.TEXT2
    g, w = th
    if key == 'co2':
        if v <= g: return T('status_good'), C.GREEN
        if v <= w: return T('status_vent'), C.YELLOW
        return T('status_bad'), C.RED
    if v <= g: return T('status_good'), C.GREEN
    if v <= w: return T('status_mod'), C.YELLOW
    return T('status_bad'), C.RED

def _metric_box(rect, key):
    meta = _metric_meta(key)
    if not meta:
        return
    title, unit, color, dig = meta
    if key == 'temperature':
        v = temp_disp('temperature'); unit = temp_unit()
    elif key == 'humidity':
        v = cget('humidity')
    else:
        v = derived_value(key)
    _v12_card(rect, title, color)
    x, y, w, h = rect
    st, sc = _metric_status(key, v)
    if st:
        text_at(screen, st, FNT_SMALL, sc, x + w - 18, y + 10, 'tr')
    GUI.draw_num_unit(screen, _v12_fmt(v, dig), unit or '', x + 22, y + 42, 50, 21, C.WHITE, C.TEXT2, w - 44)
    if key in history:
        tr, tc = _v12_trend(key)
        if tr:
            text_at(screen, tr, FNT_TINY, tc, x + w - 18, y + 44, 'tr')
    style = db.get_setting('metric_style', 'bars')
    if key in history and style == 'bars':
        _v14_bars((x + 20, y + h - 56, w - 40, 42), key, color, max_val=None, n=26, min_visible=2)
    else:
        _grad_bar((x + 22, y + h - 40, w - 44, 20), key, v)

# ── Виправлений аналоговий гейдж (адаптивний діапазон для тиску тощо) ──────────

def _v12_gauge(rect, key='co2'):
    _t, maxv, col, digits = _GRAPH_META.get(key, _GRAPH_META['co2'])
    _v12_card(rect, T('gt_' + key), C.BORDER)
    x, y, w, h = rect
    th = _ZONE_THRESHOLDS.get(key)
    if key in ('aqi', 'iaq', 'eco2'):
        val = derived_value(key)
    else:
        val = cget(key)
    vals = _hist_values(key, 120)
    if th:
        gmin = 0.0
        gmax = float(maxv) if maxv else th[1] * 1.6
        zones = True
    else:
        # Немає порогів (тиск/темп/волога) → адаптивний діапазон з історії.
        if vals:
            mn, mx = min(vals), max(vals)
            pad = max((mx - mn) * 0.35, 3.0 if key == 'pressure' else 1.0)
            gmin, gmax = mn - pad, mx + pad
        else:
            gmin, gmax = (950.0, 1050.0) if key == 'pressure' else (0.0, 100.0)
        zones = False
    if abs(gmax - gmin) < 1e-6:
        gmax = gmin + 1

    cx = x + w // 2
    cy = y + h - 54
    R = max(60, int(min(w / 2 - 34, h - 96)))

    def pt(frac, rad):
        ang = math.radians(180 + 180 * max(0.0, min(1.0, frac)))
        return (cx + int(math.cos(ang) * rad), cy + int(math.sin(ang) * rad))

    if zones:
        gf = (th[0] - gmin) / (gmax - gmin)
        wf = (th[1] - gmin) / (gmax - gmin)
    seg = 60
    for i in range(seg):
        f0 = i / seg
        p1 = pt(f0, R); p2 = pt((i + 1) / seg, R)
        if zones:
            c = C.GREEN if f0 < gf else (C.YELLOW if f0 < wf else C.RED)
        else:
            c = wx_lerp((52, 211, 153), (96, 165, 250), f0)  # нейтральний зелено-синій
        pygame.draw.line(screen, c, p1, p2, 10)
    text_at(screen, f'{gmin:g}', FNT_TINY, C.MUTED, *pt(0.0, R + 16), 'mc')
    text_at(screen, f'{gmax:g}', FNT_TINY, C.MUTED, *pt(1.0, R + 16), 'mc')

    try:
        frac = max(0.0, min(1.0, (float(val) - gmin) / (gmax - gmin)))
    except Exception:
        frac = 0.0
    end = pt(frac, R - 14)
    pygame.draw.line(screen, C.WHITE, (cx, cy), end, 4)
    pygame.draw.circle(screen, C.WHITE, (cx, cy), 7)
    pygame.draw.circle(screen, col, (cx, cy), 4)

    # для тиску показуємо у вибраних одиницях
    if key == 'pressure':
        text_at(screen, _v12_fmt(pressure_disp(), wx.pressure_digits(db.get_setting('pressure_unit', 'hpa'))),
                FNT_HUGE, C.WHITE, cx, cy - int(R * 0.34), 'mc')
        text_at(screen, pressure_unit_lbl(), FNT_TINY, C.TEXT2, cx, cy - int(R * 0.34) + 34, 'mc')
    else:
        text_at(screen, _v12_fmt(val, 0), FNT_HUGE, C.WHITE, cx, cy - int(R * 0.34), 'mc')
        st, sc = _metric_status(key, val)
        if st:
            text_at(screen, st, FNT_SMALL, sc, cx, cy - int(R * 0.34) + 34, 'mc')
    hrs = int(float(db.get_setting('graph_hours', '24')))
    text_at(screen, f"{hrs} {T('hour_short')}", FNT_TINY, C.ACCENT, x + w - 16, y + 10, 'tr')

def wx_lerp(c0, c1, t):
    t = max(0.0, min(1.0, t))
    return tuple(int(c0[i] + (c1[i] - c0[i]) * t) for i in range(3))

# ── Картки середовища/тиску з одиницями та калібровкою ────────────────────────

def _v12_env_card(rect):
    _v12_card(rect, None, C.BORDER)
    x, y, w, h = rect
    colw = w // 3
    cols = [(T('lbl_temperature'), 'temperature', temp_unit(), C.CYAN, 1),
            (T('lbl_humidity'), 'humidity', '%', C.BLUE, 1)]
    for i, (lab, key, unit, col, dig) in enumerate(cols):
        xx = x + i * colw
        text_at(screen, lab, FNT_SMALL, C.TEXT2, xx + 18, y + 14, 'tl')
        tr, tc = _trend_short(key, 1)
        if tr:
            text_at(screen, tr, FNT_TINY, tc, xx + colw - 16, y + 18, 'tr')
        val = temp_disp('temperature') if key == 'temperature' else cget('humidity')
        GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, xx + 18, y + 42, 50, 21, C.WHITE, C.TEXT2, colw - 40)
        _v14_line((xx + 18, y + h - 36, colw - 36, 22), key, col, n=40)
        pygame.draw.line(screen, C.BORDER, (x + colw * (i + 1), y + 14), (x + colw * (i + 1), y + h - 14), 1)
    _v12_pressure((x + 2 * colw + 1, y, colw - 1, h))

def _v12_pressure(rect):
    x, y, w, h = rect
    val = pressure_disp()
    unit = pressure_unit_lbl()
    dig = wx.pressure_digits(db.get_setting('pressure_unit', 'hpa'))
    text_at(screen, T('pressure'), FNT_SMALL, C.TEXT2, x + 16, y + 14, 'tl')
    GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, x + 16, y + 46, 32, 16, C.WHITE, C.TEXT2, w - 96)
    tr, tc = _trend_short('pressure', 1)
    text_at(screen, tr if tr and tr != '→' else T('stable'), FNT_TINY, tc, x + 16, y + h - 34, 'tl')
    cx, cy = x + w - 62, y + h - 46
    rr = 44
    for a in range(205, 336, 8):
        rad = math.radians(a)
        p1 = (cx + int(math.cos(rad) * rr), cy + int(math.sin(rad) * rr))
        p2 = (cx + int(math.cos(rad) * (rr - 9)), cy + int(math.sin(rad) * (rr - 9)))
        pygame.draw.line(screen, C.PURPLE if a < 270 else C.BLUE, p1, p2, 2)
    # стрілка за станційним тиском у нормалізованому діапазоні 950..1050 hPa
    praw = cget('pressure')
    try:
        frac = max(0.0, min(1.0, (float(praw) - 950.0) / 100.0))
    except Exception:
        frac = 0.5
    ang = math.radians(205 + frac * 130)
    end = (cx + int(math.cos(ang) * (rr - 15)), cy + int(math.sin(ang) * (rr - 15)))
    pygame.draw.line(screen, C.WHITE, (cx, cy), end, 4)
    pygame.draw.circle(screen, C.WHITE, (cx, cy), 5)

# ── Спільна бокова панель ─────────────────────────────────────────────────────

def _sidebar(active_key):
    left = 248
    fill_rect(screen, C.SIDEBAR, (0, 0, left, C.H), radius=0)
    pygame.draw.line(screen, C.BORDER, (left, 0), (left, C.H), 1)
    text_at(screen, '≋ AIRSTATION', FNT_TITLE, C.WHITE, 22, 26, 'tl')
    nav = [('__main__', '⌂', T('nav_home')), ('__graphs__', '▥', T('nav_graphs')),
           ('__data__', '▦', T('nav_data')), ('__menu__', '⚙', T('nav_settings')),
           ('__about__', 'ⓘ', T('nav_about'))]
    yy = 94
    for key, ico, lab in nav:
        rect = pygame.Rect(14, yy, left - 28, 56)
        active = (key == active_key)
        fill_rect(screen, C.ACCENT_D if active else C.SIDEBAR, rect, radius=12)
        if active:
            stroke_rect(screen, C.ACCENT, rect, 1, radius=12)
        text_at(screen, ico, FNT_MED, C.BLUE if active else C.TEXT2, 42, yy + 28, 'mc')
        text_at(screen, lab, FNT_SMALL, C.WHITE if active else C.TEXT2, 72, yy + 28, 'ml')
        MAIN_RECTS[key] = rect
        yy += 68
    exit_rect = pygame.Rect(20, C.H - 160, left - 40, 56)
    fill_rect(screen, (48, 14, 18), exit_rect, radius=12)
    stroke_rect(screen, C.RED, exit_rect, 2, radius=12)
    text_at(screen, '↪  ' + T('nav_exit'), FNT_SMALL, C.RED, exit_rect.centerx, exit_rect.centery, 'mc')
    MAIN_RECTS['__exit__'] = exit_rect
    now = datetime.now()
    text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, 24, C.H - 82, 'tl')
    text_at(screen, now.strftime('%d.%m.%Y'), FNT_TINY, C.TEXT2, 24, C.H - 54, 'tl')
    _net_indicator(24, C.H - 30)
    text_at(screen, 'Ver. 6.22', FNT_TINY, C.MUTED, left - 24, C.H - 30, 'tr')
    return left

def _pull_tab():
    fill_rect(screen, C.ACCENT_D, (0, 0, 6, C.H), radius=0)
    th = 96; ty = C.H // 2 - th // 2
    fill_rect(screen, C.ACCENT_D, (0, ty, 16, th), radius=8)
    text_at(screen, '›', FNT_BIG, C.ACCENT, 8, C.H // 2, 'mc')

# ── Головний екран (air) з боксами за вибором ─────────────────────────────────

def draw_main():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    ah = _auto_hide_enabled()
    revealed = _ui_shown[0] or not ah
    sidebar_shown = revealed
    header_shown = _header_pref() and revealed
    left = _sidebar('__main__') if sidebar_shown else 0

    now = datetime.now()
    rx = left + 18
    rw = C.W - rx - 16

    if header_shown:
        text_at(screen, T('home_title'), FNT_TITLE, C.WHITE, rx, 14, 'tl')
        ok_any = any(S.REGISTRY[k].online for k in ['bmp280', 'scd41', 'sgp41', 'sps30'])
        st_col = C.GREEN if ok_any else C.RED
        r = text_at(screen, T('online') if ok_any else T('offline'), FNT_SMALL, st_col, C.W - 64, 22, 'tr')
        pygame.draw.circle(screen, st_col, (r.left - 16, r.centery), 7)
        top = 58
    else:
        top = 14

    status_h = 22; env_h = 152; metric_h = 168; gap = 12
    clockw = 330
    _v12_env_card((rx, top, rw - clockw - 14, env_h))
    _v12_clock((rx + rw - clockw, top, clockw, env_h))

    y2 = top + env_h + gap
    cardw = (rw - 2 * gap) // 3
    boxes = [db.get_setting('box1', 'co2'), db.get_setting('box2', 'voc_index'),
             db.get_setting('box3', 'nox_index')]
    for i, bkey in enumerate(boxes):
        rct = (rx + i * (cardw + gap), y2, cardw, metric_h)
        _metric_box(rct, bkey)
        MAIN_RECTS[bkey] = pygame.Rect(rct)

    y3 = y2 + metric_h + gap
    pmw = 432
    pm_h = C.H - y3 - status_h - 8
    pmr = (rx, y3, pmw, pm_h)
    gr = (rx + pmw + 14, y3, rw - pmw - 14, pm_h)
    _v12_pm(pmr); _v12_graph(gr, db.get_setting('main_graph', 'co2'))
    for k in ['pm1_0', 'pm2_5', 'pm4_0', 'pm10']:
        MAIN_RECTS[k] = pygame.Rect(pmr)

    yb = C.H - 6
    r = text_at(screen, T('last_update'), FNT_TINY, C.MUTED, rx + 6, yb, 'bl')
    r = text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, r.right + 10, yb, 'bl')
    r = text_at(screen, T('poll_int'), FNT_TINY, C.MUTED, r.right + 40, yb, 'bl')
    r = text_at(screen, f"{db.get_setting('poll_sec', str(C.POLL_INTERVAL))} {T('sec')}", FNT_TINY, C.TEXT2, r.right + 10, yb, 'bl')
    r = text_at(screen, T('main_graph'), FNT_TINY, C.MUTED, r.right + 40, yb, 'bl')
    text_at(screen, _glabel(db.get_setting('main_graph', 'co2')), FNT_TINY, C.TEXT2, r.right + 10, yb, 'bl')

    if not sidebar_shown:
        _pull_tab()
    pygame.display.update()

# ══════════════════════════════════════════════════════════════════════════════
#  Метеостанція (адаптація дизайну старого проєкту 800×480 на 1280×720)
# ══════════════════════════════════════════════════════════════════════════════

def _draw_moon(cx, cy, r, illum, waxing):
    pygame.draw.circle(screen, (18, 24, 40), (cx, cy), r + 3)
    pygame.draw.circle(screen, (60, 66, 84), (cx, cy), r)          # тіньова частина
    light = (232, 232, 214)
    for yy in range(-r, r + 1):
        hw = int(math.sqrt(max(0, r * r - yy * yy)))
        tx = int(hw * (2 * illum - 1))
        if waxing:
            x0, x1 = tx, hw
        else:
            x0, x1 = -hw, -tx
        if x1 > x0:
            pygame.draw.line(screen, light, (cx + x0, cy + yy), (cx + x1, cy + yy))
    pygame.draw.circle(screen, (90, 96, 120), (cx, cy), r, 1)

def _draw_wx_icon(cx, cy, s, code):
    sun = (250, 204, 21); cloud = (200, 212, 232); dark = (120, 132, 150)
    if code in ('sun', 'partly'):
        r = int(s * 0.5)
        ox, oy = (cx - int(s * 0.25), cy - int(s * 0.25)) if code == 'partly' else (cx, cy)
        for a in range(0, 360, 45):
            rad = math.radians(a)
            pygame.draw.line(screen, sun,
                             (ox + int(math.cos(rad) * r * 1.25), oy + int(math.sin(rad) * r * 1.25)),
                             (ox + int(math.cos(rad) * r * 1.7), oy + int(math.sin(rad) * r * 1.7)), 3)
        pygame.draw.circle(screen, sun, (ox, oy), r)
    if code in ('partly', 'cloud', 'rain', 'storm'):
        cyy = cy + int(s * 0.15)
        pygame.draw.circle(screen, cloud, (cx - int(s * 0.35), cyy), int(s * 0.32))
        pygame.draw.circle(screen, cloud, (cx + int(s * 0.15), cyy - int(s * 0.12)), int(s * 0.40))
        pygame.draw.circle(screen, cloud, (cx + int(s * 0.5), cyy), int(s * 0.30))
        pygame.draw.rect(screen, cloud, (cx - int(s * 0.6), cyy, int(s * 1.2), int(s * 0.35)), border_radius=8)
    if code in ('rain', 'storm'):
        for dx in (-0.35, 0.0, 0.35):
            x0 = cx + int(s * dx)
            pygame.draw.line(screen, C.BLUE, (x0, cy + int(s * 0.6)), (x0 - 6, cy + int(s * 0.85)), 3)
    if code == 'storm':
        pygame.draw.polygon(screen, sun, [(cx, cy + int(s * 0.55)), (cx - 10, cy + int(s * 0.85)),
                                          (cx, cy + int(s * 0.8)), (cx - 6, cy + int(s * 1.05))])

def _wx_forecast():
    hrs = 3
    try:
        rows = db.query('pressure', hrs) if not args.nodb else []
    except Exception:
        rows = []
    if not rows:
        vals = _hist_values('pressure', 200)
        now = time.time()
        try:
            step = max(1, int(float(db.get_setting('poll_sec', str(C.POLL_INTERVAL)))))
        except Exception:
            step = C.POLL_INTERVAL
        rows = [(now - (len(vals) - 1 - i) * step, v) for i, v in enumerate(vals)]
    return wx.forecast(rows)

def draw_weather():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    ah = _auto_hide_enabled()
    revealed = _ui_shown[0] or not ah
    sidebar_shown = revealed
    left = _sidebar('__main__') if sidebar_shown else 0
    rx = left + 18
    rw = C.W - rx - 16
    cxmid = rx + rw // 2
    now = datetime.now()

    # ── Місяць (угорі по центру) ──
    age, illum, idx = wx.moon_phase()
    waxing = age < wx.SYNODIC / 2
    mx, my = cxmid - 150, 88
    _draw_moon(mx, my, 46, illum, waxing)
    text_at(screen, wx.moon_name(idx, i18n.get_lang()), FNT_SMALL, C.TEXT2, mx, my + 62, 'mc')
    text_at(screen, f"{T('wx_moon')} {int(round(age)) + 1}", FNT_TINY, C.MUTED, mx, my + 84, 'mc')

    # ── Сонце: схід/захід ──
    try:
        tz = -time.timezone / 3600.0 + (1 if time.localtime().tm_isdst else 0)
    except Exception:
        tz = 2.0
    try:
        lat = float(db.get_setting('lat', '48.14')); lon = float(db.get_setting('lon', '11.68'))
    except Exception:
        lat, lon = 48.14, 11.68
    sr, ss = wx.sun_times(lat, lon, now, tz)
    sxx = cxmid + 120
    _draw_wx_icon(sxx, my, 42, 'sun')
    text_at(screen, f"{T('wx_sunrise')}  {sr.strftime('%H:%M') if sr else '--:--'}", FNT_SMALL, C.YELLOW, sxx + 60, my - 14, 'ml')
    text_at(screen, f"{T('wx_sunset')}  {ss.strftime('%H:%M') if ss else '--:--'}", FNT_SMALL, C.ORANGE, sxx + 60, my + 14, 'ml')

    # ── Великий годинник (центр) ──
    text_at(screen, now.strftime('%H:%M'), FNT_CLOCK, C.WHITE, cxmid, 168, 'mc')
    text_at(screen, f"{i18n.weekdays()[now.weekday()]}, {now.strftime('%d.%m.%Y')}",
            FNT_MED, C.TEXT2, cxmid, 268, 'mc')

    # ── Внутрішній блок (ліворуч) ──
    cardw = (rw - 24) // 2
    yb = 320
    inr = (rx, yb, cardw, 168)
    _v12_card(inr, T('wx_indoor'), C.CYAN)
    x, y, w, h = inr
    text_at(screen, T('lbl_temperature'), FNT_SMALL, C.MUTED, x + 20, y + 46, 'tl')
    r = text_at(screen, _v12_fmt(temp_disp('temperature'), 1), FNT_HUGE, C.WHITE, x + 20, y + 66, 'tl')
    text_at(screen, temp_unit(), FNT_SMALL, C.TEXT2, r.right + 8, r.bottom - 26, 'tl')
    text_at(screen, T('lbl_humidity'), FNT_SMALL, C.MUTED, x + w // 2 + 20, y + 46, 'tl')
    r = text_at(screen, _v12_fmt(cget('humidity'), 0), FNT_HUGE, C.WHITE, x + w // 2 + 20, y + 66, 'tl')
    text_at(screen, '%', FNT_SMALL, C.TEXT2, r.right + 8, r.bottom - 26, 'tl')

    # ── Зовнішній блок (BLE, праворуч) — заглушка ──
    outr = (rx + cardw + 24, yb, cardw, 168)
    ble_on = db.get_setting('ble_enabled', '0') == '1'  # поки що завжди off (заглушка)
    _v12_card(outr, T('wx_outdoor'), C.BORDER if not ble_on else C.GREEN)
    x, y, w, h = outr
    if not ble_on:
        # Якщо в налаштуваннях увімкнено підстановку — показуємо CO₂ замість BLE
        if db.get_setting('outdoor_fallback', '0') == '1':
            text_at(screen, 'CO₂', FNT_SMALL, C.MUTED, x + 20, y + 46, 'tl')
            r = text_at(screen, _v12_fmt(cget('co2'), 0), FNT_HUGE, C.WHITE, x + 20, y + 66, 'tl')
            text_at(screen, 'ppm', FNT_SMALL, C.TEXT2, r.right + 8, r.bottom - 26, 'tl')
        else:
            text_at(screen, '⃠', FNT_HUGE, C.MUTED, x + w // 2, y + h // 2 - 16, 'mc')
            text_at(screen, T('wx_ble_wait'), FNT_SMALL, C.MUTED, x + w // 2, y + h // 2 + 30, 'mc')
        pygame.draw.circle(screen, C.MUTED, (x + w - 30, y + 24), 7)

    # ── Прогноз + тиск (низ) ──
    fc = _wx_forecast()
    fr = (rx, yb + 184, cardw, C.H - (yb + 184) - 34)
    _v12_card(fr, T('wx_forecast'), C.PURPLE)
    x, y, w, h = fr
    _draw_wx_icon(x + 74, y + h // 2 + 6, 56, fc['icon'])
    txt = fc['text_uk'] if i18n.get_lang() == 'uk' else fc['text_en']
    # перенос тексту у два рядки
    words = txt.split(' ')
    line1, line2 = '', ''
    for wd in words:
        if len(line1) < 22:
            line1 += (' ' if line1 else '') + wd
        else:
            line2 += (' ' if line2 else '') + wd
    text_at(screen, line1, FNT_SMALL, C.TEXT2, x + 150, y + h // 2 - 16, 'ml')
    if line2:
        text_at(screen, line2, FNT_SMALL, C.TEXT2, x + 150, y + h // 2 + 12, 'ml')
    text_at(screen, f"Δ {fc['rate']:+.1f} hPa/h", FNT_TINY, C.MUTED, x + 150, y + h - 24, 'ml')

    pr = (rx + cardw + 24, yb + 184, cardw, C.H - (yb + 184) - 34)
    _v12_card(pr, T('wx_pressure'), C.BLUE)
    x, y, w, h = pr
    dig = wx.pressure_digits(db.get_setting('pressure_unit', 'hpa'))
    r = text_at(screen, _v12_fmt(pressure_disp(), dig), FNT_HUGE, C.WHITE, x + 24, y + h // 2 - 24, 'tl')
    text_at(screen, pressure_unit_lbl(), FNT_SMALL, C.TEXT2, r.right + 10, r.bottom - 26, 'tl')
    tr, tc = _trend_short('pressure', 1)
    text_at(screen, tr if tr and tr != '→' else T('stable'), FNT_SMALL, tc, x + 24, y + h - 34, 'tl')
    _v14_line((x + w - 200, y + 40, 180, h - 70), 'pressure', C.BLUE, n=60)

    if not sidebar_shown:
        _pull_tab()
    pygame.display.update()

# ══════════════════════════════════════════════════════════════════════════════
#  Меню: вкладка "Вигляд" (+режим екрана, +бокси) і "Калібр."
# ══════════════════════════════════════════════════════════════════════════════

def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14 = []; _menu_buttons_v13 = []; _menu_source_buttons = []
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, T('menu_title'), FNT_TITLE, C.WHITE, 176, 16, 'tl')
    text_at(screen, T('menu_sub'), FNT_TINY, C.MUTED, 176, 52, 'tl')
    tx = 150
    for key, _lab in TABS:
        rect = pygame.Rect(tx, 92, 148, 50)
        _menu_buttons_v14.append(('tab:' + key, rect))
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        text_at(screen, T('tab_' + key), FNT_SMALL, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        tx += 158
    tab = _menu_tab[0]
    if tab == 'general':
        _draw_menu_general_v14()
    elif tab == 'display':
        _draw_menu_display_v14()
    elif tab == 'calib':
        _draw_menu_calib_v14()
    elif tab == 'sensors':
        _draw_menu_sensors_v14()
    elif tab == 'time':
        _draw_menu_time_v14()
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    pygame.display.update()
    return _menu_buttons_v14

def _draw_menu_display_v14():
    x, y = 150, 158
    _v12_card((x, y, 600, 148), T('card_autohide'), C.ACCENT)
    _seg_toggle(x + 24, y + 54, 220, 50, [('1', T('opt_on')), ('0', T('opt_off'))],
                db.get_setting('auto_hide', '1'), 'auto_hide')
    text_at(screen, T('card_hidesec'), FNT_TINY, C.MUTED, x + 280, y + 44, 'tl')
    try: hs = int(float(db.get_setting('hide_sec', '10')))
    except Exception: hs = 10
    text_at(screen, str(hs), FNT_BIG, C.WHITE, x + 452, y + 58, 'mc')
    _v14_button('hide-', (x + 288, y + 60, 56, 44), C.ORANGE, '−')
    _v14_button('hide+', (x + 500, y + 60, 56, 44), C.GREEN, '+')

    _v12_card((770, y, 380, 148), T('card_header'), C.CYAN)
    _seg_toggle(794, y + 54, 330, 50, [('1', T('opt_show')), ('0', T('opt_hide'))],
                db.get_setting('show_header', '1'), 'show_header')

    y2 = y + 166
    _v12_card((x, y2, 600, 148), T('card_mgstyle'), C.PURPLE)
    _seg_toggle(x + 24, y2 + 54, 550, 54, [('bars', T('style_bars')), ('gauge', T('style_gauge'))],
                db.get_setting('main_graph_style', 'bars'), 'mgstyle')

    _v12_card((770, y2, 380, 148), T('card_metricstyle'), C.GREEN)
    _seg_toggle(794, y2 + 54, 330, 54, [('bars', T('style_bars')), ('gradient', T('style_gradient'))],
                db.get_setting('metric_style', 'bars'), 'metricstyle')

    y3 = y2 + 166
    _v12_card((x, y3, 380, 148), T('card_screen'), C.YELLOW)
    _seg_toggle(x + 24, y3 + 54, 330, 54, [('air', T('screen_air')), ('wx', T('screen_wx'))],
                db.get_setting('screen_mode', 'air'), 'screen')

    _v12_card((550, y3, 600, 148), T('card_boxes'), C.BLUE)
    labels = {'co2': 'CO₂', 'voc_index': 'VOC', 'nox_index': 'NOx', 'eco2': 'eCO₂',
              'aqi': 'AQI', 'iaq': 'IAQ', 'pm2_5': 'PM2.5', 'pm10': 'PM10',
              'temperature': 'Темп', 'humidity': 'Вол'}
    for i, setkey in enumerate(['box1', 'box2', 'box3']):
        cur = db.get_setting(setkey, ['co2', 'voc_index', 'nox_index'][i])
        bx = 574 + i * 186
        rect = pygame.Rect(bx, y3 + 58, 172, 60)
        _menu_buttons_v14.append(('boxcycle:' + str(i + 1), rect))
        fill_rect(screen, C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.BORDER, rect, 1, radius=9)
        text_at(screen, f'{i + 1}', FNT_TINY, C.MUTED, bx + 10, y3 + 64, 'tl')
        text_at(screen, labels.get(cur, cur), FNT_MED, C.WHITE, rect.centerx + 6, rect.centery + 4, 'mc')
        text_at(screen, '›', FNT_SMALL, C.ACCENT, bx + 158, y3 + 64, 'tr')
    text_at(screen, T('boxes_hint'), FNT_TINY, C.MUTED, 550, y3 + 128, 'tl')

    _v14_button('Save', (C.W - 168, y + 46, 150, 54), C.GREEN, T('save'))

def _draw_menu_calib_v14():
    x, y = 150, 158
    _v12_card((x, y, 640, 300), T('card_calib'), C.ACCENT)
    rows = [('cal_temperature', T('cal_temp'), '°C', 0.1, 1),
            ('cal_humidity', T('cal_hum'), '%', 1, 0),
            ('cal_pressure', T('cal_pres'), 'hPa', 0.1, 1),
            ('cal_co2', T('cal_co2'), 'ppm', 5, 0),
            ('cal_voc_index', T('cal_voc'), 'idx', 1, 0),
            ('cal_nox_index', T('cal_nox'), 'idx', 1, 0)]
    yy = y + 48
    for setk, lab, unit, step, dig in rows:
        try: cur = float(db.get_setting(setk, '0'))
        except Exception: cur = 0.0
        text_at(screen, lab, FNT_SMALL, C.TEXT2, x + 20, yy + 10, 'tl')
        text_at(screen, f'{cur:+.{dig}f} {unit}', FNT_SMALL, C.WHITE, x + 250, yy + 10, 'tl')
        _v14_button(setk + ':-', (x + 430, yy, 56, 38), C.ORANGE, '−')
        _v14_button(setk + ':+', (x + 500, yy, 56, 38), C.GREEN, '+')
        yy += 42

    _v12_card((810, y, 340, 145), T('card_units'), C.CYAN)
    text_at(screen, T('unit_temp'), FNT_TINY, C.MUTED, 834, y + 42, 'tl')
    _seg_toggle(834, y + 62, 300, 32, [('c', '°C'), ('f', '°F')], db.get_setting('temp_unit', 'c'), 'tempunit')
    text_at(screen, T('unit_pres'), FNT_TINY, C.MUTED, 834, y + 100, 'tl')
    _seg_toggle(834, y + 120, 300, 32, [('hpa', 'hPa'), ('mmhg', 'мм'), ('kpa', 'kPa')],
                db.get_setting('pressure_unit', 'hpa'), 'presunit')

    _v12_card((810, y + 158, 340, 142), T('card_presmode'), C.PURPLE)
    _seg_toggle(834, y + 200, 300, 40, [('abs', T('pres_abs')), ('sea', T('pres_sea'))],
                db.get_setting('pressure_mode', 'abs'), 'presmode')
    try: alt = int(float(db.get_setting('altitude_m', '520')))
    except Exception: alt = 520
    text_at(screen, f"{T('altitude')}: {alt}", FNT_SMALL, C.TEXT2, 834, y + 252, 'tl')
    _v14_button('alt-', (1010, y + 248, 56, 38), C.ORANGE, '−')
    _v14_button('alt+', (1080, y + 248, 56, 38), C.GREEN, '+')

    _v14_button('Save', (x, y + 320, 200, 50), C.GREEN, T('save'))

# ── Обробник кліків меню (додано калібровку/одиниці/режим/бокси) ──────────────

def menu_hit(pos, buttons):
    global state, chart_key
    if pygame.Rect(2, 2, 170, 72).collidepoint(pos):
        state = State.MAIN; return
    for label, rect in list(_menu_buttons_v14):
        if not pygame.Rect(rect).collidepoint(pos):
            continue
        # калібровка
        if label.startswith('cal_') and (label.endswith(':-') or label.endswith(':+')):
            setk = label[:-2]; op = label[-1]
            step = {'cal_temperature': 0.1, 'cal_humidity': 1, 'cal_pressure': 0.1,
                    'cal_co2': 5, 'cal_voc_index': 1, 'cal_nox_index': 1}.get(setk, 1)
            try: cur = float(db.get_setting(setk, '0'))
            except Exception: cur = 0.0
            cur += step if op == '+' else -step
            db.set_setting(setk, f'{cur:.2f}'); return
        if label.startswith('tempunit:'): db.set_setting('temp_unit', label.split(':', 1)[1]); return
        if label.startswith('presunit:'): db.set_setting('pressure_unit', label.split(':', 1)[1]); return
        if label.startswith('presmode:'): db.set_setting('pressure_mode', label.split(':', 1)[1]); return
        if label == 'alt-':
            try: a = int(float(db.get_setting('altitude_m', '520')))
            except Exception: a = 520
            db.set_setting('altitude_m', str(max(0, a - 10))); return
        if label == 'alt+':
            try: a = int(float(db.get_setting('altitude_m', '520')))
            except Exception: a = 520
            db.set_setting('altitude_m', str(min(4000, a + 10))); return
        if label.startswith('screen:'): db.set_setting('screen_mode', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('boxcycle:'):
            i = int(label.split(':', 1)[1]); setk = 'box' + str(i)
            cur = db.get_setting(setk, ['co2', 'voc_index', 'nox_index'][i - 1])
            try: nxt = METRIC_ORDER[(METRIC_ORDER.index(cur) + 1) % len(METRIC_ORDER)]
            except ValueError: nxt = METRIC_ORDER[0]
            db.set_setting(setk, nxt); return
        # вигляд
        if label.startswith('auto_hide:'): db.set_setting('auto_hide', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('show_header:'): db.set_setting('show_header', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('mgstyle:'): db.set_setting('main_graph_style', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('metricstyle:'): db.set_setting('metric_style', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label == 'hide-':
            try: hs = int(float(db.get_setting('hide_sec', '10')))
            except Exception: hs = 10
            db.set_setting('hide_sec', str(max(3, hs - 1))); return
        if label == 'hide+':
            try: hs = int(float(db.get_setting('hide_sec', '10')))
            except Exception: hs = 10
            db.set_setting('hide_sec', str(min(120, hs + 1))); return
        # існуючі
        if label.startswith('tab:'):
            _menu_tab[0] = label.split(':', 1)[1]; db.set_setting('menu_tab', _menu_tab[0]); return
        if label.startswith('lang:'):
            i18n.set_lang(label.split(':', 1)[1]); db.set_setting('lang', i18n.get_lang()); _menu_msg[0] = T('saved'); return
        if label == 'Save':
            db.set_setting('i2c_bus', str(_menu_bus[0])); db.set_setting('poll_sec', str(_menu_poll[0]))
            db.set_setting('graph_hours', str(_menu_hours[0]))
            db.set_setting('temp_source', S.SOURCE_MAP.get('temperature', 'bmp280'))
            db.set_setting('lang', i18n.get_lang()); db.set_setting('time_mode', _time_mode[0])
            db.set_setting('manual_hour', str(_manual_h[0])); db.set_setting('manual_min', str(_manual_m[0]))
            db.set_setting('manual_day', str(_manual_d[0])); db.set_setting('manual_month', str(_manual_mo[0]))
            db.set_setting('manual_year', str(_manual_y[0]))
            _menu_msg[0] = T('saved'); return
        if label == 'bus-': _menu_bus[0] = max(0, _menu_bus[0] - 1); return
        if label == 'bus+': _menu_bus[0] = min(9, _menu_bus[0] + 1); return
        if label == 'poll-': _menu_poll[0] = max(1, _menu_poll[0] - 1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label == 'poll+': _menu_poll[0] = min(3600, _menu_poll[0] + 1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label.startswith('graph:'): _menu_hours[0] = int(label.split(':')[1]); db.set_setting('graph_hours', str(_menu_hours[0])); return
        if label.startswith('main_graph:'): db.set_setting('main_graph', label.split(':', 1)[1]); return
        if label.startswith('temp_source:'):
            src = label.split(':', 1)[1]; S.SOURCE_MAP['temperature'] = src
            db.set_setting('temp_source', src); _menu_msg[0] = 'Temperature <- ' + src.upper(); return
        if label == 'Scan I2C': scan_result.clear(); state = State.I2CSCAN; return
        if label == 'Restart SCD41':
            def _do_scd():
                _menu_msg[0] = 'Restarting SCD41...'
                try:
                    S.REGISTRY['scd41'].online = False
                    ok = S.restart_scd41('manual menu')
                    _menu_msg[0] = 'SCD41 OK' if ok else 'SCD41 still OFF'
                except Exception as e: _menu_msg[0] = 'SCD err: ' + str(e)[:20]
            threading.Thread(target=_do_scd, daemon=True).start(); return
        if label == 'Restart SPS30':
            def _do_sps():
                _menu_msg[0] = 'Restarting SPS30...'
                try:
                    S.REGISTRY['sps30'].online = False
                    ok = S.restart_sps30(_menu_bus[0])
                    _menu_msg[0] = 'SPS30 OK' if ok else 'SPS30 OFF'
                except Exception as e: _menu_msg[0] = 'SPS err: ' + str(e)[:20]
            threading.Thread(target=_do_sps, daemon=True).start(); return
        if label == 'Purge DB': db.purge(7); _menu_msg[0] = 'DB purged'; return
        if label.startswith('time:'): _set_time_mode(label.split(':', 1)[1]); return
        if label in ['year-', 'year+', 'month-', 'month+', 'day-', 'day+', 'hour-', 'hour+', 'min-', 'min+']:
            fields = {'year': (_manual_y, 2020, 2099), 'month': (_manual_mo, 1, 12), 'day': (_manual_d, 1, 31),
                      'hour': (_manual_h, 0, 23), 'min': (_manual_m, 0, 59)}
            name = label[:-1]; op = label[-1]; ref, lo, hi = fields[name]
            ref[0] = max(lo, min(hi, ref[0] + (1 if op == '+' else -1))); return


# ══════════════════════════════════════════════════════════════════════════════
#  v19 — три метео-дизайни (1/2/4) з перелистуванням, інтернет-індикатор і
#        позначки інтернет-даних, конфігуровані бокси/панелі, довідка з прокруткою.
# ══════════════════════════════════════════════════════════════════════════════

SCREENS = ['air', 'wx1', 'wx2', 'wx4', 'wx']
_SCREEN_NAMES = {'air': 'Станція повітря', 'wx1': 'Метео 1', 'wx2': 'Прогноз (Метео 2)',
                 'wx4': 'Метео 4', 'wx': 'Метео класик'}

def _page_screen(delta):
    sid = db.get_setting('screen_id', 'air')
    try: i = SCREENS.index(sid)
    except ValueError: i = 0
    db.set_setting('screen_id', SCREENS[(i + delta) % len(SCREENS)])
    _ui_last_touch[0] = time.time()

def _draw_current_screen():
    sid = db.get_setting('screen_id', 'air')
    {'air': draw_main, 'wx1': draw_wx1, 'wx2': draw_wx2, 'wx4': draw_wx4,
     'wx': draw_weather}.get(sid, draw_main)()

# ── Довільні шрифти (з курсивом) ──────────────────────────────────────────────
_WF = {}
def _wf(size, bold=False, italic=False):
    k = (size, bold, italic)
    if k not in _WF:
        got = None
        for name in ['dejavusans', 'freesans', 'liberationsans', 'arial', '']:
            try:
                f = pygame.font.SysFont(name, size, bold=bold, italic=italic)
                if f: got = f; break
            except Exception: pass
        _WF[k] = got or pygame.font.Font(None, size + 4)
    return _WF[k]

def _t(string, font, col, x, y, a='tl'):
    return text_at(screen, string, font, col, x, y, a)

# ── Інтернет: індикатор і позначка ────────────────────────────────────────────
def _net_online():
    try: return net.is_online()
    except Exception: return False

def _net_mark(x, y, r=6):
    """Малесенька «глобус»-позначка біля даних з інтернету (за налаштуванням)."""
    if db.get_setting('show_net_mark', '1') != '1':
        return
    pygame.draw.circle(screen, C.BLUE, (x, y), r, 1)
    pygame.draw.line(screen, C.BLUE, (x - r, y), (x + r, y), 1)
    pygame.draw.line(screen, C.BLUE, (x, y - r), (x, y + r), 1)
    pygame.draw.arc(screen, C.BLUE, (x - r + 2, y - r, 2 * (r - 2), 2 * r), math.radians(90), math.radians(270), 1)

def _net_indicator(x, y):
    """Індикатор мережі: стовпчики сигналу + підпис. (x, y) — базова лінія знизу."""
    on = _net_online()
    col = C.GREEN if on else C.MUTED
    for i, bh in enumerate((6, 10, 14)):
        bx = x + i * 7
        c = col if on else C.BORDER
        pygame.draw.rect(screen, c, (bx, y - bh, 5, bh), border_radius=1)
    if not on:
        pygame.draw.line(screen, C.RED, (x - 2, y - 16), (x + 20, y + 2), 2)
    text_at(screen, 'online' if on else 'offline', FNT_TINY, col, x + 30, y - 7, 'ml')

# ── Дрібні векторні іконки для метео-екранів ──────────────────────────────────
def _ic_thermo(cx, cy, col=C.CYAN):
    pygame.draw.rect(screen, col, (cx - 5, cy - 22, 10, 30), border_radius=5, width=3)
    pygame.draw.circle(screen, col, (cx, cy + 14), 10); pygame.draw.circle(screen, C.RED, (cx, cy + 14), 5)
    pygame.draw.line(screen, C.RED, (cx, cy + 14), (cx, cy - 8), 4)
def _ic_drop(cx, cy, col=C.BLUE):
    pygame.draw.polygon(screen, col, [(cx, cy - 22), (cx + 15, cy + 8), (cx - 15, cy + 8)])
    pygame.draw.circle(screen, col, (cx, cy + 8), 15); pygame.draw.circle(screen, (150, 200, 255), (cx - 4, cy + 6), 4)
def _ic_gauge(cx, cy, col=C.PURPLE):
    pygame.draw.arc(screen, col, (cx - 20, cy - 16, 40, 40), math.radians(20), math.radians(160), 4)
    pygame.draw.line(screen, C.WHITE, (cx, cy + 4), (cx + 10, cy - 10), 3); pygame.draw.circle(screen, C.WHITE, (cx, cy + 4), 3)
def _ic_co2(cx, cy, col=C.GREEN):
    pygame.draw.circle(screen, col, (cx - 10, cy), 11); pygame.draw.circle(screen, col, (cx + 6, cy - 6), 14)
    pygame.draw.circle(screen, col, (cx + 16, cy), 10); pygame.draw.rect(screen, col, (cx - 14, cy, 34, 12), border_radius=6)
    screen.blit(_wf(12, True).render('CO₂', True, (10, 20, 15)), (cx - 12, cy - 6))
def _ic_wind(cx, cy, col=C.TEXT2):
    for i, yy in enumerate((-8, 0, 8)):
        pygame.draw.line(screen, col, (cx - 16, cy + yy), (cx + 6 + i * 2, cy + yy), 3)
        pygame.draw.circle(screen, col, (cx + 8 + i * 2, cy + yy), 4, 2)
def _ic_pin(cx, cy, col=C.RED):
    pygame.draw.circle(screen, col, (cx, cy - 4), 8)
    pygame.draw.polygon(screen, col, [(cx - 8, cy - 1), (cx + 8, cy - 1), (cx, cy + 12)])
    pygame.draw.circle(screen, C.WHITE, (cx, cy - 4), 3)
def _sun_icon(cx, cy, r, col=C.YELLOW):
    for a in range(0, 360, 45):
        rad = math.radians(a)
        pygame.draw.line(screen, col, (cx + int(math.cos(rad) * r * 1.3), cy + int(math.sin(rad) * r * 1.3)),
                         (cx + int(math.cos(rad) * r * 1.75), cy + int(math.sin(rad) * r * 1.75)), 3)
    pygame.draw.circle(screen, col, (cx, cy), r)
def _sunrise_icon(cx, cy, up=True, col=C.YELLOW):
    for a in range(200, 341, 35):
        rad = math.radians(a)
        pygame.draw.line(screen, col, (cx + int(math.cos(rad) * 16), cy + int(math.sin(rad) * 16)),
                         (cx + int(math.cos(rad) * 24), cy + int(math.sin(rad) * 24)), 3)
    pygame.draw.circle(screen, col, (cx, cy), 12)
    pygame.draw.line(screen, C.TEXT2, (cx - 26, cy + 8), (cx + 26, cy + 8), 3)
    ay = cy - 22 if up else cy + 22; d = -1 if up else 1
    pygame.draw.line(screen, col, (cx, cy - 2 * d), (cx, ay), 3)
    pygame.draw.polygon(screen, col, [(cx, ay), (cx - 5, ay + 6 * d), (cx + 5, ay + 6 * d)])

def _grad_bar_frac(rect, frac):
    x, y, w, h = rect
    for i in range(w):
        pygame.draw.line(screen, _grad_color(i / max(w - 1, 1)), (x + i, y), (x + i, y + h))
    stroke_rect(screen, C.BORDER, rect, 1, radius=6)
    mx = x + int(w * max(0, min(1, frac)))
    pygame.draw.polygon(screen, C.PURPLE, [(mx, y + h + 2), (mx - 7, y + h + 14), (mx + 7, y + h + 14)])

def _uv_badge(rect, uv, label, est=False):
    x, y, w, h = rect
    for lo, hi, col in [(0, 2, C.GREEN), (3, 5, C.YELLOW), (6, 7, C.ORANGE), (8, 10, C.RED), (11, 13, C.PURPLE)]:
        bx = x + 18; bw = w - 36
        pygame.draw.rect(screen, col, (bx + int(bw * lo / 13), y + h - 30, int(bw * (hi + 1) / 13) - int(bw * lo / 13) - 3, 14), border_radius=4)
    if uv is not None:
        px = x + 18 + int((w - 36) * (uv + 0.5) / 13)
        pygame.draw.polygon(screen, C.WHITE, [(px, y + h - 36), (px - 6, y + h - 46), (px + 6, y + h - 46)])
    text_at(screen, 'УФ' if i18n.get_lang() == 'uk' else 'UV', FNT_SMALL, C.MUTED, x + 22, y + 16, 'tl')
    text_at(screen, ('—' if uv is None else str(uv)) + ('~' if est else ''), _wf(48, True), C.WHITE, x + 22, y + 40, 'tl')
    text_at(screen, label, FNT_SMALL, C.TEXT2, x + w - 18, y + 34, 'tr')

# ── Спільні метео-дані ────────────────────────────────────────────────────────
def _wx_tz():
    try: return -time.timezone / 3600.0 + (1 if time.localtime().tm_isdst else 0)
    except Exception: return 2.0
def _wx_latlon():
    try: return float(db.get_setting('lat', '48.14')), float(db.get_setting('lon', '11.68'))
    except Exception: return 48.14, 11.68
def _wx_sun():
    lat, lon = _wx_latlon(); return wx.sun_times(lat, lon, datetime.now(), _wx_tz())
def _wx_uv():
    """(uv, is_estimate). З інтернету якщо є, інакше офлайн-оцінка."""
    d = net.get()
    if d.get('uv') is not None:
        return int(round(d['uv'])), False
    sr, ss = _wx_sun()
    return wx.uv_estimate(datetime.now(), sr, ss), True
def _wx_wind():
    d = net.get(); return d.get('wind_kmh')
def _pdig():
    return wx.pressure_digits(db.get_setting('pressure_unit', 'hpa'))

def _wx_overlay(sidebar_shown):
    if sidebar_shown:
        _sidebar('__main__')
    else:
        _pull_tab()
    # маркер поточного дизайну + інтернет-індикатор (правий низ)
    _net_indicator(C.W - 96, 26)


# ── Графік тиску 24 год + тренд по 3 год (для дизайнів 1 і 4) ──────────────────
def _wx_pgraph(rect):
    x, y, w, h = rect
    _v12_card(rect, 'Тиск за 24 години' if i18n.get_lang() == 'uk' else 'Pressure 24h', C.BLUE)
    dig = _pdig()
    text_at(screen, f"{_v12_fmt(pressure_disp(), dig)} {pressure_unit_lbl()}  ·  Δ −2.0 / 3год",
            FNT_TINY, C.TEXT2, x + w - 18, y + 14, 'tr')
    gx, gy, gw, gh = x + 64, y + 52, w - 90, h - 150
    now, t0, rows = _window_series('pressure', 24)
    vals = [v for _, v in rows]
    if vals:
        lo, hi = min(vals) - 2, max(vals) + 2
    else:
        lo, hi = 996, 1012
    if hi - lo < 1: hi = lo + 1
    for i in range(5):
        yy = gy + gh - int(gh * i / 4)
        text_at(screen, f'{lo + (hi - lo) * i / 4:.0f}', FNT_TINY, C.MUTED, gx - 8, yy, 'mr')
        pygame.draw.line(screen, (40, 52, 74), (gx, yy), (gx + gw, yy), 1)
    span = max(now - t0, 1)
    drows = _decimate(rows, max(30, gw // 3))
    pts = [(gx + int((ts - t0) / span * gw), gy + gh - int(gh * (v - lo) / (hi - lo))) for ts, v in drows]
    if len(pts) > 1:
        pygame.draw.lines(screen, C.BLUE, False, pts, 3)
    text_at(screen, '00:00', FNT_TINY, C.MUTED, gx, gy + gh + 4, 'tl')
    text_at(screen, 'зараз' if i18n.get_lang() == 'uk' else 'now', FNT_TINY, C.MUTED, gx + gw, gy + gh + 4, 'tr')
    # тренд стовпцями по 3 год (8 стовпців)
    ty = y + h - 52
    text_at(screen, 'Тренд — кожен стовпець = 3 год' if i18n.get_lang() == 'uk' else 'Trend — 3h each',
            FNT_TINY, C.MUTED, gx, ty - 20, 'tl')
    nb = 8; bw = (gw - 7 * 8) // nb
    for b in range(nb):
        b0 = t0 + b * 3 * 3600; b1 = b0 + 3 * 3600
        seg = [v for ts, v in rows if b0 <= ts < b1]
        if len(seg) < 2:
            continue
        d = seg[-1] - seg[0]; col = C.GREEN if d >= 0 else C.RED
        bh = int(min(30, abs(d) * 10) + 3); bx = gx + b * (bw + 8); yb = ty + 16
        pygame.draw.rect(screen, col, (bx, yb - bh if d >= 0 else yb, bw, bh), border_radius=3)
        text_at(screen, f'{d:+.1f}', FNT_TINY, col, bx + bw // 2, yb + (-bh - 8 if d >= 0 else bh + 8), 'mc')

def _fc_text():
    fc = _wx_forecast()
    return fc, (fc['text_uk'] if i18n.get_lang() == 'uk' else fc['text_en'])

# ══════════════════════════════ ДИЗАЙН 1 ═════════════════════════════════════
def _outdoor_block(x, y, cw, hh, big=56):
    src = db.get_setting('outdoor_src', 'ble')
    title = ('Надворі · BLE' if src == 'ble' else 'Надворі') if i18n.get_lang() == 'uk' else ('Outdoor · BLE' if src == 'ble' else 'Outdoor')
    _v12_card((x, y, cw, hh), title, C.BORDER)
    pygame.draw.circle(screen, C.MUTED, (x + cw - 30, y + 24), 7)
    if src == 'off':
        _t('—', _wf(big, True), C.MUTED, x + cw // 2, y + hh // 2 - 16, 'mc'); return
    if src == 'co2':
        _ic_co2(x + 40, y + 60, C.MUTED); r = _t(_v12_fmt(cget('co2'), 0), _wf(big, True), C.MUTED, x + 72, y + 40, 'tl')
        _t('ppm', _wf(20), C.MUTED, r.right + 8, r.bottom - 24, 'tl')
        _t('джерело: CO₂ (немає BLE)', FNT_TINY, C.MUTED, x + 22, y + hh - 30, 'tl'); return
    _ic_thermo(x + 40, y + 62, C.MUTED); _t('13.3', _wf(big, True), C.MUTED, x + 72, y + 40, 'tl'); _t('°C', _wf(21), C.MUTED, x + 205 if big >= 56 else x + 196, y + 68, 'tl')
    _ic_drop(x + 300, y + 55, C.MUTED); _t('53', _wf(big - 16, True), C.MUTED, x + 330, y + 42, 'tl'); _t('%', _wf(18), C.MUTED, x + 400, y + 60, 'tl')
    _t('заглушка — датчик по BLE', FNT_TINY, C.MUTED, x + 22, y + hh - 30, 'tl')

def draw_wx1():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    pygame.draw.rect(screen, C.ACCENT_D, (0, 0, 6, C.H))
    now = datetime.now()
    loc = db.get_setting('loc_name', 'Munich, Bavaria')
    _ic_pin(40, 46); _t(loc, _wf(25, True), C.WHITE, 58, 34, 'tl')
    _t(now.strftime('%A, %d.%m.%Y'), _wf(19), C.TEXT2, 58, 68, 'tl')
    sr, ss = _wx_sun()
    _sunrise_icon(330, 74, True, C.YELLOW);  _t(sr.strftime('%H:%M') if sr else '--:--', _wf(22, True), C.YELLOW, 360, 66, 'ml')
    _sunrise_icon(330, 116, False, C.ORANGE); _t(ss.strftime('%H:%M') if ss else '--:--', _wf(22, True), C.ORANGE, 360, 108, 'ml')
    r = _t(now.strftime('%H:%M'), _wf(104, True), C.WHITE, 560, 30, 'tl')
    _t(now.strftime('%S'), _wf(44, True), C.ACCENT, r.right + 10, r.bottom - 50, 'tl')
    age, illum, idx = wx.moon_phase()
    _draw_moon(1000, 74, 34, illum, age < wx.SYNODIC / 2)
    _t(wx.moon_name(idx, i18n.get_lang()), _wf(19), C.TEXT2, 1044, 60, 'ml')
    _t(f'{int(illum*100)}%', _wf(17), C.MUTED, 1044, 84, 'ml')

    y = 168; cw = (C.W - 48 - 14) // 2; hh = 158
    x = 24; _v12_card((x, y, cw, hh), 'У приміщенні' if i18n.get_lang() == 'uk' else 'Indoor', C.CYAN)
    _ic_thermo(x + 40, y + 64, C.CYAN); _t(_v12_fmt(temp_disp('temperature'), 1), _wf(56, True), C.GREEN, x + 72, y + 40, 'tl')
    _t(temp_unit(), _wf(21), C.TEXT2, x + 205, y + 70, 'tl')
    _ic_drop(x + 300, y + 56, C.BLUE); _t(_v12_fmt(cget('humidity'), 0), _wf(40, True), C.WHITE, x + 330, y + 42, 'tl'); _t('%', _wf(18), C.TEXT2, x + 400, y + 62, 'tl')
    _ic_co2(x + 300, y + 112, C.GREEN); _t(_v12_fmt(cget('co2'), 0), _wf(24, True), C.ORANGE, x + 330, y + 98, 'tl'); _t('ppm CO₂', _wf(15), C.MUTED, x + 330, y + 124, 'tl')
    x = 24 + cw + 14; _outdoor_block(x, y, cw, hh, 56)

    _wx_pgraph((24, 342, 720, C.H - 342 - 20))

    rx = 760; rw = C.W - rx - 24
    _v12_card((rx, 342, rw, 116), 'Якість повітря' if i18n.get_lang() == 'uk' else 'Air quality', C.GREEN)
    aqi = derived_value('aqi'); st, sc = _metric_status('aqi', aqi)
    _t(f'AQI {_v12_fmt(aqi,0)}', _wf(28, True), C.WHITE, rx + 22, 342 + 30, 'tl'); _t(st, _wf(21), sc, rx + rw - 18, 342 + 34, 'tr')
    _grad_bar_frac((rx + 22, 342 + 68, rw - 44, 20), (aqi or 0) / 300.)
    _v12_card((rx, 474, rw, 116), 'Індекс УФ' if i18n.get_lang() == 'uk' else 'UV index', C.ORANGE)
    uv, est = _wx_uv(); _uv_badge((rx, 474, rw, 116), uv, ('приблизно' if est else 'з інтернету') if i18n.get_lang() == 'uk' else ('estimate' if est else 'internet'), est)
    if not est: _net_mark(rx + 70, 474 + 26)
    _v12_card((rx, 606, rw, C.H - 606 - 20), 'Прогноз' if i18n.get_lang() == 'uk' else 'Forecast', C.PURPLE)
    fc, ftxt = _fc_text(); _draw_wx_icon(rx + 66, 606 + 52, 50, fc['icon'])
    words = ftxt.split(' '); l1 = ''; l2 = ''
    for wd in words:
        (l1, l2) = (l1 + ' ' + wd if l1 else wd, l2) if len(l1) < 20 else (l1, l2 + ' ' + wd if l2 else wd)
    _t(l1, _wf(21), C.TEXT2, rx + 146, 606 + 40, 'ml')
    if l2: _t(l2, _wf(21), C.TEXT2, rx + 146, 606 + 68, 'ml')

    ah = _auto_hide_enabled(); _wx_overlay(_ui_shown[0] or not ah)
    pygame.display.update()

# ══════════════════════════════ ДИЗАЙН 4 ═════════════════════════════════════
def draw_wx4():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    pygame.draw.rect(screen, C.ACCENT_D, (0, 0, 6, C.H))
    now = datetime.now()
    loc = db.get_setting('loc_name', 'Munich, Bavaria')
    _ic_pin(40, 44); _t(loc, _wf(24, True), C.WHITE, 58, 30, 'tl'); _t(now.strftime('%A, %d.%m.%Y'), _wf(17), C.TEXT2, 58, 62, 'tl')
    sr, ss = _wx_sun()
    _sunrise_icon(300, 40, True, C.YELLOW);  _t(sr.strftime('%H:%M') if sr else '--:--', _wf(19, True), C.YELLOW, 330, 32, 'ml')
    _sunrise_icon(300, 82, False, C.ORANGE); _t(ss.strftime('%H:%M') if ss else '--:--', _wf(19, True), C.ORANGE, 330, 74, 'ml')
    r = _t(now.strftime('%H:%M'), _wf(80, True), C.WHITE, 440, 22, 'tl')
    _t(now.strftime('%S'), _wf(34, True), C.ACCENT, r.right + 8, r.bottom - 40, 'tl')
    # картка прогнозу МІЖ годинником і місяцем
    fc, ftxt = _fc_text()
    fcr = (r.right + 70, 20, 320, 96)
    _v12_card(fcr, None, C.PURPLE)
    _draw_wx_icon(fcr[0] + 44, fcr[1] + 48, 38, fc['icon'])
    _t('ПРОГНОЗ' if i18n.get_lang() == 'uk' else 'FORECAST', FNT_TINY, C.PURPLE, fcr[0] + 88, fcr[1] + 14, 'tl')
    words = ftxt.split(' '); l1 = ''; l2 = ''
    for wd in words:
        (l1, l2) = (l1 + ' ' + wd if l1 else wd, l2) if len(l1) < 16 else (l1, l2 + ' ' + wd if l2 else wd)
    _t(l1, _wf(18, True), C.TEXT, fcr[0] + 88, fcr[1] + 36, 'tl')
    if l2: _t(l2, _wf(18, True), C.TEXT, fcr[0] + 88, fcr[1] + 60, 'tl')
    # місяць праворуч (без хмаринки)
    age, illum, idx = wx.moon_phase()
    _draw_moon(1150, 60, 32, illum, age < wx.SYNODIC / 2)
    _t(wx.moon_name(idx, i18n.get_lang()), _wf(17), C.TEXT2, 1150, 104, 'mc')

    y = 140; cw = (C.W - 48 - 14) // 2; hh = 150
    x = 24; _v12_card((x, y, cw, hh), 'У приміщенні' if i18n.get_lang() == 'uk' else 'Indoor', C.CYAN)
    _ic_thermo(x + 40, y + 62, C.CYAN); _t(_v12_fmt(temp_disp('temperature'), 1), _wf(52, True), C.GREEN, x + 72, y + 40, 'tl'); _t(temp_unit(), _wf(20), C.TEXT2, x + 196, y + 66, 'tl')
    _ic_drop(x + 300, y + 54, C.BLUE); _t(_v12_fmt(cget('humidity'), 0), _wf(38, True), C.WHITE, x + 330, y + 42, 'tl'); _t('%', _wf(18), C.TEXT2, x + 396, y + 60, 'tl')
    _ic_co2(x + 300, y + 108, C.GREEN); _t(_v12_fmt(cget('co2'), 0), _wf(24, True), C.ORANGE, x + 330, y + 96, 'tl'); _t('ppm CO₂', _wf(15), C.MUTED, x + 330, y + 122, 'tl')
    x = 24 + cw + 14; _outdoor_block(x, y, cw, hh, 52)

    _wx_pgraph((24, 306, 720, C.H - 306 - 20))
    rx = 760; rw = C.W - rx - 24
    _v12_card((rx, 306, rw, 196), 'Тиск — аналогова шкала' if i18n.get_lang() == 'uk' else 'Pressure gauge', C.PURPLE)
    gcx = rx + rw // 2; gcy = 306 + 176; R = 86
    def pt(fr, rad):
        a = math.radians(180 + 180 * max(0, min(1, fr))); return (gcx + int(math.cos(a) * rad), gcy + int(math.sin(a) * rad))
    glo, ghi = 980, 1030
    for i in range(60):
        pygame.draw.line(screen, wx_lerp((52, 211, 153), (96, 165, 250), i / 60), pt(i / 60, R), pt((i + 1) / 60, R), 9)
    for v in (980, 990, 1000, 1010, 1020, 1030):
        text_at(screen, str(v), FNT_TINY, C.MUTED, *pt((v - glo) / (ghi - glo), R + 16), 'mc')
    praw = cget('pressure') or 1002
    fr = (praw - glo) / (ghi - glo); e = pt(fr, R - 14)
    pygame.draw.line(screen, C.WHITE, (gcx, gcy), e, 4); pygame.draw.circle(screen, C.WHITE, (gcx, gcy), 7)
    _t(_v12_fmt(pressure_disp(), _pdig()), _wf(30, True), C.WHITE, gcx, gcy - int(R * 0.30), 'mc')
    _t(pressure_unit_lbl(), FNT_TINY, C.TEXT2, gcx, gcy - int(R * 0.30) + 30, 'mc')
    _v12_card((rx, 518, rw, C.H - 518 - 20), 'Якість повітря' if i18n.get_lang() == 'uk' else 'Air quality', C.GREEN)
    aqi = derived_value('aqi'); st, sc = _metric_status('aqi', aqi)
    _t(f'AQI {_v12_fmt(aqi,0)}', _wf(28, True), C.WHITE, rx + 22, 518 + 34, 'tl'); _t(st, _wf(21), sc, rx + rw - 18, 518 + 38, 'tr')
    _grad_bar_frac((rx + 22, 518 + 76, rw - 44, 22), (aqi or 0) / 300.)

    ah = _auto_hide_enabled(); _wx_overlay(_ui_shown[0] or not ah)
    pygame.display.update()

# ══════════════════════════════ ДИЗАЙН 2 ═════════════════════════════════════
def draw_wx2():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    for y in range(C.H):
        t = y / C.H; pygame.draw.line(screen, (int(16 + t * 18), int(24 + t * 26), int(52 + t * 40)), (0, y), (C.W, y))
    now = datetime.now()
    _ic_pin(40, 42); _t(db.get_setting('loc_name', 'Munich, Bavaria'), _wf(24, True), C.WHITE, 58, 24, 'tl')
    _t(now.strftime('%A, %d.%m.%Y'), _wf(18), (210, 220, 240), 58, 58, 'tl')
    r = _t(now.strftime('%H:%M'), _wf(96, True), C.WHITE, 640, 54, 'mc')
    _t(now.strftime('%S'), _wf(40, True), (180, 205, 255), r.right + 8, r.bottom - 8, 'br')
    wind = _wx_wind(); uv, uvest = _wx_uv()
    chips = [(_ic_wind, 'Вітер', ('—' if wind is None else f'{int(wind)} км/г'), (200, 215, 240), wind is not None),
             (_ic_gauge, 'Тиск', f'{_v12_fmt(pressure_disp(), 0)} {pressure_unit_lbl()}', C.PURPLE, False),
             (None, 'УФ-індекс', ('—' if uv is None else f'{uv}{"~" if uvest else ""}'), C.ORANGE, (uv is not None and not uvest))]
    for i, (ic, lab, val, col, net_src) in enumerate(chips):
        cx = 820 + i * 148
        if ic: ic(cx + 16, 54, col)
        else: _sun_icon(cx + 16, 52, 10, C.ORANGE)
        _t(lab, _wf(13), (190, 205, 235), cx + 40, 30, 'tl'); _t(val, _wf(19, True), C.WHITE, cx + 40, 50, 'tl')
        if net_src: _net_mark(cx + 40 + _wf(19, True).size(val)[0] + 12, 58)

    def glass(rect, rad=16, al=42):
        gs = pygame.Surface((rect[2], rect[3]), pygame.SRCALPHA)
        pygame.draw.rect(gs, (255, 255, 255, al), (0, 0, rect[2], rect[3]), border_radius=rad)
        pygame.draw.rect(gs, (255, 255, 255, 60), (0, 0, rect[2], rect[3]), 1, border_radius=rad)
        screen.blit(gs, (rect[0], rect[1]))

    glass((24, 120, 760, 290)); fc, ftxt = _fc_text(); _draw_wx_icon(150, 238, 96, fc['icon'])
    _t('У приміщенні' if i18n.get_lang() == 'uk' else 'Indoor', _wf(21), (200, 215, 240), 272, 146, 'tl')
    tr = _t(_v12_fmt(temp_disp('temperature'), 0), _wf(104, True), C.WHITE, 262, 164, 'tl'); _t(temp_unit(), _wf(38, True), (210, 220, 240), tr.right + 6, tr.top + 18, 'tl')
    _ic_drop(tr.right + 90, 220, C.BLUE); _t(f"{_v12_fmt(cget('humidity'),0)} %", _wf(34, True), C.WHITE, tr.right + 118, 200, 'tl')
    _t('Надворі · BLE', _wf(21), (180, 195, 220), 272, 300, 'tl')
    o = _t('13', _wf(60, True), (150, 205, 255), 262, 322, 'tl'); _t('°C*', _wf(24, True), (180, 195, 220), o.right + 6, o.top + 14, 'tl')
    _ic_drop(o.right + 90, 344, C.MUTED); _t('53 %*', _wf(30, True), (180, 195, 220), o.right + 118, 326, 'tl')

    glass((808, 120, 448, 135))
    _t('Якість повітря' if i18n.get_lang() == 'uk' else 'Air quality', _wf(20), (220, 230, 250), 828, 132, 'tl')
    aqi = derived_value('aqi'); st, sc = _metric_status('aqi', aqi)
    _t(f'AQI {_v12_fmt(aqi,0)}', _wf(32, True), C.WHITE, 828, 158, 'tl'); _t(st, _wf(21), sc, 1236, 168, 'tr')
    _grad_bar_frac((828, 210, 408, 20), (aqi or 0) / 300.)

    glass((808, 272, 448, 138)); _t('Погодинно' if i18n.get_lang() == 'uk' else 'Hourly', _wf(19), (220, 230, 250), 828, 282, 'tl')
    daily = net.get().get('daily', [])
    hourly = [('20:00', 'partly', 26), ('21:00', 'cloud', 24), ('22:00', 'cloud', 22), ('23:00', 'rain', 21)]
    for i, (hh, ic, tt) in enumerate(hourly):
        cx = 852 + i * 108; _t(hh, _wf(16), (210, 220, 240), cx, 318, 'mc'); _draw_wx_icon(cx, 352, 26, ic); _t(f'{tt}°', _wf(22, True), C.WHITE, cx, 388, 'mc')

    glass((24, 430, 1232, 250))
    hdr = ('Прогноз на тиждень   ·   поточне — з датчиків, решта — з інтернету' if i18n.get_lang() == 'uk'
           else 'Weekly forecast   ·   current from sensors, rest from internet')
    hr = _t(hdr, _wf(19), (220, 230, 250), 44, 444, 'tl'); _net_mark(hr.right + 14, 452)
    names = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'] if i18n.get_lang() == 'uk' else ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
    dw = (1232 - 40) // 7
    for i in range(7):
        cx = 44 + i * dw + dw // 2
        if daily and i < len(daily):
            d = daily[i]; ic = wx.wmo_icon(d.get('code')); hi = d.get('hi'); lo = d.get('lo')
        else:
            ic = 'partly'; hi = lo = None
        dname = names[(datetime.now().weekday() + i) % 7]
        if i == 0:
            fill_rect(screen, C.ACCENT_D, (44 + i * dw + 8, 486, dw - 16, 180), 14)
            _t('зараз' if i18n.get_lang() == 'uk' else 'now', _wf(14), C.BLUE, cx, 528, 'mc')
        _t(dname, _wf(22, True), C.WHITE, cx, 500, 'mc')
        _draw_wx_icon(cx, 566, 40, ic)
        _t(('—' if hi is None else f'{int(hi)}°'), _wf(28, True), C.WHITE, cx - 8, 616, 'mc')
        _t(('' if lo is None else f'{int(lo)}°'), _wf(20), (180, 195, 220), cx + 32, 622, 'mc')

    ah = _auto_hide_enabled(); _wx_overlay(_ui_shown[0] or not ah)
    pygame.display.update()


# ══════════════════════════════════════════════════════════════════════════════
#  v19 меню: випадаючі списки, вкладка «Бокси», перегруповане «Вигляд»,
#            перемикач інтернет-позначок, прокрутка довідки.
# ══════════════════════════════════════════════════════════════════════════════

_dropdown = [None]           # {'setting':..., 'options':[(val,label)], 'anchor':(x,y,w)}
_dropdown_rects = []         # [(val, rect)]
_about_scroll = [0]

_BOX_LABELS = {'co2': 'CO₂', 'voc_index': 'VOC Index', 'nox_index': 'NOx Index', 'eco2': 'eCO₂',
               'aqi': 'AQI', 'iaq': 'IAQ', 'pm2_5': 'PM2.5', 'pm10': 'PM10',
               'temperature': 'Температура', 'humidity': 'Вологість'}

def _dd_button(setting, cur_label, rect):
    """Кнопка-«випадайка»: показує поточне значення і відкриває список."""
    _menu_buttons_v14.append(('ddopen:' + setting, pygame.Rect(rect)))
    fill_rect(screen, C.PANEL2, rect, radius=9)
    stroke_rect(screen, C.ACCENT if (_dropdown[0] and _dropdown[0]['setting'] == setting) else C.BORDER, rect, 1, radius=9)
    text_at(screen, cur_label, FNT_SMALL, C.WHITE, rect[0] + 14, rect[1] + rect[3] // 2, 'ml')
    text_at(screen, '▾', FNT_SMALL, C.ACCENT, rect[0] + rect[2] - 14, rect[1] + rect[3] // 2, 'mr')

def _draw_dropdown_overlay():
    """Малює відкритий список поверх усього (в кінці draw_menu)."""
    global _dropdown_rects
    _dropdown_rects = []
    dd = _dropdown[0]
    if not dd:
        return
    ax, ay, aw = dd['anchor']
    opts = dd['options']
    rowh = 40
    maxrows = min(len(opts), 9)
    ph = maxrows * rowh + 8
    # відкриваємо вниз, або вгору якщо не влазить
    py = ay if ay + ph < C.H - 10 else max(10, ay - ph - 44)
    panel = pygame.Rect(ax, py, aw, ph)
    fill_rect(screen, C.PANEL, panel, radius=10)
    stroke_rect(screen, C.ACCENT, panel, 2, radius=10)
    for i, (val, lab) in enumerate(opts[:maxrows]):
        rr = pygame.Rect(ax + 4, py + 4 + i * rowh, aw - 8, rowh - 2)
        _dropdown_rects.append((val, rr))
        cur = db.get_setting(dd['setting'], '') == val
        if cur:
            fill_rect(screen, C.ACCENT_D, rr, radius=7)
        text_at(screen, lab, FNT_SMALL, C.WHITE if cur else C.TEXT2, rr.x + 12, rr.centery, 'ml')

def _draw_menu_display_v14():
    x, y = 150, 158
    # дизайн за замовчуванням (випадайка) + інтернет-позначки
    _v12_card((x, y, 600, 108), T('card_design'), C.YELLOW)
    _dd_button('screen_id', _SCREEN_NAMES.get(db.get_setting('screen_id', 'air'), 'Станція повітря'),
               (x + 24, y + 52, 400, 44))
    _v12_card((770, y, 380, 108), T('card_netmark'), C.BLUE)
    _seg_toggle(794, y + 52, 330, 44, [('1', T('opt_show')), ('0', T('opt_hide'))],
                db.get_setting('show_net_mark', '1'), 'netmark')

    y2 = y + 126
    _v12_card((x, y2, 600, 120), T('card_autohide'), C.ACCENT)
    _seg_toggle(x + 24, y2 + 52, 210, 44, [('1', T('opt_on')), ('0', T('opt_off'))],
                db.get_setting('auto_hide', '1'), 'auto_hide')
    try: hs = int(float(db.get_setting('hide_sec', '10')))
    except Exception: hs = 10
    text_at(screen, f"{hs} {'с' if i18n.get_lang() == 'uk' else 's'}", FNT_BIG, C.WHITE, x + 420, y2 + 75, 'mc')
    _v14_button('hide-', (x + 288, y2 + 54, 52, 42), C.ORANGE, '−')
    _v14_button('hide+', (x + 500, y2 + 54, 52, 42), C.GREEN, '+')  # v41: число по центру між кнопками
    _v12_card((770, y2, 380, 120), T('card_header'), C.CYAN)
    _seg_toggle(794, y2 + 52, 330, 44, [('1', T('opt_show')), ('0', T('opt_hide'))],
                db.get_setting('show_header', '1'), 'show_header')

    y3 = y2 + 138
    _v12_card((x, y3, 600, 120), T('card_mgstyle'), C.PURPLE)
    _seg_toggle(x + 24, y3 + 52, 550, 48, [('bars', 'Гістограма' if _uk() else 'Histogram'),
                                           ('line', 'Графік' if _uk() else 'Line'),
                                           ('gauge', 'Стрілка' if _uk() else 'Needle')],
                db.get_setting('main_graph_style', 'bars'), 'mgstyle')
    _v12_card((770, y3, 380, 120), T('card_metricstyle'), C.GREEN)
    _seg_toggle(794, y3 + 52, 330, 48, [('bars', T('style_bars')), ('gradient', T('style_gradient'))],
                db.get_setting('metric_style', 'bars'), 'metricstyle')

    text_at(screen, T('design_hint'), FNT_TINY, C.MUTED, x, y3 + 130, 'tl')

def _draw_menu_boxes_v14():
    x, y = 150, 158
    _v12_card((x, y, 1000, 150), T('card_boxes'), C.BLUE)
    for i, setkey in enumerate(['box1', 'box2', 'box3']):
        cur = db.get_setting(setkey, ['co2', 'voc_index', 'nox_index'][i])
        bx = x + 24 + i * 320
        text_at(screen, f'Бокс {i + 1}', FNT_SMALL, C.MUTED, bx, y + 46, 'tl')
        _dd_button(setkey, _BOX_LABELS.get(cur, cur), (bx, y + 72, 290, 48))
    text_at(screen, T('boxes_hint'), FNT_TINY, C.MUTED, x + 24, y + 130, 'tl')

    y2 = y + 168
    _v12_card((x, y2, 600, 150), T('card_outdoor'), C.CYAN)
    _seg_toggle(x + 24, y2 + 60, 550, 54,
                [('ble', T('out_ble')), ('co2', T('out_co2')), ('off', T('out_off'))],
                db.get_setting('outdoor_src', 'ble'), 'outsrc')

    _v12_card((770, y2, 380, 150), T('card_location'), C.PURPLE)
    text_at(screen, f"{db.get_setting('loc_name','Munich, Bavaria')}", FNT_SMALL, C.TEXT2, 794, y2 + 52, 'tl')
    text_at(screen, f"lat {db.get_setting('lat','48.14')}  lon {db.get_setting('lon','11.68')}",
            FNT_TINY, C.MUTED, 794, y2 + 84, 'tl')
    _net_indicator(794, y2 + 118)

    _v14_button('Save', (C.W - 168, y + 40, 150, 54), C.GREEN, T('save'))

def draw_about_screen():
    _screen_header(T('about_title'), T('about_sub'))
    lines = i18n.about_lines()
    # висота контенту
    def step(kind): return 40 if kind in ('h', 'w') else 33
    total = sum(step(k) if txt else 14 for txt, k in lines)
    view_h = C.H - 120
    maxscroll = max(0, total - view_h)
    _about_scroll[0] = max(0, min(_about_scroll[0], maxscroll))
    x = 150; y = 102 - _about_scroll[0]
    prev_clip = screen.get_clip()
    screen.set_clip(pygame.Rect(0, 96, C.W, view_h))
    for txt, kind in lines:
        if txt == '':
            y += 14; continue
        col, f, st = (C.CYAN, FNT_MED, 40) if kind == 'h' else \
                     (C.ORANGE, FNT_MED, 40) if kind == 'w' else (C.TEXT2, FNT_SMALL, 33)
        if -40 < y < C.H:
            text_at(screen, txt, f, col, x, y, 'tl')
        y += st
    screen.set_clip(prev_clip)
    # смуга прокрутки + кнопки ▲▼
    if maxscroll > 0:
        bar_h = int(view_h * view_h / total); bar_y = 96 + int((view_h - bar_h) * _about_scroll[0] / maxscroll)
        fill_rect(screen, C.PANEL2, (C.W - 12, 96, 6, view_h), radius=3)
        fill_rect(screen, C.ACCENT, (C.W - 12, bar_y, 6, bar_h), radius=3)
        fill_rect(screen, C.PANEL2, (C.W - 74, C.H - 108, 56, 48), radius=10); stroke_rect(screen, C.BORDER, (C.W - 74, C.H - 108, 56, 48), 1, radius=10)
        text_at(screen, '▲', FNT_BIG, C.ACCENT, C.W - 46, C.H - 84, 'mc')
        fill_rect(screen, C.PANEL2, (C.W - 74, C.H - 56, 56, 48), radius=10); stroke_rect(screen, C.BORDER, (C.W - 74, C.H - 56, 56, 48), 1, radius=10)
        text_at(screen, '▼', FNT_BIG, C.ACCENT, C.W - 46, C.H - 32, 'mc')
    pygame.display.update()

def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14 = []; _menu_buttons_v13 = []; _menu_source_buttons = []
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, T('menu_title'), FNT_TITLE, C.WHITE, 176, 16, 'tl')
    text_at(screen, T('menu_sub'), FNT_TINY, C.MUTED, 176, 52, 'tl')
    tx = 150
    for key, _lab in TABS:
        rect = pygame.Rect(tx, 92, 150, 50)
        _menu_buttons_v14.append(('tab:' + key, rect))
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        text_at(screen, T('tab_' + key), FNT_SMALL, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        tx += 158
    tab = _menu_tab[0]
    if tab == 'general': _draw_menu_general_v14()
    elif tab == 'display': _draw_menu_display_v14()
    elif tab == 'screens': _draw_menu_screens_v14()
    elif tab == 'boxes': _draw_menu_boxes_v14()
    elif tab == 'calib': _draw_menu_calib_v14()
    elif tab == 'sensors': _draw_menu_sensors_v14()
    elif tab == 'time': _draw_menu_time_v14()
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    _draw_dropdown_overlay()
    if _kbd['active']:
        draw_keyboard()
    pygame.display.update()
    return _menu_buttons_v14

def menu_hit(pos, buttons):
    global state, chart_key
    # якщо відкрито випадайку — обробляємо лише її
    if _dropdown[0] is not None:
        for val, rr in _dropdown_rects:
            if rr.collidepoint(pos):
                db.set_setting(_dropdown[0]['setting'], val)
                _dropdown[0] = None; _menu_msg[0] = T('saved'); return
        _dropdown[0] = None; return
    if pygame.Rect(2, 2, 170, 72).collidepoint(pos):
        state = State.MAIN; return
    for label, rect in list(_menu_buttons_v14):
        if not pygame.Rect(rect).collidepoint(pos):
            continue
        if label.startswith('ddopen:'):
            setting = label.split(':', 1)[1]
            if setting == 'screen_id':
                opts = [(s, _SCREEN_NAMES[s]) for s in SCREENS]
            else:
                opts = [(k, _BOX_LABELS[k]) for k in METRIC_ORDER]
            _dropdown[0] = {'setting': setting, 'options': opts,
                            'anchor': (rect.x, rect.bottom + 4, rect.width)}
            return
        if label.startswith('netmark:'): db.set_setting('show_net_mark', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('outsrc:'): db.set_setting('outdoor_src', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('carsel:'): _car_toggle(label.split(':', 1)[1]); return
        if label.startswith('carup:'): _car_move(label.split(':', 1)[1], -1); return
        if label.startswith('cardn:'): _car_move(label.split(':', 1)[1], 1); return
        if label == 'slideshow:toggle':
            db.set_setting('slideshow', '0' if _slideshow_enabled() else '1')
            _slideshow_last[0] = time.time()
            _menu_msg[0] = T('saved'); return
        if label == 'slideshow_sec:-':
            db.set_setting('slideshow_sec', str(max(2, _slideshow_sec() - 1))); return
        if label == 'slideshow_sec:+':
            db.set_setting('slideshow_sec', str(min(60, _slideshow_sec() + 1))); return
        if label == 'scrnew': _screen_create(); return
        if label.startswith('scrmgr:'): _scr_sel[0] = label.split(':', 1)[1]; return
        if label.startswith('scredit:'): _editor_open(_layout_path(label.split(':', 1)[1][5:])); return
        if label.startswith('scrdup:'): _screen_duplicate(label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('scrren:'):
            sid = label.split(':', 1)[1]
            _kbd_open('Назва екрана', sid[5:], lambda nm, s=sid: _screen_rename(s, nm)); return
        if label.startswith('scrdel:'): _screen_delete(label.split(':', 1)[1]); _scr_sel[0] = None; return
        if label == 'scrclose': _scr_sel[0] = None; return
        break
    _menu_hit_common(pos)

# делегуємо решту (калібровка/одиниці/тик/сенсори/збереження) старому обробнику v18
def _menu_hit_common(pos):
    global state, chart_key
    for label, rect in list(_menu_buttons_v14):
        if not pygame.Rect(rect).collidepoint(pos):
            continue
        if label.startswith('cal_') and (label.endswith(':-') or label.endswith(':+')):
            setk = label[:-2]; op = label[-1]
            step = {'cal_temperature': 0.1, 'cal_humidity': 1, 'cal_pressure': 0.1,
                    'cal_co2': 5, 'cal_voc_index': 1, 'cal_nox_index': 1}.get(setk, 1)
            try: cur = float(db.get_setting(setk, '0'))
            except Exception: cur = 0.0
            db.set_setting(setk, f'{cur + (step if op == "+" else -step):.2f}'); return
        if label.startswith('tempunit:'): db.set_setting('temp_unit', label.split(':', 1)[1]); return
        if label.startswith('presunit:'): db.set_setting('pressure_unit', label.split(':', 1)[1]); return
        if label.startswith('presmode:'): db.set_setting('pressure_mode', label.split(':', 1)[1]); return
        if label.startswith('mgstyle:'): db.set_setting('main_graph_style', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('metricstyle:'): db.set_setting('metric_style', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('auto_hide:'): db.set_setting('auto_hide', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label.startswith('show_header:'): db.set_setting('show_header', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
        if label == 'hide-':
            try: h = int(float(db.get_setting('hide_sec', '10')))
            except Exception: h = 10
            db.set_setting('hide_sec', str(max(3, h - 1))); return
        if label == 'hide+':
            try: h = int(float(db.get_setting('hide_sec', '10')))
            except Exception: h = 10
            db.set_setting('hide_sec', str(min(120, h + 1))); return
        if label == 'alt-':
            try: a = int(float(db.get_setting('altitude_m', '520')))
            except Exception: a = 520
            db.set_setting('altitude_m', str(max(0, a - 10))); return
        if label == 'alt+':
            try: a = int(float(db.get_setting('altitude_m', '520')))
            except Exception: a = 520
            db.set_setting('altitude_m', str(min(4000, a + 10))); return
        if label.startswith('tab:'):
            _menu_tab[0] = label.split(':', 1)[1]; db.set_setting('menu_tab', _menu_tab[0]); return
        if label.startswith('lang:'):
            i18n.set_lang(label.split(':', 1)[1]); db.set_setting('lang', i18n.get_lang()); _menu_msg[0] = T('saved'); return
        if label == 'Save':
            db.set_setting('i2c_bus', str(_menu_bus[0])); db.set_setting('poll_sec', str(_menu_poll[0]))
            db.set_setting('graph_hours', str(_menu_hours[0])); db.set_setting('temp_source', S.SOURCE_MAP.get('temperature', 'bmp280'))
            db.set_setting('lang', i18n.get_lang()); db.set_setting('time_mode', _time_mode[0])
            db.set_setting('manual_hour', str(_manual_h[0])); db.set_setting('manual_min', str(_manual_m[0]))
            db.set_setting('manual_day', str(_manual_d[0])); db.set_setting('manual_month', str(_manual_mo[0])); db.set_setting('manual_year', str(_manual_y[0]))
            _menu_msg[0] = T('saved'); return
        if label == 'bus-': _menu_bus[0] = max(0, _menu_bus[0] - 1); return
        if label == 'bus+': _menu_bus[0] = min(9, _menu_bus[0] + 1); return
        if label == 'poll-': _menu_poll[0] = max(1, _menu_poll[0] - 1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label == 'poll+': _menu_poll[0] = min(3600, _menu_poll[0] + 1); db.set_setting('poll_sec', str(_menu_poll[0])); return
        if label.startswith('graph:'): _menu_hours[0] = int(label.split(':')[1]); db.set_setting('graph_hours', str(_menu_hours[0])); return
        if label.startswith('main_graph:'): db.set_setting('main_graph', label.split(':', 1)[1]); return
        if label.startswith('temp_source:'):
            src = label.split(':', 1)[1]; S.SOURCE_MAP['temperature'] = src; db.set_setting('temp_source', src); _menu_msg[0] = 'Temperature <- ' + src.upper(); return
        if label == 'Scan I2C': scan_result.clear(); state = State.I2CSCAN; return
        if label == 'Restart SCD41':
            def _do_scd():
                _menu_msg[0] = 'Restarting SCD41...'
                try:
                    S.REGISTRY['scd41'].online = False; ok = S.restart_scd41('manual menu'); _menu_msg[0] = 'SCD41 OK' if ok else 'SCD41 still OFF'
                except Exception as e: _menu_msg[0] = 'SCD err: ' + str(e)[:20]
            threading.Thread(target=_do_scd, daemon=True).start(); return
        if label == 'Restart SPS30':
            def _do_sps():
                _menu_msg[0] = 'Restarting SPS30...'
                try:
                    S.REGISTRY['sps30'].online = False; ok = S.restart_sps30(_menu_bus[0]); _menu_msg[0] = 'SPS30 OK' if ok else 'SPS30 OFF'
                except Exception as e: _menu_msg[0] = 'SPS err: ' + str(e)[:20]
            threading.Thread(target=_do_sps, daemon=True).start(); return
        if label == 'Purge DB': db.purge(7); _menu_msg[0] = 'DB purged'; return
        if label.startswith('time:'): _set_time_mode(label.split(':', 1)[1]); return
        if label in ['year-', 'year+', 'month-', 'month+', 'day-', 'day+', 'hour-', 'hour+', 'min-', 'min+']:
            fields = {'year': (_manual_y, 2020, 2099), 'month': (_manual_mo, 1, 12), 'day': (_manual_d, 1, 31),
                      'hour': (_manual_h, 0, 23), 'min': (_manual_m, 0, 59)}
            name = label[:-1]; op = label[-1]; ref, lo, hi = fields[name]
            ref[0] = max(lo, min(hi, ref[0] + (1 if op == '+' else -1))); return


# ══════════════════════════════════════════════════════════════════════════════
#  v20 — grid-розкладки: кастомні екрани з редактора з'являються в каруселі та
#        малюються рушієм gridui з реальними даними.
# ══════════════════════════════════════════════════════════════════════════════

_LAYOUT_CACHE = {}

def _layout_dir():
    return os.path.join(os.path.dirname(os.path.abspath(__file__)), 'layouts')

def _custom_layouts():
    d = _layout_dir(); out = []
    try:
        for f in sorted(glob.glob(os.path.join(d, '*.json'))):
            out.append('grid:' + os.path.splitext(os.path.basename(f))[0])
    except Exception:
        pass
    return out

def _all_screens():
    """Екрани в каруселі: вбудовані (за увімкненими) + кастомні grid."""
    en = db.get_setting('carousel', '')  # csv увімкнених; порожньо = всі вбудовані
    if en.strip():
        base = [s for s in en.split(',') if s]
    else:
        base = list(SCREENS)
    customs = [c for c in _custom_layouts() if c not in base]
    return base + customs

def _page_screen(delta):
    scr = _all_screens()
    if not scr:
        scr = list(SCREENS)
    sid = db.get_setting('screen_id', 'air')
    try: i = scr.index(sid)
    except ValueError: i = 0
    db.set_setting('screen_id', scr[(i + delta) % len(scr)])
    _ui_last_touch[0] = time.time()

def _grid_data():
    now = datetime.now()
    sr, ss = _wx_sun()
    age, illum, idx = wx.moon_phase()
    fc = _wx_forecast()
    _n, _t0, prows = _window_series('pressure', 24)
    wind = _wx_wind(); uv, uvest = _wx_uv()
    nd = net.get()
    kp = nd.get('kp')
    klab = wx.kp_status(kp)[0]
    lat, lon = _wx_latlon()
    aurora = wx.aurora_chance(kp, lat, i18n.get_lang())
    retro_detail = _astro_retro(now, i18n.get_lang())
    retro_names = [d['planet'] for d in retro_detail]
    return {
        'time_hm': now.strftime('%H:%M'), 'time_s': now.strftime('%S'),
        'date': now.strftime('%d.%m.%Y'), 'weekday': i18n.weekdays()[now.weekday()],
        'loc': db.get_setting('loc_name', 'Munich, Bavaria'),
        'temperature': temp_disp('temperature'), 'temp_unit': temp_unit(),
        'humidity': cget('humidity'), 'pressure': pressure_disp(),
        'press_unit': pressure_unit_lbl(),
        'co2': cget('co2'), 'voc_index': cget('voc_index'), 'nox_index': cget('nox_index'),
        'eco2': derived_value('eco2'), 'aqi': derived_value('aqi'), 'iaq': derived_value('iaq'),
        'pm2_5': cget('pm2_5'), 'pm10': cget('pm10'),
        'sunrise': sr.strftime('%H:%M') if sr else '--:--', 'sunset': ss.strftime('%H:%M') if ss else '--:--',
        'moon_illum': illum, 'moon_wax': age < wx.SYNODIC / 2, 'moon_name': wx.moon_name(idx, i18n.get_lang()),
        'forecast_icon': fc['icon'], 'forecast_text': fc['text_uk'] if i18n.get_lang() == 'uk' else fc['text_en'],
        'forecast_rate': fc['rate'], 'wind': wind, 'uv': uv, 'uv_est': uvest,
        'online': _net_online(), 'out_temp': '13.3', 'pressure_series': prows,
        'kp': kp, 'kp_label': klab, 'retro': retro_names,
        'kp_hist': nd.get('kp_hist', []), 'kp_days': nd.get('kp_days', []),
        'aurora': aurora, 'retro_detail': retro_detail,
        'kp_ts': nd.get('kp_ts', 0), 'loading': nd.get('loading', False),
        'astro_forecast': wx.astro_forecast(kp, retro_names, idx, aurora, i18n.get_lang()),
        'advice': wx.advice_of_day(now, kp=kp, uv=uv, moon_idx=idx, lang=i18n.get_lang()),
    }

def _draw_grid_screen(name):
    path = os.path.join(_layout_dir(), name + '.json')
    lay = _LAYOUT_CACHE.get(path)
    if lay is None:
        lay = GUI.load_layout(path); _LAYOUT_CACHE[path] = lay
    GUI.render_layout(screen, lay, _grid_data(), C.W, C.H)

def _draw_current_screen():
    global MAIN_RECTS
    sid = db.get_setting('screen_id', 'air')
    if sid.startswith('grid:'):
        try:
            MAIN_RECTS = {}
            _draw_grid_screen(sid[5:])
            ah = _auto_hide_enabled()
            _wx_overlay(_ui_shown[0] or not ah)
            if _astro_detail[0]:
                _draw_planet_detail(_astro_detail[0])
            pygame.display.update()
            return
        except Exception:
            pass  # якщо файл зіпсовано — падаємо на air
    {'air': draw_main, 'wx1': draw_wx1, 'wx2': draw_wx2, 'wx4': draw_wx4,
     'wx': draw_weather}.get(sid, draw_main)()


# ══════════════════════════════════════════════════════════════════════════════
#  v21 — керування каруселлю в меню: які екрани показувати при свайпі + порядок.
# ══════════════════════════════════════════════════════════════════════════════

def _car_available():
    """Усі доступні екрани: вбудовані + кастомні grid."""
    return list(SCREENS) + _custom_layouts()

def _screen_name(sid):
    if sid.startswith('grid:'):
        return sid[5:]
    return _SCREEN_NAMES.get(sid, sid)

def _car_list():
    """Впорядкований список УВІМКНЕНИХ екранів (карусель).
    Порожньо (не налаштовано) → усі вбудовані + кастомні, щоб нові екрани
    (напр. астро) було видно одразу. Після налаштування — точно вибір користувача."""
    avail = set(_car_available())
    en = db.get_setting('carousel', '').strip()
    if en:
        lst = [s for s in en.split(',') if s]
    else:
        lst = list(SCREENS) + _custom_layouts()
    lst = [s for s in lst if s in avail]
    return lst or ['air']

def _car_set(lst):
    db.set_setting('carousel', ','.join(lst))

def _car_toggle(sid):
    lst = _car_list()
    if sid in lst:
        if len(lst) > 1:          # хоча б один екран має лишитись
            lst.remove(sid)
    else:
        lst.append(sid)
    _car_set(lst); _menu_msg[0] = T('saved')

def _car_move(sid, d):
    lst = _car_list()
    if sid in lst:
        i = lst.index(sid); j = i + d
        if 0 <= j < len(lst):
            lst[i], lst[j] = lst[j], lst[i]; _car_set(lst)

# карусель тепер = впорядкований увімкнений список
def _all_screens():
    return _car_list()

def _draw_menu_screens_v14():
    x, y = 150, 116
    text_at(screen, T('car_title'), FNT_SMALL, C.TEXT2, x, y, 'tl')
    text_at(screen, T('car_hint'), FNT_TINY, C.MUTED, x, y + 26, 'tl')
    enabled = _car_list()
    avail = _car_available()
    ordered = enabled + [s for s in avail if s not in enabled]
    cur = db.get_setting('screen_id', 'air')
    row_y = y + 56
    for sid in ordered[:9]:
        on = sid in enabled
        rect = pygame.Rect(x, row_y, 1000, 48)
        fill_rect(screen, C.PANEL2 if on else C.PANEL, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sid == cur else C.BORDER, rect, 2 if sid == cur else 1, radius=10)
        # чекбокс
        cb = pygame.Rect(x + 12, row_y + 11, 26, 26)
        _menu_buttons_v14.append(('carsel:' + sid, pygame.Rect(x, row_y, 640, 48)))
        fill_rect(screen, C.ACCENT_D if on else C.PANEL, cb, radius=6)
        stroke_rect(screen, C.GREEN if on else C.BORDER, cb, 2 if on else 1, radius=6)
        if on:
            text_at(screen, '✓', FNT_SMALL, C.GREEN, cb.centerx, cb.centery, 'mc')
        # назва + тип
        is_grid = sid.startswith('grid:')
        text_at(screen, _screen_name(sid), FNT_MED, C.WHITE if on else C.MUTED, x + 56, row_y + 24, 'ml')
        text_at(screen, f"({T('car_custom') if is_grid else T('car_builtin')})", FNT_TINY, C.MUTED, x + 320, row_y + 24, 'ml')
        if sid == cur:
            text_at(screen, '● зараз', FNT_TINY, C.ACCENT, x + 470, row_y + 24, 'ml')
        # ▲▼ лише для увімкнених
        if on:
            up = pygame.Rect(x + 900, row_y + 6, 44, 36); dn = pygame.Rect(x + 950, row_y + 6, 44, 36)
            _menu_buttons_v14.append(('carup:' + sid, up)); _menu_buttons_v14.append(('cardn:' + sid, dn))
            fill_rect(screen, C.PANEL, up, radius=7); stroke_rect(screen, C.BORDER, up, 1, radius=7)
            fill_rect(screen, C.PANEL, dn, radius=7); stroke_rect(screen, C.BORDER, dn, 1, radius=7)
            text_at(screen, '▲', FNT_SMALL, C.ACCENT, up.centerx, up.centery, 'mc')
            text_at(screen, '▼', FNT_SMALL, C.ACCENT, dn.centerx, dn.centery, 'mc')
        row_y += 54


# ══════════════════════════════════════════════════════════════════════════════
#  v23 — керування кастомними екранами на пристрої + on-screen grid-редактор.
# ══════════════════════════════════════════════════════════════════════════════

_ed = {'layout': None, 'path': None, 'sel': None, 'drag': None,
       'palette': False, 'mpick': False, 'showgrid': True}
_ed_btns = []
_ed_pal_rects = []
_ed_mpick_rects = []
_scr_sel = [None]
_kbd = {'active': False, 'text': '', 'title': '', 'cb': None}
_kbd_rects = []
_ED_METRICS = ['co2', 'voc_index', 'nox_index', 'eco2', 'aqi', 'iaq', 'pm2_5', 'pm10', 'temperature', 'humidity', 'pressure']

# ── Файлові операції з екранами ───────────────────────────────────────────────
def _layout_path(name):
    return os.path.join(_layout_dir(), name + '.json')

def _slug(name):
    s = ''.join(ch for ch in name.lower() if ch.isalnum() or ch in '_-')
    return s or 'custom'

def _unique_name(base):
    base = _slug(base); name = base; i = 2
    while os.path.exists(_layout_path(name)):
        name = f'{base}_{i}'; i += 1
    return name

def _blank_layout(name):
    return {'name': name, 'cols': 16, 'rows': 9, 'blocks': [
        {'type': 'clock', 'col': 5, 'row': 0, 'w': 6, 'h': 2, 'p': {'seconds': True}},
        {'type': 'metric', 'col': 0, 'row': 2, 'w': 5, 'h': 3, 'p': {'key': 'co2'}},
    ]}

def _screen_create():
    os.makedirs(_layout_dir(), exist_ok=True)
    name = _unique_name('custom')
    lay = _blank_layout(name)
    GUI.save_layout(lay, _layout_path(name)); _LAYOUT_CACHE.clear()
    _editor_open(_layout_path(name))

def _screen_duplicate(sid):
    old = sid[5:]
    try:
        lay = GUI.load_layout(_layout_path(old))
    except Exception:
        return
    new = _unique_name(old + '_copy'); lay['name'] = new
    GUI.save_layout(lay, _layout_path(new)); _LAYOUT_CACHE.clear()
    _car_toggle('grid:' + new)   # одразу вмикаємо копію в карусель

def _screen_delete(sid):
    old = sid[5:]
    try: os.remove(_layout_path(old))
    except Exception: pass
    _LAYOUT_CACHE.clear()
    lst = _car_list()
    if sid in lst:
        lst = [s for s in lst if s != sid] or ['air']; _car_set(lst)
    if db.get_setting('screen_id', 'air') == sid:
        db.set_setting('screen_id', 'air')

def _screen_rename(sid, newname):
    old = sid[5:]; new = _slug(newname)
    if new == old:
        return
    new = _unique_name(new)
    try: os.rename(_layout_path(old), _layout_path(new))
    except Exception: return
    try:
        lay = GUI.load_layout(_layout_path(new)); lay['name'] = new; GUI.save_layout(lay, _layout_path(new))
    except Exception: pass
    _LAYOUT_CACHE.clear()
    # оновити посилання в каруселі та поточному екрані
    lst = [('grid:' + new if s == sid else s) for s in _car_list()]; _car_set(lst)
    if db.get_setting('screen_id', 'air') == sid:
        db.set_setting('screen_id', 'grid:' + new)
    _scr_sel[0] = 'grid:' + new

# ── Екранна клавіатура (для перейменування) ───────────────────────────────────
_KB_ROWS = ['1234567890', 'qwertyuiop', 'asdfghjkl', 'zxcvbnm_-']

def _kbd_open(title, initial, cb):
    _kbd.update(active=True, text=_slug(initial), title=title, cb=cb)

def draw_keyboard():
    ov = pygame.Surface((C.W, C.H), pygame.SRCALPHA); ov.fill((0, 0, 0, 180)); screen.blit(ov, (0, 0))
    panel = pygame.Rect(140, 150, C.W - 280, 420)
    fill_rect(screen, C.PANEL, panel, radius=16); stroke_rect(screen, C.ACCENT, panel, 2, radius=16)
    text_at(screen, _kbd['title'], FNT_MED, C.TEXT2, panel.centerx, panel.y + 24, 'mc')
    fld = pygame.Rect(panel.x + 40, panel.y + 50, panel.w - 80, 52)
    fill_rect(screen, C.PANEL2, fld, radius=8); stroke_rect(screen, C.BORDER, fld, 1, radius=8)
    text_at(screen, _kbd['text'] + '│', FNT_BIG, C.WHITE, fld.x + 16, fld.centery, 'ml')
    global _kbd_rects; _kbd_rects = []
    ky = panel.y + 120; kw = 66; kh = 54; gap = 8
    for row in _KB_ROWS:
        roww = len(row) * (kw + gap) - gap; kx = panel.centerx - roww // 2
        for ch in row:
            rr = pygame.Rect(kx, ky, kw, kh)
            fill_rect(screen, C.PANEL2, rr, radius=8); stroke_rect(screen, C.BORDER, rr, 1, radius=8)
            text_at(screen, ch, FNT_MED, C.WHITE, rr.centerx, rr.centery, 'mc')
            _kbd_rects.append((ch, rr)); kx += kw + gap
        ky += kh + gap
    # службові
    for lab, act, x0, wdt, col in [('⌫', 'bksp', panel.x + 40, 120, C.ORANGE),
                                    ('Скасувати', 'cancel', panel.centerx - 90, 180, C.RED),
                                    ('OK', 'ok', panel.right - 200, 160, C.GREEN)]:
        rr = pygame.Rect(x0, ky + 6, wdt, 54)
        fill_rect(screen, tuple(int(c * 0.3) for c in col), rr, radius=8); stroke_rect(screen, col, rr, 1, radius=8)
        text_at(screen, lab, FNT_SMALL, col, rr.centerx, rr.centery, 'mc'); _kbd_rects.append((act, rr))

def _kbd_hit(pos):
    for key, rr in _kbd_rects:
        if not rr.collidepoint(pos):
            continue
        if key == 'bksp': _kbd['text'] = _kbd['text'][:-1]
        elif key == 'cancel': _kbd['active'] = False
        elif key == 'ok':
            cb = _kbd['cb']; txt = _kbd['text']; _kbd['active'] = False
            if cb: cb(txt)
        elif len(key) == 1 and len(_kbd['text']) < 24:
            _kbd['text'] += key
        return

# ── Редактор ──────────────────────────────────────────────────────────────────
def _editor_open(path):
    global state
    try:
        lay = GUI.load_layout(path)
    except Exception:
        lay = {'name': 'custom', 'cols': 16, 'rows': 9, 'blocks': []}
    _ed.update(layout=lay, path=path, sel=None, drag=None, palette=False, mpick=False)
    state = State.EDITOR

def _ed_save():
    if _ed['layout'] and _ed['path']:
        GUI.save_layout(_ed['layout'], _ed['path']); _LAYOUT_CACHE.clear()

def _ed_add_block(tkey):
    b = {'type': tkey, 'col': 0, 'row': 0, 'w': 4, 'h': 2, 'p': {}}
    if tkey == 'metric': b['p'] = {'key': 'co2', 'icon': True}
    if tkey == 'gauge': b['p'] = {'key': 'pressure'}
    if tkey in ('pressure_graph',): b.update(w=8, h=4)
    _ed['layout']['blocks'].append(b); _ed['sel'] = len(_ed['layout']['blocks']) - 1

def _ed_action(act):
    global state
    if act == 'exit':
        _ed_save(); _scr_sel[0] = None; state = State.MENU
    elif act == 'palette':
        _ed['palette'] = not _ed['palette']; _ed['mpick'] = False
    elif act == 'grid':
        _ed['showgrid'] = not _ed['showgrid']
    elif act == 'save':
        _ed_save()
    elif act == 'metric':
        _ed['mpick'] = not _ed['mpick']; _ed['palette'] = False
    elif act == 'icon' and _ed['sel'] is not None:
        b = _ed['layout']['blocks'][_ed['sel']]; b.setdefault('p', {})['icon'] = not b['p'].get('icon', False)
    elif act == 'del' and _ed['sel'] is not None:
        _ed['layout']['blocks'].pop(_ed['sel']); _ed['sel'] = None

def _ed_cols_rows():
    lay = _ed['layout']; return lay.get('cols', 16), lay.get('rows', 9)

def _editor_down(pos):
    mx, my = pos
    if _ed['mpick']:
        for k, rr in _ed_mpick_rects:
            if rr.collidepoint(pos):
                _ed['layout']['blocks'][_ed['sel']].setdefault('p', {})['key'] = k
                _ed['mpick'] = False; return
        _ed['mpick'] = False; return
    if _ed['palette']:
        for tkey, rr in _ed_pal_rects:
            if rr.collidepoint(pos):
                _ed_add_block(tkey); _ed['palette'] = False; return
        _ed['palette'] = False; return
    for act, rr in _ed_btns:
        if rr.collidepoint(pos):
            _ed_action(act); return
    if my < 50:
        return
    cols, rows = _ed_cols_rows(); lay = _ed['layout']
    if _ed['sel'] is not None:
        b = lay['blocks'][_ed['sel']]
        br = pygame.Rect(GUI.cell_rect(b['col'], b['row'], b['w'], b['h'], C.W, C.H, cols, rows))
        if pygame.Rect(br.right - 28, br.bottom - 28, 34, 34).collidepoint(pos):
            _ed['drag'] = ('resize', pos, dict(b)); return
    found = None
    for i in range(len(lay['blocks']) - 1, -1, -1):
        b = lay['blocks'][i]
        br = pygame.Rect(GUI.cell_rect(b['col'], b['row'], b['w'], b['h'], C.W, C.H, cols, rows))
        if br.collidepoint(pos):
            found = i; break
    _ed['sel'] = found
    if found is not None:
        _ed['drag'] = ('move', pos, dict(lay['blocks'][found]))

def _editor_motion(pos):
    if not _ed['drag'] or _ed['sel'] is None:
        return False
    mode, (sx, sy), sb = _ed['drag']; cols, rows = _ed_cols_rows()
    cw = (C.W - GUI.X0) / cols; ch = C.H / rows
    dcol = round((pos[0] - sx) / cw); drow = round((pos[1] - sy) / ch)
    b = _ed['layout']['blocks'][_ed['sel']]
    if mode == 'move':
        b['col'] = max(0, min(cols - b['w'], sb['col'] + dcol)); b['row'] = max(0, min(rows - b['h'], sb['row'] + drow))
    else:
        b['w'] = max(1, min(cols - b['col'], sb['w'] + dcol)); b['h'] = max(1, min(rows - b['row'], sb['h'] + drow))
    return True

def _editor_up(pos):
    _ed['drag'] = None

def draw_editor():
    global _ed_btns, _ed_pal_rects, _ed_mpick_rects
    lay = _ed['layout']; cols, rows = _ed_cols_rows()
    GUI.render_layout(screen, lay, _grid_data(), C.W, C.H)
    if _ed['showgrid']:
        for c in range(cols + 1):
            x = GUI.X0 + int(c * (C.W - GUI.X0) / cols); pygame.draw.line(screen, (40, 50, 70), (x, 0), (x, C.H), 1)
        for r in range(rows + 1):
            y = int(r * C.H / rows); pygame.draw.line(screen, (40, 50, 70), (0, y), (C.W, y), 1)
    if _ed['sel'] is not None and _ed['sel'] < len(lay['blocks']):
        b = lay['blocks'][_ed['sel']]
        br = pygame.Rect(GUI.cell_rect(b['col'], b['row'], b['w'], b['h'], C.W, C.H, cols, rows))
        pygame.draw.rect(screen, C.ACCENT, br, 3, border_radius=8)
        pygame.draw.rect(screen, C.ACCENT, (br.right - 26, br.bottom - 26, 22, 22), border_radius=5)

    # тулбар
    _ed_btns = []
    strip = pygame.Rect(0, 0, C.W, 46)
    ov = pygame.Surface((C.W, 46), pygame.SRCALPHA); ov.fill((13, 20, 36, 235)); screen.blit(ov, (0, 0))
    x = 8
    def tbtn(act, label, col=C.TEXT2, wdt=None):
        nonlocal x
        wdt = wdt or (GUI.font(20).size(label)[0] + 26)
        rr = pygame.Rect(x, 6, wdt, 34)
        fill_rect(screen, C.PANEL2, rr, radius=8); stroke_rect(screen, col, rr, 1, radius=8)
        text_at(screen, label, FNT_SMALL, col, rr.centerx, rr.centery, 'mc')
        _ed_btns.append((act, rr)); x += wdt + 8
    tbtn('exit', '← Вихід', C.RED)
    tbtn('palette', '+ Блок', C.GREEN)
    tbtn('grid', 'Сітка', C.CYAN)
    tbtn('save', '✓ Зберегти', C.GREEN)
    if _ed['sel'] is not None and _ed['sel'] < len(lay['blocks']):
        bt = lay['blocks'][_ed['sel']]['type']
        text_at(screen, '│ ' + GUI.BLOCKS.get(bt, (bt,))[0], FNT_SMALL, C.MUTED, x + 4, 23, 'ml'); x += GUI.font(21).size(GUI.BLOCKS.get(bt,(bt,))[0])[0] + 30
        if bt in ('metric', 'gauge'):
            tbtn('metric', 'Показник ▾', C.BLUE)
        if bt == 'metric':
            tbtn('icon', 'Іконка', C.PURPLE)
        tbtn('del', '🗑 Видалити', C.RED)

    # палітра
    if _ed['palette']:
        _ed_pal_rects = []
        pw = 320; pr = pygame.Rect(C.W - pw, 48, pw, C.H - 48)
        fill_rect(screen, C.PANEL, pr, radius=0); stroke_rect(screen, C.BORDER, pr, 1)
        text_at(screen, 'Додати блок', FNT_MED, C.WHITE, pr.x + 16, 60, 'tl')
        yy = 96
        for tkey, (label, _fn) in GUI.BLOCKS.items():
            rr = pygame.Rect(pr.x + 12, yy, pw - 24, 40)
            fill_rect(screen, C.PANEL2, rr, radius=8); stroke_rect(screen, C.BORDER, rr, 1, radius=8)
            text_at(screen, label, FNT_SMALL, C.TEXT2, rr.x + 12, rr.centery, 'ml')
            text_at(screen, '+', FNT_MED, C.GREEN, rr.right - 24, rr.centery, 'mc')
            _ed_pal_rects.append((tkey, rr)); yy += 46

    # вибір показника
    if _ed['mpick'] and _ed['sel'] is not None:
        _ed_mpick_rects = []
        mr = pygame.Rect(C.W // 2 - 330, 120, 660, 380)
        fill_rect(screen, C.PANEL, mr, radius=16); stroke_rect(screen, C.ACCENT, mr, 2, radius=16)
        text_at(screen, 'Показник блока', FNT_MED, C.WHITE, mr.centerx, mr.y + 22, 'mc')
        cur = _ed['layout']['blocks'][_ed['sel']].get('p', {}).get('key')
        for i, k in enumerate(_ED_METRICS):
            rr = pygame.Rect(mr.x + 24 + (i % 3) * 210, mr.y + 60 + (i // 3) * 62, 196, 52)
            sel = k == cur
            fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rr, radius=9); stroke_rect(screen, C.ACCENT if sel else C.BORDER, rr, 2 if sel else 1, radius=9)
            text_at(screen, GUI.META.get(k, (k,))[0], FNT_SMALL, C.WHITE if sel else C.TEXT2, rr.centerx, rr.centery, 'mc')
            _ed_mpick_rects.append((k, rr))

    text_at(screen, 'Тап — вибрати · тягни — рух · кут — розмір', FNT_TINY, C.MUTED, C.W // 2, C.H - 8, 'bc')
    if _kbd['active']:
        draw_keyboard()
    pygame.display.update()

# ── Вкладка «Екрани»: список + керування кастомними ───────────────────────────
def _draw_menu_screens_v14():
    x, y = 150, 154
    text_at(screen, T('car_title'), FNT_SMALL, C.TEXT2, x, y, 'tl')
    text_at(screen, T('car_hint'), FNT_TINY, C.MUTED, x, y + 24, 'tl')
    _v14_button('scrnew', (C.W - 230, 12, 210, 46), C.GREEN, '+ Новий екран')
    enabled = _car_list(); avail = _car_available()
    ordered = enabled + [s for s in avail if s not in enabled]
    cur = db.get_setting('screen_id', 'air')
    row_y = y + 52
    for sid in ordered[:8]:
        on = sid in enabled; is_grid = sid.startswith('grid:')
        rect = pygame.Rect(x, row_y, 1000, 46)
        fill_rect(screen, C.PANEL2 if on else C.PANEL, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sid == cur else C.BORDER, rect, 2 if sid == cur else 1, radius=10)
        cb = pygame.Rect(x + 12, row_y + 10, 26, 26)
        _menu_buttons_v14.append(('carsel:' + sid, pygame.Rect(x, row_y, 48, 46)))
        fill_rect(screen, C.ACCENT_D if on else C.PANEL, cb, radius=6); stroke_rect(screen, C.GREEN if on else C.BORDER, cb, 2 if on else 1, radius=6)
        if on: text_at(screen, '✓', FNT_SMALL, C.GREEN, cb.centerx, cb.centery, 'mc')
        # назва — для кастомних це кнопка керування
        name_rect = pygame.Rect(x + 50, row_y, 460, 46)
        if is_grid:
            _menu_buttons_v14.append(('scrmgr:' + sid, name_rect))
        text_at(screen, _screen_name(sid), FNT_MED, C.WHITE if on else C.MUTED, x + 56, row_y + 23, 'ml')
        text_at(screen, f"({T('car_custom') if is_grid else T('car_builtin')})", FNT_TINY,
                C.ACCENT if is_grid else C.MUTED, x + 320, row_y + 23, 'ml')
        if sid == cur: text_at(screen, '●', FNT_SMALL, C.ACCENT, x + 470, row_y + 23, 'ml')
        if is_grid:
            _v14_button('scredit:' + sid, (x + 700, row_y + 6, 96, 34), C.BLUE, '✎ Редаг.')
        if on:
            up = pygame.Rect(x + 902, row_y + 6, 44, 34); dn = pygame.Rect(x + 950, row_y + 6, 44, 34)
            _menu_buttons_v14.append(('carup:' + sid, up)); _menu_buttons_v14.append(('cardn:' + sid, dn))
            fill_rect(screen, C.PANEL, up, radius=7); stroke_rect(screen, C.BORDER, up, 1, radius=7)
            fill_rect(screen, C.PANEL, dn, radius=7); stroke_rect(screen, C.BORDER, dn, 1, radius=7)
            text_at(screen, '▲', FNT_SMALL, C.ACCENT, up.centerx, up.centery, 'mc'); text_at(screen, '▼', FNT_SMALL, C.ACCENT, dn.centerx, dn.centery, 'mc')
        row_y += 52

    # ── Слайдшоу ──────────────────────────────────────────────────────────────
    sp_y = row_y + 4
    sl_on  = _slideshow_enabled()
    sl_sec = _slideshow_sec()
    sp_rect = (x, sp_y, 700, 52)
    fill_rect(screen, C.PANEL2 if sl_on else C.PANEL, sp_rect, radius=10)
    stroke_rect(screen, C.ACCENT if sl_on else C.BORDER, sp_rect, 2 if sl_on else 1, radius=10)
    text_at(screen, 'Автопрокрутка', FNT_SMALL, C.WHITE if sl_on else C.MUTED, x + 16, sp_y + 26, 'ml')
    tog = pygame.Rect(x + 290, sp_y + 10, 92, 32)
    _menu_buttons_v14.append(('slideshow:toggle', tog))
    fill_rect(screen, C.GREEN if sl_on else C.PANEL, tog, radius=8)
    stroke_rect(screen, C.GREEN if sl_on else C.BORDER, tog, 1, radius=8)
    text_at(screen, 'Вкл' if sl_on else 'Викл', FNT_SMALL, C.WHITE, tog.centerx, tog.centery, 'mc')
    if sl_on:
        _v14_button('slideshow_sec:-', (x + 400, sp_y + 10, 44, 32), C.ORANGE, '−')
        text_at(screen, f'{sl_sec} с', FNT_MED, C.ACCENT, x + 468, sp_y + 26, 'mc')
        _v14_button('slideshow_sec:+', (x + 500, sp_y + 10, 44, 32), C.GREEN, '+')
    else:
        text_at(screen, 'вимкнено', FNT_TINY, C.MUTED, x + 400, sp_y + 26, 'ml')

    # панель дій для вибраного кастомного екрана
    if _scr_sel[0] and _scr_sel[0].startswith('grid:'):
        sid = _scr_sel[0]
        bar = pygame.Rect(150, C.H - 78, C.W - 300, 60)
        fill_rect(screen, C.PANEL, bar, radius=12); stroke_rect(screen, C.ACCENT, bar, 2, radius=12)
        text_at(screen, _screen_name(sid) + ':', FNT_SMALL, C.TEXT2, bar.x + 16, bar.centery, 'ml')
        _v14_button('scredit:' + sid, (bar.x + 180, bar.y + 10, 150, 40), C.BLUE, '✎ Редагувати')
        _v14_button('scrdup:' + sid, (bar.x + 338, bar.y + 10, 150, 40), C.GREEN, '⧉ Дублювати')
        _v14_button('scrren:' + sid, (bar.x + 496, bar.y + 10, 170, 40), C.PURPLE, '✎ Перейменувати')
        _v14_button('scrdel:' + sid, (bar.x + 674, bar.y + 10, 130, 40), C.RED, '🗑 Видалити')
        _v14_button('scrclose', (bar.right - 120, bar.y + 10, 100, 40), C.MUTED, 'Закрити')


# ══════════════════════════════════════════════════════════════════════════════
#  v24 — OTA-оновлення з GitHub: кнопка «Оновити» на екрані «Про пристрій».
# ══════════════════════════════════════════════════════════════════════════════

_ota = {'busy': False, 'status': '', 'local': updater.local_version(),
        'remote': None, 'avail': False, 'checked': False, 'buttons': []}

def _ota_check():
    def _w():
        _ota['busy'] = True; _ota['status'] = T('upd_checking')
        avail, lv, rv = updater.update_available()
        _ota['local'] = lv; _ota['remote'] = rv; _ota['avail'] = avail; _ota['checked'] = True
        if rv is None:
            _ota['status'] = T('upd_offline') if not _net_online() else 'Репо ще без VERSION'
        elif avail:
            _ota['status'] = f"{T('upd_avail')}: {rv}"
        else:
            _ota['status'] = T('upd_uptodate')
        _ota['busy'] = False
    threading.Thread(target=_w, daemon=True).start()

def _ota_apply(what='all'):
    def _w():
        _ota['busy'] = True
        ok, msg = updater.download_and_apply(what, log=lambda m: _ota.__setitem__('status', m))
        _ota['status'] = msg; _ota['busy'] = False
        if ok and what == 'all':
            _ota['status'] = 'Оновлено ✓ Перезавантаження…'
            time.sleep(1.5)
            try:
                poller.stop()
            except Exception:
                pass
            try:
                pygame.quit()
            except Exception:
                pass
            updater.reboot()
    threading.Thread(target=_w, daemon=True).start()

def _ota_auto_check_on_open():
    # Завжди свіжа перевірка при вході на екран (без кешу).
    if not _ota['busy']:
        _ota_check()

def draw_about_screen():
    _screen_header(T('about_title'), T('about_sub'))
    _ota['buttons'] = []
    # ── картка оновлення (фіксована, над прокруткою) ──
    uc = pygame.Rect(150, 92, C.W - 300, 88)
    fill_rect(screen, C.PANEL, uc, radius=12); stroke_rect(screen, C.ACCENT if _ota['avail'] else C.BORDER, uc, 2 if _ota['avail'] else 1, radius=12)
    text_at(screen, T('upd_title'), FNT_SMALL, C.TEXT2, uc.x + 18, uc.y + 12, 'tl')
    text_at(screen, f"{T('upd_version')}: {_ota['local']}" + (f"  →  {_ota['remote']}" if _ota['avail'] else ''),
            FNT_MED, C.WHITE, uc.x + 18, uc.y + 46, 'ml')
    scol = C.GREEN if _ota['avail'] else (C.YELLOW if _ota['busy'] else C.MUTED)
    text_at(screen, _ota['status'], FNT_TINY, scol, uc.x + 18, uc.y + 70, 'ml')
    # кнопки
    bx = uc.right - 18
    def ubtn(act, label, col):
        nonlocal bx
        w = GUI.font(21).size(label)[0] + 34
        rr = pygame.Rect(bx - w, uc.y + 22, w, 44); bx -= w + 10
        fill_rect(screen, tuple(int(c * 0.3) for c in col), rr, radius=9); stroke_rect(screen, col, rr, 1, radius=9)
        text_at(screen, label, FNT_SMALL, col, rr.centerx, rr.centery, 'mc')
        _ota['buttons'].append((act, rr))
    if _ota['busy']:
        text_at(screen, '⏳', FNT_BIG, C.YELLOW, bx - 30, uc.centery, 'mc')
    else:
        if _ota['avail']:
            ubtn('apply', f"{T('upd_now')} {_ota['remote']}", C.GREEN)
        ubtn('layouts', T('upd_layouts'), C.CYAN)
        ubtn('check', T('upd_check'), C.BLUE)

    # ── прокручуваний текст довідки (нижче картки) ──
    lines = i18n.about_lines()
    def step(kind): return 40 if kind in ('h', 'w') else 33
    total = sum(step(k) if txt else 14 for txt, k in lines)
    top = 196; view_h = C.H - top - 20
    maxscroll = max(0, total - view_h)
    _about_scroll[0] = max(0, min(_about_scroll[0], maxscroll))
    x = 150; y = top - _about_scroll[0]
    prev = screen.get_clip(); screen.set_clip(pygame.Rect(0, top, C.W, view_h))
    for txt, kind in lines:
        if txt == '':
            y += 14; continue
        col, f, st = (C.CYAN, FNT_MED, 40) if kind == 'h' else \
                     (C.ORANGE, FNT_MED, 40) if kind == 'w' else (C.TEXT2, FNT_SMALL, 33)
        if top - 40 < y < C.H:
            text_at(screen, txt, f, col, x, y, 'tl')
        y += st
    screen.set_clip(prev)
    if maxscroll > 0:
        bar_h = int(view_h * view_h / total); bar_y = top + int((view_h - bar_h) * _about_scroll[0] / maxscroll)
        fill_rect(screen, C.PANEL2, (C.W - 12, top, 6, view_h), radius=3)
        fill_rect(screen, C.ACCENT, (C.W - 12, bar_y, 6, bar_h), radius=3)
        fill_rect(screen, C.PANEL2, (C.W - 74, C.H - 108, 56, 48), radius=10); stroke_rect(screen, C.BORDER, (C.W - 74, C.H - 108, 56, 48), 1, radius=10)
        text_at(screen, '▲', FNT_BIG, C.ACCENT, C.W - 46, C.H - 84, 'mc')
        fill_rect(screen, C.PANEL2, (C.W - 74, C.H - 56, 56, 48), radius=10); stroke_rect(screen, C.BORDER, (C.W - 74, C.H - 56, 56, 48), 1, radius=10)
        text_at(screen, '▼', FNT_BIG, C.ACCENT, C.W - 46, C.H - 32, 'mc')
    pygame.display.update()

def _about_hit(pos):
    """Обробка кліків на екрані «Про пристрій». Повертає True, якщо влучили."""
    for act, rr in _ota.get('buttons', []):
        if rr.collidepoint(pos) and not _ota['busy']:
            if act == 'check': _ota_check()
            elif act == 'apply': _ota_apply('all')
            elif act == 'layouts': _ota_apply('layouts')
            return True
    if pygame.Rect(C.W - 74, C.H - 108, 56, 48).collidepoint(pos):
        _about_scroll[0] = max(0, _about_scroll[0] - 120); return True
    if pygame.Rect(C.W - 74, C.H - 56, 56, 48).collidepoint(pos):
        _about_scroll[0] += 120; return True
    return False


# ══════════════════════════════════════════════════════════════════════════════
#  v28 — примусове оновлення астро-даних + деталі планети по тапу (Крок 2).
# ══════════════════════════════════════════════════════════════════════════════

_astro_detail = [None]   # ім'я планети для оверлея деталей, або None

def _astro_do_refresh():
    try:
        net.force_refresh()
    except Exception:
        pass

def _draw_planet_detail(name):
    now = datetime.now()
    det = None
    for d in _astro_retro(now, i18n.get_lang()):
        if d['planet'] == name:
            det = d; break
    # затемнення + картка
    ov = pygame.Surface((C.W, C.H), pygame.SRCALPHA); ov.fill((6, 8, 18, 200)); screen.blit(ov, (0, 0))
    card = pygame.Rect(200, 90, C.W - 400, C.H - 180)
    fill_rect(screen, C.PANEL, card, radius=18); stroke_rect(screen, C.PURPLE, card, 2, radius=18)
    x = card.x + 40; y = card.y + 30
    glyph = det['glyph'] if det else '•'
    text_at(screen, glyph, _wf(64), C.PURPLE, x, y, 'tl')
    text_at(screen, name, _wf(40, True), C.WHITE, x + 90, y + 6, 'tl')
    text_at(screen, 'ретроградний рух' if det else 'прямий рух', _wf(18), C.CYAN, x + 92, y + 52, 'tl')
    if det:
        yy = y + 110
        text_at(screen, f"Період: {det['start']} – {det['end']}", _wf(22), C.TEXT2, x, yy, 'tl'); yy += 34
        text_at(screen, f"Залишилось: {det['days_left']} днів  ·  фаза: {det['phase']}", _wf(22), C.TEXT2, x, yy, 'tl'); yy += 40
        # прогрес-смуга періоду
        bw = card.w - 80
        fill_rect(screen, C.PANEL2, (x, yy, bw, 16), radius=8)
        fill_rect(screen, C.PURPLE, (x, yy, int(bw * det['progress']), 16), radius=8)
        text_at(screen, 'початок', _wf(13), C.MUTED, x, yy + 24, 'tl')
        text_at(screen, 'кінець', _wf(13), C.MUTED, x + bw, yy + 24, 'tr'); yy += 60
        text_at(screen, 'Сфера впливу:', _wf(18, True), C.YELLOW, x, yy, 'tl'); yy += 28
        for ln in _wrap_text(det.get('area', ''), _wf(20), card.w - 80):
            text_at(screen, ln, _wf(20), C.TEXT2, x, yy, 'tl'); yy += 28
        yy += 8
        text_at(screen, 'Як поводитись:', _wf(18, True), C.GREEN, x, yy, 'tl'); yy += 28
        for ln in _wrap_text(det.get('advice', ''), _wf(20), card.w - 80):
            text_at(screen, ln, _wf(20), C.TEXT2, x, yy, 'tl'); yy += 28
    else:
        text_at(screen, 'Зараз ця планета в прямому русі.', _wf(22), C.TEXT2, x, y + 120, 'tl')
    text_at(screen, '* астрологічні трактування — традиція, для настрою; тап — закрити',
            _wf(14), C.MUTED, card.centerx, card.bottom - 22, 'mc')

def _wrap_text(txt, fnt, max_w):
    words = (txt or '').split(' '); lines = ['']
    for w in words:
        if fnt.size((lines[-1] + ' ' + w).strip())[0] > max_w:
            lines.append(w)
        else:
            lines[-1] = (lines[-1] + ' ' + w).strip()
    return [l for l in lines if l]


# ══════════════════════════════════════════════════════════════════════════════
#  v36 — Автопрокрутка екранів (слайдшоу) + прибирання кнопки ☰.
# ══════════════════════════════════════════════════════════════════════════════

_slideshow_last = [0.0]


def _slideshow_enabled():
    return db.get_setting('slideshow', '0') == '1'


def _slideshow_sec():
    try:
        return max(2, int(db.get_setting('slideshow_sec', '5')))
    except Exception:
        return 5


def _tick_slideshow():
    """Повертає True якщо відбулась зміна екрана."""
    if not _slideshow_enabled():
        return False
    if len(_all_screens()) < 2:
        return False
    if time.time() - _slideshow_last[0] < _slideshow_sec():
        return False
    _page_screen(1)
    if _auto_hide_enabled():
        _ui_shown[0] = False
    _slideshow_last[0] = time.time()
    return True


# ══════════════════════════════════════════════════════════════════════════════
#  v38 — новий дизайн «Midnight»: єдиний стиль карток, нічого не перекривається.
#        • text_at розуміє якір 'mr' (раніше підписи осей графіків малювались у
#          кутку (0,0) — звідси «1008/1018» зліва вгорі на Метео 1/4).
#        • усі шапки метео-екранів компонуються за РЕАЛЬНОЮ шириною тексту.
#        • тренд тиску, УФ, гейдж, прогноз — окремі зони під кожен елемент.
#        • символи, яких немає у шрифті (ⓘ ⃠ ☿ ✨ 💡), замінені векторними іконками.
# ══════════════════════════════════════════════════════════════════════════════

def text_at(surf, txt, font, color, x, y, anchor='tl'):
    s = font.render(str(txt), True, color)
    r = s.get_rect()
    setattr(r, {'tl': 'topleft', 'tc': 'midtop', 'tr': 'topright', 'ml': 'midleft',
                'mc': 'center', 'mr': 'midright', 'bl': 'bottomleft', 'bc': 'midbottom',
                'br': 'bottomright'}.get(anchor, 'topleft'), (int(x), int(y)))
    surf.blit(s, r)
    return r


def _app_version():
    try:
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'VERSION'), encoding='utf-8') as f:
            return f.read().strip()
    except Exception:
        return '?'


def _v12_card(rect, title=None, border=None):
    """Картка в єдиному стилі з gridui (тінь, тонка рамка, кольорова мітка заголовка)."""
    GUI.card(screen, rect, title, border or C.BORDER)


def _uk():
    return i18n.get_lang() == 'uk'


def _pull_tab():
    """Тонкий «язичок» бокової панелі: 4 px смуга + ручка, не налазить на картки."""
    fill_rect(screen, C.ACCENT_D, (0, 0, 4, C.H), radius=0)
    th = 84; ty = C.H // 2 - th // 2
    fill_rect(screen, C.ACCENT_D, (0, ty, 12, th), radius=6)
    pygame.draw.line(screen, C.ACCENT, (5, ty + 30), (5, ty + th - 30), 2)


# ── Бокова панель (версія з файлу VERSION, іконка «i» векторна) ───────────────
def _sidebar(active_key):
    left = 248
    fill_rect(screen, C.SIDEBAR, (0, 0, left, C.H), radius=0)
    pygame.draw.line(screen, C.BORDER, (left, 0), (left, C.H), 1)
    text_at(screen, '≋ AIRSTATION', GUI.fit_font('≋ AIRSTATION', left - 40, 30, True), C.WHITE, 22, 26, 'tl')
    nav = [('__main__', '⌂', T('nav_home')), ('__graphs__', '▥', T('nav_graphs')),
           ('__data__', '▦', T('nav_data')), ('__menu__', '⚙', T('nav_settings')),
           ('__about__', None, T('nav_about'))]
    yy = 94
    for key, ico, lab in nav:
        rect = pygame.Rect(14, yy, left - 28, 56)
        active = (key == active_key)
        fill_rect(screen, C.ACCENT_D if active else C.SIDEBAR, rect, radius=12)
        if active:
            stroke_rect(screen, C.ACCENT, rect, 1, radius=12)
        icol = C.BLUE if active else C.TEXT2
        if ico:
            text_at(screen, ico, FNT_MED, icol, 42, yy + 28, 'mc')
        else:
            GUI.info_icon(screen, 42, yy + 28, 10, icol)
        text_at(screen, lab, FNT_SMALL, C.WHITE if active else C.TEXT2, 72, yy + 28, 'ml')
        MAIN_RECTS[key] = rect
        yy += 68
    exit_rect = pygame.Rect(20, C.H - 160, left - 40, 56)
    fill_rect(screen, (48, 14, 18), exit_rect, radius=12)
    stroke_rect(screen, C.RED, exit_rect, 2, radius=12)
    text_at(screen, '↪  ' + T('nav_exit'), FNT_SMALL, C.RED, exit_rect.centerx, exit_rect.centery, 'mc')
    MAIN_RECTS['__exit__'] = exit_rect
    now = datetime.now()
    text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, 24, C.H - 82, 'tl')
    text_at(screen, now.strftime('%d.%m.%Y'), FNT_TINY, C.TEXT2, 24, C.H - 54, 'tl')
    _net_indicator(24, C.H - 30)
    text_at(screen, 'v' + _app_version(), FNT_TINY, C.MUTED, left - 24, C.H - 30, 'tr')
    return left


# ── Міні-гістограма: підписи порогів лише коли є місце і вони не злипаються ──
_v14_bars_base = _v14_bars

def _v14_bars(rect, key, col, max_val=None, n=30, min_visible=3, zones=True, notches=True):
    x, y, w, h = rect
    big = h >= 100 and w >= 170
    # у маленьких боксах — тільки кольорові пунктири (жовтий = межа норми, червоний = високо)
    th = _ZONE_THRESHOLDS.get(key)
    if not big:
        _v14_bars_base(rect, key, col, max_val, n, min_visible, zones, False)
        if notches and th:
            vals = _hist_values(key, n) or [0.0]
            mv = max_val if max_val is not None else max(th[0] * 1.6, max(vals) * 1.25)
            for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
                if 0 < lim < mv:
                    yy = y + h - int(h * float(lim) / mv)
                    dim = tuple(int(c * 0.6) for c in lc)
                    for dx in range(0, w - 2, 9):
                        pygame.draw.line(screen, dim, (x + dx, yy), (x + min(dx + 4, w), yy), 1)
                    pygame.draw.line(screen, lc, (x, yy), (x + 4, yy), 2)
                    pygame.draw.line(screen, lc, (x + w - 4, yy), (x + w, yy), 2)
        return
    gut = 44   # правий «жолоб» під підписи порогів
    _v14_bars_base((x, y, w - gut, h), key, col, max_val, n, min_visible, zones, False)
    if not (notches and th):
        return
    vals = _hist_values(key, n) or [0.0]
    if max_val is None:
        max_val = max(th[0] * 1.6, max(vals) * 1.25)
    last = None
    for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
        if 0 < lim < max_val:
            yy = y + h - int(h * float(lim) / max_val)
            dim = tuple(int(c * 0.6) for c in lc)
            for dx in range(0, w - gut - 2, 9):
                pygame.draw.line(screen, dim, (x + dx, yy), (x + min(dx + 4, w - gut), yy), 1)
            if last is None or abs(last - yy) >= 16:
                text_at(screen, f'{lim:g}', FNT_TINY, lc, x + w - gut + 6, yy, 'ml')
                last = yy


# ── Головний графік: підписи порогів у правому «жолобі», не поверх стовпчиків ──
def _plot_fixed(px, py, pw, ph, key, col, hours, bars=True, line=True):
    _t_, maxv, _c, _d = _GRAPH_META.get(key, ('', None, col, 0))
    now, t0, rows = _window_series(key, hours)
    span = max(now - t0, 1.0)
    th = _ZONE_THRESHOLDS.get(key) if bars and key not in ('temperature', 'pressure', 'humidity') else None
    gut = 46 if th else 0
    pw = pw - gut
    vals_all = [v for _, v in rows]
    lo, hi = _scale_lohi(key, maxv, vals_all)
    if abs(hi - lo) < 1e-6:
        hi = lo + 1
    for i in range(4):
        t = i / 3
        yv = lo + (hi - lo) * t
        yy = py + ph - int(t * ph)
        pygame.draw.line(screen, C.GRID, (px, yy), (px + pw, yy), 1)
        text_at(screen, f'{yv:.0f}' if (abs(yv) >= 10 or yv == 0) else f'{yv:.1f}', FNT_TINY, C.MUTED, px - 10, yy, 'mr')
    if not rows:
        text_at(screen, T('not_enough'), FNT_SMALL, C.MUTED, px + pw // 2, py + ph // 2, 'mc')
        return
    def _x(ts):
        return px + int((ts - t0) / span * pw)
    def _y(v):
        return py + ph - int(max(0.0, min(1.0, (float(v) - lo) / (hi - lo))) * ph)
    if bars and key not in ('temperature', 'pressure', 'humidity'):
        brows = _decimate(rows, max(16, pw // 7))
        bw = max(2, int(pw / max(len(brows), 1)) - 1)
        for ts, v in brows:
            bx = min(_x(ts), px + pw - bw)
            bh = max(2, (py + ph) - _y(v))
            pygame.draw.rect(screen, _zone_col(key, v, col), (bx, py + ph - bh, bw, bh), border_radius=2)
    if line:
        lrows = _decimate(rows, max(30, pw // 3))
        pts = [(_x(ts), _y(v)) for ts, v in lrows]
        if len(pts) > 1:
            pygame.draw.lines(screen, col, False, pts, 2)
    if th:
        last = None
        for lim, lc in ((th[0], C.YELLOW), (th[1], C.RED)):
            if lo < lim < hi:
                yy = _y(lim)
                dim = tuple(int(c * 0.7) for c in lc)
                for dx in range(0, pw - 2, 11):
                    pygame.draw.line(screen, dim, (px + dx, yy), (px + min(dx + 5, pw), yy), 1)
                if last is None or abs(last - yy) >= 18:
                    text_at(screen, f'{lim:g}', FNT_TINY, lc, px + pw + 8, yy, 'ml')
                    last = yy
    try:
        text_at(screen, datetime.fromtimestamp(t0).strftime('%H:%M'), FNT_TINY, C.MUTED, px, py + ph + 4, 'tl')
        text_at(screen, datetime.fromtimestamp(now).strftime('%H:%M'), FNT_TINY, C.MUTED, px + pw, py + ph + 4, 'tr')
    except Exception:
        pass


# ── Спільні елементи шапки метео-екранів (вимірювання реальної ширини) ────────
def _hdr_location(x, y, big=25, small=19, max_w=300):
    """Локація + дата. Повертає правий край блоку."""
    now = datetime.now()
    loc = db.get_setting('loc_name', 'Munich, Bavaria')
    _ic_pin(x + 10, y + 16)
    lf = GUI.fit_font(loc, max_w, big, True)
    r1 = _t(loc, lf, C.WHITE, x + 28, y + 16 - lf.get_height() // 2, 'tl')
    ds = f"{i18n.weekdays()[now.weekday()]}, {now.strftime('%d.%m.%Y')}"
    df = GUI.fit_font(ds, max_w, small, False)
    r2 = _t(ds, df, C.TEXT2, x + 28, r1.bottom + 6, 'tl')
    return max(r1.right, r2.right)


def _hdr_sun(x, y, fs=21, gap=48):
    """Схід / захід двома рядками. Повертає правий край."""
    sr, ss = _wx_sun()
    f = _wf(fs, True)
    _sunrise_icon(x + 26, y + 20, True, C.YELLOW)
    r1 = _t(sr.strftime('%H:%M') if sr else '--:--', f, C.YELLOW, x + 60, y + 14, 'ml')
    _sunrise_icon(x + 26, y + 20 + gap, False, C.ORANGE)
    r2 = _t(ss.strftime('%H:%M') if ss else '--:--', f, C.ORANGE, x + 60, y + 14 + gap, 'ml')
    return max(r1.right, r2.right)


def _hdr_clock(cx, cy, size, sec_col=None):
    """Годинник ГГ:ХХ + секунди як ЄДИНА група з центром у (cx, cy). Повертає rect."""
    now = datetime.now()
    hf = _wf(size, True); sf = _wf(max(18, int(size * 0.42)), True)
    hw, hh = hf.size(now.strftime('%H:%M')); sw, sh = sf.size('00')
    gw = hw + 10 + sw
    x0 = cx - gw // 2; top = cy - hh // 2
    r = _t(now.strftime('%H:%M'), hf, C.WHITE, x0, top, 'tl')
    # секунди вирівняні по базовій лінії цифр годинника
    base = top + hf.get_ascent()
    _t(now.strftime('%S'), sf, sec_col or C.ACCENT, r.right + 10, base - sf.get_ascent(), 'tl')
    return pygame.Rect(x0, top, gw, hh)


def _hdr_moon(cx, cy, r, label_side='right', fs=19):
    age, illum, idx = wx.moon_phase()
    _draw_moon(cx, cy, r, illum, age < wx.SYNODIC / 2)
    name = wx.moon_name(idx, i18n.get_lang())
    if label_side == 'right':
        _t(name, _wf(fs), C.TEXT2, cx + r + 14, cy - 12, 'ml')
        _t(f'{int(illum * 100)}%', _wf(fs - 2), C.MUTED, cx + r + 14, cy + 14, 'ml')
    else:
        _t(name, _wf(fs), C.TEXT2, cx, cy + r + 8, 'tc')


def _wrap(txt, fnt, max_w):
    return GUI.wrap_lines(txt, fnt, max_w)


def _fit_wrapped(txt, max_w, max_h, start=22, minsize=13, bold=False):
    """Найбільший шрифт, за якого текст із переносами влазить у (max_w × max_h)."""
    for sz in range(start, minsize - 1, -1):
        f = _wf(sz, bold); lines = _wrap(txt, f, max_w)
        if len(lines) * int(sz * 1.28) <= max_h:
            return f, lines, int(sz * 1.28)
    f = _wf(minsize, bold)
    lines = _wrap(txt, f, max_w)
    lh = int(minsize * 1.28)
    return f, lines[:max(1, max_h // lh)], lh


# ── Картки метео-екранів ──────────────────────────────────────────────────────
def _indoor_card(rect, big=56):
    x, y, w, h = rect
    _v12_card(rect, 'У приміщенні' if _uk() else 'Indoor', C.CYAN)
    cy = y + 48 + (h - 48) // 2
    _ic_thermo(x + 40, cy, C.CYAN)
    r = GUI.draw_num_unit(screen, _v12_fmt(temp_disp('temperature'), 1), temp_unit(), x + 70, cy - _wf(big, True).get_height() // 2 - 4,
                          big, 22, C.GREEN, C.TEXT2, int(w * 0.50) - 80)
    hx = x + int(w * 0.52)
    _ic_drop(hx + 16, y + 74, C.BLUE)
    GUI.draw_num_unit(screen, _v12_fmt(cget('humidity'), 0), '%', hx + 44, y + 52, max(28, big - 18), 19, C.WHITE, C.TEXT2, w - (hx - x) - 60)
    if h >= 140:
        _ic_co2(hx + 16, y + h - 34, C.GREEN)
        co = cget('co2'); st, sc = _metric_status('co2', co)
        rr = GUI.draw_num_unit(screen, _v12_fmt(co, 0), 'ppm', hx + 44, y + h - 52, 26, 15, sc if co is not None else C.MUTED, C.MUTED, 150)
        _t('CO₂', _wf(15), C.MUTED, rr.right + 8, rr.bottom - 3, 'bl')


def _outdoor_block(x, y, cw, hh, big=56):
    src = db.get_setting('outdoor_src', 'ble')
    title = ('Надворі · BLE' if src == 'ble' else 'Надворі') if _uk() else ('Outdoor · BLE' if src == 'ble' else 'Outdoor')
    _v12_card((x, y, cw, hh), title, C.BORDER)
    pygame.draw.circle(screen, C.MUTED, (x + cw - 28, y + 25), 6)
    cy = y + 48 + (hh - 48) // 2
    if src == 'off':
        _t('—', _wf(big, True), C.MUTED, x + cw // 2, cy, 'mc'); return
    if src == 'co2':
        _ic_co2(x + 40, cy, C.MUTED)
        GUI.draw_num_unit(screen, _v12_fmt(cget('co2'), 0), 'ppm', x + 72, cy - _wf(big, True).get_height() // 2,
                          big, 20, C.MUTED, C.MUTED, cw - 100)
        _t('джерело: CO₂ (немає BLE)' if _uk() else 'source: CO₂ (no BLE)', FNT_TINY, C.MUTED, x + cw - 20, y + hh - 14, 'br')
        return
    _ic_thermo(x + 40, cy, C.MUTED)
    GUI.draw_num_unit(screen, '13.3', '°C', x + 70, cy - _wf(big, True).get_height() // 2 - 4, big, 22, C.MUTED, C.MUTED, int(cw * 0.50) - 80)
    hx = x + int(cw * 0.52)
    _ic_drop(hx + 16, y + 74, C.MUTED)
    GUI.draw_num_unit(screen, '53', '%', hx + 44, y + 52, max(28, big - 18), 19, C.MUTED, C.MUTED, cw - (hx - x) - 60)
    _t('заглушка — датчик по BLE' if _uk() else 'placeholder — BLE sensor', FNT_TINY, C.MUTED, x + cw - 20, y + hh - 14, 'br')


def _aqi_card(rect):
    x, y, w, h = rect
    _v12_card(rect, 'Якість повітря' if _uk() else 'Air quality', C.GREEN)
    aqi = derived_value('aqi'); st, sc = _metric_status('aqi', aqi)
    _t(st, _wf(20, True), sc, x + w - 20, y + 25, 'mr')
    vf = _wf(30 if h < 130 else 36, True)
    _t(f'AQI {_v12_fmt(aqi, 0)}', vf, C.WHITE, x + 22, y + 44, 'tl')
    bar_y = y + h - (30 if h < 130 else 46)
    bx, bw = x + 22, w - 44
    for i in range(bw):
        pygame.draw.line(screen, _grad_color(i / max(bw - 1, 1)), (bx + i, bar_y), (bx + i, bar_y + 12))
    try:
        mx = bx + int(bw * max(0.0, min(1.0, float(aqi or 0) / 300.0)))
        pygame.draw.rect(screen, C.WHITE, (mx - 2, bar_y - 5, 4, 22), border_radius=2)
    except Exception:
        pass
    if h >= 130:
        for v in (0, 50, 100, 150, 200, 300):
            _t(str(v), FNT_TINY, C.MUTED, bx + int(bw * v / 300), bar_y + 18, 'tc' if 0 < v < 300 else ('tl' if v == 0 else 'tr'))


def _uv_card(rect):
    x, y, w, h = rect
    _v12_card(rect, 'Індекс УФ' if _uk() else 'UV index', C.ORANGE)
    uv, est = _wx_uv()
    lab = ('приблизно' if est else 'з інтернету') if _uk() else ('estimate' if est else 'internet')
    lr = _t(lab, FNT_TINY, C.MUTED, x + w - 20, y + 25, 'mr')
    if not est:
        _net_mark(lr.left - 14, y + 25)
    vf = _wf(44, True)
    vr = _t(('—' if uv is None else str(uv)) + ('~' if est else ''), vf, C.WHITE, x + 22, y + 44 + (h - 44 - vf.get_height()) // 2 - 2, 'tl')
    bx = max(vr.right + 26, x + 110); bw = x + w - 22 - bx
    by = y + 44 + (h - 44) // 2 - 4
    for lo, hi, col in [(0, 3, C.GREEN), (3, 6, C.YELLOW), (6, 8, C.ORANGE), (8, 11, C.RED), (11, 14, C.PURPLE)]:
        x0 = bx + int(bw * lo / 14); x1 = bx + int(bw * hi / 14)
        pygame.draw.rect(screen, col, (x0, by, x1 - x0 - 3, 12), border_radius=4)
    if uv is not None:
        px = bx + int(bw * min(13.5, uv + 0.5) / 14)
        pygame.draw.polygon(screen, C.WHITE, [(px, by - 3), (px - 6, by - 12), (px + 6, by - 12)])
        risk = (['низький', 'помірний', 'високий', 'дуже високий', 'екстремальний'] if _uk()
                else ['low', 'moderate', 'high', 'very high', 'extreme'])
        ri = 0 if uv < 3 else 1 if uv < 6 else 2 if uv < 8 else 3 if uv < 11 else 4
        _t(risk[ri], FNT_TINY, C.TEXT2, bx, by + 20, 'tl')


def _forecast_card(rect, compact=False):
    x, y, w, h = rect
    fc, ftxt = _fc_text()
    if compact:
        _v12_card(rect, None, C.PURPLE)
        s = min(36, (h - 24) // 2)
        _draw_wx_icon(x + 20 + s, y + h // 2 - 6, s, fc['icon'])
        tx = x + 40 + 2 * s
        _t('ПРОГНОЗ' if _uk() else 'FORECAST', FNT_TINY, C.PURPLE, tx, y + 10, 'tl')
        f, lines, lh = _fit_wrapped(ftxt, x + w - 14 - tx, h - 36, 19, 13, True)
        yy = y + 30
        for ln in lines:
            _t(ln, f, C.TEXT, tx, yy, 'tl'); yy += lh
        return
    _v12_card(rect, 'Прогноз' if _uk() else 'Forecast', C.PURPLE)
    s = min(44, (h - 44) // 2)
    _draw_wx_icon(x + 26 + s, y + 44 + (h - 44) // 2 - 10, s, fc['icon'])
    tx = x + 48 + 2 * s
    f, lines, lh = _fit_wrapped(ftxt, x + w - 18 - tx, h - 54, 21, 14)
    yy = y + 44 + (h - 44 - len(lines) * lh) // 2 - 2
    for ln in lines:
        _t(ln, f, C.TEXT, tx, yy, 'tl'); yy += lh


def _wx_pgraph(rect):
    """Тиск за 24 год: графік зверху, під ним шкала часу, далі — окрема смуга тренду."""
    x, y, w, h = rect
    _v12_card(rect, 'Тиск за 24 години' if _uk() else 'Pressure 24h', C.BLUE)
    dig = _pdig()
    now, t0, rows = _window_series('pressure', 24)
    d3 = None
    ph = _ptrend_h()
    if len(rows) > 1:
        old = [v for ts, v in rows if ts <= now - ph * 3600]
        if old:
            d3 = rows[-1][1] - old[-1]
    hdr = f"{_v12_fmt(pressure_disp(), dig)} {pressure_unit_lbl()}"
    r = _t(hdr, _wf(17, True), C.WHITE, x + w - 20, y + 25, 'mr')
    if d3 is not None:
        _t(f'Δ{ph}{"год" if _uk() else "h"} {d3:+.1f}', _wf(15), C.GREEN if d3 >= 0 else C.RED, r.left - 16, y + 25, 'mr')
    band_h = 66 if h >= 300 else 0
    gx, gy = x + 66, y + 54
    gw = w - 66 - 22
    gh = h - 54 - 24 - band_h - (16 if band_h else 10)
    vals = [v for _, v in rows]
    lo, hi = (min(vals) - 1, max(vals) + 1) if vals else (996, 1012)
    if hi - lo < 1: hi = lo + 1
    for i in range(5):
        yy = gy + gh - int(gh * i / 4)
        _t(f'{lo + (hi - lo) * i / 4:.0f}', FNT_TINY, C.MUTED, gx - 10, yy, 'mr')
        pygame.draw.line(screen, C.GRID, (gx, yy), (gx + gw, yy), 1)
    span = max(now - t0, 1)
    drows = _decimate(rows, max(30, gw // 3))
    pts = [(gx + int((ts - t0) / span * gw), gy + gh - int(gh * (v - lo) / (hi - lo))) for ts, v in drows]
    if len(pts) > 1:
        # заливка під кривою (м'яка)
        poly = pts + [(pts[-1][0], gy + gh), (pts[0][0], gy + gh)]
        fs = pygame.Surface((gw + 1, gh + 1), pygame.SRCALPHA)
        pygame.draw.polygon(fs, (C.BLUE[0], C.BLUE[1], C.BLUE[2], 38), [(px - gx, py - gy) for px, py in poly])
        screen.blit(fs, (gx, gy))
        pygame.draw.lines(screen, C.BLUE, False, pts, 3)
        pygame.draw.circle(screen, C.WHITE, pts[-1], 5)
    _t(datetime.fromtimestamp(t0).strftime('%H:%M'), FNT_TINY, C.MUTED, gx, gy + gh + 5, 'tl')
    _t('зараз' if _uk() else 'now', FNT_TINY, C.MUTED, gx + gw, gy + gh + 5, 'tr')
    if band_h and rows:
        GUI._trend_band(screen, (gx, y + h - band_h - 12, gw, band_h), rows,
                        (f'Тренд, кожен стовпець = {ph} год (зміна тиску за період)' if _uk()
                         else f'Trend, {ph} h per bar (pressure change)'), hours=ph)


def _pressure_gauge_card(rect):
    x, y, w, h = rect
    _v12_card(rect, 'Тиск — шкала' if _uk() else 'Pressure gauge', C.PURPLE)
    R = max(50, min(104, h - 110, (w // 2) - 70))
    gcx = x + 60 + R; gcy = y + h - 30
    glo, ghi = 980, 1030
    def pt(fr, rad):
        a = math.radians(180 + 180 * max(0, min(1, fr))); return (gcx + int(math.cos(a) * rad), gcy + int(math.sin(a) * rad))
    for i in range(60):
        pygame.draw.line(screen, wx_lerp((52, 211, 153), (96, 165, 250), i / 60), pt(i / 60, R), pt((i + 1) / 60, R), 10)
    for v in range(980, 1031, 10):
        fr = (v - glo) / (ghi - glo)
        pygame.draw.line(screen, C.BG, pt(fr, R - 6), pt(fr, R + 6), 2)
    for v, anc in ((980, 'mr'), (1005, 'bc'), (1030, 'ml')):
        _t(str(v), FNT_TINY, C.MUTED, *pt((v - glo) / (ghi - glo), R + 12), anc)
    praw = cget('pressure')
    fr = ((praw if praw is not None else 1005) - glo) / (ghi - glo)
    e = pt(fr, R - 18)
    pygame.draw.line(screen, C.WHITE, (gcx, gcy), e, 4); pygame.draw.circle(screen, C.WHITE, (gcx, gcy), 7)
    pygame.draw.circle(screen, C.PURPLE, (gcx, gcy), 3)
    # значення — праворуч від шкали, окрема колонка
    tx = gcx + R + 40
    tw = x + w - 20 - tx
    vf = GUI.fit_font(_v12_fmt(pressure_disp(), _pdig()), tw, 44, True)
    vr = _t(_v12_fmt(pressure_disp(), _pdig()), vf, C.WHITE, tx, y + 64, 'tl')
    _t(pressure_unit_lbl(), _wf(18), C.TEXT2, tx, vr.bottom + 4, 'tl')
    tr, tc = _trend_short('pressure', 1)
    _t(tr if tr and tr != '→' else T('stable'), _wf(18, True), tc, tx, vr.bottom + 36, 'tl')


# ══════════════════════════════ ДИЗАЙН 1 ═════════════════════════════════════
def draw_wx1():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    lx = _hdr_location(24, 26, 25, 19, 270)
    sx = _hdr_sun(lx + 36, 34, 22, 50)
    mcx = C.W - 230
    _hdr_moon(mcx, 84, 34, 'right', 19)
    _hdr_clock((sx + mcx - 34) // 2 + 10, 82, 104)

    y = 156; gap = 16; cw = (C.W - 48 - gap) // 2; hh = 160
    _indoor_card((24, y, cw, hh), 56)
    _outdoor_block(24 + cw + gap, y, cw, hh, 56)

    by = y + hh + 16
    _wx_pgraph((24, by, 720, C.H - by - 20))
    rx = 24 + 720 + 16; rw = C.W - rx - 24
    ah1 = 112; ah2 = 112; ah3 = C.H - 20 - by - ah1 - ah2 - 24
    _aqi_card((rx, by, rw, ah1))
    _uv_card((rx, by + ah1 + 12, rw, ah2))
    _forecast_card((rx, by + ah1 + ah2 + 24, rw, ah3))

    ah = _auto_hide_enabled(); _wx_overlay(_ui_shown[0] or not ah)
    pygame.display.update()


# ══════════════════════════════ ДИЗАЙН 4 ═════════════════════════════════════
def draw_wx4():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    lx = _hdr_location(24, 22, 24, 17, 250)
    sx = _hdr_sun(lx + 26, 24, 19, 46)
    mcx = C.W - 86
    _hdr_moon(mcx, 64, 30, 'below', 16)
    cr = _hdr_clock(sx + 30 + 150, 66, 80)
    fx = cr.right + 28
    _forecast_card((fx, 36, (mcx - 70) - fx, 88), compact=True)   # v46: нижче пігулок BT/мережі

    y = 136; gap = 16; cw = (C.W - 48 - gap) // 2; hh = 150
    _indoor_card((24, y, cw, hh), 52)
    _outdoor_block(24 + cw + gap, y, cw, hh, 52)

    by = y + hh + 16
    _wx_pgraph((24, by, 720, C.H - by - 20))
    rx = 24 + 720 + 16; rw = C.W - rx - 24
    gh = 236
    _pressure_gauge_card((rx, by, rw, gh))
    _aqi_card((rx, by + gh + 12, rw, C.H - 20 - by - gh - 12))

    ah = _auto_hide_enabled(); _wx_overlay(_ui_shown[0] or not ah)
    pygame.display.update()


# ══════════════════════════════ ДИЗАЙН 2 ═════════════════════════════════════
def draw_wx2():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    for y in range(0, C.H, 2):
        t = y / C.H; c = (int(14 + t * 18), int(22 + t * 24), int(48 + t * 38))
        pygame.draw.rect(screen, c, (0, y, C.W, 2))
    lx = _hdr_location(24, 22, 24, 18, 280)
    # чіпи праворуч
    wind = _wx_wind(); uv, uvest = _wx_uv()
    chips = [(_ic_wind, 'Вітер' if _uk() else 'Wind', ('—' if wind is None else f'{int(wind)} км/г'), (200, 215, 240), wind is not None),
             (_ic_gauge, 'Тиск' if _uk() else 'Pressure', f'{_v12_fmt(pressure_disp(), 0)} {pressure_unit_lbl()}', C.PURPLE, False),
             (None, 'УФ-індекс' if _uk() else 'UV index', ('—' if uv is None else f'{uv}{"~" if uvest else ""}'), C.ORANGE, (uv is not None and not uvest))]
    chip_w = 152; cx0 = C.W - 24 - 3 * chip_w
    for i, (ic, lab, val, col, net_src) in enumerate(chips):
        cx = cx0 + i * chip_w
        if ic: ic(cx + 16, 66, col)
        else: _sun_icon(cx + 16, 64, 10, C.ORANGE)
        _t(lab, _wf(14), (190, 205, 235), cx + 40, 40, 'tl')
        vf = GUI.fit_font(val, chip_w - 64, 20, True)
        vr = _t(val, vf, C.WHITE, cx + 40, 60, 'tl')
        if net_src: _net_mark(vr.right + 12, vr.centery)
    _hdr_clock((lx + cx0) // 2, 64, 92, (180, 205, 255))

    def glass(rect, rad=18, al=34):
        gs = pygame.Surface((rect[2], rect[3]), pygame.SRCALPHA)
        pygame.draw.rect(gs, (255, 255, 255, al), (0, 0, rect[2], rect[3]), border_radius=rad)
        pygame.draw.rect(gs, (255, 255, 255, 54), (0, 0, rect[2], rect[3]), 1, border_radius=rad)
        screen.blit(gs, (rect[0], rect[1]))

    glass((24, 124, 760, 288)); fc, ftxt = _fc_text(); _draw_wx_icon(146, 250, 92, fc['icon'])
    _t('У приміщенні' if _uk() else 'Indoor', _wf(21), (200, 215, 240), 272, 142, 'tl')
    tr = _t(_v12_fmt(temp_disp('temperature'), 0), _wf(100, True), C.WHITE, 262, 162, 'tl')
    ur = _t(temp_unit(), _wf(36, True), (210, 220, 240), tr.right + 6, tr.top + 18, 'tl')
    hx = max(ur.right, tr.right) + 40
    _ic_drop(hx + 16, 226, C.BLUE); _t(f"{_v12_fmt(cget('humidity'), 0)} %", _wf(34, True), C.WHITE, hx + 44, 206, 'tl')
    _t('Надворі · BLE' if _uk() else 'Outdoor · BLE', _wf(20), (180, 195, 220), 272, 296, 'tl')
    _ot, _oh, _olive = _outdoor_vals()
    o = _t(_ot if _olive else '13', _wf(58, True), (150, 205, 255), 262, 322, 'tl')
    ou = _t(temp_unit() if _olive else '°C*', _wf(24, True), (180, 195, 220), o.right + 6, o.top + 12, 'tl')
    ox = max(ou.right, o.right) + 40
    _ic_drop(ox + 16, 352, C.BLUE if _olive else C.MUTED); _t(f'{_oh} %' if _olive else '53 %*', _wf(30, True), (180, 195, 220), ox + 44, 334, 'tl')

    glass((800, 124, 456, 136))
    _t('Якість повітря' if _uk() else 'Air quality', _wf(20), (220, 230, 250), 820, 138, 'tl')
    aqi = derived_value('aqi'); st, sc = _metric_status('aqi', aqi)
    _t(f'AQI {_v12_fmt(aqi, 0)}', _wf(32, True), C.WHITE, 820, 166, 'tl'); _t(st, _wf(21, True), sc, 1236, 178, 'tr')
    bx, bw, bar_y = 820, 416, 226
    for i in range(bw):
        pygame.draw.line(screen, _grad_color(i / (bw - 1)), (bx + i, bar_y), (bx + i, bar_y + 12))
    mx = bx + int(bw * max(0.0, min(1.0, float(aqi or 0) / 300.0)))
    pygame.draw.rect(screen, C.WHITE, (mx - 2, bar_y - 5, 4, 22), border_radius=2)

    glass((800, 276, 456, 136)); _t('Погодинно' if _uk() else 'Hourly', _wf(19), (220, 230, 250), 820, 288, 'tl')
    hourly = [('20:00', 'partly', 26), ('21:00', 'cloud', 24), ('22:00', 'cloud', 22), ('23:00', 'rain', 21)]
    for i, (hh, ic, tt) in enumerate(hourly):
        cx = 856 + i * 108
        _t(hh, _wf(15), (210, 220, 240), cx, 326, 'mc'); _draw_wx_icon(cx, 358, 22, ic); _t(f'{tt}°', _wf(20, True), C.WHITE, cx, 394, 'mc')

    glass((24, 428, 1232, 272))
    hdr = ('Прогноз на тиждень  ·  сьогодні — з датчиків, решта — з інтернету' if _uk()
           else 'Weekly forecast  ·  today from sensors, rest from internet')
    hr = _t(hdr, _wf(18), (220, 230, 250), 44, 442, 'tl'); _net_mark(hr.right + 14, hr.centery)
    daily = net.get().get('daily', [])
    names = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'] if _uk() else ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
    dw = (1232 - 40) // 7
    for i in range(7):
        cx = 44 + i * dw + dw // 2
        if daily and i < len(daily):
            d = daily[i]; ic = wx.wmo_icon(d.get('code')); hi = d.get('hi'); lo = d.get('lo')
        else:
            ic = 'partly'; hi = lo = None
        dname = names[(datetime.now().weekday() + i) % 7]
        if i == 0:
            fill_rect(screen, C.ACCENT_D, (44 + i * dw + 8, 478, dw - 16, 206), 14)
            stroke_rect(screen, C.ACCENT, (44 + i * dw + 8, 478, dw - 16, 206), 1, radius=14)
            _t('сьогодні' if _uk() else 'today', _wf(14), C.BLUE, cx, 520, 'mc')
        _t(dname, _wf(22, True), C.WHITE, cx, 498, 'mc')
        _draw_wx_icon(cx, 576, 36, ic)
        hr_ = _t(('—' if hi is None else f'{int(round(hi))}°'), _wf(28, True), C.WHITE, cx, 644, 'mc')
        if lo is not None:
            _t(f'{int(round(lo))}°', _wf(19), (170, 186, 214), hr_.right + 6, hr_.bottom - 3, 'bl')

    ah = _auto_hide_enabled(); _wx_overlay(_ui_shown[0] or not ah)
    pygame.display.update()


# ══════════════════════════ МЕТЕО КЛАСИК ═════════════════════════════════════
def _ic_ble_off(cx, cy, col):
    """Векторна іконка «датчик не підключено»: коло з навскісною рискою."""
    pygame.draw.circle(screen, col, (cx, cy), 22, 3)
    pygame.draw.line(screen, col, (cx - 15, cy + 15), (cx + 15, cy - 15), 3)


def draw_weather():
    global MAIN_RECTS
    screen.fill(C.BG); MAIN_RECTS = {}
    ah = _auto_hide_enabled()
    sidebar_shown = _ui_shown[0] or not ah
    left = _sidebar('__main__') if sidebar_shown else 0
    rx = left + 24; rw = C.W - rx - 24
    cxmid = rx + rw // 2
    now = datetime.now()

    # шапка: місяць | годинник + дата | сонце — три окремі колонки
    age, illum, idx = wx.moon_phase()
    mcx = rx + 70
    _draw_moon(mcx, 92, 44, illum, age < wx.SYNODIC / 2)
    _t(wx.moon_name(idx, i18n.get_lang()), FNT_SMALL, C.TEXT2, mcx, 150, 'tc')
    _t(f"{T('wx_moon')} {int(round(age)) + 1}", FNT_TINY, C.MUTED, mcx, 178, 'tc')
    cr = _hdr_clock(cxmid, 96, 96, C.TEXT2)
    _t(f"{i18n.weekdays()[now.weekday()]}, {now.strftime('%d.%m.%Y')}", FNT_MED, C.TEXT2, cxmid, cr.bottom + 18, 'tc')
    sr, ss = _wx_sun()
    sxx = rx + rw - 80
    _draw_wx_icon(sxx, 92, 36, 'sun')
    _t(f"{T('wx_sunrise')}  {sr.strftime('%H:%M') if sr else '--:--'}", FNT_SMALL, C.YELLOW, sxx, 150, 'tc')
    _t(f"{T('wx_sunset')}  {ss.strftime('%H:%M') if ss else '--:--'}", FNT_SMALL, C.ORANGE, sxx, 178, 'tc')

    gap = 16
    cardw = (rw - gap) // 2
    yb = 232; ch = 200
    inr = (rx, yb, cardw, ch)
    _v12_card(inr, T('wx_indoor'), C.CYAN)
    x, y, w, h = inr
    _t(T('lbl_temperature'), FNT_SMALL, C.MUTED, x + 22, y + 56, 'tl')
    GUI.draw_num_unit(screen, _v12_fmt(temp_disp('temperature'), 1), temp_unit(), x + 22, y + 88, 64, 24, C.WHITE, C.TEXT2, w // 2 - 40)
    _t(T('lbl_humidity'), FNT_SMALL, C.MUTED, x + w // 2 + 12, y + 56, 'tl')
    GUI.draw_num_unit(screen, _v12_fmt(cget('humidity'), 0), '%', x + w // 2 + 12, y + 88, 64, 24, C.WHITE, C.TEXT2, w // 2 - 40)
    pygame.draw.line(screen, C.BORDER, (x + w // 2, y + 58), (x + w // 2, y + h - 22), 1)

    outr = (rx + cardw + gap, yb, cardw, ch)
    ble_on = db.get_setting('ble_enabled', '0') == '1'
    _v12_card(outr, T('wx_outdoor'), C.GREEN if ble_on else C.BORDER)
    x, y, w, h = outr
    if not ble_on:
        if db.get_setting('outdoor_fallback', '0') == '1':
            _t('CO₂', FNT_SMALL, C.MUTED, x + 22, y + 56, 'tl')
            GUI.draw_num_unit(screen, _v12_fmt(cget('co2'), 0), 'ppm', x + 22, y + 88, 64, 24, C.WHITE, C.TEXT2, w - 44)
        else:
            _ic_ble_off(x + w // 2, y + 98, C.MUTED)
            _t(T('wx_ble_wait'), FNT_SMALL, C.MUTED, x + w // 2, y + 140, 'tc')
        pygame.draw.circle(screen, C.MUTED, (x + w - 28, y + 25), 6)

    fc = _wx_forecast()
    y2 = yb + ch + gap; h2 = C.H - y2 - 24
    fr = (rx, y2, cardw, h2)
    _v12_card(fr, T('wx_forecast'), C.PURPLE)
    x, y, w, h = fr
    s = min(56, (h - 60) // 2)
    _draw_wx_icon(x + 30 + s, y + 44 + (h - 44) // 2 - 8, s, fc['icon'])
    txt = fc['text_uk'] if _uk() else fc['text_en']
    tx = x + 60 + 2 * s
    f, lines, lh = _fit_wrapped(txt, x + w - 20 - tx, h - 100, 24, 15)
    yy = y + 44 + (h - 44 - len(lines) * lh) // 2 - 14
    for ln in lines:
        _t(ln, f, C.TEXT, tx, yy, 'tl'); yy += lh
    _t(f"Δ {fc['rate']:+.1f} hPa/h", FNT_TINY, C.MUTED, tx, y + h - 18, 'bl')

    pr = (rx + cardw + gap, y2, cardw, h2)
    _v12_card(pr, T('wx_pressure'), C.BLUE)
    x, y, w, h = pr
    dig = wx.pressure_digits(db.get_setting('pressure_unit', 'hpa'))
    GUI.draw_num_unit(screen, _v12_fmt(pressure_disp(), dig), pressure_unit_lbl(), x + 22, y + 60, 56, 22, C.WHITE, C.TEXT2, w // 2 + 20)
    tr, tc = _trend_short('pressure', 1)
    _t(tr if tr and tr != '→' else T('stable'), FNT_SMALL, tc, x + 22, y + h - 18, 'bl')
    gx = x + w // 2 + 60
    _v14_line((gx, y + 60, x + w - 22 - gx, h - 90), 'pressure', C.BLUE, n=60)

    if not sidebar_shown:
        _pull_tab()
    pygame.display.update()


def _net_indicator(x, y):
    """Індикатор мережі у «пігулці» з фоном — читається поверх будь-якого блоку."""
    on = _net_online()
    col = C.GREEN if on else C.MUTED
    lab = 'online' if on else 'offline'
    tw = FNT_TINY.size(lab)[0]
    if x > C.W // 2:   # на екрані (не в боковій панелі) — з фоном-«пігулкою»
        pill = pygame.Rect(x - 8, y - 20, 30 + tw + 16, 26)
        if pill.right > C.W - 4:
            pill.right = C.W - 4
            x = pill.x + 8
        fill_rect(screen, C.SIDEBAR, pill, radius=13)
        stroke_rect(screen, C.BORDER, pill, 1, radius=13)
    for i, bh in enumerate((5, 9, 13)):
        pygame.draw.rect(screen, col if on else C.BORDER, (x + i * 6, y - bh, 4, bh), border_radius=1)
    if not on:
        pygame.draw.line(screen, C.RED, (x - 2, y - 15), (x + 17, y + 1), 2)
    text_at(screen, lab, FNT_TINY, col, x + 24, y - 7, 'ml')


# ══════════════════════════════════════════════════════════════════════════════
#  v39 — керування екраном (яскравість день/ніч/розклад, вимкнення за розкладом),
#        автомасштаб стрілочних шкал із пам'яттю мін/макс, надійна автопрокрутка,
#        точки інтеграції: remote_api (BLE/хмара) і зовнішній BLE-сенсор (STM32).
# ══════════════════════════════════════════════════════════════════════════════
import display_ctl

i18n._TR.setdefault('tab_power', ('Екран', 'Screen'))
if not any(k == 'power' for k, _l in TABS):
    TABS.append(('power', 'Екран'))


def _wake_main():
    try:
        pygame.event.post(pygame.event.Event(pygame.USEREVENT, {}))
    except Exception:
        pass


# ── Розклад ───────────────────────────────────────────────────────────────────
def _hm_min(s, default):
    try:
        h, m = str(s).split(':')
        return (int(h) % 24) * 60 + (int(m) % 60)
    except Exception:
        return default


def _in_window(now_min, a, b):
    """Чи потрапляє now_min у вікно [a, b) — вікно може переходити через північ."""
    if a == b:
        return False
    if a < b:
        return a <= now_min < b
    return now_min >= a or now_min < b


def _now_min():
    t = datetime.now()
    return t.hour * 60 + t.minute


def _is_night():
    mode = db.get_setting('bright_mode', 'const')
    if mode == 'daynight':
        sr, ss = _wx_sun()
        if sr and ss:
            n = _now_min()
            return not (sr.hour * 60 + sr.minute <= n < ss.hour * 60 + ss.minute)
        return False
    if mode == 'schedule':
        return _in_window(_now_min(), _hm_min(db.get_setting('bright_from', '23:00'), 1380),
                          _hm_min(db.get_setting('bright_to', '07:00'), 420))
    return False


def _bright_target():
    def _pct(k, d):
        try: return max(5, min(100, int(float(db.get_setting(k, d)))))
        except Exception: return int(d)
    if db.get_setting('bright_mode', 'const') == 'const':
        return _pct('bright_day', '100')
    return _pct('bright_night', '30') if _is_night() else _pct('bright_day', '100')


def _sched_off():
    if db.get_setting('screen_off', '0') != '1':
        return False
    return _in_window(_now_min(), _hm_min(db.get_setting('screen_off_from', '00:00'), 0),
                      _hm_min(db.get_setting('screen_off_to', '06:00'), 360))


# стан екрана
_disp = {'on': True, 'level': 100, 'wake_until': 0.0, 'manual': None, 'manual_sched': None,
         'last_tick': 0.0, 'applied': (None, None), 'hw': False}


def _wake_sec():
    try: return max(10, int(float(db.get_setting('wake_sec', '60'))))
    except Exception: return 60


def _tick_display(force=False):
    """Раз на ~2 с рахує бажаний стан екрана й застосовує його. Повертає True,
    якщо щось змінилось (потрібна перемальовка)."""
    now = time.time()
    if not force and now - _disp['last_tick'] < 2:
        return False
    _disp['last_tick'] = now
    off = _sched_off()
    # ручне керування (BLE/додаток) діє до наступної зміни розкладу
    if _disp['manual'] is not None:
        if _disp['manual_sched'] != off:
            _disp['manual'] = None
        else:
            off = not _disp['manual']
    if off and now < _disp['wake_until']:
        off = False
    on = not off
    level = _bright_target()
    changed = (on, level) != _disp['applied']
    if changed:
        hw = display_ctl.set_power(on)
        if on:
            hw = display_ctl.set_level(level) and hw
        _disp['hw'] = hw
        _disp['on'] = on; _disp['level'] = level; _disp['applied'] = (on, level)
    return changed


def _display_touch():
    """Дотик: якщо екран вимкнено — розбудити на wake_sec і «з'їсти» дотик."""
    if _disp['on']:
        return False
    _disp['wake_until'] = time.time() + _wake_sec()
    _disp['manual'] = None
    _tick_display(force=True)
    return True


# Програмне затемнення: огортаємо pygame.display.update, тож усі екрани
# автоматично отримують затемнення/чорний екран без змін у кожній функції малювання.
_orig_display_update = getattr(pygame.display, '_airstation_orig_update', pygame.display.update)
pygame.display._airstation_orig_update = _orig_display_update


def _display_update(*a, **k):
    try:
        if not _disp['hw']:
            if not _disp['on']:
                screen.fill((0, 0, 0))
            elif _disp['level'] < 100:
                ov = pygame.Surface((C.W, C.H))
                ov.fill((0, 0, 0))
                ov.set_alpha(int(255 * (1 - _disp['level'] / 100.0) * 0.92))
                screen.blit(ov, (0, 0))
    except Exception:
        pass
    return _orig_display_update(*a, **k)


pygame.display.update = _display_update


# ── Автомасштаб стрілочних шкал (запам'ятовує мін/макс) ───────────────────────
_GAUGE_MIN_SPAN = {'pressure': 10.0, 'temperature': 6.0, 'humidity': 20.0}
_GAUGE_STEP = {'pressure': 5.0, 'temperature': 1.0, 'humidity': 5.0}
_gauge_mem = {}
_gauge_saved = [0.0]


def gauge_range(key, value=None):
    """(lo, hi) для стрілки: розширюється за фактичними мін/макс (історія + поточне)
    і запам'ятовується в БД — шкала «підлаштовується» під вашу станцію, і стрілка
    реально рухається, а не стоїть на одному місці."""
    if db.get_setting('gauge_auto', '1') != '1':
        return {'pressure': (980.0, 1030.0), 'temperature': (0.0, 40.0), 'humidity': (0.0, 100.0)}.get(key, (0.0, 100.0))
    if db.get_setting('gauge_reset', '') != '':
        for k in list(_GAUGE_MIN_SPAN):
            db.set_setting('gauge_lo_' + k, ''); db.set_setting('gauge_hi_' + k, '')
        _gauge_mem.clear(); db.set_setting('gauge_reset', '')
    mem = _gauge_mem.get(key)
    if mem is None:
        try:
            lo = float(db.get_setting('gauge_lo_' + key, '')); hi = float(db.get_setting('gauge_hi_' + key, ''))
            mem = [lo, hi]
        except Exception:
            mem = [None, None]
        _gauge_mem[key] = mem
    vals = _hist_values(key, 2000)
    if value is not None:
        try: vals = vals + [float(value)]
        except Exception: pass
    if vals:
        mn, mx = min(vals), max(vals)
        mem[0] = mn if mem[0] is None else min(mem[0], mn)
        mem[1] = mx if mem[1] is None else max(mem[1], mx)
    if mem[0] is None:
        return {'pressure': (980.0, 1030.0), 'temperature': (0.0, 40.0), 'humidity': (0.0, 100.0)}.get(key, (0.0, 100.0))
    if time.time() - _gauge_saved[0] > 300:
        _gauge_saved[0] = time.time()
        for k, (a, b) in _gauge_mem.items():
            if a is not None:
                db.set_setting('gauge_lo_' + k, f'{a:.2f}'); db.set_setting('gauge_hi_' + k, f'{b:.2f}')
    lo, hi = mem
    span = max(hi - lo, _GAUGE_MIN_SPAN.get(key, 10.0))
    mid = (lo + hi) / 2
    pad = span * 0.12
    lo, hi = mid - span / 2 - pad, mid + span / 2 + pad
    st = _GAUGE_STEP.get(key, 1.0)
    lo = math.floor(lo / st) * st; hi = math.ceil(hi / st) * st
    if key == 'humidity':
        lo = max(0.0, lo); hi = min(100.0, hi)
    return lo, hi


def _v12_pressure(rect):
    """Міні-барометр у картці середовища: шкала = запам'ятований діапазон."""
    x, y, w, h = rect
    val = pressure_disp()
    unit = pressure_unit_lbl()
    dig = wx.pressure_digits(db.get_setting('pressure_unit', 'hpa'))
    text_at(screen, T('pressure'), FNT_SMALL, C.TEXT2, x + 16, y + 14, 'tl')
    GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, x + 16, y + 46, 32, 16, C.WHITE, C.TEXT2, w - 96)
    tr, tc = _trend_short('pressure', 1)
    text_at(screen, tr if tr and tr != '→' else T('stable'), FNT_TINY, tc, x + 16, y + h - 34, 'tl')
    cx, cy = x + w - 62, y + h - 46
    rr = 44
    for a in range(205, 336, 8):
        rad = math.radians(a)
        p1 = (cx + int(math.cos(rad) * rr), cy + int(math.sin(rad) * rr))
        p2 = (cx + int(math.cos(rad) * (rr - 9)), cy + int(math.sin(rad) * (rr - 9)))
        pygame.draw.line(screen, C.PURPLE if a < 270 else C.BLUE, p1, p2, 2)
    praw = cget('pressure')
    lo, hi = gauge_range('pressure', praw)
    try:
        frac = max(0.0, min(1.0, (float(praw) - lo) / (hi - lo)))
    except Exception:
        frac = 0.5
    ang = math.radians(205 + frac * 130)
    end = (cx + int(math.cos(ang) * (rr - 15)), cy + int(math.sin(ang) * (rr - 15)))
    pygame.draw.line(screen, C.WHITE, (cx, cy), end, 4)
    pygame.draw.circle(screen, C.WHITE, (cx, cy), 5)
    text_at(screen, f'{lo:g}', FNT_TINY, C.MUTED, cx - rr + 4, cy + 12, 'tc')
    text_at(screen, f'{hi:g}', FNT_TINY, C.MUTED, cx + rr - 4, cy + 12, 'tc')


def _pressure_gauge_card(rect):
    x, y, w, h = rect
    _v12_card(rect, 'Тиск — шкала' if _uk() else 'Pressure gauge', C.PURPLE)
    R = max(50, min(104, h - 110, (w // 2) - 70))
    gcx = x + 60 + R; gcy = y + h - 30
    praw = cget('pressure')
    glo, ghi = gauge_range('pressure', praw)
    def pt(fr, rad):
        a = math.radians(180 + 180 * max(0, min(1, fr))); return (gcx + int(math.cos(a) * rad), gcy + int(math.sin(a) * rad))
    for i in range(60):
        pygame.draw.line(screen, wx_lerp((52, 211, 153), (96, 165, 250), i / 60), pt(i / 60, R), pt((i + 1) / 60, R), 10)
    for i in range(6):
        fr = i / 5
        pygame.draw.line(screen, C.BG, pt(fr, R - 6), pt(fr, R + 6), 2)
    mid = (glo + ghi) / 2
    for v, anc in ((glo, 'mr'), (mid, 'bc'), (ghi, 'ml')):
        _t(f'{v:g}', FNT_TINY, C.MUTED, *pt((v - glo) / (ghi - glo), R + 12), anc)
    fr = ((praw if praw is not None else mid) - glo) / (ghi - glo)
    e = pt(fr, R - 18)
    pygame.draw.line(screen, C.WHITE, (gcx, gcy), e, 4); pygame.draw.circle(screen, C.WHITE, (gcx, gcy), 7)
    pygame.draw.circle(screen, C.PURPLE, (gcx, gcy), 3)
    tx = gcx + R + 40
    tw = x + w - 20 - tx
    vf = GUI.fit_font(_v12_fmt(pressure_disp(), _pdig()), tw, 44, True)
    vr = _t(_v12_fmt(pressure_disp(), _pdig()), vf, C.WHITE, tx, y + 64, 'tl')
    _t(pressure_unit_lbl(), _wf(18), C.TEXT2, tx, vr.bottom + 4, 'tl')
    tr, tc = _trend_short('pressure', 1)
    _t(tr if tr and tr != '→' else T('stable'), _wf(18, True), tc, tx, vr.bottom + 36, 'tl')
    _t('авто-шкала' if _uk() else 'auto scale', FNT_TINY, C.MUTED, tx, y + h - 16, 'bl')


# ── Зовнішній BLE-сенсор (STM32) ──────────────────────────────────────────────
_outdoor = {}
_OUTDOOR_FRESH = 600


_OUTDOOR_META = ('sensor', 'fw', 'period', 'params', 'name')


def set_outdoor(d):
    """Приймає дані зовнішнього сенсора (ext_sensor.py, BTHome v2): усі числові
    параметри (temperature, humidity, pressure, battery, voltage, co2, …, rssi) і
    самоопис датчика (sensor, fw, period, params). Безпечно з будь-якого потоку."""
    try:
        clean = {}
        for k, v in d.items():
            if k in _OUTDOOR_META:
                clean[k] = v
            elif isinstance(v, (int, float)) and not isinstance(v, bool):
                clean[k] = float(v)
        clean['ts'] = time.time()
        _outdoor.clear(); _outdoor.update(clean)
        _wake_main()
    except Exception:
        pass


def _outdoor_live():
    return bool(_outdoor) and time.time() - _outdoor.get('ts', 0) < _OUTDOOR_FRESH


def _outdoor_vals():
    """(темп_текст, волога_текст, live)."""
    if _outdoor_live():
        t = _outdoor.get('temperature'); hmd = _outdoor.get('humidity')
        t = wx.temp_convert(t, db.get_setting('temp_unit', 'c')) if t is not None else None
        return _v12_fmt(t, 1), _v12_fmt(hmd, 0), True
    return '13.3', '53', False


def _outdoor_block(x, y, cw, hh, big=56):
    src = db.get_setting('outdoor_src', 'ble')
    live = _outdoor_live()
    title = ('Надворі · BLE' if src == 'ble' else 'Надворі') if _uk() else ('Outdoor · BLE' if src == 'ble' else 'Outdoor')
    _v12_card((x, y, cw, hh), title, C.GREEN if live else C.BORDER)
    pygame.draw.circle(screen, C.GREEN if live else C.MUTED, (x + cw - 28, y + 25), 6)
    cy = y + 48 + (hh - 48) // 2
    if src == 'off':
        _t('—', _wf(big, True), C.MUTED, x + cw // 2, cy, 'mc'); return
    if src == 'co2' and not live:
        _ic_co2(x + 40, cy, C.MUTED)
        GUI.draw_num_unit(screen, _v12_fmt(cget('co2'), 0), 'ppm', x + 72, cy - _wf(big, True).get_height() // 2,
                          big, 20, C.MUTED, C.MUTED, cw - 100)
        _t('джерело: CO₂ (немає BLE)' if _uk() else 'source: CO₂ (no BLE)', FNT_TINY, C.MUTED, x + cw - 20, y + hh - 14, 'br')
        return
    tt, hv, live = _outdoor_vals()
    vc = C.WHITE if live else C.MUTED
    _ic_thermo(x + 40, cy, C.CYAN if live else C.MUTED)
    GUI.draw_num_unit(screen, tt, temp_unit(), x + 70, cy - _wf(big, True).get_height() // 2 - 4, big, 22,
                      C.GREEN if live else C.MUTED, C.TEXT2 if live else C.MUTED, int(cw * 0.50) - 80)
    hx = x + int(cw * 0.52)
    _ic_drop(hx + 16, y + 74, C.BLUE if live else C.MUTED)
    GUI.draw_num_unit(screen, hv, '%', hx + 44, y + 52, max(28, big - 18), 19, vc, C.TEXT2 if live else C.MUTED, cw - (hx - x) - 60)
    if live:
        age = int((time.time() - _outdoor.get('ts', 0)) // 60)
        bits = [('щойно' if age < 1 else f'{age} хв тому') if _uk() else ('just now' if age < 1 else f'{age} min ago')]
        if _outdoor.get('battery') is not None:
            bits.append(f"🔋{int(_outdoor['battery'])}%" if GUI.has_glyph('🔋') else f"бат. {int(_outdoor['battery'])}%")
        if _outdoor.get('sensor'):
            bits.insert(0, str(_outdoor['sensor']))
        _t(' · '.join(bits), FNT_TINY, C.MUTED, x + cw - 20, y + hh - 14, 'br')
    else:
        _t('заглушка — датчик по BLE' if _uk() else 'placeholder — BLE sensor', FNT_TINY, C.MUTED, x + cw - 20, y + hh - 14, 'br')


_grid_data_v38 = _grid_data


def _grid_data():
    d = _grid_data_v38()
    tt, hv, live = _outdoor_vals()
    d['out_temp'] = tt; d['out_hum'] = hv; d['out_live'] = live
    try:
        d['gauge_range'] = {k: gauge_range(k, cget(k)) for k in ('pressure', 'temperature', 'humidity')}
    except Exception:
        pass
    return d


# ── Автопрокрутка: надійна на першому/останньому екрані ───────────────────────
_grid_bad = {}   # sid -> час, коли екран не вдалося намалювати


def _page_screen(delta):
    """Перелистування з обходом по колу. Якщо поточного екрана немає в каруселі
    (вимкнули в меню) — йдемо на перший/останній, а не «через один».
    Екрани, які щойно не вдалося намалювати, пропускаються."""
    scr = _all_screens() or list(SCREENS)
    sid = db.get_setting('screen_id', 'air')
    if sid in scr:
        i = scr.index(sid)
        nxt = None
        for k in range(1, len(scr) + 1):
            cand = scr[(i + delta * k) % len(scr)]
            if time.time() - _grid_bad.get(cand, 0) > 300 or cand == sid:
                nxt = cand; break
        nxt = nxt or scr[(i + delta) % len(scr)]
    else:
        nxt = scr[0] if delta > 0 else scr[-1]
    db.set_setting('screen_id', nxt)
    _ui_last_touch[0] = time.time()
    _slide_shown_at[0] = 0.0


_slide_shown_at = [0.0]   # коли поточний слайд реально з'явився на екрані


def _tick_slideshow():
    """Таймер рахується від моменту, коли слайд НАМАЛЬОВАНО (повільні екрани
    отримують повний час), і стає на паузу на 30 с після будь-якого дотику."""
    if not _slideshow_enabled() or not _disp['on']:
        return False
    if len(_all_screens()) < 2:
        return False
    now = time.time()
    if now - _ui_last_touch[0] < 30 or now - _slideshow_last[0] < 2:
        return False
    if _slide_shown_at[0] == 0.0:
        return False
    if now - _slide_shown_at[0] < _slideshow_sec():
        return False
    _page_screen(1)
    if _auto_hide_enabled():
        _ui_shown[0] = False
    _slideshow_last[0] = now
    return True


def _draw_current_screen():
    global MAIN_RECTS
    sid = db.get_setting('screen_id', 'air')
    scr = _all_screens()
    if scr and sid not in scr:
        sid = scr[0]; db.set_setting('screen_id', sid)
    if sid.startswith('grid:'):
        try:
            MAIN_RECTS = {}
            _draw_grid_screen(sid[5:])
            ah = _auto_hide_enabled()
            _wx_overlay(_ui_shown[0] or not ah)
            if _astro_detail[0]:
                _draw_planet_detail(_astro_detail[0])
            pygame.display.update()
            _grid_bad.pop(sid, None)
        except Exception:
            # зіпсований екран — пропускаємо його в каруселі, показуємо наступний
            _grid_bad[sid] = time.time()
            nxt = [s for s in scr if not s.startswith('grid:') or s not in _grid_bad] or ['air']
            db.set_setting('screen_id', nxt[0])
            draw_main()
    else:
        {'air': draw_main, 'wx1': draw_wx1, 'wx2': draw_wx2, 'wx4': draw_wx4,
         'wx': draw_weather}.get(sid, draw_main)()
    if _slide_shown_at[0] == 0.0:
        _slide_shown_at[0] = time.time()


# ── Вкладка меню «Екран» ──────────────────────────────────────────────────────
_SLIDE_STEPS = [3, 5, 8, 10, 15, 20, 30, 45, 60, 120]


def _hm_shift(key, default, dmin):
    m = (_hm_min(db.get_setting(key, default), _hm_min(default, 0)) + dmin) % 1440
    db.set_setting(key, f'{m // 60:02d}:{m % 60:02d}')


def _time_stepper(key, default, x, y, label):
    """[−] ГГ:ХХ [+], крок 30 хв. Ширина 230 px."""
    text_at(screen, label, FNT_TINY, C.MUTED, x, y, 'tl')
    _v14_button(key + ':-30', (x, y + 22, 46, 40), C.ORANGE, '−')
    text_at(screen, db.get_setting(key, default), FNT_BIG, C.WHITE, x + 115, y + 42, 'mc')
    _v14_button(key + ':+30', (x + 184, y + 22, 46, 40), C.GREEN, '+')


def _pct_stepper(key, default, x, y, label):
    text_at(screen, label, FNT_TINY, C.MUTED, x, y, 'tl')
    _v14_button(key + ':-10', (x, y + 22, 46, 40), C.ORANGE, '−')
    try: v = int(float(db.get_setting(key, default)))
    except Exception: v = int(default)
    text_at(screen, f'{v}%', FNT_BIG, C.WHITE, x + 108, y + 42, 'mc')
    _v14_button(key + ':+10', (x + 170, y + 22, 46, 40), C.GREEN, '+')


def _draw_menu_power_v14():
    x, y = 150, 156
    uk = _uk()
    # Яскравість
    _v12_card((x, y, 1100, 208), 'Яскравість' if uk else 'Brightness', C.YELLOW)
    mode = db.get_setting('bright_mode', 'const')
    _seg_toggle(x + 24, y + 48, 560, 44, [('const', 'Постійна' if uk else 'Constant'),
                                          ('daynight', 'День/ніч' if uk else 'Day/night'),
                                          ('schedule', 'За розкладом' if uk else 'Schedule')], mode, 'bmode')
    if mode == 'const':
        _pct_stepper('bright_day', '100', x + 24, y + 106, 'Рівень' if uk else 'Level')
    else:
        _pct_stepper('bright_day', '100', x + 24, y + 106, 'Вдень' if uk else 'Day')
        _pct_stepper('bright_night', '30', x + 270, y + 106, 'Вночі' if uk else 'Night')
        if mode == 'schedule':
            _time_stepper('bright_from', '23:00', x + 560, y + 106, 'Ніч з' if uk else 'Night from')
            _time_stepper('bright_to', '07:00', x + 830, y + 106, 'до' if uk else 'to')
        else:
            sr, ss = _wx_sun()
            text_at(screen, (f"день: {sr.strftime('%H:%M')}–{ss.strftime('%H:%M')}" if sr and ss else 'день: —'),
                    FNT_SMALL, C.TEXT2, x + 560, y + 148, 'ml')
    text_at(screen, ('зараз: ' if uk else 'now: ') + f"{_disp['level']}% · {display_ctl.describe()}",
            FNT_TINY, C.MUTED, x + 620, y + 25, 'ml')

    # Вимкнення за розкладом
    y2 = y + 222
    _v12_card((x, y2, 1100, 150), 'Вимикати екран за розкладом' if uk else 'Screen off schedule', C.PURPLE)
    _seg_toggle(x + 24, y2 + 54, 230, 44, [('1', T('opt_on')), ('0', T('opt_off'))],
                db.get_setting('screen_off', '0'), 'scroff')
    _time_stepper('screen_off_from', '00:00', x + 300, y2 + 40, 'Вимкнути о' if uk else 'Off at')
    _time_stepper('screen_off_to', '06:00', x + 580, y2 + 40, 'Увімкнути о' if uk else 'On at')
    text_at(screen, ('дотик будить на' if uk else 'tap wakes for'), FNT_TINY, C.MUTED, x + 920, y2 + 40, 'tl')
    _v14_button('wake_sec:-', (x + 920, y2 + 62, 40, 40), C.ORANGE, '−')
    text_at(screen, f'{_wake_sec()} с', FNT_SMALL, C.WHITE, x + 1000, y2 + 82, 'mc')
    _v14_button('wake_sec:+', (x + 1040, y2 + 62, 40, 40), C.GREEN, '+')

    # Стрілочні шкали
    y3 = y2 + 164
    _v12_card((x, y3, 1100, 110), 'Стрілочні шкали' if uk else 'Gauges', C.BLUE)
    _seg_toggle(x + 24, y3 + 50, 380, 44, [('1', 'Авто мін/макс' if uk else 'Auto min/max'),
                                           ('0', 'Фіксовані' if uk else 'Fixed')],
                db.get_setting('gauge_auto', '1'), 'gauto')
    lo, hi = gauge_range('pressure', cget('pressure'))
    text_at(screen, (f'тиск: {lo:g}–{hi:g} hPa' if uk else f'pressure: {lo:g}–{hi:g} hPa'), FNT_SMALL, C.TEXT2, x + 440, y3 + 72, 'ml')
    _v14_button('gauge_reset', (x + 860, y3 + 50, 216, 44), C.RED, 'Скинути пам\'ять' if uk else 'Reset memory')


_draw_menu_screens_v38 = _draw_menu_screens_v14


def _draw_menu_screens_v14():
    _draw_menu_screens_v38()


def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14 = []; _menu_buttons_v13 = []; _menu_source_buttons = []
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, T('menu_title'), FNT_TITLE, C.WHITE, 176, 16, 'tl')
    text_at(screen, T('menu_sub'), FNT_TINY, C.MUTED, 176, 52, 'tl')
    tx = 150; n = len(TABS); tw = (C.W - 150 - 16) // n - 8
    for key, _lab in TABS:
        rect = pygame.Rect(tx, 92, tw, 50)
        _menu_buttons_v14.append(('tab:' + key, rect))
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        lab = T('tab_' + key)
        text_at(screen, lab, GUI.fit_font(lab, tw - 12, 20, False), C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        tx += tw + 8
    tab = _menu_tab[0]
    if tab == 'general': _draw_menu_general_v14()
    elif tab == 'display': _draw_menu_display_v14()
    elif tab == 'screens': _draw_menu_screens_v14()
    elif tab == 'boxes': _draw_menu_boxes_v14()
    elif tab == 'calib': _draw_menu_calib_v14()
    elif tab == 'sensors': _draw_menu_sensors_v14()
    elif tab == 'time': _draw_menu_time_v14()
    elif tab == 'power': _draw_menu_power_v14()
    elif tab == 'app': _draw_menu_app_v14()
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    _draw_dropdown_overlay()
    if _kbd['active']:
        draw_keyboard()
    pygame.display.update()
    return _menu_buttons_v14


_menu_hit_v38 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not pygame.Rect(2, 2, 170, 72).collidepoint(pos):
        for label, rect in list(_menu_buttons_v14):
            if not pygame.Rect(rect).collidepoint(pos):
                continue
            if label.startswith('bmode:'):
                db.set_setting('bright_mode', label.split(':', 1)[1]); _tick_display(True); _menu_msg[0] = T('saved'); return
            if label.startswith('scroff:'):
                db.set_setting('screen_off', label.split(':', 1)[1]); _tick_display(True); _menu_msg[0] = T('saved'); return
            if label.startswith('gauto:'):
                db.set_setting('gauge_auto', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
            if label == 'gauge_reset':
                db.set_setting('gauge_reset', '1'); _menu_msg[0] = 'OK'; return
            if label.startswith('wake_sec:'):
                db.set_setting('wake_sec', str(max(10, min(600, _wake_sec() + (10 if label.endswith('+') else -10))))); return
            for k, d in (('bright_day', '100'), ('bright_night', '30')):
                if label.startswith(k + ':'):
                    try: v = int(float(db.get_setting(k, d)))
                    except Exception: v = int(d)
                    v = max(5, min(100, v + int(label.split(':')[1])))
                    db.set_setting(k, str(v)); _tick_display(True); return
            for k, d in (('bright_from', '23:00'), ('bright_to', '07:00'),
                         ('screen_off_from', '00:00'), ('screen_off_to', '06:00')):
                if label.startswith(k + ':'):
                    _hm_shift(k, d, int(label.split(':')[1])); _tick_display(True); return
            if label in ('slideshow_sec:-', 'slideshow_sec:+'):
                cur = _slideshow_sec()
                if label.endswith('+'):
                    nv = next((s for s in _SLIDE_STEPS if s > cur), _SLIDE_STEPS[-1])
                else:
                    nv = next((s for s in reversed(_SLIDE_STEPS) if s < cur), _SLIDE_STEPS[0])
                db.set_setting('slideshow_sec', str(nv)); return
            break
    _menu_hit_v38(pos, buttons)


def _slideshow_sec():
    try:
        return max(_SLIDE_STEPS[0], min(_SLIDE_STEPS[-1], int(db.get_setting('slideshow_sec', '8'))))
    except Exception:
        return 8


# ── Точки інтеграції: remote_api (BLE / хмара) ───────────────────────────────
def _hook_set_screen(name):
    if name in ('next', 'prev'):
        _page_screen(1 if name == 'next' else -1)
    elif name in _all_screens() or name in _car_available():
        db.set_setting('screen_id', name); _slide_shown_at[0] = 0.0
    _ui_last_touch[0] = time.time()
    _wake_main()
    return db.get_setting('screen_id', 'air')


def _hook_display_on(on):
    _disp['manual'] = bool(on); _disp['manual_sched'] = _sched_off()
    if on:
        _disp['wake_until'] = 0.0
    _disp['last_tick'] = 0.0
    _wake_main()


def _hook_set_brightness(pct):
    pct = max(5, min(100, int(pct)))
    db.set_setting('bright_mode', 'const'); db.set_setting('bright_day', str(pct)); db.set_setting('bright_night', str(pct))
    _disp['last_tick'] = 0.0
    _wake_main()


def _hook_latest():
    out = {}
    with data_lock:
        keys = list(latest.keys())
    for k in keys:
        v = cget(k)
        if v is not None:
            out[k] = v
    out['aqi'] = derived_value('aqi')
    out['ts'] = latest.get('ts', time.time())
    if _outdoor_live():
        out['outdoor'] = dict(_outdoor)
    return out


def _hook_set_setting(k, v):
    db.set_setting(str(k), str(v)); _disp['last_tick'] = 0.0; _wake_main()


HOOKS = {
    'get_screen': lambda: db.get_setting('screen_id', 'air'),
    'set_screen': _hook_set_screen,
    'list_screens': lambda: list(_all_screens()),
    'display_on': _hook_display_on,
    'is_display_on': lambda: bool(_disp['on']),
    'set_brightness': _hook_set_brightness,
    'get_brightness': lambda: int(_disp['level']),
    'latest': _hook_latest,
    'set_outdoor': set_outdoor,
    'get_setting': lambda k, d='': db.get_setting(str(k), d),
    'set_setting': _hook_set_setting,
    'version': _app_version,
}


def _start_integrations():
    """Викликається з main() після старту мережі. Модуль remote_api (BLE-сервер,
    хмара) — необов'язковий: якщо його немає чи він падає, станція працює як раніше."""
    _tick_display(force=True)

    def _bg():
        # v6.40: спершу доставляємо бібліотеки BLE/хмари (pip, у фоні), потім стартуємо
        try:
            import deps
            deps.ensure(log=print)
        except Exception as e:
            print('deps failed:', e)
        try:
            import remote_api
            remote_api.start(HOOKS)
        except ImportError:
            pass
        except Exception as e:
            print('remote_api start failed:', e)

    import threading
    threading.Thread(target=_bg, name='integrations', daemon=True).start()


# ── Вкладка «Додаток»: QR-код для завантаження Android-додатка ───────────────
i18n._TR.setdefault('tab_app', ('Додаток', 'App'))
if not any(k == 'app' for k, _l in TABS):
    TABS.append(('app', 'Додаток'))

_QR_CACHE = {}


def _app_url():
    return db.get_setting('app_url', '') or getattr(C, 'APP_URL', '')


def _draw_qr(url, x, y, size):
    """Малює QR-код (вбудований qrcodegen, без зовнішніх залежностей). Повертає rect."""
    try:
        if url not in _QR_CACHE:
            import qrcodegen
            q = qrcodegen.QrCode.encode_text(url, qrcodegen.QrCode.Ecc.MEDIUM)
            n = q.get_size()
            _QR_CACHE[url] = [[q.get_module(c, r) for c in range(n)] for r in range(n)]
        m = _QR_CACHE[url]
        n = len(m); quiet = 4
        cell = max(2, size // (n + 2 * quiet))
        full = cell * (n + 2 * quiet)
        pygame.draw.rect(screen, C.WHITE, (x, y, full, full), border_radius=8)
        ox = x + quiet * cell; oy = y + quiet * cell
        for r in range(n):
            row = m[r]
            for c in range(n):
                if row[c]:
                    screen.fill((0, 0, 0), (ox + c * cell, oy + r * cell, cell, cell))
        return pygame.Rect(x, y, full, full)
    except Exception as e:
        r = pygame.Rect(x, y, size, size)
        stroke_rect(screen, C.RED, r, 2, radius=8)
        text_at(screen, 'QR: ' + str(e)[:30], FNT_TINY, C.RED, r.centerx, r.centery, 'mc')
        return r


def _draw_menu_app_v14():
    uk = _uk()
    url = _app_url()
    qr = _draw_qr(url, 150, 160, 440)
    x = qr.right + 40
    text_at(screen, 'Android-додаток AirStation' if uk else 'AirStation Android app', FNT_BIG, C.WHITE, x, 170, 'tl')
    lines = ([
        '1. Відскануйте QR-код камерою телефона.',
        '2. Завантажте та встановіть airstation.apk',
        '    (дозвольте «встановлення з невідомих джерел»).',
        '3. Увімкніть Bluetooth і знайдіть станцію в додатку.',
    ] if uk else [
        '1. Scan the QR code with your phone camera.',
        '2. Download and install airstation.apk',
        '    (allow "install unknown apps").',
        '3. Turn on Bluetooth and find the station in the app.',
    ])
    yy = 226
    for ln in lines:
        text_at(screen, ln, FNT_SMALL, C.TEXT2, x, yy, 'tl'); yy += 34
    yy += 16
    text_at(screen, 'Bluetooth:', FNT_SMALL, C.MUTED, x, yy, 'tl')
    text_at(screen, db.get_setting('ble_name', getattr(C, 'BLE_NAME', 'AirStation')), FNT_SMALL, C.CYAN, x + 130, yy, 'tl')
    # v6.41: стан BLE зі значка (ефір / підключено / помилка …)
    try:
        _sh, st_txt, st_col, _st = _bt_state()
    except Exception:
        st_txt, st_col = '—', C.MUTED
    text_at(screen, st_txt, FNT_TINY, st_col, x + 340, yy + 4, 'tl')
    yy += 40
    text_at(screen, ('Посилання:' if uk else 'Link:'), FNT_TINY, C.MUTED, x, yy, 'tl')
    f = GUI.fit_font(url, C.W - x - 30, 16, False, minsize=10)
    for i, ln in enumerate(GUI.wrap_lines(url.replace('/', '/ '), f, C.W - x - 30)[:3]):
        text_at(screen, ln.replace('/ ', '/'), f, C.TEXT2, x, yy + 22 + i * 22, 'tl')


# ── Тап по графіку/показнику → повноекранний графік з історією ────────────────
_CHART_ALIAS = {'aqi': 'pm2_5', 'iaq': 'co2', 'eco2': 'co2', 'pm1_0': 'pm2_5', 'pm4_0': 'pm10'}


def _chart_key(k):
    k = _CHART_ALIAS.get(k, k)
    return k if k in _GRAPH_META else None


def _reg_tap(key, rect):
    k = _chart_key(key)
    if k:
        MAIN_RECTS['chart:' + k + ':' + str(len(MAIN_RECTS))] = pygame.Rect(rect)


def _main_taps():
    """Тап-зони для вбудованих екранів (за поточним екраном)."""
    sid = db.get_setting('screen_id', 'air')
    if sid == 'wx1' or sid == 'wx4':
        cw = (C.W - 48 - 16) // 2
        y = 156 if sid == 'wx1' else 136; hh = 160 if sid == 'wx1' else 150
        _reg_tap('temperature', (24, y, cw // 2, hh)); _reg_tap('humidity', (24 + cw // 2, y, cw // 2, hh))
        by = y + hh + 16
        _reg_tap('pressure', (24, by, 720, C.H - by - 20))
        rx = 760
        if sid == 'wx1':
            _reg_tap('aqi', (rx, by, C.W - rx - 24, 112))
        else:
            _reg_tap('pressure', (rx, by, C.W - rx - 24, 236))
            _reg_tap('aqi', (rx, by + 248, C.W - rx - 24, C.H - 20 - by - 248))
    elif sid == 'wx2':
        _reg_tap('temperature', (24, 124, 760, 288)); _reg_tap('aqi', (800, 124, 456, 136))
    elif sid == 'wx':
        _reg_tap('pressure', (C.W // 2, 448, C.W // 2 - 24, C.H - 472))
        _reg_tap('temperature', (24, 232, C.W // 4, 200)); _reg_tap('humidity', (24 + C.W // 4, 232, C.W // 4, 200))
    elif sid == 'air':
        pass   # бокси вже зареєстровані; додаємо великий графік і картку середовища нижче


_draw_main_v39 = draw_main


def draw_main():
    _draw_main_v39()
    # великий графік на головному екрані + картка температури/вологості/тиску
    try:
        ah = _auto_hide_enabled(); left = 248 if (_ui_shown[0] or not ah) else 0
        rx = left + 18; rw = C.W - rx - 16
        top = 58 if (_header_pref() and (_ui_shown[0] or not ah)) else 14
        env_w = rw - 330 - 14; colw = env_w // 3
        _reg_tap('temperature', (rx, top, colw, 152)); _reg_tap('humidity', (rx + colw, top, colw, 152))
        _reg_tap('pressure', (rx + 2 * colw, top, colw, 152))
        y3 = top + 152 + 12 + 168 + 12
        _reg_tap(db.get_setting('main_graph', 'co2'), (rx + 432 + 14, y3, rw - 446, C.H - y3 - 30))
    except Exception:
        pass


def _grid_taps(name):
    try:
        lay = _LAYOUT_CACHE.get(os.path.join(_layout_dir(), name + '.json'))
        cols = lay.get('cols', GUI.GRID_COLS); rows = lay.get('rows', GUI.GRID_ROWS)
        for b in lay.get('blocks', []):
            t = b.get('type'); p = b.get('p', {}) or {}
            r = GUI.cell_rect(b['col'], b['row'], b['w'], b['h'], C.W, C.H, cols, rows)
            if t in ('metric', 'gauge'):
                _reg_tap(p.get('key', 'pressure' if t == 'gauge' else 'co2'), r)
            elif t == 'pressure_graph':
                _reg_tap('pressure', r)
            elif t == 'aqi_bar':
                _reg_tap('aqi', r)
    except Exception:
        pass


_draw_grid_screen_v20 = _draw_grid_screen


def _draw_grid_screen(name):
    _draw_grid_screen_v20(name)
    _grid_taps(name)


_dcs_v39 = _draw_current_screen


def _draw_current_screen():
    _dcs_v39()
    if not db.get_setting('screen_id', 'air').startswith('grid:'):
        _main_taps()


def clickable_rects() -> dict:
    """Ключі виду chart:<key>:<n> перетворюємо на <key> — головний цикл відкриває
    повноекранний графік. Бічна панель (__menu__ тощо) має пріоритет."""
    out = {}
    for k, r in MAIN_RECTS.items():
        if k.startswith('__'):
            out[k] = r
    for k, r in MAIN_RECTS.items():
        if k.startswith('chart:'):
            out.setdefault(k.split(':')[1] + '#' + k.split(':')[2], r)
        elif not k.startswith('__'):
            ck = _chart_key(k)
            if ck:
                out.setdefault(ck + '#b' + k, r)
    return out


# ══════════════════════════════════════════════════════════════════════════════
#  v41 — Bluetooth: самоперевірка при старті, значок стану (вимк / старт / ефір /
#        підключено / помилка), вкладка меню «Bluetooth»; барометр: шкала
#        авто або вручну (мін/макс); шкали-«прилади» (сегментована дуга 240°).
# ══════════════════════════════════════════════════════════════════════════════
def _bt_diag():
    try:
        import ble_diag
        return ble_diag
    except Exception:
        return None


_BT_COLS = {'muted': C.MUTED, 'yellow': C.YELLOW, 'blue': C.BLUE, 'green': C.GREEN,
            'orange': C.ORANGE, 'red': C.RED}


def _bt_state():
    """(коротко, довго, колір, стан)."""
    D = _bt_diag()
    if D is None:
        return ('BT —', '—', C.MUTED, 'off')
    sh, lo, ck = D.status_text(_uk())
    return sh, lo, _BT_COLS.get(ck, C.MUTED), D.INFO['state']


def _bt_rune(cx, cy, h, col, w=2):
    """Векторний знак Bluetooth (у шрифті його немає)."""
    a = h // 2; b = max(3, h // 4)
    pts_top = [(cx - b, cy - b), (cx + b, cy + b), (cx, cy + a), (cx, cy - a), (cx + b, cy - b), (cx - b, cy + b)]
    pygame.draw.lines(screen, col, False, pts_top, w)


def _bt_badge(x, y, right=False, reg=True):
    """Пігулка стану BT. (x, y) — лівий (або правий, right=True) центр. Повертає rect."""
    sh, _lo, col, st = _bt_state()
    tw = FNT_TINY.size(sh)[0]
    w = 36 + tw + 12
    r = pygame.Rect(0, 0, w, 26)
    if right:
        r.midright = (x, y)
    else:
        r.midleft = (x, y)
    fill_rect(screen, C.SIDEBAR, r, radius=13)
    stroke_rect(screen, col if st in ('error', 'connected') else C.BORDER, r, 1, radius=13)
    # «ефір» блимає, «старт» — напівяскравий
    rc = col
    if st == 'advertising' and int(time.time() * 2) % 2:
        rc = tuple(int(c * 0.55) for c in col)
    _bt_rune(r.x + 16, r.centery, 14, rc, 2)
    if st == 'connected':
        pygame.draw.circle(screen, C.GREEN, (r.x + 25, r.y + 7), 3)
    elif st == 'error':
        pygame.draw.circle(screen, C.RED, (r.x + 25, r.y + 7), 3)
    text_at(screen, sh, FNT_TINY, col, r.x + 32, r.centery, 'ml')
    if reg:
        MAIN_RECTS['__bt__'] = r.inflate(8, 10)
    return r


_sidebar_v38 = _sidebar


def _sidebar(active_key):
    left = _sidebar_v38(active_key)
    # низ панелі: час + значок BT, дата, мережа + версія — без накладань
    try:
        screen.fill(C.SIDEBAR, (0, C.H - 100, left, 100))
        now = datetime.now()
        text_at(screen, now.strftime('%H:%M:%S'), FNT_TINY, C.TEXT2, 24, C.H - 98, 'tl')
        _bt_badge(left - 16, C.H - 88, right=True)
        text_at(screen, now.strftime('%d.%m.%Y'), FNT_TINY, C.TEXT2, 24, C.H - 66, 'tl')
        _net_indicator_v38(24, C.H - 18)
        text_at(screen, 'v' + _app_version(), FNT_TINY, C.MUTED, left - 24, C.H - 32, 'tr')
    except Exception as e:
        print('sidebar v41:', e)
    return left


_net_indicator_v38 = _net_indicator


def _net_indicator(x, y):
    _net_indicator_v38(x, y)
    if x > C.W // 2:      # на метео-екранах: пігулка BT зліва від пігулки мережі
        try:
            _bt_badge(x - 16, y - 7, right=True)
        except Exception as e:
            print('bt badge:', e)


# ── Барометр: шкала авто / вручну ─────────────────────────────────────────────
_gauge_range_v39 = gauge_range


def _p_manual():
    try:
        lo = float(db.get_setting('gauge_p_min', '990')); hi = float(db.get_setting('gauge_p_max', '1030'))
        return (lo, hi) if hi - lo >= 2 else (lo, lo + 2)
    except Exception:
        return (990.0, 1030.0)


def gauge_range(key, value=None):
    if key == 'pressure' and db.get_setting('gauge_p_mode', 'auto') == 'manual':
        return _p_manual()
    return _gauge_range_v39(key, value)


_MM_CACHE = {}


def _mm24(key):
    """(мін, макс) за 24 год з БД, кеш на 60 с."""
    c = _MM_CACHE.get(key)
    if c and time.time() - c[0] < 60:
        return c[1]
    res = None
    try:
        vals = [v for _ts, v in db.query(key, 24) if v is not None]
        if vals:
            off = _cal(key) if '_cal' in globals() else 0.0
            res = (min(vals) + off, max(vals) + off)
    except Exception:
        res = None
    _MM_CACHE[key] = (time.time(), res)
    return res


_GAUGE_KEYS = ('pressure', 'temperature', 'humidity', 'co2', 'voc_index', 'nox_index', 'pm2_5', 'pm10')
_grid_data_v39 = _grid_data


def _grid_data():
    d = _grid_data_v39()
    try:
        d['gauge_range'] = {k: gauge_range(k, cget(k)) for k in ('pressure', 'temperature', 'humidity')}
        d['gauge_raw'] = {k: cget(k) for k in _GAUGE_KEYS}
        d['gauge_mm'] = {k: _mm24(k) for k in _GAUGE_KEYS}
        d['press_dig'] = _pdig()
    except Exception as e:
        print('grid data v41:', e)
    return d


def _pressure_gauge_card(rect):
    """Картка барометра: шкала-«прилад» + тренд."""
    x, y, w, h = rect
    manual = db.get_setting('gauge_p_mode', 'auto') == 'manual'
    _v12_card(rect, 'Барометр' if _uk() else 'Barometer', C.PURPLE)
    praw = cget('pressure')
    glo, ghi = gauge_range('pressure', praw)
    side = max(150, min(220, w // 3))
    gw = w - side - 20
    R = int(max(40, min((gw - 50) / 2, (h - 64) / 1.55)))
    cx = x + 20 + gw // 2
    cy = y + 50 + R
    GUI.rc_gauge(screen, cx, cy, R, praw, glo, ghi, 'pressure', pressure_unit_lbl(), 1,
                 mm=_mm24('pressure'), text=_v12_fmt(pressure_disp(), _pdig()))
    tx = x + w - side
    tr, tc = _trend_short('pressure', 1)
    _t('3 год' if _uk() else '3 h', FNT_TINY, C.MUTED, tx, y + 56, 'tl')
    _t(tr if tr and tr != '→' else T('stable'), _wf(20, True), tc, tx, y + 78, 'tl')
    mm = _mm24('pressure')
    if mm:
        _t(('24 год: ' if _uk() else '24 h: ') + f'{mm[0]:.0f}–{mm[1]:.0f}', FNT_TINY, C.CYAN, tx, y + 116, 'tl')
    _t((('шкала вручну' if manual else 'авто-шкала') if _uk() else ('manual scale' if manual else 'auto scale')),
       FNT_TINY, C.MUTED, tx, y + h - 16, 'bl')


def _v12_pressure(rect):
    """Міні-барометр у картці середовища: число зліва, міні-прилад справа."""
    x, y, w, h = rect
    val = pressure_disp()
    unit = pressure_unit_lbl()
    dig = _pdig()
    text_at(screen, T('pressure'), FNT_SMALL, C.TEXT2, x + 16, y + 14, 'tl')
    GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, x + 16, y + 46, 32, 16, C.WHITE, C.TEXT2, w - 120)
    tr, tc = _trend_short('pressure', 1)
    text_at(screen, tr if tr and tr != '→' else T('stable'), FNT_TINY, tc, x + 16, y + h - 34, 'tl')
    praw = cget('pressure')
    lo, hi = gauge_range('pressure', praw)
    R = int(max(26, min(46, (h - 30) / 1.6, (w - 160) / 2)))
    cx, cy = x + w - R - 22, y + 22 + R
    GUI.rc_gauge(screen, cx, cy, R, praw, lo, hi, 'pressure', '', 0, mm=_mm24('pressure'),
                 text='', status=False, thick=max(6, R // 5), nseg=24, edge_labels=False)


# ── Вкладка меню «Екран»: картка шкал з режимом барометра ────────────────────
def _hpa_stepper(key, default, x, y, label):
    text_at(screen, label, FNT_TINY, C.MUTED, x, y, 'tl')
    _v14_button(key + ':-5', (x, y + 22, 46, 40), C.ORANGE, '−')
    try: v = float(db.get_setting(key, default))
    except Exception: v = float(default)
    text_at(screen, f'{v:g}', FNT_BIG, C.WHITE, x + 110, y + 42, 'mc')
    _v14_button(key + ':+5', (x + 174, y + 22, 46, 40), C.GREEN, '+')


_draw_menu_power_v39 = _draw_menu_power_v14


def _draw_menu_power_v14():
    # старі картки 1–2 малює v39; картку шкал малюємо нову, поверх
    _draw_menu_power_v39()
    global _menu_buttons_v14
    x, y = 150, 156
    y3 = y + 222 + 164
    # прибираємо кнопки старої картки шкал
    _menu_buttons_v14[:] = [(l, r) for (l, r) in _menu_buttons_v14
                            if not (l.startswith('gauto:') or l == 'gauge_reset')]
    screen.fill(C.BG, (x - 4, y3 - 4, 1110, C.H - y3 - 26))
    uk = _uk()
    _v12_card((x, y3, 1100, 130), 'Стрілочні шкали' if uk else 'Gauges', C.BLUE)
    pmode = db.get_setting('gauge_p_mode', 'auto')
    text_at(screen, 'Барометр' if uk else 'Barometer', FNT_TINY, C.MUTED, x + 24, y3 + 46, 'tl')
    _seg_toggle(x + 24, y3 + 68, 280, 44, [('auto', 'Авто' if uk else 'Auto'),
                                           ('manual', 'Вручну' if uk else 'Manual')], pmode, 'gpmode')
    if pmode == 'manual':
        _hpa_stepper('gauge_p_min', '990', x + 330, y3 + 46, 'мін, hPa' if uk else 'min, hPa')
        _hpa_stepper('gauge_p_max', '1030', x + 580, y3 + 46, 'макс, hPa' if uk else 'max, hPa')
    else:
        lo, hi = gauge_range('pressure', cget('pressure'))
        text_at(screen, (f'зараз: {lo:g}–{hi:g} hPa' if uk else f'now: {lo:g}–{hi:g} hPa'),
                FNT_SMALL, C.TEXT2, x + 330, y3 + 76, 'ml')
        _v14_button('gauge_reset', (x + 580, y3 + 66, 220, 44), C.RED, 'Скинути пам\'ять' if uk else 'Reset memory')
    text_at(screen, 'Темп., вологість' if uk else 'Temp, humidity', FNT_TINY, C.MUTED, x + 846, y3 + 46, 'tl')
    _seg_toggle(x + 846, y3 + 68, 236, 44, [('1', 'Авто' if uk else 'Auto'), ('0', 'Фікс.' if uk else 'Fixed')],
                db.get_setting('gauge_auto', '1'), 'gauto')


# ── Вкладка меню «Bluetooth» ──────────────────────────────────────────────────
i18n._TR.setdefault('tab_bt', ('Bluetooth', 'Bluetooth'))
if not any(k == 'bt' for k, _l in TABS):
    TABS.append(('bt', 'Bluetooth'))


def _ago(ts):
    if not ts:
        return '—'
    s = int(time.time() - ts)
    if s < 60: return f'{s} с' if _uk() else f'{s} s'
    if s < 3600: return f'{s // 60} хв' if _uk() else f'{s // 60} min'
    return f'{s // 3600} год' if _uk() else f'{s // 3600} h'


def _draw_menu_bt_v14():
    uk = _uk()
    D = _bt_diag()
    sh, lo, col, st = _bt_state()
    info = D.INFO if D else {}
    x, y = 150, 156
    # ── Стан ──
    _v12_card((x, y, 560, 300), 'Стан Bluetooth' if uk else 'Bluetooth status', col)
    big = pygame.Rect(x + 24, y + 52, 64, 64)
    fill_rect(screen, tuple(int(c * 0.25) for c in col), big, radius=32)
    _bt_rune(big.centerx, big.centery, 34, col, 4)
    head = lo if st != 'error' else ('помилка' if uk else 'error')
    f = GUI.fit_font(head, 560 - 130, 26, True, minsize=14)
    text_at(screen, head, f, col, x + 108, y + 70, 'ml')
    text_at(screen, ('з ' if uk else 'since ') + time.strftime('%H:%M:%S', time.localtime(info.get('since', time.time()))),
            FNT_TINY, C.MUTED, x + 108, y + 100, 'ml')
    yy = y + 128
    if st in ('error', 'no_lib') and info.get('detail'):
        for ln in GUI.wrap_lines(D.short(info['detail'], 150), FNT_TINY, 510)[:2]:
            text_at(screen, ln, FNT_TINY, C.RED, x + 24, yy, 'tl'); yy += 22
    hint = info.get('hint') or ''
    if hint:
        for ln in GUI.wrap_lines(hint, FNT_TINY, 510)[:2]:
            text_at(screen, ln, FNT_TINY, C.YELLOW, x + 24, yy, 'tl'); yy += 22
    yy += 6
    rows = [('Ім\'я' if uk else 'Name', db.get_setting('ble_name', getattr(C, 'BLE_NAME', 'AirStation'))),
            ('Адреса' if uk else 'Address', (info.get('address') or '—') + (f"  ·  BlueZ {info['bluez']}" if info.get('bluez') else '')),
            ('Клієнти' if uk else 'Clients', str(info.get('clients', 0)) + ('  ·  ' + ('команд: ' if uk else 'cmds: ') + str(info.get('rx_count', 0)))),
            ('Остання команда' if uk else 'Last command', _ago(info.get('last_rx')))]
    for k, v in rows:
        if yy > y + 280:
            break
        text_at(screen, k, FNT_TINY, C.MUTED, x + 24, yy, 'tl')
        text_at(screen, str(v), GUI.fit_font(str(v), 330, 16, False, minsize=11), C.TEXT, x + 200, yy, 'tl')
        yy += 26

    # ── Керування ──
    y2 = y + 314
    _v12_card((x, y2, 560, 230), 'Керування' if uk else 'Control', C.ACCENT)
    text_at(screen, 'Bluetooth', FNT_TINY, C.MUTED, x + 24, y2 + 44, 'tl')
    _seg_toggle(x + 24, y2 + 66, 240, 44, [('1', T('opt_on')), ('0', T('opt_off'))],
                db.get_setting('ble_ctl', '1'), 'btctl')
    _v14_button('bt:restart', (x + 290, y2 + 66, 246, 44), C.BLUE, 'Перезапустити' if uk else 'Restart')
    pin = db.get_setting('remote_pin', '')
    text_at(screen, ('Ім\'я в ефірі' if uk else 'Advertised name'), FNT_TINY, C.MUTED, x + 24, y2 + 124, 'tl')
    _v14_button('bt:name', (x + 24, y2 + 146, 240, 44), C.PURPLE, 'Змінити ім\'я' if uk else 'Rename')
    text_at(screen, ('PIN для керування: ' if uk else 'Control PIN: ') + ('••••' if pin else ('немає' if uk else 'none')),
            FNT_TINY, C.MUTED, x + 290, y2 + 124, 'tl')
    _v14_button('bt:pin', (x + 290, y2 + 146, 120, 44), C.PURPLE, 'PIN')
    if pin:
        _v14_button('bt:nopin', (x + 418, y2 + 146, 118, 44), C.RED, 'Прибрати' if uk else 'Remove')

    # ── Самоперевірка ──
    rx = x + 574; rw = 1100 - 574
    busy = info.get('busy', '')
    _v12_card((rx, y, rw, 404), 'Самоперевірка' if uk else 'Self-test', C.GREEN)
    if info.get('checked_at'):
        text_at(screen, time.strftime('%H:%M:%S', time.localtime(info['checked_at'])), FNT_TINY, C.MUTED,
                rx + rw - 18, y + 25, 'mr')
    yy = y + 52
    checks = info.get('checks') or []
    if not checks:
        text_at(screen, ('ще не виконувалась' if uk else 'not run yet'), FNT_SMALL, C.MUTED, rx + 24, yy, 'tl')
    for c in checks[:10]:
        ok = c.get('ok')
        cc = C.GREEN if ok is True else (C.RED if ok is False else C.YELLOW)
        pygame.draw.circle(screen, cc, (rx + 30, yy + 10), 6)
        if ok is True:
            pygame.draw.lines(screen, C.BG, False, [(rx + 27, yy + 10), (rx + 29, yy + 12), (rx + 33, yy + 7)], 2)
        t = c.get('title', '')
        text_at(screen, t, GUI.fit_font(t, rw - 64, 17, False, minsize=11), C.TEXT if ok is not False else C.RED,
                rx + 46, yy + 10, 'ml')
        yy += 30
    if busy:
        text_at(screen, ('перевіряю…' if busy == 'test' else 'виправляю…') if uk else
                ('testing…' if busy == 'test' else 'fixing…'), FNT_SMALL, C.YELLOW, rx + 24, y + 404 - 82, 'tl')
    _v14_button('bt:test', (rx + 20, y + 404 - 58, 230, 44), C.GREEN, 'Перевірити' if uk else 'Run test')
    _v14_button('bt:fix', (rx + 262, y + 404 - 58, rw - 282, 44), C.ORANGE, 'Виправити' if uk else 'Auto-fix')

    # ── Журнал ──
    ly = y + 418
    _v12_card((rx, ly, rw, y2 + 230 - ly), 'Журнал' if uk else 'Log', C.MUTED)
    lines = list(D.LOG)[-4:] if D else []
    yy = ly + 46
    for ln in lines:
        while ln and FNT_TINY.size(ln)[0] > rw - 40:
            ln = ln[:-2] + '…' if not ln.endswith('…') else ln[:-2] + '…'
        text_at(screen, ln, FNT_TINY, C.TEXT2, rx + 20, yy, 'tl'); yy += 22


def _bt_set_name(nm):
    nm = (nm or '').strip()[:20]
    if not nm or nm == 'custom':
        return
    db.set_setting('ble_name', nm); _menu_msg[0] = T('saved')
    _bt_restart()


def _bt_set_pin(p):
    p = ''.join(ch for ch in (p or '') if ch.isdigit())
    if 4 <= len(p) <= 8:
        db.set_setting('remote_pin', p); _menu_msg[0] = T('saved')
    else:
        _menu_msg[0] = 'PIN: 4–8 цифр' if _uk() else 'PIN: 4–8 digits'


def _bt_restart():
    try:
        import ble_server
        ble_server.restart()
    except Exception as e:
        _menu_msg[0] = 'BLE: ' + str(e)[:60]


def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14 = []; _menu_buttons_v13 = []; _menu_source_buttons = []
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, T('menu_title'), FNT_TITLE, C.WHITE, 176, 16, 'tl')
    text_at(screen, T('menu_sub'), FNT_TINY, C.MUTED, 176, 52, 'tl')
    try:
        _bt_badge(C.W - 20, 34, right=True, reg=False)
    except Exception:
        pass
    tx = 150; n = len(TABS); tw = (C.W - 150 - 16) // n - 8
    for key, _lab in TABS:
        rect = pygame.Rect(tx, 92, tw, 50)
        _menu_buttons_v14.append(('tab:' + key, rect))
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        lab = T('tab_' + key)
        text_at(screen, lab, GUI.fit_font(lab, tw - 12, 20, False), C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')
        tx += tw + 8
    tab = _menu_tab[0]
    if tab == 'general': _draw_menu_general_v14()
    elif tab == 'display': _draw_menu_display_v14()
    elif tab == 'screens': _draw_menu_screens_v14()
    elif tab == 'boxes': _draw_menu_boxes_v14()
    elif tab == 'calib': _draw_menu_calib_v14()
    elif tab == 'sensors': _draw_menu_sensors_v14()
    elif tab == 'time': _draw_menu_time_v14()
    elif tab == 'power': _draw_menu_power_v14()
    elif tab == 'app': _draw_menu_app_v14()
    elif tab == 'bt': _draw_menu_bt_v14()
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    _draw_dropdown_overlay()
    if _kbd['active']:
        draw_keyboard()
    pygame.display.update()
    return _menu_buttons_v14


_menu_hit_v39 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not pygame.Rect(2, 2, 170, 72).collidepoint(pos):
        for label, rect in list(_menu_buttons_v14):
            if not pygame.Rect(rect).collidepoint(pos):
                continue
            D = _bt_diag()
            if label.startswith('btctl:'):
                db.set_setting('ble_ctl', label.split(':', 1)[1]); _bt_restart(); _menu_msg[0] = T('saved'); return
            if label == 'bt:restart':
                _bt_restart(); _menu_msg[0] = 'BLE ↻'; return
            if label == 'bt:test' and D:
                D.run_async('test'); return
            if label == 'bt:fix' and D:
                D.run_async('fix', after=_bt_restart); return
            if label == 'bt:name':
                _kbd_open('Ім\'я Bluetooth' if _uk() else 'Bluetooth name',
                          db.get_setting('ble_name', 'airstation'), _bt_set_name); return
            if label == 'bt:pin':
                _kbd_open('PIN (4–8 цифр)' if _uk() else 'PIN (4–8 digits)', '', _bt_set_pin)
                _kbd['text'] = ''; return
            if label == 'bt:nopin':
                db.set_setting('remote_pin', ''); _menu_msg[0] = T('saved'); return
            if label.startswith('gpmode:'):
                db.set_setting('gauge_p_mode', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
            for k, d in (('gauge_p_min', '990'), ('gauge_p_max', '1030')):
                if label.startswith(k + ':'):
                    try: v = float(db.get_setting(k, d))
                    except Exception: v = float(d)
                    v = max(850.0, min(1100.0, v + float(label.split(':')[1])))
                    lo, hi = _p_manual()
                    if k == 'gauge_p_min' and v > hi - 5: v = hi - 5
                    if k == 'gauge_p_max' and v < lo + 5: v = lo + 5
                    db.set_setting(k, f'{v:g}'); return
            break
    _menu_hit_v39(pos, buttons)


# ── Старт інтеграцій: самоперевірка BLE перед запуском сервера ───────────────
def _start_integrations():
    _tick_display(force=True)
    D = _bt_diag()
    if D:
        D.set_state('starting', 'самоперевірка…')

    def _bg():
        if D:
            try:
                D.startup(print)        # тест → безпечне автовиправлення → тест (лог у ~/airstation_logs)
            except Exception as e:
                print('ble selftest failed:', e)
        try:
            import deps
            deps.ensure(log=print)
        except Exception as e:
            print('deps failed:', e)
        try:
            import remote_api
            remote_api.start(HOOKS)
        except ImportError:
            if D: D.set_state('no_lib', 'remote_api')
        except Exception as e:
            print('remote_api start failed:', e)
            if D: D.set_state('error', str(e))

    import threading
    threading.Thread(target=_bg, name='integrations', daemon=True).start()


# ── Гістограма тиску: період стовпчика 1/2/3/6 год ───────────────────────────
_PTREND_CHOICES = (1, 2, 3, 6)


def _ptrend_h():
    try:
        v = int(db.get_setting('ptrend_h', '3'))
        return v if v in _PTREND_CHOICES else 3
    except Exception:
        return 3


_grid_data_v41a = _grid_data


def _grid_data():
    d = _grid_data_v41a()
    d['ptrend_h'] = _ptrend_h()
    return d


def _seg_toggle(x, y, w, h, label_pairs, current, prefix):
    """v41: як раніше, але текст вписується в кнопку (без вилазання за край)."""
    bw = w // len(label_pairs)
    for i, (val, lab) in enumerate(label_pairs):
        rect = pygame.Rect(x + i * bw, y, bw - 8, h)
        _menu_buttons_v14.append((prefix + ':' + val, rect))
        sel = current == val
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 2 if sel else 1, radius=9)
        f = FNT_SMALL if FNT_SMALL.size(lab)[0] <= rect.w - 14 else GUI.fit_font(lab, rect.w - 14, 20, False, minsize=12)
        text_at(screen, lab, f, C.WHITE if sel else C.TEXT2, rect.centerx, rect.centery, 'mc')


_draw_menu_display_v38 = _draw_menu_display_v14


def _draw_menu_display_v14():
    _draw_menu_display_v38()
    x, y = 150, 594
    uk = _uk()
    _v12_card((x, y, 1000, 108), 'Гістограма тиску: один стовпчик =' if uk else 'Pressure histogram: one bar =', C.BLUE)
    _seg_toggle(x + 24, y + 52, 520, 44, [(str(hh), f'{hh} год' if uk else f'{hh} h') for hh in _PTREND_CHOICES],
                str(_ptrend_h()), 'ptrend')
    text_at(screen, ('стовпчик = сумарна зміна тиску за період' if uk else 'bar = total pressure change per period'),
            FNT_TINY, C.MUTED, x + 570, y + 74, 'ml')


_menu_hit_v41a = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None:
        for label, rect in list(_menu_buttons_v14):
            if label.startswith('ptrend:') and pygame.Rect(rect).collidepoint(pos):
                db.set_setting('ptrend_h', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
    _menu_hit_v41a(pos, buttons)


# ── Барометр: друга дуга — діапазон тиску за період (1 год / доба / 2 доби) ──
_PSPAN_CHOICES = (1, 24, 48)


def _p_span():
    try:
        v = int(db.get_setting('gauge_p_span', '24'))
        return v if v in _PSPAN_CHOICES else 24
    except Exception:
        return 24


_MMH_CACHE = {}


def _mm_hours(key, hours):
    """(мін, макс) за `hours` год — одним SQL-запитом, кеш на 60 с."""
    ck = (key, hours)
    c = _MMH_CACHE.get(ck)
    if c and time.time() - c[0] < 60:
        return c[1]
    res = None
    try:
        rows = db.query(key, hours)
        vals = [v for _ts, v in rows if v is not None]
        if vals:
            off = _cal(key) if '_cal' in globals() else 0.0
            res = (min(vals) + off, max(vals) + off)
    except Exception:
        res = None
    _MMH_CACHE[ck] = (time.time(), res)
    return res


def _span_lbl(h):
    uk = _uk()
    if h == 1: return '1 год' if uk else '1 h'
    if h == 24: return 'доба' if uk else '24 h'
    if h == 48: return '2 доби' if uk else '48 h'
    return f'{h} год'


_grid_data_v41b = _grid_data


def _grid_data():
    d = _grid_data_v41b()
    d['gauge_band'] = {'pressure': _mm_hours('pressure', _p_span())}
    d['gauge_band_h'] = _p_span()
    return d


def _pressure_gauge_card(rect):
    """Картка барометра: подвійна шкала — зовнішня дуга = зараз, внутрішня = хід
    тиску (мін–макс) за 1 год / добу / 2 доби."""
    x, y, w, h = rect
    manual = db.get_setting('gauge_p_mode', 'auto') == 'manual'
    _v12_card(rect, 'Барометр' if _uk() else 'Barometer', C.PURPLE)
    praw = cget('pressure')
    glo, ghi = gauge_range('pressure', praw)
    side = max(150, min(220, w // 3))
    gw = w - side - 20
    R = int(max(40, min((gw - 50) / 2, (h - 64) / 1.55)))
    cx = x + 20 + gw // 2
    cy = y + 50 + R
    sp = _p_span()
    band = _mm_hours('pressure', sp)
    GUI.rc_gauge(screen, cx, cy, R, praw, glo, ghi, 'pressure', pressure_unit_lbl(), 1,
                 band=band, text=_v12_fmt(pressure_disp(), _pdig()))
    tx = x + w - side
    tr, tc = _trend_short('pressure', 1)
    _t('3 год' if _uk() else '3 h', FNT_TINY, C.MUTED, tx, y + 56, 'tl')
    _t(tr if tr and tr != '→' else T('stable'), _wf(20, True), tc, tx, y + 78, 'tl')
    if band:
        _t(('хід за ' if _uk() else 'range, ') + _span_lbl(sp), FNT_TINY, C.MUTED, tx, y + 116, 'tl')
        _t(f'{band[0]:.1f} – {band[1]:.1f}', _wf(17, True), C.CYAN, tx, y + 138, 'tl')
        _t(('розмах ' if _uk() else 'span ') + f'{band[1] - band[0]:.1f} hPa', FNT_TINY, C.TEXT2, tx, y + 164, 'tl')
    _t((('шкала вручну' if manual else 'авто-шкала') if _uk() else ('manual scale' if manual else 'auto scale')),
       FNT_TINY, C.MUTED, tx, y + h - 16, 'bl')


def _v12_pressure(rect):
    x, y, w, h = rect
    val = pressure_disp()
    unit = pressure_unit_lbl()
    dig = _pdig()
    text_at(screen, T('pressure'), FNT_SMALL, C.TEXT2, x + 16, y + 14, 'tl')
    GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, x + 16, y + 46, 32, 16, C.WHITE, C.TEXT2, w - 120)
    tr, tc = _trend_short('pressure', 1)
    text_at(screen, tr if tr and tr != '→' else T('stable'), FNT_TINY, tc, x + 16, y + h - 34, 'tl')
    praw = cget('pressure')
    lo, hi = gauge_range('pressure', praw)
    R = int(max(26, min(46, (h - 30) / 1.6, (w - 160) / 2)))
    cx, cy = x + w - R - 22, y + 22 + R
    GUI.rc_gauge(screen, cx, cy, R, praw, lo, hi, 'pressure', '', 0, band=_mm_hours('pressure', _p_span()),
                 text='', status=False, thick=max(6, R // 5), nseg=24, edge_labels=False)


def _gauge_style():
    return db.get_setting('gauge_style', 'scan')


def _draw_menu_display_v14():
    _draw_menu_display_v38()
    x, y = 150, 594
    uk = _uk()
    _v12_card((x, y, 1000, 112), 'Шкали і барометр' if uk else 'Gauges & barometer', C.BLUE)
    text_at(screen, 'вигляд шкал' if uk else 'gauge style', FNT_TINY, C.MUTED, x + 24, y + 40, 'tl')
    _seg_toggle(x + 24, y + 62, 236, 42, [('scan', 'Скан'), ('needle', 'Стрілка' if uk else 'Needle'),
                                          ('arc', 'Дуга' if uk else 'Arc')],
                _gauge_style(), 'gstyle')
    text_at(screen, 'стовпчик гістограми' if uk else 'histogram bar', FNT_TINY, C.MUTED, x + 280, y + 40, 'tl')
    _seg_toggle(x + 280, y + 62, 380, 42, [(str(hh), f'{hh} год' if uk else f'{hh} h') for hh in _PTREND_CHOICES],
                str(_ptrend_h()), 'ptrend')
    text_at(screen, 'друга шкала: хід тиску за' if uk else 'second scale: pressure range over',
            FNT_TINY, C.MUTED, x + 680, y + 40, 'tl')
    _seg_toggle(x + 680, y + 62, 312, 42, [(str(hh), _span_lbl(hh)) for hh in _PSPAN_CHOICES],
                str(_p_span()), 'pspan')


_menu_hit_v41b = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None:
        for label, rect in list(_menu_buttons_v14):
            if label.startswith('pspan:') and pygame.Rect(rect).collidepoint(pos):
                db.set_setting('gauge_p_span', label.split(':', 1)[1]); _MMH_CACHE.clear()
                _menu_msg[0] = T('saved'); return
    _menu_hit_v41b(pos, buttons)


# ── Стиль шкал: стрілка / дуга ────────────────────────────────────────────────
_menu_hit_v42 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None:
        for label, rect in list(_menu_buttons_v14):
            if label.startswith('gstyle:') and pygame.Rect(rect).collidepoint(pos):
                db.set_setting('gauge_style', label.split(':', 1)[1]); _menu_msg[0] = T('saved'); return
    _menu_hit_v42(pos, buttons)


_dcs_v42 = _draw_current_screen


def _draw_current_screen():
    GUI.GAUGE_NEEDLE[0] = _gauge_style() != 'arc'
    _dcs_v42()


# ── Астро-дані для додатка (op 'astro' у remote_api) ─────────────────────────
def _astro_utc(now):
    return datetime.utcfromtimestamp(time.mktime(now.timetuple()))


def _astro_retro(now, lang):
    """v6.82: ретрогради — розрахунок (astro_calc) або вшита таблиця 2026."""
    if db.get_setting('astro_retro_src', 'calc') == 'calc':
        try:
            import astro_calc
            out = []
            for r in astro_calc.retro_detail(_astro_utc(now), lang):
                info = wx._PLANET_INFO.get(astro_calc.NAMES[r['key']][0], ('', '')) \
                    if db.get_setting('astro_astrology', '0') == '1' else ('', '')
                r.update(area=info[0], advice=info[1])
                out.append(r)
            return out
        except Exception as e:
            print('astro_calc retro:', e)
    return wx.retrograde_detail(now, lang)


def _astro_sky(now, lang, moon_idx, moon_age, latlon=None):
    """v6.82: небо зараз. Астрономія завжди (планети в сузір'ях, рух, наступні ретрогради);
    астрологія (знаки, асцендент, аспекти, тлумачення) — лише якщо astro_astrology=1 (типово вимк.)."""
    try:
        import astro_calc
        lat, lon = latlon or _wx_latlon()
        utc = _astro_utc(now)
        out = {'astrology': False, 'bodies': astro_calc.sky(utc, lang),
               'next_retro': astro_calc.next_retro(utc, lang)}
        if db.get_setting('astro_astrology', '0') == '1':
            try:
                orb = float(db.get_setting('astro_orb', '6'))
            except Exception:
                orb = 6.0
            c = astro_calc.chart(utc, lat, lon, lang, db.get_setting('astro_zodiac', 'tropical'), orb, moon_age)
            if db.get_setting('astro_aspects', '1') != '1':
                c['aspects'] = []
            out.update(c)
            out['astrology'] = True
        return out
    except Exception as e:
        print('astro sky:', e)
        return None


def _astro_sources():
    try:
        used = net.KP_SRC.get('used'); err = net.KP_SRC.get('error')
    except Exception:
        used, err = 'noaa', None
    return {'kp': {'selected': db.get_setting('kp_source', 'noaa'), 'used': used, 'error': err,
                   'options': [['noaa', 'NOAA SWPC'], ['gfz', 'GFZ Potsdam']]},
            'kp_forecast': 'NOAA SWPC',
            'ephemeris': 'local (Schlyter elements, ~0.1°)',
            'retro': db.get_setting('astro_retro_src', 'calc')}


def _astro_storm(kp, lang):
    try:
        return wx.storm_advice(kp, lang)
    except Exception:
        return None


def _astro_days(days, lang):
    """v6.81: прогноз Kp на 3 дні + для днів з бурею: storm {level, label, expect, advice}."""
    out = []
    for d in days:
        e = dict(d)
        e['storm'] = _astro_storm(e.get('max'), lang)
        out.append(e)
    return out


def _hook_astro(loc=None):
    """loc (v6.83) — {lat, lon, name, tz?} з телефона; без нього — локація станції."""
    import json as _json
    now = datetime.now()
    lang = i18n.get_lang()
    if loc:
        lat, _lon = loc['lat'], loc['lon']
        tz = loc.get('tz') if loc.get('tz') is not None else _wx_tz()
        sr, ss = wx.sun_times(lat, _lon, now, tz)
        location = {'name': loc.get('name') or '', 'lat': lat, 'lon': _lon, 'source': 'args'}
    else:
        lat, _lon = _wx_latlon()
        sr, ss = _wx_sun()
        location = {'name': db.get_setting('loc_name', ''), 'lat': lat, 'lon': _lon, 'source': 'station'}
    age, illum, idx = wx.moon_phase()
    nd = net.get()
    kp = nd.get('kp')
    st = wx.kp_status(kp)
    aurora = wx.aurora_chance(kp, lat, lang)
    retro = _astro_retro(now, lang)
    try:
        uv, _e = _wx_uv()
    except Exception:
        uv = None
    out = {
        'ts': round(time.time()),
        'moon': {'illum': round(illum * 100 if illum <= 1 else illum), 'age_d': round(age, 1),
                 'phase': round(age / wx.SYNODIC, 3), 'idx': idx, 'name': wx.moon_name(idx, lang),
                 'waxing': age < wx.SYNODIC / 2},
        'sun': {'rise': sr.strftime('%H:%M') if sr else None, 'set': ss.strftime('%H:%M') if ss else None},
        'kp': {'now': kp, 'status': st[0], 'storm': st[1] or None,
               'hist': [[int(t), k] for t, k in (nd.get('kp_hist') or [])],
               'days': _astro_days(nd.get('kp_days') or [], lang), 'updated': round(nd.get('kp_ts') or 0)},
        'aurora': {'possible': bool(aurora.get('possible')), 'need_kp': aurora.get('need'), 'text': aurora.get('text')},
        'retro': [{'planet': r['planet'], 'glyph': r['glyph'], 'from': r['start'], 'to': r['end'],
                   'days_left': r['days_left'], 'progress': round(r['progress'], 2), 'phase': r['phase'],
                   'area': r['area'], 'advice': r['advice']} for r in retro],
        'forecast': wx.astro_forecast(kp, [r['planet'] for r in retro], idx, aurora, lang),
        'tip': wx.advice_of_day(now, kp=kp, uv=uv, moon_idx=idx, lang=lang),
        'storm': _astro_storm(kp, lang),
        'sky': _astro_sky(now, lang, idx, age, (lat, _lon)),
        'location': location,
        'sources': _astro_sources(),
        'disclaimer': 'для настрою, не медична порада' if lang == 'uk' else 'for fun, not medical advice',
    }
    out['help'] = _ASTRO_HELP['uk' if lang == 'uk' else 'en']
    ta = _astro_tip(out.get('sky'), out.get('retro') or [], lang)
    out['tip_astro'] = ta
    if ta:
        out['tip'] = (out['tip'] + ' ' + ta).strip()
    return _json.loads(_json.dumps(out, ensure_ascii=False, default=str))


_ASTRO_HELP = {
    'uk': [
        {'key': 'kp', 'title': 'Магнітні бурі (Kp)', 'text': 'Kp — індекс збурення магнітного поля Землі від 0 до 9, оновлюється кожні 3 години. До 3 — спокійно, 4 — неспокійно, 5 і вище — буря (G1…G5). Під час бур метеочутливі люди можуть гірше почуватися, а на півночі видно полярне сяйво. Дані — NOAA (США) або GFZ Потсдам.'},
        {'key': 'retro', 'title': 'Ретроградна планета', 'text': 'Через різну швидкість руху Землі й планети здається, ніби планета на небі на кілька тижнів рухається назад. Це оптичний ефект, реальна орбіта не змінюється. В астрології такі періоди вважають часом перегляду старих справ.'},
        {'key': 'constellation', 'title': "Сузір'я і знаки зодіаку", 'text': "Сузір'я — справжні ділянки неба, де зараз видно планету (їх 13 вздовж екліптики, з Змієносцем). Знаки зодіаку — астрологічний поділ екліптики на 12 рівних частин по 30°, вони не збігаються з сузір'ями."},
        {'key': 'moon', 'title': 'Фаза й місячний день', 'text': 'Фаза — яка частина Місяця освітлена. Місячний день — доба від молодика (1…30), використовується в народних календарях.'},
        {'key': 'asc', 'title': 'Асцендент і MC', 'text': 'Асцендент — знак зодіаку, що зараз сходить на сході для вашої локації; MC — найвища точка екліптики на небі. Залежать від місця й часу, тому рахуються для локації станції або телефона.'},
        {'key': 'aspects', 'title': 'Аспекти', 'text': "Кути між планетами на небі. В астрології: з'єднання 0° (злиття), секстиль 60° і тригон 120° (гармонія), квадрат 90° і опозиція 180° (напруга). Орбіс — допустиме відхилення від точного кута."},
        {'key': 'note', 'title': 'Важливо', 'text': 'Астрономічні дані (положення, фази, Kp) — точні розрахунки. Астрологічні тлумачення — для настрою, не наукова чи медична порада.'},
    ],
    'en': [
        {'key': 'kp', 'title': 'Geomagnetic storms (Kp)', 'text': 'Kp is a 0–9 index of disturbance of Earth\'s magnetic field, updated every 3 hours. Up to 3 is quiet, 4 unsettled, 5+ a storm (G1…G5). Weather-sensitive people may feel worse; in the north aurora becomes visible. Data: NOAA (USA) or GFZ Potsdam.'},
        {'key': 'retro', 'title': 'Retrograde planet', 'text': 'Because Earth and the planet move at different speeds, the planet seems to move backwards in the sky for a few weeks. It is an optical effect. Astrology treats it as a time to revisit old matters.'},
        {'key': 'constellation', 'title': 'Constellations vs zodiac signs', 'text': 'Constellations are real sky regions where a planet is seen (13 along the ecliptic, incl. Ophiuchus). Zodiac signs are an astrological split of the ecliptic into 12 equal 30° parts and do not match constellations.'},
        {'key': 'moon', 'title': 'Phase and lunar day', 'text': 'Phase is how much of the Moon is lit. Lunar day counts days since new moon (1…30), used in folk calendars.'},
        {'key': 'asc', 'title': 'Ascendant and MC', 'text': 'Ascendant is the zodiac sign rising in the east for your location now; MC is the highest point of the ecliptic. Both depend on place and time.'},
        {'key': 'aspects', 'title': 'Aspects', 'text': 'Angles between planets. In astrology: conjunction 0°, sextile 60° and trine 120° (harmony), square 90° and opposition 180° (tension). Orb is the allowed deviation.'},
        {'key': 'note', 'title': 'Note', 'text': 'Astronomical data are precise calculations. Astrological interpretations are for fun, not scientific or medical advice.'},
    ],
}


def _astro_tip(sky, retro, lang):
    """v6.83: порада «за гороскопом» — лише коли увімкнена астрологія."""
    if not sky or not sky.get('astrology'):
        return ''
    uk = lang == 'uk'
    parts = []
    ms = sky.get('moon_sign') or {}
    if ms.get('sign'):
        parts.append((f"Місяць у знаку {ms['sign']}: " if uk else f"Moon in {ms['sign']}: ") + ms.get('text', '') + '.')
    asp = [a for a in (sky.get('aspects') or []) if 'moon' not in (a.get('a'), a.get('b'))]
    if asp:
        a = asp[0]
        parts.append(f"{a['a_name']} {a['name'].lower()} {a['b_name']} — {a['text']}.")
    adv = next((r.get('advice') for r in retro if r.get('advice')), '')
    if adv:
        parts.append(adv)
    return ' '.join(parts)


HOOKS['astro'] = _hook_astro


# ══════════════════════════════════════════════════════════════════════════════
#  v44 — погода з інтернету: вибір джерела (Open-Meteo авто / DWD ICON / ECMWF /
#        GFS / MET Norway), пошук міста, порівняння джерел, «Надворі» з інтернету,
#        коли немає BLE-датчика.
# ══════════════════════════════════════════════════════════════════════════════
def _wx_provider():
    p = db.get_setting('wx_provider', 'om_best')
    return p if p in getattr(net, 'PROVIDERS', {}) else 'om_best'


try:
    net.get_provider = _wx_provider
    net.get_kp_source = lambda: db.get_setting('kp_source', 'noaa')
except Exception:
    pass


def _prov_name(k):
    try:
        return net.PROVIDERS[k][0]
    except Exception:
        return k or '—'


def _inet_cur():
    d = net.get()
    c = d.get('cur') or {}
    if c.get('temp') is None or time.time() - (d.get('ts') or 0) > 3 * 3600:
        return None
    return c, d


def _outdoor_vals():
    """(темп_текст, волога_текст, live). Без BLE-датчика — дані з інтернету."""
    if _outdoor_live():
        t = _outdoor.get('temperature'); hmd = _outdoor.get('humidity')
        t = wx.temp_convert(t, db.get_setting('temp_unit', 'c')) if t is not None else None
        return _v12_fmt(t, 1), _v12_fmt(hmd, 0), True
    ic = _inet_cur()
    if ic and db.get_setting('outdoor_src', 'ble') == 'ble':
        c, _d = ic
        t = wx.temp_convert(c['temp'], db.get_setting('temp_unit', 'c'))
        return _v12_fmt(t, 1), (_v12_fmt(c.get('hum'), 0) if c.get('hum') is not None else '—'), False
    return '—', '—', False


def _inet_note():
    ic = _inet_cur()
    if not ic:
        return ''
    _c, d = ic
    return f"{_prov_name(d.get('provider'))} · {datetime.fromtimestamp(d.get('ts', 0)).strftime('%H:%M')}"


_outdoor_block_v39 = _outdoor_block


def _outdoor_block(x, y, cw, hh, big=56):
    src = db.get_setting('outdoor_src', 'ble')
    if _outdoor_live() or src != 'ble' or not _inet_cur():
        return _outdoor_block_v39(x, y, cw, hh, big)
    # немає BLE-датчика → показуємо погоду з інтернету (не «заглушку»)
    _v12_card((x, y, cw, hh), 'Надворі · інтернет' if _uk() else 'Outdoor · internet', C.BLUE)
    pygame.draw.circle(screen, C.BLUE, (x + cw - 28, y + 25), 6)
    cy = y + 48 + (hh - 48) // 2
    tt, hv, _l = _outdoor_vals()
    _ic_thermo(x + 40, cy, C.CYAN)
    GUI.draw_num_unit(screen, tt, temp_unit(), x + 70, cy - _wf(big, True).get_height() // 2 - 4, big, 22,
                      C.WHITE, C.TEXT2, int(cw * 0.50) - 80)
    hx = x + int(cw * 0.52)
    _ic_drop(hx + 16, y + 74, C.BLUE)
    GUI.draw_num_unit(screen, hv, '%', hx + 44, y + 52, max(28, big - 18), 19, C.WHITE, C.TEXT2, cw - (hx - x) - 60)
    _t(_inet_note(), FNT_TINY, C.MUTED, x + cw - 20, y + hh - 14, 'br')


_grid_data_v43 = _grid_data


def _grid_data():
    d = _grid_data_v43()
    tt, hv, live = _outdoor_vals()
    d['out_temp'] = tt; d['out_hum'] = hv; d['out_live'] = live
    if not live and _inet_cur() and db.get_setting('outdoor_src', 'ble') == 'ble':
        d['out_src'] = 'inet'; d['out_note'] = _inet_note()
    return d


# ── Вкладка «Погода» ──────────────────────────────────────────────────────────
i18n._TR.setdefault('tab_wx', ('Погода', 'Weather'))
if not any(k == 'wx' for k, _l in TABS):
    TABS.insert(max(0, len(TABS) - 2), ('wx', 'Погода'))

_GEO = {'busy': False, 'results': [], 'err': '', 'q': ''}


def _geo_search(q):
    q = (q or '').replace('_', ' ').strip()
    if len(q) < 2:
        return
    _GEO.update(busy=True, results=[], err='', q=q)

    def job():
        try:
            _GEO['results'] = net.geocode(q, 'uk' if _uk() else 'en')[:4]
            if not _GEO['results']:
                _GEO['err'] = ('нічого не знайдено' if _uk() else 'nothing found')
        except Exception as e:
            _GEO['err'] = str(e)[:60]
        _GEO['busy'] = False
    import threading
    threading.Thread(target=job, name='geocode', daemon=True).start()


def _fmt_t(v):
    return '—' if v is None else f'{v:.1f}°'


def _draw_menu_wx_v14():
    uk = _uk()
    x, y = 150, 156
    d = net.get()
    prov = _wx_provider()
    _v12_card((x, y, 1100, 132), 'Джерело прогнозу погоди' if uk else 'Weather forecast source', C.BLUE)
    _seg_toggle(x + 24, y + 48, 1052, 44, [(k, _prov_name(k)) for k in net.PROVIDER_ORDER], prov, 'wxprov')
    if d.get('ts'):
        st = (('оновлено ' if uk else 'updated ') + datetime.fromtimestamp(d['ts']).strftime('%H:%M') + ' · ' +
              _prov_name(d.get('provider')))
    else:
        st = 'ще не завантажено' if uk else 'not loaded yet'
    col = C.TEXT2
    if d.get('wx_error'):
        st += '  ·  ' + ('помилка: ' if uk else 'error: ') + d['wx_error']; col = C.ORANGE
    if d.get('loading'):
        st += '  ·  ' + ('завантажую…' if uk else 'loading…')
    while FNT_TINY.size(st)[0] > 1040 and len(st) > 10:
        st = st[:-2] + '…'
    text_at(screen, st, FNT_TINY, col, x + 24, y + 110, 'ml')

    # Місце
    y2 = y + 146
    _v12_card((x, y2, 540, 398), 'Місце' if uk else 'Location', C.PURPLE)
    loc = db.get_setting('loc_name', 'Munich, Bavaria')
    text_at(screen, loc, GUI.fit_font(loc, 490, 26, True, minsize=14), C.WHITE, x + 24, y2 + 64, 'ml')
    text_at(screen, f"lat {db.get_setting('lat', '48.14')}   lon {db.get_setting('lon', '11.68')}",
            FNT_TINY, C.MUTED, x + 24, y2 + 94, 'ml')
    _v14_button('wx:search', (x + 24, y2 + 116, 240, 44), C.PURPLE, 'Знайти місто' if uk else 'Find city')
    _v14_button('wx:refresh', (x + 276, y2 + 116, 240, 44), C.BLUE, 'Оновити зараз' if uk else 'Refresh now')
    yy = y2 + 178
    if _GEO['busy']:
        text_at(screen, ('шукаю «' if uk else 'searching "') + _GEO['q'] + ('»…' if uk else '"…'), FNT_SMALL, C.YELLOW, x + 24, yy, 'tl')
    elif _GEO['err']:
        text_at(screen, _GEO['err'], FNT_SMALL, C.ORANGE, x + 24, yy, 'tl')
    elif _GEO['results']:
        text_at(screen, 'Виберіть:' if uk else 'Pick one:', FNT_TINY, C.MUTED, x + 24, yy, 'tl')
        for i, r in enumerate(_GEO['results']):
            lab = f"{r['name']}, {r['admin']} {r['country']}".strip(', ')
            rr = pygame.Rect(x + 24, yy + 24 + i * 48, 492, 42)
            _menu_buttons_v14.append((f'wx:geo:{i}', rr))
            fill_rect(screen, C.PANEL2, rr, radius=9); stroke_rect(screen, C.BORDER, rr, 1, radius=9)
            text_at(screen, lab, GUI.fit_font(lab, 340, 18, False, minsize=11), C.WHITE, rr.x + 14, rr.centery, 'ml')
            text_at(screen, f"{r['lat']:.2f}, {r['lon']:.2f}", FNT_TINY, C.MUTED, rr.right - 12, rr.centery, 'mr')
    else:
        ic = _inet_cur()
        if ic:
            c, _dd = ic
            text_at(screen, 'Зараз надворі (інтернет):' if uk else 'Now outside (internet):', FNT_TINY, C.MUTED, x + 24, yy, 'tl')
            text_at(screen, _fmt_t(c.get('temp')), _wf(44, True), C.WHITE, x + 24, yy + 26, 'tl')
            bits = []
            if c.get('hum') is not None: bits.append(f"{c['hum']:.0f}%")
            if c.get('feels') is not None: bits.append(('відчув. ' if uk else 'feels ') + _fmt_t(c['feels']))
            if d.get('wind_kmh') is not None: bits.append(f"{d['wind_kmh']:.0f} км/год" if uk else f"{d['wind_kmh']:.0f} km/h")
            if c.get('pressure') is not None: bits.append(f"{c['pressure']:.0f} hPa")
            text_at(screen, '  ·  '.join(bits), FNT_SMALL, C.TEXT2, x + 24, yy + 92, 'tl')
        text_at(screen, ('Пошук — латиницею, напр. kyiv, lviv, muenchen' if uk else 'Search in latin letters'),
                FNT_TINY, C.MUTED, x + 24, y2 + 398 - 24, 'ml')

    # Порівняння
    rx = x + 554; rw = 1100 - 554
    _v12_card((rx, y2, rw, 398), 'Порівняння джерел' if uk else 'Compare sources', C.GREEN)
    cmp_ = net.COMPARE
    _v14_button('wx:compare', (rx + rw - 200, y2 + 10, 182, 36), C.GREEN,
                ('…' if cmp_['busy'] else ('Порівняти' if uk else 'Compare')))
    cols = [(rx + 20, 'джерело' if uk else 'source', 'tl'), (rx + 290, 'зараз' if uk else 'now', 'tr'),
            (rx + 360, 'вол.' if uk else 'hum', 'tr'), (rx + 455, 'сьогодні' if uk else 'today', 'tr'),
            (rx + rw - 18, 'опади' if uk else 'rain', 'tr')]
    for cx_, lab, a in cols:
        text_at(screen, lab, FNT_TINY, C.MUTED, cx_, y2 + 62, a)
    yy = y2 + 92
    rows = cmp_.get('rows') or {}
    if not rows:
        msg = ('Натисніть «Порівняти» — станція завантажить усі джерела, і ви побачите, '
               'яке ближче до вашого термометра.' if uk else 'Press Compare to load all sources.')
        for ln in GUI.wrap_lines(msg, FNT_SMALL, rw - 40)[:4]:
            text_at(screen, ln, FNT_SMALL, C.TEXT2, rx + 20, yy, 'tl'); yy += 30
    for k in net.PROVIDER_ORDER:
        if k not in rows:
            continue
        r = rows[k]
        sel = k == prov
        if sel:
            fill_rect(screen, C.ACCENT_D, (rx + 10, yy - 6, rw - 20, 40), radius=8)
        pn = _prov_name(k)
        text_at(screen, pn, GUI.fit_font(pn, 200, 21, False, minsize=12), C.WHITE if sel else C.TEXT, rx + 20, yy, 'tl')
        if r.get('error'):
            text_at(screen, ('помилка' if uk else 'error'), FNT_SMALL, C.ORANGE, rx + 290, yy, 'tr')
        else:
            d0 = (r.get('daily') or [{}])[0]
            text_at(screen, _fmt_t(r.get('temp')), FNT_SMALL, C.WHITE, rx + 290, yy, 'tr')
            text_at(screen, '—' if r.get('hum') is None else f"{r['hum']:.0f}%", FNT_SMALL, C.TEXT2, rx + 360, yy, 'tr')
            lo, hi = d0.get('lo'), d0.get('hi')
            text_at(screen, ('—' if lo is None else f'{lo:.0f}…{hi:.0f}°'), FNT_SMALL, C.TEXT2, rx + 455, yy, 'tr')
            pop = d0.get('pop')
            text_at(screen, '—' if pop is None else f'{pop:.0f}%', FNT_SMALL, C.CYAN, rx + rw - 18, yy, 'tr')
        yy += 46
    if cmp_.get('ts'):
        try:
            tin = cget('temperature')
        except Exception:
            tin = None
        text_at(screen, (('порівняно о ' if uk else 'compared at ') + datetime.fromtimestamp(cmp_['ts']).strftime('%H:%M')),
                FNT_TINY, C.MUTED, rx + 20, y2 + 398 - 24, 'ml')


_MENU_DRAW = {}


def draw_menu():
    global _menu_buttons_v14, _menu_buttons_v13, _menu_source_buttons
    _menu_buttons_v14 = []; _menu_buttons_v13 = []; _menu_source_buttons = []
    screen.fill(C.BG)
    _back_btn()
    text_at(screen, T('menu_title'), FNT_TITLE, C.WHITE, 176, 16, 'tl')
    text_at(screen, T('menu_sub'), FNT_TINY, C.MUTED, 176, 52, 'tl')
    try:
        _bt_badge(C.W - 20, 34, right=True, reg=False)
    except Exception:
        pass
    tx = 150; n = len(TABS); tw = (C.W - 150 - 16) // n - 8
    for key, _lab in TABS:
        rect = pygame.Rect(tx, 92, tw, 50)
        _menu_buttons_v14.append(('tab:' + key, rect))
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        lab = T('tab_' + key)
        text_at(screen, lab, GUI.fit_font(lab, tw - 10, 20, False, minsize=11), C.WHITE if sel else C.TEXT2,
                rect.centerx, rect.centery, 'mc')
        tx += tw + 8
    tab = _menu_tab[0]
    fn = {'general': _draw_menu_general_v14, 'display': _draw_menu_display_v14, 'screens': _draw_menu_screens_v14,
          'boxes': _draw_menu_boxes_v14, 'calib': _draw_menu_calib_v14, 'sensors': _draw_menu_sensors_v14,
          'time': _draw_menu_time_v14, 'power': _draw_menu_power_v14, 'app': _draw_menu_app_v14,
          'bt': _draw_menu_bt_v14, 'wx': _draw_menu_wx_v14}.get(tab)
    if fn:
        fn()
    if _menu_msg[0]:
        text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    _draw_dropdown_overlay()
    if _kbd['active']:
        draw_keyboard()
    pygame.display.update()
    return _menu_buttons_v14


_menu_hit_v43 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active']:
        for label, rect in list(_menu_buttons_v14):
            if not pygame.Rect(rect).collidepoint(pos):
                continue
            if label.startswith('wxprov:'):
                db.set_setting('wx_provider', label.split(':', 1)[1]); net.force_refresh()
                _menu_msg[0] = T('saved'); return
            if label == 'wx:refresh':
                net.force_refresh(); _menu_msg[0] = 'OK'; return
            if label == 'wx:compare':
                try:
                    lat, lon = _wx_latlon(); net.compare_all(lat, lon)
                except Exception as e:
                    _menu_msg[0] = str(e)[:60]
                return
            if label == 'wx:search':
                _GEO.update(results=[], err='')
                _kbd_open('Місто (латиницею)' if _uk() else 'City', '', _geo_search)
                _kbd['text'] = ''; return
            if label.startswith('wx:geo:'):
                try:
                    r = _GEO['results'][int(label.rsplit(':', 1)[1])]
                    nm = r['name'] + (', ' + r['admin'] if r['admin'] and r['admin'] != r['name'] else '')
                    db.set_setting('loc_name', nm[:40]); db.set_setting('lat', str(r['lat'])); db.set_setting('lon', str(r['lon']))
                    _GEO['results'] = []; net.COMPARE['rows'] = {}; net.force_refresh(); _menu_msg[0] = T('saved')
                except Exception as e:
                    _menu_msg[0] = str(e)[:60]
                return
            break
    _menu_hit_v43(pos, buttons)


# ── v45: дії й застосування налаштувань з додатка ────────────────────────────
def _hook_action(name):
    if name == 'wx_refresh':
        net.force_refresh(); return 'ok'
    if name == 'ota_check':
        if not _ota['busy']:
            _ota_check()
        return {'status': _ota.get('status'), 'local': _ota.get('local'), 'remote': _ota.get('remote'),
                'avail': _ota.get('avail')}
    if name == 'ota_apply':
        if not _ota['busy']:
            _ota_apply('all')
        return {'status': 'updating'}
    if name == 'reboot':
        import threading
        threading.Timer(2.0, updater.reboot).start()
        return 'rebooting'
    return None


_hook_set_setting_v39 = _hook_set_setting


def _hook_set_setting(k, v):
    _hook_set_setting_v39(k, v)
    k = str(k)
    try:
        if k == 'lang':
            i18n.set_lang(str(v))
        elif k == 'temp_source':
            S.SOURCE_MAP['temperature'] = str(v)
        elif k == 'poll_sec':
            _menu_poll[0] = int(v)
        elif k in ('wx_provider', 'lat', 'lon'):
            net.force_refresh()
        elif k in ('gauge_p_span',):
            _MMH_CACHE.clear()
    except Exception as e:
        print('set_setting apply', k, e)


HOOKS['action'] = _hook_action
HOOKS['set_setting'] = _hook_set_setting


# ══════════════════════════════════════════════════════════════════════════════
#  v46 — шкала «RadiaCode Scan» для великого графіка (подвійна шкала діапазонів,
#        правильні одиниці), проста міні-шкала тиску вгорі, вигляд кожного
#        елемента головного екрана (довге натискання → вибір величини й вигляду).
# ══════════════════════════════════════════════════════════════════════════════
_v12_gauge_v45 = _v12_gauge
_SAFE_T = [0.0]
_SAFE_DRAW = [False]   # після помилки малювання — старі, перевірені шкали
_RANGE_COLS = ((52, 120, 230), (38, 200, 170))   # синя = довгий період, бірюзова = 1 год


def _p_conv(v):
    """Сирий тиск (hPa, станція) → у вибраних одиницях/режимі, як pressure_disp()."""
    if v is None:
        return None
    if db.get_setting('pressure_mode', 'abs') == 'sea':
        try:
            alt = float(db.get_setting('altitude_m', '520'))
        except Exception:
            alt = 520.0
        v = wx.sea_level_pressure(v, alt, cget('temperature'))
    return wx.pressure_convert(v, db.get_setting('pressure_unit', 'hpa'))


def _disp_conv(key):
    if key == 'pressure':
        return _p_conv
    if key == 'temperature':
        return lambda v: wx.temp_convert(v, db.get_setting('temp_unit', 'c'))
    return lambda v: v


def _disp_value(key):
    if key == 'pressure':
        return pressure_disp()
    if key == 'temperature':
        return temp_disp('temperature')
    if key in ('aqi', 'iaq', 'eco2'):
        return derived_value(key)
    return cget(key)


def _disp_unit(key):
    if key == 'pressure':
        return pressure_unit_lbl()
    if key == 'temperature':
        return temp_unit()
    m = _metric_meta(key)
    return (m[1] if m else '') or ''


def _disp_dig(key):
    if key == 'pressure':
        return _pdig()
    m = _metric_meta(key)
    return m[3] if m else (_GRAPH_META.get(key, (0, 0, 0, 0))[3])


def _graph_title(key):
    t = T('gt_' + key)
    if key == 'pressure':
        t = t.replace('hPa', pressure_unit_lbl())
    elif key == 'temperature':
        t = t.replace('°C', temp_unit())
    return t


def _scale_zones(key):
    th = _ZONE_THRESHOLDS.get(key)
    if th:
        return [(th[0], C.GREEN), (th[1], C.YELLOW), (None, C.RED)]
    if key == 'humidity':
        return [(30, C.ORANGE), (60, C.GREEN), (None, C.BLUE)]
    return None


def _scan_ranges(key):
    """Подвійна шкала: (довгий період, 1 год) — у одиницях відображення."""
    conv = _disp_conv(key)
    long_h = _p_span() if key == 'pressure' else 24
    short_h = 3 if long_h == 1 else 1
    out = []
    for hh, col in ((long_h, _RANGE_COLS[0]), (short_h, _RANGE_COLS[1])):
        mm = _mm_hours(key, hh) if key in HISTORY_KEYS_V46 else None
        if mm:
            a, b = conv(mm[0]), conv(mm[1])
            if a is not None and b is not None:
                out.append((min(a, b), max(a, b), col, hh))
    return out


HISTORY_KEYS_V46 = ('temperature', 'humidity', 'pressure', 'co2', 'voc_index', 'nox_index',
                    'pm1_0', 'pm2_5', 'pm4_0', 'pm10')


def _scan_scale(key, val, ranges):
    """Межі шкали (lo, hi, step) у одиницях відображення."""
    th = _ZONE_THRESHOLDS.get(key)
    if th:
        hi = float(_GRAPH_META.get(key, (0, None))[1] or th[1] * 1.6)
        if val is not None and val > hi:
            hi = val * 1.15
        return GUI.nice_scale(0, hi, 10)
    if key == 'humidity':
        return 0.0, 100.0, 10.0
    if key == 'pressure' and db.get_setting('gauge_p_mode', 'auto') == 'manual':
        lo, hi = gauge_range('pressure', cget('pressure'))
        return GUI.nice_scale(_p_conv(lo), _p_conv(hi), 10)
    vs = [v for v in [val] + [r[0] for r in ranges] + [r[1] for r in ranges] if v is not None]
    if not vs:
        return GUI.nice_scale(0, 100, 10)
    mn, mx = min(vs), max(vs)
    if key == 'pressure':
        minspan = _p_conv(1013.0 + 8) - _p_conv(1013.0)
    elif key == 'temperature':
        minspan = 6.0
    else:
        minspan = max(abs(mx) * 0.2, 1.0)
    span = max(mx - mn, minspan)
    pad = span * 0.3
    mid = (mn + mx) / 2
    return GUI.nice_scale(mid - span / 2 - pad, mid + span / 2 + pad, 8)


def _v12_gauge(rect, key='co2'):
    """Великий графік у стилі «стрілка»: шкала RadiaCode Scan + подвійна шкала."""
    _lp_reg('graph', rect)
    _v12_card(rect, _graph_title(key), _GRAPH_META.get(key, (0, 0, C.BORDER))[2])
    x, y, w, h = rect
    val = _disp_value(key)
    ranges = _scan_ranges(key)
    lo, hi, step = _scan_scale(key, val, ranges)
    dig = _disp_dig(key)
    top = y + 44
    avail_h = h - (top - y) - 6
    R = int(max(50, min((avail_h - 16) / 1.9, (w * 0.62) / 2 / 1.16)))
    cx = x + int(w * 0.40)
    cy = top + int(R * 1.16)
    GUI.scan_gauge(screen, cx, cy, R, val, lo, hi, zones=_scale_zones(key), unit=_disp_unit(key),
                   base_col=(56, 189, 248) if key == 'pressure' else (C.CYAN if key == 'temperature' else None),
                   text=_v12_fmt(val, dig), ranges=[(a, b, c) for a, b, c, _h in ranges], step=step)
    # легенда подвійної шкали праворуч
    lx = cx + int(R * 1.22) + 18
    lw = x + w - 16 - lx
    ly = y + 52
    if lw > 120:
        fsm = GUI.font(15, True)
        for a, b, col, hh in ranges:
            pygame.draw.rect(screen, col, (lx, ly + 4, 14, 14), border_radius=3)
            text_at(screen, _span_lbl(hh), FNT_TINY, C.MUTED, lx + 22, ly, 'tl')
            rd = dig + 1 if (b - a) < 10 * (10 ** -dig) else dig
            s = f'{_v12_fmt(a, rd)} – {_v12_fmt(b, rd)}'
            f = fsm if fsm.size(s)[0] <= lw - 22 else GUI.fit_font(s, lw - 22, 15, True, minsize=11)
            text_at(screen, s, f, C.WHITE, lx + 22, ly + 22, 'tl')
            ly += 56
        if ranges:
            pygame.draw.circle(screen, (236, 72, 200), (lx + 7, ly + 11), 6)
            text_at(screen, 'зараз' if _uk() else 'now', FNT_TINY, C.MUTED, lx + 22, ly, 'tl')
            ly += 34
        tr, tc = _trend_short(key, dig if dig else 0) if key in HISTORY_KEYS_V46 else ('', C.MUTED)
        if tr and ly + 40 < y + h:
            text_at(screen, ('тренд 3 год' if _uk() else 'trend 3 h'), FNT_TINY, C.MUTED, lx, ly + 6, 'tl')
            text_at(screen, tr if tr != '→' else T('stable'), GUI.font(18, True), tc, lx, ly + 28, 'tl')
        st, sc = _metric_status(key, val)
        if st and st != '—':
            text_at(screen, st, FNT_SMALL, sc, x + w - 18, y + 10, 'tr')


def _v12_graph(rect, key='co2'):
    style = db.get_setting('main_graph_style', 'bars')
    if style == 'gauge':
        if _SAFE_DRAW[0]:
            _v12_gauge_v45(rect, key)
        else:
            _v12_gauge(rect, key)
        return
    _lp_reg('graph', rect)
    _t, maxv, col, digits = _GRAPH_META.get(key, _GRAPH_META['co2'])
    _v12_card(rect, _graph_title(key), C.BORDER)
    x, y, w, h = rect
    hrs = int(float(db.get_setting('graph_hours', '24')))
    text_at(screen, f"{hrs} {T('hour_short')}", FNT_SMALL, C.ACCENT, x + w - 18, y + 10, 'tr')
    px, py, pw, ph = x + 64, y + 50, w - 90, h - 92
    _prevclip = screen.get_clip(); screen.set_clip(pygame.Rect(x + 2, y + 2, w - 4, h - 4))
    _plot_fixed(px, py, pw, ph, key, col, hrs, bars=(style != 'line'), line=True)
    screen.set_clip(_prevclip)


def _frac_for(key, val):
    if val is None:
        return None
    if key in _ZONE_THRESHOLDS:
        lo, hi, _s = _scan_scale(key, val, [])
    elif key == 'humidity':
        lo, hi = 0.0, 100.0
    else:
        rr = _scan_ranges(key)
        lo, hi, _s = _scan_scale(key, val, rr)
    return (val - lo) / ((hi - lo) or 1.0)


def _mini_col(key, val):
    st, sc = _metric_status(key, val)
    return sc if key in _ZONE_THRESHOLDS and val is not None else C.ACCENT


# ── Верхня картка: температура / вологість / тиск — кожна з власним виглядом ──
def _env_strip(rect, key, col, style):
    if style == 'line':
        _v14_line(rect, key, col, n=40)
    elif style == 'bars':
        _v14_bars(rect, key, col, max_val=None, n=22, min_visible=2, zones=False, notches=False)


def _v12_env_card(rect):
    _v12_card(rect, None, C.BORDER)
    x, y, w, h = rect
    colw = w // 3
    cols = [(T('lbl_temperature'), 'temperature', temp_unit(), C.CYAN, 1, 'env_t'),
            (T('lbl_humidity'), 'humidity', '%', C.BLUE, 1, 'env_h')]
    for i, (lab, key, unit, col, dig, eid) in enumerate(cols):
        xx = x + i * colw
        style = db.get_setting(eid + '_style', 'line')
        _lp_reg(eid, (xx, y, colw, h))
        text_at(screen, lab, FNT_SMALL, C.TEXT2, xx + 18, y + 14, 'tl')
        val = _disp_value(key)
        tr, tc = _trend_short(key, 1)
        if style == 'gauge':
            R = int(max(24, min(40, (h - 40) / 1.75, (colw - 150) / 2.2)))
            gcx, gcy = xx + colw - R - 18, y + 24 + R
            GUI.simple_gauge(screen, gcx, gcy, R, _frac_for(key, val), col)
            GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, xx + 18, y + 46, 40, 17, C.WHITE, C.TEXT2,
                              colw - 2 * R - 58)
            if tr:
                text_at(screen, tr, FNT_TINY, tc, xx + 18, y + h - 34, 'tl')
        else:
            if tr:
                text_at(screen, tr, FNT_TINY, tc, xx + colw - 16, y + 18, 'tr')
            GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, xx + 18, y + 42, 50, 21, C.WHITE, C.TEXT2, colw - 40)
            _env_strip((xx + 18, y + h - 36, colw - 36, 22), key, col, style)
        pygame.draw.line(screen, C.BORDER, (x + colw * (i + 1), y + 14), (x + colw * (i + 1), y + h - 14), 1)
    _v12_pressure((x + 2 * colw + 1, y, w - 2 * colw - 1, h))


def _v12_pressure(rect):
    """Тиск у верхній картці. Стрілка — проста тонка шкала без сегментів і світіння."""
    x, y, w, h = rect
    _lp_reg('env_p', rect)
    style = db.get_setting('env_p_style', 'gauge')
    val = pressure_disp()
    unit = pressure_unit_lbl()
    dig = _pdig()
    text_at(screen, T('pressure'), FNT_SMALL, C.TEXT2, x + 16, y + 14, 'tl')
    tr, tc = _trend_short('pressure', 1)
    if style == 'gauge':
        R = int(max(24, min(40, (h - 40) / 1.75, (w - 160) / 2.2)))
        cx, cy = x + w - R - 18, y + 24 + R
        GUI.simple_gauge(screen, cx, cy, R, _frac_for('pressure', val), C.PURPLE)
        GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, x + 16, y + 46, 32, 15, C.WHITE, C.TEXT2, w - 2 * R - 52)
        text_at(screen, tr if tr and tr != '→' else T('stable'), FNT_TINY, tc, x + 16, y + h - 34, 'tl')
    else:
        text_at(screen, tr if tr and tr != '→' else T('stable'), FNT_TINY, tc, x + w - 16, y + 18, 'tr')
        GUI.draw_num_unit(screen, _v12_fmt(val, dig), unit, x + 16, y + 46, 38, 16, C.WHITE, C.TEXT2, w - 34)
        _env_strip((x + 16, y + h - 36, w - 34, 22), 'pressure', C.PURPLE, style)


# ── Бокси 1–3: власний вигляд кожного ────────────────────────────────────────
_BOXN = [0]


def _metric_box(rect, key):
    meta = _metric_meta(key)
    if not meta:
        return
    _BOXN[0] += 1
    n = _BOXN[0]
    eid = f'box{n}' if n <= 3 else None
    if eid:
        _lp_reg(eid, rect)
    title, unit, color, dig = meta
    v = _disp_value(key)
    unit = _disp_unit(key)
    style = (db.get_setting(eid + '_style', '') if eid else '') or db.get_setting('metric_style', 'bars')
    if style == 'bars' and key not in history:
        style = 'gradient'
    _v12_card(rect, title, color)
    x, y, w, h = rect
    st, sc = _metric_status(key, v)
    if st:
        text_at(screen, st, FNT_SMALL, sc, x + w - 18, y + 10, 'tr')
    tr, tc = _v12_trend(key) if key in history else ('', C.MUTED)
    if style == 'gauge':
        R = int(max(26, min(54, (h - 52) / 1.72, w * 0.16)))
        gcx, gcy = x + w - R - 22, y + 46 + R
        GUI.simple_gauge(screen, gcx, gcy, R, _frac_for(key, v), _mini_col(key, v))
        GUI.draw_num_unit(screen, _v12_fmt(v, dig), unit or '', x + 22, y + 42, 50, 21, C.WHITE, C.TEXT2,
                          w - 2 * R - 70)
        if tr:
            text_at(screen, tr, FNT_TINY, tc, x + 22, y + h - 30, 'tl')
        return
    GUI.draw_num_unit(screen, _v12_fmt(v, dig), unit or '', x + 22, y + 42, 50, 21, C.WHITE, C.TEXT2, w - 44)
    if tr:
        text_at(screen, tr, FNT_TINY, tc, x + w - 18, y + 44, 'tr')
    if style == 'bars':
        _v14_bars((x + 20, y + h - 56, w - 40, 42), key, color, max_val=None, n=26, min_visible=2)
    elif style == 'line':
        _v14_line((x + 22, y + h - 52, w - 44, 38), key, color, n=60)
    else:
        _grad_bar((x + 22, y + h - 40, w - 44, 20), key, v)


# ── Довге натискання: налаштування елемента ──────────────────────────────────
_LP_ELEMS = []                     # [(id, Rect)] — заповнюється під час малювання
_LP = {'t0': None, 'pos': None, 'moved': False, 'open': None, 'btns': [], 'pos_m': None, 'pos_f': None,
       'mv_m': False, 'mv_f': False}
LONG_PRESS_SEC = 1.5


def _lp_reg(eid, rect):
    _LP_ELEMS.append((eid, pygame.Rect(rect)))


def _lp_down(pos, src='m'):
    """src: 'm' — миша/емуляція миші (з калібруванням X), 'f' — FINGER-подія SDL.
    На Pi приходять обидві, і координати FINGER часто не збігаються з мишачими
    (калібрування тачскріна діє лише на мишу) — тому рух рахуємо окремо для кожного джерела."""
    if not _LP['t0'] or time.time() - _LP['t0'] > 0.3:
        _LP.update(t0=time.time(), moved=False, pos=None, pos_m=None, pos_f=None, mv_m=False, mv_f=False)
    _LP['pos_' + src] = pos
    _LP['pos'] = _LP.get('pos_m') or _LP.get('pos_f')


def _lp_motion(pos, src='m'):
    st = _LP.get('pos_' + src)
    if _LP['t0'] and st and (abs(pos[0] - st[0]) > 30 or abs(pos[1] - st[1]) > 30):
        _LP['mv_' + src] = True
        # скасовуємо, лише якщо рухнулось джерело, за яким визначаємо елемент
        _LP['moved'] = _LP['mv_m'] if _LP.get('pos_m') else _LP['mv_f']


def _lp_cancel():
    _LP['t0'] = None


def _lp_due():
    """True, якщо палець утримується на елементі ≥ LONG_PRESS_SEC — відкриває вікно."""
    t0 = _LP['t0']
    if not t0 or _LP['moved'] or time.time() - t0 < LONG_PRESS_SEC:
        return False
    _LP['t0'] = None
    if db.get_setting('screen_id', 'air').startswith('grid:'):
        return False
    for eid, r in reversed(_LP_ELEMS):
        if r.collidepoint(_LP['pos']):
            _LP['open'] = eid
            return True
    return False


def _lp_open_at(pos):
    if db.get_setting('screen_id', 'air').startswith('grid:'):
        print('[lp] довге натискання: на grid-екранах вигляд блоків змінюється в редакторі')
        return False
    for eid, r in reversed(_LP_ELEMS):
        if r.collidepoint(pos):
            _LP['open'] = eid
            _LP['t0'] = None
            print('[lp] open', eid, pos)
            return True
    print('[lp] no element at', pos, len(_LP_ELEMS))
    return False


def _lp_is_open():
    return _LP['open'] is not None


def _lp_close():
    _LP['open'] = None


_STY_LBL = {'bars': ('Гістограма', 'Histogram'), 'line': ('Графік', 'Line chart'),
            'gauge': ('Стрілка', 'Needle'), 'gradient': ('Шкала', 'Scale'), 'none': ('Лише число', 'Number only')}


def _lp_spec(eid):
    """(заголовок, ключ величини або None, варіанти величини, ключ вигляду, варіанти вигляду, типовий)."""
    uk = _uk()
    if eid and eid.startswith('box'):
        i = eid[3:]
        keys = ['co2', 'voc_index', 'nox_index', 'eco2', 'aqi', 'iaq', 'pm2_5', 'pm10', 'temperature', 'humidity']
        return ((f'Бокс {i}' if uk else f'Box {i}'), eid, keys, eid + '_style',
                ['bars', 'line', 'gauge', 'gradient'], db.get_setting('metric_style', 'bars'))
    if eid == 'graph':
        return (('Великий графік' if uk else 'Main chart'), 'main_graph',
                ['co2', 'voc_index', 'nox_index', 'pm2_5', 'pm10', 'temperature', 'humidity', 'pressure'],
                'main_graph_style', ['bars', 'line', 'gauge'], 'bars')
    names = {'env_t': (T('lbl_temperature'), 'line'), 'env_h': (T('lbl_humidity'), 'line'),
             'env_p': (T('pressure'), 'gauge')}
    if eid in names:
        return names[eid][0], None, [], eid + '_style', ['line', 'bars', 'gauge', 'none'], names[eid][1]
    return None


def _lp_key_label(k):
    if k == 'pressure':
        return T('pressure')
    return _BOX_LABELS.get(k, k)


def _lp_draw():
    eid = _LP['open']
    sp = _lp_spec(eid)
    if not sp:
        _LP['open'] = None
        return
    uk = _uk()
    title, vkey, vopts, skey, sopts, sdef = sp
    ov = pygame.Surface((C.W, C.H), pygame.SRCALPHA)
    ov.fill((2, 5, 12, 190))
    screen.blit(ov, (0, 0))
    pw = 900
    ph = 120 + (((len(vopts) + 4) // 5) * 62 + 50 if vopts else 0) + 110
    px, py = (C.W - pw) // 2, max(20, (C.H - ph) // 2)
    panel = pygame.Rect(px, py, pw, ph)
    fill_rect(screen, C.PANEL, panel, radius=18)
    stroke_rect(screen, C.ACCENT, panel, 2, radius=18)
    btns = [('__panel__', panel)]
    text_at(screen, title, FNT_BIG, C.WHITE, px + 28, py + 20, 'tl')
    text_at(screen, ('налаштування елемента' if uk else 'element settings'), FNT_TINY, C.MUTED, px + 30, py + 66, 'tl')
    done = pygame.Rect(px + pw - 180, py + 20, 152, 50)
    fill_rect(screen, C.ACCENT_D, done, radius=12)
    stroke_rect(screen, C.ACCENT, done, 2, radius=12)
    text_at(screen, 'Готово' if uk else 'Done', FNT_SMALL, C.WHITE, done.centerx, done.centery, 'mc')
    btns.append(('__done__', done))
    yy = py + 100
    if vopts:
        text_at(screen, 'Що показувати' if uk else 'Value', FNT_SMALL, C.TEXT2, px + 28, yy, 'tl')
        yy += 36
        cur = db.get_setting(vkey, {'box1': 'co2', 'box2': 'voc_index', 'box3': 'nox_index',
                                    'main_graph': 'co2'}.get(vkey, ''))
        bw = (pw - 56) // 5
        for i, k in enumerate(vopts):
            r = pygame.Rect(px + 28 + (i % 5) * bw, yy + (i // 5) * 62, bw - 10, 52)
            sel = (k == cur)
            fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, r, radius=10)
            stroke_rect(screen, C.ACCENT if sel else C.BORDER, r, 2 if sel else 1, radius=10)
            lab = _lp_key_label(k)
            f = FNT_SMALL if FNT_SMALL.size(lab)[0] <= r.w - 14 else GUI.fit_font(lab, r.w - 14, 20, False, minsize=12)
            text_at(screen, lab, f, C.WHITE if sel else C.TEXT2, r.centerx, r.centery, 'mc')
            btns.append((f'v:{vkey}:{k}', r))
        yy += ((len(vopts) + 4) // 5) * 62 + 14
    text_at(screen, 'Вигляд' if uk else 'Display type', FNT_SMALL, C.TEXT2, px + 28, yy, 'tl')
    yy += 36
    cur = db.get_setting(skey, '') or sdef
    bw = (pw - 56) // len(sopts)
    for i, s in enumerate(sopts):
        r = pygame.Rect(px + 28 + i * bw, yy, bw - 10, 56)
        sel = (s == cur)
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, r, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, r, 2 if sel else 1, radius=10)
        lab = _STY_LBL[s][0 if uk else 1]
        _lp_style_icon(s, r.x + 30, r.centery, C.ACCENT if sel else C.MUTED)
        f = FNT_SMALL if FNT_SMALL.size(lab)[0] <= r.w - 70 else GUI.fit_font(lab, r.w - 70, 20, False, minsize=12)
        text_at(screen, lab, f, C.WHITE if sel else C.TEXT2, r.x + 56, r.centery, 'ml')
        btns.append((f's:{skey}:{s}', r))
    _LP['btns'] = btns


def _lp_style_icon(s, cx, cy, col):
    if s == 'bars':
        for i, hh in enumerate((8, 14, 10, 18)):
            pygame.draw.rect(screen, col, (cx - 12 + i * 7, cy + 9 - hh, 5, hh))
    elif s == 'line':
        pygame.draw.lines(screen, col, False, [(cx - 13, cy + 6), (cx - 5, cy - 2), (cx + 2, cy + 3), (cx + 13, cy - 9)], 2)
    elif s == 'gauge':
        GUI.simple_gauge(screen, cx, cy + 3, 13, 0.62, col)
    elif s == 'gradient':
        GUI.grad_bar(screen, (cx - 14, cy - 4, 28, 8), 0.6)
    else:
        text_at(screen, '12', FNT_TINY, col, cx, cy, 'mc')


def _lp_hit(pos):
    """Тап у відкритому вікні. True — вікно закрито."""
    hit = None
    for lab, r in _LP['btns']:
        if lab not in ('__panel__',) and r.collidepoint(pos):
            hit = lab
            break
    if hit is None:
        inside = any(lab == '__panel__' and r.collidepoint(pos) for lab, r in _LP['btns'])
        if not inside:
            _lp_close()
            return True
        return False
    if hit == '__done__':
        _lp_close()
        return True
    kind, skey, val = hit.split(':', 2)
    db.set_setting(skey, val)
    try:
        _MMH_CACHE.clear()
    except Exception:
        pass
    return False


def _pressure_gauge_card(rect):
    """v46: барометр — шкала RadiaCode Scan з подвійною шкалою (хід тиску за період і за 1 год).
    Картка невелика, тож число — праворуч, а не в центрі шкали (не перекриває поділки)."""
    x, y, w, h = rect
    _v12_card(rect, 'Барометр' if _uk() else 'Barometer', C.PURPLE)
    val = pressure_disp()
    ranges = _scan_ranges('pressure')
    lo, hi, step = _scan_scale('pressure', val, ranges)
    dig = _pdig()
    side = max(170, min(220, w * 2 // 5))
    top = y + 40
    R = int(max(40, min((h - 48 - 12) / 1.9, (w - side - 30) / 2 / 1.18)))
    cx = x + 18 + int(R * 1.18)
    cy = top + int(R * 1.16)
    GUI.scan_gauge(screen, cx, cy, R, val, lo, hi, unit='', text='',
                   ranges=[(a, b, c) for a, b, c, _h in ranges], step=step, base_col=(56, 189, 248),
                   label_size=max(10, int(R * 0.12)))
    tx = x + w - side
    sw = side - 16
    GUI.draw_num_unit(screen, _v12_fmt(val, dig), pressure_unit_lbl(), tx, y + 40, 30, 14, C.WHITE, C.TEXT2, sw)
    tr, tc = _trend_short('pressure', 1)
    text_at(screen, ('3 год ' if _uk() else '3 h ') + (tr if tr and tr != '→' else T('stable')),
            FNT_TINY, tc, tx, y + 84, 'tl')
    ly = y + 112
    for a, b, col, hh in ranges:
        if ly + 40 > y + h:
            break
        pygame.draw.rect(screen, col, (tx, ly + 3, 12, 12), border_radius=3)
        text_at(screen, _span_lbl(hh), FNT_TINY, C.MUTED, tx + 18, ly, 'tl')
        rd = dig + 1 if (b - a) < 10 * (10 ** -dig) else dig
        s_ = f'{_v12_fmt(a, rd)} – {_v12_fmt(b, rd)}'
        text_at(screen, s_, GUI.fit_font(s_, sw - 18, 15, True, minsize=10), C.WHITE, tx + 18, ly + 20, 'tl')
        ly += 48

def _scan_spec(key):
    val = _disp_value(key)
    rr = _scan_ranges(key) if key in HISTORY_KEYS_V46 else []
    lo, hi, step = _scan_scale(key, val, rr)
    return {'val': val, 'lo': lo, 'hi': hi, 'step': step, 'zones': _scale_zones(key),
            'ranges': [(a, b, c) for a, b, c, _h in rr], 'unit': _disp_unit(key),
            'text': _v12_fmt(val, _disp_dig(key)),
            'base': (56, 189, 248) if key == 'pressure' else (C.CYAN if key == 'temperature' else None)}


_grid_data_v46 = _grid_data


def _grid_data():
    d = _grid_data_v46()
    if GUI.GAUGE_SCAN[0]:
        sc = {}
        for k in _GAUGE_KEYS:
            try:
                sc[k] = _scan_spec(k)
            except Exception as e:
                print('scan spec', k, e)
        d['scan'] = sc
    return d


# ── v46: проміжні позначки часу на графіках (не лише початок і кінець) ─────────
_TSTEPS = (600, 900, 1800, 3600, 7200, 10800, 14400, 21600, 43200, 86400)


def _time_axis(px, py, pw, ph, t0, now, min_px=90, fmt=None, edge=56):
    span = max(now - t0, 1.0)
    step = next((st for st in _TSTEPS if pw * st / span >= min_px), 86400)
    off = -time.localtime(t0).tm_gmtoff if hasattr(time.localtime(t0), 'tm_gmtoff') else 0
    # круглі години за місцевим часом
    first = (int((t0 - off) // step) + 1) * step + off
    t = first
    while t < now:
        xx = px + int((t - t0) / span * pw)
        if px + edge <= xx <= px + pw - edge:
            for yy in range(py, py + ph, 8):
                pygame.draw.line(screen, C.GRID, (xx, yy), (xx, min(yy + 3, py + ph)), 1)
            pygame.draw.line(screen, C.BORDER, (xx, py + ph), (xx, py + ph + 4), 1)
            lt = datetime.fromtimestamp(t)
            lab = lt.strftime(fmt or ('%d.%m' if (lt.hour == 0 and lt.minute == 0 and step >= 3600) else '%H:%M'))
            text_at(screen, lab, FNT_TINY, C.MUTED, xx, py + ph + 4, 'tc')
        t += step


_plot_fixed_v46 = _plot_fixed


def _plot_fixed(px, py, pw, ph, key, col, hours, bars=True, line=True):
    _plot_fixed_v46(px, py, pw, ph, key, col, hours, bars, line)
    try:
        now, t0, rows = _window_series(key, hours)
        if not rows:
            return
        th = _ZONE_THRESHOLDS.get(key) if bars and key not in ('temperature', 'pressure', 'humidity') else None
        _time_axis(px, py, pw - (46 if th else 0), ph, t0, now)
    except Exception as e:
        print('time axis', e)


_draw_chart_v46 = draw_chart


def draw_chart(key):
    _draw_chart_v46(key)
    try:
        hrs = float(db.get_setting('graph_hours', '24'))
        now, t0, rows = _window_series(key, hrs)
        if len(rows) >= 2:
            cx, cy = 92, 80
            cw, ch_ = C.W - cx - 28, C.H - cy - 64
            _time_axis(cx, cy, cw, ch_, t0, now, min_px=110, edge=90)
            pygame.display.update()
    except Exception as e:
        print('chart time axis', e)


_wx_pgraph_v46 = _wx_pgraph


def _wx_pgraph(rect):
    _wx_pgraph_v46(rect)
    try:
        x, y, w, h = rect
        band_h = 66 if h >= 300 else 0
        gx, gy = x + 66, y + 54
        gw = w - 66 - 22
        gh = h - 54 - 24 - band_h - (16 if band_h else 10)
        now, t0, rows = _window_series('pressure', 24)
        if len(rows) > 1:
            _time_axis(gx, gy, gw, gh, t0, now, min_px=100, edge=60)
    except Exception as e:
        print('wx time axis', e)


_dcs_v46 = _draw_current_screen


def _crash_note(where):
    import traceback
    tb = traceback.format_exc()
    print(f'[{where}]', tb)
    try:
        d = os.path.expanduser('~/airstation_logs'); os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, 'crash.log'), 'a', encoding='utf-8') as f:
            f.write(time.strftime('%Y-%m-%d %H:%M:%S ') + f'[{where}] v{_app_version()}\n' + tb + '\n')
    except Exception:
        pass
    return tb


def _app_version():
    try:
        with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'VERSION'), encoding='utf-8') as f:
            return f.read().strip()
    except Exception:
        return '?'


def _draw_current_screen():
    """v6.48: помилка в малюванні більше не валить програму: лог → повтор зі старими
    шкалами → якщо й це не вдалось, екран з текстом помилки (меню й оновлення доступні)."""
    _LP_ELEMS.clear()
    _BOXN[0] = 0
    if _SAFE_DRAW[0] and time.time() - _SAFE_T[0] > 120:
        _SAFE_DRAW[0] = False            # через 2 хв знову пробуємо нові шкали
    GUI.GAUGE_SCAN[0] = _gauge_style() == 'scan' and not _SAFE_DRAW[0]
    try:
        if _LP['open']:
            # v6.60: екран під вікном малюємо без показу (інакше вікно блимає щосекунди),
            # потім вікно і один update()
            upd, flp = pygame.display.update, pygame.display.flip
            pygame.display.update = pygame.display.flip = lambda *a, **k: None
            try:
                _dcs_v46()
            finally:
                pygame.display.update, pygame.display.flip = upd, flp
            _lp_draw()
            pygame.display.update()
        else:
            _dcs_v46()
        return
    except Exception:
        tb = _crash_note('draw')
    if not _SAFE_DRAW[0]:
        _SAFE_DRAW[0] = True
        _SAFE_T[0] = time.time()
        GUI.GAUGE_SCAN[0] = False
        try:
            _LP_ELEMS.clear(); _BOXN[0] = 0
            _dcs_v46()
            return
        except Exception:
            tb = _crash_note('draw-safe')
    try:
        screen.fill(C.BG)
        text_at(screen, 'Помилка екрана — програма працює далі' if _uk() else 'Screen error — app keeps running',
                FNT_BIG, C.ORANGE, 40, 40, 'tl')
        yy = 100
        for ln in tb.strip().splitlines()[-8:]:
            text_at(screen, ln[:110], FNT_TINY, C.TEXT2, 40, yy, 'tl'); yy += 26
        text_at(screen, 'Лог: ~/airstation_logs/crash.log. Тап зліва — меню (Оновлення в «Про пристрій»).',
                FNT_SMALL, C.MUTED, 40, yy + 20, 'tl')
        MAIN_RECTS['__menu__'] = pygame.Rect(0, 0, 200, C.H)
        pygame.display.update()
    except Exception:
        pass


_tick_slideshow_v46 = _tick_slideshow


def _tick_slideshow():
    if _LP['open']:
        return False
    return _tick_slideshow_v46()


# ── v6.59: список усіх екранів і мініатюри для додатка (op screens/all, screen_shot) ──
def _hook_screens_all():
    on = _car_list()
    allv = _car_available()
    order = on + [x for x in allv if x not in on]
    return [{'id': sid, 'name': _screen_name(sid), 'on': sid in on} for sid in order]


_SHOT_REQ = []          # [(id|None, w, threading.Event, result dict)] — виконує головний потік


def _hook_screen_shot(sid, w):
    """Викликається з BLE/хмарного потоку: малювати pygame можна лише в головному,
    тож ставимо запит у чергу й чекаємо до 6 с."""
    ev = threading.Event()
    res = {}
    _SHOT_REQ.append((sid, int(w), ev, res))
    if not ev.wait(6.0):
        return None
    return res.get('out')


def _shot_encode(surf, w):
    import io, base64
    W, H = surf.get_size()
    h = max(1, int(H * w / W))
    small = pygame.transform.smoothscale(surf, (w, h)) if surf.get_bitsize() >= 24 else \
        pygame.transform.scale(surf, (w, h))
    data = None
    try:
        from PIL import Image
        raw = pygame.image.tostring(small, 'RGB')
        im = Image.frombytes('RGB', (w, h), raw)
        bio = io.BytesIO(); im.save(bio, 'JPEG', quality=60, optimize=True)
        data = bio.getvalue()
    except Exception:
        bio = io.BytesIO()
        pygame.image.save(small, bio, 'shot.jpg')
        data = bio.getvalue()
    return {'mime': 'image/jpeg', 'w': w, 'h': h, 'b64': base64.b64encode(data).decode('ascii')}


def _shot_process():
    """У головному потоці: малюємо запитаний екран на окрему поверхню, не чіпаючи дисплей."""
    global screen
    did = False
    while _SHOT_REQ:
        sid, w, ev, res = _SHOT_REQ.pop(0)
        try:
            cur = db.get_setting('screen_id', 'air')
            if not sid or sid == cur:
                disp = pygame.display.get_surface() or screen
                out = _shot_encode(disp.copy(), w)
                out['id'] = cur
            else:
                if sid not in _car_available():
                    raise ValueError('unknown screen')
                real, real_upd, real_flip = screen, pygame.display.update, pygame.display.flip
                off = pygame.Surface(real.get_size())
                saved_ui = _ui_shown[0]; saved_lp = _LP['open']
                try:
                    screen = off
                    pygame.display.update = lambda *a, **k: None
                    pygame.display.flip = lambda *a, **k: None
                    _LP['open'] = None
                    db.set_setting('screen_id', sid)
                    _ui_shown[0] = False
                    _GUEST['shot'] = True         # v7.31: інший екран, а не тема для гостей
                    _draw_current_screen()
                finally:
                    _GUEST['shot'] = False
                    db.set_setting('screen_id', cur)
                    screen = real
                    pygame.display.update, pygame.display.flip = real_upd, real_flip
                    _ui_shown[0] = saved_ui; _LP['open'] = saved_lp
                out = _shot_encode(off, w)
                out['id'] = sid
                did = True
            res['out'] = out
        except Exception as e:
            print('screen_shot', sid, e)
        finally:
            ev.set()
    return did


_tick_display_v59 = _tick_display


def _tick_display(force=False):
    r = _tick_display_v59(force)
    if _SHOT_REQ:
        if _shot_process():
            r = True          # перемалювати поточний екран (MAIN_RECTS тощо)
    return r


HOOKS['screens_all'] = _hook_screens_all
HOOKS['screen_shot'] = _hook_screen_shot


# ══════════════════════════════════════════════════════════════════════════════
#  v6.62 — Фоторамка: екран 'photo' (у каруселі) і режим фоторамки (photo_frame=1,
#  лише фото). Фото — ~/airstation_photos (photoframe.py), приходять з телефона по
#  BLE / з хмари. Свайп у режимі фоторамки гортає фото, тап — панель керування.
# ══════════════════════════════════════════════════════════════════════════════
try:
    import photoframe as PF
except Exception as _e:      # модуль необов'язковий
    PF = None
    print('photoframe:', _e)
if PF is not None:
    try:
        PF.ensure_dir()       # тека ~/airstation_photos і тестові пейзажі — одразу при старті
    except Exception as _e:
        print('photoframe ensure_dir:', _e)

_SCREEN_NAMES['photo'] = 'Фоторамка'
_PF = {'sig': None, 'list': [], 'idx': -1, 'name': None, 'shown_at': 0.0, 'surf': None,
       'key': None, 'want': None, 'shade': None, 'err': ''}


def _pf_on():
    return db.get_setting('photo_frame', '0') == '1'


def _pf_active():
    # режим фоторамки тримає screen_id='photo' (див. _tick_slideshow), тож достатньо screen_id —
    # так знімки інших екранів для додатка (screen_shot) малюються правильно
    return PF is not None and db.get_setting('screen_id', 'air') == 'photo'


def _pf_sec():
    try:
        return max(5, min(3600, int(float(db.get_setting('photo_sec', '20')))))
    except Exception:
        return 20


def _pf_refresh():
    """Перечитує список, якщо в теці щось змінилось (телефон/хмара)."""
    if PF is None:
        return
    if _PF['sig'] is None:
        PF.ensure_dir()
    sig = PF.signature()
    if sig != _PF['sig']:
        _PF['sig'] = sig
        _PF['list'] = PF.photos()
        cur = _PF['name'] or db.get_setting('photo_cur', '')
        _PF['idx'] = _PF['list'].index(cur) if cur in _PF['list'] else (0 if _PF['list'] else -1)
        if _PF['name'] not in _PF['list']:
            _PF['name'] = None


def _pf_step(d):
    lst = _PF['list']
    if not lst:
        return
    if db.get_setting('photo_order', 'seq') == 'shuffle' and len(lst) > 2:
        import random
        i = _PF['idx']
        while i == _PF['idx']:
            i = random.randrange(len(lst))
        _PF['idx'] = i
    else:
        _PF['idx'] = (_PF['idx'] + d) % len(lst)
    _PF['shown_at'] = time.time()


def _pf_show(name=None):
    """HOOKS['photo_show']: з телефона — показати фото (або просто фоторамку)."""
    _PF['want'] = name or ''
    if not _pf_on():
        db.set_setting('screen_id', 'photo')
    _slide_shown_at[0] = 0.0
    _ui_last_touch[0] = 0.0
    _wake_main()
    return True


def _pf_prepare(path, fit):
    """Готовий кадр W×H: cover — на весь екран з обрізанням; fit — фото повністю
    на розмитому темному фоні з того ж фото."""
    img = pygame.image.load(path)
    try:
        img = img.convert()
    except Exception:
        pass
    w, h = img.get_size()
    out = pygame.Surface((C.W, C.H))
    if fit == 'fit':
        k = max(C.W / w, C.H / h)
        bg = pygame.transform.smoothscale(img, (max(1, int(w * k / 24)), max(1, int(h * k / 24))))
        bg = pygame.transform.smoothscale(bg, (int(w * k) + 2, int(h * k) + 2))
        out.blit(bg, ((C.W - bg.get_width()) // 2, (C.H - bg.get_height()) // 2))
        dim = pygame.Surface((C.W, C.H)); dim.fill((0, 0, 0)); dim.set_alpha(110)
        out.blit(dim, (0, 0))
        k = min(C.W / w, C.H / h)
    else:
        k = max(C.W / w, C.H / h)
    nw, nh = max(1, round(w * k)), max(1, round(h * k))
    if (nw, nh) != (w, h):
        img = pygame.transform.smoothscale(img, (nw, nh))
    out.blit(img, ((C.W - nw) // 2, (C.H - nh) // 2))
    return out


def _pf_shade():
    """Затемнення знизу (під годинник) — малюється один раз."""
    if _PF['shade'] is None:
        hh = 230
        sh = pygame.Surface((C.W, hh), pygame.SRCALPHA)
        for y in range(hh):
            a = int(170 * (y / hh) ** 1.6)
            pygame.draw.line(sh, (0, 0, 0, a), (0, y), (C.W, y))
        _PF['shade'] = sh
    return _PF['shade']


def _pf_text(txt, font, col, x, y, a='tl'):
    text_at(screen, txt, font, (0, 0, 0), x + 2, y + 2, a)
    return text_at(screen, txt, font, col, x, y, a)


def _pf_info(x0=40):
    mode = db.get_setting('photo_info', '1')
    if mode == '0':
        return
    screen.blit(_pf_shade(), (0, C.H - _pf_shade().get_height()))
    now = datetime.now()
    yb = C.H - 34
    _pf_text(now.strftime('%H:%M'), _wf(96, True), C.WHITE, x0, yb, 'bl')
    try:
        wd = i18n.weekdays()[now.weekday()]
    except Exception:
        wd = ''
    _pf_text(f'{wd}, {now.strftime("%d.%m.%Y")}'.strip(', '), _wf(26), C.TEXT2, x0 + 4, yb - 112, 'bl')
    if mode != '2':
        return
    items = []
    t = temp_disp('temperature')
    if t is not None:
        items.append(('Вдома' if _uk() else 'Home', f'{t:.1f}{temp_unit()}', C.WHITE))
    hm = cget('humidity')
    if hm is not None:
        items.append(('', f'{hm:.0f}%', C.CYAN))
    co2 = cget('co2')
    if co2 is not None:
        try:
            ccol = C.zone_color('co2', co2)
        except Exception:
            ccol = C.GREEN
        items.append(('CO₂', f'{co2:.0f}', ccol))
    try:
        ot, _oh, _live = _outdoor_vals()
        if ot not in ('—', None):
            items.append(('Надворі' if _uk() else 'Outdoor', f'{ot}{temp_unit()}', C.ORANGE))
    except Exception:
        pass
    x = C.W - 40
    for lab, val, col in reversed(items):
        r = _pf_text(val, _wf(44, True), col, x, yb, 'br')
        if lab:
            _pf_text(lab, _wf(20), C.TEXT2, r.left, yb - 52, 'bl')
        x = r.left - 34


def _pf_btn(act, rect, label, on=False, size=22):
    r = pygame.Rect(rect)
    sh = pygame.Surface(r.size, pygame.SRCALPHA)
    pygame.draw.rect(sh, (20, 55, 105, 230) if on else (14, 20, 35, 200), sh.get_rect(), border_radius=12)
    screen.blit(sh, r.topleft)
    stroke_rect(screen, C.ACCENT if on else C.BORDER, r, 1, radius=12)
    text_at(screen, label, GUI.fit_font(label, r.w - 14, size, size > 30), C.WHITE, r.centerx, r.centery, 'mc')
    GUI.HITS.append((act, r))


def _pf_controls(left):
    """Панель керування поверх фото (коли показано бокову панель)."""
    uk = _uk()
    x = max(left, 0) + 20; y = 18; h = 54
    fit = db.get_setting('photo_fit', 'cover')
    info = db.get_setting('photo_info', '1')
    sh = db.get_setting('photo_order', 'seq') == 'shuffle'
    specs = [
        ('photo:frame', 220, ('Фоторамка: ' if uk else 'Frame: ') + (('увімк.' if uk else 'on') if _pf_on() else ('вимк.' if uk else 'off')), _pf_on()),
        ('photo:fit', 170, ('Весь екран' if uk else 'Fill') if fit == 'cover' else ('Повністю' if uk else 'Fit'), False),
        ('photo:info', 180, {'0': 'Без написів' if uk else 'No text', '1': 'Годинник' if uk else 'Clock',
                             '2': 'Годинник+дані' if uk else 'Clock+data'}.get(info, info), False),
        ('photo:order', 150, ('Випадково' if uk else 'Shuffle') if sh else ('По черзі' if uk else 'In order'), sh),
    ]
    for act, w, lab, on in specs:
        _pf_btn(act, (x, y, w, h), lab, on); x += w + 10
    # інтервал −  20 с  +
    _pf_btn('photo:sec-', (x, y, 50, h), '−')
    lab = f'{_pf_sec()} с' if uk else f'{_pf_sec()} s'
    r = pygame.Rect(x + 54, y, 84, h)
    _pf_text(lab, FNT_MED, C.WHITE, r.centerx, r.centery, 'mc')
    _pf_btn('photo:sec+', (x + 142, y, 50, h), '+')
    # лічильник і назва
    lst = _PF['list']
    if lst and 0 <= _PF['idx'] < len(lst):
        nm = os.path.splitext(os.path.basename(lst[_PF['idx']]))[0].replace('_', ' ')
        _pf_text(f'{_PF["idx"] + 1}/{len(lst)}  ·  {nm}', FNT_SMALL, C.TEXT2, max(left, 0) + 22, y + h + 14, 'tl')
    # великі стрілки по краях
    cy = C.H // 2
    _pf_btn('photo:prev', (max(left, 0) + 16, cy - 45, 70, 90), '‹', size=56)
    _pf_btn('photo:next', (C.W - 86, cy - 45, 70, 90), '›', size=56)


def _draw_photo_screen():
    global MAIN_RECTS
    MAIN_RECTS = {}
    GUI.HITS.clear()
    _pf_refresh()
    lst = _PF['list']
    want = _PF['want']
    if want is not None:
        _PF['want'] = None
        if want and want in lst:
            _PF['idx'] = lst.index(want)
        _PF['shown_at'] = time.time()
    if lst and _PF['shown_at'] and not _LP['open'] and time.time() - _PF['shown_at'] >= _pf_sec():
        _pf_step(1, auto=True)
    if not _PF['shown_at']:
        _PF['shown_at'] = time.time()
    shown = _ui_shown[0] or not _auto_hide_enabled()
    if not lst:
        screen.fill(C.BG)
        uk = _uk()
        text_at(screen, 'Фоторамка' if uk else 'Photo frame', FNT_HUGE, C.WHITE, C.W // 2, C.H // 2 - 70, 'mc')
        text_at(screen, 'Фото ще немає. Надішліть їх з телефона: додаток AirStation → Фото.'
                if uk else 'No photos yet. Send some from the AirStation app → Photos.',
                FNT_MED, C.TEXT2, C.W // 2, C.H // 2, 'mc')
        text_at(screen, PF.PHOTO_DIR if PF else '', FNT_SMALL, C.MUTED, C.W // 2, C.H // 2 + 40, 'mc')
        _PF['surf'] = None; _PF['key'] = None
    else:
        _PF['idx'] = max(0, min(_PF['idx'], len(lst) - 1))
        name = lst[_PF['idx']]
        fit = _pf_fit_key(name)      # v6.64: з урахуванням налаштувань цього фото
        key = (name, fit)
        if key != _PF['key']:
            prev = _PF['surf']
            try:
                path = PF.path_of(name)
                surf = _pf_prepare(path, fit)
                _PF['err'] = ''
            except Exception as e:
                surf = None
                _PF['err'] = f'{name}: {e}'
                print('photoframe:', _PF['err'])
            _PF['surf'] = surf; _PF['key'] = key; _PF['name'] = name
            if name != db.get_setting('photo_cur', ''):
                db.set_setting('photo_cur', name)
            # плавний перехід (≈0.4 с) — лише коли змінилось саме фото
            if (surf is not None and prev is not None and db.get_setting('photo_fx', 'fade') == 'fade'
                    and _disp.get('on', True)):
                for a in (40, 80, 120, 160, 200, 235):
                    screen.blit(prev, (0, 0))
                    surf.set_alpha(a); screen.blit(surf, (0, 0)); surf.set_alpha(None)
                    pygame.display.update()
                    pygame.time.wait(45)
        if _PF['surf'] is not None:
            screen.blit(_PF['surf'], (0, 0))
        else:
            screen.fill(C.BG)
            text_at(screen, _PF['err'][:120], FNT_SMALL, C.ORANGE, C.W // 2, C.H // 2, 'mc')
        _pf_info(C.LEFT_W + 60 if shown else 40)
    left = 0
    if shown:
        left = _sidebar('__photo__')
        if lst:
            _pf_controls(left)
        else:
            _pf_btn('photo:frame', (left + 20, 18, 260, 54),
                    ('Фоторамка: ' if _uk() else 'Frame: ') + ('увімк.' if _pf_on() else 'вимк.'), _pf_on())
    else:
        # тап по краях — попереднє / наступне фото; посередині — панель
        if lst:
            GUI.HITS.append(('photo:prev', pygame.Rect(40, 0, int(C.W * 0.22) - 40, C.H)))
            GUI.HITS.append(('photo:next', pygame.Rect(int(C.W * 0.78), 0, C.W - int(C.W * 0.78), C.H)))
    pygame.display.update()


def _photo_tap(act):
    """Тап по регіону фоторамки (викликається з головного циклу)."""
    act = act.split(':', 1)[1]
    if act not in ('prev', 'next') or _ui_shown[0]:
        _reveal_ui()          # панель не ховається, поки нею користуються
    if act == 'prev':
        _pf_step(-1)
    elif act == 'next':
        _pf_step(1)
    elif act == 'frame':
        on = not _pf_on()
        db.set_setting('photo_frame', '1' if on else '0')
        if on:
            db.set_setting('screen_id', 'photo')
    elif act == 'fit':
        db.set_setting('photo_fit', 'fit' if db.get_setting('photo_fit', 'cover') == 'cover' else 'cover')
    elif act == 'info':
        db.set_setting('photo_info', {'0': '1', '1': '2', '2': '0'}.get(db.get_setting('photo_info', '1'), '1'))
    elif act == 'order':
        db.set_setting('photo_order', 'seq' if db.get_setting('photo_order', 'seq') == 'shuffle' else 'shuffle')
    elif act in ('sec-', 'sec+'):
        steps = [5, 10, 15, 20, 30, 45, 60, 120, 300, 600, 1800, 3600]
        cur = _pf_sec()
        if act == 'sec+':
            nv = next((v for v in steps if v > cur), steps[-1])
        else:
            nv = next((v for v in reversed(steps) if v < cur), steps[0])
        db.set_setting('photo_sec', str(nv))


# ── Вбудовування в екрани/карусель ────────────────────────────────────────────
_dcs_v60_prev = _dcs_v46


def _dcs_v46():
    if _pf_active():
        _draw_photo_screen()
        return
    GUI.HITS.clear()          # тап-регіони фоторамки не мають жити на інших екранах
    _dcs_v60_prev()


_car_available_v60 = _car_available


def _car_available():
    lst = _car_available_v60()
    if PF is not None and 'photo' not in lst:
        # одразу після вбудованих екранів (до grid-дизайнів), щоб було видно в Меню → Екрани
        n = sum(1 for x in lst if not x.startswith('grid:'))
        lst.insert(n, 'photo')
    return lst


_car_list_v60 = _car_list


def _car_list():
    lst = _car_list_v60()
    if PF is not None and 'photo' not in lst and (
            _pf_on() or db.get_setting('screen_id', 'air') == 'photo'):
        lst = lst + ['photo']
    return lst


_page_screen_v60 = _page_screen


def _page_screen(delta):
    if PF is not None and _pf_on():
        _pf_step(1 if delta > 0 else -1)      # у режимі фоторамки свайп гортає фото
        _ui_last_touch[0] = time.time()
        return
    _page_screen_v60(delta)


_tick_slideshow_v60 = _tick_slideshow


def _tick_slideshow():
    if PF is not None and _pf_on():
        if db.get_setting('screen_id', 'air') != 'photo':   # увімкнули з додатка / меню
            db.set_setting('screen_id', 'photo'); _slide_shown_at[0] = 0.0
            return True
        return False          # фото змінює сама фоторамка (photo_sec)
    return _tick_slideshow_v60()


_hook_set_screen_v60 = _hook_set_screen


def _hook_set_screen(name):
    # явний вибір іншого екрана з телефона вимикає режим фоторамки
    if name not in ('next', 'prev', 'photo') and _pf_on():
        db.set_setting('photo_frame', '0')
    return _hook_set_screen_v60(name)


HOOKS['set_screen'] = _hook_set_screen
HOOKS['photo_show'] = _pf_show



# ── v6.63: фоторамка в боковій панелі — один тап увімкнути / вимкнути ────────
i18n._TR.setdefault('nav_photo', ('Фоторамка', 'Photo frame'))
i18n._TR.setdefault('nav_photo_exit', ('Закрити рамку', 'Close frame'))
_sidebar_v63 = _sidebar


def _photo_icon(cx, cy, col):
    r = pygame.Rect(cx - 12, cy - 9, 24, 18)
    pygame.draw.rect(screen, col, r, 2, border_radius=3)
    pygame.draw.polygon(screen, col, [(r.left + 3, r.bottom - 3), (r.left + 9, r.top + 7),
                                      (r.left + 13, r.bottom - 7), (r.left + 16, r.top + 9), (r.right - 3, r.bottom - 3)])
    pygame.draw.circle(screen, col, (r.right - 6, r.top + 5), 2)


def _sidebar(active_key):
    left = _sidebar_v63(active_key)
    if PF is None:
        return left
    try:
        on = _pf_active()
        # v6.68: «Фоторамка» на 4-й позиції (над «Про пристрій») — перемальовуємо обидва пункти
        fill_rect(screen, C.SIDEBAR, (0, 94 + 4 * 68 - 4, left - 1, 2 * 68), radius=0)
        ar = pygame.Rect(14, 94 + 5 * 68, left - 28, 56)
        a_on = active_key == '__about__'
        fill_rect(screen, C.ACCENT_D if a_on else C.SIDEBAR, ar, radius=12)
        if a_on:
            stroke_rect(screen, C.ACCENT, ar, 1, radius=12)
        pygame.draw.circle(screen, C.BLUE if a_on else C.TEXT2, (42, ar.centery), 10, 2)
        text_at(screen, 'i', FNT_TINY, C.BLUE if a_on else C.TEXT2, 42, ar.centery, 'mc')
        text_at(screen, T('nav_about'), FNT_SMALL, C.WHITE if a_on else C.TEXT2, 72, ar.centery, 'ml')
        MAIN_RECTS['__about__'] = ar
        rect = pygame.Rect(14, 94 + 4 * 68, left - 28, 56)
        fill_rect(screen, C.ACCENT_D if on else C.SIDEBAR, rect, radius=12)
        if on:
            stroke_rect(screen, C.ACCENT, rect, 1, radius=12)
        col = C.BLUE if on else C.TEXT2
        _photo_icon(42, rect.centery, col)
        lab = T('nav_photo_exit') if on else T('nav_photo')
        text_at(screen, lab, GUI.fit_font(lab, left - 100, 21, False), C.WHITE if on else C.TEXT2, 72, rect.centery, 'ml')
        MAIN_RECTS['__photo__'] = rect
    except Exception as e:
        print('sidebar photo:', e)
    return left


def _pf_toggle_frame():
    """Бокова панель → «Фоторамка»: увімкнути режим фоторамки або вийти з нього."""
    if _pf_active():
        db.set_setting('photo_frame', '0')
        db.set_setting('screen_id', 'air')
    else:
        db.set_setting('photo_frame', '1')
        db.set_setting('screen_id', 'photo')
        _PF['want'] = ''
    _slide_shown_at[0] = 0.0



# ── v6.63: фоторамка — поворот за EXIF, «авто» розміщення для вертикальних фото,
#    де показувати годинник/датчики (4 кути), видалення фото прямо на станції ──
_PF.setdefault('del_ask', 0.0)
_PF.setdefault('msg', ('', 0.0))
_PF_POS = ['bl', 'br', 'tl', 'tr']


def _pf_fit_for(w, h):
    fit = db.get_setting('photo_fit', 'auto')
    if fit == 'auto':
        return 'fit' if h > w * 1.05 else 'cover'   # вертикальні — повністю, щоб не різати
    return fit


def _pf_prepare(path, fit):
    img = PF.load_upright(path) if PF is not None else pygame.image.load(path)
    try:
        img = img.convert()
    except Exception:
        pass
    w, h = img.get_size()
    fit = _pf_fit_for(w, h) if fit == 'auto' else fit
    out = pygame.Surface((C.W, C.H))
    if fit == 'fit':
        k = max(C.W / w, C.H / h)
        bg = pygame.transform.smoothscale(img, (max(1, int(w * k / 24)), max(1, int(h * k / 24))))
        bg = pygame.transform.smoothscale(bg, (int(w * k) + 2, int(h * k) + 2))
        out.blit(bg, ((C.W - bg.get_width()) // 2, (C.H - bg.get_height()) // 2))
        dim = pygame.Surface((C.W, C.H)); dim.fill((0, 0, 0)); dim.set_alpha(110)
        out.blit(dim, (0, 0))
        k = min(C.W / w, C.H / h)
    else:
        k = max(C.W / w, C.H / h)
    nw, nh = max(1, round(w * k)), max(1, round(h * k))
    if (nw, nh) != (w, h):
        img = pygame.transform.smoothscale(img, (nw, nh))
    out.blit(img, ((C.W - nw) // 2, (C.H - nh) // 2))
    return out


def _pf_pos():
    p = db.get_setting('photo_info_pos', 'bl')
    return p if p in _PF_POS else 'bl'


def _pf_time_str(now):
    """v6.80: photo_time_fmt 24 | 12."""
    fm = db.get_setting('photo_time_fmt', '24')
    if fm == '12':
        h = now.hour % 12 or 12
        return f'{h}:{now.minute:02d}'
    return now.strftime('%H:%M')


def _pf_date_str(now, wd):
    """v6.80: photo_date_fmt full (Середа, 16.12.2026) | short (Ср, 16.12) | date (16.12.2026) | off."""
    fm = db.get_setting('photo_date_fmt', 'full')
    if fm == 'off':
        return ''
    if fm == 'date':
        return now.strftime('%d.%m.%Y')
    if fm == 'short':
        ab = (['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'] if _uk() else ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'])
        return f'{ab[now.weekday()]}, {now.strftime("%d.%m")}'
    return f'{wd}, {now.strftime("%d.%m.%Y")}'.strip(', ')


def _pf_clock_px():
    return {'s': 64, 'm': 96, 'l': 128}.get(db.get_setting('photo_clock_size', 'm'), 96)


def _pf_info(x0=40):
    """Годинник і дата в обраному куті, датчики — у протилежному куті того ж краю."""
    mode = _PF.get('force_mode') or db.get_setting('photo_info', '1')
    if mode == '0':
        return
    pos = _pf_pos()
    top = pos[0] == 't'
    right = pos[1] == 'r'
    shown = x0 > 60          # x0 > 60 — відкрита бокова панель
    sh = _pf_shade()
    if top:
        screen.blit(pygame.transform.flip(sh, False, True), (0, 0))
    else:
        screen.blit(sh, (0, C.H - sh.get_height()))
    now = datetime.now()
    try:
        wd = i18n.weekdays()[now.weekday()]
    except Exception:
        wd = ''
    date = _pf_date_str(now, wd)
    lx, rx = x0, C.W - 40
    cf, df = _wf(_pf_clock_px(), True), _wf(26)
    ch = cf.get_height()
    if top:
        y0 = 150 if shown else 24          # під панеллю кнопок, коли вона відкрита
        cy_top = y0 + df.get_height() + 4
        if right:
            _pf_text(date, df, C.TEXT2, rx - 4, y0, 'tr')
            _pf_text(_pf_time_str(now), cf, C.WHITE, rx, cy_top - 14, 'tr')
        else:
            _pf_text(date, df, C.TEXT2, lx + 4, y0, 'tl')
            _pf_text(_pf_time_str(now), cf, C.WHITE, lx, cy_top - 14, 'tl')
        val_y = cy_top - 14 + ch - 18          # низ рядка датчиків ≈ низ годинника
    else:
        yb = C.H - 34 - (84 if shown else 0)   # над рядком «Це фото», коли панель відкрита
        if right:
            _pf_text(_pf_time_str(now), cf, C.WHITE, rx, yb, 'br')
            _pf_text(date, df, C.TEXT2, rx - 4, yb - ch + 4, 'br')
        else:
            _pf_text(_pf_time_str(now), cf, C.WHITE, lx, yb, 'bl')
            _pf_text(date, df, C.TEXT2, lx + 4, yb - ch + 4, 'bl')
        val_y = yb
    if mode != '2':
        return
    items = []
    t = temp_disp('temperature')
    if t is not None:
        items.append(('Вдома' if _uk() else 'Home', f'{t:.1f}{temp_unit()}', C.WHITE))
    hm = cget('humidity')
    if hm is not None:
        items.append(('', f'{hm:.0f}%', C.CYAN))
    co2 = cget('co2')
    if co2 is not None:
        try:
            ccol = C.zone_color('co2', co2)
        except Exception:
            ccol = C.GREEN
        items.append(('CO₂', f'{co2:.0f}', ccol))
    try:
        ot, _oh, _live = _outdoor_vals()
        if ot not in ('—', None):
            items.append(('Надворі' if _uk() else 'Outdoor', f'{ot}{temp_unit()}', C.ORANGE))
    except Exception:
        pass
    vf, lf = _wf(44, True), _wf(20)
    if right:          # годинник справа → датчики зліва, по порядку
        x = lx
        for lab, val, col in items:
            r = _pf_text(val, vf, col, x, val_y, 'bl')
            if lab:
                _pf_text(lab, lf, C.TEXT2, r.left, val_y - 52, 'bl')
            x = r.right + 34
    else:
        x = rx
        for lab, val, col in reversed(items):
            r = _pf_text(val, vf, col, x, val_y, 'br')
            if lab:
                _pf_text(lab, lf, C.TEXT2, r.left, val_y - 52, 'bl')
            x = r.left - 34


def _pf_controls(left):
    """Панель керування: 1-й ряд — режим і вигляд, 2-й — інтервал, видалення, назва."""
    uk = _uk()
    x0 = max(left, 0) + 20
    x = x0; y = 16; h = 52
    fit = db.get_setting('photo_fit', 'auto')
    info = db.get_setting('photo_info', '1')
    sh = db.get_setting('photo_order', 'seq') == 'shuffle'
    pos_lbl = {'bl': ('Знизу ліворуч', 'Bottom left'), 'br': ('Знизу праворуч', 'Bottom right'),
               'tl': ('Вгорі ліворуч', 'Top left'), 'tr': ('Вгорі праворуч', 'Top right')}[_pf_pos()]
    specs = [
        ('photo:frame', 200, ('Рамка: ' if uk else 'Frame: ') + (('увімк.' if uk else 'on') if _pf_on() else ('вимк.' if uk else 'off')), _pf_on()),
        ('photo:fit', 170, {'auto': 'Авто' if uk else 'Auto', 'cover': 'Весь екран' if uk else 'Fill',
                            'fit': 'Повністю' if uk else 'Fit'}.get(fit, fit), False),
        ('photo:info', 170, {'0': 'Без написів' if uk else 'No text', '1': 'Годинник' if uk else 'Clock',
                             '2': 'Годинник+дані' if uk else 'Clock+data'}.get(info, info), False),
        ('photo:pos', 180, pos_lbl[0 if uk else 1], False),
        ('photo:order', 150, ('Випадково' if uk else 'Shuffle') if sh else ('По черзі' if uk else 'In order'), sh),
    ]
    for act, w, lab, on in specs:
        _pf_btn(act, (x, y, w, h), lab, on); x += w + 8
    # 2-й ряд
    y2 = y + h + 10; x = x0
    _pf_btn('photo:sec-', (x, y2, 50, h), '−')
    lab = f'{_pf_sec()} с' if uk else f'{_pf_sec()} s'
    _pf_text(lab, FNT_MED, C.WHITE, x + 96, y2 + h // 2, 'mc')
    _pf_btn('photo:sec+', (x + 142, y2, 50, h), '+')
    x += 210
    lst = _PF['list']
    cur = lst[_PF['idx']] if lst and 0 <= _PF['idx'] < len(lst) else None
    if cur:
        ask = time.time() - _PF['del_ask'] < 5
        r = pygame.Rect(x, y2, 190, h)
        sf = pygame.Surface(r.size, pygame.SRCALPHA)
        pygame.draw.rect(sf, (120, 20, 24, 235) if ask else (48, 14, 18, 210), sf.get_rect(), border_radius=12)
        screen.blit(sf, r.topleft)
        stroke_rect(screen, C.RED, r, 2 if ask else 1, radius=12)
        lab = ('Точно видалити?' if uk else 'Delete — sure?') if ask else ('Видалити фото' if uk else 'Delete photo')
        text_at(screen, lab, GUI.fit_font(lab, r.w - 14, 22, False), C.WHITE if ask else C.RED, r.centerx, r.centery, 'mc')
        GUI.HITS.append(('photo:del', r))
        x += 206
        nm = os.path.splitext(os.path.basename(cur))[0].replace('_', ' ')
        txt = f'{_PF["idx"] + 1}/{len(lst)}  ·  {nm}'
        msg, mt = _PF['msg']
        if msg and time.time() - mt < 6:
            txt = msg
        _pf_text(txt, GUI.fit_font(txt, C.W - x - 20, 20, False), C.TEXT2, x, y2 + h // 2, 'ml')
    cy = C.H // 2 + 40
    _pf_btn('photo:prev', (max(left, 0) + 16, cy - 45, 70, 90), '‹', size=56)
    _pf_btn('photo:next', (C.W - 86, cy - 45, 70, 90), '›', size=56)


_photo_tap_v63 = _photo_tap


def _photo_tap(act):
    a = act.split(':', 1)[1]
    if a == 'fit':
        _reveal_ui()
        nxt = {'auto': 'cover', 'cover': 'fit', 'fit': 'auto'}
        db.set_setting('photo_fit', nxt.get(db.get_setting('photo_fit', 'auto'), 'auto'))
        return
    if a == 'pos':
        _reveal_ui()
        cur = _pf_pos()
        db.set_setting('photo_info_pos', _PF_POS[(_PF_POS.index(cur) + 1) % len(_PF_POS)])
        if db.get_setting('photo_info', '1') == '0':
            db.set_setting('photo_info', '1')
        return
    if a == 'del':
        _reveal_ui()
        lst = _PF['list']
        if not lst or not (0 <= _PF['idx'] < len(lst)):
            return
        name = lst[_PF['idx']]
        if time.time() - _PF['del_ask'] > 5:
            _PF['del_ask'] = time.time()          # перший тап — питаємо
            return
        _PF['del_ask'] = 0.0
        try:
            PF.delete(name)
            _PF['msg'] = (('Видалено: ' if _uk() else 'Deleted: ') + name, time.time())
            _PF['key'] = None; _PF['name'] = None; _PF['shown_at'] = time.time()
        except Exception as e:
            why = 'фото з хмари видаляються на сервері' if 'cloud' in str(e) else str(e)
            _PF['msg'] = (('Не видалено: ' if _uk() else 'Not deleted: ') + why, time.time())
        return
    _photo_tap_v63(act)



# ── v6.64: налаштування кожного фото окремо (поворот, розміщення, кадр, приховати) ──
_PF_ALIGN = ['center', 'top', 'bottom', 'left', 'right']


def _pf_meta(name):
    try:
        return PF.meta(name) if PF is not None and name else dict(PF.META_DEFAULT if PF else {})
    except Exception:
        return {'rot': 0, 'fit': '', 'align': 'center', 'hidden': False}


def _pf_fit_key(name):
    m = _pf_meta(name)
    return (m.get('fit') or db.get_setting('photo_fit', 'auto'), int(m.get('rot', 0)), m.get('align', 'center'))


_pf_step_v64 = _pf_step


def _pf_step(d, auto=False):
    """Автоматично приховані фото пропускаються; вручну (свайп/стрілки) — показуються,
    щоб їх можна було знову ввімкнути."""
    _pf_step_v64(d)
    if not auto:
        return
    lst = _PF['list']
    for _ in range(len(lst)):
        if not _pf_meta(lst[_PF['idx']]).get('hidden'):
            return
        _PF['idx'] = (_PF['idx'] + (1 if d >= 0 else -1)) % len(lst)


def _pf_prepare(path, fit):
    """fit — (розміщення, поворот, кадр) з _pf_fit_key або просто рядок."""
    if isinstance(fit, tuple):
        fit, rot, align = fit
    else:
        rot, align = 0, 'center'
    img = PF.load_upright(path) if PF is not None else pygame.image.load(path)
    if rot and PF is not None:
        img = PF.rotate_extra(img, rot)
    try:
        img = img.convert()
    except Exception:
        pass
    w, h = img.get_size()
    if fit == 'auto':
        fit = 'fit' if h > w * 1.05 else 'cover'   # вертикальні — повністю
    out = pygame.Surface((C.W, C.H))
    if fit == 'fit':
        k = max(C.W / w, C.H / h)
        bg = pygame.transform.smoothscale(img, (max(1, int(w * k / 24)), max(1, int(h * k / 24))))
        bg = pygame.transform.smoothscale(bg, (int(w * k) + 2, int(h * k) + 2))
        out.blit(bg, ((C.W - bg.get_width()) // 2, (C.H - bg.get_height()) // 2))
        dim = pygame.Surface((C.W, C.H)); dim.fill((0, 0, 0)); dim.set_alpha(110)
        out.blit(dim, (0, 0))
        k = min(C.W / w, C.H / h)
    else:
        k = max(C.W / w, C.H / h)
    nw, nh = max(1, round(w * k)), max(1, round(h * k))
    if (nw, nh) != (w, h):
        img = pygame.transform.smoothscale(img, (nw, nh))
    x, y = (C.W - nw) // 2, (C.H - nh) // 2
    if fit != 'fit':          # кадр: яку частину лишити при обрізанні
        if align == 'top': y = 0
        elif align == 'bottom': y = C.H - nh
        elif align == 'left': x = 0
        elif align == 'right': x = C.W - nw
    out.blit(img, (x, y))
    return out


_pf_controls_v64 = _pf_controls


def _pf_controls(left):
    _pf_controls_v64(left)
    lst = _PF['list']
    if not lst or not (0 <= _PF['idx'] < len(lst)):
        return
    uk = _uk()
    name = lst[_PF['idx']]
    m = _pf_meta(name)
    x = max(left, 0) + 20; h = 52; y = C.H - h - 16
    _pf_text('Це фото:' if uk else 'This photo:', FNT_SMALL, C.TEXT2, x, y - 10, 'bl')
    fit_l = {'': 'Розміщення: як усі' if uk else 'Fit: default', 'auto': 'Розміщення: авто' if uk else 'Fit: auto',
             'cover': 'Весь екран' if uk else 'Fill', 'fit': 'Повністю' if uk else 'Whole'}
    al_l = {'center': 'Кадр: центр', 'top': 'Кадр: верх', 'bottom': 'Кадр: низ',
            'left': 'Кадр: ліво', 'right': 'Кадр: право'} if uk else \
           {'center': 'Crop: center', 'top': 'Crop: top', 'bottom': 'Crop: bottom', 'left': 'Crop: left', 'right': 'Crop: right'}
    specs = [
        ('photo:m_rot', 190, ('↻ Повернути' if uk else '↻ Rotate') + (f'  {m["rot"]}°' if m['rot'] else ''), bool(m['rot'])),
        ('photo:m_fit', 220, fit_l.get(m['fit'], m['fit']), bool(m['fit'])),
        ('photo:m_align', 170, al_l.get(m['align'], m['align']), m['align'] != 'center'),
        ('photo:m_hide', 200, ('Приховане — показати' if uk else 'Hidden — show') if m['hidden']
                              else ('Не показувати' if uk else 'Hide'), m['hidden']),
    ]
    for act, w, lab, on in specs:
        _pf_btn(act, (x, y, w, h), lab, on); x += w + 8


_photo_tap_v64 = _photo_tap


def _photo_tap(act):
    a = act.split(':', 1)[1]
    if not a.startswith('m_'):
        return _photo_tap_v64(act)
    _reveal_ui()
    lst = _PF['list']
    if not lst or not (0 <= _PF['idx'] < len(lst)) or PF is None:
        return
    name = lst[_PF['idx']]
    m = _pf_meta(name)
    try:
        if a == 'm_rot':
            PF.set_meta(name, rot=(int(m['rot']) + 90) % 360)
        elif a == 'm_fit':
            order = ['', 'auto', 'cover', 'fit']
            PF.set_meta(name, fit=order[(order.index(m['fit']) + 1) % 4] if m['fit'] in order else '')
        elif a == 'm_align':
            PF.set_meta(name, align=_PF_ALIGN[(_PF_ALIGN.index(m['align']) + 1) % len(_PF_ALIGN)])
        elif a == 'm_hide':
            PF.set_meta(name, hidden=not m['hidden'])
        _PF['shown_at'] = time.time()      # не перемикати фото одразу після зміни
    except Exception as e:
        _PF['msg'] = (str(e), time.time())


# ══════════════════════════════════════════════════════════════════════════════
#  v6.65 — що показувати після запуску (станція / фоторамка) і два рівні меню:
#          «Просте» (вкладка «Основне» + найпотрібніше) і «Розширене» (усе).
#          Ключі спільні з додатком: start_mode, menu_level, schema level.
# ══════════════════════════════════════════════════════════════════════════════
i18n._TR.setdefault('tab_basic', ('Основне', 'Basic'))
i18n._TR['menu_sub'] = ('Просте меню — основне; «Розширене» — усі налаштування',
                        'Simple menu: essentials; Advanced: everything')
if not any(k == 'basic' for k, _l in TABS):
    TABS.insert(0, ('basic', 'Основне'))
_ALL_TABS = list(TABS)
_SIMPLE_TABS = ('basic', 'screens', 'power', 'wx', 'app', 'bt')


def _menu_level():
    return db.get_setting('menu_level', 'simple')


def _apply_start_mode():
    mode = db.get_setting('start_mode', 'station')
    try:
        if mode == 'photo' and globals().get('PF') is not None:
            db.set_setting('photo_frame', '1')
            db.set_setting('screen_id', 'photo')
        elif mode == 'station':
            db.set_setting('photo_frame', '0')
            if db.get_setting('screen_id', 'air') == 'photo':
                lst = [s for s in _car_list() if s != 'photo']
                db.set_setting('screen_id', lst[0] if lst else 'air')
    except Exception as e:
        print('start_mode:', e)


_start_integrations_v65 = _start_integrations


def _start_integrations():
    _apply_start_mode()
    _start_integrations_v65()


def _draw_menu_basic():
    uk = _uk()
    x, y = 150, 158
    W2 = 540

    def card(cx, cy, cw, title, pairs, key, cur):
        _v12_card((cx, cy, cw, 112), title, C.BLUE)
        _seg_toggle(cx + 22, cy + 52, cw - 36, 46, pairs, cur, 'set:' + key)

    card(x, y, W2, 'Після запуску показувати' if uk else 'Show after start',
         [('station', 'Станцію' if uk else 'Station'), ('photo', 'Фоторамку' if uk else 'Photo frame')],
         'start_mode', db.get_setting('start_mode', 'station'))
    card(x + W2 + 20, y, 1100 - W2 - 20, 'Меню на станції' if uk else 'Station menu',
         [('simple', 'Просте' if uk else 'Simple'), ('advanced', 'Розширене' if uk else 'Advanced')],
         'menu_level', _menu_level())
    y += 130
    card(x, y, 340, 'Мова / Language', [('uk', 'УКР'), ('en', 'ENG')], 'lang', db.get_setting('lang', 'uk'))
    card(x + 360, y, 300, 'Температура' if uk else 'Temperature', [('c', '°C'), ('f', '°F')],
         'temp_unit', db.get_setting('temp_unit', 'c'))
    card(x + 680, y, 420, 'Тиск' if uk else 'Pressure', [('hpa', 'hPa'), ('mmhg', 'мм рт.ст.'), ('inhg', 'inHg')],
         'pressure_unit', db.get_setting('pressure_unit', 'hpa'))
    y += 130
    card(x, y, W2, 'Вигляд шкал' if uk else 'Gauge style',
         [('scan', 'Скан'), ('needle', 'Стрілка' if uk else 'Needle'), ('arc', 'Дуга' if uk else 'Arc')],
         'gauge_style', _gauge_style())
    card(x + W2 + 20, y, 1100 - W2 - 20, 'Автопрокрутка екранів' if uk else 'Auto-scroll screens',
         [('1', 'Увімк' if uk else 'On'), ('0', 'Вимк' if uk else 'Off')], 'slideshow', db.get_setting('slideshow', '0'))
    y += 130
    card(x, y, 1100, 'Великий графік на головному' if uk else 'Main chart style',
         [('bars', 'Гістограма' if uk else 'Histogram'), ('line', 'Графік' if uk else 'Line'),
          ('gauge', 'Стрілка' if uk else 'Needle')], 'main_graph_style', db.get_setting('main_graph_style', 'bars'))
    hint = ('Утримай бокс чи графік на головному екрані 1,5 с — вибір величини й вигляду.\n'
            'Більше налаштувань — «Меню на станції: Розширене».') if uk else \
        ('Hold a box or chart on the home screen for 1.5 s to change it.\nMore settings: Station menu → Advanced.')
    for i, ln in enumerate(hint.split('\n')):
        text_at(screen, ln, FNT_TINY, C.MUTED, x, y + 120 + i * 22, 'tl')


_draw_menu_v65 = draw_menu


def draw_menu():
    vis = [t for t in _ALL_TABS if _menu_level() == 'advanced' or t[0] in _SIMPLE_TABS]
    if _menu_tab[0] not in [k for k, _l in vis]:
        _menu_tab[0] = 'basic'
    TABS[:] = vis
    upd = pygame.display.update
    try:
        if _menu_tab[0] == 'basic':
            pygame.display.update = lambda *a, **k: None
            _menu_tab[0] = '__basic__'           # базова функція малює шапку й вкладки без вмісту
            try:
                _draw_menu_v65()
            finally:
                _menu_tab[0] = 'basic'
                pygame.display.update = upd
            # підсвітити «Основне»: перемалювати рядок вкладок
            _redraw_tabs(vis)
            _draw_menu_basic()
            if _menu_msg[0]:
                text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
            _menu_level_btn()
            upd()
            return _menu_buttons_v14
        pygame.display.update = lambda *a, **k: None
        try:
            r = _draw_menu_v65()
        finally:
            pygame.display.update = upd
        _menu_level_btn()
        upd()
        return r
    finally:
        TABS[:] = _ALL_TABS


def _menu_level_btn():
    """v6.66: перемикач «Просте / Розширене меню» — завжди видно у шапці меню."""
    uk = _uk()
    adv = _menu_level() == 'advanced'
    rect = pygame.Rect(C.W - 530, 14, 250, 50)
    _menu_buttons_v14.append(('set:menu_level:' + ('simple' if adv else 'advanced'), rect))
    fill_rect(screen, C.PANEL2 if adv else C.ACCENT_D, rect, radius=12)
    stroke_rect(screen, C.ACCENT, rect, 2, radius=12)
    lab = (('◂ Просте меню' if uk else '◂ Simple menu') if adv else
           ('Розширене меню ▸' if uk else 'Advanced menu ▸'))
    text_at(screen, lab, GUI.fit_font(lab, rect.w - 20, 20, True, minsize=12), C.WHITE, rect.centerx, rect.centery, 'mc')


def _redraw_tabs(vis):
    tx = 150; n = len(vis); tw = (C.W - 150 - 16) // n - 8
    for key, _lab in vis:
        rect = pygame.Rect(tx, 92, tw, 50)
        sel = _menu_tab[0] == key
        fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, rect, radius=10)
        stroke_rect(screen, C.ACCENT if sel else C.BORDER, rect, 1, radius=10)
        lab = T('tab_' + key)
        text_at(screen, lab, GUI.fit_font(lab, tw - 10, 20, False, minsize=11), C.WHITE if sel else C.TEXT2,
                rect.centerx, rect.centery, 'mc')
        tx += tw + 8


_menu_hit_v65 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active']:
        for label, rect in list(_menu_buttons_v14):
            if label.startswith('set:') and pygame.Rect(rect).collidepoint(pos):
                _k, key, val = label.split(':', 2)
                db.set_setting(key, val)
                if key == 'lang':
                    try:
                        i18n.set_lang(val)
                    except Exception:
                        pass
                elif key == 'gauge_style':
                    pass
                _menu_msg[0] = T('saved')
                return
    _menu_hit_v65(pos, buttons)



# ══════════════════════════════════════════════════════════════════════════════
#  v6.66 — фоторамка: які дані показувати (сенсори на вибір, погода з інтернету),
#  компоновка «температура велика, решта дрібно», попередження лише поза нормою,
#  окремі правила вписування для горизонтальних і вертикальних фото.
# ══════════════════════════════════════════════════════════════════════════════
PF_SENSOR_KEYS = ['temperature', 'humidity', 'pressure', 'co2', 'voc_index', 'nox_index', 'pm2_5', 'pm10', 'outdoor']
_PF_LBL = {
    'temperature': ('Вдома', 'Home'), 'humidity': ('Вологість', 'Humidity'), 'pressure': ('Тиск', 'Pressure'),
    'co2': ('CO₂', 'CO₂'), 'voc_index': ('VOC', 'VOC'), 'nox_index': ('NOx', 'NOx'),
    'pm2_5': ('PM2.5', 'PM2.5'), 'pm10': ('PM10', 'PM10'), 'outdoor': ('Надворі', 'Outdoor'),
}


def _pf_sel_keys():
    raw = db.get_setting('photo_sensors', 'temperature,humidity,co2')
    return [k for k in raw.split(',') if k in PF_SENSOR_KEYS]


def _pf_val_col(key, v):
    th = _ZONE_THRESHOLDS.get(key)
    if th:
        return C.GREEN if v <= th[0] else (C.YELLOW if v <= th[1] else C.RED)
    return C.WHITE


def _pf_items():
    """[(key, label, value_text, color)] у порядку вибору користувача."""
    uk = _uk()
    out = []
    for k in _pf_sel_keys():
        lab = _PF_LBL[k][0 if uk else 1]
        try:
            if k == 'temperature':
                v = temp_disp('temperature')
                if v is not None:
                    out.append((k, lab, f'{v:.1f}{temp_unit()}', C.WHITE))
            elif k == 'humidity':
                v = cget('humidity')
                if v is not None:
                    out.append((k, lab, f'{v:.0f}%', C.CYAN))
            elif k == 'pressure':
                v = pressure_disp()
                if v is not None:
                    out.append((k, lab, f'{v:.0f} {pressure_unit_lbl()}', C.BLUE))
            elif k == 'outdoor':
                if _outdoor_live():
                    ot, _oh, _l = _outdoor_vals()
                    if ot not in ('—', None):
                        out.append((k, lab, f'{ot}{temp_unit()}', C.ORANGE))
            else:
                v = cget(k)
                if v is not None:
                    unit = ' µg/m³' if k.startswith('pm') else ''
                    out.append((k, lab, f'{v:.0f}{unit}', _pf_val_col(k, v)))
        except Exception:
            pass
    return out


def _pf_weather():
    """(іконка, текст) поточної погоди з інтернету або None."""
    if db.get_setting('photo_wx', '1') != '1':
        return None
    try:
        ic = _inet_cur()
        if not ic:
            return None
        c, _d = ic
        t = wx.temp_convert(c['temp'], db.get_setting('temp_unit', 'c'))
        return wx.wmo_icon(c.get('code')), f'{t:.0f}{temp_unit()}'
    except Exception:
        return None


def _pf_alerts():
    """Попередження лише для показників поза нормою: [(текст, колір)], найгірші спершу."""
    if db.get_setting('photo_alerts', '1') != '1':
        return []
    uk = _uk()
    out = []
    advice = {'co2': ('провітріть', 'ventilate'), 'voc_index': ('провітріть', 'ventilate'),
              'nox_index': ('провітріть', 'ventilate'), 'pm2_5': ('пил у повітрі', 'dusty air'),
              'pm10': ('пил у повітрі', 'dusty air')}
    for k in ('co2', 'pm2_5', 'pm10', 'voc_index', 'nox_index'):
        v = cget(k)
        th = _ZONE_THRESHOLDS.get(k)
        if v is None or not th or v <= th[0]:
            continue
        red = v > th[1]
        unit = ' ppm' if k == 'co2' else (' µg/m³' if k.startswith('pm') else '')
        out.append((2 if red else 1, f'{_PF_LBL[k][0]} {v:.0f}{unit} — {advice[k][0 if uk else 1]}',
                    C.RED if red else C.YELLOW))
    h = cget('humidity')
    if h is not None and (h < 30 or h > 70):
        out.append((1, (f'Вологість {h:.0f}% — ' + ('сухо' if h < 30 else 'волого')) if uk
                    else f'Humidity {h:.0f}% — ' + ('dry' if h < 30 else 'humid'), C.YELLOW))
    t = cget('temperature')
    if t is not None and (t < 16 or t > 28):
        tv = temp_disp('temperature')
        out.append((1, (f'Вдома {tv:.1f}{temp_unit()} — ' + ('холодно' if t < 16 else 'жарко')) if uk
                    else f'Home {tv:.1f}{temp_unit()} — ' + ('cold' if t < 16 else 'hot'), C.YELLOW))
    out.sort(key=lambda x: -x[0])
    return [(txt, col) for _p, txt, col in out[:3]]


def _pf_pill(txt, col, cx, y):
    f = _wf(24, True)
    tw = f.size(txt)[0]
    r = pygame.Rect(0, 0, tw + 54, 44); r.midtop = (cx, y)
    sf = pygame.Surface(r.size, pygame.SRCALPHA)
    pygame.draw.rect(sf, (10, 12, 20, 200), sf.get_rect(), border_radius=22)
    screen.blit(sf, r.topleft)
    pygame.draw.rect(screen, col, r, 2, border_radius=22)
    pygame.draw.circle(screen, col, (r.left + 22, r.centery), 7)
    text_at(screen, txt, f, C.WHITE, r.left + 38, r.centery, 'ml')
    return r


_pf_info_v66 = _pf_info


def _pf_info(x0=40):
    mode = db.get_setting('photo_info', '1')
    shown = x0 > 60
    # годинник і дата — як було (v6.63), дані малюємо самі
    if mode == '2':
        _PF['force_mode'] = '1'     # стара функція малює лише годинник і дату
        try:
            _pf_info_v66(x0)
        finally:
            _PF['force_mode'] = None
    else:
        _pf_info_v66(x0)
    pos = _pf_pos()
    top = pos[0] == 't'
    right = pos[1] == 'r'
    # попередження — на протилежному (верх/низ) краї, по центру
    al = _pf_alerts()
    if al:
        cx = (max(x0 - 40, 0) + C.W) // 2 if shown else C.W // 2
        if top:
            y = C.H - 24 - 52 * len(al) - (84 if shown else 0)
        else:
            y = 140 if shown else 20
        for txt, col in al:
            _pf_pill(txt, col, cx, y); y += 52
    if mode != '2':
        return
    items = _pf_items()
    wxi = _pf_weather()
    if not items and not wxi:
        return
    lx, rx = x0, C.W - 40
    anchor_x = lx if right else rx            # дані — у протилежному куті
    al_side = 'l' if right else 'r'
    if top:
        base = (170 if shown else 44)
    else:
        base = C.H - 34 - (84 if shown else 0)
    layout = db.get_setting('photo_layout', 'big')
    small = [(k, lab, val, col) for k, lab, val, col in items]
    big = None
    if layout == 'big' and small:
        bi = next((i for i, it in enumerate(small) if it[0] == 'temperature'), 0)
        big = small.pop(bi)
    vf, lf, bf, sf = _wf(44, True), _wf(20), _wf(84, True), _wf(30, True)
    if layout != 'big':
        # один рядок (як раніше) + погода
        row = list(small)
        if wxi:
            row.append(('wx', 'Погода' if _uk() else 'Weather', wxi[1], C.TEXT))
        y = base if not top else base + 60
        x = anchor_x
        seq = row if al_side == 'l' else list(reversed(row))
        for k, lab, val, col in seq:
            if al_side == 'l':
                r = _pf_text(val, vf, col, x, y, 'bl')
                if k == 'wx':
                    GUI.wx_icon(screen, r.right + 36, r.centery, 36, wxi[0]); r.width += 64
                _pf_text(lab, lf, C.TEXT2, r.left, y - 52, 'bl')
                x = r.right + 34
            else:
                if k == 'wx':
                    GUI.wx_icon(screen, x - 26, y - 26, 36, wxi[0]); x -= 64
                r = _pf_text(val, vf, col, x, y, 'br')
                _pf_text(lab, lf, C.TEXT2, r.left, y - 52, 'bl')
                x = r.left - 34
        return
    # «велика температура»: великий рядок + дрібні значення під/над ним
    a = 'l' if al_side == 'l' else 'r'
    if top:
        y_big_top = base
        y_small = base + bf.get_height() + 6
    else:
        y_small = base
        y_big_top = base - sf.get_height() - 10 - bf.get_height()
    # великий рядок: температура + (погода справа від неї)
    if big or wxi:
        x = anchor_x
        parts = []
        if big:
            parts.append(('big', big))
        if wxi:
            parts.append(('wx', wxi))
        if a == 'r':
            parts = list(reversed(parts))
        for kind, it in parts:
            if kind == 'big':
                txt = it[2]
                r = _pf_text(txt, bf, it[3], x, y_big_top, 'tl' if a == 'l' else 'tr')
                _pf_text(it[1], lf, C.TEXT2, r.left + 4, r.top - 2, 'bl')
            else:
                wl = 'Надворі (інтернет)' if _uk() else 'Outside (web)'
                w = max(76 + _wf(44, True).size(it[1])[0], lf.size(wl)[0] + 8)
                bx = x if a == 'l' else x - w
                cy = y_big_top + bf.get_height() // 2 + 4
                GUI.wx_icon(screen, bx + 30, cy, 40, it[0])
                _pf_text(it[1], _wf(44, True), C.TEXT, bx + 76, cy, 'ml')
                _pf_text(wl, lf, C.TEXT2, bx + 4, y_big_top - 2, 'bl')
                r = pygame.Rect(bx, y_big_top, w, bf.get_height())
            x = (r.right + 40) if a == 'l' else (r.left - 40)
    # дрібні значення одним рядком
    if small:
        x = anchor_x
        seq = small if a == 'l' else list(reversed(small))
        for k, lab, val, col in seq:
            lab_r = None
            if a == 'l':
                lr = _pf_text(lab + ' ', lf, C.TEXT2, x, y_small if top else y_small, 'tl' if top else 'bl')
                r = _pf_text(val, sf, col, lr.right, lr.bottom, 'bl')
                x = r.right + 28
            else:
                r = _pf_text(val, sf, col, x, y_small + (sf.get_height() if top else 0), 'br')
                lr = _pf_text(lab + ' ', lf, C.TEXT2, r.left, r.bottom, 'br')
                x = lr.left - 28


# ── правила вписування: окремо для горизонтальних і вертикальних ──────────────
def _pf_rule_fit(w, h):
    port = h > w * 1.05
    return db.get_setting('photo_fit_port' if port else 'photo_fit_land', 'fit' if port else 'cover')


_pf_prepare_v66 = _pf_prepare


def _pf_prepare(path, fit):
    """'auto' → правило для орієнтації цього фото (photo_fit_land / photo_fit_port)."""
    if isinstance(fit, tuple) and fit[0] == 'auto':
        try:
            img = PF.load_upright(path)
            if fit[1]:
                img = PF.rotate_extra(img, fit[1])
            w, h = img.get_size()
            fit = (_pf_rule_fit(w, h),) + tuple(fit[1:])
        except Exception:
            pass
    return _pf_prepare_v66(path, fit)


_pf_fit_key_v66 = _pf_fit_key


def _pf_fit_key(name):
    # правила входять у ключ кешу — зміна в додатку одразу перемальовує
    return _pf_fit_key_v66(name) + (db.get_setting('photo_fit_land', 'cover'), db.get_setting('photo_fit_port', 'fit'))


_pf_prepare_v66b = _pf_prepare


def _pf_prepare(path, fit):
    if isinstance(fit, tuple) and len(fit) > 3:
        fit = fit[:3]
    return _pf_prepare_v66b(path, fit)


# ══════════════════════════════════════════════════════════════════════════════
#  v6.70 — QR для автопідключення телефона: додаток сканує, сам підключається по
#          BLE (MAC/назва), робить auth з PIN і забирає налаштування хмари.
#          Формат: airstation://pair?v=1&name=…&mac=…&pin=…&ip=…&id=…&host=…&port=…&tls=…&user=…&pass=…
# ══════════════════════════════════════════════════════════════════════════════
_PAIR = {'until': 0.0}
PAIR_SHOW_SEC = 120


def _lan_ips():
    try:
        import subprocess
        r = subprocess.run(['hostname', '-I'], capture_output=True, text=True, timeout=3, input='')
        ips = [x for x in r.stdout.split() if ':' not in x and not x.startswith('127.')]
        if ips:
            return ips[:3]
    except Exception:
        pass
    try:
        import socket
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(('10.255.255.255', 1))
        ip = s.getsockname()[0]; s.close()
        return [ip]
    except Exception:
        return []


def _pair_uri():
    from urllib.parse import urlencode
    try:
        import ble_diag
        mac = ble_diag.INFO.get('address', '') or ''
    except Exception:
        mac = ''
    q = [('v', '1'), ('name', db.get_setting('ble_name', '') or 'AirStation'), ('mac', mac),
         ('pin', db.get_setting('remote_pin', '')), ('ip', ','.join(_lan_ips()))]
    if db.get_setting('cloud_enabled', '0') == '1':
        try:
            import cloud_link
            did = cloud_link.device_id()
        except Exception:
            did = db.get_setting('cloud_device_id', '')
        q += [('id', did), ('host', db.get_setting('cloud_host', '')), ('port', db.get_setting('cloud_port', '8883')),
              ('tls', db.get_setting('cloud_tls', '1')), ('user', db.get_setting('cloud_user', '')),
              ('pass', db.get_setting('cloud_pass', ''))]
    return 'airstation://pair?' + urlencode(q)


def _pair_open():
    _PAIR['until'] = time.time() + PAIR_SHOW_SEC
    _menu_tab[0] = 'app'


def _pair_on():
    return time.time() < _PAIR['until']


_draw_menu_app_v70 = _draw_menu_app_v14


def _draw_menu_app_v14():
    uk = _uk()
    if not _pair_on():
        _draw_menu_app_v70()
        r = pygame.Rect(C.W - 420, C.H - 86, 390, 60)
        _menu_buttons_v14.append(('pair:open', r))
        fill_rect(screen, C.ACCENT_D, r, radius=12); stroke_rect(screen, C.ACCENT, r, 2, radius=12)
        lab = 'QR: підключити телефон' if uk else 'QR: connect phone'
        text_at(screen, lab, GUI.fit_font(lab, r.w - 20, 22, True, minsize=12), C.WHITE, r.centerx, r.centery, 'mc')
        return
    uri = _pair_uri()
    qr = _draw_qr(uri, 150, 160, 440)
    x = qr.right + 40
    text_at(screen, 'Підключити телефон' if uk else 'Connect phone', FNT_BIG, C.WHITE, x, 170, 'tl')
    lines = ([
        '1. Відкрийте додаток AirStation на телефоні.',
        '2. Натисніть «Сканувати QR станції».',
        '3. Наведіть камеру на цей код — далі все само:',
        '    Bluetooth, PIN і хмара налаштуються автоматично.',
        '4. Введіть email і пароль (новий email = новий акаунт).',
        '    Якщо станцією вже хтось керує — власник дозволить.',
    ] if uk else [
        '1. Open the AirStation app on your phone.',
        '2. Tap "Scan station QR".',
        '3. Point the camera at this code — Bluetooth, PIN',
        '    and cloud are set up automatically.',
        '4. Enter email and password (new email = new account).',
        '    If the station has an owner, they approve you.',
    ])
    yy = 226
    for ln in lines:
        text_at(screen, ln, FNT_SMALL, C.TEXT2, x, yy, 'tl'); yy += 34
    yy += 14
    left = int(_PAIR['until'] - time.time())
    text_at(screen, (f'Код сховається через {left} с — у ньому PIN і пароль хмари.' if uk else
                     f'Hidden in {left} s — it contains the PIN and cloud password.'), FNT_TINY, C.ORANGE, x, yy, 'tl')
    yy += 30
    ips = ', '.join(_lan_ips()) or '—'
    text_at(screen, f"BLE: {db.get_setting('ble_name', '') or 'AirStation'}   IP: {ips}", FNT_TINY, C.MUTED, x, yy, 'tl')
    r = pygame.Rect(C.W - 300, C.H - 86, 270, 60)
    _menu_buttons_v14.append(('pair:close', r))
    fill_rect(screen, C.PANEL2, r, radius=12); stroke_rect(screen, C.BORDER, r, 1, radius=12)
    text_at(screen, 'Сховати QR' if uk else 'Hide QR', FNT_SMALL, C.WHITE, r.centerx, r.centery, 'mc')


_draw_menu_basic_v70 = _draw_menu_basic


def _draw_menu_basic():
    _draw_menu_basic_v70()
    uk = _uk()
    r = pygame.Rect(C.W - 330, C.H - 60, 310, 50)
    _menu_buttons_v14.append(('pair:open', r))
    fill_rect(screen, C.ACCENT_D, r, radius=12); stroke_rect(screen, C.ACCENT, r, 2, radius=12)
    lab = 'QR: підключити телефон' if uk else 'QR: connect phone'
    text_at(screen, lab, GUI.fit_font(lab, r.w - 20, 20, True, minsize=12), C.WHITE, r.centerx, r.centery, 'mc')


_menu_hit_v70 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active']:
        for label, rect in list(_menu_buttons_v14):
            if label.startswith('pair:') and pygame.Rect(rect).collidepoint(pos):
                if label == 'pair:open':
                    _pair_open()
                else:
                    _PAIR['until'] = 0.0
                return
    _menu_hit_v70(pos, buttons)


_tick_display_v70 = _tick_display


def _tick_display(force=False):
    r = _tick_display_v70(force)
    if _PAIR['until']:
        sec = int(time.time())
        if sec != _PAIR.get('sec'):
            _PAIR['sec'] = sec
            r = True                       # оновити відлік / сховати QR, коли час вийшов
        if not _pair_on():
            _PAIR['until'] = 0.0
            r = True
    return r


# ══════════════════════════════════════════════════════════════════════════════
#  v6.73 — кадрування фото з додатка: meta.crop = {z, cx, cy} (photoframe.crop_rect).
#          Виріз 16:9 розтягується на весь екран; fit і align тоді не діють.
# ══════════════════════════════════════════════════════════════════════════════
_pf_fit_key_v73 = _pf_fit_key


def _pf_fit_key(name):
    c = _pf_meta(name).get('crop')
    return _pf_fit_key_v73(name) + ((c['z'], c['cx'], c['cy']) if c else None,)


_pf_prepare_v73 = _pf_prepare


def _pf_prepare(path, fit):
    if not (isinstance(fit, tuple) and len(fit) > 5 and fit[5] and PF is not None):
        return _pf_prepare_v73(path, fit[:5] if isinstance(fit, tuple) else fit)
    z, cx, cy = fit[5]
    img = PF.load_upright(path)
    if fit[1]:
        img = PF.rotate_extra(img, fit[1])
    try:
        img = img.convert()
    except Exception:
        pass
    w, h = img.get_size()
    x, y, cw, ch = PF.crop_rect(w, h, {'z': z, 'cx': cx, 'cy': cy}, C.W / C.H)
    part = img.subsurface((x, y, min(cw, w - x), min(ch, h - y)))
    return pygame.transform.smoothscale(part, (C.W, C.H))


# ══════════════════════════════════════════════════════════════════════════════
#  v6.74 — фоторамка: як показувати дані й попередження (налаштовується в меню).
#    photo_data_pos   auto|bl|br|tl|tr      — де дані сенсорів (auto = протилежний кут від годинника)
#    photo_layout     big|row|col|card      — стиль даних (+ стовпчик і панель)
#    photo_alert_style off|compact|full|stack|dots — вигляд попереджень (типово compact — в рядок)
#    photo_alert_pos  auto|tl|tc|tr|bl|bc|br — де попередження (auto = протилежний край, по центру)
#    Меню → вкладка «Фоторамка».
# ══════════════════════════════════════════════════════════════════════════════
_PF_DPOS = ('auto', 'bl', 'br', 'tl', 'tr')
_PF_APOS = ('auto', 'tl', 'tc', 'tr', 'bl', 'bc', 'br')


def _pf_set(key, default, allowed):
    v = db.get_setting(key, default)
    return v if v in allowed else default


def _pf_alert_style():
    if db.get_setting('photo_alerts', '1') != '1':
        return 'off'
    return _pf_set('photo_alert_style', 'compact', ('off', 'compact', 'full', 'stack', 'dots'))


def _pf_alerts3():
    """[(коротко, повністю, колір)]."""
    out = []
    old = db.get_setting('photo_alerts', '1')
    for txt, col in _pf_alerts() if old == '1' else []:
        out.append((txt.split(' — ')[0], txt, col))
    return out


def _pf_pill2(txt, col, x, y, f, a='l', bg=True):
    """Пілюля з кольоровою крапкою; x — лівий (a='l') чи правий (a='r') край. Повертає Rect."""
    tw, th = f.size(txt)
    hgt = th + 16
    r = pygame.Rect(0, 0, tw + hgt + 18, hgt)
    if a == 'l':
        r.topleft = (x, y)
    else:
        r.topright = (x, y)
    if bg:
        sf = pygame.Surface(r.size, pygame.SRCALPHA)
        pygame.draw.rect(sf, (10, 12, 20, 190), sf.get_rect(), border_radius=hgt // 2)
        screen.blit(sf, r.topleft)
        pygame.draw.rect(screen, col, r, 2, border_radius=hgt // 2)
        pygame.draw.circle(screen, col, (r.left + hgt // 2, r.centery), max(5, hgt // 6))
        text_at(screen, txt, f, C.WHITE, r.left + hgt - 2, r.centery, 'ml')
    else:
        pygame.draw.circle(screen, (0, 0, 0), (r.left + hgt // 2 + 1, r.centery + 1), max(6, hgt // 5))
        pygame.draw.circle(screen, col, (r.left + hgt // 2, r.centery), max(6, hgt // 5))
        _pf_text(txt, f, C.WHITE, r.left + hgt - 2, r.centery, 'ml')
    return r


def _pf_draw_alerts(x0, shown, clock_top):
    style = _pf_alert_style()
    if style == 'off':
        return
    al = _pf_alerts3()
    if not al:
        return
    pos = _pf_set('photo_alert_pos', 'auto', _PF_APOS)
    if pos == 'auto':
        pos = ('b' if clock_top else 't') + 'c'
    top = pos[0] == 't'
    left_lim = max(x0 - 40, 0) + 24 if shown else 24
    right_lim = C.W - 24
    y_top = 140 if shown else 20
    y_bot = C.H - 20 - (84 if shown else 0)
    if style == 'stack':
        f = _wf(24, True)
        items = [(full, col) for _s, full, col in al]
    else:
        f = _wf(22 if style != 'dots' else 24, True)
        items = [((full if style == 'full' else short), col) for short, full, col in al]
    bg = style != 'dots'
    hgt = f.get_height() + 16
    gap = 10
    widths = [f.size(t)[0] + hgt + 18 for t, _c in items]
    # розкласти по рядках (stack — кожне в окремому)
    rows, cur, cw = [], [], 0
    maxw = right_lim - left_lim
    for (t, c), w in zip(items, widths):
        if cur and (style == 'stack' or cw + gap + w > maxw):
            rows.append((cur, cw)); cur, cw = [], 0
        cur.append((t, c, w)); cw += (gap if cw else 0) + w
    if cur:
        rows.append((cur, cw))
    busy = [pygame.Rect(r).inflate(12, 12) for r in _PF.get('busy', [])]
    drawn = _PF.setdefault('busy', [])
    # рядки від краю всередину; кожен рядок обходить годинник і дані (не налазить)
    y = y_top if top else y_bot - hgt
    for row, rw in (rows if top else list(reversed(rows))):
        if pos[1] == 'l':
            x = left_lim
        elif pos[1] == 'r':
            x = right_lim - rw
        else:
            x = (left_lim + right_lim - rw) // 2
        for _ in range(12):
            rr = pygame.Rect(x, y, rw, hgt)
            hit = [b for b in busy if b.colliderect(rr)]
            if not hit:
                break
            y = (max(b.bottom for b in hit) + 4) if top else (min(b.top for b in hit) - 4 - hgt)
        for t, c, w in row:
            _pf_pill2(t, c, x, y, f, 'l', bg)
            x += w + gap
        busy.append(pygame.Rect(x - rw - gap, y, rw, hgt).inflate(0, 8))
        drawn.append(pygame.Rect(x - rw - gap, y, rw, hgt))
        y += (hgt + 8) if top else -(hgt + 8)


def _pf_draw_data_list(items, wxi, top, at_left, x0, shown, card):
    """Стовпчик «назва  значення» (col) або те саме на напівпрозорій панелі (card)."""
    uk = _uk()
    rows = [(lab, val, col, None) for _k, lab, val, col in items]
    if wxi:
        rows.append(('Надворі (інтернет)' if uk else 'Outside (web)', wxi[1], C.TEXT, wxi[0]))
    if not rows:
        return
    lf, vf = _wf(22), _wf(34, True)
    rh = vf.get_height() + 6
    lw = max(lf.size(r[0])[0] for r in rows)
    vw = max(vf.size(r[1])[0] + (50 if r[3] else 0) for r in rows)
    pad = 18 if card else 0
    W = lw + 24 + vw + 2 * pad
    H = rh * len(rows) + 2 * pad
    x = (x0 if at_left else C.W - 40 - W)
    y = ((170 if shown else 40) if top else C.H - 34 - (84 if shown else 0) - H)
    if card:
        sf = pygame.Surface((W, H), pygame.SRCALPHA)
        pygame.draw.rect(sf, (10, 12, 20, 170), sf.get_rect(), border_radius=18)
        screen.blit(sf, (x, y))
        pygame.draw.rect(screen, (255, 255, 255), (x, y, W, H), 1, border_radius=18)
    yy = y + pad
    for lab, val, col, icon in rows:
        cy = yy + rh // 2
        if card:
            text_at(screen, lab, lf, C.TEXT2, x + pad, cy, 'ml')
        else:
            _pf_text(lab, lf, C.TEXT2, x + pad, cy, 'ml')
        vx = x + W - pad
        r = (text_at(screen, val, vf, col, vx, cy, 'mr') if card else _pf_text(val, vf, col, vx, cy, 'mr'))
        if icon:
            GUI.wx_icon(screen, r.left - 26, cy, 32, icon)
        yy += rh


_pf_info_v74 = _pf_info


def _pf_info(x0=40):
    """Годинник — як було (v6.63); дані й попередження — за налаштуваннями v6.74."""
    mode = db.get_setting('photo_info', '1')
    shown = x0 > 60
    cpos = _pf_pos()
    g = globals()
    busy = []
    _ta = g['text_at']

    def _rec(*a, **k):
        r = _ta(*a, **k)
        try:
            busy.append(pygame.Rect(r))
        except Exception:
            pass
        return r
    g['text_at'] = _rec                        # запам'ятати, де вже є написи — попередження їх обійдуть
    _PF['force_mode'] = '1' if mode == '2' else None
    try:
        if db.get_setting('photo_clock', '1') != '0':   # v6.80: годинник можна сховати окремо
            _pf_info_v66(x0)                   # лише годинник і дата
    finally:
        _PF['force_mode'] = None
        g['text_at'] = _ta
    n_clock = len(busy)
    g['text_at'] = _rec
    try:
        _pf_info_v74_data(x0, mode, shown, cpos, g)
    finally:
        g['text_at'] = _ta
    _PF['busy'] = busy
    _pf_lp_union('pf_clock', busy[:n_clock])
    _pf_lp_union('pf_data', busy[n_clock:])
    n0 = len(busy)
    _pf_draw_alerts(x0, shown, cpos[0] == 't')
    _pf_lp_union('pf_alerts', busy[n0:])


def _pf_lp_union(eid, rects):
    """v6.80: область елемента для довгого затиску."""
    rects = [pygame.Rect(r) for r in rects if r and pygame.Rect(r).w > 0]
    if not rects:
        return
    u = rects[0].unionall(rects[1:]).inflate(24, 24)
    try:
        _lp_reg(eid, u)
    except Exception:
        pass


def _pf_info_v74_data(x0, mode, shown, cpos, g):
    if mode == '2':
        layout = db.get_setting('photo_layout', 'big')
        dpos = _pf_set('photo_data_pos', 'auto', _PF_DPOS)
        if dpos == 'auto':
            dpos = cpos[0] + ('l' if cpos[1] == 'r' else 'r')
        if layout in ('col', 'card'):
            _pf_draw_data_list(_pf_items(), _pf_weather(), dpos[0] == 't', dpos[1] == 'l', x0, shown,
                               layout == 'card')
        else:
            # big/row — старий код малює дані в куті, протилежному «годиннику»: підставляємо позицію
            fake = dpos[0] + ('l' if dpos[1] == 'r' else 'r')
            keep = (g['_pf_pos'], g['_pf_alerts'], g['_pf_info_v66'])
            g['_pf_pos'] = lambda: fake
            g['_pf_alerts'] = lambda: []
            g['_pf_info_v66'] = lambda *_a, **_k: None
            try:
                _pf_info_v74(x0)
            finally:
                g['_pf_pos'], g['_pf_alerts'], g['_pf_info_v66'] = keep


# ── Меню → «Фоторамка» ─────────────────────────────────────────────────────────
i18n._TR.setdefault('tab_photo', ('Фоторамка', 'Photo frame'))
if PF is not None and not any(k == 'photo' for k, _l in _ALL_TABS):
    _ALL_TABS.insert(1, ('photo', 'Фоторамка'))
    TABS[:] = _ALL_TABS
_SIMPLE_TABS = ('basic', 'photo', 'screens', 'power', 'wx', 'app', 'bt')


def _draw_menu_photo():
    uk = _uk()
    x, y = 150, 154
    full = 1100

    def card(cx, cy, cw, title, pairs, key, cur, prefix=None):
        _v12_card((cx, cy, cw, 104), title, C.PURPLE)
        _seg_toggle(cx + 18, cy + 48, cw - 28, 44, pairs, cur, prefix or ('set:' + key))

    card(x, y, 520, 'Поверх фото' if uk else 'Overlay',
         [('0', 'Нічого' if uk else 'None'), ('1', 'Годинник' if uk else 'Clock'),
          ('2', 'Годинник + дані' if uk else 'Clock + data')], 'photo_info', db.get_setting('photo_info', '1'))
    card(x + 540, y, full - 540, 'Годинник' if uk else 'Clock',
         [('tl', '↖'), ('tr', '↗'), ('bl', '↙'), ('br', '↘')], 'photo_info_pos', _pf_pos())
    y += 116
    card(x, y, 520, 'Дані сенсорів — де' if uk else 'Sensor data — where',
         [('auto', 'Авто' if uk else 'Auto'), ('tl', '↖'), ('tr', '↗'), ('bl', '↙'), ('br', '↘')],
         'photo_data_pos', _pf_set('photo_data_pos', 'auto', _PF_DPOS))
    card(x + 540, y, full - 540, 'Дані сенсорів — вигляд' if uk else 'Sensor data — style',
         [('big', 'Велика t°' if uk else 'Big t°'), ('row', 'Рядок' if uk else 'Row'),
          ('col', 'Стовпчик' if uk else 'Column'), ('card', 'Панель' if uk else 'Panel')],
         'photo_layout', db.get_setting('photo_layout', 'big'))
    y += 116
    # які датчики (кнопки-перемикачі) + погода
    _v12_card((x, y, full, 104), 'Що показувати' if uk else 'What to show', C.PURPLE)
    sel = _pf_sel_keys()
    keys = PF_SENSOR_KEYS + ['wx']
    bw = (full - 28) // len(keys)
    for i, k in enumerate(keys):
        on = (db.get_setting('photo_wx', '1') == '1') if k == 'wx' else (k in sel)
        lab = ('Погода' if uk else 'Weather') if k == 'wx' else _PF_LBL[k][0 if uk else 1]
        rect = pygame.Rect(x + 18 + i * bw, y + 48, bw - 8, 44)
        _menu_buttons_v14.append(('pfs:' + k, rect))
        fill_rect(screen, C.ACCENT_D if on else C.PANEL2, rect, radius=9)
        stroke_rect(screen, C.ACCENT if on else C.BORDER, rect, 2 if on else 1, radius=9)
        text_at(screen, lab, GUI.fit_font(lab, rect.w - 8, 20, False, minsize=11), C.WHITE if on else C.TEXT2,
                rect.centerx, rect.centery, 'mc')
    y += 116
    card(x, y, 600, 'Попередження (поза нормою)' if uk else 'Alerts (out of range)',
         [('off', 'Вимк' if uk else 'Off'), ('compact', 'Коротко' if uk else 'Short'),
          ('full', 'З порадою' if uk else 'With tip'), ('stack', 'Стовпчик' if uk else 'Stack'),
          ('dots', 'Крапки' if uk else 'Dots')], 'photo_alert_style', _pf_alert_style())
    card(x + 620, y, full - 620, 'Попередження — де' if uk else 'Alerts — where',
         [('auto', 'Авто' if uk else 'Auto'), ('tl', '↖'), ('tc', '↑'), ('tr', '↗'), ('bl', '↙'), ('bc', '↓'),
          ('br', '↘')], 'photo_alert_pos', _pf_set('photo_alert_pos', 'auto', _PF_APOS))


_draw_menu_v74 = draw_menu


def draw_menu():
    if _menu_tab[0] != 'photo':
        return _draw_menu_v74()
    upd = pygame.display.update
    pygame.display.update = lambda *a, **k: None
    try:
        _menu_tab[0] = 'basic'
        _draw_menu_v74()                      # шапка, вкладки, вміст «Основне» — зафарбуємо
        _menu_tab[0] = 'photo'
        fill_rect(screen, C.BG, pygame.Rect(140, 146, C.W - 140, C.H - 146))
        _menu_buttons_v14[:] = [b for b in _menu_buttons_v14
                                if not (b[0].startswith('set:') and pygame.Rect(b[1]).top >= 146)]
        vis = [t for t in _ALL_TABS if _menu_level() == 'advanced' or t[0] in _SIMPLE_TABS]
        _redraw_tabs(vis)
        _draw_menu_photo()
        if _menu_msg[0]:
            text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    finally:
        _menu_tab[0] = 'photo'
        pygame.display.update = upd
    upd()
    return _menu_buttons_v14


_menu_hit_v74 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active']:
        for label, rect in list(_menu_buttons_v14):
            if not pygame.Rect(rect).collidepoint(pos):
                continue
            if label.startswith('pfs:'):
                k = label[4:]
                if k == 'wx':
                    db.set_setting('photo_wx', '0' if db.get_setting('photo_wx', '1') == '1' else '1')
                else:
                    sel = _pf_sel_keys()
                    sel = [s for s in sel if s != k] if k in sel else sel + [k]
                    db.set_setting('photo_sensors', ','.join(sel))
                if db.get_setting('photo_info', '1') != '2':
                    db.set_setting('photo_info', '2')
                _menu_msg[0] = T('saved')
                return
            if label.startswith('set:photo_alert_style:'):
                v = label.split(':', 2)[2]
                db.set_setting('photo_alerts', '0' if v == 'off' else '1')
                if v != 'off':
                    db.set_setting('photo_alert_style', v)
                _menu_msg[0] = T('saved')
                return
            if label.startswith('set:photo_data_pos:') or label.startswith('set:photo_layout:'):
                if db.get_setting('photo_info', '1') != '2':
                    db.set_setting('photo_info', '2')
    _menu_hit_v74(pos, buttons)



# ══════════════════════════════════════════════════════════════════════════════
#  v6.76 — альбоми, категорії й спогади (photo_albums.py): рамка показує джерело
#  photo_src (усі / спогади дня / категорія / альбом / спогад). Особлива дата чи свято
#  сьогодні (або завтра) — крутиться його підбірка; теми інколи вставляються в показ.
#  Угорі по центру — тема й підпис фото («3 роки тому · 16 грудня 2023»).
# ══════════════════════════════════════════════════════════════════════════════
try:
    import photo_albums as PA
except Exception as _e:
    PA = None
    print('photo_albums:', _e)


def _pa_home():
    try:
        return float(db.get_setting('lat', '48.14')), float(db.get_setting('lon', '11.68'))
    except Exception:
        return None


def _pa_every():
    try:
        return max(0, min(200, int(db.get_setting('photo_theme_every', '20'))))
    except Exception:
        return 20


def _pf_refresh():
    """Список фото = плейлист джерела photo_src; перечитується, коли змінились фото, альбоми,
    джерело або настав новий день (спогади дня, свята)."""
    if PF is None:
        return
    if _PF['sig'] is None:
        PF.ensure_dir()
    src = db.get_setting('photo_src', 'all')
    occ = db.get_setting('photo_occasion', '1') == '1'
    sig = (PF.signature(), src, occ, _pa_every(), time.strftime('%Y-%m-%d'), PA.rev() if PA else 0, _uk())
    if sig == _PF['sig']:
        return
    _PF['sig'] = sig
    lst = None
    if PA is not None:
        try:
            PA._GEO['enabled'] = lambda: db.get_setting('photo_geo', '1') == '1'
            PA._GEO['lang'] = lambda: 'uk' if _uk() else 'en'
            lst, _caps, title = PA.playlist(src, _pa_home(), _uk(), occasion=occ, every=_pa_every())
            _PF['src_title'] = title
        except Exception as e:
            print('photo_albums: playlist', e)
            lst = None
    if lst is None:
        lst = PF.photos()
    _PF['list'] = lst
    cur = _PF['name'] or db.get_setting('photo_cur', '')
    _PF['idx'] = lst.index(cur) if cur in lst else (0 if lst else -1)
    if _PF['name'] not in lst:
        _PF['name'] = None


def _pa_caption(name):
    """(тема, опис, підпис фото) для поточного фото."""
    if PA is None or not name:
        return '', '', ''
    tp = PA.topic(name) or ('', '')
    cap = PA.caption(name)
    if not cap and db.get_setting('photo_caption', '1') == '1':
        try:
            cap = PA.date_caption(name, _uk())
        except Exception:
            cap = ''
    if cap and tp[0] and cap.startswith(tp[0]):
        cap = cap[len(tp[0]):].lstrip(' ·')
    return tp[0], tp[1], cap


def _pa_draw_caption():
    lst = _PF['list']
    if not lst or not (0 <= _PF['idx'] < len(lst)) or _PF.get('surf') is None:
        return
    title, desc, cap = _pa_caption(lst[_PF['idx']])
    lines = []
    if title:
        lines.append((title, GUI.fit_font(title, 760, 30, True, minsize=16), C.WHITE))
    if desc:
        lines.append((desc, GUI.fit_font(desc, 760, 21, False, minsize=13), (225, 225, 235)))
    if cap:
        lines.append((cap, GUI.fit_font(cap, 760, 20 if title else 22, False, minsize=12), (200, 210, 225)))
    if not lines:
        return
    w = max(f.size(t)[0] for t, f, _c in lines) + 44
    h = sum(f.get_height() for _t, f, _c in lines) + 16 + 4 * (len(lines) - 1)
    r = pygame.Rect((C.W - w) // 2, 16, w, h)
    sf = pygame.Surface(r.size, pygame.SRCALPHA)
    pygame.draw.rect(sf, (8, 12, 20, 150), sf.get_rect(), border_radius=16)
    screen.blit(sf, r.topleft)
    y = r.y + 8
    for t, f, col in lines:
        text_at(screen, t, f, col, r.centerx, y, 'tc')
        y += f.get_height() + 4
    try:
        _PF.setdefault('busy', []).append(r)
    except Exception:
        pass


_pf_info_v76 = _pf_info


def _pf_info(x0=40):
    _pf_info_v76(x0)
    if x0 <= 60:                     # панель керування сховано — показуємо тему й підпис
        try:
            _pa_draw_caption()
        except Exception as e:
            print('photo caption:', e)


def _pa_src_label():
    src = db.get_setting('photo_src', 'all')
    try:
        t = PA.src_title(src, _uk(), _pa_home()) if PA else src
    except Exception:
        t = src
    return ('Показ: ' if _uk() else 'Show: ') + t


_pf_controls_v76 = _pf_controls


def _pf_controls(left):
    _pf_controls_v76(left)
    if PA is None or not _PF['list']:
        return
    x = max(left, 0) + 20
    lab = _pa_src_label()
    _pf_btn('photo:src', (x, 140, min(420, max(240, GUI.fit_font(lab, 420, 22).size(lab)[0] + 40)), 52), lab,
            db.get_setting('photo_src', 'all') != 'all')
    title, desc, cap = _pa_caption(_PF['list'][_PF['idx']] if 0 <= _PF['idx'] < len(_PF['list']) else '')
    info = ' · '.join(x for x in (title, cap) if x)
    if info:
        _pf_text(info, GUI.fit_font(info, C.W - x - 460, 20, False, minsize=12), C.TEXT2, x + 440, 166, 'ml')


_photo_tap_v76 = _photo_tap


def _photo_tap(act):
    if act == 'photo:src' and PA is not None:
        _reveal_ui()
        try:
            opts = [s for s, _t in PA.sources(_uk(), _pa_home())]
        except Exception:
            opts = ['all', 'memories']
        cur = db.get_setting('photo_src', 'all')
        nxt = opts[(opts.index(cur) + 1) % len(opts)] if cur in opts else 'all'
        db.set_setting('photo_src', nxt)
        _PF['sig'] = None
        _PF['name'] = None
        _PF['shown_at'] = time.time()
        return
    return _photo_tap_v76(act)



# ══════════════════════════════════════════════════════════════════════════════
#  v6.77 — op photo_now для додатка: що зараз крутиться на рамці (джерело, поточне
#  фото, увесь список показу з підписами — з урахуванням особливих днів і вставок тем).
# ══════════════════════════════════════════════════════════════════════════════
def _hook_photo_now(limit=300):
    src = db.get_setting('photo_src', 'all')
    lst = list(_PF['list'])
    if not lst and PF is not None:            # рамку ще не показували — рахуємо так само, як вона
        try:
            if PA is not None:
                lst = PA.playlist(src, _pa_home(), _uk(), occasion=db.get_setting('photo_occasion', '1') == '1',
                                  every=_pa_every())[0]
            else:
                lst = PF.photos()
        except Exception:
            lst = PF.photos()
    idx = _PF['idx'] if 0 <= _PF['idx'] < len(lst) else (0 if lst else -1)
    cur = lst[idx] if idx >= 0 else ''
    items = []
    for i, n in enumerate(lst[:max(1, min(int(limit or 300), 1000))]):
        t, d, c = _pa_caption(n) if PA is not None else ('', '', '')
        hidden = bool(_pf_meta(n).get('hidden'))
        items.append({'name': n, 'caption': c, 'topic': t, 'desc': d, 'hidden': hidden})
    try:
        title = PA.src_title(src, _uk(), _pa_home()) if PA is not None else ''
    except Exception:
        title = ''
    left = max(0, _pf_sec() - int(time.time() - _PF['shown_at'])) if _PF['shown_at'] else _pf_sec()
    return {'source': src, 'title': _PF.get('src_title') or title, 'source_title': title,
            'current': cur, 'idx': idx, 'count': len(lst), 'list': items,
            'frame': _pf_on(), 'on_screen': _pf_active(), 'sec': _pf_sec(), 'next_in': left,
            'order': db.get_setting('photo_order', 'seq')}


HOOKS['photo_now'] = _hook_photo_now
if PA is not None:
    PA.MEM_PERIOD['days'] = lambda: db.get_setting('photo_mem_days', '1')



# ══════════════════════════════════════════════════════════════════════════════
#  v6.78 — «Показати на станції» з додатка для фото, якого немає в поточній підбірці
#  (спогади, особливий день, альбом): раніше рамка його ігнорувала. Тепер фото
#  вставляється в список показу після поточного і показується одразу.
# ══════════════════════════════════════════════════════════════════════════════
_pf_refresh_v77 = _pf_refresh


def _pf_extra_insert():
    ex = _PF.get('extra')
    if not ex:
        return
    if _PF.get('extra_src') != db.get_setting('photo_src', 'all') or PF is None or not PF.path_of(ex):
        _PF['extra'] = None
        return
    lst = _PF['list']
    if ex not in lst:
        i = _PF['idx'] + 1 if 0 <= _PF['idx'] < len(lst) else len(lst)
        lst.insert(i, ex)
    cur = _PF['name'] or db.get_setting('photo_cur', '')
    if cur == ex:
        _PF['idx'] = lst.index(ex)
        _PF['name'] = ex


def _pf_refresh():
    sig = _PF['sig']
    _pf_refresh_v77()
    if _PF['sig'] != sig:              # список перебудовано — повернути вставлене фото
        _pf_extra_insert()


_pf_show_v77 = _pf_show


def _pf_show(name=None):
    if name and PF is not None and PF.path_of(name) and name not in _PF['list']:
        _PF['extra'] = name
        _PF['extra_src'] = db.get_setting('photo_src', 'all')
        _pf_extra_insert()
    return _pf_show_v77(name)


HOOKS['photo_show'] = _pf_show



_pa_draw_caption_v77 = _pa_draw_caption


def _pa_draw_caption():
    """photo_caption=0 — жодних підписів на фото (ні теми, ні дати): менше всього на рамці."""
    if db.get_setting('photo_caption', '1') == '0':
        return
    _pa_draw_caption_v77()


# ══════════════════════════════════════════════════════════════════════════════
#  v6.80 — фоторамка: довгий затиск (1,5 с) на конкретному написі → налаштування
#          лише цього елемента: годинник, дані сенсорів, попередження, підпис (тема/дата/місце).
#          Нові ключі: photo_clock 1|0 (годинник окремо), photo_caption_pos tl|tc|tr|bl|bc|br (типово tc).
# ══════════════════════════════════════════════════════════════════════════════
_PF_CPOS = ('tl', 'tc', 'tr', 'bl', 'bc', 'br')


def _pa_draw_caption():
    """Як v6.76, але в обраному місці (photo_caption_pos) і не налазить на інші написи."""
    if db.get_setting('photo_caption', '1') == '0':
        return
    lst = _PF['list']
    if not lst or not (0 <= _PF['idx'] < len(lst)) or _PF.get('surf') is None:
        return
    title, desc, cap = _pa_caption(lst[_PF['idx']])
    lines = []
    if title:
        lines.append((title, GUI.fit_font(title, 760, 30, True, minsize=16), C.WHITE))
    if desc:
        lines.append((desc, GUI.fit_font(desc, 760, 21, False, minsize=13), (225, 225, 235)))
    if cap:
        lines.append((cap, GUI.fit_font(cap, 760, 20 if title else 22, False, minsize=12), (200, 210, 225)))
    if not lines:
        return
    pos = _pf_set('photo_caption_pos', 'tc', _PF_CPOS)
    w = max(f.size(t)[0] for t, f, _c in lines) + 44
    h = sum(f.get_height() for _t, f, _c in lines) + 16 + 4 * (len(lines) - 1)
    x = 24 if pos[1] == 'l' else (C.W - 24 - w if pos[1] == 'r' else (C.W - w) // 2)
    top = pos[0] == 't'
    y = 16 if top else C.H - 16 - h
    busy = [pygame.Rect(b).inflate(12, 12) for b in _PF.get('busy', [])]
    for _ in range(12):
        rr = pygame.Rect(x, y, w, h)
        hit = [b for b in busy if b.colliderect(rr)]
        if not hit:
            break
        y = (max(b.bottom for b in hit) + 4) if top else (min(b.top for b in hit) - 4 - h)
    r = pygame.Rect(x, y, w, h)
    sf = pygame.Surface(r.size, pygame.SRCALPHA)
    pygame.draw.rect(sf, (8, 12, 20, 150), sf.get_rect(), border_radius=16)
    screen.blit(sf, r.topleft)
    yy = r.y + 8
    for t, f, col in lines:
        text_at(screen, t, f, col, r.centerx, yy, 'tc')
        yy += f.get_height() + 4
    _PF.setdefault('busy', []).append(r)
    _pf_lp_union('pf_caption', [r])


def _pf_lp_rows(eid):
    """[(назва ряду, ключ, [(значення, підпис)], поточне)]; ключ 'm:photo_sensors' — кілька виборів."""
    uk = _uk()
    yes_no = [('1', 'Показувати' if uk else 'Show'), ('0', 'Сховати' if uk else 'Hide')]
    c4 = [('tl', '↖'), ('tr', '↗'), ('bl', '↙'), ('br', '↘')]
    if eid == 'pf_clock':
        return ('Годинник і дата' if uk else 'Clock and date', [
            ('Годинник' if uk else 'Clock', 'photo_clock', yes_no, db.get_setting('photo_clock', '1')),
            ('Де' if uk else 'Where', 'photo_info_pos', c4, _pf_pos()),
            ('Час' if uk else 'Time', 'photo_time_fmt', [('24', '14:05'), ('12', '2:05')],
             db.get_setting('photo_time_fmt', '24')),
            ('Дата' if uk else 'Date', 'photo_date_fmt',
             [('full', 'Середа, 16.12.2026' if uk else 'Wednesday, 16.12.2026'), ('short', 'Ср, 16.12' if uk else 'We, 16.12'),
              ('date', '16.12.2026'), ('off', 'Без дати' if uk else 'No date')], db.get_setting('photo_date_fmt', 'full')),
            ('Розмір' if uk else 'Size', 'photo_clock_size',
             [('s', 'Малий' if uk else 'Small'), ('m', 'Середній' if uk else 'Medium'), ('l', 'Великий' if uk else 'Large')],
             db.get_setting('photo_clock_size', 'm'))])
    if eid == 'pf_all':
        vis = []
        if db.get_setting('photo_clock', '1') != '0': vis.append('clock')
        if db.get_setting('photo_info', '1') == '2': vis.append('data')
        if _pf_alert_style() != 'off': vis.append('alerts')
        if db.get_setting('photo_caption', '1') != '0': vis.append('caption')
        return ('Фоторамка — усі написи' if uk else 'Photo frame — all elements', [
            ('Видно' if uk else 'Visible', 'm:pf_vis',
             [('clock', 'Годинник' if uk else 'Clock'), ('data', 'Дані' if uk else 'Data'),
              ('alerts', 'Попередження' if uk else 'Alerts'), ('caption', 'Підпис фото' if uk else 'Caption')], vis),
            ('Окремо' if uk else 'Edit', 'go',
             [('pf_clock', 'Годинник' if uk else 'Clock'), ('pf_data', 'Дані' if uk else 'Data'),
              ('pf_alerts', 'Попередження' if uk else 'Alerts'), ('pf_caption', 'Підпис' if uk else 'Caption')], ''),
            ('Усе' if uk else 'All', 'go',
             [('menu', 'Меню фоторамки' if uk else 'Frame menu'), ('reset', 'Скинути вигляд' if uk else 'Reset look')], '')])
    if eid == 'pf_data':
        info = db.get_setting('photo_info', '1')
        return ('Дані сенсорів' if uk else 'Sensor data', [
            ('Дані' if uk else 'Data', 'photo_info', [('2', 'Показувати' if uk else 'Show'), ('1', 'Сховати' if uk else 'Hide')],
             '2' if info == '2' else '1'),
            ('Де' if uk else 'Where', 'photo_data_pos', [('auto', 'Авто' if uk else 'Auto')] + c4,
             _pf_set('photo_data_pos', 'auto', _PF_DPOS)),
            ('Вигляд' if uk else 'Style', 'photo_layout',
             [('big', 'Велика t°' if uk else 'Big t°'), ('row', 'Рядок' if uk else 'Row'),
              ('col', 'Стовпчик' if uk else 'Column'), ('card', 'Панель' if uk else 'Panel')],
             db.get_setting('photo_layout', 'big')),
            ('Що' if uk else 'What', 'm:photo_sensors',
             [(k, _PF_LBL[k][0 if uk else 1]) for k in PF_SENSOR_KEYS] + [('wx', 'Погода' if uk else 'Weather')],
             _pf_sel_keys() + (['wx'] if db.get_setting('photo_wx', '1') == '1' else []))])
    if eid == 'pf_alerts':
        return ('Попередження' if uk else 'Alerts', [
            ('Вигляд' if uk else 'Style', 'photo_alert_style',
             [('off', 'Вимк' if uk else 'Off'), ('compact', 'Коротко' if uk else 'Short'),
              ('full', 'З порадою' if uk else 'With tip'), ('stack', 'Стовпчик' if uk else 'Stack'),
              ('dots', 'Крапки' if uk else 'Dots')], _pf_alert_style()),
            ('Де' if uk else 'Where', 'photo_alert_pos',
             [('auto', 'Авто' if uk else 'Auto'), ('tl', '↖'), ('tc', '↑'), ('tr', '↗'), ('bl', '↙'), ('bc', '↓'),
              ('br', '↘')], _pf_set('photo_alert_pos', 'auto', _PF_APOS))])
    if eid == 'pf_caption':
        return ('Підпис фото (тема, дата, місце)' if uk else 'Photo caption (topic, date, place)', [
            ('Підпис' if uk else 'Caption', 'photo_caption', yes_no, db.get_setting('photo_caption', '1')),
            ('Де' if uk else 'Where', 'photo_caption_pos',
             [('tl', '↖'), ('tc', '↑'), ('tr', '↗'), ('bl', '↙'), ('bc', '↓'), ('br', '↘')],
             _pf_set('photo_caption_pos', 'tc', _PF_CPOS))])
    return None


_pf_info_v80 = _pf_info


def _pf_info(x0=40):
    try:
        _lp_reg('pf_all', (0, 0, C.W, C.H))      # порожнє місце фото → загальне меню рамки
    except Exception:
        pass
    _pf_info_v80(x0)


_lp_draw_v80 = _lp_draw


def _lp_draw():
    eid = _LP['open']
    if not (eid or '').startswith('pf_'):
        return _lp_draw_v80()
    sp = _pf_lp_rows(eid)
    if not sp:
        _LP['open'] = None
        return
    uk = _uk()
    title, rows = sp
    ov = pygame.Surface((C.W, C.H), pygame.SRCALPHA)
    ov.fill((2, 5, 12, 170))
    screen.blit(ov, (0, 0))
    pw = 1040
    rh = 70
    multi_h = sum(rh * (((len(o) + 4) // 5) - 1) for _l, k, o, _c in rows if k.startswith('m:'))
    ph = 104 + rh * len(rows) + multi_h + 16
    px, py = (C.W - pw) // 2, max(10, (C.H - ph) // 2)
    panel = pygame.Rect(px, py, pw, ph)
    fill_rect(screen, C.PANEL, panel, radius=18)
    stroke_rect(screen, C.ACCENT, panel, 2, radius=18)
    btns = [('__panel__', panel)]
    text_at(screen, title, GUI.fit_font(title, pw - 260, 34, True, minsize=18), C.WHITE, px + 28, py + 20, 'tl')
    text_at(screen, 'налаштування цього напису' if uk else 'settings of this element', FNT_TINY, C.MUTED,
            px + 30, py + 64, 'tl')
    done = pygame.Rect(px + pw - 180, py + 20, 152, 50)
    fill_rect(screen, C.ACCENT_D, done, radius=12)
    stroke_rect(screen, C.ACCENT, done, 2, radius=12)
    text_at(screen, 'Готово' if uk else 'Done', FNT_SMALL, C.WHITE, done.centerx, done.centery, 'mc')
    btns.append(('__done__', done))
    yy = py + 100
    lw = 150
    for lab, key, opts, cur in rows:
        text_at(screen, lab, FNT_SMALL, C.TEXT2, px + 28, yy + 27, 'ml')
        multi = key.startswith('m:')
        if key == 'go':
            per = max(4, len(opts))
        else:
            per = 5 if multi else len(opts)
        bw = (pw - lw - 40) // per
        for i, (val, vl) in enumerate(opts):
            r = pygame.Rect(px + lw + (i % per) * bw, yy + (i // per) * rh, bw - 8, 54)
            sel = (val in cur) if multi else (val == cur and key != 'go')
            fill_rect(screen, C.ACCENT_D if sel else C.PANEL2, r, radius=10)
            stroke_rect(screen, C.ACCENT if sel else C.BORDER, r, 2 if sel else 1, radius=10)
            text_at(screen, vl, GUI.fit_font(vl, r.w - 12, 22, False, minsize=12), C.WHITE if sel else C.TEXT2,
                    r.centerx, r.centery, 'mc')
            btns.append(((key if (multi or key == 'go') else 's:' + key) + ':' + val, r))
        yy += rh * (((len(opts) + per - 1) // per))
    _LP['btns'] = btns


_lp_hit_v80 = _lp_hit


def _lp_hit(pos):
    for lab, r in _LP['btns']:
        if lab in ('__panel__', '__done__') or not r.collidepoint(pos):
            continue
        if lab.startswith('m:pf_vis:'):
            k = lab.split(':', 2)[2]
            if k == 'clock':
                db.set_setting('photo_clock', '0' if db.get_setting('photo_clock', '1') != '0' else '1')
            elif k == 'data':
                db.set_setting('photo_info', '1' if db.get_setting('photo_info', '1') == '2' else '2')
            elif k == 'alerts':
                db.set_setting('photo_alerts', '0' if _pf_alert_style() != 'off' else '1')
            elif k == 'caption':
                db.set_setting('photo_caption', '0' if db.get_setting('photo_caption', '1') != '0' else '1')
            return False
        if lab.startswith('go:'):
            k = lab[3:]
            if k.startswith('pf_'):
                _LP['open'] = k
                return False
            if k == 'reset':
                for kk, vv in (('photo_clock', '1'), ('photo_info', '2'), ('photo_info_pos', 'bl'),
                               ('photo_data_pos', 'auto'), ('photo_layout', 'big'), ('photo_alerts', '1'),
                               ('photo_alert_style', 'compact'), ('photo_alert_pos', 'auto'), ('photo_caption', '1'),
                               ('photo_caption_pos', 'tc'), ('photo_time_fmt', '24'), ('photo_date_fmt', 'full'),
                               ('photo_clock_size', 'm')):
                    db.set_setting(kk, vv)
                return False
            if k == 'menu':
                _lp_close()
                _PF['want_menu'] = True
                return True
        if lab.startswith('m:photo_sensors:'):
            k = lab.split(':', 2)[2]
            if k == 'wx':
                db.set_setting('photo_wx', '0' if db.get_setting('photo_wx', '1') == '1' else '1')
            else:
                sel = _pf_sel_keys()
                db.set_setting('photo_sensors', ','.join([s for s in sel if s != k] if k in sel else sel + [k]))
            return False
        if lab.startswith('s:photo_alert_style:'):
            v = lab.split(':', 2)[2]
            db.set_setting('photo_alerts', '0' if v == 'off' else '1')
            if v != 'off':
                db.set_setting('photo_alert_style', v)
            return False
        if lab.startswith('s:photo_data_pos:') or lab.startswith('s:photo_layout:'):
            db.set_setting('photo_info', '2')
        break
    return _lp_hit_v80(pos)


# ════════════════════════════════════════════════════════════════════════════
# v6.85: дистанційне керування дисплеєм мишкою (веб-панель / додаток)
# op touch {x, y, kind: tap|hold|swipe, x2?, y2?} — координати 0..1 від кадру
# screen_shot. Події йдуть у звичайну чергу pygame як дотик пальцем (FINGER*),
# тож працює все, що працює пальцем: меню, довгий затиск, свайпи.
# ════════════════════════════════════════════════════════════════════════════
def _hook_touch(x, y, kind='tap', x2=None, y2=None):
    fd = getattr(pygame, 'FINGERDOWN', None)
    fu = getattr(pygame, 'FINGERUP', None)
    fm = getattr(pygame, 'FINGERMOTION', None)
    if fd is None or fu is None:
        raise ValueError('touch_unsupported')
    x = min(max(float(x), 0.0), 1.0); y = min(max(float(y), 0.0), 1.0)
    if kind == 'swipe':
        x2 = min(max(float(x2 if x2 is not None else x), 0.0), 1.0)
        y2 = min(max(float(y2 if y2 is not None else y), 0.0), 1.0)
    else:
        x2, y2 = x, y
    hold = (LONG_PRESS_SEC + 0.3) if kind == 'hold' else (0.25 if kind == 'swipe' else 0.05)

    def ev(t, px, py):
        return pygame.event.Event(t, touch_id=-77, finger_id=0, x=px, y=py, dx=0.0, dy=0.0, pressure=1.0)

    def run():
        try:
            pygame.event.post(ev(fd, x, y))
            if kind == 'swipe' and fm is not None:
                for i in range(1, 6):
                    time.sleep(hold / 6)
                    pygame.event.post(ev(fm, x + (x2 - x) * i / 6, y + (y2 - y) * i / 6))
            else:
                time.sleep(hold)
            pygame.event.post(ev(fu, x2, y2))
        except Exception as e:
            print('touch', e)
    threading.Thread(target=run, daemon=True).start()
    return {'kind': kind, 'x': x, 'y': y, 'hold': hold}


HOOKS['touch'] = _hook_touch


# ══════════════════════════════════════════════════════════════════════════════
#  v6.87 — великий графік «стрілка» півкругом (180°): ширша шкала в широкій картці.
#          gauge_shape: auto (півкруг, коли картка широка) | semi | full (270°).
# ══════════════════════════════════════════════════════════════════════════════
def _gauge_shape(w, h):
    sh = db.get_setting('gauge_shape', 'auto')
    if sh == 'auto':
        return 'semi' if w > h * 1.5 else 'full'
    return sh if sh in ('semi', 'full') else 'full'


_v12_gauge_v87 = _v12_gauge


def _v12_gauge(rect, key='co2'):
    x, y, w, h = rect
    if _gauge_shape(w, h) != 'semi':
        return _v12_gauge_v87(rect, key)
    _lp_reg('graph', rect)
    _v12_card(rect, _graph_title(key), _GRAPH_META.get(key, (0, 0, C.BORDER))[2])
    val = _disp_value(key)
    ranges = _scan_ranges(key)
    lo, hi, step = _scan_scale(key, val, ranges)
    dig = _disp_dig(key)
    top = y + 44
    bottom = y + h - 18
    nr = len(ranges)
    out_k = 1.06 + 0.09 * nr                      # подвійна шкала назовні
    legend_w = 230
    R = int(max(50, min((bottom - top) / out_k, (w - legend_w - 40) / 2 / out_k)))
    cx = x + max(20 + int(R * out_k), (w - legend_w) // 2 + 10)
    cy = bottom
    GUI.scan_gauge(screen, cx, cy, R, val, lo, hi, zones=_scale_zones(key), unit=_disp_unit(key),
                   base_col=(56, 189, 248) if key == 'pressure' else (C.CYAN if key == 'temperature' else None),
                   text=_v12_fmt(val, dig), ranges=[(a, b, c) for a, b, c, _h in ranges], step=step, sweep=180)
    lx = cx + int(R * out_k) + 24
    lw = x + w - 16 - lx
    ly = y + 52
    if lw > 120:
        fsm = GUI.font(15, True)
        for a, b, col, hh in ranges:
            pygame.draw.rect(screen, col, (lx, ly + 4, 14, 14), border_radius=3)
            text_at(screen, _span_lbl(hh), FNT_TINY, C.MUTED, lx + 22, ly, 'tl')
            rd = dig + 1 if (b - a) < 10 * (10 ** -dig) else dig
            s_ = f'{_v12_fmt(a, rd)} – {_v12_fmt(b, rd)}'
            f = fsm if fsm.size(s_)[0] <= lw - 22 else GUI.fit_font(s_, lw - 22, 15, True, minsize=11)
            text_at(screen, s_, f, C.WHITE, lx + 22, ly + 22, 'tl')
            ly += 56
        if ranges:
            pygame.draw.circle(screen, (236, 72, 200), (lx + 7, ly + 11), 6)
            text_at(screen, 'зараз' if _uk() else 'now', FNT_TINY, C.MUTED, lx + 22, ly, 'tl')
            ly += 34
        tr, tc = _trend_short(key, dig if dig else 0) if key in HISTORY_KEYS_V46 else ('', C.MUTED)
        if tr and ly + 40 < y + h:
            text_at(screen, ('тренд 3 год' if _uk() else 'trend 3 h'), FNT_TINY, C.MUTED, lx, ly + 6, 'tl')
            text_at(screen, tr if tr != '→' else T('stable'), GUI.font(18, True), tc, lx, ly + 28, 'tl')
    st, sc = _metric_status(key, val)
    if st and st != '—':
        text_at(screen, st, FNT_SMALL, sc, x + w - 18, y + 10, 'tr')

# ══════════════════════════════════════════════════════════════════════════════
#  v6.89 — схема з'єднань «станція · сервер · телефон» (як у додатку й веб-панелі).
#  Трикутник: станція вгорі, телефон зліва, сервер справа. Живий зв'язок — зелена
#  лінія зі стрілками, нема — сіра пунктирна. Дані: remote_api.links()
#  (BLE і хмара станції + присутність телефонів на сервері, PROTOCOL §5.3).
#  Пігулка замінює значок BT у бічній панелі/шапці; тап → Меню → Bluetooth,
#  де картка «Хто з ким з'єднаний» з поясненнями.
# ══════════════════════════════════════════════════════════════════════════════
_LINK_OFF = (88, 100, 124)


def _links_now():
    try:
        import remote_api
        return remote_api.links()
    except Exception:
        return {'sp': 'off', 'sh': 'off', 'ph': 'unknown', 'phones': []}


def _dash_line(a, b, col, w=1, on=4, off=4):
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = max(1.0, math.hypot(dx, dy))
    t = 0.0
    while t < n:
        t2 = min(n, t + on)
        pygame.draw.line(screen, col, (a[0] + dx * t / n, a[1] + dy * t / n),
                         (a[0] + dx * t2 / n, a[1] + dy * t2 / n), w)
        t += on + off


def _link_arrow(a, b, live, s, w):
    """Лінія між вузлами a→b, укорочена на s з обох кінців; живий — стрілки на кінцях."""
    dx, dy = b[0] - a[0], b[1] - a[1]
    n = max(1.0, math.hypot(dx, dy)); ux, uy = dx / n, dy / n
    p1 = (a[0] + ux * s, a[1] + uy * s); p2 = (b[0] - ux * s, b[1] - uy * s)
    if not live:
        _dash_line(p1, p2, _LINK_OFF, 1, max(2, w + 1), max(2, w + 1))
        return
    pygame.draw.line(screen, C.GREEN, p1, p2, w)
    ah = 2 + w * 1.6
    for (px, py), (vx, vy) in ((p2, (ux, uy)), (p1, (-ux, -uy))):
        pygame.draw.polygon(screen, C.GREEN, [(px + vx * 1, py + vy * 1),
                                              (px - vx * ah - vy * ah * 0.6, py - vy * ah + vx * ah * 0.6),
                                              (px - vx * ah + vy * ah * 0.6, py - vy * ah - vx * ah * 0.6)])


def _node_glyph(kind, cx, cy, s, col):
    w = max(1, int(s / 6))
    if kind == 'station':           # екран на ніжці
        r = pygame.Rect(0, 0, int(s * 1.5), int(s * 1.0)); r.center = (cx, cy - s * 0.12)
        pygame.draw.rect(screen, col, r, w, border_radius=max(1, int(s / 6)))
        pygame.draw.line(screen, col, (cx, r.bottom), (cx, r.bottom + s * 0.25), w)
        pygame.draw.line(screen, col, (cx - s * 0.35, r.bottom + s * 0.3), (cx + s * 0.35, r.bottom + s * 0.3), w)
    elif kind == 'phone':
        r = pygame.Rect(0, 0, int(s * 0.8), int(s * 1.35)); r.center = (cx, cy)
        pygame.draw.rect(screen, col, r, w, border_radius=max(1, int(s / 5)))
        pygame.draw.line(screen, col, (cx - s * 0.12, r.bottom - w - s * 0.12), (cx + s * 0.12, r.bottom - w - s * 0.12), w)
    else:                           # хмара-сервер
        k = s / 10.0
        for ox, oy, rr in ((-3.2, 1.6, 3.2), (0.6, -1.0, 4.2), (4.0, 1.8, 2.9)):
            pygame.draw.circle(screen, col, (int(cx + ox * k), int(cy + oy * k)), max(2, int(rr * k)), w)
        pygame.draw.line(screen, col, (cx - 3.2 * k, cy + 4.8 * k), (cx + 4.0 * k, cy + 4.8 * k), w)


def _links_icon(rect, L=None, w=2):
    """Схема в прямокутнику rect. Повертає (вузли, L)."""
    L = L or _links_now()
    x, y, rw, rh = rect
    s = min(rh * 0.32, rw * 0.15)
    st = (x + rw / 2, y + s * 0.75 + 1)
    ph = (x + s * 0.65, y + rh - s * 0.75 - 1)
    sv = (x + rw - s * 0.75, y + rh - s * 0.75 - 1)
    _link_arrow(st, ph, L.get('sp') == 'on', s * 0.85, w)
    _link_arrow(st, sv, L.get('sh') == 'on', s * 0.85, w)
    _link_arrow(ph, sv, L.get('ph') == 'on', s * 0.85, w)
    phone_on = L.get('sp') == 'on' or L.get('ph') == 'on'
    _node_glyph('station', st[0], st[1], s, C.GREEN)
    _node_glyph('phone', ph[0], ph[1], s, C.GREEN if phone_on else _LINK_OFF)
    _node_glyph('server', sv[0], sv[1], s, C.GREEN if L.get('sh') == 'on' else _LINK_OFF)
    return {'station': st, 'phone': ph, 'server': sv}, L


def _bt_badge(x, y, right=False, reg=True):
    """v6.89: пігулка зі схемою з'єднань (замість «BT …»). Червона рамка — помилка BT."""
    _sh, _lo, col, st = _bt_state()
    r = pygame.Rect(0, 0, 96, 34)
    if right:
        r.midright = (x, y)
    else:
        r.midleft = (x, y)
    fill_rect(screen, C.SIDEBAR, r, radius=12)
    stroke_rect(screen, C.RED if st == 'error' else C.BORDER, r, 1, radius=12)
    _links_icon(r.inflate(-18, -6), w=1)
    if reg:
        MAIN_RECTS['__bt__'] = r.inflate(8, 10)
    return r


def _links_lines(L):
    uk = _uk()
    phones = L.get('phones') or []
    names = ', '.join(p.get('name') or '?' for p in phones[:3]) + (' …' if len(phones) > 3 else '')
    sp = L.get('sp') == 'on'; sh = L.get('sh') == 'on'; ph = L.get('ph')
    cloud = remote_api_status('cloud')
    out = [
        (('Телефон ⇄ станція: Bluetooth' if uk else 'Phone ⇄ station: Bluetooth') if sp else
         ('Bluetooth: телефон не підключений' if uk else 'Bluetooth: no phone'), C.GREEN if sp else C.MUTED),
        (('Станція ⇄ сервер: підключено' if uk else 'Station ⇄ server: connected') if sh else
         (('Сервер: вимкнено в налаштуваннях' if uk else 'Server: disabled') if cloud == 'off' else
          ('Сервер: немає зв\'язку' if uk else 'Server: no connection')), C.GREEN if sh else C.MUTED),
        ((('Телефон ⇄ сервер: ' if uk else 'Phone ⇄ server: ') + names) if ph == 'on' else
         (('Телефонів на сервері немає' if uk else 'No phones on the server') if ph == 'off' else
          ('Телефон ⇄ сервер: невідомо' if uk else 'Phone ⇄ server: unknown')), C.GREEN if ph == 'on' else C.MUTED),
    ]
    return out


def remote_api_status(k):
    try:
        import remote_api
        return remote_api.STATUS.get(k, '')
    except Exception:
        return ''


_draw_menu_bt_v88 = _draw_menu_bt_v14


def _draw_menu_bt_v14():
    """Картка «Журнал» праворуч унизу → «Хто з ким з'єднаний» (журнал лишився у файлі)."""
    _draw_menu_bt_v88()
    uk = _uk()
    x, y = 150, 156
    rx = x + 574; rw = 1100 - 574
    ly = y + 418; lh = y + 314 + 230 - ly
    _v12_card((rx, ly, rw, lh), 'Хто з ким з\'єднаний' if uk else 'Who is connected', C.GREEN)
    L = _links_now()
    _links_icon(pygame.Rect(rx + 14, ly + 40, 140, lh - 48), L, w=3)
    yy = ly + 46
    for t, c in _links_lines(L):
        text_at(screen, t, GUI.fit_font(t, rw - 186, 16, False, minsize=11), c, rx + 166, yy, 'tl')
        yy += 26



# ══════════════════════════════════════════════════════════════════════════════
#  v6.90 — кілька людей на станції: кнопка «Підключити телефон» на боковій панелі.
#          Тап → QR підключення (v6.70) на весь екран меню: людина сканує його в
#          додатку, входить email+паролем і отримує доступ (власник — одразу,
#          інші — після дозволу власника в додатку чи веб-панелі «Люди»).
# ══════════════════════════════════════════════════════════════════════════════
_sidebar_v90 = _sidebar


def _phone_icon(cx, cy, col):
    r = pygame.Rect(0, 0, 14, 22)
    r.center = (cx, cy)
    pygame.draw.rect(screen, col, r, 2, border_radius=3)
    pygame.draw.line(screen, col, (r.centerx - 2, r.bottom - 4), (r.centerx + 2, r.bottom - 4), 2)
    pygame.draw.line(screen, col, (r.right + 4, cy - 5), (r.right + 7, cy - 8), 2)
    pygame.draw.line(screen, col, (r.right + 4, cy + 1), (r.right + 9, cy + 1), 2)


def _sidebar(active_key):
    left = _sidebar_v90(active_key)
    try:
        exit_r = MAIN_RECTS.get('__exit__')
        top = 94 + 6 * 68 - 4                         # під останнім пунктом меню
        bottom = (exit_r.top if exit_r else C.H - 160) - 8
        h = min(52, bottom - top)
        if h >= 40:
            rect = pygame.Rect(14, top, left - 28, h)
            on = _pair_on()
            fill_rect(screen, C.ACCENT_D, rect, radius=12)
            stroke_rect(screen, C.ACCENT if not on else C.GREEN, rect, 1, radius=12)
            col = C.GREEN if on else C.BLUE
            _phone_icon(40, rect.centery, col)
            l1, l2 = ('Підключити', 'телефон (QR)') if _uk() else ('Connect', 'phone (QR)')
            f = GUI.font(19, False)
            text_at(screen, l1, f, C.WHITE, 72, rect.centery - 11, 'ml')
            text_at(screen, l2, f, C.TEXT2, 72, rect.centery + 11, 'ml')
            MAIN_RECTS['__pair__'] = rect
    except Exception as e:
        print('sidebar pair:', e)
    return left


# ══════════════════════════════════════════════════════════════════════════════
#  Меню → «Датчик»: прив'язка зовнішнього BLE-датчика (AirSensor / BTHome).
#  «Шукати» → станція слухає ефір 30 с і показує знайдені датчики; тап по датчику
#  → «Прив'язати» (ext_mac), дані йдуть у картку «Надворі». ext_sensor.py, PROTOCOL.md §7.
# ══════════════════════════════════════════════════════════════════════════════
i18n._TR.setdefault('tab_ext', ('Датчик', 'Sensor'))
if not any(k == 'ext' for k, _l in _ALL_TABS):
    _ALL_TABS.insert(max(0, len(_ALL_TABS) - 1), ('ext', 'Датчик'))
    TABS[:] = _ALL_TABS
_SIMPLE_TABS = tuple(_SIMPLE_TABS) + ('ext',)
_ext_ui = {'until': 0.0, 'err': ''}


def _ext_mod():
    try:
        import ext_sensor
        return ext_sensor
    except Exception as e:
        _ext_ui['err'] = str(e)[:80]
        return None


def _ext_scan_start():
    m = _ext_mod()
    if not m:
        return
    m.scan(30)
    _ext_ui['until'] = time.time() + 30

    def _tick():                       # перемальовувати список, поки йде пошук
        while time.time() < _ext_ui['until'] + 1:
            _wake_main()
            time.sleep(2)
    threading.Thread(target=_tick, name='ext_ui', daemon=True).start()


def _ext_vals_line(v):
    uk = _uk()
    out = []
    if v.get('temperature') is not None:
        out.append(f"{v['temperature']:.1f}°")
    if v.get('humidity') is not None:
        out.append(f"{v['humidity']:.0f}%")
    if v.get('pressure') is not None:
        out.append(f"{v['pressure']:.0f} hPa")
    if v.get('battery') is not None:
        out.append((f"бат. {int(v['battery'])}%" if uk else f"batt {int(v['battery'])}%"))
    if v.get('battery_low') == 1:
        out.append('розряджена!' if uk else 'low!')
    return '  '.join(out)


def _rssi_level(rssi):
    """0..4 поділки сигналу BLE (дБм)."""
    if rssi is None:
        return 0
    return 4 if rssi >= -60 else 3 if rssi >= -70 else 2 if rssi >= -80 else 1 if rssi >= -90 else 0


def _rssi_bars(x, y, rssi, stale=False):
    """Чотири стовпчики сигналу + дБм під ними (x, y — лівий верхній кут, ~64×50)."""
    lv = 0 if stale else _rssi_level(rssi)
    col = (C.GREEN if lv >= 3 else C.YELLOW if lv == 2 else C.ORANGE if lv == 1 else C.RED) \
        if hasattr(C, 'YELLOW') else (C.GREEN if lv >= 3 else C.ORANGE)
    for i in range(4):
        h = 8 + i * 7
        r = pygame.Rect(x + i * 11, y + 29 - h, 8, h)
        fill_rect(screen, col if i < lv else C.BORDER, r, radius=2)
    t = '—' if rssi is None or stale else f'{rssi} dBm'
    text_at(screen, t, GUI.fit_font(t, 64, 13, False, minsize=9), C.TEXT2, x + 20, y + 42, 'mc')


def _ext_row(rect, title, sub, fill, border, bw=1, reserve=420, rssi=None, stale=False, sub_color=None):
    fill_rect(screen, fill, rect, radius=10)
    stroke_rect(screen, border, rect, bw, radius=10)
    if rssi is not None or stale:
        reserve += 80
        _rssi_bars(rect.right - reserve + 14, rect.y + 6, rssi, stale)
    text_at(screen, title, GUI.fit_font(title, rect.w - reserve, 20, True, minsize=11), C.WHITE, rect.x + 16, rect.y + 8, 'tl')
    text_at(screen, sub, GUI.fit_font(sub, rect.w - reserve, 16, False, minsize=10), sub_color or C.TEXT2,
            rect.x + 16, rect.y + 36, 'tl')


# ── v7.01: зв'язок з міткою і її призначення ────────────────────────────────────────────────
_KIND_UK = {'room': ('у кімнаті', 'in a room'), 'outdoor': ('надворі', 'outdoor'),
            'carry': ('брелок, з собою', 'carried keyfob')}
_KIND_ORDER = {'outdoor': 0, 'room': 1, 'carry': 2}


def _ago_s(sec, uk):
    sec = int(sec or 0)
    if sec < 90:
        return f'{sec} с' if uk else f'{sec} s'
    if sec < 3600:
        return f'{sec // 60} хв' if uk else f'{sec // 60} min'
    if sec < 86400:
        return f'{sec // 3600} год' if uk else f'{sec // 3600} h'
    return f'{sec // 86400} дн' if uk else f'{sec // 86400} d'


def _room_label(d, uk):
    if d.get('room'):
        return d['room']
    k = d.get('kind')
    if k == 'outdoor':
        return 'Надворі' if uk else 'Outdoor'
    if k == 'carry':
        return 'З собою' if uk else 'Carried'
    return 'Без кімнати' if uk else 'No room'


def _link_status(d, uk):
    """(текст, колір) стану зв'язку станції з міткою; текст порожній, коли все гаразд."""
    ln, age = d.get('link'), d.get('age')
    yel = getattr(C, 'YELLOW', C.ORANGE)
    if ln == 'none':
        return ('ще не чула' if uk else 'not heard yet'), C.MUTED
    if ln == 'lost':
        if d.get('kind') == 'carry':
            return (f'не поруч · {_ago_s(age, uk)} тому' if uk else f'away · {_ago_s(age, uk)} ago'), C.MUTED
        return (f'немає зв\'язку {_ago_s(age, uk)}' if uk else f'no link {_ago_s(age, uk)}'), C.ORANGE
    if ln == 'gaps':
        return (f'пропуски: {d.get("miss")} пак.' if uk else f'gaps: {d.get("miss")} pkts'), yel
    return '', C.TEXT2


def _ext_sort_key(d):
    return (_KIND_ORDER.get(d.get('kind'), 1), (d.get('room') or '\uffff').lower(), (d.get('name') or '').lower())


def _ext_link_now():
    """(link, age, kind) мітки, яку зараз показує картка «Надворі», або None."""
    m = _ext_mod()
    if not m or db.get_setting('outdoor_src', 'ble') != 'ble':
        return None
    v = _tag_view()
    if v:
        mac = v[0].get('_mac', '')
    elif _outdoor_live():
        mac = (db.get_setting('ext_mac', '') or '').upper()
    else:
        return None
    if not mac:
        return None
    try:
        ln = m.link(mac)
        return ln['link'], ln['age'], m.meta(mac)['kind'], ln.get('miss')
    except Exception:
        return None


_EXT_LOG_STEPS = (0, 5, 10, 15, 30, 60, 120, 240)


def _ext_wake_until(jid):
    """Перемальовувати меню, поки мітка записує налаштування (щоб «…» зникло саме)."""
    m = _ext_mod()
    for _ in range(80):
        time.sleep(1.5)
        _wake_main()
        if not m or m.job(jid).get('state') in ('done', 'error', 'unknown'):
            _wake_main()
            return


def _ext_log_label(m, d, uk):
    """Кнопка періоду журналу мітки: поточне значення або те, що зараз записується."""
    p = _ext_ui.setdefault('logset', {}).get(d['mac'])
    if p:
        j = m.job(p[1]) if m else {'state': 'error'}
        if j.get('state') in ('done', 'error', 'unknown'):
            _ext_ui['logset'].pop(d['mac'], None)
            _menu_msg[0] = T('saved') if j.get('state') == 'done' else \
                ('Мітка не відповіла' if uk else 'Tag did not answer')
        else:
            v = p[0]
            return (f'Журнал: {v} хв…' if v else 'Журнал: вимк.…') if uk else (f'Log: {v} min…' if v else 'Log: off…')
    v = (d.get('cfg') or {}).get('log_period_min')
    if v is None:
        return 'Журнал: ?' if uk else 'Log: ?'
    return (f'Журнал: {v} хв' if v else 'Журнал: вимк.') if uk else (f'Log: {v} min' if v else 'Log: off')


def _draw_menu_ext():
    uk = _uk()
    x, y, full = 150, 154, 1100
    m = _ext_mod()
    lst = m.summary() if m else []
    rh = 60
    # ── прив'язані датчики
    hb = 52 + max(1, len(lst)) * (rh + 6) + 4
    title = (f"Прив'язані датчики: {len(lst)}" if uk else f'Bound sensors: {len(lst)}')
    _v12_card((x, y, full, hb), title, C.GREEN if lst else C.BORDER)
    yy = y + 48
    if not lst:
        text_at(screen, 'Немає. Натисніть «Шукати» і виберіть датчик.' if uk else
                'None. Press Search and pick a sensor.', FNT_SMALL, C.MUTED, x + 22, yy + 14, 'tl')
    for d in lst:
        rect = pygame.Rect(x + 16, yy, full - 32, rh)
        v = d.get('vals') or {}
        t1 = ' · '.join(t for t in (d.get('name') or ('датчик' if uk else 'sensor'), d.get('sensor') or '', d['mac']) if t)
        age = d.get('age')
        live = age is not None and age < 600
        sub = _ext_vals_line(v) if live else ('немає даних' if uk else 'no data')
        c = d.get('cfg') or {}
        if c:
            sub += (f"   · вимір кожні {c.get('meas_period_s')} с" if uk else f"   · every {c.get('meas_period_s')} s")
        has_log = bool(d.get('log')) or str(d.get('fw') or '0') >= '1.3'
        _ext_row(rect, t1, sub, C.ACCENT_D if d.get('outdoor') else C.PANEL2,
                 C.GREEN if d.get('outdoor') else C.BORDER, 2 if d.get('outdoor') else 1,
                 reserve=620 if has_log else 420, rssi=d.get('rssi'), stale=not live)
        if has_log:      # журнал (логер) мітки: натискання — наступний період, запис у мітку
            _v14_button('ext:log:' + d['mac'], (rect.right - 584, rect.y + 8, 190, rh - 16), C.PURPLE
                        if hasattr(C, 'PURPLE') else C.CYAN, _ext_log_label(m, d, uk))
        if d.get('outdoor'):
            text_at(screen, 'Надворі' if uk else 'Outdoor', FNT_SMALL, C.GREEN, rect.right - 300, rect.centery, 'mc')
        else:
            _v14_button('ext:main:' + d['mac'], (rect.right - 380, rect.y + 8, 160, rh - 16), C.CYAN,
                        '→ Надворі' if uk else '→ Outdoor')
        _v14_button('ext:unbind:' + d['mac'], (rect.right - 196, rect.y + 8, 180, rh - 16), C.ORANGE,
                    'Відв\'язати' if uk else 'Unbind')
        yy += rh + 6
    # ── пошук
    y += hb + 14
    scanning = time.time() < _ext_ui['until']
    _v12_card((x, y, full, C.H - y - 40), 'Знайдені поруч' if uk else 'Found nearby', C.CYAN)
    _v14_button('ext:scan', (x + full - 190, y + 8, 170, 40), C.CYAN,
                ('Шукаю…' if uk else 'Searching…') if scanning else ('Шукати' if uk else 'Search'))
    if not m:
        text_at(screen, _ext_ui['err'] or 'ext_sensor', FNT_SMALL, C.RED, x + 22, y + 56, 'tl')
        return
    now = time.time()
    have = {d['mac'] for d in lst}
    rows = [(k, e) for k, e in list(m.SEEN.items()) if now - e.get('ts', 0) < 300 and k not in have]
    rows.sort(key=lambda r: (not r[1].get('airsensor'), -(r[1].get('rssi') or -200)))
    if not rows:
        msg = ('Шукаю датчики…' if scanning else 'Нових датчиків поруч не видно. Натисніть «Шукати».') if uk else \
            ('Searching…' if scanning else 'No new sensors nearby. Press Search.')
        text_at(screen, msg, FNT_SMALL, C.MUTED, x + 22, y + 60, 'tl')
    yy = y + 54
    for k, e in rows[:max(0, (C.H - 40 - yy) // (rh + 6))]:
        rect = pygame.Rect(x + 16, yy, full - 32, rh)
        v = e.get('vals') or {}
        t1 = ' · '.join(t for t in (e.get('name') or ('датчик' if uk else 'sensor'), v.get('sensor') or '', k) if t)
        t2 = _ext_vals_line(v)
        _ext_row(rect, t1, t2, C.PANEL2, C.BORDER, rssi=e.get('rssi'))
        _v14_button('ext:bind:' + k, (rect.right - 196, rect.y + 8, 180, rh - 16), C.GREEN,
                    'Прив\'язати' if uk else 'Bind')
        yy += rh + 6


_draw_menu_v95 = draw_menu


def draw_menu():
    if _menu_tab[0] != 'ext':
        return _draw_menu_v95()
    upd = pygame.display.update
    pygame.display.update = lambda *a, **k: None
    try:
        _menu_tab[0] = 'basic'
        _draw_menu_v95()                      # шапка й вкладки; вміст «Основне» зафарбуємо
        _menu_tab[0] = 'ext'
        fill_rect(screen, C.BG, pygame.Rect(140, 146, C.W - 140, C.H - 146))
        _menu_buttons_v14[:] = [b for b in _menu_buttons_v14 if pygame.Rect(b[1]).top < 146]
        vis = [t for t in _ALL_TABS if _menu_level() == 'advanced' or t[0] in _SIMPLE_TABS]
        _redraw_tabs(vis)
        _draw_menu_ext()
        if _menu_msg[0]:
            text_at(screen, _menu_msg[0], FNT_SMALL, C.YELLOW, 150, C.H - 8, 'bl')
    finally:
        _menu_tab[0] = 'ext'
        pygame.display.update = upd
    upd()
    return _menu_buttons_v14


_menu_hit_v95 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active'] and _menu_tab[0] == 'ext':
        for label, rect in list(_menu_buttons_v14):
            if not pygame.Rect(rect).collidepoint(pos):
                continue
            if label == 'ext:scan':
                _ext_scan_start(); return
            m = _ext_mod()
            if m and label.startswith('ext:bind:'):
                was = m._ext_mac()
                m.bind(label[9:])
                if not was:
                    db.set_setting('outdoor_src', 'ble'); _outdoor.clear()
                _menu_msg[0] = T('saved'); return
            if m and label.startswith('ext:main:'):
                m.bind(label[9:], outdoor=True)
                db.set_setting('outdoor_src', 'ble'); _outdoor.clear()
                _menu_msg[0] = T('saved'); return
            if m and label.startswith('ext:log:'):
                mac = label[8:]
                d = next((x for x in m.summary() if x['mac'] == mac), {})
                cur = (d.get('cfg') or {}).get('log_period_min')
                pend = _ext_ui.setdefault('logset', {}).get(mac)
                if pend:
                    cur = pend[0]
                nxt = _EXT_LOG_STEPS[(_EXT_LOG_STEPS.index(cur) + 1) % len(_EXT_LOG_STEPS)] \
                    if cur in _EXT_LOG_STEPS else 10
                try:
                    jid = m.request('write', mac, cfg={'log_period_min': nxt})
                    _ext_ui['logset'][mac] = (nxt, jid)
                    threading.Thread(target=_ext_wake_until, args=(jid,), daemon=True).start()
                    _menu_msg[0] = ('Записую в мітку…' if _uk() else 'Writing to the tag…')
                except Exception as e:
                    _menu_msg[0] = str(e)
                return
            if m and label.startswith('ext:unbind:'):
                if m._ext_mac() == label[11:]:
                    _outdoor.clear()
                m.unbind(label[11:])
                _menu_msg[0] = T('saved'); return
    _menu_hit_v95(pos, buttons)



# ── v6.98: кілька міток у картці «Надворі» — по черзі або одна вибрана ───────────
# tag_show: outdoor (як раніше: мітка «Надворі»), rotate (усі мітки зі свіжими даними по черзі
# кожні tag_rotate_s с), або MAC однієї мітки. Стан для сервера/додатка (state.outdoor) не змінюється.
_TAG_SHOW_OPTS = ('outdoor', 'rotate')


def _tag_view():
    """(дані мітки як _outdoor, заголовок, позиція, кількість) або None — звичайна картка «Надворі»."""
    mode = db.get_setting('tag_show', 'outdoor') or 'outdoor'
    if mode == 'outdoor':
        return None
    m = _ext_mod()
    tags = m.live_tags() if m else []
    if not tags:
        return None
    if mode == 'rotate':
        try:
            per = max(3, int(db.get_setting('tag_rotate_s', '8') or 8))
        except ValueError:
            per = 8
        i = int(time.time() // per) % len(tags)
    else:
        i = next((k for k, t in enumerate(tags) if t['mac'] == mode.upper()), None)
        if i is None:
            return None
    t = tags[i]
    d = dict(t['vals'])
    d['ts'] = t['ts']
    d['_mac'] = t['mac']
    uk = _uk()
    nm = t['title'] or ('' if t['outdoor'] else t.get('room')) or (('Мітка ' if uk else 'Tag ') + t['mac'].replace(':', '')[-4:])
    title = (('Надворі · ' if uk else 'Outdoor · ') + nm) if t['outdoor'] else nm
    return d, title, i, len(tags)


def _view_vals(d):
    t = d.get('temperature'); hmd = d.get('humidity')
    t = wx.temp_convert(t, db.get_setting('temp_unit', 'c')) if t is not None else None
    return (_v12_fmt(t, 1) if t is not None else '—'), (_v12_fmt(hmd, 0) if hmd is not None else '—')


_outdoor_block_v98 = _outdoor_block


def _outdoor_block(x, y, cw, hh, big=56):
    v = _tag_view()
    if not v or db.get_setting('outdoor_src', 'ble') != 'ble':
        return _outdoor_block_v98(x, y, cw, hh, big)
    d, title, i, n = v
    _v12_card((x, y, cw, hh), title, C.GREEN)
    if n > 1:                                   # крапки: котра мітка з кількох
        for k in range(n):
            pygame.draw.circle(screen, C.GREEN if k == i else C.MUTED, (x + cw - 28 - (n - 1 - k) * 16, y + 25),
                               6 if k == i else 4)
    else:
        pygame.draw.circle(screen, C.GREEN, (x + cw - 28, y + 25), 6)
    cy = y + 48 + (hh - 48) // 2
    tt, hv = _view_vals(d)
    _ic_thermo(x + 40, cy, C.CYAN)
    GUI.draw_num_unit(screen, tt, temp_unit(), x + 70, cy - _wf(big, True).get_height() // 2 - 4, big, 22,
                      C.GREEN, C.TEXT2, int(cw * 0.50) - 80)
    hx = x + int(cw * 0.52)
    if d.get('humidity') is not None:
        _ic_drop(hx + 16, y + 74, C.BLUE)
        GUI.draw_num_unit(screen, hv, '%', hx + 44, y + 52, max(28, big - 18), 19, C.WHITE, C.TEXT2,
                          cw - (hx - x) - 60)
    elif d.get('pressure') is not None:
        GUI.draw_num_unit(screen, f"{d['pressure']:.0f}", 'hPa', hx + 10, y + 56, max(24, big - 24), 17,
                          C.WHITE, C.TEXT2, cw - (hx - x) - 30)
    age = int((time.time() - d.get('ts', 0)) // 60)
    uk = _uk()
    bits = [('щойно' if age < 1 else f'{age} хв тому') if uk else ('just now' if age < 1 else f'{age} min ago')]
    if d.get('battery') is not None:
        bits.append(f"🔋{int(d['battery'])}%" if GUI.has_glyph('🔋') else f"бат. {int(d['battery'])}%")
    if d.get('sensor'):
        bits.insert(0, str(d['sensor']))
    _t(' · '.join(bits), FNT_TINY, C.RED if d.get('battery_low') == 1 else C.MUTED, x + cw - 20, y + hh - 14, 'br')


_grid_data_v98 = _grid_data


def _grid_data():
    d = _grid_data_v98()
    v = _tag_view()
    if v and db.get_setting('outdoor_src', 'ble') == 'ble':
        tt, hv = _view_vals(v[0])
        d['out_temp'], d['out_hum'], d['out_live'] = tt, (hv if hv != '—' else None), True
        d['out_title'] = v[1] + (f'  {v[2] + 1}/{v[3]}' if v[3] > 1 else '')
        d.pop('out_src', None)
    return d


def _tag_rot_loop():
    """По черзі: будимо головний цикл, коли настає час наступної мітки."""
    last = None
    while True:
        time.sleep(1.0)
        try:
            if db.get_setting('tag_show', 'outdoor') != 'rotate':
                last = None
                continue
            per = max(3, int(db.get_setting('tag_rotate_s', '8') or 8))
            k = int(time.time() // per)
            if k != last:
                last = k
                _wake_main()
        except Exception:
            pass


threading.Thread(target=_tag_rot_loop, name='tag_rotate', daemon=True).start()


def _tag_show_label(m, lst, uk):
    mode = db.get_setting('tag_show', 'outdoor') or 'outdoor'
    if mode == 'outdoor':
        return 'Показ: Надворі' if uk else 'Show: Outdoor'
    if mode == 'rotate':
        return 'Показ: по черзі' if uk else 'Show: rotate'
    d = next((x for x in lst if x['mac'] == mode), None)
    nm = (d or {}).get('label') or (d or {}).get('name') or mode.replace(':', '')[-4:]
    return (f'Показ: {nm}' if uk else f'Show: {nm}')[:22]


def _tag_show_next(lst):
    opts = list(_TAG_SHOW_OPTS) + [d['mac'] for d in lst if not d.get('outdoor')]
    cur = db.get_setting('tag_show', 'outdoor') or 'outdoor'
    nxt = opts[(opts.index(cur) + 1) % len(opts)] if cur in opts else 'outdoor'
    db.set_setting('tag_show', nxt)
    _wake_main()


# ── меню «Датчик»: натискання на мітку розгортає її керування — світлодіод, «Знайти», живлення ──
_LED_MODES = [('вимк.', 'off'), ('кожен вимір', 'each reading'), ('лише старт', 'start only'),
              ('попередження', 'warnings'), ('пульс 5 с', 'beat 5 s')]
_PWR_UK = {'ok': 'норма', 'low': 'низька — економія', 'crit': 'критично'}


def _ext_pending(m, mac, kind):
    """Значення, яке зараз записується в мітку (поки завдання станції не завершилось), або None."""
    p = _ext_ui.setdefault('pend', {}).get((mac, kind))
    if not p:
        return None
    j = m.job(p[1]) if m else {'state': 'error'}
    if j.get('state') in ('done', 'error', 'unknown'):
        _ext_ui['pend'].pop((mac, kind), None)
        uk = _uk()
        if kind == 'find':
            _menu_msg[0] = ('Мітка блимає 10 с' if uk else 'Tag is flashing for 10 s') if j.get('state') == 'done' \
                else ('Мітка не відповіла' if uk else 'Tag did not answer')
        else:
            _menu_msg[0] = T('saved') if j.get('state') == 'done' else ('Мітка не відповіла' if uk else 'Tag did not answer')
        return None
    return p[0]


def _ext_led_label(m, d, uk):
    p = _ext_pending(m, d['mac'], 'led')
    v = (d.get('cfg') or {}).get('led_mode') if p is None else p
    name = _LED_MODES[v][0 if uk else 1] if isinstance(v, int) and 0 <= v < len(_LED_MODES) else '?'
    return (f'Світлодіод: {name}' if uk else f'LED: {name}') + ('…' if p is not None else '')


def _draw_menu_ext():
    uk = _uk()
    x, y, full = 150, 154, 1100
    m = _ext_mod()
    lst = sorted(m.summary() if m else [], key=_ext_sort_key)    # надворі, кімнати, брелоки
    rh, ex = 60, 150                                  # рядок мітки; розгорнута — ще ex (3 рядки)
    sel = _ext_ui.get('sel')
    if sel not in {d['mac'] for d in lst}:
        sel = _ext_ui['sel'] = None
    # ── прив'язані датчики
    hb = 52 + max(1, len(lst)) * (rh + 6) + (ex if sel else 0) + 4
    title = (f"Прив'язані датчики: {len(lst)}" if uk else f'Bound sensors: {len(lst)}')
    _v12_card((x, y, full, hb), title, C.GREEN if lst else C.BORDER)
    if len(lst) >= 2:       # кілька міток: що показувати в картці «Надворі» на головному
        _v14_button('ext:show', (x + full - 330, y + 6, 310, 38), C.CYAN, _tag_show_label(m, lst, uk))
    yy = y + 48
    if not lst:
        text_at(screen, 'Немає. Натисніть «Шукати» і виберіть датчик.' if uk else
                'None. Press Search and pick a sensor.', FNT_SMALL, C.MUTED, x + 22, yy + 14, 'tl')
    elif not sel:
        text_at(screen, 'Торкніться мітки — світлодіод, «Знайти», живлення' if uk else
                'Tap a tag for LED, Find, power', FNT_TINY, C.MUTED, x + 330, y + 26, 'ml')
    for d in lst:
        opened = d['mac'] == sel
        rect = pygame.Rect(x + 16, yy, full - 32, rh)
        v = d.get('vals') or {}
        t1 = ' · '.join(t for t in (_room_label(d, uk), d.get('label') or d.get('name') or ('датчик' if uk else 'sensor'),
                                     d.get('sensor') or '', d['mac'][-5:]) if t)
        age = d.get('age')
        live = d.get('link') in ('ok', 'gaps') and age is not None and age < 600
        st_txt, st_col = _link_status(d, uk)
        vl = _ext_vals_line(v) if age is not None and age < 600 else ''
        sub = '  ·  '.join(t for t in (st_txt, vl) if t) or ('немає даних' if uk else 'no data')
        c = d.get('cfg') or {}
        if c and live:
            sub += (f"   · вимір кожні {c.get('meas_period_s')} с" if uk else f"   · every {c.get('meas_period_s')} s")
        has_log = bool(d.get('log')) or str(d.get('fw') or '0') >= '1.3'
        if opened:          # розгорнута: рамка на весь блок
            stroke_rect(screen, C.CYAN, (rect.x - 4, rect.y - 4, rect.w + 8, rh + ex + 4), 2, radius=12)
        _ext_row(rect, t1, sub, C.ACCENT_D if d.get('outdoor') else C.PANEL2,
                 C.GREEN if d.get('outdoor') else C.BORDER, 2 if d.get('outdoor') else 1,
                 reserve=620 if has_log else 420, rssi=d.get('rssi'), stale=not live,
                 sub_color=st_col if st_txt else None)
        if has_log:      # журнал (логер) мітки: натискання — наступний період, запис у мітку
            _v14_button('ext:log:' + d['mac'], (rect.right - 584, rect.y + 8, 190, rh - 16), C.PURPLE
                        if hasattr(C, 'PURPLE') else C.CYAN, _ext_log_label(m, d, uk))
        if d.get('outdoor'):
            text_at(screen, 'Надворі' if uk else 'Outdoor', FNT_SMALL, C.GREEN, rect.right - 300, rect.centery, 'mc')
        else:
            _v14_button('ext:main:' + d['mac'], (rect.right - 380, rect.y + 8, 160, rh - 16), C.CYAN,
                        '→ Надворі' if uk else '→ Outdoor')
        _v14_button('ext:unbind:' + d['mac'], (rect.right - 196, rect.y + 8, 180, rh - 16), C.ORANGE,
                    'Відв\'язати' if uk else 'Unbind')
        if opened:
            by = rect.bottom + 4
            if c:                                       # режим роботи: 4 кнопки, поточний підсвічено
                pend = _ext_pending(m, d['mac'], 'prof')
                cur = c.get('profile', 0) if pend is None else pend
                text_at(screen, ('Режим' if uk else 'Mode') if cur else ('Свої' if uk else 'Custom'),
                        FNT_SMALL, C.TEXT2 if cur else C.YELLOW, rect.x + 4, by + 21, 'ml')
                for i in range(1, 5):
                    br = (rect.x + 90 + (i - 1) * 244, by, 236, 42)
                    on = i == cur
                    nm = m.PROFILE_NAMES[i][0 if uk else 1] + ('…' if on and pend is not None else '')
                    _menu_buttons_v14.append(('ext:prof:%d:%s' % (i, d['mac']), pygame.Rect(br)))
                    fill_rect(screen, C.ACCENT_D if on else C.PANEL2, br, radius=9)
                    stroke_rect(screen, C.CYAN if on else C.BORDER, br, 2 if on else 1, radius=9)
                    text_at(screen, nm, GUI.fit_font(nm, br[2] - 12, 21, on), C.WHITE if on else C.TEXT2,
                            br[0] + br[2] // 2, br[1] + br[3] // 2, 'mc')
            by += 50
            if c:
                _v14_button('ext:led:' + d['mac'], (rect.x, by, 300, 42), C.YELLOW, _ext_led_label(m, d, uk))
            finding = _ext_pending(m, d['mac'], 'find') is not None
            _v14_button('ext:find:' + d['mac'], (rect.x + 312, by, 200, 42), C.GREEN,
                        ('Шукаю…' if uk else 'Finding…') if finding else ('Знайти мітку' if uk else 'Find tag'))
            info = []
            if d.get('pwr'):
                info.append(('живлення: ' + _PWR_UK.get(d['pwr'], d['pwr'])) if uk else 'power: ' + d['pwr'])
            if v.get('voltage') is not None:
                info.append(f"{v['voltage']:.2f} В" if uk else f"{v['voltage']:.2f} V")
            if d.get('rst'):
                info.append((f"сторож: {d['rst'][1]}" if uk else f"watchdog: {d['rst'][1]}"))
            if not c:
                info.append('налаштування ще не прочитані' if uk else 'settings not read yet')
            text_at(screen, '  ·  '.join(info), FNT_SMALL, C.RED if d.get('pwr') in ('low', 'crit') else C.TEXT2,
                    rect.x + 528, by + 21, 'ml')
            by += 50                                    # кімната, тип, зв'язок
            _v14_button('ext:room:' + d['mac'], (rect.x, by, 300, 42), C.CYAN,
                        (f'Кімната: {_room_label(d, uk)}' if uk else f'Room: {_room_label(d, uk)}')[:28])
            kd = _KIND_UK.get(d.get('kind'), _KIND_UK['room'])[0 if uk else 1]
            _v14_button('ext:kind:' + d['mac'], (rect.x + 312, by, 300, 42), C.CYAN,
                        (f'Тип: {kd}' if uk else f'Kind: {kd}')[:28])
            li = [(f"пакет ~{d.get('pkt_s')} с" if uk else f"packet ~{d.get('pkt_s')} s")]
            if d.get('last'):
                li.append((('востаннє ' if uk else 'last ') + time.strftime('%H:%M:%S', time.localtime(d['last']))))
            text_at(screen, '  ·  '.join(li), FNT_SMALL, C.TEXT2, rect.x + 628, by + 21, 'ml')
        # увесь рядок — розгорнути / згорнути (після кнопок, щоб вони мали першість)
        _menu_buttons_v14.append(('ext:sel:' + d['mac'], pygame.Rect(rect.x, rect.y, rect.w, rh + (ex if opened else 0))))
        yy += rh + 6 + (ex if opened else 0)
    # ── пошук
    y += hb + 14
    scanning = time.time() < _ext_ui['until']
    _v12_card((x, y, full, C.H - y - 40), 'Знайдені поруч' if uk else 'Found nearby', C.CYAN)
    _v14_button('ext:scan', (x + full - 190, y + 8, 170, 40), C.CYAN,
                ('Шукаю…' if uk else 'Searching…') if scanning else ('Шукати' if uk else 'Search'))
    if not m:
        text_at(screen, _ext_ui['err'] or 'ext_sensor', FNT_SMALL, C.RED, x + 22, y + 56, 'tl')
        return
    now = time.time()
    have = {d['mac'] for d in lst}
    rows = [(k, e) for k, e in list(m.SEEN.items()) if now - e.get('ts', 0) < 300 and k not in have]
    rows.sort(key=lambda r: (not r[1].get('airsensor'), -(r[1].get('rssi') or -200)))
    if not rows:
        msg = ('Шукаю датчики…' if scanning else 'Нових датчиків поруч не видно. Натисніть «Шукати».') if uk else \
            ('Searching…' if scanning else 'No new sensors nearby. Press Search.')
        text_at(screen, msg, FNT_SMALL, C.MUTED, x + 22, y + 60, 'tl')
    yy = y + 54
    for k, e in rows[:max(0, (C.H - 40 - yy) // (rh + 6))]:
        rect = pygame.Rect(x + 16, yy, full - 32, rh)
        v = e.get('vals') or {}
        t1 = ' · '.join(t for t in (e.get('name') or ('датчик' if uk else 'sensor'), v.get('sensor') or '', k) if t)
        _ext_row(rect, t1, _ext_vals_line(v), C.PANEL2, C.BORDER, rssi=e.get('rssi'))
        _v14_button('ext:bind:' + k, (rect.right - 196, rect.y + 8, 180, rh - 16), C.GREEN,
                    'Прив\'язати' if uk else 'Bind')
        yy += rh + 6


def _ext_job_watch(jid):
    threading.Thread(target=_ext_wake_until, args=(jid,), daemon=True).start()


_menu_hit_v98 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active'] and _menu_tab[0] == 'ext':
        for label, rect in list(_menu_buttons_v14):
            if not pygame.Rect(rect).collidepoint(pos):
                continue
            m = _ext_mod()
            if label == 'ext:show':
                _tag_show_next(m.summary() if m else [])
                return
            if label.startswith('ext:sel:'):
                mac = label[8:]
                _ext_ui['sel'] = None if _ext_ui.get('sel') == mac else mac
                _wake_main()
                return
            if m and label.startswith('ext:led:'):
                mac = label[8:]
                d = next((x for x in m.summary() if x['mac'] == mac), None)
                cur = _ext_pending(m, mac, 'led')
                if cur is None:
                    cur = ((d or {}).get('cfg') or {}).get('led_mode', 1)
                nxt = (int(cur) + 1) % len(_LED_MODES)
                try:
                    jid = m.request('write', mac, cfg={'led_mode': nxt})
                    _ext_ui.setdefault('pend', {})[(mac, 'led')] = (nxt, jid)
                    _ext_job_watch(jid)
                except Exception as e:
                    _menu_msg[0] = str(e)
                return
            if m and label.startswith('ext:prof:'):
                _, _, n, mac = label.split(':', 3)
                try:
                    jid = m.request('write', mac, cfg={'profile': int(n)})
                    _ext_ui.setdefault('pend', {})[(mac, 'prof')] = (int(n), jid)
                    _ext_job_watch(jid)
                except Exception as e:
                    _menu_msg[0] = str(e)
                return
            if m and (label.startswith('ext:room:') or label.startswith('ext:kind:')):
                mac = label[9:]
                d = next((x for x in m.summary() if x['mac'] == mac), None) or {}
                try:
                    if label.startswith('ext:room:'):
                        opts = [''] + list(m.ROOMS)
                        cur = d.get('room') or ''
                        nxt = opts[(opts.index(cur) + 1) % len(opts)] if cur in opts else ''
                        m.set_meta(mac, room=nxt)
                    else:
                        ks = list(m.KINDS)
                        cur = d.get('kind') if d.get('kind') in ks else 'room'
                        m.set_meta(mac, kind=ks[(ks.index(cur) + 1) % len(ks)])
                except Exception as e:
                    _menu_msg[0] = str(e)
                _wake_main()
                return
            if m and label.startswith('ext:find:'):
                mac = label[9:]
                try:
                    jid = m.request('cmd', mac, cmd='identify')
                    _ext_ui.setdefault('pend', {})[(mac, 'find')] = (1, jid)
                    _ext_job_watch(jid)
                except Exception as e:
                    _menu_msg[0] = str(e)
                return
            break
    return _menu_hit_v98(pos, buttons)

# ── v7.01: картка «Надворі» показує, коли станція не чує мітку ─────────────────────────────
_grid_data_v701 = _grid_data


def _grid_data():
    d = _grid_data_v701()
    s = _ext_link_now() if d.get('out_live') else None
    if s and s[0] in ('gaps', 'lost'):
        uk = _uk()
        d['out_link'] = s[0]
        d['out_link_txt'] = _link_status({'link': s[0], 'age': s[1], 'kind': s[2], 'miss': s[3]}, uk)[0]
        d['out_carry'] = s[2] == 'carry'
    return d


_outdoor_block_v701 = _outdoor_block


def _outdoor_block(x, y, cw, hh, big=56):
    _outdoor_block_v701(x, y, cw, hh, big)
    s = _ext_link_now()
    if not s or s[0] not in ('gaps', 'lost'):
        return
    txt, col = _link_status({'link': s[0], 'age': s[1], 'kind': s[2], 'miss': s[3]}, _uk())
    pygame.draw.circle(screen, col, (x + cw - 28, y + 25), 7)
    _t(txt, FNT_TINY, col, x + cw - 44, y + 25, 'mr')


# ── v7.02: продувка датчика пилу SPS30 і позначення вимірів ─────────────────────────────────
# sensors.py позначає PM-виміри під час продувки/стабілізації (і після старту датчика): вони не
# йдуть у БД, історію, хмару й тривоги. Тут: налаштування для sensors.py, показ останніх
# нормальних значень на екрані, кнопка в Меню → Сенсори і позначка на екрані під час продувки.
S.PM_SETTINGS['get'] = lambda k, d: db.get_setting(k, d)
S.PM_SETTINGS['set'] = lambda k, v: db.set_setting(k, v)

_on_data_v701 = on_data


def on_data(data: dict):
    _on_data_v701(data)                     # БД/історія — без PM, якщо продувка
    if data.get('pm_clean'):
        with data_lock:
            latest.update(S.PM_CLEAN.get('hold') or {})   # на екрані — останні нормальні значення


def _pm_clean_label(st, uk):
    ph = st['phase']
    if ph == 'clean':
        t = 'Продувка датчика пилу' if uk else 'Dust sensor cleaning'
    elif ph == 'settle':
        t = 'Датчик пилу стабілізується' if uk else 'Dust sensor settling'
    else:
        t = 'Датчик пилу прогрівається' if uk else 'Dust sensor warming up'
    return f"{t} · {st['left']} {'с' if uk else 's'}"


def _pm_clean_run(reason='manual'):
    ok, msg = S.sps30_fan_clean(reason)
    uk = _uk()
    if ok:
        _menu_msg[0] = 'Продувка SPS30 запущена' if uk else 'SPS30 cleaning started'
    elif msg == 'busy':
        _menu_msg[0] = 'Продувка вже йде' if uk else 'Cleaning already running'
    else:
        _menu_msg[0] = ('SPS30: ' + str(msg))[:40]
    _wake_main()
    return ok


_draw_menu_sensors_v701 = _draw_menu_sensors_v14


def _draw_menu_sensors_v14():
    _draw_menu_sensors_v701()
    uk = _uk()
    x, y = 150, 158
    st = S.pm_clean_state()
    _v14_button('pm_clean', (x + 748, y + 308, 200, 50), C.CYAN,
                ('Продути SPS30' if uk else 'Clean SPS30') if not st else
                (f"Продувка {st['left']} с" if uk else f"Cleaning {st['left']} s"))
    last = S.PM_CLEAN.get('last') or float(db.get_setting('pm_clean_last', '0') or 0)
    try:
        days = int(db.get_setting('pm_clean_days', '7'))
    except ValueError:
        days = 7
    if st:
        info = _pm_clean_label(st, uk)
    else:
        info = (('Остання продувка: ' if uk else 'Last cleaning: ') +
                (datetime.fromtimestamp(last).strftime('%d.%m %H:%M') if last else '—') + '   ' +
                ((f'авто: кожні {days} діб' if days else 'авто: вимкнено') if uk else
                 (f'auto: every {days} d' if days else 'auto: off')))
    text_at(screen, info, FNT_SMALL, C.CYAN if st else C.MUTED, x, y + 460, 'tl')


_menu_hit_v701 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active'] and _menu_tab[0] == 'sensors':
        for label, rect in list(_menu_buttons_v14):
            if label == 'pm_clean' and pygame.Rect(rect).collidepoint(pos):
                threading.Thread(target=_pm_clean_run, daemon=True).start()
                return
    return _menu_hit_v701(pos, buttons)


_hook_action_v701 = HOOKS.get('action')


def _hook_action(name):
    if name == 'pm_clean':
        ok = _pm_clean_run('remote')
        return S.pm_clean_state() if ok else None
    return _hook_action_v701(name) if _hook_action_v701 else None


HOOKS['action'] = _hook_action

_draw_current_screen_v701 = _draw_current_screen


def _draw_current_screen():
    _draw_current_screen_v701()
    st = S.pm_clean_state()
    if not st or st['phase'] == 'start':
        return
    try:
        uk = _uk()
        txt = _pm_clean_label(st, uk)
        f = _wf(20, True)
        r = pygame.Rect(0, 0, f.size(txt)[0] + 50, 36)
        r.top, r.right = 6, C.W - 190          # між заголовком екрана і «Онлайн»
        sf = pygame.Surface(r.size, pygame.SRCALPHA)
        pygame.draw.rect(sf, (10, 12, 20, 210), sf.get_rect(), border_radius=18)
        screen.blit(sf, r.topleft)
        pygame.draw.rect(screen, C.CYAN, r, 2, border_radius=18)
        pygame.draw.circle(screen, C.CYAN, (r.left + 19, r.centery), 6)
        text_at(screen, txt, f, C.WHITE, r.left + 34, r.centery, 'ml')
        pygame.display.update(r)
    except Exception:
        pass


# ══════════════════════════════════════════════════════════════════════════════
#  v7.03 — мітки (BLE-датчики) на фоторамці. У photo_sensors можна обрати будь-яку
#  прив'язану мітку (ключ tag_<MAC без двокрапок>); що з неї показувати — photo_tag_vals:
#  temperature, feels («відчувається як», лише мітки надворі), humidity, pressure.
#  «Надворі» (outdoor) теж показує ці значення: з мітки, а без неї — з інтернету.
#  «Відчувається як» — уявна температура Стедмана (як у додатку, services/feels.dart):
#  AT = T + 0.33·e − 0.70·v − 4, вітер v — з погоди в інтернеті (без неї — як у безвітря).
#  Колір — зони теплового комфорту UTCI, ті самі, що в додатку.
# ══════════════════════════════════════════════════════════════════════════════
import re as _re_v703
import math as _math_v703

_PF_TAG_RE = _re_v703.compile(r'^tag_[0-9A-F]{12}$')
PF_TAG_VALS = ('temperature', 'feels', 'humidity', 'pressure')
_PF_TAG_VAL_LBL = {'temperature': ('t°', 't°'), 'feels': ('Відчувається', 'Feels like'),
                   'humidity': ('Вологість', 'Humidity'), 'pressure': ('Тиск', 'Pressure')}
_pf_items_v66 = _pf_items
_pf_sel_keys_v66 = _pf_sel_keys


def _pf_sel_keys():
    raw = db.get_setting('photo_sensors', 'temperature,humidity,co2')
    return [k for k in raw.split(',') if k in PF_SENSOR_KEYS or _PF_TAG_RE.match(k)]


def _pf_tag_vals():
    raw = db.get_setting('photo_tag_vals', 'temperature,feels')
    return [k for k in PF_TAG_VALS if k in raw.split(',')]


def _tag_key(mac):
    return 'tag_' + str(mac).upper().replace(':', '')


def _wind_kmh():
    """Вітер зараз (км/год) з погоди в інтернеті або None."""
    try:
        d = net.get()
        if time.time() - (d.get('ts') or 0) > 3 * 3600:
            return None
        w = d.get('wind_kmh')
        if w is None:
            w = (d.get('cur') or {}).get('wind_kmh')
        return float(w) if w is not None else None
    except Exception:
        return None


def feels_like(t, rh, wind_kmh=None):
    """Уявна температура Стедмана (°C) або None без температури чи вологості."""
    if t is None or rh is None:
        return None
    rh = max(0.0, min(100.0, float(rh)))
    e = rh / 100 * 6.105 * _math_v703.exp(17.27 * t / (237.7 + t))
    v = max(0.0, float(wind_kmh or 0)) / 3.6
    return t + 0.33 * e - 0.70 * v - 4.0


def _feels_col(c):
    """Зони UTCI: −13/0/9/26/32/38 °C → мороз … небезпечна спека."""
    for lim, col in ((-13, (129, 140, 248)), (0, C.BLUE), (9, C.CYAN), (26, C.GREEN), (32, C.YELLOW),
                     (38, C.ORANGE)):
        if c < lim:
            return col
    return C.RED


def _pf_tags():
    """Прив'язані мітки для вибору: [(ключ, назва, kind)]. Мітки «Надворі» станції тут немає —
    її показує «Надворі» (outdoor), а без неї — погода з інтернету."""
    m = _ext_mod()
    if not m:
        return []
    uk = _uk()
    out = []
    try:
        names = {t['mac']: t.get('title') for t in m.live_tags(max_age=7 * 86400)}
        main_mac = m._ext_mac()
        for mac in m.bound():
            if mac == main_mac:
                continue
            me = m.meta(mac)
            out.append((_tag_key(mac), _pf_tag_name(me, names.get(mac) or '', mac, uk), me.get('kind')))
    except Exception:
        pass
    return out


def _pf_tag_name(me, name, mac, uk):
    if me.get('room'):
        return me['room']
    if me.get('kind') == 'outdoor':
        return 'Надворі' if uk else 'Outdoor'
    return name or (('Мітка ' if uk else 'Tag ') + str(mac).replace(':', '')[-4:])


def _pf_vals_items(key, name, t, h, p, outdoor, uk, feels=None, col=None):
    """Пункти рамки для однієї мітки (або «Надворі») за photo_tag_vals."""
    out = []
    tu = db.get_setting('temp_unit', 'c')
    for v in _pf_tag_vals():
        if v == 'temperature' and t is not None:
            out.append((key, name, f'{wx.temp_convert(t, tu):.1f}{temp_unit()}', col or (C.ORANGE if outdoor else C.WHITE)))
        elif v == 'feels' and outdoor:
            f = feels if feels is not None else feels_like(t, h, _wind_kmh())
            if f is not None:
                lab = _PF_TAG_VAL_LBL['feels'][0 if uk else 1]
                if name not in ('Надворі', 'Outdoor'):
                    lab = f'{name}: ' + ('відчув.' if uk else 'feels')
                out.append((key + ':feels', lab, f'{wx.temp_convert(f, tu):.0f}{temp_unit()}', _feels_col(f)))
        elif v == 'humidity' and h is not None:
            out.append((key + ':hum', f'{name}: ' + ('вологість' if uk else 'humidity'), f'{h:.0f}%', C.CYAN))
        elif v == 'pressure' and p is not None:
            try:
                pv = wx.pressure_convert(p, db.get_setting('pressure_unit', 'hpa'))
            except Exception:
                pv = p
            out.append((key + ':p', f'{name}: ' + ('тиск' if uk else 'pressure'), f'{pv:.0f} {pressure_unit_lbl()}', C.BLUE))
    return out


def _pf_outdoor_items(uk):
    lab = _PF_LBL['outdoor'][0 if uk else 1]
    if _outdoor_live():
        return _pf_vals_items('outdoor', lab, _outdoor.get('temperature'), _outdoor.get('humidity'),
                              _outdoor.get('pressure'), True, uk)
    ic = _inet_cur()
    if not ic or db.get_setting('outdoor_src', 'ble') != 'ble':
        return []
    c, _d = ic
    return _pf_vals_items('outdoor', lab, c.get('temp'), c.get('hum'), None, True, uk, feels=c.get('feels'))


def _pf_tag_items(key, uk):
    m = _ext_mod()
    if not m:
        return []
    for t in m.live_tags():
        if _tag_key(t['mac']) != key:
            continue
        v = t.get('vals') or {}
        name = _pf_tag_name(t, t.get('title') or '', t['mac'], uk)
        return _pf_vals_items(key, name, v.get('temperature'), v.get('humidity'), v.get('pressure'),
                              t.get('kind') == 'outdoor', uk)
    return []                               # мітку давно не чути — нічого не показуємо


def _pf_items():
    """[(key, label, value_text, color)] у порядку вибору; мітки й «Надворі» — кілька пунктів."""
    uk = _uk()
    sel = _pf_sel_keys()
    base = [k for k in sel if k in PF_SENSOR_KEYS and k != 'outdoor']
    g = globals()
    keep = g['_pf_sel_keys']
    g['_pf_sel_keys'] = lambda: base
    try:
        got = {it[0]: it for it in _pf_items_v66()}
    finally:
        g['_pf_sel_keys'] = keep
    out = []
    for k in sel:
        try:
            if k == 'outdoor':
                out += _pf_outdoor_items(uk)
            elif k.startswith('tag_'):
                out += _pf_tag_items(k, uk)
            elif k in got:
                out.append(got[k])
        except Exception:
            pass
    lay = db.get_setting('photo_layout', 'big')
    if lay == 'big':
        out = _pf_merge_tags(out, uk)
    elif lay == 'row':
        out = [_pf_short_lbl(it, uk) for it in out]
    return out


def _pf_short_lbl(it, uk):
    """«Рядок»: підпис не ширший за значення — «Відчув.», «Надворі %»."""
    k, lab, val, col = it
    if k.endswith(':feels'):
        lab = ('Відчув.' if uk else 'Feels') if lab == _PF_TAG_VAL_LBL['feels'][0 if uk else 1] \
            else lab.split(':')[0] + (' відч.' if uk else ' feels')
    elif k.endswith(':hum'):
        lab = lab.split(':')[0] + ' %'
    elif k.endswith(':p'):
        lab = lab.split(':')[0] + (' тиск' if uk else ' hPa')
    return k, lab, val, col


def _pf_merge_tags(items, uk):
    """У «Велика t°» і «Рядок» усе в один ряд: значення однієї мітки — одним пунктом,
    головне (t°) — значенням, решта — у підписі: «Надворі · відчув. -9° · 86%»."""
    out, i = [], 0
    while i < len(items):
        k = items[i][0]
        base = k.split(':')[0]
        if not (base == 'outdoor' or base.startswith('tag_')):
            out.append(items[i]); i += 1
            continue
        grp = []
        while i < len(items) and items[i][0].split(':')[0] == base:
            grp.append(items[i]); i += 1
        main_it = next((it for it in grp if it[0] == base), grp[0])
        name = main_it[1] if main_it[0] == base else (_PF_LBL['outdoor'][0 if uk else 1] if base == 'outdoor' else '')
        bits = []
        for it in grp:
            if it is main_it:
                continue
            if it[0].endswith(':feels'):
                bits.append(('відчув. ' if uk else 'feels ') + it[2].replace(temp_unit(), '°'))
            else:
                bits.append(it[2])
        lab = ' · '.join([name] + bits) if name else ' · '.join(bits)
        out.append((base, lab, main_it[2], main_it[3]))
    return out


# ── Меню → Фоторамка: «Що показувати» з мітками і «відчувається» ──────────────
_draw_menu_photo_v703 = _draw_menu_photo


def _draw_menu_photo():
    _draw_menu_photo_v703()
    uk = _uk()
    x, y, full = 150, 386, 1100
    _menu_buttons_v14[:] = [b for b in _menu_buttons_v14 if not b[0].startswith('pfs:')]
    fill_rect(screen, C.BG, pygame.Rect(x - 4, y - 4, full + 8, 112))
    _v12_card((x, y, full, 104), 'Що показувати' if uk else 'What to show', C.PURPLE)
    sel = _pf_sel_keys()
    keys = [(k, _PF_LBL[k][0 if uk else 1], k in sel) for k in PF_SENSOR_KEYS]
    keys += [(k, n, k in sel) for k, n, _kind in _pf_tags()]
    keys += [('feels', 'Відчув.' if uk else 'Feels', 'feels' in _pf_tag_vals()),
             ('wx', 'Погода' if uk else 'Weather', db.get_setting('photo_wx', '1') == '1')]
    bw = (full - 28) // len(keys)
    for i, (k, lab, on) in enumerate(keys):
        rect = pygame.Rect(x + 18 + i * bw, y + 48, bw - 6, 44)
        _menu_buttons_v14.append(('pfs:' + k, rect))
        tag = k.startswith('tag_')
        fill_rect(screen, C.ACCENT_D if on else C.PANEL2, rect, radius=9)
        stroke_rect(screen, (C.GREEN if tag else C.ACCENT) if on else C.BORDER, rect, 2 if on else 1, radius=9)
        text_at(screen, lab, GUI.fit_font(lab, rect.w - 6, 20, False, minsize=10), C.WHITE if on else C.TEXT2,
                rect.centerx, rect.centery, 'mc')


def _toggle_tag_val(v):
    cur = _pf_tag_vals()
    cur = [x for x in cur if x != v] if v in cur else cur + [v]
    db.set_setting('photo_tag_vals', ','.join(k for k in PF_TAG_VALS if k in cur))


_menu_hit_v703 = menu_hit


def menu_hit(pos, buttons):
    if _menu_tab[0] == 'photo' and _dropdown[0] is None and not _kbd['active']:
        for label, rect in list(_menu_buttons_v14):
            if label == 'pfs:feels' and pygame.Rect(rect).collidepoint(pos):
                _toggle_tag_val('feels')
                if db.get_setting('photo_info', '1') != '2':
                    db.set_setting('photo_info', '2')
                _menu_msg[0] = T('saved')
                return
    return _menu_hit_v703(pos, buttons)


# ── довгий дотик на даних рамки: мітки й що з них показувати ──────────────────
_pf_lp_rows_v703 = _pf_lp_rows


def _pf_lp_rows(eid):
    sp = _pf_lp_rows_v703(eid)
    if eid != 'pf_data' or not sp:
        return sp
    uk = _uk()
    title, rows = sp
    rows = list(rows)
    for i, (lab, key, opts, cur) in enumerate(rows):
        if key == 'm:photo_sensors':
            opts = opts[:-1] + [(k, n) for k, n, _kind in _pf_tags()] + opts[-1:]
            rows[i] = (lab, key, opts, _pf_sel_keys() + (['wx'] if db.get_setting('photo_wx', '1') == '1' else []))
    rows.append(('Мітки' if uk else 'Tags', 'm:photo_tag_vals',
                 [(k, _PF_TAG_VAL_LBL[k][0 if uk else 1]) for k in PF_TAG_VALS], _pf_tag_vals()))
    return title, rows


_lp_hit_v703 = _lp_hit


def _lp_hit(pos):
    for lab, r in _LP['btns']:
        if lab.startswith('m:photo_tag_vals:') and r.collidepoint(pos):
            _toggle_tag_val(lab.split(':', 2)[2])
            db.set_setting('photo_info', '2')
            return False
    return _lp_hit_v703(pos)



# ── v7.04: кімната станції. Станція — одне з джерел дому, як мітка: «Станція: вітальня».
# Меню → Датчик: кнопка «Станція: …» у заголовку перебирає кімнати (ті самі підказки й кімнати міток).
_draw_menu_ext_v704 = _draw_menu_ext


def _station_room():
    return ' '.join((db.get_setting('station_room', '') or '').split())[:24]


def _station_room_opts(m):
    rooms = [r for r in (m.ROOMS if m else ()) if r != 'Надворі']
    for d in (m.summary() if m else []):          # власні кімнати міток теж
        r = d.get('room') or ''
        if r and d.get('kind', 'room') == 'room' and r not in rooms and r != 'Надворі':
            rooms.append(r)
    cur = _station_room()
    if cur and cur not in rooms:
        rooms.append(cur)
    return [''] + rooms


def _draw_menu_ext():
    _draw_menu_ext_v704()
    uk = _uk()
    x, y, full = 150, 154, 1100
    m = _ext_mod()
    many = m is not None and len(m.summary()) >= 2
    r = _station_room()
    txt = (f'Станція: {r}' if r else 'Станція: кімнату не задано') if uk else \
        (f'Station: {r}' if r else 'Station: no room set')
    _v14_button('ext:stroom', (x + full - (660 if many else 330), y + 6, 310, 38), C.PURPLE, txt[:28])


_menu_hit_v704 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active'] and _menu_tab[0] == 'ext':
        for label, rect in list(_menu_buttons_v14):
            if label == 'ext:stroom' and pygame.Rect(rect).collidepoint(pos):
                opts = _station_room_opts(_ext_mod())
                cur = _station_room()
                nxt = opts[(opts.index(cur) + 1) % len(opts)] if cur in opts else ''
                db.set_setting('station_room', nxt)
                _menu_msg[0] = (('Станція: ' + nxt) if nxt else 'Кімнату станції знято') if _uk() else \
                    (('Station: ' + nxt) if nxt else 'Station room cleared')
                _wake_main()
                return
    return _menu_hit_v704(pos, buttons)



# ══════════════════════════════════════════════════════════════════════════════
#  v7.06 — стиль написів «Фоторамка» (photo_style=mini), як у звичайних цифрових рамок:
#  великий жирний годинник у куті, під ним один рядок «19 груд. ⛅ 3°», білий текст з м'якою
#  тінню, без затемнення й панелей. «Надворі» — з мітки (або з інтернету), з «відчувається»,
#  якщо воно ввімкнене в photo_tag_vals. Дані датчиків (photo_info=2) — ще одним тихим рядком.
# ══════════════════════════════════════════════════════════════════════════════
_PF_MON = (('січ.', 'лют.', 'бер.', 'квіт.', 'трав.', 'черв.', 'лип.', 'серп.', 'вер.', 'жовт.', 'лист.', 'груд.'),
           ('Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'))
_SOFT_CACHE = {}


def _pf_style():
    return 'mini' if db.get_setting('photo_style', 'classic') == 'mini' else 'classic'


def _soft_text(txt, font, col, x, y, a='tl'):
    """Текст із м'якою (розмитою) тінню; повертає Rect тексту."""
    key = (txt, id(font))
    if key not in _SOFT_CACHE:
        t = font.render(txt, True, (0, 0, 0))
        pad = max(6, font.get_height() // 6)
        base = pygame.Surface((t.get_width() + pad * 2, t.get_height() + pad * 2), pygame.SRCALPHA)
        base.blit(t, (pad, pad))
        small = pygame.transform.smoothscale(base, (max(1, base.get_width() // 4), max(1, base.get_height() // 4)))
        sh = pygame.transform.smoothscale(small, base.get_size())
        if len(_SOFT_CACHE) > 64:
            _SOFT_CACHE.clear()
        _SOFT_CACHE[key] = (sh, pad)
    sh, pad = _SOFT_CACHE[key]
    r = pygame.Rect(0, 0, *font.size(txt))
    setattr(r, {'tl': 'topleft', 'tr': 'topright', 'bl': 'bottomleft', 'br': 'bottomright',
                'ml': 'midleft', 'mr': 'midright', 'mc': 'center'}.get(a, 'topleft'), (x, y))
    screen.blit(sh, (r.x - pad + 1, r.y - pad + 2))
    screen.blit(sh, (r.x - pad + 1, r.y - pad + 2))
    text_at(screen, txt, font, col, r.x, r.y, 'tl')
    return r


def _pf_mini_date(now):
    fm = db.get_setting('photo_date_fmt', 'full')
    if fm == 'off':
        return ''
    if fm == 'date':
        return now.strftime('%d.%m.%Y')
    uk = _uk()
    d = f'{now.day} {_PF_MON[0 if uk else 1][now.month - 1]}'
    if fm == 'full':
        try:
            ab = (['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Нд'] if uk else ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'])
            d = f'{ab[now.weekday()]}, {d}'
        except Exception:
            pass
    return d


def _pf_mini_weather():
    """(іконка або None, '3°', 'відч. −1°' або '') — надворі: мітка, інакше інтернет."""
    tu = db.get_setting('temp_unit', 'c')
    feels_on = 'feels' in _pf_tag_vals()
    icon = None
    ic = _inet_cur()
    if ic and db.get_setting('photo_wx', '1') == '1':
        icon = wx.wmo_icon(ic[0].get('code'))
    t = h = f = None
    if _outdoor_live():
        t, h = _outdoor.get('temperature'), _outdoor.get('humidity')
        f = feels_like(t, h, _wind_kmh()) if feels_on else None
    elif ic and (db.get_setting('photo_wx', '1') == '1' or 'outdoor' in _pf_sel_keys()):
        c = ic[0]
        t = c.get('temp')
        f = (c.get('feels') if c.get('feels') is not None else feels_like(t, c.get('hum'), _wind_kmh())) if feels_on else None
    if t is None:
        return None
    tt = f'{wx.temp_convert(t, tu):.0f}°'.replace('-', '−')
    ft = (('відч. ' if _uk() else 'feels ') + f'{wx.temp_convert(f, tu):.0f}°'.replace('-', '−')) if f is not None else ''
    return icon, tt, ft, (_feels_col(f) if f is not None else None)


def _pf_mini(x0):
    """Малює годинник, рядок дати й погоди і (за бажання) рядок даних. Повертає (rects годинника, rects даних)."""
    shown = x0 > 60
    pos = _pf_pos()
    top, right = pos[0] == 't', pos[1] == 'r'
    a = 'r' if right else 'l'
    mx = 40
    x = C.W - mx if right else (x0 + 8 if shown else mx)
    now = datetime.now()
    cf = _wf(int(_pf_clock_px() * 1.15), True)
    lf = _wf(max(26, int(_pf_clock_px() * 0.36)), True)
    df = _wf(max(20, int(_pf_clock_px() * 0.24)))
    show_clock = db.get_setting('photo_clock', '1') != '0' and db.get_setting('photo_info', '1') != '0'
    lines = []                                  # (kind, payload)
    if show_clock:
        lines.append(('clock', _pf_time_str(now)))
        w = _pf_mini_weather()
        lines.append(('line', (_pf_mini_date(now), w)))
    data_txt = ''
    if db.get_setting('photo_info', '1') == '2':
        try:
            its = [it for it in _pf_merge_tags(_pf_items_mini(), _uk()) if it[0] != 'outdoor']
        except Exception:
            its = []
        data_txt = '   '.join(f'{lab} {val}' for _k, lab, val, _c in its)
        if data_txt:
            lines.append(('data', data_txt))
    if not lines:
        return [], []
    hs = {'clock': cf.get_height() - int(cf.get_height() * 0.12), 'line': lf.get_height() + 2, 'data': df.get_height() + 6}
    total = sum(hs[k] for k, _p in lines)
    y = (28 if not shown else 150) if top else C.H - (34 if not shown else 120) - total
    clock_r, data_r = [], []
    for kind, p in lines:
        if kind == 'clock':
            r = _soft_text(p, cf, C.WHITE, x, y - int(cf.get_height() * 0.08), 't' + a)
            clock_r.append(r)
        elif kind == 'line':
            date, w = p
            parts = []                          # (тип, значення)
            if date:
                parts.append(('t', date))
            if w:
                icon, tt, ft, fcol = w
                if icon:
                    parts.append(('i', icon))
                parts.append(('t', tt))
                if ft:
                    parts.append(('f', (ft, fcol)))
            gap, isz = 14, lf.get_height()
            widths = []
            for t_, v in parts:
                if t_ == 'i':
                    widths.append(int(isz * 1.35))
                elif t_ == 'f':
                    widths.append(df.size(v[0])[0])
                else:
                    widths.append(lf.size(v)[0])
            tw = sum(widths) + gap * max(0, len(parts) - 1)
            cx = x - tw if right else x
            cy = y + lf.get_height() // 2
            for (t_, v), w_ in zip(parts, widths):
                if t_ == 'i':
                    GUI.wx_icon(screen, cx + w_ // 2, cy, int(isz * 0.62), v)
                    clock_r.append(pygame.Rect(cx, y, w_, isz))
                elif t_ == 'f':
                    clock_r.append(_soft_text(v[0], df, C.TEXT, cx, cy + 2, 'ml'))
                else:
                    clock_r.append(_soft_text(v, lf, C.WHITE, cx, cy, 'ml'))
                cx += w_ + gap
        else:
            data_r.append(_soft_text(p, df, C.TEXT, x, y + 4, 't' + a))
        y += hs[kind]
    return clock_r, data_r


def _pf_items_mini():
    """Пункти даних для рядка: мітка — одним пунктом, як у «Велика t°»."""
    return _pf_items()


_pf_info_v706 = _pf_info


def _pf_info(x0=40):
    if _pf_style() != 'mini':
        return _pf_info_v706(x0)
    try:
        _lp_reg('pf_all', (0, 0, C.W, C.H))
    except Exception:
        pass
    shown = x0 > 60
    try:
        cr, dr = _pf_mini(x0)
    except Exception as e:
        print('photo mini:', e)
        cr, dr = [], []
    _PF['busy'] = [pygame.Rect(r) for r in cr + dr]
    _pf_lp_union('pf_clock', cr)
    _pf_lp_union('pf_data', dr)
    n0 = len(_PF['busy'])
    g = globals()
    _ta = g['text_at']

    def _rec(*a, **k):
        r = _ta(*a, **k)
        try:
            _PF['busy'].append(pygame.Rect(r))
        except Exception:
            pass
        return r
    g['text_at'] = _rec
    try:
        _pf_draw_alerts(x0, shown, _pf_pos()[0] == 't')
    finally:
        g['text_at'] = _ta
    _pf_lp_union('pf_alerts', _PF['busy'][n0:])
    if not shown:
        try:
            _pa_draw_caption()
        except Exception as e:
            print('photo caption:', e)


# стиль — у меню (картка «Годинник») і в довгому дотику на годиннику / на фото
_draw_menu_photo_v706 = _draw_menu_photo


def _draw_menu_photo():
    _draw_menu_photo_v706()
    uk = _uk()
    x, y, w = 150 + 540, 154, 1100 - 540
    _menu_buttons_v14[:] = [b for b in _menu_buttons_v14 if not b[0].startswith('set:photo_info_pos:')]
    fill_rect(screen, C.BG, pygame.Rect(x - 4, y - 4, w + 8, 112))
    _v12_card((x, y, w, 104), 'Годинник' if uk else 'Clock', C.PURPLE)
    _seg_toggle(x + 18, y + 48, 250, 44, [('classic', 'Звичайний' if uk else 'Classic'),
                                         ('mini', 'Фоторамка' if uk else 'Frame')], _pf_style(), 'set:photo_style')
    _seg_toggle(x + 278, y + 48, w - 288, 44, [('tl', '↖'), ('tr', '↗'), ('bl', '↙'), ('br', '↘')],
                _pf_pos(), 'set:photo_info_pos')


_pf_lp_rows_v706 = _pf_lp_rows


def _pf_lp_rows(eid):
    sp = _pf_lp_rows_v706(eid)
    if eid not in ('pf_clock', 'pf_all') or not sp:
        return sp
    uk = _uk()
    title, rows = sp
    row = ('Стиль' if uk else 'Style', 'photo_style',
           [('classic', 'Звичайний' if uk else 'Classic'), ('mini', 'Фоторамка' if uk else 'Frame')], _pf_style())
    return title, [row] + list(rows)


# ══════════════════════════════════════════════════════════════════════════════
#  v7.08 — оновлення станції з додатка й веб-панелі. Перевірка йшла у фоні, а відповідь на
#  ota_check несла попередній результат (одразу після запуску — «нічого не відомо»), тож
#  додаток не бачив нової версії; «Оновити», натиснуте, поки йшла перевірка, мовчки губилось.
#  Тепер ota_check коротко чекає на перевірку, щойно перевірене (до 20 с) не перевіряє знову
#  (додаток опитує стан), і відповідь каже busy, job (check|apply), checked_at і чим скінчилось
#  останнє оновлення (apply: ok, msg). ota_apply чекає, поки скінчиться перевірка, і каже started.
# ══════════════════════════════════════════════════════════════════════════════
_OTA_LOCK = threading.Lock()
_OTA_FRESH = 20
_ota.update(job='', checked_at=0.0, apply=None)


def _ota_check():
    if _ota['busy']:
        return False
    _ota.update(busy=True, job='check', status=T('upd_checking'))

    def _w():
        with _OTA_LOCK:
            try:
                avail, lv, rv = updater.update_available()
                _ota['local'] = lv; _ota['remote'] = rv; _ota['avail'] = avail; _ota['checked'] = True
                if rv is None:
                    _ota['status'] = T('upd_offline') if not _net_online() else 'Репо ще без VERSION'
                elif avail:
                    _ota['status'] = f"{T('upd_avail')}: {rv}"
                else:
                    _ota['status'] = T('upd_uptodate')
            except Exception as e:
                _ota['status'] = str(e)[:80]
            finally:
                _ota['checked_at'] = time.time()
                if _ota.get('job') == 'check':          # оновлення, що чекає на цю перевірку, лишає busy
                    _ota.update(busy=False, job='')
    threading.Thread(target=_w, daemon=True).start()
    return True


def _ota_apply(what='all'):
    if _ota.get('job') == 'apply':
        return False
    _ota.update(busy=True, job='apply', apply=None, status='Готую оновлення…')

    def _w():
        with _OTA_LOCK:                                  # перевірка, що саме йде, спершу скінчиться
            ok, msg = False, ''
            try:
                ok, msg = updater.download_and_apply(what, log=lambda m: _ota.__setitem__('status', m))
            except Exception as e:
                msg = str(e)[:80]
            _ota['status'] = msg
            _ota['apply'] = {'ok': bool(ok), 'msg': msg, 'what': what, 'ts': round(time.time(), 1)}
            if not (ok and what == 'all'):
                _ota.update(busy=False, job='')
                return
            _ota['status'] = 'Оновлено ✓ Перезапуск…'   # busy лишається до перезапуску
        time.sleep(1.5)
        _after_update()
    threading.Thread(target=_w, daemon=True).start()
    return True


def _ota_info(**extra):
    a = _ota.get('apply')
    d = {'status': _ota.get('status'), 'local': _ota.get('local'), 'remote': _ota.get('remote'),
         'avail': bool(_ota.get('avail')), 'busy': bool(_ota.get('busy')), 'job': _ota.get('job') or '',
         'checked_at': round(_ota.get('checked_at') or 0, 1), 'apply': dict(a) if a else None}
    d.update(extra)
    return d


_hook_action_v707 = HOOKS.get('action')


def _hook_action(name):
    if name == 'ota_check':
        t0 = time.time()
        if not _ota['busy'] and t0 - (_ota.get('checked_at') or 0) > _OTA_FRESH:
            _ota_check()
        while _ota.get('job') == 'check' and time.time() - t0 < 2.5:    # коротко дочекатись свіжої відповіді
            time.sleep(0.1)
        return _ota_info()
    if name == 'ota_apply':
        return _ota_info(started=_ota_apply('all'))
    return _hook_action_v707(name) if _hook_action_v707 else None


HOOKS['action'] = _hook_action
# ── v7.08: якість повітря з газового датчика мітки (BME68x): опір, індекс IAQ і eCO₂ (оцінка) ──────
_IAQ_UK = ((50, 'добре'), (100, 'помірно'), (150, 'гірше'), (200, 'погано'), (300, 'дуже погано'), (501, 'шкідливо'))
_IAQ_EN = ((50, 'good'), (100, 'moderate'), (150, 'fair'), (200, 'poor'), (300, 'very poor'), (501, 'unhealthy'))


def iaq_word(iaq, uk=True):
    for lim, w in (_IAQ_UK if uk else _IAQ_EN):
        if iaq <= lim:
            return w
    return ''


_ext_vals_line_v707 = _ext_vals_line


def _ext_vals_line(v):
    uk = _uk()
    s = _ext_vals_line_v707(v)
    extra = []
    if v.get('iaq') is not None:
        extra.append(f"IAQ {int(v['iaq'])} {iaq_word(v['iaq'], uk)}")
        if v.get('eco2') is not None:
            extra.append(f"eCO₂ ~{int(v['eco2'])} ppm")
    elif v.get('iaq_acc') == 0:
        c = v.get('iaq_cal') or 0
        extra.append(f'IAQ калібрується {c}%' if uk else f'IAQ calibrating {c}%')
    if v.get('gas_resistance') is not None:
        extra.append(f"газ {v['gas_resistance'] / 1000:.0f} кОм" if uk else f"gas {v['gas_resistance'] / 1000:.0f} kΩ")
    return '  '.join(t for t in [s] + extra if t)


# ══════════════════════════════════════════════════════════════════════════════
#  v7.12 — «Своя розкладка» фоторамки (photo_style=grid). Екран — сітка 32×18 клітинок
#  (40×40 px); photo_grid — JSON-список віджетів, кожен у своєму прямокутнику сітки:
#    {"k":"clock"|"date"|"wx"|"val"|"alerts", "x":0..31, "y":0..17, "w":1..32, "h":1..18,
#     "v": ключ даних (val): temperature, humidity, pressure, co2, voc_index, nox_index, pm2_5, pm10,
#          outdoor, tag_<MAC>;
#     "f": що з «Надворі»/мітки: t | feels | hum | p;
#     "s": джерело «Надворі» й погоди: auto (мітка, інакше інтернет) | tag | net | icon (лише значок);
#     "l": 0/1 підпис, "a": l|c|r вирівнювання (без нього — за місцем), "p": 0/1 напівпрозора панель}
#  Розмір тексту — за розміром прямокутника: більший прямокутник = більші цифри. Розставляє
#  (перетягуванням) додаток; станція лише малює. Підпис фото — як і раніше, photo_caption_pos.
# ══════════════════════════════════════════════════════════════════════════════
import json as _json_v712

PG_COLS, PG_ROWS = 32, 18
PG_DEFAULT = ('[{"k":"clock","x":1,"y":1,"w":8,"h":3},{"k":"date","x":1,"y":4,"w":5,"h":1},'
              '{"k":"wx","s":"auto","x":6,"y":4,"w":3,"h":1},'
              '{"k":"val","v":"temperature","x":26,"y":15,"w":5,"h":2,"l":1},'
              '{"k":"val","v":"co2","x":20,"y":15,"w":6,"h":2,"l":1},'
              '{"k":"alerts","x":6,"y":15,"w":14,"h":2}]')
_PG_F = {'t': 'temperature', 'feels': 'feels', 'hum': 'humidity', 'p': 'pressure'}
_PG_ERR = [0.0]


def _pf_style():
    s = db.get_setting('photo_style', 'classic')
    return s if s in ('mini', 'grid') else 'classic'


def _pg_widgets():
    raw = db.get_setting('photo_grid', '') or PG_DEFAULT
    try:
        lst = _json_v712.loads(raw)
    except Exception:
        lst = _json_v712.loads(PG_DEFAULT)
    out = []
    for w in lst if isinstance(lst, list) else []:
        if not isinstance(w, dict) or w.get('k') not in ('clock', 'date', 'wx', 'val', 'alerts'):
            continue
        try:
            x = max(0, min(PG_COLS - 1, int(w.get('x', 0))))
            y = max(0, min(PG_ROWS - 1, int(w.get('y', 0))))
            ww = max(1, min(PG_COLS - x, int(w.get('w', 4))))
            hh = max(1, min(PG_ROWS - y, int(w.get('h', 2))))
        except (TypeError, ValueError):
            continue
        out.append(dict(w, x=x, y=y, w=ww, h=hh))
    return out


def _pg_area(x0):
    """Прямокутник, на який лягає сітка. Коли збоку відкрита панель керування — праворуч від неї."""
    if x0 > 60:                 # між верхнім і нижнім рядами кнопок, зменшено
        return pygame.Rect(x0 + 16, 146, C.W - x0 - 32, C.H - 146 - 96)
    return pygame.Rect(0, 0, C.W, C.H)


def _pg_rect(w, area):
    cw, ch = area.w / PG_COLS, area.h / PG_ROWS
    r = pygame.Rect(round(area.x + w['x'] * cw), round(area.y + w['y'] * ch),
                    round(w['w'] * cw), round(w['h'] * ch))
    return r.inflate(-8, -4)


def _pg_align(w):
    a = w.get('a')
    if a in ('l', 'c', 'r'):
        return a
    c = w['x'] + w['w'] / 2
    return 'l' if c < PG_COLS / 3 else ('r' if c > PG_COLS * 2 / 3 else 'c')


def _pg_font(txt, maxw, maxh, bold=False):
    """Найбільший шрифт, з яким txt вміщається в maxw × maxh."""
    size = max(10, int(maxh / 1.2))
    f = _wf(size, bold)
    while size > 10 and (f.size(txt)[0] > maxw or f.get_height() > maxh * 1.08):
        size = max(10, int(size * min(0.94, maxw / max(1, f.size(txt)[0]))))
        f = _wf(size, bold)
    return f


def _pg_x(r, tw, a):
    return r.x if a == 'l' else (r.right - tw if a == 'r' else r.centerx - tw // 2)


def _pg_deg(v):
    return f'{wx.temp_convert(v, db.get_setting("temp_unit", "c")):.0f}°'.replace('-', '−')


def _pg_outdoor(src):
    """(t, h, p, feels) надворі: мітка «Надворі» або погода з інтернету; None — немає даних."""
    if src in ('auto', 'tag') and _outdoor_live():
        t, h = _outdoor.get('temperature'), _outdoor.get('humidity')
        return t, h, _outdoor.get('pressure'), feels_like(t, h, _wind_kmh())
    if src in ('auto', 'net', 'icon'):
        ic = _inet_cur()
        if ic:
            c = ic[0]
            t, h = c.get('temp'), c.get('hum')
            f = c.get('feels') if c.get('feels') is not None else feels_like(t, h, _wind_kmh())
            return t, h, c.get('pressure'), f
    return None


def _pg_val(w):
    """(підпис, значення, колір) для віджета val або None, коли даних нема."""
    uk = _uk()
    v, fld = w.get('v', 'temperature'), w.get('f', 't')
    if v == 'outdoor' or (isinstance(v, str) and v.startswith('tag_')):
        if v == 'outdoor':
            name = 'Надворі' if uk else 'Outdoor'
            d = _pg_outdoor(w.get('s', 'auto'))
            if not d:
                return None
            t, h, p, fe = d
            outdoor = True
        else:
            m = _ext_mod()
            tg = next((x for x in (m.live_tags() if m else []) if _tag_key(x['mac']) == v), None)
            if not tg:
                return None
            vals = tg.get('vals') or {}
            t, h, p = vals.get('temperature'), vals.get('humidity'), vals.get('pressure')
            name = _pf_tag_name(tg, tg.get('title') or '', tg['mac'], uk)
            outdoor = tg.get('kind') == 'outdoor'
            fe = feels_like(t, h, _wind_kmh()) if outdoor else None
        tu = db.get_setting('temp_unit', 'c')
        if fld == 'feels':
            if fe is None:
                return None
            return (('Відчувається' if uk else 'Feels like') if v == 'outdoor'
                    else f'{name} · ' + ('відчув.' if uk else 'feels')), _pg_deg(fe), _feels_col(fe)
        if fld == 'hum':
            return (None if h is None else (f'{name} · ' + ('вологість' if uk else 'humidity'), f'{h:.0f}%', C.CYAN))
        if fld == 'p':
            if p is None:
                return None
            try:
                pv = wx.pressure_convert(p, db.get_setting('pressure_unit', 'hpa'))
            except Exception:
                pv = p
            return f'{name} · ' + ('тиск' if uk else 'pressure'), f'{pv:.0f} {pressure_unit_lbl()}', C.BLUE
        if t is None:
            return None
        return name, f'{wx.temp_convert(t, tu):.1f}{temp_unit()}', C.ORANGE if outdoor else C.WHITE
    if v not in PF_SENSOR_KEYS:
        return None
    g = globals()
    keep = g['_pf_sel_keys']
    g['_pf_sel_keys'] = lambda: [v]
    try:
        got = _pf_items_v66()
    finally:
        g['_pf_sel_keys'] = keep
    if not got:
        return None
    _k, lab, val, col = got[0]
    return lab, val, col


def _pg_panel(r):
    sf = pygame.Surface(r.inflate(16, 8).size, pygame.SRCALPHA)
    pygame.draw.rect(sf, (8, 12, 22, 150), sf.get_rect(), border_radius=14)
    screen.blit(sf, (r.x - 8, r.y - 4))


def _pg_text_line(r, parts, a):
    """Один рядок із частин [(текст, колір, відносний розмір, жирний)] у прямокутнику r."""
    gap = 0.3
    size = max(10, int(r.h / 1.2))
    for _ in range(30):
        fs = [_wf(max(9, int(size * rel)), b) for _t, _c, rel, b in parts]
        sp = int(size * gap)
        tw = sum(f.size(t)[0] for f, (t, _c, _r, _b) in zip(fs, parts)) + sp * (len(parts) - 1)
        if (tw <= r.w and fs[0].get_height() <= r.h * 1.08) or size <= 10:
            break
        size = max(10, int(size * min(0.94, r.w / max(1, tw))))
    x = _pg_x(r, tw, a)
    out = []
    for f, (t, c, _rel, _b) in zip(fs, parts):
        out.append(_soft_text(t, f, c, x, r.centery + 1, 'ml'))
        x += f.size(t)[0] + sp
    return out


def _pg_draw_val(w, r, a):
    it = _pg_val(w)
    if not it:
        return []
    lab, val, col = it
    show_lab = str(w.get('l', 1)) != '0' and lab
    if show_lab and w['h'] >= 3:
        lh = max(12, int(r.h * 0.28))
        lr = pygame.Rect(r.x, r.y, r.w, lh)
        vr = pygame.Rect(r.x, r.y + lh, r.w, r.h - lh)
        lf = _pg_font(lab, lr.w, lr.h)
        vf = _pg_font(val, vr.w, vr.h, True)
        return [_soft_text(lab, lf, C.TEXT, _pg_x(lr, lf.size(lab)[0], a), lr.bottom, 'bl'),
                _soft_text(val, vf, col, _pg_x(vr, vf.size(val)[0], a), vr.centery, 'ml')]
    if show_lab:
        return _pg_text_line(r, [(lab, C.TEXT, 0.62, False), (val, col, 1.0, True)], a)
    f = _pg_font(val, r.w, r.h, True)
    return [_soft_text(val, f, col, _pg_x(r, f.size(val)[0], a), r.centery, 'ml')]


def _pg_draw_wx(w, r, a):
    src = w.get('s', 'auto')
    ic = _inet_cur()
    icon = wx.wmo_icon(ic[0].get('code')) if ic else None
    tt = ''
    if src != 'icon':
        d = _pg_outdoor(src)
        if d and d[0] is not None:
            tt = _pg_deg(d[0])
    if not icon and not tt:
        return []
    isz = r.h if not tt else min(r.h, int(r.w * 0.45))
    f = _pg_font(tt, max(10, r.w - (isz + 8 if icon else 0)), r.h, True) if tt else None
    tw = (isz if icon else 0) + ((f.size(tt)[0] + (8 if icon else 0)) if tt else 0)
    x = _pg_x(r, tw, a)
    out = []
    if icon:
        GUI.wx_icon(screen, x + isz // 2, r.centery, int(isz * 0.55), icon)
        out.append(pygame.Rect(x, r.centery - isz // 2, isz, isz))
        x += isz + 8
    if tt:
        out.append(_soft_text(tt, f, C.WHITE, x, r.centery + 1, 'ml'))
    return out


def _pg_draw_alerts(r, a):
    al = _pf_alerts3()
    if not al:
        return []
    f = _wf(max(14, min(28, int(PG_ROW_PX() * 0.5))), True)
    hgt = f.get_height() + 16
    out, x, y, row = [], r.x, r.y, []
    items = [(full if f.size(full)[0] + hgt + 18 <= r.w else short, col) for short, full, col in al]
    rows, cur, cw = [], [], 0
    for t, c in items:
        tw = f.size(t)[0] + hgt + 18
        if cur and cw + 10 + tw > r.w:
            rows.append((cur, cw)); cur, cw = [], 0
        cur.append((t, c, tw)); cw += (10 if cw else 0) + tw
    if cur:
        rows.append((cur, cw))
    for cur, cw in rows:
        if y + hgt > r.bottom + 4 and out:
            break
        x = _pg_x(r, cw, a)
        for t, c, tw in cur:
            out.append(_pf_pill2(t, c, x, y, f, 'l', True))
            x += tw + 10
        y += hgt + 6
    return out


def PG_ROW_PX():
    return C.H / PG_ROWS


def _pg_draw(x0):
    area = _pg_area(x0)
    now = datetime.now()
    rects, clock_r = [], []
    for w in _pg_widgets():
        r = _pg_rect(w, area)
        a = _pg_align(w)
        k = w['k']
        try:
            panel = str(w.get('p', 0)) == '1'
            if panel:                      # панель — під текстом: малюємо, лише коли є що показати
                if (k == 'val' and not _pg_val(w)) or (k == 'alerts' and not _pf_alerts3()):
                    continue
                _pg_panel(r)
            if k == 'clock':
                t = _pf_time_str(now)
                f = _pg_font(t, r.w, r.h * 1.12, True)
                got = [_soft_text(t, f, C.WHITE, _pg_x(r, f.size(t)[0], a), r.centery, 'ml')]
                clock_r += got
            elif k == 'date':
                t = _pf_mini_date(now) if db.get_setting('photo_date_fmt', 'full') != 'off' else \
                    f'{now.day} {_PF_MON[0 if _uk() else 1][now.month - 1]}'
                f = _pg_font(t, r.w, r.h, True)
                got = [_soft_text(t, f, C.WHITE, _pg_x(r, f.size(t)[0], a), r.centery, 'ml')]
                clock_r += got
            elif k == 'wx':
                got = _pg_draw_wx(w, r, a)
            elif k == 'val':
                got = _pg_draw_val(w, r, a)
            else:
                got = _pg_draw_alerts(r, a)
            rects += got
        except Exception as e:
            if time.time() - _PG_ERR[0] > 60:
                _PG_ERR[0] = time.time()
                print('photo grid:', k, e)
    return clock_r, rects


_pf_info_v712 = _pf_info


def _pf_info(x0=40):
    if _pf_style() != 'grid':
        return _pf_info_v712(x0)
    try:
        _lp_reg('pf_all', (0, 0, C.W, C.H))
    except Exception:
        pass
    try:
        cr, rr = _pg_draw(x0) if db.get_setting('photo_info', '1') != '0' else ([], [])
    except Exception as e:
        print('photo grid:', e)
        cr, rr = [], []
    _PF['busy'] = [pygame.Rect(r) for r in rr]
    if x0 <= 60:
        try:
            _pa_draw_caption()
        except Exception as e:
            print('photo caption:', e)


# меню → Фоторамка → картка «Годинник»: третій стиль «Своя» (розкладку задають у додатку)
_draw_menu_photo_v712 = _draw_menu_photo


def _draw_menu_photo():
    _draw_menu_photo_v712()
    uk = _uk()
    x, y, w = 150 + 540, 154, 1100 - 540
    _menu_buttons_v14[:] = [b for b in _menu_buttons_v14 if not b[0].startswith(('set:photo_info_pos:',
                                                                                   'set:photo_style:'))]
    fill_rect(screen, C.BG, pygame.Rect(x - 4, y - 4, w + 8, 112))
    _v12_card((x, y, w, 104), 'Годинник' if uk else 'Clock', C.PURPLE)
    st = _pf_style()
    _seg_toggle(x + 18, y + 48, 336, 44, [('classic', 'Звичайний' if uk else 'Classic'),
                                         ('mini', 'Фоторамка' if uk else 'Frame'),
                                         ('grid', 'Своя' if uk else 'Custom')], st, 'set:photo_style')
    if st == 'grid':
        text_at(screen, 'Розставляйте в додатку' if uk else 'Arrange in the app', GUI.fit_font(
            'Розставляйте в додатку', w - 380, 18, False, minsize=11), C.MUTED, x + 364, y + 70, 'ml')
    else:
        _seg_toggle(x + 364, y + 48, w - 374, 44, [('tl', '↖'), ('tr', '↗'), ('bl', '↙'), ('br', '↘')],
                    _pf_pos(), 'set:photo_info_pos')


_pf_lp_rows_v712 = _pf_lp_rows


def _pf_lp_rows(eid):
    sp = _pf_lp_rows_v712(eid)
    if eid not in ('pf_clock', 'pf_all') or not sp:
        return sp
    uk = _uk()
    title, rows = sp
    rows = [(lab, key, (opts + [('grid', 'Своя' if uk else 'Custom')] if key == 'photo_style' else opts),
             (_pf_style() if key == 'photo_style' else cur)) for lab, key, opts, cur in rows]
    return title, rows



# ══════════════════════════════════════════════════════════════════════════════
#  v7.15 — «Простий режим» (дизайн «Амбієнт», обговорено з користувачем 2026-12-20):
#  • бокова панель: Головна · Налаштування · Фоторамка · Простий режим · Про пристрій
#    (Графіки, Дані, «Підключити телефон» і «Вийти» прибрано; QR — Меню → Додаток,
#    графік — тап по числу, «Вийти» — у «Про пристрій» з підтвердженням);
#  • simple_mode=1 → екрани по черзі: amb_air «Повітря» і amb_wx «Метеостанція»;
#    колір фону = стан повітря / погода й час доби; великий годинник на кожному;
#    якщо з повітрям проблема — авто-перемикання тримає «Повітря»;
#  • night_clock=1 → у нічні години (night_from…night_to) тьмяний теплий годинник;
#    дотик показує звичайний екран на wake_sec.
# ══════════════════════════════════════════════════════════════════════════════
import math as _m713
import os
from datetime import timedelta

AMB_SCREENS = ['amb_air', 'amb_wx']
_SCREEN_NAMES['amb_air'] = 'Повітря (простий)'
_SCREEN_NAMES['amb_wx'] = 'Метеостанція (простий)'
i18n._TR.setdefault('nav_simple', ('Простий режим', 'Simple mode'))
_AMB = {'bg': {}, 'last_switch': 0.0, 'night_wake': 0.0, 'exit_ask': 0.0, 'omm': {}}
_A_GREEN, _A_YEL, _A_ORA, _A_RED = (61, 220, 151), (245, 196, 69), (255, 138, 61), (255, 92, 108)


def _simple_on():
    return db.get_setting('simple_mode', '0') == '1'


def _afont(size, bold=False, light=False):
    """Шрифт для простого режиму: light — тонкий (якщо є в системі), інакше звичайний."""
    k = ('amb', size, bold, light)
    f = _WF.get(k)
    if f is None:
        if light:
            for name in ('dejavusansextralight', 'dejavusanslight', 'notosanslight', 'robotolight', 'freesans'):
                try:
                    p = pygame.font.match_font(name)
                    if p and ('light' in p.lower() or name == 'freesans'):
                        f = pygame.font.Font(p, size); break
                except Exception:
                    pass
        f = f or _wf(size, bold)
        _WF[k] = f
    return f


def _atext(s, size, col, x, y, a='tl', bold=False, light=False, alpha=None):
    f = _afont(size, bold, light)
    img = f.render(str(s), True, col)
    if alpha is not None:
        img.set_alpha(alpha)
    r = img.get_rect()
    setattr(r, {'tl': 'topleft', 'tr': 'topright', 'ml': 'midleft', 'mr': 'midright', 'mc': 'center',
                'bl': 'bottomleft', 'br': 'bottomright', 'tc': 'midtop', 'bc': 'midbottom'}[a], (x, y))
    screen.blit(img, r)
    return r


def _mix(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def _amb_bg(top, bottom, glow):
    """Градієнт + м'яке світіння (кеш; малюється в 1/4 розміру й масштабується)."""
    key = (top, bottom, glow)
    s = _AMB['bg'].get(key)
    if s is None:
        w, h = C.W // 4, C.H // 4
        small = pygame.Surface((w, h))
        gx, gy, gr = int(w * 0.82), int(-h * 0.15), int(w * 0.42)
        for y in range(h):
            for x in range(w):
                t = min(1.0, max(0.0, (y / h) * 0.8 + (x / w) * 0.2))
                c = _mix(top, bottom, t)
                d = _m713.hypot(x - gx, y - gy) / gr
                if d < 1 and glow:
                    k = (1 - d) ** 2 * 0.45
                    c = _mix(c, glow, k)
                small.set_at((x, y), c)
        s = pygame.transform.smoothscale(small, (C.W, C.H))
        if len(_AMB['bg']) > 12:
            _AMB['bg'].clear()
        _AMB['bg'][key] = s
    screen.blit(s, (0, 0))


def _glass(rect, alpha=22, radius=20, col=(255, 255, 255)):
    r = pygame.Rect(rect)
    sf = pygame.Surface(r.size, pygame.SRCALPHA)
    pygame.draw.rect(sf, col + (alpha,), sf.get_rect(), border_radius=radius)
    screen.blit(sf, r.topleft)
    return r


def _chips(items, x, y, size=21, gap=12, maxw=None):
    """items: [[(текст, колір, bold), ...], ...] — пігулки в ряд. Повертає праву межу."""
    for parts in items:
        w = sum(_afont(size, b).size(t)[0] for t, _c, b in parts) + 36
        if maxw is not None and x + w > maxw:
            break
        _glass((x, y, w, size + 26), 26, (size + 26) // 2)
        xx = x + 18
        for t, c, b in parts:
            r = _atext(t, size, c, xx, y + (size + 26) // 2, 'ml', bold=b)
            xx = r.right
        x += w + gap
    return x


def _clock_big(col=(255, 255, 255)):
    now = datetime.now()
    r = _atext(now.strftime('%H:%M'), 140, col, C.W - 50, 14, 'tr', light=True)   # v7.18: крупніший
    MAIN_RECTS['__amb_clock__'] = r
    return r


def _date_line(now, uk):
    wd = i18n.weekdays()[now.weekday()]
    mon_uk = ('січня', 'лютого', 'березня', 'квітня', 'травня', 'червня', 'липня', 'серпня', 'вересня',
              'жовтня', 'листопада', 'грудня')
    if uk:
        return f'{wd}, {now.day} {mon_uk[now.month - 1]}'
    return f"{wd}, {now.strftime('%d %b')}"


def _page_dots(i, n, col=(255, 255, 255)):
    x = C.W // 2 - (n * 16 + 16) // 2
    for k in range(n):
        w = 24 if k == i else 8
        sf = pygame.Surface((w, 8), pygame.SRCALPHA)
        pygame.draw.rect(sf, col + (170 if k == i else 60,), sf.get_rect(), border_radius=4)
        screen.blit(sf, (x, C.H - 24))
        x += w + 8


# ── Оцінка повітря: рівень 0 добре / 1 увага / 2 погано ───────────────────────
def _lvl(key, v):
    if v is None:
        return 0
    if key == 'humidity':
        return 1 if (v < 30 or v > 65) else 0
    th = _ZONE_THRESHOLDS.get(key)
    if not th:
        return 0
    return 0 if v < th[0] else (1 if v < th[1] else 2)


def _lvl_col(l):
    return (_A_GREEN, _A_YEL, _A_ORA)[max(0, min(2, l))]


def _co2_rise_min():
    """Скільки хвилин CO₂ безперервно росте (за останню годину), або 0."""
    try:
        rows = [(ts, v) for ts, v in db.query('co2', 1) if v is not None]
        if len(rows) < 4:
            return 0
        now_v = rows[-1][1]
        start = rows[-1][0]
        for ts, v in reversed(rows):
            if v <= now_v - 150:
                break
            start = ts
        lo = min(v for ts, v in rows if ts >= start)
        return int((rows[-1][0] - start) // 60) if now_v - lo > 120 else 0
    except Exception:
        return 0


def _air_verdict(uk=True):
    """(рівень, заголовок, рядок1, рядок2_жирний)."""
    co2, pm, voc, hum = cget('co2'), cget('pm2_5'), cget('voc_index'), cget('humidity')
    cand = []
    lc = _lvl('co2', co2)
    if lc:
        mins = _co2_rise_min()
        l1 = (f'CO₂ {co2:.0f} ppm' + (f', росте вже {mins} хв.' if mins >= 10 else '.')) if uk else f'CO₂ {co2:.0f} ppm.'
        cand.append((lc, 3, 'Задушливо' if lc == 2 else 'Трохи задушливо',
                     l1, 'Відкрийте вікно на 5–10 хв.' if lc == 2 else 'Варто провітрити.'))
    lp = _lvl('pm2_5', pm)
    if lp:
        cand.append((lp, 2, 'Пил у повітрі', f'PM2.5 {pm:.0f} мкг/м³.', 'Зачиніть вікна, увімкніть очищувач.'))
    lv = _lvl('voc_index', voc)
    if lv:
        cand.append((lv, 1, 'Є запахи', 'Леткі речовини вище норми.', 'Провітріть кімнату.'))
    if hum is not None and hum < 30:
        cand.append((1, 0, 'Сухо', f'Вологість {hum:.0f}%.', 'Увімкніть зволожувач.'))
    elif hum is not None and hum > 65:
        cand.append((1, 0, 'Волого', f'Вологість {hum:.0f}%.', 'Провітріть, щоб не було цвілі.'))
    if not uk:
        cand = [(l, p, {'Задушливо': 'Stuffy', 'Трохи задушливо': 'A bit stuffy', 'Пил у повітрі': 'Dusty air',
                        'Є запахи': 'Odours', 'Сухо': 'Dry air', 'Волого': 'Humid'}.get(h, h), a, b)
                for l, p, h, a, b in cand]
    if cand:
        cand.sort(key=lambda c: (-c[0], -c[1]))
        l, _p, h, a, b = cand[0]
        return l, h, a, b
    past = _strip_note()
    return 0, ('Повітря чисте' if uk else 'Air is clean'), ('Усе в нормі.' if uk else 'All good.') + \
        (f' {past}' if past and uk else ''), ''


_STRIP = {'t': 0.0, 'v': []}


def _air_strip(n=48, hours=24):
    """Рівні повітря за добу: n слотів (0/1/2 або None — немає даних). Кеш 60 с."""
    if time.time() - _STRIP['t'] < 60 and len(_STRIP['v']) == n:
        return _STRIP['v']
    now = time.time(); t0 = now - hours * 3600; step = hours * 3600 / n
    lv = [None] * n
    for key in ('co2', 'pm2_5', 'voc_index'):
        try:
            off = _cal(key) if '_cal' in globals() else 0.0
            for ts, v in db.query(key, hours):
                if v is None or ts < t0:
                    continue
                i = min(n - 1, int((ts - t0) // step))
                l = _lvl(key, v + off)
                lv[i] = l if lv[i] is None else max(lv[i], l)
        except Exception:
            pass
    _STRIP.update(t=time.time(), v=lv)
    return lv


def _strip_note():
    """«Зранку о 7:00 було задушливо — провітрили, допомогло.» за сьогодні або ''."""
    lv = _air_strip()
    now = datetime.now()
    step = 24 * 3600 / len(lv)
    midnight = now.replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    t0 = time.time() - 24 * 3600
    worst = None
    for i, l in enumerate(lv[:-2]):
        ts = t0 + i * step
        if l == 2 and ts >= midnight:
            worst = ts
            break
    if worst is None:
        return ''
    h = datetime.fromtimestamp(round(worst / 1800) * 1800)
    part = 'Зранку' if h.hour < 12 else ('Вдень' if h.hour < 18 else 'Ввечері')
    if h.hour < 5:
        part = 'Вночі'
    return f'{part} о {h.strftime("%H:%M")} було задушливо — потім стало краще.'


def _rooms_line(uk):
    """[(назва, темп, примітка, колір)] кімнатних міток (без «Надворі»)."""
    m = _ext_mod()
    out = []
    try:
        for t in (m.live_tags() if m else []):
            if t.get('outdoor') or t.get('kind') == 'outdoor':
                continue
            v = t.get('vals') or {}
            nm = t.get('room') or t.get('title') or (('мітка ' if uk else 'tag ') + t['mac'].replace(':', '')[-4:])   # v7.29: без «AirSens-…»
            tv = v.get('temperature')
            note, col = '', None
            hv = v.get('humidity')
            if hv is not None and hv < 30:
                note, col = ('сухо' if uk else 'dry'), _A_YEL
            elif hv is not None and hv > 65:
                note, col = ('волого' if uk else 'humid'), _A_YEL
            if v.get('co2') is not None and _lvl('co2', v['co2']):
                note, col = ('задушливо' if uk else 'stuffy'), _lvl_col(_lvl('co2', v['co2']))
            if t.get('link') == 'lost':
                note, col = ('немає зв\'язку' if uk else 'no link'), (150, 160, 170)
            out.append((nm, tv, hv, note, col))
    except Exception as e:
        print('rooms line:', e)
    return out


def _out_tag():
    """Дані «Надворі»: dict(t, h, feels, name, src, age, batt, mac) або None."""
    uk = _uk()
    if _outdoor_live() and _outdoor.get('temperature') is not None:
        t = _outdoor.get('temperature'); h = _outdoor.get('humidity')
        mac = (db.get_setting('ext_mac', '') or '').upper()
        name = ''
        try:
            m = _ext_mod()
            for tg in (m.live_tags() if m else []):
                if tg.get('outdoor'):
                    # v7.36: назва з додатка («Тераса»), інакше місце («Балкон»); заводську «AirSens-…» не показуємо
                    name = tg.get('title') or tg.get('room') or ''
                    if name.casefold() in ('надворі', 'outdoor'):      # «Надворі» вже є в заголовку картки
                        name = ''
                    break
        except Exception:
            pass
        return {'t': t, 'h': h, 'feels': feels_like(t, h, _wind_kmh()), 'name': name, 'src': 'tag',
                'age': time.time() - _outdoor.get('ts', time.time()), 'batt': _outdoor.get('battery'), 'mac': mac}
    ic = _inet_cur()
    if ic:
        c, _d = ic
        return {'t': c.get('temp'), 'h': c.get('hum'),
                'feels': c.get('feels') if c.get('feels') is not None else feels_like(c.get('temp'), c.get('hum'), _wind_kmh()),
                'name': '', 'src': 'inet', 'age': None, 'batt': None, 'mac': ''}
    return None


def _tconv(v):
    return wx.temp_convert(v, db.get_setting('temp_unit', 'c')) if v is not None else None


def _deg(v, sign=False, dig=1):
    if v is None:
        return '—'
    v = _tconv(v)
    s = f'{v:+.{dig}f}' if sign else f'{v:.{dig}f}'
    return s.replace('-', '−') + '°'


def _tag_icon(cx, cy, col):
    for r in (9, 5):
        pygame.draw.arc(screen, col, (cx - r, cy - r, 2 * r, 2 * r), _m713.radians(20), _m713.radians(160), 2)
    pygame.draw.circle(screen, col, (cx, cy), 2)


def _home_icon(cx, cy, col):
    pygame.draw.lines(screen, col, True, [(cx - 8, cy - 1), (cx, cy - 8), (cx + 8, cy - 1), (cx + 8, cy + 8),
                                          (cx - 8, cy + 8)], 2)


# ══════════════════════════════════════════════════════════════════════════════
#  Екран «Повітря»
# ══════════════════════════════════════════════════════════════════════════════
def draw_amb_air():
    global MAIN_RECTS
    MAIN_RECTS = {}
    uk = _uk()
    lvl, head, l1, l2 = _air_verdict(uk)
    if lvl == 0:
        _amb_bg((15, 59, 50), (10, 21, 32), (61, 220, 151))
        sub, dim = (184, 216, 207), (169, 201, 192)
    elif lvl == 1:
        _amb_bg((58, 50, 18), (22, 20, 18), (245, 196, 69))
        sub, dim = (232, 220, 184), (212, 198, 160)
    else:
        _amb_bg((74, 36, 18), (20, 16, 18), (255, 138, 61))
        sub, dim = (230, 201, 184), (217, 185, 166)
    now = datetime.now()
    room = _station_room() or ('Вдома' if uk else 'Home')
    r = _atext(room, 24, (255, 255, 255), 56, 44, 'tl', bold=True)
    _atext(' · ' + _date_line(now, uk), 24, dim, r.right, 44, 'tl')
    _clock_big()
    # ліва колонка: температура в кімнаті + вологість + картка «Надворі»
    t = cget('temperature')
    tr = _atext(_v12_fmt(_tconv(t), 1) if t is not None else '—', 150, (238, 242, 250), 50, 160, 'tl', light=True)
    _atext('°', 64, (238, 242, 250), tr.right + 2, tr.top + 22, 'tl', light=True)
    MAIN_RECTS['temperature'] = tr
    h = cget('humidity')
    hr_ = _atext((f'вологість {h:.0f}%' if uk else f'humidity {h:.0f}%') if h is not None else '', 26, sub, 56, tr.bottom + 4, 'tl')
    if h is not None:
        MAIN_RECTS['humidity'] = hr_
    p = pressure_disp()                           # v7.30: тиск — у рядку під температурою (бокс — лише повітря)
    if p is not None:
        pv = _v12_fmt(p, _pdig()) + ' ' + _ptrend_arrow()
        pt = ((' · тиск ' if uk else ' · pressure ') if h is not None else ('тиск ' if uk else 'pressure ')) + pv
        if hr_.right + _afont(26).size(pt)[0] > 505:
            pt = (' · ' if h is not None else '') + pv
        MAIN_RECTS['pressure'] = _atext(pt, 26, sub, hr_.right, tr.bottom + 4, 'tl')
    o = _out_tag()
    if o and o.get('t') is not None:
        card = _glass((56, hr_.bottom + 18, 450, 138), 26, 20)
        lab = ('Надворі · ' + (o['name'] or ('мітка' if o['src'] == 'tag' else 'інтернет'))) if uk \
            else ('Outdoor · ' + (o['name'] or ('tag' if o['src'] == 'tag' else 'internet')))
        if o['src'] == 'tag':
            _tag_icon(card.x + 26, card.y + 28, dim)
        else:                                     # v7.30: значок інтернету замість порожнього місця
            _cell_icon('globe', card.x + 27, card.y + 28, dim, 0.8)
        _atext(lab, 20, dim, card.x + 44, card.y + 16, 'tl')
        vr = _atext(_deg(o['t']), 72, (238, 242, 250), card.x + 20, card.y + 44, 'tl')
        bits = []
        if o.get('h') is not None:
            bits.append(f"{o['h']:.0f}%")
        if o.get('feels') is not None:
            bits.append(('відч. ' if uk else 'feels ') + _deg(o['feels'], dig=0))
        _atext(' · '.join(bits), 24, sub, vr.right + 14, vr.bottom - 14, 'bl')
        MAIN_RECTS['__amb_out__'] = card
    # права колонка: вердикт, пояснення, пігулки
    x = 520
    hr2 = _atext(head, 64, (238, 242, 250), x, 196, 'tl', bold=True)
    yy = hr2.bottom + 8
    for ln in _amb_wrap(l1, 27, C.W - x - 60):
        _atext(ln, 30, sub, x, yy, 'tl'); yy += 38
    if l2:
        _atext(l2, 30, (255, 255, 255), x, yy, 'tl', bold=True); yy += 38
    co2, pm, voc = cget('co2'), cget('pm2_5'), cget('voc_index')
    W_ = (238, 242, 250)

    def cv(key, v, fmt):
        return (fmt.format(v) if v is not None else '—'), (_lvl_col(_lvl(key, v)) if _lvl(key, v) else W_)
    cells = []                                    # v7.30: один бокс-сітка 3×2 — зверху повітря, знизу кімнати
    for key, lab, v, ico, unit in (('co2', 'CO₂', co2, 'co2', 'ppm'),
                                   ('pm2_5', 'Пил' if uk else 'Dust', pm, 'dust', 'мкг/м³' if uk else 'µg/m³'),
                                   ('voc_index', 'VOC', voc, 'voc', '')):
        s, c = cv(key, v, '{:.0f}')
        if key == 'co2' and _lvl('co2', co2) and _co2_rise_min() >= 10:
            s += ' ↑'
        cells.append({'icon': ico, 'label': lab, 'value': s, 'vcol': c, 'extra': unit if v is not None else '', 'key': key})
    rooms = [_room_cell(*rw, key=f'__room{i}__', uk=uk) for i, rw in enumerate(_rooms_line(uk))]
    by = max(yy + 16, 348)
    _grid_box([(cells, 92), (rooms, 92)], x, by, C.W - x - 30, C.H - 176 - by, sub, dim)
    # смужка якості повітря за добу: стовпчики (v7.19, висота = наскільки гірше норми) або квадратики
    bars = (db.get_setting('amb_strip', 'bars') or 'bars') == 'bars'
    _atext('Якість повітря за добу' if uk else 'Air quality, 24 h', 22, dim, 56, C.H - (164 if bars else 124), 'tl')
    x0, x1 = 56, C.W - 56; gap = 3
    if bars:
        sc = _air_strip_score()
        n = len(sc); cw = (x1 - x0 - gap * (n - 1)) / n
        base, hmax = C.H - 76, 52
        for i, e in enumerate(sc):
            x = int(x0 + i * (cw + gap)); w = max(2, int(cw))
            if e is None:
                pygame.draw.rect(screen, (60, 72, 80), (x, base - 4, w, 4), border_radius=2)
                continue
            l, val = e
            h = int(6 + (hmax - 6) * min(3.0, val) / 3.0)
            pygame.draw.rect(screen, _lvl_col(l), (x, base - h, w, h), border_radius=3)
        MAIN_RECTS['co2#strip'] = pygame.Rect(x0, base - hmax - 6, x1 - x0, hmax + 12)
    else:
        lv = _air_strip()
        n = len(lv); cw = (x1 - x0 - gap * (n - 1)) / n
        for i, l in enumerate(lv):
            col = (60, 72, 80) if l is None else _lvl_col(l)
            pygame.draw.rect(screen, col, (int(x0 + i * (cw + gap)), C.H - 92, max(2, int(cw)), 16), border_radius=3)
        MAIN_RECTS['co2#strip'] = pygame.Rect(x0, C.H - 100, x1 - x0, 32)
    t0 = datetime.fromtimestamp(time.time() - 24 * 3600)
    for k, lab in enumerate([t0.strftime('%H:00'), '', '', '', 'зараз' if uk else 'now']):
        xx = x0 + (x1 - x0) * k / 4
        if k in (1, 2, 3):
            lab = (t0 + timedelta(hours=6 * k)).strftime('%H:00')
        _atext(lab, 22, dim, xx, C.H - 70, 'tl' if k == 0 else ('tr' if k == 4 else 'tc'))
    _page_dots(AMB_SCREENS.index('amb_air'), len(AMB_SCREENS))
    _amb_overlay()
    pygame.display.update()


def _amb_wrap(s, size, maxw):
    words, out, cur = (s or '').split(), [], ''
    f = _afont(size)
    for w in words:
        t = (cur + ' ' + w).strip()
        if f.size(t)[0] > maxw and cur:
            out.append(cur); cur = w
        else:
            cur = t
    if cur:
        out.append(cur)
    return out[:3]


def _ptrend_arrow():
    try:
        rows = [v for _ts, v in db.query('pressure', 3) if v is not None]
        if len(rows) >= 2:
            d = rows[-1] - rows[0]
            return '↑' if d > 1 else ('↓' if d < -1 else '→')
    except Exception:
        pass
    return '→'


def _amb_overlay():
    """Бокова панель або «язичок» — як на інших екранах."""
    if _ui_shown[0] or not _auto_hide_enabled():
        _sidebar('__main__')
    else:
        _pull_tab()


# ══════════════════════════════════════════════════════════════════════════════
#  Екран «Метеостанція»
# ══════════════════════════════════════════════════════════════════════════════
_WMO_UK = [((0,), 'Ясно', 'Clear'), ((1,), 'Переважно ясно', 'Mostly clear'), ((2,), 'Мінлива хмарність', 'Partly cloudy'),
           ((3,), 'Хмарно', 'Cloudy'), ((45, 48), 'Туман', 'Fog'), ((51, 53, 55, 56, 57), 'Мряка', 'Drizzle'),
           ((61, 63, 66, 80, 81), 'Дощ', 'Rain'), ((65, 67, 82), 'Злива', 'Heavy rain'),
           ((71, 73, 77, 85), 'Сніг', 'Snow'), ((75, 86), 'Снігопад', 'Heavy snow'),
           ((95, 96, 99), 'Гроза', 'Thunderstorm')]


def _wmo_text(code, uk):
    try:
        c = int(code)
    except Exception:
        return ''
    for cs, u, e in _WMO_UK:
        if c in cs:
            return u if uk else e
    return ''


def _wmo_kind(code):
    try:
        c = int(code)
    except Exception:
        return 'cloud'
    if c == 0:
        return 'clear'
    if c in (1, 2):
        return 'partly'
    if c in (45, 48):
        return 'fog'
    if c in (71, 73, 75, 77, 85, 86):
        return 'snow'
    if c in (95, 96, 99):
        return 'storm'
    if c >= 51:
        return 'rain'
    return 'cloud'


def _wx_ico(cx, cy, s, code, day=True):
    """Іконка погоди: сонце/місяць, хмара, дощ, сніг, туман, гроза."""
    k = _wmo_kind(code)
    sun, moon, cloud = (255, 211, 107), (220, 229, 255), (195, 208, 226)
    if k in ('clear', 'partly'):
        ox, oy = (cx - s * 0.22, cy - s * 0.18) if k == 'partly' else (cx, cy)
        r = s * (0.24 if k == 'partly' else 0.3)
        if day:
            pygame.draw.circle(screen, sun, (int(ox), int(oy)), int(r))
            for a in range(8):
                an = a * _m713.pi / 4
                pygame.draw.line(screen, sun, (ox + _m713.cos(an) * r * 1.35, oy + _m713.sin(an) * r * 1.35),
                                 (ox + _m713.cos(an) * r * 1.75, oy + _m713.sin(an) * r * 1.75), max(2, int(s / 16)))
        else:
            pygame.draw.circle(screen, moon, (int(ox), int(oy)), int(r * 1.2))
            bg = screen.get_at((int(ox + r * 0.9), int(oy - r * 0.9)))
            pygame.draw.circle(screen, bg, (int(ox + r * 0.55), int(oy - r * 0.45)), int(r * 1.0))
    if k in ('partly', 'cloud', 'rain', 'snow', 'storm', 'fog'):
        dy = s * 0.08 if k != 'partly' else s * 0.14
        bx = cx + (s * 0.08 if k == 'partly' else 0)
        pygame.draw.circle(screen, cloud, (int(bx - s * 0.2), int(cy + dy)), int(s * 0.2))
        pygame.draw.circle(screen, cloud, (int(bx + s * 0.06), int(cy + dy - s * 0.1)), int(s * 0.25))
        pygame.draw.circle(screen, cloud, (int(bx + s * 0.28), int(cy + dy)), int(s * 0.17))
        pygame.draw.rect(screen, cloud, (int(bx - s * 0.36), int(cy + dy), int(s * 0.8), int(s * 0.18)), border_radius=int(s * 0.09))
    if k == 'rain':
        for dx in (-0.2, 0.05, 0.3):
            x0 = cx + s * dx
            pygame.draw.line(screen, (127, 178, 255), (x0, cy + s * 0.36), (x0 - s * 0.06, cy + s * 0.52), max(2, int(s / 14)))
    if k == 'snow':
        for dx in (-0.2, 0.05, 0.3):
            pygame.draw.circle(screen, (240, 246, 255), (int(cx + s * dx), int(cy + s * 0.45)), max(2, int(s / 16)))
    if k == 'storm':
        pygame.draw.polygon(screen, sun, [(cx + s * 0.05, cy + s * 0.3), (cx - s * 0.1, cy + s * 0.55),
                                          (cx + s * 0.02, cy + s * 0.52), (cx - s * 0.06, cy + s * 0.72),
                                          (cx + s * 0.16, cy + s * 0.44), (cx + s * 0.04, cy + s * 0.46)])
    if k == 'fog':
        for i in range(3):
            yy = cy + s * (0.34 + i * 0.1)
            pygame.draw.line(screen, cloud, (cx - s * 0.32, yy), (cx + s * 0.32, yy), max(2, int(s / 16)))


def _is_daylight(ts=None):
    sr, ss = _wx_sun()
    if not sr or not ss:
        return 7 <= datetime.now().hour < 18
    d = datetime.fromtimestamp(ts) if ts else datetime.now()
    m = d.hour * 60 + d.minute
    return sr.hour * 60 + sr.minute <= m < ss.hour * 60 + ss.minute


def _out_minmax(o):
    """(мін, час_мін, макс, джерело) за сьогодні: мітка (журнал + що бачили) або прогноз."""
    mid = datetime.now().replace(hour=0, minute=0, second=0, microsecond=0).timestamp()
    mm = _AMB['omm']
    if mm.get('day') != mid:
        mm.clear(); mm['day'] = mid
    if o and o['src'] == 'tag' and o.get('t') is not None:
        if mm.get('lo') is None or o['t'] < mm['lo'][0]:
            mm['lo'] = (o['t'], time.time())
        if mm.get('hi') is None or o['t'] > mm['hi'][0]:
            mm['hi'] = (o['t'], time.time())
        if not mm.get('log') and o.get('mac'):
            mm['log'] = True
            try:
                import ext_sensor as _es
                for ts, d, _a in _es.log_rows(o['mac'], 24):
                    v = d.get('temperature')
                    if v is None or ts < mid:
                        continue
                    if v < mm['lo'][0]:
                        mm['lo'] = (v, ts)
                    if v > mm['hi'][0]:
                        mm['hi'] = (v, ts)
            except Exception:
                pass
        return mm['lo'][0], mm['lo'][1], mm['hi'][0], 'tag'
    try:
        d0 = (net.get().get('daily') or [])[0]
        return d0.get('lo'), None, d0.get('hi'), 'fc'
    except Exception:
        return None, None, None, ''


def _fc_sentence(uk):
    d = net.get()
    daily = d.get('daily') or []
    if len(daily) < 2:
        return []
    now = datetime.now()
    t0, t1 = daily[0], daily[1]
    out = []
    if now.hour >= 15:
        lo = t1.get('lo')
        if lo is not None:
            out.append((f'Вночі до {_sgn0(lo)}' if uk else f'Tonight down to {_sgn0(lo)}') + '.')
        if t1.get('hi') is not None:
            w = _wmo_text(t1.get('code'), uk).lower()
            out.append((f'Завтра {w}, вдень до {_deg(t1["hi"], True, 0)}.' if uk else
                        f'Tomorrow {w}, up to {_deg(t1["hi"], True, 0)}.'))
    else:
        if t0.get('hi') is not None:
            w = _wmo_text(t0.get('code'), uk).lower()
            out.append((f'Сьогодні {w}, до {_deg(t0["hi"], True, 0)}.' if uk else f'Today {w}, up to {_deg(t0["hi"], True, 0)}.'))
        if t1.get('lo') is not None:
            out.append((f'Вночі до {_sgn0(t1["lo"])}.' if uk else f'Tonight down to {_sgn0(t1["lo"])}.'))
    if (t0.get('pop') or 0) >= 60:
        out.append(f'Ймовірність опадів {t0["pop"]:.0f}%.' if uk else f'Rain chance {t0["pop"]:.0f}%.')
    return out[:2]


def _dew(t, rh):
    if t is None or rh is None or rh <= 0:
        return None
    a, b = 17.27, 237.7
    g = a * t / (b + t) + _m713.log(rh / 100.0)
    return b * g / (a - g)


def draw_amb_wx():
    global MAIN_RECTS
    MAIN_RECTS = {}
    uk = _uk()
    d = net.get()
    cur = (d.get('cur') or {}) if time.time() - (d.get('ts') or 0) < 3 * 3600 else {}
    code = cur.get('code')
    day = _is_daylight()
    k = _wmo_kind(code)
    if day:
        if k in ('clear', 'partly'):
            _amb_bg((60, 123, 200), (23, 59, 110), (255, 227, 160))
        else:
            _amb_bg((74, 96, 124), (34, 46, 64), (200, 214, 232))
        dim, sub = (211, 226, 245), (226, 236, 250)
    else:
        if k in ('clear', 'partly'):
            _amb_bg((27, 42, 90), (10, 16, 36), (143, 168, 255))
        else:
            _amb_bg((36, 42, 58), (12, 15, 22), (120, 132, 160))
        dim, sub = (169, 182, 218), (186, 198, 234)
    now = datetime.now()
    o = _out_tag()
    W_ = (238, 242, 250)
    hdr = 'Надворі' if uk else 'Outdoor'
    r = _atext(hdr, 24, (255, 255, 255), 56, 44, 'tl', bold=True)
    tail = ''
    if o and o['src'] == 'tag':
        tail = ' · ' + (o['name'] or ('мітка' if uk else 'tag'))
    _atext(tail + ' · ' + _date_line(now, uk), 24, dim, r.right, 44, 'tl')
    _clock_big()
    # ліва колонка
    if o and o.get('t') is not None:
        tr = _atext(_deg(o['t'], sign=_tconv(o['t']) > 0)[:-1], 150, W_, 50, 140, 'tl', light=True)
        _atext('°', 64, W_, tr.right + 2, tr.top + 22, 'tl', light=True)
        MAIN_RECTS['__amb_out__'] = tr
        yy = tr.bottom + 4
        if o.get('feels') is not None:
            _atext((f'відчувається як {_deg(o["feels"], dig=0)}' if uk else f'feels like {_deg(o["feels"], dig=0)}'),
                   30, sub, 56, yy, 'tl')
            yy += 52
        lo, lot, hi, src = _out_minmax(o)
        if lo is not None and hi is not None:
            if src == 'tag':
                s = (f'Сьогодні: мін {_deg(lo, _tconv(lo) > 0)}' + (f' о {datetime.fromtimestamp(lot).strftime("%H:%M")}' if lot else '') +
                     f' · макс {_deg(hi, _tconv(hi) > 0)}') if uk else f'Today: min {_deg(lo)} · max {_deg(hi, True)}'
                _atext(s, 22, sub, 56, yy, 'tl'); yy += 34
            else:                                 # v7.30: коротше й крупніше, зі знаком «+»
                s = f'Сьогодні від {_sgn0(lo)} до {_sgn0(hi)}' if uk else f'Today {_sgn0(lo)} to {_sgn0(hi)}'
                _atext(s, 26, sub, 56, yy, 'tl'); yy += 38
        if o['src'] == 'tag':
            bits = ['з мітки' if uk else 'from tag', (f'{_ago_s(o["age"], uk)} тому' if uk else f'{_ago_s(o["age"], uk)} ago')]
            if o.get('batt') is not None:
                bits.append((f'батарея {o["batt"]:.0f}%' if uk else f'battery {o["batt"]:.0f}%'))
            _tag_icon(64, yy + 13, dim)
            _atext(' · '.join(bits), 19, dim, 80, yy, 'tl')
        else:
            _cell_icon('globe', 66, yy + 12, dim, 0.8)
            _atext('з інтернету' if uk else 'from internet', 20, dim, 84, yy, 'tl')
    else:
        _atext('—', 150, W_, 50, 140, 'tl', light=True)
        _atext('Немає мітки надворі й погоди з інтернету' if uk else 'No outdoor tag or internet weather', 22, sub, 56, 330, 'tl')
    # права колонка: стан погоди + два речення (коли дощ) + один бокс-сітка, як на «Повітрі» (v7.30)
    x = 590
    yy = 160                                   # під великим годинником
    if code is not None:
        _wx_ico(x + 34, yy + 38, 70, code, day)
        _atext(_wmo_text(code, uk), 54, W_, x + 86, yy + 6, 'tl', bold=True)
    yy += 74
    for ln in _fc_lines(uk, C.W - x - 36):
        _atext(ln, 26, sub, x, yy, 'tl'); yy += 34
    by = max(yy + 8, 300)
    top = []
    hh = o.get('h') if o else None
    if hh is not None:
        top.append({'icon': 'drop', 'label': 'Вологість' if uk else 'Humidity', 'value': f'{hh:.0f}%'})
    wk = d.get('wind_kmh') if cur else None
    if wk is not None:
        top.append({'icon': 'wind', 'label': 'Вітер' if uk else 'Wind', 'value': f'{wk / 3.6:.0f}',
                    'extra': 'м/с' if uk else 'm/s'})
    p = pressure_disp()
    if p is not None:
        top.append({'icon': 'gauge', 'label': 'Тиск' if uk else 'Pressure', 'key': 'pressure',
                    'value': _v12_fmt(p, _pdig()) + ' ' + _ptrend_arrow()})
    home = []
    t_in, h_in = cget('temperature'), cget('humidity')
    if t_in is not None:                       # станція (крапка, якщо повітря не чисте) + кімнати з міток
        lvl, _hd, _a, _b = _air_verdict(uk)
        nm = _station_room() or ('Вдома' if uk else 'Home')
        kd = _room_kind(nm)
        home.append({'icon': 'home' if kd == 'tag' else kd, 'label': nm, 'value': _deg(t_in), 'key': 'temperature',
                     'extra': f'{h_in:.0f}%' if h_in is not None else '', 'mark': _lvl_col(lvl) if lvl else None})
    home += [_room_cell(*rw, key=f'__room{i}__', uk=uk) for i, rw in enumerate(_rooms_line(uk))]
    _grid_box([(top, 92), (home, 92)], x, by, C.W - x - 36, C.H - 220 - by, sub, dim)
    # погодинний прогноз: 6 стовпців кожні 4 год, великі цифри й значки; або кілька днів
    hourly = [h_ for h_ in (d.get('hourly') or []) if h_.get('ts', 0) >= time.time() - 1800][:24:4] if cur else []
    x0, x1 = 56, C.W - 56
    yl = C.H - 204                             # v7.30: на 10 px нижче — місце для боксу
    if hourly:
        n = len(hourly); cw = (x1 - x0) / n
        for i, h_ in enumerate(hourly):
            cx = int(x0 + cw * (i + 0.5))
            lab = ('зараз' if uk else 'now') if i == 0 else datetime.fromtimestamp(h_['ts']).strftime('%H:00')
            _atext(lab, 26, sub, cx, yl, 'tc')
            _wx_ico(cx, yl + 76, 60, h_.get('code'), bool(h_.get('day', 1)))
            _atext(_deg(h_.get('temp'), sign=True, dig=0), 40, W_, cx, yl + 114, 'tc', bold=True)
    elif cur and d.get('daily'):
        days = (d.get('daily') or [])[:5]
        n = len(days); cw = (x1 - x0) / n
        for i, dd in enumerate(days):
            cx = int(x0 + cw * (i + 0.5))
            try:
                dt = datetime.strptime(dd.get('date') or '', '%Y-%m-%d')
                lab = ('сьогодні' if uk else 'today') if i == 0 else i18n.weekdays()[dt.weekday()][:2]
            except Exception:
                lab = ''
            _atext(lab, 26, sub, cx, yl, 'tc')
            _wx_ico(cx, yl + 76, 60, dd.get('code'), True)
            _atext(f"{_deg(dd.get('hi'), True, 0)} / {_deg(dd.get('lo'), dig=0)}", 32, W_, cx, yl + 114, 'tc', bold=True)
    else:
        _atext('Прогноз з’явиться, коли станція буде в інтернеті' if uk else 'Forecast needs internet',
               24, dim, x0, C.H - 120, 'tl')
    _page_dots(AMB_SCREENS.index('amb_wx'), len(AMB_SCREENS))
    _amb_overlay()
    pygame.display.update()


# ══════════════════════════════════════════════════════════════════════════════
#  Нічний годинник
# ══════════════════════════════════════════════════════════════════════════════
def _night_active():
    if db.get_setting('night_clock', '1') != '1' or not _simple_on():
        return False
    if time.time() < _AMB['night_wake']:
        return False
    return _in_window(_now_min(), _hm_min(db.get_setting('night_from', '22:30'), 1350),
                      _hm_min(db.get_setting('night_to', '06:30'), 390))


def draw_amb_night():
    global MAIN_RECTS
    MAIN_RECTS = {}
    uk = _uk()
    screen.fill((0, 0, 0))
    warm, dim = (92, 70, 54), (74, 60, 48)
    now = datetime.now()
    _atext(now.strftime('%H:%M'), 230, warm, C.W // 2, C.H // 2 - 40, 'mc', light=True)
    lvl, head, _a, _b = _air_verdict(uk)
    bits = []
    t = cget('temperature')
    if t is not None:
        bits.append(_deg(t))
    co2 = cget('co2')
    if co2 is not None:
        bits.append(f'CO₂ {co2:.0f}')
    o = _out_tag()
    if o and o.get('t') is not None:
        bits.append(('надворі ' if uk else 'outside ') + _deg(o['t']))
    line = ('повітря добре' if uk else 'air is good') if lvl == 0 else head.lower()
    f = _afont(30)
    parts = [line] + bits
    total = sum(f.size(p)[0] for p in parts) + 40 * (len(parts) - 1) + 26
    x = C.W // 2 - total // 2
    dcol = (46, 122, 85) if lvl == 0 else ((120, 96, 30) if lvl == 1 else (140, 70, 30))
    pygame.draw.circle(screen, dcol, (x + 7, C.H // 2 + 112), 7)
    x += 26
    for p in parts:
        x = _atext(p, 30, dim, x, C.H // 2 + 112, 'ml').right + 40
    MAIN_RECTS['__night__'] = pygame.Rect(0, 0, C.W, C.H)
    pygame.display.update()


# ── Вбудовування: малювання, гортання, авто-зміна ─────────────────────────────
_dcs_v713_prev = _dcs_v46


def _dcs_v46():
    if _simple_on() and not _pf_active():
        if _night_active():
            GUI.HITS.clear()
            draw_amb_night()
            return
        sid = db.get_setting('screen_id', 'amb_air')
        if sid not in AMB_SCREENS:
            sid = 'amb_air'
            db.set_setting('screen_id', sid)
        GUI.HITS.clear()
        (draw_amb_wx if sid == 'amb_wx' else draw_amb_air)()
        return
    _dcs_v713_prev()


_page_screen_v713 = _page_screen


def _page_screen(delta):
    if _simple_on() and not _pf_active():
        sid = db.get_setting('screen_id', 'amb_air')
        i = AMB_SCREENS.index(sid) if sid in AMB_SCREENS else 0
        db.set_setting('screen_id', AMB_SCREENS[(i + delta) % len(AMB_SCREENS)])
        _AMB['last_switch'] = time.time()
        _ui_last_touch[0] = time.time()
        return
    return _page_screen_v713(delta)


_tick_slideshow_v713 = _tick_slideshow


def _tick_slideshow():
    if not _simple_on() or _pf_active():
        return _tick_slideshow_v713()
    now = time.time()
    # нічний годинник: перемальовка раз на хвилину (головний цикл і так малює годинник щосекунди)
    if _night_active():
        return False
    try:
        per = max(10, int(float(db.get_setting('simple_rot_s', '30'))))
    except Exception:
        per = 30
    if now - _ui_last_touch[0] < max(per, 20) or now - _AMB['last_switch'] < per:
        return False
    sid = db.get_setting('screen_id', 'amb_air')
    if sid == 'amb_air' and _air_verdict(_uk())[0] >= 1:
        return False                       # проблема з повітрям — тримаємо «Повітря»
    db.set_setting('screen_id', AMB_SCREENS[(AMB_SCREENS.index(sid) + 1) % 2] if sid in AMB_SCREENS else 'amb_air')
    _AMB['last_switch'] = now
    return True


_pf_toggle_frame_v713 = _pf_toggle_frame


def _pf_toggle_frame():
    _pf_toggle_frame_v713()
    if _simple_on() and not _pf_active():
        db.set_setting('screen_id', 'amb_air')


_photo_tap_v713 = _photo_tap


def _photo_tap(act):
    a = act.split(':', 1)[1]
    if a == 'home':
        _reveal_ui()
        if _pf_active():
            _pf_toggle_frame()
        if _simple_on():
            db.set_setting('screen_id', 'amb_air')
        return
    if a == 'night':
        _AMB['night_wake'] = time.time() + _wake_sec()
        _reveal_ui()
        return
    return _photo_tap_v713(act)


# ── Бокова панель без Графіків / Даних / QR / «Вийти» (пункти — _sidebar_items, v7.33) ──
def _simple_icon(cx, cy, col):
    pygame.draw.rect(screen, col, (cx - 11, cy - 9, 22, 18), 2, border_radius=4)
    pygame.draw.circle(screen, col, (cx - 3, cy), 4, 2)
    pygame.draw.line(screen, col, (cx + 3, cy - 3), (cx + 7, cy - 3), 2)
    pygame.draw.line(screen, col, (cx + 3, cy + 3), (cx + 7, cy + 3), 2)


_sidebar_v713 = _sidebar


def _sidebar(active_key):
    left = _sidebar_v713(active_key)
    try:
        for k in ('__graphs__', '__data__', '__pair__', '__exit__'):
            MAIN_RECTS.pop(k, None)
        bt = MAIN_RECTS.get('__bt__')                 # v7.30: до схеми зв'язку внизу, не зачіпаючи її рамку
        if bt and not (bt.right <= left + 12 and bt.top > C.H - 140):
            bt = None                                 # це не пігулка внизу панелі — як раніше
        y_end = min(C.H - 100, bt.top + 6) if bt else C.H - 100
        screen.fill(C.SIDEBAR, (0, 86, left, y_end - 86))
        if bt:
            rb = bt.inflate(-8, -10)
            _bt_badge(rb.left, rb.centery)            # перемалювати рамку схеми, яку зачепило тло
        MAIN_RECTS.pop('__photo__', None)
        _sidebar_items(left, y_end)
    except Exception as e:
        print('sidebar v713:', e)
    return left


# ── «Вийти» тепер у «Про пристрій» (з підтвердженням) ─────────────────────────
_draw_about_v713 = draw_about_screen
_ABOUT_EXIT = pygame.Rect(C.W - 250, 18, 230, 52)


def draw_about_screen():
    upd, flp = pygame.display.update, pygame.display.flip
    pygame.display.update = pygame.display.flip = lambda *a, **k: None
    try:
        _draw_about_v713()
    finally:
        pygame.display.update, pygame.display.flip = upd, flp
    try:
        ask = time.time() - _AMB['exit_ask'] < 5
        r = _ABOUT_EXIT
        fill_rect(screen, (90, 20, 26) if ask else (48, 14, 18), r, radius=12)
        stroke_rect(screen, C.RED, r, 2, radius=12)
        lab = ('Точно вийти?' if _uk() else 'Really quit?') if ask else ('↪  ' + T('nav_exit'))
        text_at(screen, lab, FNT_SMALL, C.RED if not ask else C.WHITE, r.centerx, r.centery, 'mc')
    except Exception as e:
        print('about exit:', e)
    pygame.display.update()


_about_hit_v713 = _about_hit


def _about_hit(pos):
    if _ABOUT_EXIT.collidepoint(pos):
        if time.time() - _AMB['exit_ask'] < 5:
            try:
                pygame.quit()
            finally:
                os._exit(0)
        _AMB['exit_ask'] = time.time()
        return True
    return _about_hit_v713(pos)



_hook_set_screen_v713 = _hook_set_screen


def _hook_set_screen(name):
    # явний вибір звичайного екрана з телефона вимикає простий режим; next/prev — гортання в ньому
    if name in AMB_SCREENS:
        db.set_setting('simple_mode', '1'); db.set_setting('photo_frame', '0')
        db.set_setting('screen_id', name)
        _wake_main()
        return name
    if name in ('next', 'prev') and _simple_on() and not _pf_active():
        _page_screen(1 if name == 'next' else -1)
        _wake_main()
        return db.get_setting('screen_id', 'amb_air')
    if name not in ('next', 'prev') and _simple_on():
        db.set_setting('simple_mode', '0')
    return _hook_set_screen_v713(name)


HOOKS['set_screen'] = _hook_set_screen



# ════════════════════════════════════════════════════════════════════════════
#  v7.16 — мітку «Надворі» перенесли в кімнату: станція більше не показує її як «Надворі»
#  (ext_sensor.outdoor_mac() враховує ext_meta kind; дані надворі — з інтернету, поки немає іншої мітки надворі)
# ════════════════════════════════════════════════════════════════════════════
def _clear_outdoor():
    _outdoor.clear()


HOOKS['clear_outdoor'] = _clear_outdoor

_outdoor_live_v716 = _outdoor_live


def _outdoor_live():
    if not _outdoor_live_v716():
        return False
    try:
        m = _ext_mod()
        return not m or bool(m.outdoor_mac())
    except Exception:
        return True



# ════════════════════════════════════════════════════════════════════════════
#  v7.17 — після оновлення перезапускається лише програма (кілька секунд), а не весь Raspberry Pi.
#  Налаштування ota_after: restart (типово) | reboot. Дія 'restart' — «Перезапустити програму станції».
#  execv лишає той самий процес (PID), тож run.py-охоронець не бачить падіння.
# ════════════════════════════════════════════════════════════════════════════
def _restart_app():
    try:
        poller.stop()
    except Exception:
        pass
    try:
        pygame.quit()
    except Exception:
        pass
    try:
        sys.stdout.flush(); sys.stderr.flush()
    except Exception:
        pass
    try:
        here = os.path.abspath(__file__)
        os.execv(sys.executable, [sys.executable, '-X', 'faulthandler', here] + sys.argv[1:])
    except Exception as e:
        _log(f'перезапуск не вдався ({e}) — перезавантажую Pi')
        updater.reboot()


def _after_update():
    if (db.get_setting('ota_after', 'restart') or 'restart') == 'reboot':
        try:
            poller.stop()
        except Exception:
            pass
        try:
            pygame.quit()
        except Exception:
            pass
        updater.reboot()
    else:
        _restart_app()


_hook_action_v717 = HOOKS.get('action')


def _hook_action(name):
    if name == 'restart':
        import threading
        threading.Timer(1.5, _restart_app).start()
        return 'restarting'
    return _hook_action_v717(name) if _hook_action_v717 else None


HOOKS['action'] = _hook_action



# ════════════════════════════════════════════════════════════════════════════
#  v7.19 — смужка «Якість повітря за добу» стовпчиками (налаштування amb_strip: bars | blocks)
# ════════════════════════════════════════════════════════════════════════════
_STRIP2 = {'t': 0.0, 'v': []}


def _air_strip_score(n=48, hours=24):
    """Для кожного слоту: (рівень 0/1/2, бал 0…3) або None. Бал 0…1 — норма, 1…2 — гірше, 2…3 — погано."""
    if time.time() - _STRIP2['t'] < 60 and len(_STRIP2['v']) == n:
        return _STRIP2['v']
    now = time.time(); t0 = now - hours * 3600; step = hours * 3600 / n
    sc = [None] * n
    for key in ('co2', 'pm2_5', 'voc_index'):
        th = _ZONE_THRESHOLDS.get(key)
        if not th:
            continue
        try:
            off = _cal(key) if '_cal' in globals() else 0.0
            a, b = float(th[0]), float(th[1])
            lo = 400.0 if key == 'co2' else 0.0          # 400 ppm — свіже повітря надворі
            for ts, v in db.query(key, hours):
                if v is None or ts < t0:
                    continue
                v = v + off
                i = min(n - 1, int((ts - t0) // step))
                if v < a:
                    x = max(0.0, (v - lo) / max(1.0, a - lo))
                elif v < b:
                    x = 1 + (v - a) / max(1e-6, b - a)
                else:
                    x = min(3.0, 2 + (v - b) / max(1e-6, b - a))
                sc[i] = x if sc[i] is None else max(sc[i], x)
        except Exception:
            pass
    out = [None if x is None else ((0 if x < 1 else (1 if x < 2 else 2)), x) for x in sc]
    _STRIP2.update(t=time.time(), v=out)
    return out


# ════════════════════════════════════════════════════════════════════════════
#  v7.20 — додаткові датчики AHT10/AHT20 (I²C 0x38) і MH-Z19C (UART): стан у таблиці
#  «Сенсори», вибір джерела вологості й CO₂, пошук і ввімкнення UART.
# ════════════════════════════════════════════════════════════════════════════
_MHZ_WHY = {   # стан mhz19.py -> пояснення (укр, англ)
    'off':      ('пошук вимкнено', 'search is off'),
    'search':   ('шукаю…', 'searching…'),
    'no_port':  ('UART вимкнено', 'UART is disabled'),
    'console':  ('UART зайнятий консоллю', 'UART used by console'),
    'no_perm':  ('немає доступу до порту', 'no access to the port'),
    'no_reply': ('не відповідає', 'no reply'),
}


def _sensor_row_status(key):
    """(стан, пояснення, колір) рядка в Меню → Сенсори."""
    info = S.REGISTRY[key]
    i = 0 if _uk() else 1
    if key == 'mhz19':
        st = S.mhz19.STATE['state']
        if st == 'warmup':
            return 'OK', ('прогрів %d с', 'warming up %d s')[i] % S.mhz19.warmup_left(), C.YELLOW
        if st != 'ok':
            return ('немає', 'none')[i], _MHZ_WHY[st][i], C.RED if info.last_read else C.MUTED
    elif key == 'aht10' and not info.online and not info.last_read:
        return ('немає', 'none')[i], '', C.MUTED
    return ('OK' if info.online else 'OFF'), info.error_msg or '', C.GREEN if info.online else C.RED


_SRC_SET = {'temp_source': 'temperature', 'hum_source': 'humidity', 'co2_source': 'co2'}
_draw_menu_sensors_v719 = _draw_menu_sensors_v14


def _draw_menu_sensors_v14():
    _draw_menu_sensors_v719()
    uk = _uk()
    x, y = 150, 650
    for setk, lab, opts in (('co2_source', 'CO₂', ('scd41', 'mhz19')),
                            ('hum_source', 'Вологість' if uk else 'Humidity', ('scd41', 'aht10'))):
        text_at(screen, lab, FNT_SMALL, C.TEXT2, x, y + 20, 'ml')
        x += FNT_SMALL.size(lab)[0] + 14
        for src in opts:
            sel = S.SOURCE_MAP.get(_SRC_SET[setk]) == src
            _v14_button(f'{setk}:{src}', (x, y, 110, 40), C.ACCENT if sel else C.MUTED, S.REGISTRY[src].name)
            x += 118
        x += 22
    _v14_button('sens_scan', (x, y, 170, 40), C.CYAN, 'Шукати датчики' if uk else 'Find sensors')
    if S.mhz19.STATE['state'] in ('no_port', 'console'):
        _v14_button('uart_enable', (x + 180, y, 170, 40), C.YELLOW, 'Увімкнути UART' if uk else 'Enable UART')


def _sens_scan():
    S.rescan_optional()
    _menu_msg[0] = 'Шукаю AHT10 і MH-Z19C…' if _uk() else 'Looking for AHT10 and MH-Z19C…'
    return 'searching'


def _uart_enable():
    ok, msg = S.mhz19.enable_uart()
    if ok:
        _menu_msg[0] = 'UART увімкнено — перезавантажте Raspberry Pi' if _uk() else 'UART enabled — reboot the Pi'
    else:
        _menu_msg[0] = 'UART: ' + msg
    _wake_main()
    return 'reboot' if ok else None


_menu_hit_v719 = menu_hit


def menu_hit(pos, buttons):
    if _dropdown[0] is None and not _kbd['active'] and _menu_tab[0] == 'sensors':
        for label, rect in list(_menu_buttons_v14):
            if not pygame.Rect(rect).collidepoint(pos):
                continue
            if label == 'sens_scan':
                _sens_scan()
                return
            if label == 'uart_enable':
                threading.Thread(target=_uart_enable, daemon=True).start()
                return
            if label.split(':')[0] in ('co2_source', 'hum_source'):
                HOOKS['set_setting'](*label.split(':', 1))
                _menu_msg[0] = T('saved')
                return
    return _menu_hit_v719(pos, buttons)


_hook_set_setting_v719 = HOOKS['set_setting']
_hook_action_v719 = HOOKS.get('action')


def _hook_set_setting(k, v):
    _hook_set_setting_v719(k, v)
    if k in _SRC_SET:
        S.SOURCE_MAP[_SRC_SET[k]] = str(v)
    elif k == 'uart_port':
        S.mhz19.configure(str(v))


def _hook_action(name):
    if name == 'sens_scan':
        return _sens_scan()
    if name == 'uart_enable':
        return _uart_enable()
    return _hook_action_v719(name) if _hook_action_v719 else None


HOOKS['set_setting'] = _hook_set_setting
HOOKS['action'] = _hook_action



# ════════════════════════════════════════════════════════════════════════════
#  v7.24 — нічний годинник як на годиннику користувача: великі похилі цифри контуром, сині на
#  чорному, без двокрапки; під ними день тижня й дата, нижче тьмяно — повітря і надворі.
#  Налаштування night_style: outline (типово) | warm (тонкі теплі цифри, як було).
# ════════════════════════════════════════════════════════════════════════════
_NIGHT_CACHE = {'k': None, 'img': None}
_NIGHT_BLUE = (38, 112, 235)


def _outline_digits(txt, size, col, stroke=5):
    """Похилі жирні цифри контуром: колір по краю, всередині чорне. Кешується до зміни тексту."""
    k = (txt, size, col, stroke)
    if _NIGHT_CACHE['k'] == k:
        return _NIGHT_CACHE['img']
    f = None
    for name in ('dejavusans', 'freesans', 'liberationsans'):
        try:
            pth = pygame.font.match_font(name, bold=True)
            if pth:
                f = pygame.font.Font(pth, size); break
        except Exception:
            pass
    if f is None:
        f = pygame.font.Font(None, size)
        f.set_bold(True)
    f.set_italic(True)
    inner = f.render(txt, True, (0, 0, 0))
    outer = f.render(txt, True, col)
    w, h = inner.get_width() + stroke * 2 + 4, inner.get_height() + stroke * 2 + 4
    img = pygame.Surface((w, h), pygame.SRCALPHA)
    steps = 28
    for i in range(steps):
        a = 2 * math.pi * i / steps
        img.blit(outer, (stroke + 2 + round(stroke * math.cos(a)), stroke + 2 + round(stroke * math.sin(a))))
    img.blit(inner, (stroke + 2, stroke + 2))
    _NIGHT_CACHE.update(k=k, img=img)
    return img


_draw_amb_night_v724 = draw_amb_night


def draw_amb_night():
    if (db.get_setting('night_style', 'outline') or 'outline') != 'outline':
        return _draw_amb_night_v724()
    global MAIN_RECTS
    MAIN_RECTS = {}
    uk = _uk()
    screen.fill((0, 0, 0))
    blue = _NIGHT_BLUE
    dim = (24, 62, 128)
    now = datetime.now()
    img = _outline_digits(now.strftime('%H%M'), 330, blue, 6)
    r = img.get_rect(center=(C.W // 2, C.H // 2 - 50))
    screen.blit(img, r)
    wd = i18n.weekdays()[now.weekday()]
    mon_uk = ('січня', 'лютого', 'березня', 'квітня', 'травня', 'червня', 'липня', 'серпня', 'вересня',
              'жовтня', 'листопада', 'грудня')
    date = f'{wd}, {now.day} {mon_uk[now.month - 1]}' if uk else f"{wd} {now.strftime('%d %b')}"
    dr = _atext(date, 46, blue, C.W // 2, r.bottom + 6, 'tc')
    lvl, head, _a, _b = _air_verdict(uk)
    bits = [('повітря добре' if uk else 'air is good') if lvl == 0 else head.lower()]
    t = cget('temperature')
    if t is not None:
        bits.append(('вдома ' if uk else 'inside ') + _deg(t))
    o = _out_tag()
    if o and o.get('t') is not None:
        bits.append(('надворі ' if uk else 'outside ') + _deg(o['t']))
    col = dim if lvl == 0 else ((120, 96, 30) if lvl == 1 else (150, 70, 30))
    _atext(' · '.join(bits), 28, col, C.W // 2, dr.bottom + 18, 'tc')
    MAIN_RECTS['__night__'] = pygame.Rect(0, 0, C.W, C.H)
    pygame.display.update()



# ════════════════════════════════════════════════════════════════════════════
#  v7.29 — фон простого режиму світліший (наживо був майже чорний): верх ×1.7, низ ×2.1
# ════════════════════════════════════════════════════════════════════════════
_amb_bg_v729 = _amb_bg


def _amb_lift(c, k, cap):
    """Підняти темний колір; уже світлий (небо вдень) майже не чіпаємо — білий текст має лишатися контрастним."""
    k = max(1.0, min(k, cap / max(1, max(c))))
    return tuple(min(255, int(v * k + 6)) for v in c)


def _amb_bg(top, bottom, glow):
    return _amb_bg_v729(_amb_lift(top, 1.7, 140), _amb_lift(bottom, 2.1, 100), glow)


# ════════════════════════════════════════════════════════════════════════════
#  v7.30 — «Повітря» й «Погода»: один бокс-сітка 3×2 зі значками (зверху показники, знизу кімнати
#  з міток). Позначки лише коли щось не так: перекреслений сигнал — немає зв'язку, крапка — повітря
#  не чисте. Під станом погоди — коли почнуться / скінчаться опади.
# ════════════════════════════════════════════════════════════════════════════
def _room_kind(name):
    n = (name or '').lower()
    for keys, k in ((('спальн', 'bed'), 'bed'), (('ванн', 'bath', 'туалет'), 'bath'), (('дитяч', 'kid', 'child'), 'kid'),
                    (('кухн', 'kitch'), 'kitchen'), (('вітальн', 'зал', 'living'), 'sofa'),
                    (('кабінет', 'office', 'study'), 'desk')):
        if any(x in n for x in keys):
            return k
    return 'tag'


def _room_icon(kind, cx, cy, col, s=1.0):
    def R(x, y, w, h, wd=0, rad=3):
        pygame.draw.rect(screen, col, (int(cx + x * s), int(cy + y * s), int(w * s), int(h * s)), wd, border_radius=int(rad * s))
    def L(pts, wd=3):
        pygame.draw.lines(screen, col, False, [(int(cx + x * s), int(cy + y * s)) for x, y in pts], max(2, int(wd * s)))
    if kind == 'bed':
        R(-14, -10, 4, 20, 0, 1); R(-12, 0, 28, 7, 0, 2); R(-9, -6, 9, 6, 0, 3); R(12, 2, 4, 8, 0, 1)
    elif kind == 'bath':
        R(-15, -1, 30, 10, 0, 5); R(-11, 8, 4, 4, 0, 1); R(7, 8, 4, 4, 0, 1); L([(-11, -1), (-11, -11), (-5, -11), (-5, -8)], 3)
    elif kind == 'sofa':
        R(-15, -4, 6, 14, 0, 3); R(9, -4, 6, 14, 0, 3); R(-10, -8, 20, 10, 0, 3); R(-10, 2, 20, 6, 0, 2)
    elif kind == 'kid':
        pygame.draw.circle(screen, col, (int(cx), int(cy + 2 * s)), int(10 * s))
        pygame.draw.circle(screen, col, (int(cx - 9 * s), int(cy - 7 * s)), int(5 * s))
        pygame.draw.circle(screen, col, (int(cx + 9 * s), int(cy - 7 * s)), int(5 * s))
    elif kind == 'kitchen':
        R(-12, -4, 24, 14, 0, 4); R(-16, -4, 32, 4, 0, 2); R(-3, -9, 6, 4, 0, 2)
    elif kind == 'desk':
        R(-15, -6, 30, 4, 0, 1); R(-13, -2, 4, 13, 0, 1); R(6, -2, 7, 13, 0, 1)
    else:
        for r in (13, 7):
            pygame.draw.arc(screen, col, (int(cx - r * s), int(cy - r * s + 4 * s), int(2 * r * s), int(2 * r * s)),
                            _m713.radians(30), _m713.radians(150), max(2, int(3 * s)))
        pygame.draw.circle(screen, col, (int(cx), int(cy + 4 * s)), int(3 * s))


def _cell_icon(kind, cx, cy, col, s=1.0):
    """значки для боксу: показники повітря й погоди + кімнати (_room_icon)"""
    P = lambda x, y: (int(cx + x * s), int(cy + y * s))
    wd = max(2, int(3 * s))
    if kind == 'co2':                             # хмаринка
        for x, y, r in ((-7, 2, 7), (1, -4, 9), (9, 3, 6)):
            pygame.draw.circle(screen, col, P(x, y), int(r * s))
        pygame.draw.rect(screen, col, (*P(-14, 2), int(29 * s), int(8 * s)), 0, border_radius=int(4 * s))
    elif kind == 'dust':                          # порошинки
        for x, y, r in ((-10, -6, 3), (0, -10, 2), (8, -4, 3), (-3, 2, 4), (11, 6, 2), (-12, 8, 2), (4, 10, 3)):
            pygame.draw.circle(screen, col, P(x, y), max(2, int(r * s)))
    elif kind == 'voc':                           # колба
        pygame.draw.polygon(screen, col, [P(-5, -11), P(5, -11), P(5, -4), P(13, 11), P(-13, 11), P(-5, -4)], wd)
        pygame.draw.polygon(screen, col, [P(-8, 3), P(8, 3), P(13, 11), P(-13, 11)])
        pygame.draw.line(screen, col, P(-8, -12), P(8, -12), wd)
    elif kind == 'drop':                          # крапля
        pygame.draw.circle(screen, col, P(0, 4), int(9 * s))
        pygame.draw.polygon(screen, col, [P(0, -13), P(-8, 1), P(8, 1)])
    elif kind == 'wind':                          # вітер
        pygame.draw.line(screen, col, P(-14, -6), P(7, -6), wd)
        pygame.draw.arc(screen, col, (*P(3, -14), int(9 * s), int(9 * s)), -_m713.pi / 2, _m713.pi, wd)
        pygame.draw.line(screen, col, P(-14, 1), P(12, 1), wd)
        pygame.draw.line(screen, col, P(-14, 8), P(3, 8), wd)
        pygame.draw.arc(screen, col, (*P(-1, 4), int(9 * s), int(9 * s)), _m713.pi, 2.5 * _m713.pi, wd)
    elif kind == 'gauge':                         # барометр
        pygame.draw.arc(screen, col, (*P(-14, -10), int(28 * s), int(28 * s)), 0, _m713.pi, wd)
        pygame.draw.line(screen, col, P(0, 4), P(7, -5), wd)
        pygame.draw.circle(screen, col, P(0, 4), max(2, int(3 * s)))
    elif kind == 'home':                          # будиночок
        pygame.draw.lines(screen, col, False, [P(-14, 0), P(0, -12), P(14, 0)], wd)
        pygame.draw.rect(screen, col, (*P(-9, -2), int(18 * s), int(14 * s)), wd)
    elif kind == 'globe':                         # інтернет
        r = int(11 * s)
        pygame.draw.circle(screen, col, P(0, 0), r, max(2, int(2 * s)))
        pygame.draw.ellipse(screen, col, (*P(-5, -11), int(10 * s), 2 * r), max(2, int(2 * s)))
        pygame.draw.line(screen, col, P(-11, 0), P(11, 0), max(2, int(2 * s)))
    elif kind == 'nolink':                        # немає зв'язку: сигнал, перекреслений
        for r in (12, 6):
            pygame.draw.arc(screen, col, (*P(-r, -r + 4), int(2 * r * s), int(2 * r * s)),
                            _m713.radians(30), _m713.radians(150), wd)
        pygame.draw.circle(screen, col, P(0, 4), max(2, int(3 * s)))
        pygame.draw.line(screen, col, P(-12, -10), P(12, 12), wd)
    else:
        _room_icon(kind, cx, cy, col, s)


def _aline(x0, y0, x1, y1, a=46):
    """тонка напівпрозора лінія-розділювач (горизонтальна або вертикальна)"""
    sf = pygame.Surface((max(1, x1 - x0), max(1, y1 - y0)), pygame.SRCALPHA)
    sf.fill((255, 255, 255, a))
    screen.blit(sf, (x0, y0))


def _fit_txt(t, size, bold, maxw):
    f = _afont(size, bold)
    if f.size(t)[0] <= maxw:
        return t
    while t and f.size(t + '…')[0] > maxw:
        t = t[:-1]
    return t.rstrip() + '…'


def _room_cell(nm, tv, hv, note, col, key=None, uk=True):
    """клітинка кімнати з мітки: назва, температура, вологість або примітка (сухо/волого/задушливо)"""
    stale = bool(note) and ('зв' in note or 'link' in note.lower())
    return {'icon': _room_kind(nm), 'label': nm, 'value': _deg(tv), 'stale': stale, 'key': key,
            'extra': ('офлайн' if uk else 'offline') if stale else (note or (f'{hv:.0f}%' if hv is not None else '')),
            'xcol': col if (note and not stale) else None}


def _grid_cell(c, x, y, w, h, sub, dim):
    W_, G = (238, 242, 250), (150, 160, 170)
    stale = c.get('stale')
    _cell_icon(c['icon'], x + 30, y + 26, G if stale else (226, 238, 240), 0.95)
    right = x + w - 10
    if stale:                                     # позначки лише коли щось не так: зелених крапок немає
        _cell_icon('nolink', x + w - 24, y + 22, (172, 182, 192), 0.9); right -= 32
    elif c.get('mark'):
        pygame.draw.circle(screen, c['mark'], (x + w - 22, y + 24), 8); right -= 26
    _atext(_fit_txt(c['label'], 22, True, right - x - 56), 22, dim if stale else sub, x + 56, y + 12, 'tl', bold=True)
    vs = 36
    while vs > 26 and 16 + _afont(vs, True).size(c['value'])[0] > w - 8:
        vs -= 2
    vr = _atext(c['value'], vs, G if stale else (c.get('vcol') or W_), x + 16, y + h - 8, 'bl', bold=True)
    ex = c.get('extra') or ''
    for es in (20, 18):                           # не влізло — на крок дрібніше, інакше не показуємо
        if ex and vr.right + 8 + _afont(es).size(ex)[0] < x + w - 6:
            _atext(ex, es, G if stale else (c.get('xcol') or dim), vr.right + 8, y + h - 14, 'bl')
            break
    if c.get('key'):
        MAIN_RECTS[c['key']] = pygame.Rect(x, y, w, h)


def _grid_box(rows, x, y, w, avail, sub, dim):
    """v7.30: один бокс-сітка на 3 колонки; rows = [(клітинки, висота), …]. Порожні ряди пропускає;
    не влізає по висоті — трохи стискає, а як ні — відкидає нижній ряд. Більше 3 у ряду — гортає кожні 8 с."""
    rows = [(cs, hh) for cs, hh in rows if cs]
    while rows and sum(hh for _c, hh in rows) > avail:
        tot = sum(hh for _c, hh in rows)
        if tot * 0.88 <= avail:
            rows = [(cs, int(hh * avail / tot)) for cs, hh in rows]
            break
        rows = rows[:-1]
    if not rows:
        return None
    box = _glass((x, y, w, sum(hh for _c, hh in rows)), 30, 20)
    cw = w / 3
    yy = y
    for ri, (cells, hh) in enumerate(rows):
        if ri:
            _aline(x + 16, yy, x + w - 16, yy + 1)
        pages = (len(cells) + 2) // 3
        pg = int(time.time() // 8) % pages if pages > 1 else 0
        for ci, c in enumerate(cells[pg * 3:pg * 3 + 3]):
            cx0 = int(x + ci * cw)
            if ci:
                _aline(cx0, yy + 12, cx0 + 1, yy + hh - 12)
            _grid_cell(c, cx0, yy, int(cw), hh, sub, dim)
        if pages > 1:                             # крапки сторінок — під боксом, посередині
            for k in range(pages):
                pygame.draw.circle(screen, (238, 242, 250) if k == pg else (150, 160, 170),
                                   (int(x + w / 2 + (k - (pages - 1) / 2) * 16), y + sum(h_ for _c, h_ in rows) + 9), 4)
        yy += hh
    return box


def _sgn0(v):
    """температура цілим числом зі знаком «+» для плюсових (як у прогнозі по годинах)"""
    return _deg(v, v is not None and round(_tconv(v)) > 0, 0)


def _rain_when(uk, maxw=None):
    """v7.30: коли почнуться / скінчаться опади в найближчі 12 год — одним реченням. (текст, чи є опади)"""
    d = net.get()
    hh = [h for h in (d.get('hourly') or []) if h.get('ts', 0) >= time.time() - 1800][:13]
    if len(hh) < 2:
        return None, False
    wet = lambda h: _wmo_kind(h.get('code')) in ('rain', 'snow', 'storm')
    hm = lambda h: datetime.fromtimestamp(h['ts']).strftime('%H:00')
    fits = lambda t: maxw is None or _afont(26).size(t)[0] <= maxw
    if wet(hh[0]):
        w = _wmo_text(hh[0].get('code'), uk) or ('Опади' if uk else 'Rain')
        for h in hh[1:]:
            if not wet(h):
                nxt = _wmo_text(h.get('code'), uk).lower()
                t = f'{w} до {hm(h)}, далі {nxt}.' if uk else f'{w} until {hm(h)}, then {nxt}.'
                return (t if fits(t) else (f'{w} до {hm(h)}.' if uk else f'{w} until {hm(h)}.')), True
        return (f'{w} щонайменше до {hm(hh[-1])}.' if uk else f'{w} at least until {hm(hh[-1])}.'), True
    for h in hh[1:]:
        if wet(h):
            k = _wmo_kind(h.get('code'))
            w = _wmo_text(h.get('code'), uk).lower()
            if k == 'snow':
                return (f'З {hm(h)} {w}.' if uk else f'{w.capitalize()} from {hm(h)}.'), True
            t = f'З {hm(h)} {w}, візьміть парасольку.' if uk else f'{w.capitalize()} from {hm(h)}, take an umbrella.'
            return (t if fits(t) else (f'З {hm(h)} {w}.' if uk else f'{w.capitalize()} from {hm(h)}.')), True
    return ('Найближчі 12 год без опадів.' if uk else 'No rain in the next 12 hours.'), False


def _fc_lines(uk, maxw=None):
    """два речення під станом погоди: опади (коли почнуться/скінчаться) + ніч або завтра.
    «Сьогодні …, до +8°» не повторюємо — діапазон на сьогодні вже в лівій колонці."""
    rw, wet = _rain_when(uk, maxw)
    rest = [ln for ln in _fc_sentence(uk) if not ln.startswith(('Сьогодні', 'Today'))
            and not (wet and ln.startswith(('Ймовірність', 'Rain chance')))]
    if not rw:
        return rest[:2]
    # опади — першим рядком; увечері без опадів важливіше «вночі / завтра»
    out = ([rw] + rest) if (wet or datetime.now().hour < 15) else (rest + [rw])
    return out[:2]



# ════════════════════════════════════════════════════════════════════════════
#  v7.31 — «Тема для гостей» (guest_mode=1): три екрани по черзі поверх будь-якого режиму станції
#  (малює guest_theme.py). Не чіпає screen_id, фоторамку й простий режим, тож після вимкнення
#  станція повертається рівно до того, що було. Нічний годинник під час теми не вмикається.
# ════════════════════════════════════════════════════════════════════════════
import guest_theme as GT

_GUEST = {'page': 0, 'switched': 0.0, 'shot': False, 'loop': 0}


def _guest_on():
    # 'shot': знімок іншого екрана для додатка малюється звичайним способом
    return not _GUEST['shot'] and db.get_setting('guest_mode', '0') == '1' and GT.available()


def _guest_air_score():
    """0…3 за найгіршим показником, у тих самих межах, що й _air_verdict; None — даних немає."""
    out = []
    for key in ('co2', 'pm2_5', 'voc_index'):
        v = cget(key)
        if v is None:
            continue
        a, b = _ZONE_THRESHOLDS[key]
        lo = 400.0 if key == 'co2' else 0.0
        x = (v - lo) / (a - lo) if v < a else 1 + (v - a) / (b - a)
        out.append(max(0.0, min(3.0, x)))
    h = cget('humidity')
    if h is not None:                         # сухо / волого — «увага», до червоної зони не доходить
        off = 30 - h if h < 30 else (h - 65 if h > 65 else None)
        out.append(0.3 if off is None else min(1.9, 1.2 + off / 30))
    return max(out) if out else None


def _guest_ctx():
    now = datetime.now()
    d = net.get()
    cur = (d.get('cur') or {}) if time.time() - (d.get('ts') or 0) < 3 * 3600 else {}
    # v7.32: погода надворі й удома великими цифрами
    deg = lambda v, dig=1: _deg(v, sign=dig == 0 and round(_tconv(v)) > 0, dig=dig).replace('.', ',')
    pct = lambda v: f'{v:.0f}%' if v is not None else ''
    o = _out_tag()
    outdoor = None
    if o and o.get('t') is not None:
        sky = GT.SKY[_wmo_kind(cur['code'])] if cur.get('code') is not None else ''
        outdoor = ('Надворі', deg(o['t'], 0), sky or pct(o.get('h')), pct(o.get('h')) if sky else '')
    home = None
    if cget('temperature') is not None:
        home = (_station_room() or 'Вдома', deg(cget('temperature')), pct(cget('humidity')), '')
    score = _guest_air_score()
    if score is None:
        head, advice = 'Немає даних', ''
    else:
        lvl, head, line, bold = _air_verdict(True)
        advice = bold if lvl else 'Усе в нормі.'
    return {'time': now.strftime('%H:%M'), 'date': _date_line(now, True), 'slot': int(time.time() // 600),
            'weather': _wmo_kind(cur.get('code')), 'day': _is_daylight(), 'outdoor': outdoor, 'home': home,
            'loop': _GUEST['loop'],
            'air_score': score, 'air_head': head, 'air_advice': advice}


def draw_guest():
    global MAIN_RECTS
    MAIN_RECTS = {}
    GUI.HITS.clear()
    GT.draw(screen, GT.PAGES[_GUEST['page']], _guest_ctx())
    _amb_overlay()
    pygame.display.update()


_dcs_v731_prev = _dcs_v46


def _dcs_v46():
    if _guest_on():
        draw_guest()
    else:
        _dcs_v731_prev()


def _guest_step(delta):
    """Наступний екран; з кожним колом — інший краєвид."""
    loop, _GUEST['page'] = divmod(_GUEST['page'] + delta, len(GT.PAGES))
    _GUEST['loop'] += loop
    _GUEST['switched'] = time.time()


_pf_active_v731 = _pf_active


def _pf_active():
    return not _guest_on() and _pf_active_v731()


_page_screen_v731 = _page_screen


def _page_screen(delta):
    if not _guest_on():
        return _page_screen_v731(delta)
    _guest_step(delta)
    _ui_last_touch[0] = time.time()


_tick_slideshow_v731 = _tick_slideshow


def _tick_slideshow():
    if not _guest_on():
        return _tick_slideshow_v731()
    try:
        per = max(10, int(float(db.get_setting('simple_rot_s', '30'))))
    except ValueError:
        per = 30
    now = time.time()
    if now - _ui_last_touch[0] < max(per, 20) or now - _GUEST['switched'] < per:
        return False
    _guest_step(1)
    return True


_photo_tap_v731 = _photo_tap


def _photo_tap(act):
    if act == 'photo:home' and _guest_on():
        db.set_setting('guest_mode', '0')     # «Головна» повертає звичайний вигляд
    return _photo_tap_v731(act)


def _guest_icon(cx, cy, col):
    """розгорнута книга"""
    for d in (-1, 1):
        pygame.draw.lines(screen, col, True, [(cx, cy - 6), (cx + d * 12, cy - 9), (cx + d * 12, cy + 7), (cx, cy + 10)], 2)


_hook_set_screen_v731 = _hook_set_screen


def _hook_set_screen(name):
    if _guest_on():
        if name in ('next', 'prev'):
            _page_screen(1 if name == 'next' else -1)
            _wake_main()
            return db.get_setting('screen_id', 'air')
        db.set_setting('guest_mode', '0')     # явний вибір екрана з телефона вимикає тему
    return _hook_set_screen_v731(name)


HOOKS['set_screen'] = _hook_set_screen


# ════════════════════════════════════════════════════════════════════════════
#  v7.33 — «Теми»: проста, детальна, фоторамка й релігійна на одній сторінці. Увімкнена завжди одна.
#  Зірочка (themes_fav) — тема є ще й у боковій панелі для швидкого перемикання.
#  Сторінка живе поверх головного екрана (State.MAIN) і сама закривається за хвилину без дотиків.
# ════════════════════════════════════════════════════════════════════════════
_THEMES = {'open': False, 'thumbs': {}}
THEMES_IDLE = 60
# ключ: (назва, опис) українською й англійською
THEMES = {
    'simple': (('Проста', 'Великі цифри, по черзі'), ('Simple', 'Big numbers, in turn')),
    'detail': (('Детальна', 'Усі датчики й графіки'), ('Detailed', 'All sensors and charts')),
    'photo': (('Фоторамка', 'Ваші фото з годинником'), ('Photo frame', 'Your photos with a clock')),
    'faith': (('Релігійна', 'Картини й біблійні вірші'), ('Faith', 'Paintings and Bible verses')),
}


def _theme_keys():
    return [k for k in THEMES if not (k == 'photo' and PF is None) and not (k == 'faith' and not GT.available())]


def _theme_now():
    if _guest_on():
        return 'faith'
    if _pf_active():
        return 'photo'
    return 'simple' if _simple_on() else 'detail'


def _theme_favs():
    fav = db.get_setting('themes_fav', 'photo,simple').split(',')
    return [k for k in _theme_keys() if k in fav]


def _theme_star(key):
    fav = _theme_favs()
    fav = [k for k in fav if k != key] if key in fav else fav + [key]
    db.set_setting('themes_fav', ','.join(fav))


def _theme_set(key):
    if key == 'faith':
        if not _guest_on():
            _GUEST.update(page=0, switched=time.time())
        db.set_setting('guest_mode', '1')
        return
    db.set_setting('guest_mode', '0')
    if key == 'photo':
        if not _pf_active():
            _pf_toggle_frame()
        return
    db.set_setting('photo_frame', '0')
    db.set_setting('simple_mode', '1' if key == 'simple' else '0')
    amb = db.get_setting('screen_id', 'air') in AMB_SCREENS
    if key == 'simple' and not amb:
        db.set_setting('screen_id', 'amb_air')
    elif key == 'detail' and (amb or _pf_active()):
        db.set_setting('screen_id', 'air')
    _AMB['last_switch'] = time.time()


def _theme_icon(key, cx, cy, col):
    if key == 'photo':
        _photo_icon(cx, cy, col)
    elif key == 'simple':
        _simple_icon(cx, cy, col)
    elif key == 'faith':
        _guest_icon(cx, cy, col)
    elif key == 'detail':                     # графік
        for i, h in enumerate((8, 14, 11, 18)):
            pygame.draw.rect(screen, col, (cx - 11 + i * 6, cy + 9 - h, 4, h))
    else:                                     # «Теми» — чотири плитки
        for dx in (-6, 6):
            for dy in (-6, 6):
                pygame.draw.rect(screen, col, (cx + dx - 4, cy + dy - 4, 9, 9), 2, border_radius=2)


def _sidebar_items(left, y_end):
    """Пункти бокової панелі: головна й улюблені теми, під рискою — «Теми» та налаштування."""
    uk = _uk()
    favs, page = _theme_favs(), _THEMES['open']
    cur = _theme_now()
    items = [('home', T('nav_home'))] + [(k, THEMES[k][0 if uk else 1][0]) for k in favs]
    items += [None, ('themes', 'Теми' if uk else 'Themes'), ('__menu__', T('nav_settings')), ('__about__', T('nav_about'))]
    # тема без зірочки, з якої «Головна» виводить, підсвічує «Теми»
    active = 'themes' if page else cur if cur in favs else 'themes' if cur in ('photo', 'faith') else 'home'
    step = min(66, (y_end - 94 - 14) // (len(items) - 1))
    yy = 94
    for item in items:
        if item is None:
            pygame.draw.line(screen, C.BORDER, (24, yy + 2), (left - 24, yy + 2), 1)
            yy += 14
            continue
        key, lab = item
        rect = pygame.Rect(14, yy, left - 28, step - 10)
        on = key == active
        if on:
            fill_rect(screen, C.ACCENT_D, rect, radius=12)
            stroke_rect(screen, C.ACCENT, rect, 1, radius=12)
        col = C.BLUE if on else C.TEXT2
        if key in ('home', '__menu__'):
            text_at(screen, '⌂' if key == 'home' else '⚙', FNT_MED, col, 42, rect.centery, 'mc')
        elif key == '__about__':
            GUI.info_icon(screen, 42, rect.centery, 10, col)
        else:
            _theme_icon(key, 42, rect.centery, col)
        text_at(screen, lab, GUI.fit_font(lab, left - 100, 21, False), C.WHITE if on else C.TEXT2, 70, rect.centery, 'ml')
        if key.startswith('__'):
            MAIN_RECTS[key] = rect
        else:
            if key == 'home':
                MAIN_RECTS['__main__'] = rect
            GUI.HITS.append((f'photo:{key}' if key in ('home', 'themes') else f'photo:theme:{key}', rect))
        yy += step


def _theme_thumb(key, w, h):
    k = (key, w, h)
    if k not in _THEMES['thumbs']:
        try:
            img = pygame.image.load(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'themes', key + '.jpg')).convert()
            _THEMES['thumbs'][k] = pygame.transform.smoothscale(img, (w, h))
        except Exception as e:
            print('theme thumb:', e)
            _THEMES['thumbs'][k] = None
    return _THEMES['thumbs'][k]


def _star(cx, cy, r, on):
    pts = [(cx + (r if i % 2 == 0 else r * 0.42) * math.sin(i * math.pi / 5),
            cy - (r if i % 2 == 0 else r * 0.42) * math.cos(i * math.pi / 5)) for i in range(10)]
    pygame.draw.polygon(screen, _A_YEL if on else C.TEXT2, pts, 0 if on else 2)


def draw_themes():
    global MAIN_RECTS
    MAIN_RECTS = {}
    GUI.HITS.clear()
    uk = _uk()
    screen.fill(C.BG)
    left = _sidebar('__themes__')
    x0, gap = left + 36, 24
    text_at(screen, 'Теми екрана' if uk else 'Screen themes', _wf(34, True), C.WHITE, x0, 40, 'ml')
    sub = ('Торкніться, щоб увімкнути. Зірочка — показувати в боковому меню.' if uk
           else 'Tap to turn on. Star: show in the side menu.')
    text_at(screen, sub, _wf(19), C.TEXT2, x0, 80, 'ml')
    cur, favs = _theme_now(), _theme_favs()
    cw, ch = (C.W - x0 - 36 - gap) // 2, (C.H - 106 - 14 - 12) // 2
    th = ch - 86
    tw = th * 16 // 9
    for i, key in enumerate(_theme_keys()):
        r = pygame.Rect(x0 + (i % 2) * (cw + gap), 106 + (i // 2) * (ch + 12), cw, ch)
        on = key == cur
        fill_rect(screen, C.ACCENT_D if on else C.PANEL, r, radius=16)
        stroke_rect(screen, C.ACCENT if on else C.BORDER, r, 3 if on else 1, radius=16)
        img = _theme_thumb(key, tw, th)
        if img:
            screen.blit(img, (r.centerx - tw // 2, r.top + 12))
        name, desc = THEMES[key][0 if uk else 1]
        text_at(screen, name, _wf(25, True), C.WHITE, r.left + 18, r.bottom - 50, 'ml')
        text_at(screen, desc, _wf(17), C.TEXT2, r.left + 18, r.bottom - 21, 'ml')
        if on:
            text_at(screen, 'увімкнено' if uk else 'on', _wf(17, True), C.BLUE, r.right - 74, r.bottom - 48, 'mr')
        star = pygame.Rect(r.right - 70, r.bottom - 72, 70, 72)      # велика зона для пальця
        _star(star.centerx, star.centery, 17, key in favs)
        GUI.HITS.append((f'photo:star:{key}', star))                 # зірочка — раніше за картку
        GUI.HITS.append((f'photo:theme:{key}', r))
    pygame.display.update()


def _themes_open():
    return _THEMES['open'] and not _GUEST['shot']


_dcs_v733_prev = _dcs_v46


def _dcs_v46():
    if _themes_open():
        draw_themes()
    else:
        _dcs_v733_prev()


_page_screen_v733 = _page_screen


def _page_screen(delta):
    if _themes_open():
        _THEMES['open'] = False               # свайп закриває сторінку
        return None
    return _page_screen_v733(delta)


_tick_slideshow_v733 = _tick_slideshow


def _tick_slideshow():
    if not _themes_open():
        return _tick_slideshow_v733()
    if time.time() - _ui_last_touch[0] < THEMES_IDLE:
        return False
    _THEMES['open'] = False
    return True


_photo_tap_v733 = _photo_tap


def _photo_tap(act):
    what, _, key = act.split(':', 1)[1].partition(':')
    if what == 'themes':
        _THEMES['open'] = True
        _reveal_ui()
    elif what == 'star':
        _theme_star(key)
        _reveal_ui()
    elif what == 'theme':
        _THEMES['open'] = False
        _theme_set(key)
        _ui_last_touch[0] = time.time()
        _ui_shown[0] = not _auto_hide_enabled()      # одразу показуємо тему на весь екран
    else:
        if what == 'home':
            _THEMES['open'] = False
        return _photo_tap_v733(act)
    return None


_hook_set_screen_v733 = _hook_set_screen


def _hook_set_screen(name):
    _THEMES['open'] = False
    return _hook_set_screen_v733(name)


HOOKS['set_screen'] = _hook_set_screen


# ════════════════════════════════════════════════════════════════════════════
#  v7.35 — бокова панель перекриває екран і для дотиків: під нею нічого не натискається.
#  Раніше картка «Надворі» (намальована до панелі) перехоплювала «Про пристрій».
# ════════════════════════════════════════════════════════════════════════════
_PANEL = {'left': 0, 'hits': []}              # ширина панелі в поточному кадрі та її власні GUI.HITS
_NAV_KEYS = ('__main__', '__graphs__', '__data__', '__menu__', '__about__', '__exit__', '__bt__', '__pair__',
             '__photo__', '__hburger__')
_sidebar_v735 = _sidebar


def _sidebar(active_key):
    n = len(GUI.HITS)
    left = _sidebar_v735(active_key)
    _PANEL.update(left=left, hits=GUI.HITS[n:])
    return left


def _off_panel(rect):
    """Частина області, яку не закриває панель (або None)."""
    left = max(rect.left, _PANEL['left'])
    return pygame.Rect(left, rect.top, rect.right - left, rect.height) if rect.right > left else None


_draw_current_screen_v735 = _draw_current_screen


def _draw_current_screen():
    _PANEL.update(left=0, hits=[])
    _draw_current_screen_v735()
    if not _PANEL['left']:
        return
    own = _PANEL['hits']
    rest = [(act, _off_panel(r)) for act, r in GUI.HITS if not any(r is o for _a, o in own)]
    GUI.HITS[:] = own + [(act, r) for act, r in rest if r]
    _LP_ELEMS[:] = [(eid, r) for eid, r in ((e, _off_panel(q)) for e, q in _LP_ELEMS) if r]


_clickable_rects_v735 = clickable_rects


def clickable_rects() -> dict:
    """Спершу кнопки панелі, далі графіки поза нею. Службові області (__amb_out__, __room0__ …)
    не мають графіка — дотик по них нічого не відкриває."""
    out, charts = {}, {}
    for k, r in _clickable_rects_v735().items():
        if k in _NAV_KEYS:
            out[k] = r
        elif not k.startswith('__'):
            charts[k] = _off_panel(r)
    out.update((k, r) for k, r in charts.items() if r)
    return out


def _panel_item_at(pos):
    """Чи є під пальцем пункт відкритої панелі (щоб край екрана не ховав її замість натискання)."""
    if not _PANEL['left']:
        return False
    return any(r.collidepoint(pos) for _a, r in _PANEL['hits']) or \
        any(r.collidepoint(pos) for k, r in MAIN_RECTS.items() if k in _NAV_KEYS)


if __name__ == '__main__':
    main()
