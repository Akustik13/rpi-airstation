"""Якість повітря з мітки (BME688, iaq) у щоденнику й звітах: удома — від станції, не вдома — з телефона."""
import json

from test_air_report import BED, DEV, FOB, H, HOME, T0, TZ, WORK, Base
import diary as dm


class Iaq(Base):
    def where(self, ts, mac, kind, vals, loc=None):
        self.c.execute('INSERT OR REPLACE INTO where_log(dev, person, ts, tz, st, lat, lon, acc, heard, sr, bt) '
                       'VALUES(?,?,?,?,0,?,?,NULL,?,?,1)',
                       (DEV, 'me', int(ts), TZ, *(loc or (None, None)),
                        json.dumps({mac: {'r': -60, 'k': kind, 'n': 'x', 'v': vals}}), 'Вітальня'))

    def factors(self, ts):
        return self.d.compute_factors(DEV, {'ts': ts, 'person': 'me', 'tz': TZ})

    def test_away_from_phone(self):
        ts = T0 + 12 * H
        self.where(ts, FOB, 'carry', {'temperature': 20, 'humidity': 45, 'iaq': 180}, WORK)
        self.sample('voc_index', T0, T0 + 86400, 90)
        f = self.factors(ts)
        self.assertEqual((f['src'], f['iaq'], f.get('voc')), ('keyfob', 180, None))
        s = next(x for x in self.r.slots(DEV, 'me', ts - 600, ts + 600, TZ, HOME, now=ts + H) if x['p'])
        self.assertEqual(s['v']['iaq'], 180)

    def test_bedroom_from_station(self):
        ts = T0 + 2 * H
        self.where(ts, BED, 'room', {'temperature': 20, 'gas_resistance': 90000})
        self.sample('x7c22_iaq', T0, T0 + 86400, 120)
        self.assertEqual(self.factors(ts)['iaq'], 120)

    def test_risk_and_gauge(self):
        fn = next(r[3] for r in dm.RISKS if r[0] == 'iaq')
        self.assertEqual([fn({})[0], fn({'iaq': 150})[0], fn({'iaq': 151})[0]], [0, 0, 1])
        self.assertEqual(dm.gauge('iaq', {'iaq': 180})['zone'], 'bad')
        self.assertIsNone(dm.gauge('iaq', {}))
