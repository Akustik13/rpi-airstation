"""Браслет у щоденнику й поради.

- body_norms / body_today — «ваша норма» сну, пульсу спокою й кроків (медіана за 30 днів) і як сьогодні
  від неї відхиляється: для ранкового звіту й картки «Сьогодні».
- body_links — з чим пов'язані сон і пульс спокою: повітря в спальні вночі (CO₂, температура, вологість),
  тиск, магнітні бурі, Місяць, кроки й заняття напередодні, стрес, алкоголь.
- advice — поради з власних висновків людини: що робити, з порогами з її ж даних.
Статистика, не діагноз.
"""
import calendar
import time

import diary as dm

NORM_DAYS = 30
NORM_MIN = 5          # стільки днів треба, щоб казати «зазвичай»
LINK_MIN = 10         # днів з даними браслета для пошуку зв'язків
LINK_NEED = 14


def _day(ts, tz=0):
    return time.strftime('%Y-%m-%d', time.gmtime(ts + (tz or 0) * 60))


def _prev_day(day):
    t = calendar.timegm(time.strptime(day, '%Y-%m-%d')) - 86400
    return time.strftime('%Y-%m-%d', time.gmtime(t))


def body_norms(health, now, tz=0):
    """Звичні значення людини (медіана за 30 днів до сьогодні): sleep_norm, rhr_norm, steps_norm."""
    return dm.health_norms(health, now, tz, NORM_DAYS, NORM_MIN)


def _steps_txt(v):
    s = str(int(round(v)))
    return s if len(s) <= 3 else s[:-3] + ' ' + s[-3:]


def body_today(f):
    """Що сьогодні з браслета відносно норми: {items:[{key, emoji, label, text, norm, zone, note}], text}.
    f — фактори зараз (з health_factors і body_norms)."""
    items = []
    s, sn = f.get('sleep_h'), f.get('sleep_norm')
    if s is not None:
        zone = 'bad' if s < 5 or (sn and s <= sn - 1.5) else 'warn' if s < 6 or (sn and s <= sn - 1) else 'good'
        note = ('менше звичного' if sn and s <= sn - 1 else 'більше звичного' if sn and s >= sn + 1 else
                'як зазвичай' if sn else '')
        items.append({'key': 'sleep', 'emoji': '😴', 'label': 'Сон за ніч', 'text': f'{dm._fmt(s, 1)} год',
                      'norm': None if sn is None else f'зазвичай {dm._fmt(sn, 1)} год', 'zone': zone, 'note': note})
    r, rn = f.get('rhr'), f.get('rhr_norm')
    if r is not None:
        d = r - rn if rn else 0
        zone = 'bad' if d >= 8 else 'warn' if d >= 4 else 'good'
        note = (f'на {int(d)} вище звичного' if d >= 4 else f'на {int(-d)} нижче звичного' if d <= -4 else
                'як зазвичай' if rn else '')
        items.append({'key': 'rhr', 'emoji': '❤️', 'label': 'Пульс спокою', 'text': f'{int(r)} уд/хв',
                      'norm': None if rn is None else f'зазвичай {rn}', 'zone': zone, 'note': note})
    st, stn = f.get('steps_prev'), f.get('steps_norm')
    if st is not None:
        zone = 'warn' if (stn and st < stn * 0.5) or st < 3000 else 'good'
        note = ('менше звичного' if stn and st < stn * 0.7 else 'більше звичного' if stn and st > stn * 1.3 else
                'як зазвичай' if stn else '')
        items.append({'key': 'steps', 'emoji': '👟', 'label': 'Кроки вчора', 'text': _steps_txt(st),
                      'norm': None if stn is None else f'зазвичай {_steps_txt(stn)}', 'zone': zone, 'note': note})
    parts = []
    for it in items:
        p = f'{it["label"].lower()} {it["text"]}'
        if it['note'] and it['note'] != 'як зазвичай':
            p += f' ({it["note"]})'
        parts.append(p)
    text = ''
    if parts:
        text = parts[0][0].upper() + '; '.join(parts)[1:] + '.'
    return {'items': items, 'text': text}


# --- з чим пов'язані сон і пульс ---
NIGHT_FACTORS = ('co2', 't_in', 'h_in', 'voc', 'iaq', 'pm25_in', 'p', 'dp24', 'kp', 't_out', 'moon_ill')
BODY_TARGETS = {'sleep_h': ('сон', 'год', 1, 'довший', 'коротший'),
                'rhr': ('пульс спокою', 'уд/хв', 0, 'вищий', 'нижчий')}
