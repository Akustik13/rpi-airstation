"""python3 -m unittest discover -s server/tests — трек «де я» за вибраний проміжок (whereabouts.py, GET …/whereabouts)."""
import json
import os
import sqlite3
import sys
import time
import unittest
import warnings
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'hub'))
import diary                     # noqa: E402
import whereabouts               # noqa: E402
from whereabouts import KEEP_DAYS, MAX_HOURS, window   # noqa: E402

DEV, HOME, WORK = 'st', (50.4501, 30.5234), (50.41, 30.63)
FOB = 'AA:BB:CC:DD:B4:0C'
NOW = 1_800_000_000              # «зараз» у тестах
H, D = 3600, 86400


class Window(unittest.TestCase):
    def test_hours_back_from_now(self):
        self.assertEqual(window({}, NOW), (NOW - 24 * H, NOW + 600))
        self.assertEqual(window({'hours': '3'}, NOW), (NOW - 3 * H, NOW + 600))
        self.assertEqual(window({'hours': '0'}, NOW)[0], NOW - H)
        self.assertEqual(window({'hours': '99999'}, NOW)[0], NOW - MAX_HOURS * H)

    def test_from_to_is_exactly_that_span(self):
        a = NOW - 20 * D
        self.assertEqual(window({'from': str(a), 'to': str(a + D), 'hours': '482'}, NOW), (a, a + D))

    def test_from_alone_runs_to_now(self):
        self.assertEqual(window({'from': str(NOW - 5 * H)}, NOW), (NOW - 5 * H, NOW + 600))

    def test_today_ends_now_not_at_midnight(self):
        self.assertEqual(window({'from': str(NOW - 5 * H), 'to': str(NOW + 19 * H)}, NOW), (NOW - 5 * H, NOW + 600))

    def test_longer_than_a_month_keeps_its_end(self):
        t0, t1 = window({'from': str(NOW - 90 * D), 'to': str(NOW - 10 * D)}, NOW)
        self.assertEqual((t0, t1), (NOW - 10 * D - MAX_HOURS * H, NOW - 10 * D))

    def test_nothing_before_the_track_is_kept(self):
        t0, t1 = window({'from': str(NOW - 400 * D), 'to': str(NOW - 399 * D)}, NOW)
        self.assertEqual(t0, t1)
        t0, t1 = window({'from': str(NOW - KEEP_DAYS * D - 5 * H), 'to': str(NOW - KEEP_DAYS * D + 5 * H)}, NOW)
        self.assertEqual((t0, t1), (NOW - KEEP_DAYS * D, NOW - KEEP_DAYS * D + 5 * H))

    def test_future_span_is_empty(self):
        t0, t1 = window({'from': str(NOW + 2 * H), 'to': str(NOW + 3 * H)}, NOW)
        self.assertEqual(t0, t1)

    def test_bad_values(self):
        for q in ({'from': 'abc'}, {'from': '5', 'to': 'x'}, {'from': '100', 'to': '100'}, {'from': '100', 'to': '50'},
                  {'hours': 'day'}, {'from': '1.5e9'}):
            with self.assertRaises(ValueError, msg=str(q)):
                window(q, NOW)


class Base(unittest.TestCase):
    def setUp(self):
        self.c = sqlite3.connect(':memory:')
        self.c.execute('CREATE TABLE samples(dev TEXT, ts INTEGER, key TEXT, v REAL, PRIMARY KEY(dev, key, ts)) WITHOUT ROWID')
        self.d = diary.Diary(self.c)
        self.w = self.d.where = whereabouts.Where(self.c)

    def tearDown(self):
        self.c.close()

    def row(self, ts, loc=HOME, person='', st=0, heard=None):
        self.c.execute('INSERT OR REPLACE INTO where_log(dev, person, ts, tz, st, lat, lon, acc, heard, sr, bt) '
                       'VALUES(?,?,?,?,?,?,?,?,?,?,?)',
                       (DEV, person, ts, 60, st, loc and loc[0], loc and loc[1], 12 if loc else None,
                        json.dumps(heard or {}), '', 1))


