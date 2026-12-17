# Копія ../../astro_calc.py (образ хаба збирається лише з server/hub). Оновлюйте разом.
"""astro_calc.py — локальний розрахунок ефемерид без інтернету й залежностей (v6.82).

Метод: орбітальні елементи й збурення за P. Schlyter «How to compute planetary positions»
(точність ~1–2′ для планет, ~0.5° для Місяця) — досить для знаків зодіаку, аспектів і ретроградів.
Довготи — тропічні на дату; для сидеричного зодіаку віднімається айанамша Лахірі.

API:
  positions(dt_utc, zodiac='tropical') -> {body: {lon, sign, sign_idx, deg, retro, speed}}
  chart(dt_utc, lat, lon, lang, zodiac, orb) -> повний словник для op astro
"""
import math
from datetime import datetime, timedelta, timezone

RAD = math.pi / 180.0

BODIES = ['sun', 'moon', 'mercury', 'venus', 'mars', 'jupiter', 'saturn', 'uranus', 'neptune', 'pluto']
NAMES = {
    'sun': ('Сонце', 'Sun', '☉'), 'moon': ('Місяць', 'Moon', '☽'), 'mercury': ('Меркурій', 'Mercury', '☿'),
    'venus': ('Венера', 'Venus', '♀'), 'mars': ('Марс', 'Mars', '♂'), 'jupiter': ('Юпітер', 'Jupiter', '♃'),
    'saturn': ('Сатурн', 'Saturn', '♄'), 'uranus': ('Уран', 'Uranus', '♅'), 'neptune': ('Нептун', 'Neptune', '♆'),
    'pluto': ('Плутон', 'Pluto', '♇'),
}
SIGNS = [
    ('Овен', 'Aries', '♈', 'fire'), ('Телець', 'Taurus', '♉', 'earth'), ('Близнюки', 'Gemini', '♊', 'air'),
    ('Рак', 'Cancer', '♋', 'water'), ('Лев', 'Leo', '♌', 'fire'), ('Діва', 'Virgo', '♍', 'earth'),
    ('Терези', 'Libra', '♎', 'air'), ('Скорпіон', 'Scorpio', '♏', 'water'), ('Стрілець', 'Sagittarius', '♐', 'fire'),
    ('Козеріг', 'Capricorn', '♑', 'earth'), ('Водолій', 'Aquarius', '♒', 'air'), ('Риби', 'Pisces', '♓', 'water'),
]
ELEMENTS = {'fire': ('Вогонь', 'Fire'), 'earth': ('Земля', 'Earth'), 'air': ('Повітря', 'Air'), 'water': ('Вода', 'Water')}
ASPECTS = [  # (кут, ключ, uk, en, гліф, характер)
    (0, 'conj', "З'єднання", 'Conjunction', '☌', 'neutral'),
    (60, 'sext', 'Секстиль', 'Sextile', '⚹', 'soft'),
    (90, 'square', 'Квадрат', 'Square', '□', 'hard'),
    (120, 'trine', 'Тригон', 'Trine', '△', 'soft'),
    (180, 'opp', 'Опозиція', 'Opposition', '☍', 'hard'),
]
ASPECT_TXT = {
    'conj': ('злиття енергій — тема посилюється', 'energies merge — the theme is amplified'),
    'sext': ('легка можливість — варто скористатися', 'an easy opportunity — worth using'),
    'square': ('напруга й тертя — рушій змін', 'tension and friction — a driver of change'),
    'trine': ('гармонія, все йде легко', 'harmony, things flow easily'),
    'opp': ('протистояння — шукайте баланс', 'polarity — look for balance'),
}
MOON_SIGN_TXT = [
    ('енергія й рішучість — добре починати', 'energy and drive — good for starting things'),
    ('спокій і практичність — гроші, сад, смачна їжа', 'calm and practical — money, garden, good food'),
    ('спілкування, листи, навчання, дрібні поїздки', 'talking, writing, learning, short trips'),
    ('дім, родина, затишок; емоції сильніші', 'home, family, comfort; stronger emotions'),
    ('творчість, свята, впевненість у собі', 'creativity, celebrations, self-confidence'),
    ('порядок, здоров\'я, дрібна робота', 'order, health, detailed work'),
    ('стосунки, домовленості, краса', 'relationships, agreements, beauty'),
    ('глибина, пристрасть, завершення старого', 'depth, passion, closing old matters'),
    ('плани, подорожі, нові знання', 'plans, travel, new knowledge'),
    ('дисципліна, кар\'єра, довгі справи', 'discipline, career, long-term work'),
    ('друзі, ідеї, техніка, несподіванки', 'friends, ideas, tech, surprises'),
    ('інтуїція, відпочинок, мистецтво; менше рішень', 'intuition, rest, art; fewer decisions'),
]