PREV_TAGS = {  # що було напередодні (з записів щоденника)
    'c_stress': 'стрес напередодні', 'c_food': 'їжа чи алкоголь напередодні', 'c_ill': 'хворіли',
    'm_sleep': 'снодійне', 'a_party': 'гості, свято напередодні',
}
NIGHT_NAMES = {'co2': 'CO₂ у спальні вночі', 't_in': 'температура в спальні вночі',
               'h_in': 'вологість у спальні вночі', 'voc': 'леткі речовини (VOC) вночі',
               'iaq': 'якість повітря в спальні вночі (оцінка)',
               'pm25_in': 'пил PM2.5 у кімнаті вночі',
               'stuffy_prev': 'годин у задусі (CO₂) напередодні', 'away_prev': 'годин не вдома напередодні'}
AIR_FACTORS = ('stuffy_prev', 'away_prev')     # зі звітів «повітря навколо мене» (air_report)


def body_links(health, nights, tags_by_day, min_days=LINK_MIN, air=None):
    """Сон і пульс спокою ↔ ніч і напередодні.
    air {day: {stuffy_prev, away_prev}} — години попереднього дня зі звітів про повітря.
    health {day: {sleep_h, steps, rhr}}; nights {day: фактори о 3:00 тієї ночі}; tags_by_day {day: set(теги)}.
    → {n, need, ready, links:[{target, factor, text, strength, rho|diff, p, q}]}"""
    rows = []
    for day, h in sorted((health or {}).items()):
        prev = _prev_day(day)
        f = {**(nights.get(day) or {}), **((air or {}).get(day) or {})}
        hp = health.get(prev) or {}
        if hp.get('steps') is not None:
            f['steps_prev'] = hp['steps']
        if h.get('sleep_h') is not None:
            f['sleep_h'] = h['sleep_h']
        tg = set(tags_by_day.get(prev) or ())
        rows.append((day, h, f, tg))
    n = sum(1 for _, h, _, _ in rows if h.get('sleep_h') is not None or h.get('rhr') is not None)
    out = {'n': n, 'need': LINK_NEED, 'ready': n >= LINK_NEED, 'links': []}
    if n < min_days:
        return out
    tests = []
    acts = sorted({t for _, _, _, tg in rows for t in tg if t.startswith('a_') or t in PREV_TAGS})
    for tk, (tname, tunit, tnd, hi_w, lo_w) in BODY_TARGETS.items():
        for fk in NIGHT_FACTORS + AIR_FACTORS + ('steps_prev', 'sleep_h'):
            if fk == tk:
                continue
            pairs = [(f[fk], h[tk]) for _, h, f, _ in rows if f.get(fk) is not None and h.get(tk) is not None]
            if len(pairs) < min_days:
                continue
            xs, ys = [a for a, _ in pairs], [b for _, b in pairs]
            rho, p = dm.spearman(xs, ys)
            if rho is None:
                continue
            sx = sorted(xs)
            q1, q3 = dm._quantile(sx, 1 / 3), dm._quantile(sx, 2 / 3)
            if q1 == q3:     # мало різних значень (напр. CO₂ округлений) — ділимо навпіл по цьому значенню
                lo_x = [a for a in xs if a < q1]
                q1 = max(lo_x) if len(lo_x) >= 3 else q1
                q3 = min([a for a in xs if a > q1] or [q3])
            lo = [b for a, b in pairs if a <= q1]
            hi = [b for a, b in pairs if a >= q3]
            if len(lo) < 3 or len(hi) < 3 or q1 == q3:
                continue
            m_lo, m_hi = dm._mean(lo), dm._mean(hi)
            fname, funit, fnd_ = _fname(fk)
            word = hi_w if m_hi > m_lo else lo_w
            text = (f'{tname[0].upper() + tname[1:]} {word}, коли {fname} {"більше" if fk in AIR_FACTORS else "вище"} (≥ {dm._fmt(q3, fnd_, funit, fk == "dp24")}): '
                    f'{dm._fmt(m_hi, tnd, tunit)} проти {dm._fmt(m_lo, tnd, tunit)}')
            tests.append((p, {'kind': 'num', 'target': tk, 'factor': fk, 'rho': round(rho, 2), 'p': round(p, 4),
                              'n': len(pairs), 'hi': {'thr': round(q3, 2), 'mean': round(m_hi, 2)},
                              'lo': {'thr': round(q1, 2), 'mean': round(m_lo, 2)}, 'label': fname,
                              'effect': round(m_hi - m_lo, 2), 'text': text}))
        for tag in acts:
            a = [h[tk] for _, h, _, tg in rows if tag in tg and h.get(tk) is not None]
            b = [h[tk] for _, h, _, tg in rows if tag not in tg and h.get(tk) is not None]
            if len(a) < dm.MIN_GROUP or len(b) < dm.MIN_GROUP:
                continue
            diff, p = dm.mann_whitney(a, b)
            if diff is None:
                continue
            nm = PREV_TAGS.get(tag) or (dm.SYM_NAME.get(tag, tag) + ' напередодні')
            word = hi_w if dm._mean(a) > dm._mean(b) else lo_w
            text = (f'Після «{nm}» {tname} {word}: {dm._fmt(dm._mean(a), tnd, tunit)} '
                    f'проти {dm._fmt(dm._mean(b), tnd, tunit)}')
            tests.append((p, {'kind': 'tag', 'target': tk, 'factor': tag, 'p': round(p, 4), 'n': len(a) + len(b),
                              'n_in': len(a), 'n_out': len(b), 'label': nm,
                              'effect': round(dm._mean(a) - dm._mean(b), 2), 'text': text}))
    if not tests:
        return out
    qs = dm.bh_adjust([p for p, _ in tests])
    found = []
    for (p, t), q in zip(tests, qs):
        if p > 0.1 or q > dm.Q_MAX:
            continue
        t['q'] = round(q, 4)
        small = min(t.get('n_in', 99), t.get('n_out', 99))
        t['strength'] = dm._strength(p, q, t['n'], small)
        t['strength_text'] = dm.STRENGTH_UK[t['strength']]
        found.append(t)
    rank = {'strong': 0, 'medium': 1, 'weak': 2}
    found.sort(key=lambda t: (rank[t['strength']], t['p']))
    out['links'] = found[:10]
    out['tested'] = len(tests)
    return out


