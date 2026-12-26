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
_PICTURE = {'clear': 'clear', 'rain': 'rain', 'storm': 'rain', 'night': 'night'}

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


def _footer(surf, ctx):
    score = ctx['air_score']
    _text(surf, 'Повітря', 30, RED, (70, 616), 'midleft')
    _scale(surf, 190, 608, 330, score)
    col = INK if score is None else tuple(int(c * 0.68) for c in LEVELS[min(2, int(score))])
    r = _text(surf, ctx['air_head'], 38, col, (550, 614), 'midleft')
    size = next((n for n in (32, 29, 26) if _font(n).size(ctx['air_advice'])[0] <= 1210 - r.right - 18), 23)
    _text(surf, ctx['air_advice'], size, INK, (r.right + 18, 616), 'midleft')
    x = 70
    for name, val in (('Надворі', ctx['outdoor']), ('Удома', ctx['indoor'])):
        if val:
            r = _text(surf, name, 30, RED, (x, 662), 'midleft')
            x = _text(surf, val, 30, INK, (r.right + 10, 662), 'midleft').right + 60


def draw(surf, page, ctx):
    """ctx: time, date, slot, weather, day, outdoor, indoor, air_score, air_head, air_advice."""
    kind = verse_kind(ctx['weather'], ctx['day'])
    name = page if page != 'verse' else 'verse_' + _PICTURE.get(kind, 'cloud')
    surf.blit(_image(name + '.jpg'), (0, 0))
    if page == 'nativity':
        _text(surf, ctx['time'], 112, INK, (1214, 40), 'topright')
        _text(surf, ctx['date'], 34, INK, (1214, 158), 'topright')
        cx = 888
        _text(surf, 'Христос народився!', 53, RED, (cx, 258), 'center', title=True)
        for x0, x1 in ((cx - 170, cx - 28), (cx + 28, cx + 170)):
            pygame.draw.line(surf, GOLD, (x0, 312), (x1, 312), 2)
        pygame.draw.polygon(surf, GOLD, [(cx, 300), (cx + 5, 308), (cx + 14, 312), (cx + 5, 316), (cx, 324),
                                         (cx - 5, 316), (cx - 14, 312), (cx - 5, 308)])
        _verse(surf, NATIVITY, (566, 350, 648, 222), (50, 46, 42, 38), 118)
    elif page == 'jesus':
        _text(surf, ctx['time'], 112, INK, (62, 40))
        _text(surf, ctx['date'], 34, INK, (66, 158))
        _verse(surf, verse_for(page, kind, ctx['slot']), (62, 220, 476, 354), (48, 44, 40, 36, 32), 112)
    else:
        _text(surf, ctx['time'], 112, CREAM, (84, 326), 'bottomleft', shadow=True)
        _text(surf, ctx['date'], 36, CREAM, (1196, 316), 'bottomright', shadow=True)
        _verse(surf, verse_for(page, kind, ctx['slot']), (70, 354, 1140, 224), (70, 64, 58, 52, 46), 126)
    _footer(surf, ctx)
