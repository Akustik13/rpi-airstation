"""python3 -m unittest discover -s server/tests — звіти «повітря навколо мене» (air_report.py)."""
import json
import sqlite3
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'hub'))
import air_report as ar          # noqa: E402
import diary                     # noqa: E402
import whereabouts               # noqa: E402

DEV, HOME, WORK = 'st', (50.4501, 30.5234), (50.41, 30.63)
FOB, BED = 'AA:BB:CC:DD:B4:0C', 'AA:BB:CC:DD:7C:22'
TZ = 120
DAY = '2026-12-21'                          # понеділок
T0 = ar.day_start(DAY, TZ)
H = 3600


def heard(*macs):
    kinds = {FOB: ('carry', 'Брелок', ''), BED: ('room', 'Спальня', 'Спальня')}
    return {m: {'r': -60, 'k': kinds[m][0], 'n': kinds[m][1], 'g': kinds[m][2], 'v': {'temperature': 20.0, 'humidity': 45}}
            for m in macs}


class Base(unittest.TestCase):
    def setUp(self):
        self.c = sqlite3.connect(':memory:')
        self.c.execute('CREATE TABLE samples(dev TEXT, ts INTEGER, key TEXT, v REAL, PRIMARY KEY(dev, key, ts)) WITHOUT ROWID')
        self.d = diary.Diary(self.c)
        self.w = self.d.where = whereabouts.Where(self.c)
        self.r = ar.AirReport(self.c, self.d, self.w)

    def tearDown(self):
        self.c.close()

    def row(self, ts, macs=(), st=0, loc=None, bt=1, person='me'):
        self.c.execute('INSERT OR REPLACE INTO where_log(dev, person, ts, tz, st, lat, lon, acc, heard, sr, bt) '
                       'VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                       (DEV, person, int(ts), TZ, st, *(loc or (None, None)), None, json.dumps(heard(*macs)), 'Вітальня', bt))

    def sample(self, key, t0, t1, v):
        self.c.executemany('INSERT OR REPLACE INTO samples VALUES(?,?,?,?)',
                           [(DEV, t, key, v) for t in range(int(t0), int(t1), 300)])

    def normal_day(self, t0=T0, co2=900):
        """0–8 спальня, 8–9 станція, 9–18 робота з брелоком (дорога й місце), 18–22 станція, далі спальня."""
        for m in range(0, 24 * 60, 15):
            h, ts = m / 60, t0 + m * 60
            if h < 8 or h >= 22:
                self.row(ts, (BED, FOB))
            elif h < 9 or h >= 18:
                self.row(ts, (FOB,), st=1, loc=HOME)
            else:
                self.row(ts, (FOB,), loc=WORK)
        self.sample('co2', t0, t0 + 86400, co2)
        self.sample('humidity', t0, t0 + 86400, 25)
        cell = diary._cell(WORK)
        for h in range(-3, 27):
            self.c.execute('INSERT OR REPLACE INTO aq VALUES(?,?,?,?,?,?,?)', (cell, t0 + h * H, 40, 50, 120, 0, 0))
            self.c.execute('INSERT OR REPLACE INTO wx VALUES(?,?,?,?,?,?,?,?)', (cell, t0 + h * H, -2, 80, 1010 + h / 2, 5, 0, 50))
        for h in range(-3, 27, 3):
            self.c.execute('INSERT OR REPLACE INTO kp VALUES(?,?)', (t0 + h * H, 6 if h == 12 else 2))

    def rep(self, period='day', day=DAY, now=T0 + 30 * H, person='me'):
        return self.r.period(DEV, person, period, day, TZ, HOME, now=now)


class Place(Base):
    def at(self, *a, home=HOME, **k):
        self.row(T0, *a, **k)
        return ar.place(self.w.track(DEV, 'me', T0, T0)[0], {}, home)

    def test_home_tags_and_station(self):
        self.assertEqual(self.at((BED,))['name'], 'Спальня')
        self.assertEqual(self.at((FOB,), st=1)['name'], 'Вітальня')

    def test_only_fob(self):
        self.assertEqual(self.at((FOB,))['at'], 'away')                  # домашнього не чути — не вдома
        self.assertEqual(self.at((FOB,), loc=WORK)['at'], 'away')
        self.assertEqual(self.at((FOB,), loc=HOME)['at'], 'home')        # координати кажуть, що вдома

    def test_nothing_heard(self):
        self.assertEqual(self.at(())['at'], 'away')
        self.assertEqual(self.at((), loc=WORK)['at'], 'away')
        self.assertEqual(self.at((), loc=HOME)['at'], 'home')
        self.assertIsNone(self.at((), bt=0))                             # Bluetooth вимкнено — невідомо
        self.assertIsNone(self.at((), bt=None))                          # старий додаток
        self.assertIsNone(self.at((), bt=None, loc=WORK, home=None))


class Day(Base):
    def test_day(self):
        self.normal_day()
        r = self.rep()
        t = r['total']
        self.assertEqual((t['home'], t['away'], t['min']), (15 * 60, 9 * 60, 1440))
        self.assertEqual(t['places']['Спальня']['min'], 600)
        self.assertEqual(t['places']['Не вдома']['bad'], 540)            # PM2.5 40 з інтернету — погано
        self.assertEqual(t['net'], 540)
        self.assertEqual(t['m']['co2']['warn'], 300)                     # лише біля станції
        self.assertEqual(t['in']['co2'], {'Вітальня': 300})
        self.assertEqual(t['storm']['bad'], 180)
        self.assertEqual(t['pollen']['bad'], 540)
        self.assertEqual(sum(t['climate'].values()), 1440)
        self.assertEqual((len(r['line']['air']), len(r['line']['at'])), (144, 144))
        self.assertTrue(r['ok'])
        self.assertIn('15 год удома, 9 год не вдома', r['where'])

    def test_future_not_counted(self):
        self.normal_day()
        r = self.rep(now=T0 + 10 * H)
        self.assertEqual(r['total']['min'], 600)
        self.assertEqual(r['total']['home'] + r['total']['away'], 600)

    def test_gaps(self):
        self.row(T0 + 1 * H, (BED,))
        self.row(T0 + 7 * H, (BED,))           # телефон спав 6 год уночі — людина там само
        self.row(T0 + 12 * H, (BED,))          # удень 5 год без зв'язку — не домислюємо
        t = self.rep()['total']
        self.assertEqual(t['home'], 7 * 60 + 60)
        self.assertEqual(t['away'], 0)

    def test_one_missed_scan_is_not_leaving(self):
        for m in range(0, 180, 15):
            self.row(T0 + m * 60, () if m == 60 else (BED,))
        self.assertEqual(self.rep()['total']['away'], 0)
        self.c.execute('DELETE FROM air_day')
        self.row(T0 + 75 * 60, ())                                       # двічі поспіль — таки вийшли
        self.assertGreater(self.rep()['total']['away'], 0)

    def test_empty_and_private(self):
        self.normal_day()
        r = self.rep(person='other')
        self.assertIsNone(r['total'])
        self.assertFalse(r['ok'])
        self.assertIsNone(r['first'])


class Stored(Base):
    def test_survives_track_pruning(self):
        self.normal_day()
        a = self.rep()['total']
        self.c.execute('DELETE FROM where_log')
        for now in (T0 + 40 * 86400, T0 + 300 * 86400):
            self.assertEqual(self.rep(now=now)['total']['home'], a['home'])
        self.r.forget(DEV, 'me')
        self.assertIsNone(self.rep()['total'])

    def test_late_rows_recount(self):
        self.normal_day()
        now = T0 + 40 * H
        self.rep(now=now)
        self.c.execute('DELETE FROM where_log WHERE ts>=?', (T0 + 22 * H,))
        self.assertEqual(self.rep(now=now)['total']['places']['Спальня']['min'], 470)   # ніч до 7:50, вечір відпав


class Periods(Base):
    def test_bounds(self):
        self.assertEqual(ar.period_days('week', '2026-12-24'), ('2026-12-21', '2026-12-27'))
        self.assertEqual(ar.period_days('month', '2028-02-10'), ('2028-02-01', '2028-02-29'))
        self.assertEqual(ar.period_days('year', '2026-12-24'), ('2026-01-01', '2026-12-31'))

    def test_week_month_year_agree(self):
        for i in range(3):
            self.normal_day(T0 + i * 86400, co2=(900, 700, 1500)[i])
        now = T0 + 3 * 86400 + 7 * H
        w, m, y = (self.rep(p, now=now) for p in ('week', 'month', 'year'))
        self.assertEqual((len(w['bars']), len(m['bars']), len(y['bars'])), (7, 31, 12))
        for r in (w, m, y):
            self.assertEqual(r['days'], 3)
            self.assertEqual(r['total']['home'], 3 * 900)
            self.assertEqual(sum(b['home'] for b in r['bars']), 2700)
            self.assertEqual(r['total']['storm_days'], 3)
        self.assertIn('у середньому за день', w['where'])
        d = self.rep(day='2026-12-22', now=now)
        self.assertGreater(d['prev']['diff'], 0)                         # CO₂ 700 проти 900 напередодні
        self.assertIn('ніж попереднього дня', d['head'])


class Morning(Base):
    def test_night(self):
        self.normal_day()
        self.sample('x7c22_co2', T0 - 2 * H, T0 + 8 * H, 1600)
        n = ar.night_of(self.r.slots(DEV, 'me', T0 - 2 * H, T0 + 7 * H, TZ, HOME, now=T0 + 8 * H), TZ)
        self.assertEqual((n['place'], n['bad']), ('Спальня', ['co2']))
        self.assertIn('задушливо', n['text'])
        tip = ar.day_tip({'risks': []}, n, [], DAY)
        self.assertEqual(tip['why'], 'night')

    def test_guess_once(self):
        links = {'links': [{'target': 'sleep_h', 'factor': 'co2', 'strength': 'medium', 'p': 0.01, 'n': 20, 'text': 'А'},
                           {'target': 'rhr', 'factor': 'kp', 'strength': 'weak', 'p': 0.05, 'n': 20, 'text': 'Б'}]}
        told, seen = {}, []
        for i in range(4):
            day = ar.add_days(DAY, i)
            a, b = ar.guess(None, links, told, day), None
            if a:
                told[a[0]] = day
                b = ar.guess(None, links, told, day)
                self.assertEqual(a, b)                                   # той самий ранок — те саме
            seen.append(a and a[1]['text'])
        self.assertEqual(seen, ['А.', 'Б.', None, None])
        self.assertEqual(ar.guess(None, links, told, ar.add_days(DAY, 14))[1]['text'], 'А.')

    def test_waits_for_sleep(self):
        health = {ar.add_days(DAY, -1): {'sleep_h': 7}}
        m = ar.morning(DAY, None, {}, {'risks': []}, [], None, health)
        self.assertTrue(m['wait_sleep'])
        m = ar.morning(DAY, None, {'sleep_h': 5.0, 'sleep_norm': 7.0}, {'risks': []}, [], None, health)
        self.assertFalse(m['wait_sleep'])
        self.assertIn('Ви спали 5 год, на 2 год менше, ніж зазвичай', m['short'])
        self.assertIn('короткою', m['push']['title'])

    def test_push_is_words(self):
        night = {'place': 'Спальня', 'bad': ['co2'], 'warn': ['dry'], 'items': [{'key': 'co2'}]}
        g = {'text': 'Сон коротший, коли CO₂ у спальні вночі вище (≥ 1200 ppm): 6,1 год проти 7,3 год.'}
        m = ar.morning(DAY, night, {'sleep_h': 7.4, 'sleep_norm': 7.2}, {'risks': []}, [], g, {})
        self.assertEqual(m['push']['title'], '🪟 Доброго ранку! Уночі було душно')
        self.assertEqual([x['k'] for x in m['push']['lines']], ['sleep', 'night', 'tip', 'guess'])
        self.assertIn('Ви спали 7 год 20 хв, як зазвичай.', m['short'])
        self.assertIn('Здається, сон коротший, коли CO₂ у спальні вночі вище.', m['short'])
        self.assertNotIn('ppm', m['short'])
        storm = {'risks': [{'key': 'storm', 'emoji': '🧲', 'what': 'магнітна буря (Kp 5,7)', 'level': 2, 'tip': 'раніше лягти'}]}
        m = ar.morning(DAY, None, {}, storm, [], None, {})
        self.assertEqual(m['short'], '💡 Сьогодні магнітна буря: раніше лягти.')

    def test_evening_push(self):
        self.normal_day(co2=1500)
        p = self.rep()['push']
        self.assertTrue(p['title'] and p['lines'])
        self.assertNotIn('%', p['title'] + ''.join(x['text'] for x in p['lines']))


if __name__ == '__main__':
    unittest.main()
