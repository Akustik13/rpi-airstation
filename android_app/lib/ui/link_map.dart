import 'dart:math';

import 'package:material_ui/material_ui.dart';

import '../services/presence.dart';
import '../station.dart';
import 'common.dart';

/// Стан одного зв'язку на схемі.
enum Link { on, lost, off }

/// Хто з ким з'єднаний — як це бачить телефон. Та сама схема, що на станції
/// (Меню → Bluetooth) і у веб-панелі: станція вгорі, телефон зліва, сервер справа.
class LinkMapModel {
  const LinkMapModel({
    required this.sp,
    required this.sh,
    required this.ph,
    this.phoneOn = false,
    this.stationOn = false,
    this.serverOn = false,
    this.otherPhones = const [],
  });

  /// sp: телефон ⇄ станція (Bluetooth); sh: станція ⇄ сервер; ph: телефон ⇄ сервер.
  final Link sp, sh, ph;
  final bool phoneOn, stationOn, serverOn;

  /// Інші телефони на сервері (за даними станції).
  final List<String> otherPhones;

  static LinkMapModel of(Station st) {
    final live = !st.offline && st.connected;
    final l = st.label;
    final ble = live && l.startsWith('BLE');
    final cloud = live && l.startsWith('Хмара');
    final lost = st.lost;
    Link lk(bool v) => !v ? Link.off : (lost ? Link.lost : Link.on);
    final links = (st.state?['links'] as Map?) ?? const {};
    final stCloud = links['sh'] != null ? links['sh'] == 'on' : st.moduleStatus['cloud'] == 'connected';
    // Через сервер: станція на зв'язку, якщо її дані свіжі; по Bluetooth — як вона сама каже.
    final sh = cloud ? !st.stationOffline : (ble && stCloud);
    final phones = ((links['phones'] as List?) ?? const [])
        .whereType<Map>()
        .where((p) => p['id'] != PhoneId.cached?.id)
        .map((p) => '${p['name'] ?? 'Телефон'}')
        .toList();
    return LinkMapModel(
      sp: lk(ble),
      sh: sh ? Link.on : Link.off,
      ph: lk(cloud),
      phoneOn: live,
      stationOn: ble || sh,
      serverOn: cloud || sh,
      otherPhones: phones,
    );
  }
}

/// Маленька схема (для шапки) або велика (у листі подробиць).
class LinkMapIcon extends StatelessWidget {
  const LinkMapIcon(this.m, {super.key, this.width = 56, this.height = 28, this.stroke = 1.5});
  final LinkMapModel m;
  final double width, height, stroke;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size(width, height), painter: _LinkMapPainter(m, stroke));
}

class _LinkMapPainter extends CustomPainter {
  _LinkMapPainter(this.m, this.w);
  final LinkMapModel m;
  final double w;

  static const _off = Color(0xFF5C6880);

  Color _lc(Link l) => l == Link.on ? kGood : (l == Link.lost ? kWarn : _off);

  @override
  void paint(Canvas c, Size sz) {
    final s = min(sz.height * 0.34, sz.width * 0.16);
    final st = Offset(sz.width / 2, s * 0.75 + 1);
    final ph = Offset(s * 0.65 + 1, sz.height - s * 0.75 - 1);
    final sv = Offset(sz.width - s * 0.8 - 1, sz.height - s * 0.75 - 1);
    _link(c, st, ph, m.sp, s * 0.9);
    _link(c, st, sv, m.sh, s * 0.9);
    _link(c, ph, sv, m.ph, s * 0.9);
    _station(c, st, s, m.stationOn ? kGood : _off);
    _phone(c, ph, s, m.phoneOn ? kGood : _off);
    _server(c, sv, s, m.serverOn ? kGood : _off);
  }

  void _link(Canvas c, Offset a, Offset b, Link l, double cut) {
    final d = b - a;
    final n = d.distance;
    if (n < 2 * cut + 2) return;
    final u = d / n;
    final p1 = a + u * cut, p2 = b - u * cut;
    final col = _lc(l);
    if (l == Link.off) {
      final p = Paint()
        ..color = col
        ..strokeWidth = max(1, w * 0.7);
      final len = (p2 - p1).distance;
      const dash = 3.0;
      for (double t = 0; t < len; t += dash * 2) {
        c.drawLine(p1 + u * t, p1 + u * min(len, t + dash), p);
      }
      return;
    }
    c.drawLine(p1, p2, Paint()
      ..color = col
      ..strokeWidth = w
      ..strokeCap = StrokeCap.round);
    final ah = 1.6 + w * 1.3;
    final perp = Offset(-u.dy, u.dx);
    for (final (tip, dir) in [(p2, u), (p1, -u)]) {
      final base = tip - dir * ah;
      c.drawPath(
          Path()
            ..moveTo(tip.dx, tip.dy)
            ..lineTo((base + perp * ah * 0.6).dx, (base + perp * ah * 0.6).dy)
            ..lineTo((base - perp * ah * 0.6).dx, (base - perp * ah * 0.6).dy)
            ..close(),
          Paint()..color = col);
    }
  }

