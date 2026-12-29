"""diary.py — щоденник самопочуття й пошук закономірностей (хаб, v6.91).

Людина відмічає самопочуття й настрій (1–5), за бажанням симптоми й нотатку.
До кожного запису хаб сам додає «фактори» на той момент:
  • зі станції (таблиця samples): тиск і його зміна за 3/24 год, температура/вологість
    надворі й у кімнаті, CO₂, VOC;
  • з інтернету (кешується в SQLite): погода Open-Meteo для координат (якщо станція
    не має вуличного датчика), Kp-індекс магнітних бур (GFZ Потсдам, остання доба — NOAA);
  • розраховані локально (astro_calc.py — копія станційного модуля): фаза Місяця,
    ретроградні планети; плюс вихідний/будній, пора доби.

Аналіз (insights) шукає, що помітно відрізняється: кореляція Спірмена для чисел,
порівняння груп (U-тест Манна–Уітні) для категорій і симптомів; поправка Бенджаміні–Хохберга
на множинні перевірки. Текст висновків — простою українською. Це статистика, не діагноз.

Модуль без залежностей окрім stdlib; мережеві завантаження — через aiohttp-сесію хаба.
"""
import json
import logging
import math
import re
import time
from datetime import datetime, timezone

import astro_calc

log = logging.getLogger('hub.diary')

KP_GFZ = 'https://kp.gfz-potsdam.de/app/json/?start={a}&end={b}&index=Kp'
KP_NOAA = 'https://services.swpc.noaa.gov/products/noaa-planetary-k-index.json'
KP_NOAA_FC = 'https://services.swpc.noaa.gov/products/noaa-planetary-k-index-forecast.json'
OM_FORECAST = ('https://api.open-meteo.com/v1/forecast?latitude={lat}&longitude={lon}'
               '&hourly=temperature_2m,relative_humidity_2m,pressure_msl,wind_speed_10m,precipitation,cloud_cover'
               '&past_days={past}&forecast_days=1&timezone=UTC&timeformat=unixtime')
OM_ARCHIVE = ('https://archive-api.open-meteo.com/v1/archive?latitude={lat}&longitude={lon}'
              '&hourly=temperature_2m,relative_humidity_2m,pressure_msl,wind_speed_10m,precipitation,cloud_cover'
              '&start_date={a}&end_date={b}&timezone=UTC&timeformat=unixtime')
# Пилок і пил надворі (CAMS, Європа; пилок — у сезон цвітіння)
OM_AQ = ('https://air-quality-api.open-meteo.com/v1/air-quality?latitude={lat}&longitude={lon}'
         '&hourly=pm2_5,pm10,alder_pollen,birch_pollen,olive_pollen,grass_pollen,mugwort_pollen,ragweed_pollen'
         '&past_days={past}&forecast_days=1&timezone=UTC&timeformat=unixtime')
UA = {'User-Agent': 'AirStation-hub/1.0'}

SYMPTOMS = [  # (ключ, назва, емодзі)
    ('headache', 'Головний біль', '🤕'),
    ('pressure', 'Скаче тиск', '💓'),
    ('joints', 'Ломить суглоби', '🦴'),
    ('sleep', 'Поганий сон', '😴'),
    ('fatigue', 'Втома', '🥱'),
    ('anxiety', 'Тривога', '😟'),
    ('dizzy', 'Запаморочення', '💫'),
    ('irritable', 'Дратівливість', '😤'),
    ('runny', 'Нежить, чхання', '🤧'),
    ('eyes', 'Сверблять, сльозяться очі', '👁️'),
    ('breath', 'Важко дихати, кашель', '😮‍💨'),
]
SYM_NAME = {k: n for k, n, _ in SYMPTOMS}
# Оцінки 1–5 (5 — добре): людина сама обирає, що оцінювати щоразу (напр. загальне самопочуття,
# головний біль, сон) — саме ці шкали показує віджет. Слова для шкал: «наскільки сильно» для
# болю й подібного, «як було» для сну.
SCALE_PAIN = ['', 'Дуже сильно', 'Сильно', 'Помірно', 'Ледь', 'Немає']
SCALE_QUALITY = ['', 'Жахливо', 'Погано', 'Так собі', 'Добре', 'Чудово']
SCORE_ITEMS = [  # (ключ, назва шкали, емодзі, слова, з якої оцінки вважати симптомом)
    ('headache', 'Головний біль', '🤕', SCALE_PAIN, 3),
    ('sleep', 'Сон', '😴', SCALE_QUALITY, 2),
    ('pressure', 'Тиск, серцебиття', '💓', SCALE_PAIN, 3),
    ('joints', 'Суглоби', '🦴', SCALE_PAIN, 3),
    ('fatigue', 'Втома', '🥱', SCALE_PAIN, 2),
    ('anxiety', 'Тривога', '😟', SCALE_PAIN, 3),
    ('dizzy', 'Запаморочення', '💫', SCALE_PAIN, 3),
    ('irritable', 'Дратівливість', '😤', SCALE_PAIN, 2),
    ('runny', 'Нежить, чхання', '🤧', SCALE_PAIN, 3),
    ('eyes', 'Очі (свербіж, сльози)', '👁️', SCALE_PAIN, 3),
    ('breath', 'Дихання, кашель', '😮‍💨', SCALE_PAIN, 3),
]
SCORE = {k: (n, e, w, t) for k, n, e, w, t in SCORE_ITEMS}
RATE_KEYS = ('well', 'mood') + tuple(SCORE)    # що можна обрати для оцінки
RATE_MAX = 6
# Уточнення — питаємо лише коли погано (1–2), і все необов'язкове.
CAUSES = [  # «З чим пов'язуєте?»
    ('c_stress', 'Стрес', '😣'),
    ('c_sleep', 'Недосип', '🛌'),
    ('c_ill', 'Хвороба, застуда', '🤒'),
    ('c_tired', 'Перевтома', '🏋️'),
    ('c_food', 'Їжа чи алкоголь', '🍷'),
    ('c_weather', 'Мабуть, погода', '🌦️'),
    ('c_none', 'Не знаю, без причини', '🤷'),
]
PLACES = [  # «Де були останні години?»
    ('p_home', 'Вдома', '🏠'),
    ('p_out', 'Надворі', '🌳'),
    ('p_work', 'На роботі', '🏢'),
    ('p_road', 'У дорозі', '🚗'),
]
MEDS = [  # «Приймали ліки?» — щоб таблетка не ховала симптом в аналізі
    ('m_pain', 'Від болю', '💊'),
    ('m_pressure', 'Від тиску', '🩺'),
    ('m_allergy', 'Від алергії', '🌿'),
    ('m_sleep', 'Снодійне, заспокійливе', '🌙'),
    ('m_other', 'Інші ліки', '💉'),
]
ACTIVITIES = [  # «Чим займалися?» — будь-коли, не лише коли погано; діє на записи того ж дня після
    ('a_gym', 'Спортзал', '🏋️'),
    ('a_run', 'Біг, велосипед', '🚴'),
    ('a_walk', 'Прогулянка', '🚶'),
    ('a_swim', 'Плавання', '🏊'),
    ('a_yoga', 'Йога, розтяжка', '🧘'),
    ('a_sauna', 'Сауна, лазня', '🧖'),
    ('a_physical', 'Фізична робота, сад', '🛠️'),
    ('a_desk', 'Робота за комп\'ютером', '💻'),
    ('a_trip', 'Дорога, поїздка', '🚗'),
    ('a_party', 'Гості, свято', '🎉'),
]
ACT_HOURS = 16   # активність «діє» на записи до 16 год після неї (зранку спортзал → увечері)
# прийняли ліки — отже симптом був, навіть якщо після таблетки полегшало: оцінку цих шкал в аналізі
# беремо не кращу за поріг симптому, а сам симптом вважаємо відміченим
MED_MASK = {'m_pain': ('headache', 'joints'), 'm_pressure': ('pressure',),
            'm_allergy': ('runny', 'eyes', 'breath'), 'm_sleep': ('sleep',)}
DURATIONS = [  # «Коли турбувало?» — до симптомів, одна відповідь
    ('d_now', 'Щойно', '⏱️'),
    ('d_morning', 'Зранку', '🌅'),
    ('d_day', 'Вдень', '☀️'),
    ('d_evening', 'Увечері', '🌆'),
    ('d_night', 'Вночі', '🌙'),
    ('d_allday', 'Весь день', '🔁'),
]
EXTRAS = [  # «Детальніше» — лише якщо людина сама хоче
    ('x_coffee', 'Багато кави', '☕'),
    ('x_alcohol', 'Алкоголь', '🍺'),
    ('x_sport', 'Спорт, рух', '🏃'),
    ('x_nosport', 'Мало руху', '🛋️'),
    ('x_meds', 'Ліки', '💊'),
    ('x_screen', 'Довго за екраном', '💻'),
    ('x_cycle', 'Менструальний цикл', '🩸'),
]
for _k, _n, _e in CAUSES + PLACES + EXTRAS + ACTIVITIES + MEDS + DURATIONS:
    SYM_NAME[_k] = _n
# Одноразове налаштування (профіль): «що, на вашу думку, на вас впливає?» — потім
# аналіз чесно каже, підтверджують це записи чи ні.
BELIEFS = [
    ('pressure', 'Перепади тиску', '🌡️', ('p', 'dp3', 'dp24', 'p_fall')),
    ('weather', 'Зміна погоди (похолодання, дощ, вітер)', '🌦️', ('t_out', 'dt24', 'precip', 'cloud', 'wind')),
    ('storm', 'Магнітні бурі', '🧲', ('kp', 'kp_prev', 'storm')),
    ('moon', 'Місяць, повня', '🌕', ('moon_ill', 'moon_phase')),
    ('retro', 'Ретроградні планети', '🪐', ('retro_n', 'merc_retro')),
    ('air', 'Задуха в кімнаті', '🪟', ('co2', 'voc', 'iaq')),
    ('humid', 'Вологість', '💧', ('h_out', 'h_in')),
    ('pollen', 'Цвітіння, пилок', '🌼', ('pollen_tree', 'pollen_grass', 'pollen_weed')),
    ('dust', 'Пил у повітрі', '🌫️', ('pm25_out', 'pm10_out', 'pm1_in', 'pm25_in', 'pm10_in')),
]
BELIEF_FACTORS = {k: f for k, _, _, f in BELIEFS}
# Що система враховує сама (групи для налаштувань «що відстежувати»; можна вимкнути)
TRACK_GROUPS = [  # (ключ, назва, емодзі, опис, фактори)
    ('pressure', 'Атмосферний тиск', '🌡️', 'тиск і як він змінився за 3 год і добу (датчик станції)',
     ('p', 'dp3', 'dp24', 'p_fall')),
    ('weather', 'Погода надворі', '🌦️', 'температура, її зміна за добу, вологість, вітер, опади, хмарність',
     ('t_out', 'dt24', 'h_out', 'wind', 'precip', 'cloud')),
    ('storm', 'Магнітні бурі', '🧲', 'індекс Kp за добу і за попередню добу (GFZ, NOAA)', ('kp', 'kp_prev', 'storm')),
    ('moon', 'Фаза Місяця', '🌕', 'освітленість, молодик, повня', ('moon_ill', 'moon_phase')),
    ('air', 'Повітря в кімнаті', '🪟', 'CO₂ і леткі речовини VOC за 3 год, якість повітря з мітки (оцінка), '
     'температура й вологість у кімнаті', ('co2', 'voc', 'iaq', 't_in', 'h_in')),
    ('planets', 'Ретроградні планети', '🪐', 'скільки планет ретроградні, ретроградний Меркурій',
     ('retro_n', 'merc_retro')),
    ('time', 'День тижня й пора доби', '🗓️', 'вихідні чи будні, ранок, день, вечір', ('weekend', 'part')),
    ('allergy', 'Пилок і пил (алергія)', '🌼',
     'пилок дерев, трав, бур\'янів і пил надворі (з інтернету, Європа); пил PM1, PM2.5, PM10 у кімнаті (датчик станції). '
     'Вмикається для алергії', ('pollen_tree', 'pollen_grass', 'pollen_weed', 'pm25_out', 'pm10_out', 'pm1_in', 'pm25_in', 'pm10_in')),
    ('body', 'Браслет: сон, кроки, пульс', '⌚',
     'скільки спали минулої ночі, скільки кроків напередодні, пульс спокою (з телефона: Health Connect — '
     'Garmin, Samsung, Fitbit…). Лише якщо дозволили в додатку', ('sleep_h', 'steps_prev', 'rhr')),
]
# Групи, які аналізуються лише коли людині це потрібно (інакше зайві перевірки дають випадкові «збіги»)
OPT_IN_GROUPS = {'allergy': ({'allergy', 'asthma'}, {'pollen', 'dust'})}
GROUP_FACTORS = {k: f for k, _, _, _, f in TRACK_GROUPS}
# «Що вас стосується?» — з відповіді клієнт одразу підставляє симптоми й здогадки (suggest),
# а аналіз ставить на перше місце те, що людина відстежує.
CONDITIONS = [  # (ключ, назва, емодзі, симптоми, здогадки)
    ('meteo', 'Метеозалежність', '🌦️', ('headache', 'fatigue'), ('pressure', 'weather', 'storm')),
    ('hyper', 'Підвищений тиск', '🔺', ('pressure', 'headache', 'dizzy'), ('pressure', 'storm')),
    ('hypo', 'Знижений тиск', '🔻', ('pressure', 'dizzy', 'fatigue'), ('pressure', 'weather')),
    ('migraine', 'Мігрені, головний біль', '🤕', ('headache',), ('pressure', 'weather', 'air')),
    ('joints', 'Суглоби, ревматизм', '🦴', ('joints',), ('weather', 'humid', 'pressure')),
    ('heart', 'Серце', '💓', ('pressure', 'dizzy', 'anxiety'), ('storm', 'pressure')),
    ('sleep', 'Проблеми зі сном', '😴', ('sleep', 'fatigue'), ('moon', 'air')),
    ('anxiety', 'Тривожність, стрес', '😟', ('anxiety', 'irritable', 'sleep'), ('moon', 'storm')),
    ('allergy', 'Алергія (пилок, пил)', '🤧', ('runny', 'eyes', 'breath'), ('pollen', 'dust')),
    ('asthma', 'Астма, чутливі легені', '🫁', ('breath', 'runny'), ('dust', 'pollen', 'air')),
]
AGES = [('<25', 'до 25'), ('25-44', '25–44'), ('45-64', '45–64'), ('65+', '65 і більше')]
SEXES = [('f', 'Жінка'), ('m', 'Чоловік')]
# Спосіб життя (анкета при налаштуванні): (ключ, питання, варіанти, деталь «Детальніше», яку показати першою
# для варіантів, крім першого). Відповіді лише в профілі людини.
LIFESTYLE = [
    ('life_smoke', 'Палите?', [('no', 'Ні'), ('some', 'Іноді'), ('daily', 'Щодня')], None),
    ('life_alcohol', 'Алкоголь', [('no', 'Не п\'ю'), ('rare', 'Рідко'), ('week', 'Щотижня'), ('often', 'Часто')],
     'x_alcohol'),
    ('life_move', 'Скільки рухаєтесь за день', [('low', 'Мало, сидяча робота'), ('mid', 'Помірно'),
                                                ('high', 'Багато, на ногах')], None),
    ('life_sport', 'Спорт, спортзал', [('no', 'Ні'), ('1-2', '1–2 рази на тиждень'), ('3+', '3 і більше')],
     'x_sport'),
    ('life_coffee', 'Кава', [('no', 'Не п\'ю'), ('1-2', '1–2 чашки'), ('3+', '3 і більше')], 'x_coffee'),
]
LIFE = {k: {v for v, _ in opts} for k, _, opts, _ in LIFESTYLE}
OWN_RE = re.compile(r'^[ma]_u\d{1,3}$')
PROFILE_KEYS = {'symptoms': list, 'extras': list, 'beliefs': list, 'conditions': list, 'track_off': list,
                'rate': list, 'track_on': list, 'smart': bool, 'warn': bool,
                'ask_why': bool, 'ask_place': bool}