def _norm(x):
    return x % 360.0


def _day_number(dt):
    """d — доба від 2000-01-00.0 UT (Schlyter)."""
    if dt.tzinfo is not None:
        dt = dt.astimezone(timezone.utc).replace(tzinfo=None)
    jd = (dt - datetime(2000, 1, 1, 12)).total_seconds() / 86400.0 + 2451545.0
    return jd - 2451543.5


def _elements(body, d):
    if body == 'sun':
        return 0.0, 0.0, 282.9404 + 4.70935e-5 * d, 1.0, 0.016709 - 1.151e-9 * d, 356.0470 + 0.9856002585 * d
    if body == 'moon':
        return (125.1228 - 0.0529538083 * d, 5.1454, 318.0634 + 0.1643573223 * d, 60.2666, 0.054900,
                115.3654 + 13.0649929509 * d)
    t = {
        'mercury': (48.3313, 3.24587e-5, 7.0047, 5.00e-8, 29.1241, 1.01444e-5, 0.387098, 0, 0.205635, 5.59e-10, 168.6562, 4.0923344368),
        'venus': (76.6799, 2.46590e-5, 3.3946, 2.75e-8, 54.8910, 1.38374e-5, 0.723330, 0, 0.006773, -1.302e-9, 48.0052, 1.6021302244),
        'mars': (49.5574, 2.11081e-5, 1.8497, -1.78e-8, 286.5016, 2.92961e-5, 1.523688, 0, 0.093405, 2.516e-9, 18.6021, 0.5240207766),
        'jupiter': (100.4542, 2.76854e-5, 1.3030, -1.557e-7, 273.8777, 1.64505e-5, 5.20256, 0, 0.048498, 4.469e-9, 19.8950, 0.0830853001),
        'saturn': (113.6634, 2.38980e-5, 2.4886, -1.081e-7, 339.3939, 2.97661e-5, 9.55475, 0, 0.055546, -9.499e-9, 316.9670, 0.0334442282),
        'uranus': (74.0005, 1.3978e-5, 0.7733, 1.9e-8, 96.6612, 3.0565e-5, 19.18171, -1.55e-8, 0.047318, 7.45e-9, 142.5905, 0.011725806),
        'neptune': (131.7806, 3.0173e-5, 1.7700, -2.55e-7, 272.8461, -6.027e-6, 30.05826, 3.313e-8, 0.008606, 2.15e-9, 260.2471, 0.005995147),
    }[body]
    return (t[0] + t[1] * d, t[2] + t[3] * d, t[4] + t[5] * d, t[6] + t[7] * d, t[8] + t[9] * d, t[10] + t[11] * d)


def _kepler(M, e):
    M = _norm(M) * RAD
    E = M + e * math.sin(M) * (1.0 + e * math.cos(M))
    for _ in range(8):
        E = E - (E - e * math.sin(E) - M) / (1 - e * math.cos(E))
    return E


