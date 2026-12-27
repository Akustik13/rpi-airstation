"""Тема для гостей: пергамент, картини на біблійні сюжети й вірші (setting guest_mode).

Лише малювання й вибір вірша. Станція передає вже готові дані (ctx), тож модуль не знає
про датчики, БД чи налаштування. Тло з картинами — готові зображення в guest/.
Джерела картин, перекладу й шрифтів: guest/CREDITS.md.
"""
import os

import pygame

DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'guest')
PAGES = ('nativity', 'jesus', 'verse')

INK, RED = (58, 36, 18), (141, 31, 22)
CREAM, GOLD = (255, 243, 208), (184, 134, 47)
LEVELS = ((74, 128, 58), (201, 146, 28), (168, 42, 28))        # добре / увага / погано

# Переклад: Новий Завіт і Книга Псалмів, Biblica® Open New Ukrainian Translation, © 2022 Biblica, Inc.,
# CC BY-SA 4.0. У дужках — номер псалма в перекладах, що йдуть за єврейською нумерацією.
JESUS = (
    ('Я – світло світу. Хто слідує за Мною, той не ходитиме в темряві, але матиме світло життя.', 'Івана 8:12'),
    ('Я залишаю вам мир. Мир мій даю вам. Я даю вам не так, як дає світ.', 'Івана 14:27'),
    ('Бо так полюбив Бог світ, що віддав Свого Єдинородного Сина, щоб кожний, хто вірує в Нього, '
     'не загинув, але мав життя вічне.', 'Івана 3:16'),
    ('Прийдіть до Мене всі втомлені та обтяжені, і Я заспокою вас.', 'Матвія 11:28'),
)
NATIVITY = ('Слава Богу на небесах, а на землі мир людям, в яких перебуває Його добра воля!', 'Луки 2:14')
WISDOM = (
    ('Нині ж залишаються ці три: віра, надія та любов. Але найбільшою з них є любов.', '1 Коринфян 13:13'),
    ('Навчи нас так лічити дні наші, щоб ми набули мудре серце.', 'Псалом 89 (90):12'),
    ('Ми дивимося не на видиме, а на невидиме, бо видиме минає, а невидиме вічне.', '2 Коринфян 4:18'),
    ('Як же добре і як приємно жити братам разом!', 'Псалом 132 (133):1'),
    ('Бо де скарб твій, там буде й твоє серце.', 'Матвія 6:21'),
    ('Світло світить у темряві, і темрява не здолала його.', 'Івана 1:5'),
    ('Віра – це впевненість у тому, на що ми сподіваємось, і переконливий доказ того, чого ми не бачимо.', 'Євреїв 11:1'),
    ('Любов терпляча, любов лагідна, вона не заздрить, не вихваляється, не зазнається.', '1 Коринфян 13:4'),
)
_EARTH = ('Господеві належить земля і все, що її наповнює, всесвіт і все, що живе в ньому.', 'Псалом 23 (24):1')
_WORKS = ('Які численні діяння Твої, Господи! Усе Ти мудро створив; земля наповнена створіннями Твоїми.',
          'Псалом 103 (104):24')
_LAMP = ('Слово Твоє – світильник для ноги моєї і світло для стежки моєї.', 'Псалом 118 (119):105')
VERSES = {
    'clear': (('Небеса проголошують славу Божу, і про діяння рук Його сповіщає небесна твердь.', 'Псалом 18 (19):2'),
              ('Цей день створив Господь: веселімося й радіймо сьогодні!', 'Псалом 117 (118):24')),
    'cloud': (_EARTH, _WORKS),
    'rain': (('Він небеса вкриває хмарами, готуючи дощ для землі', 'Псалом 146 (147):8'),
             ('Ти зволожуєш її ріллю, рівняєш її борозни, розм’якшуєш рясними дощами, благословляєш її збіжжя.',
              'Псалом 64 (65):11')),
    'snow': (('Він дає сніг, немов вовну, розпорошує паморозь, наче попіл', 'Псалом 147:5 (16)'),),
    'storm': (('Він робить хмари Своєю колісницею, крокує на крилах вітру.', 'Псалом 103 (104):3'),
              ('Бог – пристановище наше й міць, допомога в скорботах, що завжди знаходиться поруч.', 'Псалом 45 (46):2')),
    'fog': (_LAMP,),
    'night': (_LAMP, ('Хваліть Його, сонце і місяць, прославляйте Його, усі ясні зорі.', 'Псалом 148:3')),
}
# краєвиди екрана «verse» під погоду за вікном; де їх кілька — змінюються з кожним колом екранів
LANDSCAPES = {'clear': ('clear', 'cloud'), 'cloud': ('cloud', 'clear'), 'fog': ('cloud', 'clear'),
              'snow': ('clear', 'cloud'), 'rain': ('rain',), 'storm': ('rain',), 'night': ('night',)}