def clean_profile(body):
    """Перевіряє профіль: {symptoms[], extras[], beliefs[], ask_why, ask_place}."""
    out = {}
    for k, t in PROFILE_KEYS.items():
        v = body.get(k)
        if v is None:
            continue
        if t is bool:
            out[k] = bool(v)
        else:
            if not isinstance(v, list) or len(v) > 30 or any(not TAG_RE.match(str(x)) for x in v):
                raise ValueError(f'{k}: list of keys')
            out[k] = [str(x) for x in v]
    # нагадування й звіти (виконує додаток): нагадати, якщо записів не було remind_h годин;
    # звіт — щотижня/щомісяця сповіщенням
    if body.get('cycle') is not None:      # дні місячних (лише для жінок, приватно)
        cyc = body['cycle']
        if not isinstance(cyc, list) or len(cyc) > 800 or any(not DATE_RE.match(str(x)) for x in cyc):
            raise ValueError('cycle: list of YYYY-MM-DD')
        out['cycle'] = sorted(set(str(x) for x in cyc))
    if 'rate' in out:
        out['rate'] = [k for k in dict.fromkeys(out['rate']) if k in RATE_KEYS][:RATE_MAX]
    if body.get('checkins') is not None:   # «як ви?» у звичні години (додаток), щоб були й добрі дні
        try:
            hs = sorted({int(h) for h in body['checkins']})
        except (TypeError, ValueError):
            raise ValueError('checkins: hours')
        if len(hs) > 4 or any(not 0 <= h <= 23 for h in hs):
            raise ValueError('checkins: up to 4 hours 0..23')
        out['checkins'] = hs
    if body.get('own') is not None:        # свої ліки й заняття: [{key: m_u1|a_u1, name, emoji}]
        own = body['own']
        if not isinstance(own, list) or len(own) > 20:
            raise ValueError('own: list')
        out['own'] = []
        for x in own:
            if not isinstance(x, dict) or not OWN_RE.match(str(x.get('key', ''))):
                raise ValueError('own: key m_u<N> or a_u<N>')
            name = str(x.get('name') or '').strip()[:30]
            if not name:
                raise ValueError('own: name')
            out['own'].append({'key': x['key'], 'name': name, 'emoji': str(x.get('emoji') or '')[:8]})
    if 'remind' in body:
        out['remind'] = bool(body['remind'])
    if body.get('remind_h') is not None:
        try:
            out['remind_h'] = max(6, min(int(body['remind_h']), 168))
        except (TypeError, ValueError):
            raise ValueError('remind_h: hours')
    if body.get('mode') in MODES:
        out['mode'] = body['mode']
        out['smart'] = body['mode'] in ('active', 'proactive')   # для старих версій додатка
    if body.get('report') in ('off', 'day', 'week', 'month'):
        out['report'] = body['report']
    if body.get('age') in {k for k, _ in AGES} | {''}:
        out['age'] = body['age']
    if body.get('sex') in {k for k, _ in SEXES} | {''}:
        out['sex'] = body['sex']
    for k, opts in LIFE.items():
        if body.get(k) in opts | {''}:
            out[k] = body[k]
    out['done'] = int(time.time())
    return out


# Режими роботи щоденника (обирає людина):
#  active    — відстежує все: питає про кожну особливу умову (буря, тиск, Місяць, повітря…), детально;
#  proactive — питає лише про те, що людина обрала відстежувати; решту аналізує мовчки;
#  passive   — нічого не питає й не нагадує: лише аналіз того, що людина сама записала;
#  off       — нічого не відстежує, лише загальні поради на день.
MODES = ('active', 'proactive', 'passive', 'off')
MODE_NAME = {'active': 'Активний', 'proactive': 'Проактивний', 'passive': 'Пасивний', 'off': 'Вимкнено'}


def mode_of(prof):
    prof = prof or {}
    m = prof.get('mode')
    if m in MODES:
        return m
    return 'proactive' if prof.get('smart') else 'passive'


DATE_RE = re.compile(r'^\d{4}-\d{2}-\d{2}$')
CYCLE_DEF, PERIOD_DEF = 28, 5


def cycle_info(days):
    """Календар місячних: дні → початки, середня тривалість циклу й місячних, прогноз наступних і дні овуляції."""
    import datetime as dt
    ds = sorted({dt.date.fromisoformat(d) for d in days or () if DATE_RE.match(str(d))})
    if not ds:
        return {'starts': [], 'len': CYCLE_DEF, 'period': PERIOD_DEF, 'known': False}
    starts, runs, cur = [], [], None
    for d in ds:
        if cur and (d - cur[-1]).days <= 2:     # пропуск дня не розриває місячні
            cur.append(d)
        else:
            cur = [d]
            runs.append(cur)
    starts = [r[0] for r in runs]
    gaps = [(b - a).days for a, b in zip(starts, starts[1:]) if 18 <= (b - a).days <= 45][-6:]
    ln = round(sum(gaps) / len(gaps)) if gaps else CYCLE_DEF
    per = round(sum((r[-1] - r[0]).days + 1 for r in runs[-6:]) / len(runs[-6:])) if runs else PERIOD_DEF
    nxt = starts[-1] + dt.timedelta(days=ln)
    today = dt.date.today()
    while nxt + dt.timedelta(days=per) < today:
        nxt += dt.timedelta(days=ln)
    ov = nxt - dt.timedelta(days=14)
    return {'starts': [d.isoformat() for d in starts], 'len': ln, 'period': per, 'known': bool(gaps),
            'next': nxt.isoformat(), 'next_end': (nxt + dt.timedelta(days=per - 1)).isoformat(),
            'ovul': [(ov - dt.timedelta(days=2)).isoformat(), (ov + dt.timedelta(days=2)).isoformat()]}


def cycle_phase(days, ts, tz=0):
    """Фаза циклу на момент запису: mens | foll | ovul | lut | pms, або None (немає даних / давно)."""
    import datetime as dt
    info = cycle_info(days)
    if not info['starts']:
        return None
    d = dt.datetime.fromtimestamp(ts + (tz or 0) * 60, dt.timezone.utc).date()
    marked = {dt.date.fromisoformat(x) for x in days}
    if d in marked:
        return 'mens'
    starts = [dt.date.fromisoformat(x) for x in info['starts']]
    prev = [x for x in starts if x <= d]
    if not prev:
        return None
    day = (d - prev[-1]).days            # 0 — перший день
    ln = info['len']
    if day > ln + 10:
        return None                      # давно не відмічали — не вгадуємо
    nxt = next((x for x in starts if x > d), prev[-1] + dt.timedelta(days=ln))
    to_next = (nxt - d).days
    if day < info['period']:
        return 'mens'
    if to_next <= 5:
        return 'pms'
    if abs(day - (ln - 14)) <= 2:
        return 'ovul'
    return 'foll' if day < ln - 14 else 'lut'


def cycle_of(prof):
    """Дні місячних для аналізу — лише якщо в анкеті жінка і вона веде календар."""
    prof = prof or {}
    return prof.get('cycle') if prof.get('sex') == 'f' and prof.get('cycle') else None


def _apply_meds(rows):
    """Таблетка ховає симптом: з ліками оцінка відповідних шкал — не краща за поріг симптому, симптом відмічено."""
    out = []
    for e in rows:
        meds = [m for m in e.get('tags') or () if m in MED_MASK]
        if not meds:
            out.append(e)
            continue
        sc, tags = dict(e.get('scores') or {}), set(e.get('tags') or ())
        for m in meds:
            for k in MED_MASK[m]:
                if k in sc and sc[k] > SCORE[k][3]:
                    sc[k] = SCORE[k][3]
                tags.add(k)
        out.append(dict(e, scores=sc, tags=sorted(tags)))
    return out


def _apply_acts(rows):
    """acts = активності, відмічені в цьому записі або в попередніх за ACT_HOURS (спортзал зранку → увечері)."""
    done = sorted(((e.get('ts') or 0, t) for e in rows for t in e.get('tags') or () if t.startswith('a_')))
    if not done:
        return rows
    out = []
    for e in rows:
        ts = e.get('ts')
        if ts is None:
            acts = {t for t in e.get('tags') or () if t.startswith('a_')}
        else:
            acts = {t for at, t in done if ts - ACT_HOURS * 3600 <= at <= ts}
        out.append(dict(e, acts=sorted(acts)))
    return out


def effective_off(prof):
    """Вимкнені групи факторів: те, що людина зняла, плюс групи «за потреби», якщо вони їй не потрібні."""
    prof = prof or {}
    off = set(prof.get('track_off') or ())
    for g, (conds, bels) in OPT_IN_GROUPS.items():
        if g in (prof.get('track_on') or ()):
            continue
        if not (set(prof.get('conditions') or ()) & conds or set(prof.get('beliefs') or ()) & bels):
            off.add(g)
    return sorted(off)


def focus_of(prof):
    """Що людина відстежує (симптоми з профілю + симптоми її станів) — для порядку висновків."""
    prof = prof or {}
    f = set(prof.get('symptoms') or ()) | {k for k in prof.get('rate') or () if k in SCORE}
    for k, _, _, syms, _ in CONDITIONS:
        if k in (prof.get('conditions') or ()):
            f.update(syms)
    return f


# причини «не від погоди»: без цих днів перевіряємо погоду ще раз
OTHER_CAUSES = {'c_stress', 'c_sleep', 'c_ill', 'c_tired', 'c_food'}
CTX_PREFIX = ('c_', 'p_', 'x_', 'd_', 'm_', 'a_')
TAG_RE = re.compile(r'^[\w-]{1,24}$', re.U)
PERSON_RE = re.compile(r'^[\w .-]{0,30}$', re.U)

TARGETS = {'well': 'самопочуття', 'mood': 'настрій'}

# Числові фактори: ключ → (назва, одиниця, знаків після коми, «коли більше», «коли менше»)
FACTORS = {
    'p':      ('Атмосферний тиск', 'гПа', 0, 'тиск високий', 'тиск низький'),
    'dp3':    ('Зміна тиску за 3 год', 'гПа', 1, 'тиск за 3 год росте', 'тиск за 3 год падає'),
    'dp24':   ('Зміна тиску за добу', 'гПа', 1, 'тиск за добу росте', 'тиск за добу падає'),
    't_out':  ('Температура надворі', '°C', 0, 'надворі тепло', 'надворі холодно'),
    'dt24':   ('Зміна температури за добу', '°C', 1, 'за добу теплішає', 'за добу холоднішає'),
    'h_out':  ('Вологість надворі', '%', 0, 'надворі волого', 'надворі сухо'),
    'wind':   ('Вітер', 'км/год', 0, 'вітряно', 'тихо'),
    'precip': ('Опади за добу', 'мм', 1, 'дощить', 'без опадів'),
    'cloud':  ('Хмарність', '%', 0, 'хмарно', 'ясно'),
    't_in':   ('Температура в кімнаті', '°C', 1, 'у кімнаті тепло', 'у кімнаті прохолодно'),
    'h_in':   ('Вологість у кімнаті', '%', 0, 'у кімнаті волого', 'у кімнаті сухо'),
    'co2':    ('CO₂ у кімнаті за 3 год', 'ppm', 0, 'у кімнаті задушливо (багато CO₂)', 'у кімнаті свіже повітря'),
    'voc':    ('Леткі речовини VOC за 3 год', '', 0, 'у повітрі більше летких речовин', 'повітря чистіше'),
    'iaq':    ('Якість повітря з мітки (оцінка 0–500)', '', 0, 'повітря біля вас несвіже', 'повітря біля вас свіже'),
    'kp':     ('Магнітна активність Kp за добу', '', 1, 'магнітні бурі', 'магнітно спокійно'),
    'kp_prev': ('Kp попередньої доби', '', 1, 'напередодні були магнітні бурі', 'напередодні було спокійно'),
    'moon_ill': ('Освітленість Місяця', '%', 0, 'Місяць ближче до повні', 'Місяць ближче до молодика'),
    'retro_n': ('Ретроградні планети', 'шт.', 0, 'більше ретроградних планет', 'менше ретроградних планет'),
    # алергія: пилок — макс. за 12 год (зерен/м³), пил — середнє за 3 год (мкг/м³)
    'pollen_tree': ('Пилок дерев (вільха, береза, олива) за 12 год', 'зерен/м³', 0, 'багато пилку дерев',
                    'мало пилку дерев'),
    'pollen_grass': ('Пилок трав за 12 год', 'зерен/м³', 0, 'багато пилку трав', 'мало пилку трав'),
    'pollen_weed': ('Пилок бур\'янів (полин, амброзія) за 12 год', 'зерен/м³', 0, 'багато пилку бур\'янів',
                    'мало пилку бур\'янів'),
    'pm25_out': ('Пил PM2.5 надворі за 3 год', 'мкг/м³', 0, 'надворі запилено (PM2.5)', 'надворі чисте повітря'),
    'pm10_out': ('Пил PM10 надворі за 3 год', 'мкг/м³', 0, 'надворі багато крупного пилу (PM10)',
                 'надворі мало крупного пилу'),
    'pm1_in': ('Найдрібніший пил PM1 у кімнаті за 3 год', 'мкг/м³', 0, 'у кімнаті більше найдрібнішого пилу (PM1)',
               'у кімнаті мало найдрібнішого пилу'),
    'pm25_in': ('Дрібний пил PM2.5 у кімнаті за 3 год', 'мкг/м³', 0, 'у кімнаті більше дрібного пилу (PM2.5)',
                'у кімнаті мало дрібного пилу'),
    'pm10_in': ('Пил PM10 у кімнаті за 3 год', 'мкг/м³', 0, 'у кімнаті більше пилу (PM10)', 'у кімнаті мало пилу'),
    # браслет (Health Connect): сон минулої ночі, кроки напередодні, пульс спокою того дня
    'sleep_h': ('Сон минулої ночі (браслет)', 'год', 1, 'спали довше', 'спали мало'),
    'steps_prev': ('Кроки напередодні (браслет)', '', 0, 'напередодні багато ходили', 'напередодні мало рухались'),
    'rhr': ('Пульс спокою (браслет)', 'уд/хв', 0, 'пульс спокою вищий', 'пульс спокою нижчий'),
}
SIGNED = {'dp3', 'dp24', 'dt24'}
# Категорії: ключ → (назва, {значення: підпис})
CATS = {
    'storm': ('Магнітна буря (Kp ≥ 5)', {1: 'під час магнітної бурі', 0: 'без бурі'}),
    'moon_phase': ('Фаза Місяця', {'new': 'на молодик', 'waxing': 'коли Місяць росте',
                                   'full': 'у повню', 'waning': 'коли Місяць спадає'}),
    'merc_retro': ('Ретроградний Меркурій', {1: 'коли Меркурій ретроградний', 0: 'коли Меркурій прямий'}),
    'weekend': ('Вихідні', {1: 'у вихідні', 0: 'у будні'}),
    'part': ('Пора доби', {'morning': 'зранку', 'day': 'вдень', 'evening': 'увечері', 'night': 'вночі'}),
    'p_fall': ('Різке падіння тиску (≥ 4 гПа за 3 год)', {1: 'при різкому падінні тиску', 0: 'без різкого падіння'}),
    'cycle_phase': ('Фаза циклу', {'mens': 'під час місячних', 'foll': 'після місячних', 'ovul': 'в овуляцію',
                                   'lut': 'у другій половині циклу', 'pms': 'за кілька днів до місячних'}),
}
PLANETS_RETRO = ('mercury', 'venus', 'mars', 'jupiter', 'saturn')