def _orbit_xyz(N, i, w, a, e, M):
    E = _kepler(M, e)
    xv = a * (math.cos(E) - e)
    yv = a * (math.sqrt(1 - e * e) * math.sin(E))
    v = math.atan2(yv, xv)
    r = math.hypot(xv, yv)
    N, i, w = N * RAD, i * RAD, w * RAD
    vw = v + w
    x = r * (math.cos(N) * math.cos(vw) - math.sin(N) * math.sin(vw) * math.cos(i))
    y = r * (math.sin(N) * math.cos(vw) + math.cos(N) * math.sin(vw) * math.cos(i))
    z = r * (math.sin(vw) * math.sin(i))
    return x, y, z


def _sun_xy(d):
    N, i, w, a, e, M = _elements('sun', d)
    E = _kepler(M, e)
    xv = math.cos(E) - e
    yv = math.sqrt(1 - e * e) * math.sin(E)
    v = math.atan2(yv, xv)
    r = math.hypot(xv, yv)
    lon = v + w * RAD
    return r * math.cos(lon), r * math.sin(lon), _norm(lon / RAD)


def _moon_lon(d):
    N, i, w, a, e, M = _elements('moon', d)
    x, y, z = _orbit_xyz(N, i, w, a, e, M)
    lon = _norm(math.atan2(y, x) / RAD)
    Ms = _norm(_elements('sun', d)[5])
    ws = _elements('sun', d)[2]
    Mm = _norm(M)
    Ls = Ms + ws
    Lm = Mm + w + N
    D = Lm - Ls
    F = Lm - N
    s = lambda deg: math.sin(deg * RAD)
    lon += (-1.274 * s(Mm - 2 * D) + 0.658 * s(2 * D) - 0.186 * s(Ms) - 0.059 * s(2 * Mm - 2 * D)
            - 0.057 * s(Mm - 2 * D + Ms) + 0.053 * s(Mm + 2 * D) + 0.046 * s(2 * D - Ms) + 0.041 * s(Mm - Ms)
            - 0.035 * s(D) - 0.031 * s(Mm + Ms) - 0.015 * s(2 * F - 2 * D) + 0.011 * s(Mm - 4 * D))
    return _norm(lon)


def _pluto_helio(d):
    S = (50.03 + 0.033459652 * d) * RAD
    P = (238.95 + 0.003968789 * d) * RAD
    sn, cs = math.sin, math.cos
    lon = (238.9508 + 0.00400703 * d - 19.799 * sn(P) + 19.848 * cs(P) + 0.897 * sn(2 * P) - 4.956 * cs(2 * P)
           + 0.610 * sn(3 * P) + 1.211 * cs(3 * P) - 0.341 * sn(4 * P) - 0.190 * cs(4 * P) + 0.128 * sn(5 * P)
           - 0.034 * cs(5 * P) - 0.038 * sn(6 * P) + 0.031 * cs(6 * P) + 0.020 * sn(S - P) - 0.010 * cs(S - P))
    lat = (-3.9082 - 5.453 * sn(P) - 14.975 * cs(P) + 3.527 * sn(2 * P) + 1.673 * cs(2 * P) - 1.051 * sn(3 * P)
           + 0.328 * cs(3 * P) + 0.179 * sn(4 * P) - 0.292 * cs(4 * P) + 0.019 * sn(5 * P) + 0.100 * cs(5 * P)
           - 0.031 * sn(6 * P) - 0.026 * cs(6 * P) + 0.011 * cs(S - P))
    r = (40.72 + 6.68 * sn(P) + 6.90 * cs(P) - 1.18 * sn(2 * P) - 0.03 * cs(2 * P) + 0.15 * sn(3 * P)
         - 0.14 * cs(3 * P))
    return lon, lat, r