SKY = {'clear': 'ясно', 'partly': 'мінливо', 'cloud': 'хмарно', 'fog': 'туман', 'rain': 'дощ', 'snow': 'сніг',
       'storm': 'гроза'}
GREY = (128, 108, 84)

_fonts, _images = {}, {}


def available():
    return os.path.isfile(os.path.join(DIR, 'nativity.jpg'))


def verse_kind(weather, day):
    """weather — вид погоди станції (clear/partly/cloud/fog/rain/snow/storm)."""
    if weather in ('rain', 'snow', 'storm', 'fog'):
        return weather
    if not day:
        return 'night'
    return 'clear' if weather in ('clear', 'partly') else 'cloud'


def verse_for(page, kind, slot):
    """Вірш для екрана; slot росте кожні 10 хвилин. На «verse» по черзі: до погоди і філософський."""
    if page == 'jesus':
        return JESUS[slot % len(JESUS)]
    group = WISDOM if slot % 2 else VERSES[kind]
    return group[slot // 2 % len(group)]


def _font(size, title=False):
    key = (size, title)
    if key not in _fonts:
        _fonts[key] = pygame.font.Font(os.path.join(DIR, 'title.ttf' if title else 'text.ttf'), size)
    return _fonts[key]


def _image(name):
    if name not in _images:
        if len(_images) > 5:
            _images.clear()
        img = pygame.image.load(os.path.join(DIR, name))
        _images[name] = img.convert_alpha() if name.endswith('.png') else img.convert()
    return _images[name]


def _text(surf, s, size, col, pos, anchor='topleft', title=False, shadow=False):
    f = _font(size, title)
    img = f.render(s, True, col)
    r = img.get_rect(**{anchor: pos})
    if shadow:
        surf.blit(f.render(s, True, (20, 10, 2)), r.move(2, 2))
    surf.blit(img, r)
    return r


def _layout(text, size, width, cap, cap_gap):
    """Рядки [(x, текст)]; перші рядки обтікають буквицю. Повертає (рядки, висота рядка)."""
    f = _font(size)
    lh = int(size * 1.06)
    rows, cur = [], ''
    indent = lambda n: cap + cap_gap if n * lh < cap - lh * 0.3 else 0
    for w in text.split():
        t = (cur + ' ' + w).strip()
        if cur and f.size(t)[0] > width - indent(len(rows)):
            rows.append((indent(len(rows)), cur))
            cur = w
        else:
            cur = t
    rows.append((indent(len(rows)), cur))
    return rows, lh


def _verse(surf, verse, rect, sizes, cap):
    """Вірш із мальованою буквицею: найбільший розмір, за якого він уміщається разом із посиланням."""
    text, ref = verse
    rect = pygame.Rect(rect)
    body = text[1:].lstrip()
    for size in sizes:
        rows, lh = _layout(body, size, rect.w, cap, 18)
        if max(cap, len(rows) * lh) + 44 <= rect.h:
            break
    surf.blit(pygame.transform.smoothscale(_image('initial.png'), (cap, cap)), rect.topleft)
    c = (rect.x + cap // 2, rect.y + cap // 2)
    _text(surf, text[0], int(cap * 0.68), (243, 217, 140), c, 'center', title=True)
    for i, (dx, row) in enumerate(rows):
        _text(surf, row, size, INK, (rect.x + dx, rect.y + i * lh - 4))
    _text(surf, ref, 34, RED, rect.bottomright, 'bottomright')


def _scale(surf, x, y, w, score):
    """Шкала повітря: три зони й позначка. score 0…3 (0–1 добре, 1–2 увага, 2–3 погано) або None."""
    h = 16
    for i, col in enumerate(LEVELS):
        a, b = x + w * i // 3, x + w * (i + 1) // 3
        pygame.draw.rect(surf, col, (a, y, b - a, h), border_top_left_radius=8 if i == 0 else 0,
                         border_bottom_left_radius=8 if i == 0 else 0, border_top_right_radius=8 if i == 2 else 0,
                         border_bottom_right_radius=8 if i == 2 else 0)
    pygame.draw.rect(surf, INK, (x - 1, y - 1, w + 2, h + 2), 2, border_radius=9)
    if score is not None:
        cx = int(x + w * max(0.03, min(0.97, score / 3)))
        pygame.draw.circle(surf, INK, (cx, y + h // 2), 15)
        pygame.draw.circle(surf, CREAM, (cx, y + h // 2), 11)
        pygame.draw.circle(surf, LEVELS[min(2, int(score))], (cx, y + h // 2), 7)


def _fit(s, sizes, width):
    """Найбільший розмір, за якого рядок уміщається, або найменший."""
    return next((n for n in sizes if _font(n).size(s)[0] <= width), sizes[-1])


def _cell(surf, cell, x, w):
    """Назва місця, велика температура й дрібніше — вологість або стан неба."""
    name, value, extra, live = cell
    _text(surf, name, _fit(name, (30, 27, 24, 21), w), RED if live else GREY, (x, 611), 'midleft')
    r = _text(surf, value, 66, INK if live else GREY, (x, 659), 'midleft')
    if extra:
        room = x + w - r.right - 10
        _text(surf, extra, _fit(extra, (36, 32, 28, 24), room), INK if live else GREY, (r.right + 10, 667), 'midleft')


def _divider(surf, x):
    pygame.draw.line(surf, GOLD, (x, 604), (x, 682), 2)


def _air(surf, ctx, x, y, size, stacked=False):
    """Оцінка повітря й порада: в один рядок, а якщо не вміщається — порада нижче (stacked) або коротша."""
    score, adv = ctx['air_score'], ctx['air_advice']
    col = INK if score is None else tuple(int(c * 0.68) for c in LEVELS[min(2, int(score))])
    room = 1214 - x - _font(size).size(ctx['air_head'])[0] - 18
    if stacked and _font(36).size(adv)[0] > room:
        _text(surf, ctx['air_head'], size, col, (x, y - 20), 'midleft')
        _text(surf, adv, _fit(adv, (36, 34, 32, 30), 1214 - x), INK, (x, y + 26), 'midleft')
        return
    if _font(32).size(adv)[0] > room:         # здалеку має читатися: лишаємо головну пораду
        adv = adv.split(',')[0] + '.'
    r = _text(surf, ctx['air_head'], size, col, (x, y), 'midleft')
    _text(surf, adv, _fit(adv, (36, 32, 28), room), INK, (r.right + 18, y + 3), 'midleft')


def _summary(surf, ctx):
    """Низ «Різдва» й «Ісуса»: погода, вдома, оцінка повітря — щоб не відволікати від картини."""
    x = 70
    for cell in [c for c in (ctx['outdoor'], ctx['home']) if c]:
        _cell(surf, cell, x, 262)
        _divider(surf, x + 280)
        x += 300
    _air(surf, ctx, x + 14 if x > 70 else x, 642, 50, stacked=True)


def _rooms(surf, ctx):
    """Низ пейзажу: лише температури кімнат (понад три — сторінками по 8 с) і шкала повітря."""
    rooms = ([ctx['home']] if ctx['home'] else []) + ctx['rooms']
    pages = max(1, -(-len(rooms) // 3))
    page = ctx['room_page'] % pages
    for i, (name, value, _extra, live) in enumerate(rooms[page * 3:page * 3 + 3]):
        _cell(surf, (name, value, '', live), 70 + i * 205, 175)
        _divider(surf, 70 + i * 205 + 188)
    for k in range(pages if pages > 1 else 0):
        pygame.draw.circle(surf, INK if k == page else GOLD, (682, 643 + int((k - (pages - 1) / 2) * 20)), 5)
    _air(surf, ctx, 702, 620, 46)
    _scale(surf, 704, 658, 506, ctx['air_score'])


def draw(surf, page, ctx):
    """ctx: time, date, slot, loop (номер кола екранів), weather, day, air_score, air_head, air_advice, room_page;
    outdoor, home і список rooms — клітинки (назва, температура, доповнення, чи є зв'язок) або None."""
    kind = verse_kind(ctx['weather'], ctx['day'])
    if page == 'nativity':
        surf.blit(_image('nativity.jpg'), (0, 0))
        _text(surf, ctx['time'], 112, INK, (1214, 40), 'topright')
        _text(surf, ctx['date'], 34, INK, (1214, 158), 'topright')
        _text(surf, 'Христос народився!', 53, RED, (888, 258), 'center', title=True)
        _verse(surf, NATIVITY, (566, 330, 648, 240), (43,), 118)
        _summary(surf, ctx)
    elif page == 'jesus':
        surf.blit(_image('jesus.jpg'), (0, 0))
        _text(surf, ctx['time'], 112, INK, (62, 40))
        _text(surf, ctx['date'], 34, INK, (66, 158))
        _verse(surf, verse_for(page, kind, ctx['slot']), (62, 220, 476, 354), (48, 44, 40, 36, 32), 112)
        _summary(surf, ctx)
    else:
        views = LANDSCAPES[kind]
        surf.blit(_image(f"verse_{views[ctx['loop'] % len(views)]}.jpg"), (0, 0))
        _text(surf, ctx['time'], 124, CREAM, (84, 334), 'bottomleft', shadow=True)
        _text(surf, ctx['date'], 36, CREAM, (86, 74), shadow=True)
        if ctx['outdoor']:                    # наша погода — на самому пейзажі
            _name, temp, sky, _live = ctx['outdoor']
            r = _text(surf, sky, 52, CREAM, (1198, 306), 'bottomright', shadow=True)
            _text(surf, temp, 130, CREAM, (r.left - 18, 332), 'bottomright', shadow=True)
        _verse(surf, verse_for(page, kind, ctx['slot']), (70, 352, 1140, 226), (70, 64, 58, 54, 50, 46), 126)
        _rooms(surf, ctx)