# ── статистика (без numpy/scipy) ────────────────────────────────────────────
def _betacf(a, b, x):
    qab, qap, qam = a + b, a + 1.0, a - 1.0
    c, d = 1.0, 1.0 - qab * x / qap
    d = 1.0 / (d if abs(d) > 1e-30 else 1e-30)
    h = d
    for m in range(1, 200):
        m2 = 2 * m
        aa = m * (b - m) * x / ((qam + m2) * (a + m2))
        d = 1.0 + aa * d; d = 1e-30 if abs(d) < 1e-30 else d
        c = 1.0 + aa / c; c = 1e-30 if abs(c) < 1e-30 else c
        d = 1.0 / d; h *= d * c
        aa = -(a + m) * (qab + m) * x / ((a + m2) * (qap + m2))
        d = 1.0 + aa * d; d = 1e-30 if abs(d) < 1e-30 else d
        c = 1.0 + aa / c; c = 1e-30 if abs(c) < 1e-30 else c
        d = 1.0 / d; de = d * c; h *= de
        if abs(de - 1.0) < 3e-12:
            break
    return h


def _betai(a, b, x):
    if x <= 0:
        return 0.0
    if x >= 1:
        return 1.0
    lbt = math.lgamma(a + b) - math.lgamma(a) - math.lgamma(b) + a * math.log(x) + b * math.log(1 - x)
    if x < (a + 1) / (a + b + 2):
        return math.exp(lbt) * _betacf(a, b, x) / a
    return 1.0 - math.exp(lbt) * _betacf(b, a, 1 - x) / b


def t_pvalue(t, df):
    """Двобічне p для t-статистики з df ступенями свободи."""
    if df <= 0 or t != t:
        return 1.0
    return max(0.0, min(1.0, _betai(df / 2.0, 0.5, df / (df + t * t))))


def _ranks(xs):
    order = sorted(range(len(xs)), key=lambda i: xs[i])
    r = [0.0] * len(xs)
    i = 0
    while i < len(order):
        j = i
        while j + 1 < len(order) and xs[order[j + 1]] == xs[order[i]]:
            j += 1
        avg = (i + j) / 2.0 + 1
        for k in range(i, j + 1):
            r[order[k]] = avg
        i = j + 1
    return r


def _pearson(x, y):
    n = len(x)
    mx, my = sum(x) / n, sum(y) / n
    sxy = sum((a - mx) * (b - my) for a, b in zip(x, y))
    sxx = sum((a - mx) ** 2 for a in x)
    syy = sum((b - my) ** 2 for b in y)
    if sxx <= 0 or syy <= 0:
        return 0.0
    return sxy / math.sqrt(sxx * syy)


def spearman(x, y):
    """(rho, p) — рангова кореляція з t-наближенням."""
    n = len(x)
    if n < 4:
        return 0.0, 1.0
    r = _pearson(_ranks(x), _ranks(y))
    r = max(-0.999999, min(0.999999, r))
    t = r * math.sqrt((n - 2) / (1 - r * r))
    return r, t_pvalue(t, n - 2)


def _mean(v):
    return sum(v) / len(v) if v else None


def welch(a, b):
    """(різниця середніх a−b, p) — t-тест Велча."""
    na, nb = len(a), len(b)
    if na < 2 or nb < 2:
        return None, 1.0
    ma, mb = _mean(a), _mean(b)
    va = sum((x - ma) ** 2 for x in a) / (na - 1)
    vb = sum((x - mb) ** 2 for x in b) / (nb - 1)
    se2 = va / na + vb / nb
    if se2 <= 0:
        return ma - mb, (1.0 if ma == mb else 0.0)
    t = (ma - mb) / math.sqrt(se2)
    df = se2 ** 2 / ((va / na) ** 2 / max(na - 1, 1) + (vb / nb) ** 2 / max(nb - 1, 1) or 1e-12)
    return ma - mb, t_pvalue(t, df)


def mann_whitney(a, b):
    """(різниця середніх a−b, p) — U-тест Манна–Уітні (нормальне наближення з поправкою
    на зв'язки й неперервність). Стійкіший за t-тест на малих групах і шкалі 1–5."""
    na, nb = len(a), len(b)
    if na < 2 or nb < 2:
        return None, 1.0
    r = _ranks(list(a) + list(b))
    u = sum(r[:na]) - na * (na + 1) / 2.0
    n = na + nb
    ties = {}
    for v in list(a) + list(b):
        ties[v] = ties.get(v, 0) + 1
    tc = sum(t ** 3 - t for t in ties.values())
    var = na * nb / 12.0 * ((n + 1) - tc / (n * (n - 1)))
    diff = _mean(a) - _mean(b)
    if var <= 0:
        return diff, 1.0
    z = (abs(u - na * nb / 2.0) - 0.5) / math.sqrt(var)
    return diff, min(1.0, math.erfc(max(z, 0.0) / math.sqrt(2)))


def bh_adjust(ps):
    """Поправка Бенджаміні–Хохберга: список q-значень у тому ж порядку."""
    n = len(ps)
    order = sorted(range(n), key=lambda i: ps[i])
    q = [1.0] * n
    prev = 1.0
    for rank in range(n, 0, -1):
        i = order[rank - 1]
        prev = min(prev, ps[i] * n / rank)
        q[i] = prev
    return q


def _quantile(sorted_v, f):
    if not sorted_v:
        return None
    k = (len(sorted_v) - 1) * f
    lo, hi = int(math.floor(k)), int(math.ceil(k))
    return sorted_v[lo] + (sorted_v[hi] - sorted_v[lo]) * (k - lo)


# ── астрономія ──────────────────────────────────────────────────────────────
def moon_info(ts):
    dt = datetime.fromtimestamp(ts, timezone.utc).replace(tzinfo=None)
    pos = astro_calc.positions(dt)
    elong = (pos['moon']['lon'] - pos['sun']['lon']) % 360.0
    ill = (1 - math.cos(math.radians(elong))) / 2 * 100
    if ill < 8:
        phase = 'new'
    elif ill > 92:
        phase = 'full'
    else:
        phase = 'waxing' if elong < 180 else 'waning'
    retro = [b for b in PLANETS_RETRO if pos[b]['retro']]
    return {'moon_ill': round(ill, 1), 'moon_phase': phase, 'moon_sign': pos['moon']['sign'],
            'moon_sign_idx': pos['moon']['sign_idx'],
            'retro': retro, 'retro_n': len(retro), 'merc_retro': int('mercury' in retro)}