def geo_lon(body, d):
    """Геоцентрична тропічна екліптична довгота (°) на дату."""
    if body == 'sun':
        return _sun_xy(d)[2]
    if body == 'moon':
        return _moon_lon(d)
    xs, ys, _ = _sun_xy(d)
    if body == 'pluto':
        lon, lat, r = _pluto_helio(d)
        lon, lat = lon * RAD, lat * RAD
        xh, yh = r * math.cos(lon) * math.cos(lat), r * math.sin(lon) * math.cos(lat)
    else:
        N, i, w, a, e, M = _elements(body, d)
        xh, yh, zh = _orbit_xyz(N, i, w, a, e, M)
        if body in ('jupiter', 'saturn', 'uranus'):
            lon = math.atan2(yh, xh) / RAD
            lat = math.atan2(zh, math.hypot(xh, yh))
            r = math.sqrt(xh * xh + yh * yh + zh * zh)
            Mj = _norm(_elements('jupiter', d)[5]); Msa = _norm(_elements('saturn', d)[5])
            Mu = _norm(_elements('uranus', d)[5])
            s = lambda deg: math.sin(deg * RAD)
            c = lambda deg: math.cos(deg * RAD)
            if body == 'jupiter':
                lon += (-0.332 * s(2 * Mj - 5 * Msa - 67.6) - 0.056 * s(2 * Mj - 2 * Msa + 21) + 0.042 * s(3 * Mj - 5 * Msa + 21)
                        - 0.036 * s(Mj - 2 * Msa) + 0.022 * c(Mj - Msa) + 0.023 * s(2 * Mj - 3 * Msa + 52)
                        - 0.016 * s(Mj - 5 * Msa - 69))
            elif body == 'saturn':
                lon += (0.812 * s(2 * Mj - 5 * Msa - 67.6) - 0.229 * c(2 * Mj - 4 * Msa - 2) + 0.119 * s(Mj - 2 * Msa - 3)
                        + 0.046 * s(2 * Mj - 6 * Msa - 69) + 0.014 * s(Mj - 3 * Msa + 32))
            else:
                lon += 0.040 * s(Msa - 2 * Mu + 6) + 0.035 * s(Msa - 3 * Mu + 33) - 0.015 * s(Mj - Mu + 20)
            lr = lon * RAD
            xh, yh = r * math.cos(lr) * math.cos(lat), r * math.sin(lr) * math.cos(lat)
    return _norm(math.atan2(yh + ys, xh + xs) / RAD)


def ayanamsa(d):
    """Айанамша Лахірі (наближено): ≈23.857° у 2000 р. + 50.29″/рік."""
    return 23.857 + (d / 365.25) * 0.013969