class Span(Base):
    def test_start_is_in_end_is_out(self):
        for ts in (999, 1000, 1500, 1999, 2000):
            self.row(ts)
        rows, total = self.w.span(DEV, '', 1000, 2000)
        self.assertEqual([r['ts'] for r in rows], [1000, 1500, 1999])
        self.assertEqual(total, 3)

    def test_only_own_records(self):
        self.row(1000)
        self.row(1100, person='other')
        self.assertEqual([r['ts'] for r in self.w.span(DEV, '', 0, 5000)[0]], [1000])
        self.assertEqual([r['ts'] for r in self.w.span(DEV, 'other', 0, 5000)[0]], [1100])
        self.assertEqual(self.w.span('elsewhere', '', 0, 5000), ([], 0))

    def test_empty_span(self):
        self.row(1000)
        self.assertEqual(self.w.span(DEV, '', 1000, 1000), ([], 0))

    def test_thinned_evenly_keeps_both_ends_and_says_how_many_there_were(self):
        for i in range(1000):
            self.row(10_000 + i * 7)
        rows, total = self.w.span(DEV, '', 0, 10 ** 9, 100)
        ts = [r['ts'] for r in rows]
        self.assertEqual((len(ts), total), (100, 1000))
        self.assertEqual((ts[0], ts[-1]), (10_000, 10_000 + 999 * 7))
        self.assertEqual(ts, sorted(set(ts)))
        gaps = {b - a for a, b in zip(ts, ts[1:])}
        self.assertLessEqual(max(gaps) - min(gaps), 7)             # рівномірно: сусідні кроки різняться щонайбільше на запис
        self.assertEqual(self.w.span(DEV, '', 0, 10 ** 9, 1000)[1], 1000)
        self.assertEqual(len(self.w.span(DEV, '', 0, 10 ** 9, 1000)[0]), 1000)   # рівно стільки, скільки просили, — не чіпаємо

    def test_a_month_of_dense_track_reaches_its_last_day(self):
        # режим «Точно» за місяць — понад 50 000 записів: раніше читались лише перші 50 000, кінець місяця зникав
        self.c.executemany('INSERT INTO where_log(dev, person, ts, tz, st, lat, lon, acc, heard, sr, bt) '
                           "VALUES('st','',?,60,0,50.45,30.52,12,'{}','',1)", [(1_000_000 + i * 40,) for i in range(60_000)])
        rows, total = self.w.span(DEV, '', 0, 10 ** 9, 3000)
        self.assertEqual((len(rows), total), (3000, 60_000))
        self.assertEqual(rows[-1]['ts'], 1_000_000 + 59_999 * 40)


try:
    os.environ.setdefault('APP_USER', 'test')
    os.environ.setdefault('APP_PASS', 'test')
    import hub                   # noqa: E402
    from aiohttp import web
    from aiohttp.test_utils import TestClient, TestServer
except ImportError:              # без aiohttp/aiomqtt перевіряється лише сам модуль
    hub = None