# ── сховище ─────────────────────────────────────────────────────────────────
class Diary:
    def __init__(self, conn):
        self.c = conn
        self.where = None      # whereabouts.Where: «де людина» — з чийого повітря брати мікроклімат (v7.02)
        self.c.executescript('''
            CREATE TABLE IF NOT EXISTS diary(id INTEGER PRIMARY KEY AUTOINCREMENT, dev TEXT, person TEXT,
                ts INTEGER, tz INTEGER, well INTEGER, mood INTEGER, tags TEXT, note TEXT,
                lat REAL, lon REAL, factors TEXT, fts REAL);
            CREATE INDEX IF NOT EXISTS diary_dev_ts ON diary(dev, ts);
            CREATE TABLE IF NOT EXISTS kp(ts INTEGER PRIMARY KEY, kp REAL) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS wx(cell TEXT, ts INTEGER, temp REAL, hum REAL, pres REAL,
                wind REAL, precip REAL, cloud REAL, PRIMARY KEY(cell, ts)) WITHOUT ROWID;
            CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT);
            CREATE TABLE IF NOT EXISTS aq(cell TEXT, ts INTEGER, pm25 REAL, pm10 REAL, tree REAL, grass REAL,
                weed REAL, PRIMARY KEY(cell, ts)) WITHOUT ROWID;
        ''')
        cols = {r[1] for r in self.c.execute('PRAGMA table_info(diary)')}
        if 'scores' not in cols:   # v6.93: оцінки обраних шкал {headache: 2, sleep: 4}
            self.c.execute('ALTER TABLE diary ADD COLUMN scores TEXT')
        self.c.commit()

    # kv
    def kv_get(self, k, default=None):
        r = self.c.execute('SELECT v FROM kv WHERE k=?', (k,)).fetchone()
        return json.loads(r[0]) if r else default

    def kv_set(self, k, v):
        self.c.execute('INSERT OR REPLACE INTO kv VALUES(?,?)', (k, json.dumps(v)))
        self.c.commit()

    # записи
    @staticmethod
    def clean(body):
        """Перевіряє тіло запиту; повертає dict полів або кидає ValueError."""
        out = {}
        for k in ('well', 'mood'):
            v = body.get(k)
            if v is None or v == '':
                out[k] = None
                continue
            v = int(v)
            if not 1 <= v <= 5:
                raise ValueError(f'{k} must be 1..5')
            out[k] = v
        sc = body.get('scores') or {}
        if not isinstance(sc, dict):
            raise ValueError('scores must be an object')
        out['scores'] = {}
        for k, v in sc.items():
            if k not in SCORE or v is None or v == '':
                continue
            v = int(v)
            if not 1 <= v <= 5:
                raise ValueError(f'{k} must be 1..5')
            out['scores'][k] = v
        tags = body.get('tags') or []
        if isinstance(tags, str):
            tags = [t for t in tags.split(',') if t]
        tags = [str(t).strip() for t in tags][:16]
        if any(not TAG_RE.match(t) for t in tags):
            raise ValueError('bad tag')
        # відмітка лише про ліки («💊 о 13:10» з віджета) — теж запис: таблетка = симптом був
        # і лише симптом («сверблять очі») — без оцінок, яких людина не ставила
        if out['well'] is None and out['mood'] is None and not out['scores'] \
                and not any(t.startswith(('m_', 'a_')) or t in SYM_NAME and not t.startswith(CTX_PREFIX) for t in tags):
            raise ValueError('well, mood, scores, symptom, medication or activity required')
        # оцінка «головний біль: сильно» — це ще й відмітка симптому (для аналізу частоти)
        for k, v in out['scores'].items():
            if v <= SCORE[k][3]:
                tags.append(k)
            elif k in tags:
                tags.remove(k)
        out['tags'] = sorted(set(tags))
        out['note'] = str(body.get('note') or '')[:500]
        person = str(body.get('person') or '').strip()
        if not PERSON_RE.match(person):
            raise ValueError('bad person')
        out['person'] = person
        ts = float(body.get('ts') or time.time())
        if ts > time.time() + 600 or ts < time.time() - 400 * 86400:
            raise ValueError('bad ts')
        out['ts'] = int(ts)
        out['tz'] = max(-14 * 60, min(int(float(body.get('tz') or 0)), 14 * 60))   # хвилини до UTC
        lat, lon = body.get('lat'), body.get('lon')
        if lat is not None and lon is not None and lat != '' and lon != '':
            lat, lon = float(lat), float(lon)
            if not (-90 <= lat <= 90 and -180 <= lon <= 180):
                raise ValueError('bad lat/lon')
            out['lat'], out['lon'] = round(lat, 3), round(lon, 3)   # без зайвої точності
        else:
            out['lat'] = out['lon'] = None
        return out

    def add(self, dev, e):
        cur = self.c.execute('INSERT INTO diary(dev, person, ts, tz, well, mood, tags, note, lat, lon, scores) '
                             'VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                             (dev, e['person'], e['ts'], e['tz'], e['well'], e['mood'], ','.join(e['tags']),
                              e['note'], e['lat'], e['lon'], json.dumps(e.get('scores') or {})))
        self.c.commit()
        return cur.lastrowid

    def update(self, dev, rid, e, owner=None):
        """owner — якщо задано, змінити можна лише власний запис."""
        n = self.c.execute('UPDATE diary SET person=?, ts=?, tz=?, well=?, mood=?, tags=?, note=?, scores=?, '
                           'lat=COALESCE(?, lat), lon=COALESCE(?, lon), fts=NULL WHERE dev=? AND id=? '
                           'AND (? IS NULL OR person=?)',
                           (e['person'], e['ts'], e['tz'], e['well'], e['mood'], ','.join(e['tags']), e['note'],
                            json.dumps(e.get('scores') or {}), e['lat'], e['lon'], dev, rid, owner, owner)).rowcount
        self.c.commit()
        return n

    def delete(self, dev, rid, owner=None):
        n = self.c.execute('DELETE FROM diary WHERE dev=? AND id=? AND (? IS NULL OR person=?)',
                           (dev, rid, owner, owner)).rowcount
        self.c.commit()
        return n

    def entries(self, dev, t0, t1, person=None):
        q = ('SELECT id, person, ts, tz, well, mood, tags, note, lat, lon, factors, fts, scores FROM diary '
             'WHERE dev=? AND ts>=? AND ts<=?')
        args = [dev, t0, t1]
        if person is not None:
            q += ' AND person=?'
            args.append(person)
        out = []
        for rid, person_, ts, tz, well, mood, tags, note, lat, lon, f, fts, sc in self.c.execute(q + ' ORDER BY ts',
                                                                                                args):
            out.append({'id': rid, 'person': person_ or '', 'ts': ts, 'tz': tz or 0, 'well': well, 'mood': mood,
                        'scores': json.loads(sc) if sc else {},
                        'tags': [t for t in (tags or '').split(',') if t], 'note': note or '',
                        'lat': lat, 'lon': lon, 'factors': json.loads(f) if f else None, 'fts': fts})
        return out

    def persons(self, dev):
        return [r[0] for r in self.c.execute(
            'SELECT person, COUNT(*) n FROM diary WHERE dev=? GROUP BY person ORDER BY n DESC', (dev,))]

    # профіль (одноразове налаштування) — окремо для кожної людини
    def profile(self, dev, person):
        return self.kv_get(f'dprof:{dev}:{person or ""}')

    def set_profile(self, dev, person, prof):
        self.kv_set(f'dprof:{dev}:{person or ""}', prof)
        return prof

    # браслет (Health Connect): {day: {sleep_h, steps, rhr, active_min}} — приватно, як і анкета
    def health(self, dev, person):
        return self.kv_get(f'dhealth:{dev}:{person or ""}') or {}

    def merge_health(self, dev, person, days):
        h = self.health(dev, person)
        for d, rec in days.items():
            h[d] = {**h.get(d, {}), **rec}
        keep = dict(sorted(h.items())[-400:])
        self.kv_set(f'dhealth:{dev}:{person or ""}', keep)
        return keep

    def reset(self, dev, person, entries=True, profile=True):
        """«Почати заново»: видалити свої записи і/або анкету. Повертає кількість видалених записів."""
        n = 0
        if entries:
            n = self.c.execute('DELETE FROM diary WHERE dev=? AND person=?', (dev, person or '')).rowcount
        if profile:
            self.c.execute('DELETE FROM kv WHERE k=?', (f'dprof:{dev}:{person or ""}',))
        self.c.commit()
        return n

    def save_factors(self, rid, f):
        self.c.execute('UPDATE diary SET factors=?, fts=? WHERE id=?', (json.dumps(f), time.time(), rid))
        self.c.commit()

    # ── фактори ──────────────────────────────────────────────────────────────
    def _sample(self, dev, key, t, before=1800, after=1800):
        r = self.c.execute('SELECT AVG(v), COUNT(*) FROM samples WHERE dev=? AND key=? AND ts>=? AND ts<=?',
                           (dev, key, int(t - before), int(t + after))).fetchone()
        return r[0] if r and r[1] else None

    def _wx_at(self, cell, t):
        r = self.c.execute('SELECT ts, temp, hum, pres, wind, cloud FROM wx WHERE cell=? AND ts<=? AND ts>? '
                           'ORDER BY ts DESC LIMIT 1', (cell, int(t), int(t - 3 * 3600))).fetchone()
        return r

    def wx_ahead(self, loc, t0, t1):
        """Прогноз з кешу Open-Meteo на [t0, t1]: {t_min, t_max, precip, wind} або {}."""
        if not loc:
            return {}
        r = self.c.execute('SELECT MIN(temp), MAX(temp), SUM(precip), MAX(wind), COUNT(*) FROM wx '
                           'WHERE cell=? AND ts>=? AND ts<=?', (_cell(loc), int(t0), int(t1))).fetchone()
        if not r or r[4] < 3:
            return {}
        return {k: v for k, v in zip(('t_min', 't_max', 'precip', 'wind'), r[:4]) if v is not None}

    async def kp_ahead(self, http, t0, t1):
        """Прогноз Kp NOAA (3-годинні інтервали) на [t0, t1] → (найбільший Kp, його час UTC) або None.
        Кеш у kv kp_fc на 3 год."""
        fc = self.kv_get('kp_fc', {'at': 0, 'rows': []})
        if http is not None and time.time() - fc.get('at', 0) > 3 * 3600:
            try:
                js = await _get_json(http, KP_NOAA_FC)
                rows = []
                for row in js if isinstance(js, list) else ():
                    try:
                        ts, k = _noaa_row(row)
                    except Exception:
                        continue
                    if ts is not None and k is not None:
                        rows.append((ts, k))
                fc = {'at': time.time(), 'rows': rows}
                self.kv_set('kp_fc', fc)
            except Exception as ex:
                log.warning('kp forecast: %s', ex)
        rows = [(ts, k) for ts, k in fc.get('rows') or () if t0 <= ts + 3 * 3600 and ts <= t1]
        if not rows:
            return None
        ts, k = max(rows, key=lambda r: r[1])
        return k, ts

    def _wx_precip(self, cell, t):
        r = self.c.execute('SELECT SUM(precip), COUNT(*) FROM wx WHERE cell=? AND ts>? AND ts<=?',
                           (cell, int(t - 86400), int(t))).fetchone()
        return r[0] if r and r[1] >= 12 else None

    def _aq(self, cell, t):
        r = self.c.execute('SELECT MAX(tree), MAX(grass), MAX(weed), COUNT(*) FROM aq WHERE cell=? AND ts>? AND ts<=?',
                           (cell, int(t - 12 * 3600), int(t))).fetchone()
        out = {}
        if r and r[3] >= 4:
            out.update({k: v for k, v in zip(('pollen_tree', 'pollen_grass', 'pollen_weed'), r[:3]) if v is not None})
        r = self.c.execute('SELECT AVG(pm25), AVG(pm10), COUNT(*) FROM aq WHERE cell=? AND ts>? AND ts<=?',
                           (cell, int(t - 3 * 3600), int(t))).fetchone()
        if r and r[2]:
            out.update({k: v for k, v in zip(('pm25_out', 'pm10_out'), r[:2]) if v is not None})
        return out

    def _kp_max(self, t0, t1):
        r = self.c.execute('SELECT MAX(kp), COUNT(*) FROM kp WHERE ts>? AND ts<=?', (int(t0), int(t1))).fetchone()
        return r[0] if r and r[1] >= 4 else None     # ≥ половини 3-годинних інтервалів

    def compute_factors(self, dev, e, loc=None):
        ts = e['ts']
        f = {}
        # де була людина (телефон: брелок, мітки кімнат, станція, координати) — v7.02
        wd = wrow = None
        if self.where is not None and 'person' in e:
            home = self.kv_get('loc_' + dev)
            wd, wrow = self.where.source(dev, e['person'], ts, tuple(home) if home else None)
            if wrow is not None and wrow.get('lat') is not None and e.get('lat') is None:
                loc = (wrow['lat'], wrow['lon'])      # погода з інтернету там, де був телефон

        def put(k, v, nd=2):
            if v is not None:
                f[k] = round(v, nd)

        # станція
        p = self._sample(dev, 'pressure', ts)
        p3 = self._sample(dev, 'pressure', ts - 3 * 3600)
        p24 = self._sample(dev, 'pressure', ts - 86400)
        t_out = self._sample(dev, 'out_temperature', ts)
        t_out24 = self._sample(dev, 'out_temperature', ts - 86400)
        h_out = self._sample(dev, 'out_humidity', ts)
        # інтернет-погода (якщо немає станційних даних)
        cell = _cell(loc) if loc else None
        w = self._wx_at(cell, ts) if cell else None
        w3 = self._wx_at(cell, ts - 3 * 3600) if cell else None
        w24 = self._wx_at(cell, ts - 86400) if cell else None
        if p is None and w and w[3] is not None:
            p = w[3]
            p3 = w3[3] if w3 else None
            p24 = w24[3] if w24 else None
        if t_out is None and w:
            t_out = w[1]
            t_out24 = w24[1] if w24 else None
        if h_out is None and w:
            h_out = w[2]
        put('p', p, 1)
        if p is not None and p3 is not None:
            put('dp3', p - p3, 1)
            f['p_fall'] = int(p - p3 <= -4)
        if p is not None and p24 is not None:
            put('dp24', p - p24, 1)
        put('t_out', t_out, 1)
        if t_out is not None and t_out24 is not None:
            put('dt24', t_out - t_out24, 1)
        put('h_out', h_out, 0)
        if w:
            put('wind', w[4], 0)
            put('cloud', w[5], 0)
        if cell:
            put('precip', self._wx_precip(cell, ts), 1)
        put('t_in', self._sample(dev, 'temperature', ts), 1)
        put('h_in', self._sample(dev, 'humidity', ts), 0)
        put('co2', self._sample(dev, 'co2', ts, before=3 * 3600, after=0), 0)
        put('voc', self._sample(dev, 'voc_index', ts, before=3 * 3600, after=0), 0)
        # пил у кімнаті за розміром частинок (SEN5x: pm1_0, pm2_5, pm10)
        for k, sk in (('pm1_in', 'pm1_0'), ('pm25_in', 'pm2_5'), ('pm10_in', 'pm10')):
            put(k, self._sample(dev, sk, ts, before=3 * 3600, after=0), 1)
        # пилок і пил надворі (Open-Meteo air quality)
        if cell:
            a = self._aq(cell, ts)
            if a:
                for k, v in a.items():
                    put(k, v, 1)
        # космос
        kp = self._kp_max(ts - 86400, ts)
        kp_prev = self._kp_max(ts - 2 * 86400, ts - 86400)
        put('kp', kp, 2)
        put('kp_prev', kp_prev, 2)
        if kp is not None:
            f['storm'] = int(kp >= 5)
        if wrow is not None:
            self.where.fill(wd, wrow, ts, f, lambda k, t: self._sample(dev, k, t, 900, 900))
        f.update(moon_info(ts))
        # час
        lt = time.gmtime(ts + e.get('tz', 0) * 60)
        f['weekend'] = int(lt.tm_wday >= 5)
        h = lt.tm_hour
        f['part'] = 'night' if h < 5 else 'morning' if h < 11 else 'day' if h < 17 else 'evening' if h < 23 else 'night'
        return f

    # ── завантаження з інтернету ─────────────────────────────────────────────
    async def ensure_kp(self, http, t0, t1):
        """Підтягує Kp за [t0−2 доби, t1] з GFZ (+ остання доба з NOAA), не частіше раз на 3 год."""
        have = self.kv_get('kp_cov', {'a': None, 'b': None, 'at': 0})
        need_a = t0 - 2 * 86400
        fresh = time.time() - have.get('at', 0) < 3 * 3600
        covered = have['a'] is not None and have['a'] <= need_a and have['b'] >= min(t1, time.time() - 4 * 3600)
        if covered or fresh:
            return
        a = need_a if have['a'] is None else min(need_a, have['a'])
        rows = []
        try:
            url = KP_GFZ.format(a=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(a)),
                                b=time.strftime('%Y-%m-%dT%H:%M:%SZ', time.gmtime(time.time())))
            js = await _get_json(http, url)
            for t, k in zip(js.get('datetime') or [], js.get('Kp') or []):
                ts = _parse_utc(t)
                if ts is not None and k is not None and k >= 0:
                    rows.append((ts, float(k)))
        except Exception as ex:
            log.warning('kp gfz: %s', ex)
        try:
            for row in await _get_json(http, KP_NOAA):
                ts, k = _noaa_row(row)
                if ts is not None and k is not None:
                    rows.append((ts, k))
        except Exception as ex:
            log.warning('kp noaa: %s', ex)
        if rows:
            self.c.executemany('INSERT OR REPLACE INTO kp VALUES(?,?)', rows)
            self.c.commit()
            have = {'a': a if have['a'] is None else min(a, have['a']), 'b': max(r[0] for r in rows)}
        have['at'] = time.time()
        self.kv_set('kp_cov', have)

    async def ensure_wx(self, http, loc, t0, t1):
        """Погодинна погода Open-Meteo для клітинки 0.1° за [t0−1 доба, t1]."""
        if not loc:
            return
        cell = _cell(loc)
        key = 'wx_cov_' + cell
        have = self.kv_get(key, {'a': None, 'b': None, 'at': 0})
        need_a = t0 - 86400
        covered = have['a'] is not None and have['a'] <= need_a and have['b'] >= min(t1, time.time() - 2 * 3600)
        if covered or time.time() - have.get('at', 0) < 3600:
            return
        lat, lon = loc
        rows = []
        try:
            past = int((time.time() - need_a) / 86400) + 2
            if past <= 92:
                url = OM_FORECAST.format(lat=lat, lon=lon, past=past)
            else:
                url = OM_ARCHIVE.format(lat=lat, lon=lon, a=time.strftime('%Y-%m-%d', time.gmtime(need_a)),
                                        b=time.strftime('%Y-%m-%d', time.gmtime(time.time() - 2 * 86400)))
            rows = _om_rows(cell, await _get_json(http, url))
        except Exception as ex:
            log.warning('open-meteo: %s', ex)
        if rows:
            self.c.executemany('INSERT OR REPLACE INTO wx VALUES(?,?,?,?,?,?,?,?)', rows)
            self.c.commit()
            have = {'a': need_a if have['a'] is None else min(need_a, have['a']),
                    'b': max(r[1] for r in rows if r[2] is not None)}
        have['at'] = time.time()
        self.kv_set(key, have)

    async def ensure_aq(self, http, loc, t0, t1):
        """Пилок і пил надворі (Open-Meteo air quality, до 92 днів назад) для клітинки 0.1°."""
        if not loc:
            return
        cell = _cell(loc)
        key = 'aq_cov_' + cell
        have = self.kv_get(key, {'a': None, 'b': None, 'at': 0})
        need_a = max(t0 - 86400, time.time() - 90 * 86400)
        covered = have['a'] is not None and have['a'] <= need_a and have['b'] >= min(t1, time.time() - 2 * 3600)
        if covered or time.time() - have.get('at', 0) < 3600:
            return
        rows = []
        try:
            past = min(92, int((time.time() - need_a) / 86400) + 2)
            rows = _aq_rows(cell, await _get_json(http, OM_AQ.format(lat=loc[0], lon=loc[1], past=past)))
        except Exception as ex:
            log.warning('open-meteo aq: %s', ex)
        if rows:
            self.c.executemany('INSERT OR REPLACE INTO aq VALUES(?,?,?,?,?,?,?)', rows)
            self.c.commit()
            have = {'a': need_a if have['a'] is None else min(need_a, have['a']), 'b': max(r[1] for r in rows)}
        have['at'] = time.time()
        self.kv_set(key, have)

    async def refresh(self, http, dev, entries, loc):
        """Дораховує фактори записам без них або порахованим, коли даних ще не було."""
        stale = [e for e in entries if e['fts'] is None or e['fts'] < e['ts'] + 6 * 3600]
        if not stale:
            return 0
        t0 = min(e['ts'] for e in stale)
        t1 = max(e['ts'] for e in stale)
        if http is not None:
            await self.ensure_kp(http, t0, t1)
            await self.ensure_wx(http, loc, t0, t1)
            await self.ensure_aq(http, loc, t0, t1)
            # погода там, де був телефон (трек «де я»): кожна інша клітинка 0.1°, не більше 5 за раз
            cells = {}
            if self.where is not None:
                for e in stale:
                    if e.get('lat') is not None or 'person' not in e:
                        continue
                    w = self.where.at(dev, e['person'], e['ts'])
                    if w and w.get('lat') is not None and (not loc or _cell(loc) != _cell((w['lat'], w['lon']))):
                        c = cells.setdefault(_cell((w['lat'], w['lon'])), [(w['lat'], w['lon']), e['ts'], e['ts']])
                        c[1], c[2] = min(c[1], e['ts']), max(c[2], e['ts'])
            for wl, a, b in list(cells.values())[:5]:
                await self.ensure_wx(http, wl, a, b)
                await self.ensure_aq(http, wl, a, b)
        for e in stale:
            eloc = (e['lat'], e['lon']) if e['lat'] is not None else loc
            e['factors'] = self.compute_factors(dev, e, eloc)
            self.save_factors(e['id'], e['factors'])
            e['fts'] = time.time()
        return len(stale)


def _cell(loc):
    return f'{round(loc[0], 1):.1f},{round(loc[1], 1):.1f}'


def _parse_utc(s):
    if not s:
        return None
    s = str(s).replace('Z', '').replace('T', ' ').split('.')[0].split('+')[0]
    try:
        return int(datetime.strptime(s, '%Y-%m-%d %H:%M:%S').replace(tzinfo=timezone.utc).timestamp())
    except ValueError:
        return None


def _noaa_row(row):
    try:
        if isinstance(row, dict):
            return _parse_utc(row.get('time_tag')), float(row.get('Kp', row.get('kp')))
        if isinstance(row, (list, tuple)):
            return _parse_utc(row[0]), float(row[1])
    except (TypeError, ValueError):
        pass
    return None, None


def _om_rows(cell, js):
    h = js.get('hourly') or {}
    out = []
    cols = [h.get(k) or [] for k in ('temperature_2m', 'relative_humidity_2m', 'pressure_msl',
                                      'wind_speed_10m', 'precipitation', 'cloud_cover')]
    for i, t in enumerate(h.get('time') or []):
        vals = [c[i] if i < len(c) else None for c in cols]
        if t is None or all(v is None for v in vals):
            continue
        out.append((cell, int(t), *vals))
    return out


def _aq_rows(cell, js):
    """(cell, ts, pm25, pm10, дерева, трави, бур'яни); пилок — сума видів у групі."""
    h = js.get('hourly') or {}

    def col(k, i):
        c = h.get(k) or []
        return c[i] if i < len(c) else None

    def total(keys, i):
        v = [col(k, i) for k in keys]
        v = [x for x in v if x is not None]
        return sum(v) if v else None

    out = []
    for i, t in enumerate(h.get('time') or []):
        row = (col('pm2_5', i), col('pm10', i), total(('alder_pollen', 'birch_pollen', 'olive_pollen'), i),
               col('grass_pollen', i), total(('mugwort_pollen', 'ragweed_pollen'), i))
        if t is None or all(v is None for v in row):
            continue
        out.append((cell, int(t), *row))
    return out


async def _get_json(http, url):
    async with http.get(url, headers=UA, timeout=20) as r:
        r.raise_for_status()
        return await r.json(content_type=None)


# ── аналіз ──────────────────────────────────────────────────────────────────
MIN_ENTRIES = 14
MIN_DAYS = 14        # днів із записами до перших висновків
MIN_GROUP = 4
Q_MAX = 0.3


def _low(name):
    return name if name[:2] in ('Kp', 'CO', 'VO') else name[0].lower() + name[1:]


def _fmt(v, nd, unit='', signed=False):
    if v is None:
        return '—'
    s = f'{v:+.{nd}f}' if signed else f'{v:.{nd}f}'
    s = s.replace('-', '−')
    s = s.replace('.', ',')
    return f'{s} {unit}'.strip()


def _strength(p, q, n, small):
    if q < 0.05 and n >= 20 and small >= 8:
        return 'strong'
    if q < 0.15:
        return 'medium'
    return 'weak'


STRENGTH_UK = {'strong': 'впевнено', 'medium': 'помітно', 'weak': 'можливо — треба більше записів'}


def own_names(prof):
    """Назви своїх ліків і занять людини: {m_u1: 'Ібупрофен'}."""
    return {x['key']: x['name'] for x in (prof or {}).get('own') or () if x.get('key')}


def _day(ts, tz):
    return time.strftime('%Y-%m-%d', time.gmtime(ts + (tz or 0) * 60))


