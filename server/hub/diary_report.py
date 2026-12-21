"""Звіт щоденника самопочуття для лікаря: одна друкована сторінка HTML (у браузері — «Друк → Зберегти як PDF»).

Лише записи людини за період: оцінки, симптоми, ліки з часом, заняття, сон і кроки з браслета,
знайдені закономірності. Календар циклу — тільки якщо людина сама увімкнула (cycle=True).
"""
import html
import time

import diary as D

WORDS = ['', 'дуже погано', 'погано', 'нормально', 'добре', 'чудово']


def _esc(s):
    return html.escape(str(s if s is not None else ''))


def _local(e):
    return time.gmtime(e['ts'] + (e.get('tz') or 0) * 60)


def _day(e):
    return time.strftime('%Y-%m-%d', _local(e))


def _fmt(v, nd=1):
    if v is None:
        return '—'
    return f'{v:.{nd}f}'.replace('.', ',')


def _chart(days, by_day, health):
    """SVG: середнє самопочуття за день (лінія 1..5), тиск (сіра лінія), ліки (◆), симптоми (•)."""
    if not days:
        return ''
    w, h, l, r, t, b = 720, 200, 34, 40, 14, 26
    n = len(days)
    x = (lambda i: l + (w - l - r) * (i / max(1, n - 1)))
    y = (lambda v: t + (h - t - b) * (5 - v) / 4)
    out = [f'<svg viewBox="0 0 {w} {h}" width="100%" class="chart">']
    for v in range(1, 6):
        out.append(f'<line x1="{l}" x2="{w - r}" y1="{y(v):.1f}" y2="{y(v):.1f}" stroke="#ddd"/>'
                   f'<text x="{l - 6}" y="{y(v) + 4:.1f}" text-anchor="end" font-size="10" fill="#888">{v}</text>')
    ps = [(i, by_day[d]['p']) for i, d in enumerate(days) if by_day[d].get('p') is not None]
    if len(ps) >= 2:
        lo, hi = min(p for _, p in ps), max(p for _, p in ps)
        span = max(hi - lo, 1)
        yp = (lambda p: t + (h - t - b) * (hi - p) / span)
        pts = ' '.join(f'{x(i):.1f},{yp(p):.1f}' for i, p in ps)
        out.append(f'<polyline points="{pts}" fill="none" stroke="#9e9e9e" stroke-dasharray="3 3"/>')
        out.append(f'<text x="{w - r + 4}" y="{yp(hi) + 4:.1f}" font-size="10" fill="#888">{hi:.0f}</text>'
                   f'<text x="{w - r + 4}" y="{yp(lo) + 4:.1f}" font-size="10" fill="#888">{lo:.0f} гПа</text>')
    ws = [(i, by_day[d]['well']) for i, d in enumerate(days) if by_day[d].get('well') is not None]
    if ws:
        pts = ' '.join(f'{x(i):.1f},{y(v):.1f}' for i, v in ws)
        out.append(f'<polyline points="{pts}" fill="none" stroke="#2e7d5b" stroke-width="2"/>')
        out += [f'<circle cx="{x(i):.1f}" cy="{y(v):.1f}" r="2.5" fill="#2e7d5b"/>' for i, v in ws]
    for i, d in enumerate(days):
        if by_day[d]['meds']:
            out.append(f'<text x="{x(i):.1f}" y="{h - 12}" text-anchor="middle" font-size="11" fill="#b9770e">◆</text>')
        if by_day[d]['sym']:
            out.append(f'<circle cx="{x(i):.1f}" cy="{h - 4}" r="2.5" fill="#c62828"/>')
    step = max(1, n // 8)
    for i in range(0, n, step):
        out.append(f'<text x="{x(i):.1f}" y="{t - 3}" text-anchor="middle" font-size="9" fill="#888">'
                   f'{days[i][8:]}.{days[i][5:7]}</text>')
    out.append('</svg>')
    out.append('<div class="legend"><span style="color:#2e7d5b">━ самопочуття (1–5, середнє за день)</span> '
               '<span style="color:#9e9e9e">┅ атмосферний тиск</span> <span style="color:#b9770e">◆ ліки</span> '
               '<span style="color:#c62828">● симптоми</span></div>')
    return ''.join(out)


def build(ents, prof, ins, health, person_name, days, now=None):
    now = now or time.time()
    names = D.own_names(prof)
    name_of = (lambda k: names.get(k) or D.SYM_NAME.get(k) or k)
    ents = sorted(ents, key=lambda e: e['ts'])
    dlist = sorted({_day(e) for e in ents})
    by_day = {d: {'well': None, 'p': None, 'meds': [], 'sym': set()} for d in dlist}
    acc = {}
    for e in ents:
        d = _day(e)
        if e.get('well') is not None:
            acc.setdefault(d, []).append(e['well'])
        f = e.get('factors') or {}
        if f.get('p') is not None and by_day[d]['p'] is None:
            by_day[d]['p'] = f['p']
        for t in e.get('tags') or ():
            if t.startswith('m_'):
                by_day[d]['meds'].append(t)
            elif not t.startswith(D.CTX_PREFIX):
                by_day[d]['sym'].add(t)
    for d, v in acc.items():
        by_day[d]['well'] = sum(v) / len(v)

    # підсумок
    def avg(key):
        v = [e[key] for e in ents if e.get(key) is not None]
        return (sum(v) / len(v), len(v)) if v else (None, 0)

    rows_sum = []
    for k, label in (('well', 'Самопочуття'), ('mood', 'Настрій')):
        a, c = avg(k)
        if c:
            rows_sum.append((label, a, c))
    for k, n, e_, w, _ in D.SCORE_ITEMS:
        v = [e['scores'][k] for e in ents if (e.get('scores') or {}).get(k) is not None]
        if v:
            rows_sum.append((f'{e_} {n} (5 — {w[5].lower()})', sum(v) / len(v), len(v)))

    # симптоми: у скільки днів, коли частіше
    sym = {}
    for e in ents:
        for t in e.get('tags') or ():
            if t.startswith(D.CTX_PREFIX):
                continue
            s = sym.setdefault(t, {'days': set(), 'hours': []})
            s['days'].add(_day(e))
            s['hours'].append(_local(e).tm_hour)

    def part(hours):
        parts = {'зранку': 0, 'вдень': 0, 'увечері': 0, 'вночі': 0}
        for hh in hours:
            parts['зранку' if 5 <= hh < 12 else 'вдень' if 12 <= hh < 18 else 'увечері' if 18 <= hh < 23 else 'вночі'] += 1
        top = max(parts.items(), key=lambda kv: kv[1])
        return top[0] if top[1] else ''

    meds = [(e, t) for e in ents for t in e.get('tags') or () if t.startswith('m_')]
    acts = {}
    for e in ents:
        for t in e.get('tags') or ():
            if t.startswith('a_'):
                acts[t] = acts.get(t, 0) + 1

    hs = [health[d] for d in sorted(health or {}) if dlist and dlist[0] <= d <= dlist[-1]]

    def havg(k):
        v = [x[k] for x in hs if x.get(k) is not None]
        return sum(v) / len(v) if v else None

    p = []
    p.append('<!doctype html><html lang="uk"><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
             '<title>Щоденник самопочуття — звіт</title><style>'
             'body{font:14px/1.45 system-ui,"DejaVu Sans",sans-serif;color:#222;max-width:800px;margin:20px auto;padding:0 14px}'
             'h1{font-size:20px;margin:0}h2{font-size:16px;margin:22px 0 6px;border-bottom:1px solid #ccc;padding-bottom:3px}'
             'table{border-collapse:collapse;width:100%;font-size:13px}td,th{border-bottom:1px solid #eee;padding:4px 6px;text-align:left;vertical-align:top}'
             'th{color:#666;font-weight:600}.muted{color:#777;font-size:12px}.legend{font-size:11px;color:#555;display:flex;gap:12px;flex-wrap:wrap}'
             '.btn{position:fixed;right:14px;top:14px;background:#2e7d5b;color:#fff;border:0;border-radius:18px;padding:9px 16px;font-size:14px}'
             '@media print{.btn{display:none}body{margin:0}h2{break-after:avoid}}</style>')
    p.append('<button class="btn" onclick="print()">🖨 Друк / PDF</button>')
    t0, t1 = (dlist[0], dlist[-1]) if dlist else ('—', '—')
    p.append(f'<h1>Щоденник самопочуття — звіт</h1><div class="muted">{_esc(person_name or "")}'
             f'{" · " if person_name else ""}період {t0} — {t1} (останні {days} дн.) · '
             f'записів: {len(ents)}, днів із записами: {len(dlist)} · складено {time.strftime("%d.%m.%Y", time.localtime(now))}</div>')
    p.append('<p class="muted">Записи людина робить сама (оцінки 1–5, де 5 — добре). Зв\'язки з погодою, тиском '
             'тощо — статистика з цих записів, а не діагноз.</p>')

    if rows_sum:
        p.append('<h2>Оцінки за період</h2><table><tr><th>Показник</th><th>Середнє</th><th>Оцінок</th></tr>')
        p += [f'<tr><td>{_esc(lb)}</td><td>{_fmt(a)} <span class="muted">({WORDS[round(a)]})</span></td><td>{c}</td></tr>'
              for lb, a, c in rows_sum]
        p.append('</table>')
    p.append('<h2>По днях</h2>' + _chart(dlist, by_day, health))

    if sym:
        p.append('<h2>Симптоми</h2><table><tr><th>Симптом</th><th>Днів</th><th>Частка днів</th><th>Найчастіше</th></tr>')
        for t, s in sorted(sym.items(), key=lambda kv: -len(kv[1]['days'])):
            p.append(f'<tr><td>{_esc(name_of(t))}</td><td>{len(s["days"])}</td>'
                     f'<td>{round(100 * len(s["days"]) / max(1, len(dlist)))}%</td><td>{part(s["hours"])}</td></tr>')
        p.append('</table>')

    if meds:
        cnt = {}
        for _, t in meds:
            cnt[t] = cnt.get(t, 0) + 1
        p.append('<h2>Ліки</h2><p>' + ' · '.join(f'{_esc(name_of(t))}: {c} раз' for t, c in
                                                     sorted(cnt.items(), key=lambda kv: -kv[1])) + '</p>')
        p.append('<table><tr><th>Коли</th><th>Що</th><th>Самопочуття</th><th>Симптоми того запису</th></tr>')
        for e, t in meds[-60:]:
            st = ', '.join(name_of(x) for x in e.get('tags') or () if not x.startswith(D.CTX_PREFIX))
            p.append(f'<tr><td>{time.strftime("%d.%m %H:%M", _local(e))}</td><td>{_esc(name_of(t))}</td>'
                     f'<td>{WORDS[e["well"]] if e.get("well") else "—"}</td><td>{_esc(st)}</td></tr>')
        p.append('</table>')

    if acts:
        p.append('<h2>Заняття</h2><p>' + ' · '.join(f'{_esc(name_of(t))}: {c}' for t, c in
                                                      sorted(acts.items(), key=lambda kv: -kv[1])) + '</p>')

    if hs:
        p.append(f'<h2>Браслет</h2><p>Сон у середньому {_fmt(havg("sleep_h"))} год · кроків за день '
                 f'{_fmt(havg("steps"), 0)} · пульс спокою {_fmt(havg("rhr"), 0)} уд/хв '
                 f'<span class="muted">({len(hs)} днів даних)</span></p>')

    fs = (ins or {}).get('findings') or []
    p.append('<h2>Знайдені закономірності</h2>')
    if fs:
        p.append('<ul>' + ''.join(f'<li>{_esc(f["text"])} <span class="muted">— {_esc(f.get("strength_text", ""))}</span></li>'
                                 for f in fs[:12]) + '</ul>')
    else:
        need = (ins or {}).get('need_days') or D.MIN_DAYS
        p.append(f'<p class="muted">Поки замало даних: днів спостережень {(ins or {}).get("days", len(dlist))} з {need}.</p>')

    links = ((ins or {}).get('body') or {}).get('links') or []
    if links:
        p.append('<h2>Сон і пульс спокою: з чим пов\'язані</h2><ul>' +
                 ''.join(f'<li>{_esc(x["text"])} <span class="muted">— {_esc(x.get("strength_text", ""))}</span></li>'
                         for x in links[:6]) + '</ul>')

    notes = [e for e in ents if (e.get('note') or '').strip()]
    if notes:
        p.append('<h2>Нотатки</h2><table>')
        p += [f'<tr><td style="white-space:nowrap">{time.strftime("%d.%m %H:%M", _local(e))}</td><td>{_esc(e["note"])}</td></tr>'
              for e in notes[-30:]]
        p.append('</table>')
    p.append('</html>')
    return ''.join(p)
