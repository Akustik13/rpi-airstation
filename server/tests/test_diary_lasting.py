import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', 'hub'))
import air_report  # noqa: E402
import diary as dm  # noqa: E402


def test_dry_told_once_a_week_unless_worse_or_back():
    t = dm.lasting_mark({}, 'dry', 1, '2026-12-20', True)
    assert dm.lasting_fresh(t, 'dry', 1, '2026-12-20')          # той самий день — можна
    for d in ('2026-12-21', '2026-12-22', '2026-12-23'):
        assert not dm.lasting_fresh(t, 'dry', 1, d)
        t = dm.lasting_mark(t, 'dry', 1, d, False)
    assert dm.lasting_fresh(t, 'dry', 2, '2026-12-24')          # стало гірше
    t2 = dm.lasting_mark(t, 'dry', 1, '2026-12-24', False)
    assert dm.lasting_fresh(t2, 'dry', 1, '2026-12-27')         # тиждень минув
    assert dm.lasting_fresh(t, 'dry', 1, '2026-12-26')          # не бачили 2 дні — повернулось
    assert dm.lasting_fresh({}, 'p_fall', 2, '2026-12-21')      # не тривала умова — як і раніше


def test_morning_push_hushes_dry_without_saying_fresh():
    night = {'place': 'Спальня', 'bad': ['dry'], 'warn': [], 'items': [{'key': 'h'}]}
    body = {'items': [], 'text': ''}
    tip = {'emoji': '🏜️', 'title': 'На цю ніч', 'text': 'Зволожувач.', 'why': 'night', 'key': 'dry'}
    loud = air_report.morning_push(night, {}, body, tip, None)
    assert any('сухо' in x['text'] for x in loud['lines'])
    calm = air_report.morning_push(night, {}, body, tip, None, quiet={'dry'})
    txt = ' '.join(x['text'] for x in calm['lines']) + calm['title']
    assert 'як завжди сухувато' in txt and 'свіжо' not in txt and 'Зволожувач' not in txt and 'дуже' not in txt


def test_risk_nudge_is_calm():
    prof = {'mode': 'active', 'smart': True}
    f = {'dp24': -9.0}
    n = dm.nudge(prof, f, [], None, now=1_800_000_000)
    if n.get('kind') == 'risk':
        assert 'Може позначитися' not in n['body'] and 'біль' not in n['body']
        assert n['title'] == 'Як почуваєтесь?'


def test_topic_rotates_and_urgent_first():
    f = {'moon_phase': 'waxing', 'moon_sign': 'Лев', 'moon_sign_idx': 4, 'retro': ['mercury']}
    c = air_report.topic_candidates({'t_min': 1, 't_max': 5, 'precip': 0, 'wind': 10}, (2.0, 15), f)
    told, seen = {}, []
    for i in range(4):
        day = air_report.add_days('2026-12-20', i)
        k, _ = air_report.pick_topic(c, told, day)
        seen.append(k)
        told = {**told, k: day, '_day': day, '_kind': k}
    assert len(set(seen)) == 4                                  # щодня інша тема
    rain = air_report.topic_candidates({'t_min': 1, 't_max': 5, 'precip': 4}, None, f)
    assert air_report.pick_topic(rain, told, '2026-12-25')[1].startswith('☂️')
    for _, _, t in c + rain:
        assert 'біль' not in t and 'погано' not in t


def test_drift_vs_usual_home():
    hist = {air_report.add_days('2026-12-10', i): {'co2': 900, 'h': 33} for i in range(10)}
    u = air_report.night_usual(hist, '2026-12-26')
    night = {'bad': [], 'warn': ['co2', 'dry'], 'items': [{'key': 'co2', 'v': 1150}, {'key': 'h', 'v': 31}]}
    d = air_report.night_drift(night, u)
    assert 'co2' in d and 'dry' not in d                        # CO₂ помітно вище звичного, сухість — як завжди
    p = air_report.morning_push({**night, 'place': 'Спальня'}, {}, {'items': [], 'text': ''}, None, None,
                                quiet={'dry'}, drift=d)
    assert 'гірше, ніж зазвичай' in p['lines'][0]['text']