def _sign(lon, lang):
    idx = int(lon // 30) % 12
    s = SIGNS[idx]
    return idx, (s[0] if lang == 'uk' else s[1]), s[2], s[3]


def _fmt_deg(lon):
    x = lon % 30
    dd = int(x)
    mm = int(round((x - dd) * 60))
    if mm == 60:
        dd, mm = dd + 1, 0
    return f'{dd}°{mm:02d}′'


def _speed(body, d):
    a, b = geo_lon(body, d - 0.5), geo_lon(body, d + 0.5)
    return ((b - a + 540) % 360) - 180       # °/добу


def _station(body, d, direction, limit):
    """Найближча доба, коли знак швидкості змінюється (direction +1 — вперед, -1 — назад)."""
    s0 = _speed(body, d) < 0
    step = direction
    for k in range(1, limit + 1):
        if (_speed(body, d + step * k) < 0) != s0:
            return d + step * k
    return None


def _date_of(d):
    return (datetime(2000, 1, 1) + timedelta(days=d - 1.0)).strftime('%Y-%m-%d')


def positions(dt_utc, zodiac='tropical', lang='uk'):
    d = _day_number(dt_utc)
    aya = ayanamsa(d) if zodiac == 'sidereal' else 0.0
    out = {}
    for b in BODIES:
        lon = _norm(geo_lon(b, d) - aya)
        sp = _speed(b, d) if b not in ('sun', 'moon') else (0.9856 if b == 'sun' else 13.18)
        idx, sname, sglyph, elem = _sign(lon, lang)
        nm = NAMES[b]
        out[b] = {'name': nm[0] if lang == 'uk' else nm[1], 'glyph': nm[2], 'lon': round(lon, 2),
                  'sign': sname, 'sign_glyph': sglyph, 'sign_idx': idx, 'deg': _fmt_deg(lon),
                  'element': ELEMENTS[elem][0 if lang == 'uk' else 1],
                  'speed': round(sp, 3), 'retro': sp < 0}
    return out


def angles(dt_utc, lat, lon, zodiac='tropical'):
    """Асцендент і MC (°)."""
    d = _day_number(dt_utc)
    jd = d + 2451543.5
    gmst = _norm(280.46061837 + 360.98564736629 * (jd - 2451545.0))
    ramc = _norm(gmst + lon) * RAD
    eps = (23.4393 - 3.563e-7 * d) * RAD
    phi = max(-89.0, min(89.0, lat)) * RAD
    asc = math.atan2(math.cos(ramc), -(math.sin(ramc) * math.cos(eps) + math.tan(phi) * math.sin(eps)))
    mc = math.atan2(math.sin(ramc), math.cos(ramc) * math.cos(eps))
    aya = ayanamsa(d) if zodiac == 'sidereal' else 0.0
    return _norm(asc / RAD - aya), _norm(mc / RAD - aya)


def aspects(pos, orb=6.0, lang='uk', limit=14):
    keys = [k for k in BODIES if k in pos]
    out = []
    for i, a in enumerate(keys):
        for b in keys[i + 1:]:
            diff = abs(pos[a]['lon'] - pos[b]['lon']) % 360
            diff = 360 - diff if diff > 180 else diff
            for ang, key, uk, en, gl, kind in ASPECTS:
                o = orb + (2 if 'sun' in (a, b) or 'moon' in (a, b) else 0)
                if abs(diff - ang) <= o:
                    out.append({'a': a, 'b': b, 'a_name': pos[a]['name'], 'b_name': pos[b]['name'],
                                'a_glyph': pos[a]['glyph'], 'b_glyph': pos[b]['glyph'],
                                'type': key, 'name': uk if lang == 'uk' else en, 'glyph': gl, 'kind': kind,
                                'orb': round(abs(diff - ang), 1),
                                'text': ASPECT_TXT[key][0 if lang == 'uk' else 1]})
                    break
    out.sort(key=lambda x: x['orb'])
    return out[:limit]


def retro_detail(dt_utc, lang='uk'):
    """Ретроградні планети з датами (розрахунок): як wx.retrograde_detail, але на будь-який рік."""
    d = _day_number(dt_utc)
    out = []
    for b in BODIES[2:]:
        if _speed(b, d) >= 0:
            continue
        lim = 200 if b in ('mercury', 'venus', 'mars') else 190
        st = _station(b, d, -1, lim)
        en = _station(b, d, +1, lim)
        start = st if st is not None else d
        end = en if en is not None else d
        total = max(1, int(round(end - start)))
        left = max(0, int(round(end - d)))
        prog = 1.0 - left / total
        if lang == 'uk':
            phase = 'початок' if prog < 0.34 else 'середина' if prog < 0.67 else 'кінець'
        else:
            phase = 'start' if prog < 0.34 else 'middle' if prog < 0.67 else 'end'
        nm = NAMES[b]
        out.append({'key': b, 'planet': nm[0] if lang == 'uk' else nm[1], 'glyph': nm[2],
                    'start': datetime.strptime(_date_of(start), '%Y-%m-%d').strftime('%d.%m'),
                    'end': datetime.strptime(_date_of(end), '%Y-%m-%d').strftime('%d.%m'),
                    'start_date': _date_of(start), 'end_date': _date_of(end),
                    'days_left': left, 'total': total, 'progress': prog, 'phase': phase})
    return out


def next_retro(dt_utc, lang='uk', bodies=('mercury', 'venus', 'mars')):
    """Наступний ретроград для швидких планет: [{key, planet, glyph, start_date, in_days}]."""
    d = _day_number(dt_utc)
    out = []
    for b in bodies:
        if _speed(b, d) < 0:
            continue
        st = _station(b, d, +1, 800)
        if st is None:
            continue
        nm = NAMES[b]
        out.append({'key': b, 'planet': nm[0] if lang == 'uk' else nm[1], 'glyph': nm[2],
                    'start_date': _date_of(st), 'in_days': int(round(st - d))})
    out.sort(key=lambda x: x['in_days'])
    return out


def chart(dt_utc, lat, lon, lang='uk', zodiac='tropical', orb=6.0, moon_age=None):
    pos = positions(dt_utc, zodiac, lang)
    asc, mc = angles(dt_utc, lat, lon, zodiac)
    ai, an, ag, _ = _sign(asc, lang)
    mi, mn, mg, _ = _sign(mc, lang)
    msi = pos['moon']['sign_idx']
    lunar_day = None
    if moon_age is not None:
        lunar_day = min(30, int(moon_age) + 1)
    # стихії: скільки планет у кожній
    el = {}
    for b in BODIES:
        el[pos[b]['element']] = el.get(pos[b]['element'], 0) + 1
    return {
        'zodiac': zodiac,
        'sun_sign': {'sign': pos['sun']['sign'], 'glyph': pos['sun']['sign_glyph'], 'deg': pos['sun']['deg']},
        'moon_sign': {'sign': pos['moon']['sign'], 'glyph': pos['moon']['sign_glyph'], 'deg': pos['moon']['deg'],
                      'text': MOON_SIGN_TXT[msi][0 if lang == 'uk' else 1]},
        'asc': {'sign': an, 'glyph': ag, 'deg': _fmt_deg(asc), 'lon': round(asc, 2)},
        'mc': {'sign': mn, 'glyph': mg, 'deg': _fmt_deg(mc), 'lon': round(mc, 2)},
        'lunar_day': lunar_day,
        'planets': [dict(pos[b], key=b) for b in BODIES],
        'aspects': aspects(pos, orb, lang),
        'elements': el,
    }


# ── Астрономія: справжні сузір'я вздовж екліптики (межі IAU, наближено, J2000) ──
CONSTELLATIONS = [  # (початок по екліптичній довготі, uk, en)
    (351.6, 'Риби', 'Pisces'), (28.7, 'Овен', 'Aries'), (53.4, 'Телець', 'Taurus'), (90.1, 'Близнюки', 'Gemini'),
    (118.2, 'Рак', 'Cancer'), (138.1, 'Лев', 'Leo'), (174.1, 'Діва', 'Virgo'), (218.0, 'Терези', 'Libra'),
    (241.1, 'Скорпіон', 'Scorpius'), (247.7, 'Змієносець', 'Ophiuchus'), (266.3, 'Стрілець', 'Sagittarius'),
    (299.7, 'Козеріг', 'Capricornus'), (327.9, 'Водолій', 'Aquarius'),
]


def constellation(lon_tropical, d=0.0, lang='uk'):
    lon = _norm(lon_tropical - 3.82394e-5 * (d + 1.5))      # на дату → J2000
    cur = CONSTELLATIONS[0]                                  # Риби: 351.6…28.7 (через 0°)
    for c in CONSTELLATIONS[1:]:
        if c[0] <= lon < 351.6:
            cur = c
    return cur[1] if lang == 'uk' else cur[2]


def sky(dt_utc, lang='uk'):
    """Лише астрономія: де планети (сузір'я, а не знаки), напрям руху."""
    d = _day_number(dt_utc)
    out = []
    for b in BODIES:
        lon = geo_lon(b, d)
        sp = _speed(b, d) if b not in ('sun', 'moon') else (0.9856 if b == 'sun' else 13.18)
        nm = NAMES[b]
        out.append({'key': b, 'name': nm[0] if lang == 'uk' else nm[1], 'glyph': nm[2], 'lon': round(lon, 2),
                    'constellation': constellation(lon, d, lang), 'speed': round(sp, 3), 'retro': sp < 0})
    return out