@unittest.skipIf(hub is None, 'aiohttp/aiomqtt не встановлені')
class Api(Base, unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        """Чотири доби: запис кожні 10 хв, удень на роботі, решту часу вдома; погода й пил щогодини, з дірками."""
        super().setUp()
        self.t0 = int(time.time()) // D * D - 3 * D             # початок доби три дні тому
        for day in range(4):
            for m in range(0, 24 * 60, 10):
                at = WORK if 9 * 60 <= m < 17 * 60 else HOME
                self.row(self.t0 + day * D + m * 60, at, heard={FOB: {'r': -60, 'k': 'carry', 'n': 'Брелок',
                                                                      'v': {'temperature': 21.5, 'humidity': 40.0}}})
        for loc in (HOME, WORK):
            cell = diary._cell(loc)
            for t in range(self.t0 - D, self.t0 + 5 * D, H):
                if (t // H) % 29 < 4:                                       # дірки в погоді: чотири години поспіль
                    continue
                self.c.execute('INSERT INTO wx VALUES(?,?,?,?,?,?,?,?)', (cell, t, (t // H) % 30 - 5, (t // H) % 90, 1000, 5, 0, 50))
                self.c.execute('INSERT INTO aq VALUES(?,?,?,?,?,?,?)', (cell, t, (t // H) % 40 / 2, (t // H) % 70 / 2, 3, 1, None))
        self.d.kv_set('loc_' + DEV, list(HOME))

    async def asyncSetUp(self):
        app = web.Application()
        with warnings.catch_warnings():
            warnings.simplefilter('ignore')                     # хаб тримає своє в app['…'] рядковими ключами
            app['where'], app['diary'], app['http'] = self.w, self.d, None
        app.router.add_get('/api/{dev}/whereabouts', hub.where_track)
        self.client = TestClient(TestServer(app))
        await self.client.start_server()

    async def asyncTearDown(self):
        await self.client.close()

    async def get(self, **q):
        r = await self.client.get(f'/api/{DEV}/whereabouts', params={k: str(v) for k, v in q.items()})
        return r, (await r.json() if r.status == 200 else None)

    async def test_one_old_day_comes_whole(self):
        a = self.t0 + D
        r, j = await self.get(hours=100, max=50, wx=1, **{'from': a, 'to': a + D})
        self.assertEqual(r.status, 200)
        self.assertEqual((j['from'], j['to'], j['total']), (a, a + D, 144))
        self.assertEqual(len(j['rows']), 50)                    # 144 записи, просили 50 — проріджено, total це каже
        self.assertTrue(all(a <= x['ts'] < a + D for x in j['rows']))
        r, j = await self.get(max=5000, wx=1, **{'from': a, 'to': a + D})
        self.assertEqual([x['ts'] for x in j['rows']], [a + m * 600 for m in range(144)])
        self.assertEqual({x['src'] for x in j['rows']}, {'keyfob'})
        self.assertEqual(j['rows'][0]['air'], {'t_in': 21.5, 'h_in': 40.0})

    async def test_hours_still_work_for_older_apps(self):
        r, j = await self.get(hours=30)
        now = time.time()
        self.assertTrue(j['rows'] and all(now - 30 * H - 5 <= x['ts'] <= now + 600 for x in j['rows']))
        self.assertEqual(j['total'], len(j['rows']))

    async def test_hourly_weather_is_the_same_as_asked_per_point(self):
        r, j = await self.get(max=5000, wx=1, **{'from': self.t0, 'to': self.t0 + 4 * D})
        seen = 0
        for x in j['rows']:
            cell = diary._cell((x['lat'], x['lon']))
            want = {}
            got = self.d._wx_at(cell, x['ts'])
            if got:
                want.update({k: v for k, v in zip(('t_out', 'h_out', 'p', 'wind', 'cloud'), got[1:]) if v is not None})
            want.update({k: round(v, 1) for k, v in self.d._aq(cell, x['ts']).items() if v is not None})
            self.assertEqual(x.get('wx', {}), want, x['ts'])
            seen += bool(want)
        self.assertGreater(seen, 300)
        self.assertTrue(any('t_out' not in x.get('wx', {}) for x in j['rows']))      # і дірки в погоді лишились дірками

    async def test_answer_is_compressed_for_those_who_ask(self):
        q = {'from': str(self.t0), 'to': str(self.t0 + 4 * D), 'max': '5000', 'wx': '1'}
        plain = await self.client.get(f'/api/{DEV}/whereabouts', params=q, headers={'Accept-Encoding': 'identity'})
        packed = await self.client.get(f'/api/{DEV}/whereabouts', params=q, headers={'Accept-Encoding': 'gzip'})
        self.assertIsNone(plain.headers.get('Content-Encoding'))
        self.assertEqual(packed.headers.get('Content-Encoding'), 'gzip')
        self.assertEqual(await plain.json(), await packed.json())
        self.assertLess(int(packed.headers['Content-Length']) * 5, int(plain.headers['Content-Length']))

    async def test_bad_span_is_refused(self):
        for q in ({'from': 'x'}, {'from': 100, 'to': 100}, {'hours': 'day'}, {'max': 'all'}):
            r, _ = await self.get(**q)
            self.assertEqual(r.status, 400, q)

    async def test_future_day_is_empty_not_an_error(self):
        now = int(time.time())
        r, j = await self.get(**{'from': now + 2 * D, 'to': now + 3 * D})
        self.assertEqual((r.status, j['rows'], j['total']), (200, [], 0))


if __name__ == '__main__':
    unittest.main()