def health_factors(health, ts, tz):
    """Фактори з браслета для моменту ts: сон ночі перед цим днем, кроки напередодні, пульс спокою."""
    if not health:
        return {}
    day, prev = _day(ts, tz), _day(ts - 86400, tz)
    h, hp = health.get(day) or {}, health.get(prev) or {}
    out = {}
    if h.get('sleep_h') is not None:
        out['sleep_h'] = h['sleep_h']
    if hp.get('steps') is not None:
        out['steps_prev'] = hp['steps']
    if h.get('rhr') is not None:
        out['rhr'] = h['rhr']
    out.update(health_norms(health, ts, tz))
    return out


def health_norms(health, ts, tz=0, days=30, need=5):
    """«Ваша норма» з браслета — медіана за 30 днів до цього дня: sleep_norm, rhr_norm, steps_norm."""
    if not health:
        return {}
    today, first = _day(ts, tz), _day(ts - days * 86400, tz)
    rows = [v for d, v in health.items() if first <= d < today]
    out = {}
    for k, nk in (('sleep_h', 'sleep_norm'), ('rhr', 'rhr_norm'), ('steps', 'steps_norm')):
        v = sorted(x[k] for x in rows if x.get(k) is not None)
        if len(v) >= need:
            m = v[len(v) // 2] if len(v) % 2 else (v[len(v) // 2 - 1] + v[len(v) // 2]) / 2
            out[nk] = round(m, 1) if k == 'sleep_h' else int(round(m))
    return out


HEALTH_KEYS = {'sleep_h': (0, 20), 'steps': (0, 150000), 'rhr': (25, 200), 'active_min': (0, 1440)}


def clean_health(days):
    """[{day: 'YYYY-MM-DD', sleep_h, steps, rhr, active_min}] → {day: {...}} (лише відомі поля в межах)."""
    if not isinstance(days, list) or len(days) > 400:
        raise ValueError('days: list')
    out = {}
    for x in days:
        if not isinstance(x, dict) or not DATE_RE.match(str(x.get('day', ''))):
            raise ValueError('day: YYYY-MM-DD')
        rec = {}
        for k, (lo, hi) in HEALTH_KEYS.items():
            v = x.get(k)
            if v is None or v == '':
                continue
            v = float(v)
            if lo <= v <= hi:
                rec[k] = round(v, 1) if k == 'sleep_h' else int(round(v))
        if rec:
            out[str(x['day'])] = rec
    return out


def insights(entries, min_entries=MIN_ENTRIES, p_max=0.1, beliefs=None, focus=None, track_off=None, cycle=None,
             health=None, names=None):
    """Як _insights; health — дані браслета {day: {...}}, names — назви своїх ліків і занять."""
    if health:
        entries = [dict(e, factors={**e['factors'], **health_factors(health, e['ts'], e.get('tz'))})
                   if e.get('factors') and 'ts' in e else e for e in entries]
    saved = {k: SYM_NAME.get(k) for k in names or ()}
    SYM_NAME.update(names or {})
    try:
        return _insights(entries, min_entries, p_max, beliefs, focus, track_off, cycle)
    finally:
        for k, v in saved.items():
            if v is None:
                SYM_NAME.pop(k, None)
            else:
                SYM_NAME[k] = v


def _insights(entries, min_entries=MIN_ENTRIES, p_max=0.1, beliefs=None, focus=None, track_off=None, cycle=None):
    """Повертає {'n', 'ready', 'need', 'summary', 'findings':[...], 'beliefs':[...]} для записів із factors.
    beliefs — ключі BELIEFS, у які вірить людина: для кожного — чи підтверджують записи."""
    off = set()
    for g in track_off or ():
        off.update(GROUP_FACTORS.get(g, ()))
    rows = _apply_meds([e for e in entries if e.get('factors')])
    if cycle:   # фаза циклу як ще один фактор (лише якщо жінка веде календар)
        rows = [dict(e, factors={**e['factors'], 'cycle_phase': cycle_phase(cycle, e['ts'], e.get('tz'))})
                for e in rows]
    if off:   # вимкнені людиною групи факторів не аналізуємо
        rows = [dict(e, factors={k: v for k, v in e['factors'].items() if k not in off}) for e in rows]
    rows, targets = _with_scores(rows)
    n = len(rows)
    # перші висновки — після ~2 тижнів спостережень (днів із записами), а не 14 відміток: протягом дня
    # самопочуття й настрій можуть мінятися, і кожна відмітка рахується, але статистиці потрібні різні дні
    days = len({time.strftime('%Y-%m-%d', time.gmtime(e['ts'] + (e.get('tz') or 0) * 60)) for e in rows if 'ts' in e}
               ) if all('ts' in e for e in rows) else n
    need_days = MIN_DAYS if min_entries >= MIN_ENTRIES else min_entries
    ready = n >= min_entries and days >= need_days
    out = {'n': n, 'need': min_entries, 'days': days, 'need_days': need_days, 'ready': ready, 'findings': [],
           'summary': _summary(rows, targets),
           'causes_text': causes_text(rows), 'sens': sensitivity(rows, beliefs, track_off)}
    if not ready:
        return out
    tests = []    # (p, finding)

    # 1) самопочуття/настрій ↔ числові фактори
    for tk, tname in targets.items():
        for fk, (fname, unit, nd, hi_w, lo_w) in FACTORS.items():
            pairs = [(e['factors'][fk], e[tk]) for e in rows
                     if e.get(tk) is not None and e['factors'].get(fk) is not None]
            if len(pairs) < 10:
                continue
            xs = [a for a, _ in pairs]
            if max(xs) - min(xs) < 1e-9:
                continue
            ys = [b for _, b in pairs]
            rho, p = spearman(xs, ys)
            sx = sorted(xs)
            q1, q3 = _quantile(sx, 1 / 3), _quantile(sx, 2 / 3)
            lo = [b for a, b in pairs if a <= q1]
            hi = [b for a, b in pairs if a >= q3]
            if len(lo) < 3 or len(hi) < 3 or q1 == q3:
                continue
            m_lo, m_hi = _mean(lo), _mean(hi)
            worse_hi = m_hi < m_lo
            word = hi_w if worse_hi else lo_w
            thr = q3 if worse_hi else q1
            sign = '≥' if worse_hi else '≤'
            bad, good = (m_hi, m_lo) if worse_hi else (m_lo, m_hi)
            text = (f'Коли {word} ({_low(fname)} {sign} {_fmt(thr, nd, unit, fk in SIGNED)}), {tname} '
                    f'в середньому {_fmt(bad, 1)} проти {_fmt(good, 1)}')
            tests.append((p, {
                'kind': 'num', 'target': tk, 'factor': fk, 'label': fname, 'unit': unit,
                'rho': round(rho, 2), 'p': round(p, 4), 'n': len(pairs), 'effect': round(good - bad, 2),
                'lo': {'thr': round(q1, 2), 'mean': round(m_lo, 2), 'n': len(lo)},
                'hi': {'thr': round(q3, 2), 'mean': round(m_hi, 2), 'n': len(hi)},
                'text': text}))

    # 2) самопочуття/настрій ↔ категорії
    for tk, tname in targets.items():
        for ck, (cname, labels) in CATS.items():
            for val, vlabel in labels.items():
                a = [e[tk] for e in rows if e.get(tk) is not None and e['factors'].get(ck) == val]
                b = [e[tk] for e in rows if e.get(tk) is not None and e['factors'].get(ck) is not None
                     and e['factors'].get(ck) != val]
                if len(a) < MIN_GROUP or len(b) < MIN_GROUP:
                    continue
                if len(labels) == 2 and val == list(labels)[1]:
                    continue      # двійкова категорія — достатньо однієї сторони
                diff, p = mann_whitney(a, b)
                if diff is None:
                    continue
                better = 'краще' if diff > 0 else 'гірше'
                text = (f'{vlabel[0].upper() + vlabel[1:]} {tname} {better}: в середньому '
                        f'{_fmt(_mean(a), 1)} проти {_fmt(_mean(b), 1)} ({len(a)} записів проти {len(b)})')
                tests.append((p, {
                    'kind': 'cat', 'target': tk, 'factor': ck, 'value': val, 'label': cname,
                    'p': round(p, 4), 'n': len(a) + len(b), 'effect': round(diff, 2),
                    'mean_in': round(_mean(a), 2), 'n_in': len(a), 'mean_out': round(_mean(b), 2), 'n_out': len(b),
                    'text': text}))

    # 3) симптоми ↔ числові фактори (напр. головний біль і падіння тиску)
    tag_counts = {}
    for e in rows:
        for t in e['tags']:
            tag_counts[t] = tag_counts.get(t, 0) + 1
    for tag, cnt in tag_counts.items():
        if cnt < MIN_GROUP or n - cnt < MIN_GROUP or tag.startswith(CTX_PREFIX):
            continue
        sname = SYM_NAME.get(tag, tag)
        for fk, (fname, unit, nd, hi_w, lo_w) in FACTORS.items():
            a = [e['factors'][fk] for e in rows if tag in e['tags'] and e['factors'].get(fk) is not None]
            b = [e['factors'][fk] for e in rows if tag not in e['tags'] and e['factors'].get(fk) is not None]
            if len(a) < MIN_GROUP or len(b) < MIN_GROUP:
                continue
            diff, p = mann_whitney(a, b)
            if diff is None or abs(diff) < 1e-9:
                continue
            word = hi_w if diff > 0 else lo_w
            sg = fk in SIGNED
            text = (f'{sname} частіше, коли {word}: {_low(fname)} у такі дні в середньому '
                    f'{_fmt(_mean(a), nd, unit, sg)} проти {_fmt(_mean(b), nd, unit, sg)}')
            tests.append((p, {
                'kind': 'sym', 'target': tag, 'factor': fk, 'label': fname, 'unit': unit,
                'p': round(p, 4), 'n': len(a) + len(b), 'effect': round(diff, 2),
                'mean_in': round(_mean(a), 2), 'n_in': len(a), 'mean_out': round(_mean(b), 2), 'n_out': len(b),
                'text': text}))
        for ck, (cname, labels) in CATS.items():
            for val, vlabel in labels.items():
                if len(labels) == 2 and val == list(labels)[1]:
                    continue
                inn = [e for e in rows if e['factors'].get(ck) == val]
                out_ = [e for e in rows if e['factors'].get(ck) is not None and e['factors'].get(ck) != val]
                if len(inn) < MIN_GROUP or len(out_) < MIN_GROUP:
                    continue
                k1 = sum(1 for e in inn if tag in e['tags'])
                k2 = sum(1 for e in out_ if tag in e['tags'])
                p1, p2 = k1 / len(inn), k2 / len(out_)
                pp = (k1 + k2) / (len(inn) + len(out_))
                se = math.sqrt(pp * (1 - pp) * (1 / len(inn) + 1 / len(out_)))
                if se <= 0 or p1 <= p2:
                    continue
                z = (p1 - p2) / se
                p = math.erfc(abs(z) / math.sqrt(2))
                comma = ',' if vlabel.startswith('коли') else ''
                text = (f'{sname} частіше{comma} {vlabel}: у {round(p1 * 100)}% таких записів '
                        f'проти {round(p2 * 100)}% в інший час')
                tests.append((p, {
                    'kind': 'symcat', 'target': tag, 'factor': ck, 'value': val, 'label': cname,
                    'p': round(p, 4), 'n': len(inn) + len(out_), 'effect': round(p1 - p2, 3),
                    'rate_in': round(p1, 3), 'n_in': len(inn), 'rate_out': round(p2, 3), 'n_out': len(out_),
                    'text': text}))

    # 4) причини, місце, деталі ↔ самопочуття/настрій («коли стрес — самопочуття 2,1 проти 3,8»)
    # Причини (c_) питаємо лише коли погано, тож порівнювати їх з усіма днями нечесно —
    # для них є підсумок «з чим були пов'язані погані дні» (causes_text). Місце (p_) —
    # лише серед записів, де його вказали; деталі (x_) — з усіма.
    answered_place = [e for e in rows if any(t.startswith('p_') for t in e['tags'])]
    for tag, cnt in tag_counts.items():
        if not tag.startswith(('p_', 'x_')) or cnt < MIN_GROUP:
            continue
        pool = answered_place if tag.startswith('p_') else rows
        for tk, tname in targets.items():
            a = [e[tk] for e in pool if e.get(tk) is not None and tag in e['tags']]
            b = [e[tk] for e in pool if e.get(tk) is not None and tag not in e['tags']]
            if len(a) < MIN_GROUP or len(b) < MIN_GROUP:
                continue
            diff, p = mann_whitney(a, b)
            if diff is None:
                continue
            nm = SYM_NAME.get(tag, tag)
            text = (f'{"Коли" if not tag.startswith("p_") else "Коли були"} «{nm.lower()}» — {tname} '
                    f'в середньому {_fmt(_mean(a), 1)} проти {_fmt(_mean(b), 1)} ({len(a)} записів проти {len(b)})')
            tests.append((p, {
                'kind': 'ctx', 'target': tk, 'factor': tag, 'label': nm,
                'p': round(p, 4), 'n': len(a) + len(b), 'effect': round(diff, 2),
                'mean_in': round(_mean(a), 2), 'n_in': len(a), 'mean_out': round(_mean(b), 2), 'n_out': len(b),
                'text': text}))

    # 4b) активності («після спортзалу») ↔ оцінки й симптоми того ж дня
    rows = _apply_acts(rows)
    act_counts = {}
    for e in rows:
        for t in e.get('acts') or ():
            act_counts[t] = act_counts.get(t, 0) + 1
    for act, cnt in act_counts.items():
        if cnt < MIN_GROUP or n - cnt < MIN_GROUP:
            continue
        nm = SYM_NAME.get(act, act).lower()
        for tk, tname in targets.items():
            a = [e[tk] for e in rows if e.get(tk) is not None and act in e['acts']]
            b = [e[tk] for e in rows if e.get(tk) is not None and act not in e['acts']]
            if len(a) < MIN_GROUP or len(b) < MIN_GROUP:
                continue
            diff, p = mann_whitney(a, b)
            if diff is None:
                continue
            text = (f'Після «{nm}» (того ж дня) — {tname} в середньому {_fmt(_mean(a), 1)} проти '
                    f'{_fmt(_mean(b), 1)} в інші дні ({len(a)} записів проти {len(b)})')
            tests.append((p, {
                'kind': 'act', 'target': tk, 'factor': act, 'label': SYM_NAME.get(act, act),
                'p': round(p, 4), 'n': len(a) + len(b), 'effect': round(diff, 2),
                'mean_in': round(_mean(a), 2), 'n_in': len(a), 'mean_out': round(_mean(b), 2), 'n_out': len(b),
                'text': text}))
        inn = [e for e in rows if act in e['acts']]
        out_ = [e for e in rows if act not in e['acts']]
        for tag, tc in tag_counts.items():
            if tc < MIN_GROUP or tag.startswith(CTX_PREFIX):
                continue
            k1 = sum(1 for e in inn if tag in e['tags'])
            k2 = sum(1 for e in out_ if tag in e['tags'])
            p1, p2 = k1 / len(inn), k2 / len(out_)
            pp = (k1 + k2) / (len(inn) + len(out_))
            se = math.sqrt(pp * (1 - pp) * (1 / len(inn) + 1 / len(out_)))
            if se <= 0 or p1 == p2:
                continue
            z = (p1 - p2) / se
            p = math.erfc(abs(z) / math.sqrt(2))
            word = 'частіше' if p1 > p2 else 'рідше'
            text = (f'{SYM_NAME.get(tag, tag)} {word} після «{nm}»: у {round(p1 * 100)}% записів того ж дня '
                    f'проти {round(p2 * 100)}% в інший час')
            tests.append((p, {
                'kind': 'actsym', 'target': tag, 'factor': act, 'label': SYM_NAME.get(act, act),
                'p': round(p, 4), 'n': len(inn) + len(out_), 'effect': round(p1 - p2, 3),
                'rate_in': round(p1, 3), 'n_in': len(inn), 'rate_out': round(p2, 3), 'n_out': len(out_),
                'text': text}))

    # 5) погода «у чистому вигляді»: без днів, коли людина сама назвала іншу причину
    clean = [e for e in rows if not (set(e['tags']) & OTHER_CAUSES)]
    if MIN_ENTRIES <= len(clean) < n:
        for tk, tname in targets.items():
            for fk, (fname, unit, nd, hi_w, lo_w) in FACTORS.items():
                pairs = [(e['factors'][fk], e[tk]) for e in clean
                         if e.get(tk) is not None and e['factors'].get(fk) is not None]
                if len(pairs) < 10:
                    continue
                xs = [a for a, _ in pairs]
                if max(xs) - min(xs) < 1e-9:
                    continue
                rho, p = spearman(xs, [b for _, b in pairs])
                sx = sorted(xs)
                q1, q3 = _quantile(sx, 1 / 3), _quantile(sx, 2 / 3)
                lo = [b for a, b in pairs if a <= q1]
                hi = [b for a, b in pairs if a >= q3]
                if len(lo) < 3 or len(hi) < 3 or q1 == q3:
                    continue
                m_lo, m_hi = _mean(lo), _mean(hi)
                worse_hi = m_hi < m_lo
                bad, good = (m_hi, m_lo) if worse_hi else (m_lo, m_hi)
                text = (f'Навіть без днів зі стресом, недосипом чи хворобою: коли {hi_w if worse_hi else lo_w}, '
                        f'{tname} в середньому {_fmt(bad, 1)} проти {_fmt(good, 1)}')
                tests.append((p, {
                    'kind': 'clean', 'target': tk, 'factor': fk, 'label': fname, 'unit': unit,
                    'rho': round(rho, 2), 'p': round(p, 4), 'n': len(pairs), 'effect': round(good - bad, 2),
                    'lo': {'thr': round(q1, 2), 'mean': round(m_lo, 2), 'n': len(lo)},
                    'hi': {'thr': round(q3, 2), 'mean': round(m_hi, 2), 'n': len(hi)},
                    'text': text}))

    if not tests:
        out['beliefs'] = _belief_verdicts(beliefs, [], set(), out['ready'], off)
        return out
    qs = bh_adjust([p for p, _ in tests])
    found = []
    for (p, fnd), q in zip(tests, qs):
        if p > p_max or q > Q_MAX:      # q — з поправкою на те, що перевірок десятки
            continue
        fnd['q'] = round(q, 4)
        small = min(fnd.get('n_in', 99), fnd.get('n_out', 99),
                    fnd.get('lo', {}).get('n', 99), fnd.get('hi', {}).get('n', 99))
        fnd['strength'] = _strength(p, q, fnd['n'], small)
        fnd['strength_text'] = STRENGTH_UK[fnd['strength']]
        found.append(fnd)
    rank = {'strong': 0, 'medium': 1, 'weak': 2}
    focus = set(focus or ())
    for f in found:
        f['focus'] = (f['kind'] in ('sym', 'symcat', 'actsym') and f['target'] in focus) or f['target'][2:] in focus
    # спершу те, що людина відстежує (з профілю), далі — за силою
    found.sort(key=lambda f: (rank[f['strength']] - (1 if f['focus'] and f['strength'] != 'weak' else 0), f['p']))
    # не повторювати той самий фактор для того самого показника (напр. Kp і Kp-попередня)
    # «і без днів зі стресом теж» — дописуємо до основного висновку замість дубля
    base = {(f['target'], f['factor']): f for f in found if f['kind'] == 'num'}
    kept = []
    for f in found:
        if f['kind'] == 'clean' and (f['target'], f['factor']) in base:
            b = base[(f['target'], f['factor'])]
            if not b.get('holds_clean'):
                b['holds_clean'] = True
                b['text'] += ' — і так само без днів зі стресом, недосипом чи хворобою'
            continue
        kept.append(f)
    found = kept
    seen, uniq = set(), []
    for f in found:
        k = (f['kind'], f['target'], f['factor'])
        if k in seen:
            continue
        seen.add(k)
        uniq.append(f)
    out['findings'] = uniq[:25]
    out['tested'] = len(tests)
    out['beliefs'] = _belief_verdicts(beliefs, uniq, {t['factor'] for _, t in tests}, out['ready'], off)
    _sens_vs_findings(out['sens'], uniq)
    return out


RISK_DIR = {'p_fall': 'lo', 'cold': 'lo', 'dry': 'lo'}   # решта ризиків — «коли більше»


def _fnd_dir(f):
    """У який бік фактора гірше: 'hi' — коли більше, 'lo' — коли менше, None — категорія (Місяць тощо)."""
    if f['kind'] in ('num', 'clean'):
        return 'hi' if f['hi']['mean'] < f['lo']['mean'] else 'lo'
    if f['kind'] == 'sym':
        return 'hi' if f['effect'] > 0 else 'lo'
    return None


def fnd_matches(key, f):
    """Чи закономірність із записів підтверджує ризик key (той самий фактор і той самий бік)."""
    r = next((r for r in RISKS if r[0] == key), None)
    if not r or f['factor'] not in r[6]:
        return False
    if f['kind'] in ('cat', 'symcat'):
        return not (f['kind'] == 'cat' and f.get('effect', 0) > 0)   # «у повню краще» — не ризик
    if f['kind'] == 'ctx':
        return False
    d = _fnd_dir(f)
    return d is None or d == RISK_DIR.get(key, 'hi')


def _sens_vs_findings(sens, found):
    """Узгодити чутливість із закономірностями: якщо записи показують зв'язок із цим чинником,
    «не впливає» не кажемо, а впевнений зв'язок = «впливає», навіть коли порогова умова траплялась рідко."""
    for x in sens:
        fs = [f for f in found if fnd_matches(x['key'], f)]
        if not fs:
            continue
        top = fs[0]
        if top['strength'] in ('strong', 'medium') and x['verdict'] != 'yes':
            x['verdict'] = 'yes'
            x['text'] = 'Впливає — за вашими записами: ' + top['text'][0].lower() + top['text'][1:] + '.'
            if x['sens'] is None:
                x['sens'] = 50 if top['strength'] == 'medium' else 70
        elif x['verdict'] in ('no', 'unknown'):
            x['verdict'] = 'maybe'
            x['text'] = 'Можливо, впливає: ' + top['text'][0].lower() + top['text'][1:] + ' — стежимо далі.'
    order = {'yes': 0, 'maybe': 1, 'no': 2, 'unknown': 3}
    sens.sort(key=lambda x: (order[x['verdict']], -(x['sens'] or 0), -x['n_in']))


def _belief_verdicts(beliefs, found, tested, ready, off=frozenset()):
    """«Ви вважали, що впливають магнітні бурі» → чи видно це в записах."""
    out = []
    names = {k: n for k, n, _, _ in BELIEFS}
    for b in beliefs or ():
        if b not in BELIEF_FACTORS:
            continue
        fs = set(BELIEF_FACTORS[b])
        # «впливає» = стає гірше; категорія з кращим самопочуттям — не підтвердження
        hits = [f for f in found if f['factor'] in fs and not (f['kind'] == 'cat' and f['effect'] > 0)]
        strong = [f for f in hits if f['strength'] in ('strong', 'medium')]
        nm = names[b]
        if fs <= set(off):
            v, text = 'off', f'{nm}: не аналізую — вимкнено в налаштуваннях'
        elif not ready:
            v, text = 'wait', f'{nm}: перевірю, щойно буде досить записів'
        elif strong:
            v, text = 'yes', f'{nm}: так, у ваших записах це помітно. {strong[0]["text"]}'
        elif hits:
            v, text = 'maybe', f'{nm}: є натяк, але поки слабкий. {hits[0]["text"]}'
        elif not fs & tested:
            v, text = 'no_data', f'{nm}: бракує даних (немає вимірів для цього в дні записів)'
        else:
            v, text = 'no', f'{nm}: поки не видно — у такі дні ви почуваєтесь так само, як в інші'
        out.append({'key': b, 'name': nm, 'verdict': v, 'text': text})
    return out


def _with_scores(rows):
    """Оцінки шкал → окремі показники s_<ключ> (як самопочуття), якщо їх досить для аналізу."""
    cnt = {}
    for e in rows:
        for k in e.get('scores') or {}:
            cnt[k] = cnt.get(k, 0) + 1
    keys = [k for k, _, _, _, _ in SCORE_ITEMS if cnt.get(k, 0) >= 10]
    targets = dict(TARGETS)
    if not keys:
        return rows, targets
    for k in keys:
        targets['s_' + k] = f'оцінка «{SCORE[k][0].lower()}» (5 — {SCORE[k][2][5].lower()})'
    return [dict(e, **{'s_' + k: (e.get('scores') or {}).get(k) for k in keys}) for e in rows], targets


def _low_entry(e):
    """Погано: самопочуття/настрій ≤ 2 або будь-яка оцінка шкали ≤ 2."""
    vals = [e.get('well'), e.get('mood')] + list((e.get('scores') or {}).values())
    return any(v is not None and v <= 2 for v in vals)


def causes_text(rows):
    """«Коли було погано (12 разів): стрес — 5, без причини — 4, недосип — 2.»"""
    bad = [e for e in rows if _low_entry(e)]
    cnt = {}
    for e in bad:
        for t in e['tags']:
            if t.startswith('c_'):
                cnt[t] = cnt.get(t, 0) + 1
    if len(bad) < 3 or not cnt:
        return ''
    parts = [f'{SYM_NAME.get(k, k).lower()} — {v}' for k, v in sorted(cnt.items(), key=lambda kv: -kv[1])]
    told = sum(1 for e in bad if any(t.startswith('c_') for t in e['tags']))
    rest = f'; без відповіді — {len(bad) - told}' if len(bad) > told else ''
    return f'Коли було погано ({len(bad)} разів): ' + ', '.join(parts) + rest


def _summary(rows, targets=TARGETS):
    s = {}
    for tk in targets:
        v = [e[tk] for e in rows if e.get(tk) is not None]
        s[tk] = round(_mean(v), 2) if v else None
    tags = {}
    for e in rows:
        for t in e['tags']:
            tags[t] = tags.get(t, 0) + 1
    s['tags'] = dict(sorted(tags.items(), key=lambda kv: -kv[1]))
    return s


def meta():
    """Довідник для клієнтів: симптоми, фактори, категорії."""
    return {
        'symptoms': [{'key': k, 'name': n, 'emoji': e} for k, n, e in SYMPTOMS],
        'modes': [{'key': k, 'name': MODE_NAME[k]} for k in MODES],
        'causes': [{'key': k, 'name': n, 'emoji': e} for k, n, e in CAUSES],
        'places': [{'key': k, 'name': n, 'emoji': e} for k, n, e in PLACES],
        'extras': [{'key': k, 'name': n, 'emoji': e} for k, n, e in EXTRAS],
        'durations': [{'key': k, 'name': n, 'emoji': e} for k, n, e in DURATIONS],
        'meds': [{'key': k, 'name': n, 'emoji': e} for k, n, e in MEDS],
        'activities': [{'key': k, 'name': n, 'emoji': e} for k, n, e in ACTIVITIES],
        'checkins_default': [9, 14, 20],
        'cycle_phases': CATS['cycle_phase'][1],
        'beliefs': [{'key': k, 'name': n, 'emoji': e} for k, n, e, _ in BELIEFS],
        'conditions': [{'key': k, 'name': n, 'emoji': e, 'symptoms': list(s), 'beliefs': list(b)}
                       for k, n, e, s, b in CONDITIONS],
        'ages': [{'key': k, 'name': n} for k, n in AGES],
        'scores': [{'key': k, 'name': n, 'emoji': e, 'words': w[1:], 'symptom_at': t} for k, n, e, w, t in SCORE_ITEMS],
        'rate_max': RATE_MAX,
        'track': [{'key': k, 'name': n, 'emoji': e, 'desc': d, 'opt_in': k in OPT_IN_GROUPS}
                  for k, n, e, d, _ in TRACK_GROUPS],
        'sexes': [{'key': k, 'name': n} for k, n in SEXES],
        'lifestyle': [{'key': k, 'name': n, 'options': [{'key': a, 'name': b} for a, b in o], 'extra': x}
                      for k, n, o, x in LIFESTYLE],
        'ask_below': 3,      # уточнення показувати, коли самопочуття чи настрій нижче 3
        'factors': {k: {'name': v[0], 'unit': v[1], 'nd': v[2]} for k, v in FACTORS.items()},
        'cats': {k: {'name': v[0], 'values': {str(a): b for a, b in v[1].items()}} for k, v in CATS.items()},
        'targets': TARGETS,
        'min_entries': MIN_ENTRIES,
        'scale': {'1': 'Дуже погано', '2': 'Погано', '3': 'Нормально', '4': 'Добре', '5': 'Чудово'},
    }


# ── розумні питання ─────────────────────────────────────────────────────────
def _dp_txt(f):
    if f.get('dp24') is not None:
        return _fmt(f['dp24'], 1, 'гПа', True) + ' за добу'
    return _fmt(f.get('dp3'), 1, 'гПа', True) + ' за 3 год'


# Умови «зараз щось особливе»: (ключ, група факторів, перевірка f→bool, опис зараз, назва умови для підрахунку)
TRIGGERS = [
    ('storm', 'storm', lambda f: (f.get('kp') or 0) >= 5,
     lambda f: f'магнітна буря (Kp {_fmt(f["kp"], 1)})', 'під час магнітних бур'),
    ('p_fall', 'pressure', lambda f: (f.get('dp3') or 0) <= -3 or (f.get('dp24') or 0) <= -8,
     lambda f: f'тиск падає ({_dp_txt(f)})', 'коли тиск падає'),
    ('p_rise', 'pressure', lambda f: (f.get('dp3') or 0) >= 3 or (f.get('dp24') or 0) >= 8,
     lambda f: f'тиск різко росте ({_dp_txt(f)})', 'коли тиск росте'),
    ('full', 'moon', lambda f: f.get('moon_phase') == 'full', lambda f: 'повня', 'у повню'),
    ('new', 'moon', lambda f: f.get('moon_phase') == 'new', lambda f: 'молодик', 'на молодик'),
    ('cold', 'weather', lambda f: (f.get('dt24') or 0) <= -6,
     lambda f: f'різко похолодало ({_fmt(f["dt24"], 0, "°C", True)} за добу)', 'коли різко холоднішає'),
    ('warm', 'weather', lambda f: (f.get('dt24') or 0) >= 6,
     lambda f: f'різко потеплішало ({_fmt(f["dt24"], 0, "°C", True)} за добу)', 'коли різко теплішає'),
    ('pollen', 'allergy',
     lambda f: max(f.get('pollen_tree') or 0, f.get('pollen_grass') or 0, f.get('pollen_weed') or 0) >= 50,
     lambda f: 'багато пилку в повітрі', 'коли багато пилку'),
    ('stuffy', 'air', lambda f: (f.get('co2') or 0) >= 1400,
     lambda f: f'у кімнаті задушливо (CO₂ {_fmt(f["co2"], 0)} ppm)', 'коли в кімнаті задушливо'),
]
NUDGE_QUIET_H = 3      # якщо людина відмічалась за останні 3 год — не питаємо
NUDGE_EXPLORE_N = 8    # стільки записів у таких умовах треба, щоб судити про чутливість


def _bad_now(fnd, f):
    """Чи зараз фактор знайденої (ще не певної) закономірності у «поганій» зоні."""
    fk = fnd['factor']
    if fnd['kind'] in ('num', 'clean'):
        v = f.get(fk)
        if v is None:
            return False
        worse_hi = fnd['hi']['mean'] < fnd['lo']['mean']
        return v >= fnd['hi']['thr'] if worse_hi else v <= fnd['lo']['thr']
    if fnd['kind'] == 'cat':
        return fnd['effect'] < 0 and f.get(fk) == fnd['value']
    if fnd['kind'] == 'symcat':
        return f.get(fk) == fnd['value']
    if fnd['kind'] == 'sym':
        v = f.get(fk)
        if v is None:
            return False
        mid = (fnd['mean_in'] + fnd['mean_out']) / 2
        return v >= mid if fnd['effect'] > 0 else v <= mid
    return False


# Тривалі умови (у квартирі взимку завжди сухо): щодня про це не нагадуємо — раз на тиждень,
# або коли стало гірше, або коли умова зникала й повернулась. Стан — kv lasting:{dev}:{person}.
# 'dry' — сухо в кімнаті (і вдень, і вночі в спальні); night_* — спальня вночі (ранковий звіт)
LASTING = {'dry', 'night_damp', 'night_cold', 'night_hot', 'night_co2', 'night_voc', 'night_iaq', 'night_pm25'}
LASTING_EVERY = 7


def _day_shift(day, n):
    from datetime import date, timedelta
    return (date.fromisoformat(day) + timedelta(days=n)).isoformat()


def _plain_what(w):
    """«тиск різко росте (+7,3 гПа за добу)» → «тиск різко росте»: числа — у додатку."""
    return re.sub(r'\s*\([^)]*\)', '', w)


def lasting_fresh(told, key, lvl, day, critical=False, drift=False):
    """Чи варто сьогодні сказати про тривалу умову key рівня lvl. critical — критичний рівень,
    drift — помітно гірше, ніж зазвичай у цьому домі: про це кажемо завжди."""
    if key not in LASTING or critical or drift:
        return True
    t = (told or {}).get(key)
    if not t:
        return True
    if t.get('day') == day:
        return True                          # уже казали сьогодні — те саме можна повторити в тому ж звіті
    if t.get('seen') and t['seen'] < _day_shift(day, -1):
        return True                          # умова зникала й повернулась
    if lvl > t.get('lvl', 0):
        return True                          # стало гірше
    return t.get('day', '') <= _day_shift(day, -LASTING_EVERY)


def lasting_mark(told, key, lvl, day, said):
    """Оновити стан: бачили сьогодні; якщо сказали — запам'ятати день і рівень."""
    if key not in LASTING:
        return told
    t = dict((told or {}).get(key) or {})
    t['seen'] = day
    if said:
        t['day'], t['lvl'] = day, lvl
    return {**(told or {}), key: t}


def nudge(prof, f_now, entries, ins, now=None, told=None):
    """Чи варто зараз спитати людину і про що.
    1) підозра з її записів (слабка/помірна закономірність) і фактор зараз саме такий → «перевірмо»;
    2) особлива умова (буря, падіння тиску, повня…), про яку записів ще мало → «з'ясуймо, чи ви чутливі».
    Повертає {'ask': False} або {'ask', 'id', 'title', 'body', 'why', 'keys'}."""
    now = now or time.time()
    prof = prof or {}
    mode = mode_of(prof)
    if mode in ('passive', 'off'):
        return {'ask': False, 'reason': 'off'}
    focus = focus_of(prof)
    conds = set(prof.get('conditions') or ())
    bels = set(prof.get('beliefs') or ())
    if entries and now - entries[-1]['ts'] < NUDGE_QUIET_H * 3600:
        return {'ask': False, 'reason': 'recent'}
    off = set(effective_off(prof))
    off_f = set()
    for g in off:
        off_f.update(GROUP_FACTORS.get(g, ()))
    day = time.strftime('%Y-%m-%d', time.gmtime(now))
    rate = [k for k in (prof.get('rate') or ['well', 'mood']) if k in RATE_KEYS] or ['well']
    # 1) підозри
    for fnd in (ins or {}).get('findings') or ():
        if fnd['factor'] in off_f or fnd.get('strength') == 'strong' and fnd.get('n', 0) >= 40:
            continue
        if not _bad_now(fnd, f_now):
            continue
        tgt = fnd['target']
        keys = list(rate)
        sym = tgt[2:] if tgt.startswith('s_') else (tgt if tgt in SYM_NAME else None)
        if sym and sym not in keys:
            keys.append(sym)     # напр. «як спали?», якщо підозра про сон
        return {'ask': True, 'id': f'sus:{fnd["kind"]}:{tgt}:{fnd["factor"]}:{day}', 'kind': 'suspect',
                'title': 'Як ви? Перевіримо одну здогадку',
                'body': f'У ваших записах помітно: {fnd["text"][0].lower() + fnd["text"][1:]}. Зараз саме така ситуація — '
                        f'відмітьте самопочуття, щоб підтвердити чи спростувати.',
                'why': fnd['text'], 'keys': keys}
    # 2) сьогодні імовірний ризик саме для цієї людини → спитати лише про нього
    ol = outlook(prof, f_now, ins)
    top = [r for r in ol['risks'] if r['level'] >= 2 and (r['personal'] or mode == 'active')
           and lasting_fresh(told, r['key'], r['level'], day)]
    if top:
        r = top[0]
        extra = [x for x in r['symptoms'] if x in SCORE and x not in rate][:2]
        names = ', '.join(SYM_NAME[x].lower() for x in r['symptoms'][:3] if x in SYM_NAME)
        return {'ask': True, 'id': f'risk:{r["key"]}:{day}', 'kind': 'risk',
                'title': 'Як почуваєтесь?',
                # без переліку симптомів: «може боліти голова» з ранку налаштовує на погане (користувач 2026-12-26);
                # що саме може позначитися — у 'why' і в додатку
                'body': f'Сьогодні {_plain_what(r["what"])}. 💡 {r["tip"][0].upper() + r["tip"][1:]}.',
                'lasting': r['key'] if r['key'] in LASTING else None, 'level': r['level'],
                'why': r['text'], 'keys': list(rate) + extra}
    # 3) особливі умови, про які мало даних
    for key, group, cond, now_txt, where in TRIGGERS:
        if group in off or not cond(f_now):
            continue
        risk = next((r for r in RISKS if r[0] == ('moon' if key in ('full', 'new') else key)), None)
        if mode == 'proactive':
            # лише те, що людина хоче відстежувати: її симптоми/шкали, стани з анкети або її здогадки
            mine = risk and (set(risk[4]) & focus or set(risk[5]) & conds)
            if not mine and not bels & set(GROUP_BELIEFS.get(group, ())):
                continue
        n_in = sum(1 for e in entries if e.get('factors') and cond(e['factors']))
        rk = 'moon' if key in ('full', 'new') else key
        sv = next((x for x in (ins or {}).get('sens') or () if x['key'] == rk), None)
        if sv and sv['verdict'] in ('yes', 'no'):
            continue     # уже з'ясовано — не питаємо
        if n_in >= NUDGE_EXPLORE_N and not (sv and sv['verdict'] in ('maybe', 'unknown') and n_in < 3 * NUDGE_EXPLORE_N):
            continue
        believes = any(b in (prof.get('beliefs') or ()) for b in GROUP_BELIEFS.get(group, ()))
        hint = ('Ви вважаєте, що це на вас впливає — ' if believes else 'Щоб з\'ясувати, чи ви до цього чутливі, ')
        risk = next((r for r in ol['risks'] if r['key'] == key or (key in ('full', 'new') and r['key'] == 'moon')), None)
        extra = [x for x in (risk['symptoms'] if risk else ()) if x in SCORE and x not in rate][:1]
        return {'ask': True, 'id': f'trg:{key}:{day}', 'kind': 'explore',
                'title': f'Зараз {now_txt(f_now)}. Як ви?',
                'body': f'{hint}{"перевірмо" if believes else "відмітьте самопочуття"}: записів {where} поки {n_in} '
                        f'з {NUDGE_EXPLORE_N} потрібних.',
                'why': f'{now_txt(f_now)}; записів {where}: {n_in}', 'keys': list(rate) + extra}
    return {'ask': False, 'reason': 'nothing'}


# здогадки, що стосуються групи (для тексту «ви вважаєте…»)
GROUP_BELIEFS = {'storm': ('storm',), 'pressure': ('pressure',), 'moon': ('moon',), 'weather': ('weather', 'humid'),
                 'allergy': ('pollen', 'dust'), 'air': ('air',)}


# ── прогноз самопочуття на день ─────────────────────────────────────────────
# Загальний довідник: умова → на що може вплинути. Рівень 1 — «можливо», 2 — «імовірно».
# Персонально рівень росте, якщо в людини відповідний стан (анкета) або її записи це підтверджують.
def _mx(*v):
    v = [x for x in v if x is not None]
    return max(v) if v else None


def _sleep_lvl(f):
    s, n = f.get('sleep_h'), f.get('sleep_norm')
    if s is None:
        return 0, ''
    lvl = 2 if s < 5 or (n and s <= n - 1.5) else 1 if s < 6 or (n and s <= n - 1) else 0
    return lvl, f'мало сну ({_fmt(s, 1)} год' + (f', зазвичай {_fmt(n, 1)})' if n else ')')


def _rhr_lvl(f):
    r, n = f.get('rhr'), f.get('rhr_norm')
    if r is None or not n:
        return 0, ''
    d = r - n
    return (2 if d >= 8 else 1 if d >= 4 else 0), f'пульс спокою вищий за звичний ({int(r)} проти {int(n)})'


RISKS = [  # (ключ, група факторів, емодзі, f→(рівень 0..2, опис ситуації) , симптоми, стани, фактори, порада)
    ('p_fall', 'pressure', '🌡️',
     lambda f: (2 if (f.get('dp24') or 0) <= -10 or (f.get('dp3') or 0) <= -4 else
                1 if (f.get('dp24') or 0) <= -6 or (f.get('dp3') or 0) <= -2.5 else 0, f'тиск падає ({_dp_txt(f)})'),
     ('headache', 'fatigue', 'dizzy', 'joints', 'pressure'), ('meteo', 'migraine', 'hypo', 'joints', 'heart'),
     ('p', 'dp3', 'dp24', 'p_fall'), 'більше води, менше кави й навантажень; гіпотонікам — повільно вставати'),
    ('p_rise', 'pressure', '🌡️',
     lambda f: (1 if (f.get('dp24') or 0) >= 7 or (f.get('dp3') or 0) >= 3 else 0, f'тиск різко росте ({_dp_txt(f)})'),
     ('headache', 'pressure'), ('meteo', 'migraine', 'hyper', 'heart'),
     ('p', 'dp3', 'dp24'), 'гіпертонікам — контролювати тиск, менше солі'),
    ('storm', 'storm', '🧲',
     lambda f: (2 if (f.get('kp') or 0) >= 7 else 1 if (f.get('kp') or 0) >= 5 else 0,
                f'магнітна буря (Kp {_fmt(f.get("kp"), 1)})'),
     ('headache', 'pressure', 'sleep', 'anxiety', 'fatigue'), ('meteo', 'heart', 'hyper', 'migraine'),
     ('kp', 'kp_prev', 'storm'), 'спокійний режим, раніше лягти спати'),
    ('moon', 'moon', '🌕',
     lambda f: (1 if f.get('moon_phase') in ('full', 'new') else 0,
                'повня' if f.get('moon_phase') == 'full' else 'молодик'),
     ('sleep', 'anxiety', 'irritable'), ('sleep', 'anxiety'),
     ('moon_ill', 'moon_phase'), 'науково зв\'язок слабкий — перевіримо саме на вас'),
    ('cold', 'weather', '🥶',
     lambda f: (1 if (f.get('dt24') or 0) <= -6 else 0, f'різко похолодало ({_fmt(f.get("dt24"), 0, "°C", True)} за добу)'),
     ('joints', 'headache', 'pressure'), ('joints', 'meteo', 'heart'),
     ('t_out', 'dt24'), 'тепліше вдягтися, берегти суглоби'),
    ('heat', 'weather', '🥵',
     lambda f: (2 if (f.get('t_out') or 0) >= 33 else 1 if (f.get('t_out') or 0) >= 29 else 0,
                f'спека ({_fmt(f.get("t_out"), 0, "°C")})'),
     ('fatigue', 'dizzy', 'headache', 'pressure'), ('hypo', 'heart', 'meteo'),
     ('t_out',), 'пити воду, уникати сонця вдень'),
    ('damp', 'weather', '💧',
     lambda f: (1 if (f.get('h_out') or 0) >= 85 and (f.get('t_out') if f.get('t_out') is not None else 99) <= 10 else 0,
                'сиро й холодно'),
     ('joints',), ('joints',), ('h_out', 't_out'), 'тепло й сухо — суглобам легше'),
    ('dry', 'air', '🏜️',
     lambda f: (2 if (f.get('h_in') or 99) <= 25 else 1 if (f.get('h_in') or 99) <= 32 else 0,
                f'сухе повітря в кімнаті ({_fmt(f.get("h_in"), 0, "%")})'),
     ('eyes', 'runny', 'sleep', 'headache'), ('allergy', 'asthma', 'sleep'),
     ('h_in',), 'зволожувач або мокрий рушник, пити воду'),
    ('stuffy', 'air', '🪟',
     lambda f: (2 if (f.get('co2') or 0) >= 1500 else 1 if (f.get('co2') or 0) >= 1100 else 0,
                f'задушливо в кімнаті (CO₂ {_fmt(f.get("co2"), 0)} ppm)'),
     ('headache', 'fatigue', 'sleep'), ('migraine', 'sleep'),
     ('co2',), 'провітрити 10 хвилин'),
    ('voc', 'air', '🧪',
     lambda f: (1 if (f.get('voc') or 0) >= 250 else 0, f'у повітрі леткі речовини (VOC {_fmt(f.get("voc"), 0)})'),
     ('headache', 'eyes', 'breath'), ('migraine', 'asthma', 'allergy'),
     ('voc',), 'провітрити, прибрати джерело запаху'),
    ('iaq', 'air', '🍃',           # газовий датчик мітки там, де людина (whereabouts); межа — як у звітах про повітря
     lambda f: (1 if (f.get('iaq') or 0) > 150 else 0, f'несвіже повітря біля вас (якість {_fmt(f.get("iaq"), 0)}, оцінка)'),
     ('headache', 'eyes', 'breath'), ('migraine', 'asthma', 'allergy'),
     ('iaq',), 'провітрити або вийти на свіже повітря'),
    ('dust', 'allergy', '🌫️',
     lambda f: (2 if (_mx(f.get('pm25_in'), f.get('pm25_out')) or 0) >= 50 else
                1 if (_mx(f.get('pm25_in'), f.get('pm25_out')) or 0) >= 25 or (_mx(f.get('pm10_in'), f.get('pm10_out')) or 0) >= 50
                else 0, f'пил у повітрі (PM2.5 {_fmt(_mx(f.get("pm25_in"), f.get("pm25_out")), 0)} мкг/м³)'),
     ('breath', 'eyes', 'runny'), ('asthma', 'allergy'),
     ('pm1_in', 'pm25_in', 'pm10_in', 'pm25_out', 'pm10_out'), 'очищувач, вологе прибирання, менше бути надворі'),
    ('pollen', 'allergy', '🌼',
     lambda f: (lambda v: (2 if v >= 100 else 1 if v >= 30 else 0,
                           'цвітіння: ' + ', '.join(n for k, n in (('pollen_tree', 'дерева'), ('pollen_grass', 'трави'),
                                                                   ('pollen_weed', 'бур\'яни')) if (f.get(k) or 0) >= 30)))(
         _mx(f.get('pollen_tree'), f.get('pollen_grass'), f.get('pollen_weed')) or 0),
     ('runny', 'eyes', 'breath'), ('allergy', 'asthma'),
     ('pollen_tree', 'pollen_grass', 'pollen_weed'), 'зачиняти вікна вдень, після вулиці вмитися'),
    # браслет: мало сну минулої ночі і пульс спокою вищий за звичний (норма — медіана за 30 днів, body_norms)
    ('sleep_short', 'body', '😴', lambda f: _sleep_lvl(f),
     ('fatigue', 'headache', 'irritable', 'anxiety'), ('sleep', 'migraine'),
     ('sleep_h',), 'день полегше, без важливих рішень; кава до 14:00, увечері лягти раніше'),
    ('rhr_up', 'body', '❤️', lambda f: _rhr_lvl(f),
     ('fatigue', 'headache', 'dizzy'), ('heart', 'hyper'),
     ('rhr',), 'організм напружений (недосип, стрес, початок застуди) — легше навантаження, більше води й сну'),
    ('retro', 'planets', '🪐',
     lambda f: (1 if f.get('merc_retro') or (f.get('retro_n') or 0) >= 3 else 0,
                'ретроградний Меркурій' if f.get('merc_retro') else f'ретроградні планети ({f.get("retro_n")})'),
     ('fatigue', 'irritable', 'anxiety'), (),
     ('retro_n', 'merc_retro'), 'це астрологія, не наука — показую, бо ви хочете перевірити; записи покажуть, чи є зв\'язок'),
]
LEVEL_UK = {1: 'можливо', 2: 'імовірно', 3: 'дуже імовірно'}

# Шкала для плитки ризику: що міряємо, одиниці, межі шкали і зони (good — норма, warn — помірно, bad — погано).
# Значення — з тих самих факторів, що й ризик. Ризики без числа (Місяць, ретрогради) шкали не мають.
GAUGES = {
    'p_fall': ('Зміна тиску за добу', lambda f: f.get('dp24'), 'гПа', 1, -15, 5,
               [(-15, -8, 'bad'), (-8, -3, 'warn'), (-3, 5, 'good')]),
    'p_rise': ('Зміна тиску за добу', lambda f: f.get('dp24'), 'гПа', 1, -5, 15,
               [(-5, 3, 'good'), (3, 8, 'warn'), (8, 15, 'bad')]),
    'storm': ('Геомагнітний індекс Kp', lambda f: f.get('kp'), '', 1, 0, 9,
              [(0, 4, 'good'), (4, 6, 'warn'), (6, 9, 'bad')]),
    'cold': ('Зміна температури за добу', lambda f: f.get('dt24'), '°C', 0, -15, 6,
             [(-15, -8, 'bad'), (-8, -3, 'warn'), (-3, 6, 'good')]),
    'heat': ('Температура надворі', lambda f: f.get('t_out'), '°C', 0, 10, 40,
             [(10, 27, 'good'), (27, 32, 'warn'), (32, 40, 'bad')]),
    'damp': ('Вологість надворі', lambda f: f.get('h_out'), '%', 0, 30, 100,
             [(30, 80, 'good'), (80, 90, 'warn'), (90, 100, 'bad')]),
    'dry': ('Вологість у кімнаті', lambda f: f.get('h_in'), '%', 0, 10, 75,
            [(10, 25, 'bad'), (25, 40, 'warn'), (40, 60, 'good'), (60, 75, 'warn')]),
    'stuffy': ('CO₂ у кімнаті', lambda f: f.get('co2'), 'ppm', 0, 400, 2500,
               [(400, 1000, 'good'), (1000, 1500, 'warn'), (1500, 2500, 'bad')]),
    'voc': ('Леткі речовини (VOC)', lambda f: f.get('voc'), '', 0, 0, 500,
            [(0, 150, 'good'), (150, 250, 'warn'), (250, 500, 'bad')]),
    'iaq': ('Якість повітря з мітки (оцінка)', lambda f: f.get('iaq'), '', 0, 0, 500,
            [(0, 100, 'good'), (100, 150, 'warn'), (150, 500, 'bad')]),
    'dust': ('Пил PM2.5', lambda f: _mx(f.get('pm25_in'), f.get('pm25_out')), 'мкг/м³', 0, 0, 100,
             [(0, 15, 'good'), (15, 35, 'warn'), (35, 100, 'bad')]),
    'sleep_short': ('Сон минулої ночі', lambda f: f.get('sleep_h'), 'год', 1, 3, 10,
                    [(3, 6, 'bad'), (6, 7, 'warn'), (7, 10, 'good')]),
    'pollen': ('Пилок', lambda f: _mx(f.get('pollen_tree'), f.get('pollen_grass'), f.get('pollen_weed')), 'зерен/м³', 0,
               0, 300, [(0, 30, 'good'), (30, 100, 'warn'), (100, 300, 'bad')]),
}


def gauge(key, f):
    """Шкала для ризику key за факторами f: {label, value, unit, min, max, zones, norm, zone, dev}.
    dev — словами, наскільки значення поза нормою («нижче норми на 12 %»)."""
    g = GAUGES.get(key)
    if not g:
        return None
    label, fn, unit, nd, lo, hi, zones = g
    try:
        v = fn(f)
    except (TypeError, ValueError):
        v = None
    if v is None:
        return None
    good = [(a, b) for a, b, z in zones if z == 'good']
    n_lo, n_hi = min(a for a, _ in good), max(b for _, b in good)
    zone = next((z for a, b, z in zones if a <= v <= b), 'bad' if v < lo or v > hi else 'good')
    u = f' {unit}' if unit else ''
    if v < n_lo:
        dev = f'нижче норми на {_fmt(n_lo - v, nd)}{u}'
    elif v > n_hi:
        dev = f'вище норми на {_fmt(v - n_hi, nd)}{u}'
    else:
        dev = 'у межах норми'
    sg = key in ('p_fall', 'p_rise', 'cold')
    return {'label': label, 'value': round(v, nd if nd else 0), 'text': _fmt(v, nd, unit, sg), 'unit': unit,
            'min': lo, 'max': hi, 'zones': [[a, b, z] for a, b, z in zones], 'norm': [n_lo, n_hi],
            'norm_text': f'норма {_fmt(n_lo, 0, "", sg)}…{_fmt(n_hi, 0, "", sg)}{u}', 'zone': zone, 'dev': dev}

# Що загалом буває причиною симптому — коли зараз жодна умова не «горить», підкажемо, на що звернути увагу.
SYM_HINTS = {
    'headache': 'перепад тиску, задуха (CO₂), недосип, мало води, екран',
    'pressure': 'перепад атмосферного тиску, спека, магнітна буря, кава, стрес',
    'joints': 'похолодання, сирість, перепад тиску',
    'sleep': 'задуха й тепло в спальні, сухе повітря, пізня кава чи екран, повня',
    'fatigue': 'задуха (CO₂), спека, недосип, перепад тиску',
    'anxiety': 'стрес, кава, недосип, магнітна буря',
    'dizzy': 'спека, перепад тиску, мало води',
    'irritable': 'недосип, задуха, стрес',
    'runny': 'пилок, пил, сухе повітря, застуда',
    'eyes': 'сухе повітря, пилок, пил, леткі речовини (VOC), довго за екраном',
    'breath': 'пил, пилок, леткі речовини, сухе повітря',
}


RISK_NAME = {'p_fall': 'Падіння тиску', 'p_rise': 'Різке зростання тиску', 'storm': 'Магнітні бурі',
             'moon': 'Повня і молодик', 'cold': 'Різке похолодання', 'heat': 'Спека', 'damp': 'Сирість і холод',
             'dry': 'Сухе повітря в кімнаті', 'stuffy': 'Задуха (CO₂)', 'voc': 'Леткі речовини (VOC)',
             'iaq': 'Несвіже повітря (мітка)',
             'dust': 'Пил', 'pollen': 'Пилок', 'retro': 'Ретроградні планети',
             'sleep_short': 'Мало сну', 'rhr_up': 'Пульс спокою вищий за звичний'}
SENS_MIN = 6        # стільки записів «під час» і «без» потрібно, щоб щось казати
SENS_NO_N = 10      # «не впливає» — лише коли записів під час умови вже достатньо


def _fisher_greater(a, n1, k, n):
    """Однобічний точний тест Фішера: P(X ≥ a), X — скільки «поганих» серед n1 записів під час умови,
    якщо всього n записів і k з них погані (гіпергеометричний розподіл)."""
    from math import comb
    tot = comb(n, n1)
    if not tot:
        return 1.0
    return min(1.0, sum(comb(k, x) * comb(n - k, n1 - x) for x in range(a, min(k, n1) + 1)) / tot)


def sensitivity(entries, beliefs=None, track_off=None):
    """Чутливість людини до кожної умови з довідника RISKS — з її власних записів.
    Під час умови (буря, падіння тиску, сухе повітря…) — як часто погано або є «її» симптоми, порівняно з
    іншими днями. sens = на скільки частіше, ніж зазвичай (0–100 %). verdict: yes — впливає (значущо),
    no — не впливає (записів достатньо, різниці немає), maybe — схоже, але ще не точно, unknown — мало даних."""
    off = set(track_off or ())
    rows = [e for e in entries if e.get('factors')]
    out = []
    for key, group, emo, fn, syms, _c, facts, _tip in RISKS:
        if group in off or (group == 'planets' and 'retro' not in (beliefs or ())):
            continue
        ex, rest = [], []
        for e in rows:
            try:
                lvl = fn(e['factors'])[0]
            except (TypeError, ValueError, KeyError):
                continue
            if not any(e['factors'].get(x) is not None for x in facts):
                continue
            bad = (any(e.get(k) is not None and e[k] <= 2 for k in ('well', 'mood'))
                   or bool(set(e.get('tags') or ()) & set(syms)))
            (ex if lvl else rest).append(bad)
        n1, n0 = len(ex), len(rest)
        if group == 'body' and not n1 + n0:
            continue        # браслета немає — не показуємо «мало даних»
        p1 = sum(ex) / n1 if n1 else None
        p0 = sum(rest) / n0 if n0 else None
        item = {'key': key, 'name': RISK_NAME.get(key, key), 'emoji': emo, 'n_in': n1, 'n_out': n0,
                'need': SENS_MIN, 'p_in': None if p1 is None else round(p1 * 100),
                'p_out': None if p0 is None else round(p0 * 100), 'sens': None, 'verdict': 'unknown',
                'symptoms': list(syms)}
        if n1 < SENS_MIN or n0 < SENS_MIN:
            item['text'] = f'Ще мало даних: записів під час цього {n1} з {SENS_MIN} — стежимо й спитаємо, коли буде.'
            out.append(item)
            continue
        sens = max(0.0, (p1 - p0) / (1 - p0)) if p0 < 1 else 0.0
        p = _fisher_greater(sum(ex), n1, sum(ex) + sum(rest), n1 + n0)
        item['sens'] = round(sens * 100)
        item['p'] = round(p, 3)
        if p <= 0.1 and sens >= 0.2:
            item['verdict'] = 'yes'
        elif n1 >= SENS_NO_N and p1 - p0 <= 0.05:
            item['verdict'] = 'no'
        else:
            item['verdict'] = 'maybe'
        word = ('майже завжди' if sens >= 0.7 else 'часто' if sens >= 0.4 else 'іноді' if sens >= 0.2 else 'майже не')
        item['text'] = {
            'yes': f'Впливає: {word} відчуваєте (погано в {item["p_in"]} % таких випадків, зазвичай {item["p_out"]} %).',
            'no': f'Схоже, не впливає: погано в {item["p_in"]} % таких випадків, як і зазвичай ({item["p_out"]} %). '
                  f'Прибрано з прогнозу.',
            'maybe': f'Поки не ясно: погано в {item["p_in"]} % таких випадків, зазвичай {item["p_out"]} % — '
                     f'стежимо далі.',
        }[item['verdict']]
        out.append(item)
    order = {'yes': 0, 'maybe': 1, 'no': 2, 'unknown': 3}
    out.sort(key=lambda x: (order[x['verdict']], -(x['sens'] or 0), -x['n_in']))
    return out


def maybe_causes(e, prof=None):
    """Людина відмітила симптом — що з того, що ми бачимо зараз, могло його спричинити.
    Наприклад «сверблять очі» + вологість у кімнаті 28% → «можливо, сухе повітря».
    Не діагноз: підказка, а чи це справді так — покажуть записи (вкладка «Результати»)."""
    f = e.get('factors') or {}
    prof = prof or {}
    off = set(effective_off(prof))
    out = []
    for sym in e.get('tags') or ():
        if sym not in SYM_NAME:
            continue
        causes = []
        for key, group, emo, fn, syms, _c, _f, tip in RISKS:
            if sym not in syms or group in off:
                continue
            if group == 'planets' and 'retro' not in (prof.get('beliefs') or ()):
                continue
            try:
                lvl, what = fn(f)
            except (TypeError, ValueError):
                continue
            if lvl:
                causes.append({'key': key, 'emoji': emo, 'level': lvl, 'what': what, 'tip': tip})
        causes.sort(key=lambda c: -c['level'])
        out.append({'sym': sym, 'name': SYM_NAME[sym], 'causes': causes[:3],
                    'hint': '' if causes else 'Часто буває через: ' + SYM_HINTS.get(sym, '') + '.'})
    return out


def outlook(prof, f, ins=None):
    """Прогноз на сьогодні: які ризики зараз, для кого, і що варто відмітити.
    Загальні правила + персонально: стан з анкети (+1) і підтвердження в записах людини (+1)."""
    prof = prof or {}
    if mode_of(prof) == 'off':
        ins = None          # нічого не відстежуємо — лише загальні поради
        prof = {k: v for k, v in prof.items() if k in ('track_off', 'track_on', 'beliefs')}
    off = set(effective_off(prof))
    conds = set(prof.get('conditions') or ())
    found = [x for x in (ins or {}).get('findings') or () if x.get('strength') in ('strong', 'medium')]
    sens = {x['key']: x for x in (ins or {}).get('sens') or ()}
    risks, weight = [], {}
    for key, group, emo, fn, syms, rconds, facts, tip in RISKS:
        if group in off:
            continue
        lvl, what = fn(f)
        if not lvl:
            continue
        sv = sens.get(key) or {}
        if sv.get('verdict') == 'no':   # записи показали, що на цю людину не впливає — не лякаємо
            continue
        mine = sorted(conds & set(rconds))
        proof = [x for x in found if fnd_matches(key, x)]
        if sv.get('verdict') == 'yes':
            proof = proof or [sv]
        lvl = min(3, lvl + (1 if mine else 0) + (1 if proof else 0))
        # ретрогради — лише тим, хто сам хоче це перевірити (здогадка «ретроградні планети») або це підтвердили записи
        if group == 'planets' and 'retro' not in (prof.get('beliefs') or ()) and not proof:
            continue
        # алергенні ризики без алергії/астми — лише як довідка
        if group == 'allergy' and not conds & {'allergy', 'asthma'} and not proof:
            lvl = 1
        names = [SYM_NAME[x].lower() for x in syms if x in SYM_NAME][:4]
        text = f'{what[0].upper() + what[1:]}: {LEVEL_UK[lvl]} ' + ', '.join(names)
        risks.append({'key': key, 'emoji': emo, 'level': lvl, 'what': what, 'symptoms': list(syms),
                      'text': text, 'tip': tip,
                      'personal': bool(mine or proof), 'sens': sv.get('sens'), 'gauge': gauge(key, f),
                      'why': ('у ваших записах це підтверджується' if proof else
                              'з урахуванням вашої анкети' if mine else 'загальне спостереження')})
        for x in syms:
            weight[x] = weight.get(x, 0) + lvl
    # комбінації: кілька умов б'ють по тому самому — вище ризик
    combo = [x for x, w in weight.items() if sum(1 for r in risks if x in r['symptoms']) >= 2]
    risks.sort(key=lambda r: (-r['level'], not r['personal']))
    watch = sorted(weight, key=lambda x: -weight[x])[:3]
    if risks:
        head = ', '.join(r['what'] for r in risks[:3])
        # без «варто прислухатися: головний біль…» — підсумок іде і в ранкові сповіщення; симптоми видно на картці
        summary = f'Сьогодні {head}. 💡 {risks[0]["tip"][0].upper() + risks[0]["tip"][1:]}.'
    else:
        summary = 'Сьогодні нічого особливого: погода, тиск і повітря спокійні.'
    # довідка для того, що людина відстежує (сон, головний біль, тиск…): що зараз теоретично може це порушити
    focus = []
    for sym in sorted(focus_of(prof), key=lambda k: list(SYM_NAME).index(k) if k in SYM_NAME else 99):
        if sym not in SYM_NAME:
            continue
        cs = [r['what'] for r in risks if sym in r['symptoms']]
        focus.append({'sym': sym, 'name': SYM_NAME[sym], 'causes': cs[:3],
                      'hint': '' if cs else 'зараз нічого особливого; загалом буває через: ' + SYM_HINTS.get(sym, '')})
    return {'risks': risks, 'watch': watch, 'combo': combo, 'summary': summary, 'focus': focus,
            'mode': mode_of(prof)}