def _fname(fk):
    if fk in NIGHT_NAMES:
        name = NIGHT_NAMES[fk]
    elif fk == 'steps_prev':
        name = 'кроків напередодні'
    elif fk == 'sleep_h':
        name = 'сон минулої ночі'
    else:
        name = dm._low(dm.FACTORS[fk][0])
    _, unit, nd, _, _ = dm.FACTORS.get(fk, ('', '', 0, '', ''))
    return (name, 'год', 1) if fk in AIR_FACTORS else (name, unit, nd)


# --- поради ---
# Речення про попередження: якщо вони вже увімкнені — прибираємо, якщо вимкнені — додаємо кнопку (action 'warn').
WARN_TXT = 'Увімкніть попередження — щоденник скаже заздалегідь.'

# (фактор, напрям «гірше коли» hi|lo) → (емодзі, заголовок, що робити; {thr} — поріг із ваших даних)
ADVICE = {
    ('co2', 'hi'): ('🪟', 'Провітрюйте', 'Коли CO₂ вище {thr} ppm, вам гірше. Провітрюйте 10 хвилин, щойно CO₂ підходить до '
                   '1000 ppm, і обов\'язково перед сном. Станція може нагадати.'),
    ('h_in', 'lo'): ('💧', 'Зволожуйте повітря', 'Коли вологість у кімнаті нижче {thr} %, вам гірше. Тримайте 40–55 %: '
                    'зволожувач, мокрий рушник на батарею, менше гріти.'),
    ('h_in', 'hi'): ('🌬️', 'Менше вологи', 'Коли вологість вище {thr} %, вам гірше. Провітрюйте, осушувач, сушіть білизну не в кімнаті.'),
    ('t_in', 'hi'): ('🌡️', 'Прохолодніше в кімнаті', 'Коли в кімнаті вище {thr} °C, вам гірше. Спальня — 18–20 °C.'),
    ('t_in', 'lo'): ('🔥', 'Тепліше в кімнаті', 'Коли в кімнаті нижче {thr} °C, вам гірше — підігрійте до 20–22 °C.'),
    ('voc', 'hi'): ('🧪', 'Чистіше повітря', 'Коли VOC вище {thr}, вам гірше: провітрюйте після готування, прибирання, '
                   'не тримайте ароматизатори.'),
    ('iaq', 'hi'): ('🍃', 'Свіжіше повітря', 'Коли оцінка якості повітря з мітки вище {thr}, вам гірше: провітрюйте й '
                   'приберіть джерело запаху.'),
    ('dp24', 'lo'): ('🌡️', 'Дні падіння тиску', 'Коли тиск за добу падає (≤ {thr} гПа), вам гірше. У такі дні: більше води, '
                    'менше кави й алкоголю, не плануйте важкого. ' + WARN_TXT),
    ('dp3', 'lo'): ('🌡️', 'Різке падіння тиску', 'Коли тиск різко падає за 3 год, вам гірше: пауза, вода, свіже повітря. ' + WARN_TXT),
    ('p', 'lo'): ('🌡️', 'Низький тиск', 'При низькому атмосферному тиску (≤ {thr} гПа) вам гірше: вода, повільно вставати, легший день.'),
    ('p', 'hi'): ('🌡️', 'Високий тиск', 'При високому атмосферному тиску (≥ {thr} гПа) вам гірше: стежте за своїм тиском, менше солі.'),
    ('kp', 'hi'): ('🧲', 'Магнітні бурі', 'У дні бурь (Kp ≥ {thr}) вам гірше: раніше лягти, менше кави, '
                  'складне перенести. ' + WARN_TXT),
    ('kp_prev', 'hi'): ('🧲', 'Після магнітних бурь', 'Наступного дня після бурі вам гірше — плануйте його легшим.'),
    ('t_out', 'hi'): ('🥵', 'Спека', 'Коли надворі вище {thr} °C, вам гірше: вода, тінь, легкий одяг.'),
    ('t_out', 'lo'): ('🧣', 'Холод', 'Коли надворі нижче {thr} °C, вам гірше: тепліше вдягатися, берегти суглоби.'),
    ('dt24', 'lo'): ('🥶', 'Похолодання', 'Коли різко холоднішає, вам гірше: тепліше вдягтися заздалегідь.'),
    ('h_out', 'hi'): ('💧', 'Сирість', 'У сиру погоду вам гірше: тепло й сухо, не мерзнути.'),
    ('sleep_h', 'lo'): ('😴', 'Висипайтесь', 'Коли спите {thr} год і менше, вам гірше. Лягайте так, щоб спати '
                       'від {good} год — у такі ночі вам помітно краще.'),
    ('steps_prev', 'lo'): ('👟', 'Більше руху', 'Після днів, коли кроків менше {thr}, вам гірше. Прогулянка 30 хв '
                          'щодня — і наступного дня краще.'),
    ('steps_prev', 'hi'): ('🛋️', 'Відпочинок після навантажень', 'Після дуже активних днів (≥ {thr} кроків) вам гірше — '
                          'давайте тілу відновитися: сон, вода, розтяжка.'),
    ('rhr', 'hi'): ('❤️', 'Пульс спокою — сигнал', 'Коли пульс спокою вищий (≥ {thr}), вам гірше. Це ознака недосипу, '
                   'стресу чи застуди — у такі дні легше навантаження й більше сну.'),
    ('pollen_tree', 'hi'): ('🌳', 'Пилок дерев', 'Коли пилку дерев багато, вам гірше: вікна вдень закриті, після вулиці — вмитися.'),
    ('pollen_grass', 'hi'): ('🌾', 'Пилок трав', 'Коли пилку трав багато, вам гірше: вікна вдень закриті, окуляри надворі.'),
    ('pollen_weed', 'hi'): ('🌿', 'Пилок бур\'янів', 'Коли пилку бур\'янів багато, вам гірше: менше бути надворі ввечері.'),
    ('pm25_out', 'hi'): ('🌫️', 'Пил надворі', 'Коли надворі запилено, вам гірше: менше гуляти біля доріг, вікна закриті.'),
    ('pm10_out', 'hi'): ('🌫️', 'Пил надворі', 'Коли надворі багато пилу, вам гірше: вікна закриті, очищувач.'),
    ('pm1_in', 'hi'): ('🧹', 'Пил у кімнаті', 'Коли в кімнаті більше дрібного пилу, вам гірше: очищувач, вологе прибирання.'),
    ('pm25_in', 'hi'): ('🧹', 'Пил у кімнаті', 'Коли в кімнаті більше пилу PM2.5, вам гірше: очищувач, вологе прибирання, '
                       'витяжка під час готування.'),
    ('pm10_in', 'hi'): ('🧹', 'Пил у кімнаті', 'Коли в кімнаті більше пилу, вам гірше: вологе прибирання, провітрювання.'),
}
CAT_ADVICE = {
    ('storm', 1): ('🧲', 'Магнітні бурі', 'Під час бурь вам гірше: раніше лягти, менше кави, важливе — на інші дні. '
                   + WARN_TXT),
    ('p_fall', 1): ('🌡️', 'Різке падіння тиску', 'Коли тиск різко падає, вам гірше: вода, пауза, менше кави. ' + WARN_TXT),
    ('weekend', 0): ('🗓️', 'Будні важчі', 'У будні вам гірше, ніж у вихідні: перерви кожну годину, прогулянка в обід, '
                     'вечір без роботи.'),
    ('weekend', 1): ('🗓️', 'Вихідні важчі', 'У вихідні вам гірше: тримайте той самий час сну, рухайтесь, менше алкоголю.'),
    ('part', 'morning'): ('🌅', 'Ранки важчі', 'Зранку вам гірше: стабільний час підйому, склянка води, світло й рух у перші 30 хв.'),
    ('part', 'evening'): ('🌆', 'Вечори важчі', 'Увечері вам гірше: перерви вдень, легка вечеря, менше екрана.'),
}
TAG_ADVICE = {
    'c_stress': ('🧘', 'Стрес', 'Дні зі стресом у вас помітно гірші: 5 хв повільного дихання, прогулянка, межі робочого часу.'),
    'c_sleep': ('🛌', 'Недосип', 'Недосип у вас помітно погіршує день: однаковий час сну, без екрана за годину до сну.'),
    'c_food': ('🍷', 'Їжа й алкоголь', 'Після важкої їжі чи алкоголю вам гірше — помітьте, що саме, і зменшіть.'),
}