  Paint _stroke(Color col, double s) => Paint()
    ..color = col
    ..style = PaintingStyle.stroke
    ..strokeWidth = max(1.2, s / 6)
    ..strokeCap = StrokeCap.round;

  void _station(Canvas c, Offset o, double s, Color col) {
    final p = _stroke(col, s);
    final r = Rect.fromCenter(center: o.translate(0, -s * 0.12), width: s * 1.5, height: s * 1.0);
    c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(s / 6)), p);
    c.drawLine(Offset(o.dx, r.bottom), Offset(o.dx, r.bottom + s * 0.25), p);
    c.drawLine(Offset(o.dx - s * 0.35, r.bottom + s * 0.3), Offset(o.dx + s * 0.35, r.bottom + s * 0.3), p);
  }

  void _phone(Canvas c, Offset o, double s, Color col) {
    final p = _stroke(col, s);
    final r = Rect.fromCenter(center: o, width: s * 0.8, height: s * 1.35);
    c.drawRRect(RRect.fromRectAndRadius(r, Radius.circular(s / 5)), p);
    c.drawLine(Offset(o.dx - s * 0.12, r.bottom - s * 0.25), Offset(o.dx + s * 0.12, r.bottom - s * 0.25), p);
  }

  void _server(Canvas c, Offset o, double s, Color col) {
    // хмара
    final k = s / 10;
    final path = Path()
      ..moveTo(o.dx - 4.5 * k, o.dy + 4.5 * k)
      ..lineTo(o.dx + 5 * k, o.dy + 4.5 * k)
      ..arcToPoint(Offset(o.dx + 5 * k, o.dy - 1.5 * k), radius: Radius.circular(3 * k), clockwise: false)
      ..arcToPoint(Offset(o.dx - 2 * k, o.dy - 2.5 * k), radius: Radius.circular(4.2 * k), clockwise: false)
      ..arcToPoint(Offset(o.dx - 4.5 * k, o.dy + 4.5 * k), radius: Radius.circular(3.6 * k), clockwise: false);
    c.drawPath(path, _stroke(col, s));
  }

  @override
  bool shouldRepaint(_LinkMapPainter o) =>
      o.m.sp != m.sp || o.m.sh != m.sh || o.m.ph != m.ph || o.m.phoneOn != m.phoneOn ||
      o.m.stationOn != m.stationOn || o.m.serverOn != m.serverOn || o.w != w;
}

/// Рядки пояснень під великою схемою.
List<(bool, String)> linkMapLines(LinkMapModel m, Station st) {
  String lk(Link l, String on) => l == Link.lost ? '$on (зв\'язок перервався)' : on;
  return [
    (m.sp != Link.off, m.sp != Link.off ? lk(m.sp, 'Телефон ⇄ станція: Bluetooth') : 'Bluetooth: телефон не підключений'),
    (m.ph != Link.off, m.ph != Link.off ? lk(m.ph, 'Телефон ⇄ сервер: через інтернет') : 'Телефон ⇄ сервер: ні'),
    (
      m.sh == Link.on,
      m.sh == Link.on
          ? 'Станція ⇄ сервер: на зв\'язку'
          : st.offline
              ? 'Станція ⇄ сервер: невідомо (телефон без зв\'язку)'
              : st.stationOffline
                  ? 'Станція ⇄ сервер: станція офлайн'
                  : 'Станція ⇄ сервер: ні',
    ),
    if (m.otherPhones.isNotEmpty) (true, 'Ще на сервері: ${m.otherPhones.join(', ')}'),
  ];
}

/// Лист «Хто з ким з'єднаний» (тап по схемі в шапці).
Future<void> showLinkMapSheet(BuildContext context, Station st, {List<String> extra = const []}) {
  return showModalBottomSheet(
    context: context,
    showDragHandle: true,
    builder: (ctx) => ListenableBuilder(
      listenable: st,
      builder: (ctx, _) {
        final m = LinkMapModel.of(st);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Хто з ким з\'єднаний', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              const SizedBox(height: 14),
              Center(child: LinkMapIcon(m, width: 190, height: 104, stroke: 3)),
              const SizedBox(height: 14),
              for (final (on, t) in linkMapLines(m, st))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(t, style: TextStyle(color: on ? kGood : kMuted, fontSize: 15)),
                ),
              for (final t in extra)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(t, style: const TextStyle(color: kWarn, fontSize: 14)),
                ),
              const SizedBox(height: 10),
              const Text(
                'Зелена стрілка — зв\'язок є, сіра пунктирна — немає. Bluetooth — пряме з\'єднання '
                'телефона зі станцією, працює і без сервера.',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
            ]),
          ),
        );
      },
    ),
  );
}
