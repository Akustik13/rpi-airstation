"""Охоронець MQTT-моста /mqtt для особистих акаунтів.

Mosquitto знає лише службові логіни (станція, hub, старий APP_USER). Людина з акаунтом
підключається своїм email і паролем (або username 'token' + токен входу). Хаб:
  * сам перевіряє логін у CONNECT і підмінює його на APP_USER/APP_PASS для брокера;
  * пропускає SUBSCRIBE лише на airstation/<станція>/… своїх станцій (без '+'/'#' на місці станції);
  * пропускає PUBLISH лише в airstation/<станція>/cmd і airstation/<станція>/app/<телефон>[/…]
    (присутність телефона + LWT, див. тред «схема з'єднань»);
  * при порушенні або втраті доступу закриває з'єднання.
Службові логіни (станція, hub, APP_USER, будь-який логін зі старим APP_PASS) йдуть до брокера як є.
Підтримується MQTT 3.1 / 3.1.1 (рівні 3 і 4) — саме ними говорять додаток і станція.
"""
import struct
import time

CONNECT, CONNACK, PUBLISH, SUBSCRIBE, UNSUBSCRIBE = 1, 2, 3, 8, 10


class Reject(Exception):
    def __init__(self, rc, why):
        super().__init__(why)
        self.rc = rc


def _varint(n):
    out = bytearray()
    while True:
        b = n % 128
        n //= 128
        out.append(b | (0x80 if n else 0))
        if not n:
            return bytes(out)


def _packet(first, body):
    return bytes([first]) + _varint(len(body)) + body


def connack(rc):
    """CONNACK для 3.1.1: 4 = невірний логін/пароль, 5 = не дозволено."""
    return bytes([0x20, 2, 0, rc])


class Splitter:
    """Збирає байти з WebSocket-кадрів у цілі MQTT-пакети."""

    def __init__(self):
        self.buf = bytearray()

    def feed(self, data):
        self.buf += data
        out = []
        while len(self.buf) >= 2:
            mult, n, i = 1, 0, 1
            while True:
                if i >= len(self.buf):
                    return out
                b = self.buf[i]
                n += (b & 0x7F) * mult
                mult *= 128
                i += 1
                if not b & 0x80:
                    break
                if i > 4:
                    raise Reject(None, 'bad remaining length')
            if len(self.buf) < i + n:
                return out
            out.append((self.buf[0], bytes(self.buf[i:i + n])))
            del self.buf[:i + n]
        return out


def _str(b, i):
    (n,) = struct.unpack_from('!H', b, i)
    return b[i + 2:i + 2 + n], i + 2 + n


def _enc(s):
    if isinstance(s, str):
        s = s.encode()
    return struct.pack('!H', len(s)) + s


def parse_connect(body):
    proto, i = _str(body, 0)
    level, flags = body[i], body[i + 1]
    keep = body[i + 2:i + 4]
    i += 4
    if level not in (3, 4):
        raise Reject(1, f'MQTT level {level} not supported for user logins')
    cid, i = _str(body, i)
    will_t = will_m = None
    if flags & 0x04:
        will_t, i = _str(body, i)
        will_m, i = _str(body, i)
    user = pw = None
    if flags & 0x80:
        user, i = _str(body, i)
    if flags & 0x40:
        pw, i = _str(body, i)
    return {'proto': proto, 'level': level, 'flags': flags, 'keep': keep, 'cid': cid,
            'will_t': will_t, 'will_m': will_m,
            'user': user.decode('utf-8', 'replace') if user is not None else None,
            'pw': pw.decode('utf-8', 'replace') if pw is not None else None}


def build_connect(c, user, pw):
    flags = (c['flags'] & 0x3E) | 0x80 | 0x40          # з логіном і паролем; reserved біт 0 = 0
    body = _enc(c['proto']) + bytes([c['level'], flags]) + c['keep'] + _enc(c['cid'])
    if c['flags'] & 0x04:
        body += _enc(c['will_t']) + _enc(c['will_m'])
    body += _enc(user) + _enc(pw)
    return _packet(0x10, body)


def topic_dev(topic):
    p = topic.split('/')
    if len(p) >= 3 and p[0] == 'airstation' and p[1] not in ('', '+', '#'):
        return p[1], p[2:]
    return None, None


def can_publish(topic, devs):
    dev, rest = topic_dev(topic)
    if dev not in devs or any(x in topic for x in '+#'):
        return False
    return rest == ['cmd'] or (len(rest) >= 2 and rest[0] == 'app' and rest[1] != '')


def can_subscribe(filt, devs):
    dev, _ = topic_dev(filt)
    return dev in devs


class Guard:
    """Стан одного з'єднання людини. allowed() повертає актуальний набір станцій."""

    def __init__(self, user, allowed):
        self.user = user
        self._allowed = allowed
        self._cache = (set(), 0.0)

    def devs(self):
        devs, t = self._cache
        if time.time() - t > 30:
            devs = set(self._allowed())
            self._cache = (devs, time.time())
        return devs

    def check(self, first, body):
        """Повертає None, якщо пакет можна пропустити, або причину відмови."""
        kind = first >> 4
        if kind == PUBLISH:
            (n,) = struct.unpack_from('!H', body, 0)
            topic = body[2:2 + n].decode('utf-8', 'replace')
            if not can_publish(topic, self.devs()):
                return f'publish to {topic}'
        elif kind in (SUBSCRIBE, UNSUBSCRIBE):
            i = 2                                    # packet id
            while i < len(body):
                f, i = _str(body, i)
                if kind == SUBSCRIBE:
                    i += 1                           # QoS
                if not can_subscribe(f.decode('utf-8', 'replace'), self.devs()):
                    return f'subscribe {f!r}'
        elif kind == CONNECT:
            return 'second CONNECT'
        return None