def _dir(f):
    """Гірше коли фактор вищий (hi) чи нижчий (lo) — для висновку виду num/sym."""
    if f['kind'] == 'num':
        return 'hi' if f['hi']['mean'] < f['lo']['mean'] else 'lo'
    if f['kind'] == 'sym':
        return 'hi' if f.get('effect', 0) > 0 else 'lo'
    return None


def _advice(ins, prof=None, links=None):
    """Поради з висновків людини: [{key, emoji, title, text, why, strength, personal}] — до 6 штук.
    Лише те, на що можна вплинути. Без висновків — загальні поради за анкетою (general=True)."""
    out, seen = [], set()
    for f in (ins or {}).get('findings') or ():
        if f.get('strength') == 'weak':
            continue
        key = tip = None
        kind = f['kind']
        if kind in ('num', 'sym'):
            d = _dir(f)
            key = (f['factor'], d)
            tip = ADVICE.get(key)
            if tip and kind == 'num':
                thr = f['hi']['thr'] if d == 'hi' else f['lo']['thr']
                good = f['lo']['thr'] if d == 'hi' else f['hi']['thr']
            elif tip:
                thr = good = f.get('mean_in')
        elif kind in ('cat', 'symcat'):
            key = (f['factor'], f.get('value'))
            tip = CAT_ADVICE.get(key)
            if tip and kind == 'cat' and f.get('effect', 0) > 0:
                tip = None      # у ці дні краще — порада не потрібна
            thr = good = None
        elif kind in ('act', 'actsym'):
            better = (f.get('effect', 0) > 0) if kind == 'act' else (f.get('effect', 0) < 0)
            nm = dm.SYM_NAME.get(f['factor'], f['factor'])
            key = (f['factor'], 'good' if better else 'bad')
            tip = (('💪', f'{nm} — вам на користь', f'Після «{nm}» вам краще. Тримайте регулярність.') if better else
                   ('⚖️', f'{nm} — обережніше', f'Після «{nm}» вам гірше: можливо, забагато. Спробуйте легше, '
                                                 f'більше води й сну після.'))
            thr = good = None
        elif kind == 'ctx':
            key = (f['factor'], 'ctx')
            tip = TAG_ADVICE.get(f['factor'])
            thr = good = None
        if not tip or key[0] in {k[0] for k in seen}:   # одна порада на фактор
            continue
        if tip[1].split()[-1] in {a['title'].split()[-1] for a in out}:   # «падіння тиску» вже є
            continue
        seen.add(key)
        emo, title, text = tip
        if thr is not None:
            nd = dm.FACTORS.get(f['factor'], ('', '', 0))[2]
            text = text.replace('{thr}', dm._fmt(thr, nd)).replace('{good}', dm._fmt(good, nd))
        out.append({'key': f'{key[0]}:{key[1]}', 'emoji': emo, 'title': title, 'text': text, 'why': f.get('text', ''),
                    'strength': f.get('strength'), 'strength_text': f.get('strength_text'), 'personal': True})
    # сон і пульс: що їм шкодить (з даних браслета)
    for l in (links or {}).get('links') or ():
        if l.get('strength') == 'weak' or len(out) >= 6:
            continue
        bad_hi = (l['target'] == 'sleep_h' and l['effect'] < 0) or (l['target'] == 'rhr' and l['effect'] > 0)
        if l['kind'] == 'num' and bad_hi and l['factor'] in ('co2', 't_in', 'voc', 'pm25_in'):
            what = {'co2': ('🪟', 'Провітрюйте спальню', f'Коли вночі CO₂ ≥ {dm._fmt(l["hi"]["thr"], 0)} ppm, '),
                    't_in': ('❄️', 'Прохолодніше в спальні', f'Коли вночі в спальні ≥ {dm._fmt(l["hi"]["thr"], 1)} °C, '),
                    'voc': ('🧪', 'Чистіше повітря вночі', 'Коли вночі більше летких речовин, '),
                    'pm25_in': ('🧹', 'Менше пилу в спальні', 'Коли вночі більше пилу, ')}[l['factor']]
            tail = ('ви спите менше. ' if l['target'] == 'sleep_h' else 'пульс спокою вищий. ')
            key = (f'night_{l["factor"]}', 'hi')
            if key in seen:
                continue
            seen.add(key)
            out.append({'key': f'{key[0]}:hi', 'emoji': what[0], 'title': what[1],
                        'text': what[2] + tail + 'Відчиніть кватирку на ніч або провітріть перед сном.',
                        'why': l['text'], 'strength': l['strength'], 'strength_text': l['strength_text'],
                        'personal': True})
        elif l['kind'] == 'tag' and bad_hi:
            key = (l['factor'], 'night')
            if key in seen:
                continue
            seen.add(key)
            out.append({'key': f'{l["factor"]}:night', 'emoji': '🌙', 'title': 'Що заважає сну',
                        'text': f'{l["text"]}. Спробуйте уникати цього ввечері.', 'why': l['text'],
                        'strength': l['strength'], 'strength_text': l['strength_text'], 'personal': True})
    if out:
        return out[:6]
    # поки висновків немає — кілька загальних порад за анкетою (позначено як загальні)
    prof = prof or {}
    bels = set(prof.get('beliefs') or ())
    conds = set(prof.get('conditions') or ())
    gen = []
    if bels & {'pressure', 'weather'} or conds & {'meteo', 'migraine', 'hypo', 'hyper'}:
        gen.append(('pressure:gen', '🌡️', 'Перепади тиску',
                    'У дні, коли тиск падає, — вода, менше кави. ' + WARN_TXT))
    if bels & {'storm'}:
        gen.append(('storm:gen', '🧲', 'Магнітні бурі', 'Під час бурі — раніше лягти, менше кави. Записи покажуть, чи це про вас. ' + WARN_TXT))
    gen.append(('air:gen', '🪟', 'Повітря вдома', 'CO₂ до 1000 ppm, вологість 40–55 %, у спальні 18–20 °C — це допомагає '
                'майже всім.'))
    gen.append(('sleep:gen', '😴', 'Сон', '7–9 год і однаковий час підйому — найсильніше, що впливає на самопочуття.'))
    return [{'key': k, 'emoji': e, 'title': t, 'text': x, 'why': '', 'strength': None, 'personal': False,
             'general': True} for k, e, t, x in gen[:3]]


def advice(ins, prof=None, links=None):
    """Поради (див. _advice); речення «увімкніть попередження» — лише коли вони вимкнені, з кнопкою."""
    on = (prof or {}).get('warn') is not False
    out = _advice(ins, prof, links)
    for a in out:
        if WARN_TXT in a['text']:
            if on:
                a['text'] = a['text'].replace(' ' + WARN_TXT, '').replace(WARN_TXT, '').strip()
            else:
                a['action'] = {'key': 'warn', 'label': 'Увімкнути попередження'}
    return out
