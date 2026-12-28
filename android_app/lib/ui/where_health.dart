import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';

import '../services/where_log.dart';
import '../services/whereabouts.dart';
import 'common.dart';

/// Чому «Де я» записує не всі місця (дозвіл «Завжди», економія батареї, вимкнене місце, зупинена служба
/// запису) і кнопка, що це виправляє; журнал запису. Одне джерело для сторінки «Де я» і карти.

/// Перевірити ще раз, коли людина повернулась із налаштувань Android.
typedef WhereFixed = Future<void> Function();

/// Кнопка для кожної проблеми з [WhereHealth.issues]: (підпис, дія). Нема — null.
(String, Future<void> Function())? whereFix(String code, {VoidCallback? onSetup}) => switch (code) {
  'geo_off' when onSetup != null => ('Налаштувати', () async => onSetup()),
  'loc_off' => ('Увімкнути місце', () async => Geolocator.openLocationSettings()),
  'perm' => ('Дозволити', () async => Whereabouts.askLocation()),
  'bg_perm' => ('Дозволити завжди', () async => Whereabouts.askLocation(always: true)),
  'battery' => ('Не обмежувати', Whereabouts.askBattery),
  'svc_off' => ('Запустити', Whereabouts.restartService),
  'svc_noloc' => ('Перезапустити', Whereabouts.restartService),
  'always_fg' => ('Дозволити завжди', () async => Whereabouts.askLocation(always: true)),
  _ => null,
};

IconData _issueIcon(String code) => switch (code) {
  'battery' => Icons.battery_alert_outlined,
  'svc_off' || 'svc_noloc' => Icons.sync_problem_outlined,
  'always_fg' => Icons.lightbulb_outline,
  _ => Icons.location_off_outlined,
};

/// Проблеми карткам «увага» з кнопками. Порожньо — нічого не показує.
class WhereIssues extends StatelessWidget {
  const WhereIssues({super.key, required this.issues, this.onSetup, this.onFixed});
  final List<(String, String)> issues;
  final VoidCallback? onSetup;
  final WhereFixed? onFixed;

  @override
  Widget build(BuildContext context) => Column(children: [
    for (final (code, text) in issues)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Card(
          // порада (не причина) — спокійним кольором
          color: WhereHealth.tips.contains(code) ? null : kWarn.withValues(alpha: 0.12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(_issueIcon(code), color: WhereHealth.tips.contains(code) ? kMuted : kWarn, size: 20),
                const SizedBox(width: 10),
                Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
              ]),
              if (whereFix(code, onSetup: onSetup) case (final label, final go))
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () async {
                      await go();
                      await onFixed?.call();
                    },
                    child: Text(label),
                  ),
                ),
            ]),
          ),
        ),
      ),
  ]);
}

/// «12:40», «вчора 22:10», «24.12 09:05».
String whereWhen(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  final d = DateTime(n.year, n.month, n.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  return d == 0 ? hm : (d == 1 ? 'вчора $hm' : '${two(t.day)}.${two(t.month)} $hm');
}

/// «вчора 13:40–17:00» (той самий день — день один раз), інакше «вчора 22:10 – 07:30».
String whereRange(DateTime a, DateTime b, {DateTime? now}) {
  final same = a.year == b.year && a.month == b.month && a.day == b.day;
  final tail = whereWhen(b, now: now);
  return same ? '${whereWhen(a, now: now)}–${tail.split(' ').last}' : '${whereWhen(a, now: now)} – $tail';
}

/// «2 год 40 хв», «55 хв».
String whereSpan(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60;
  return h == 0 ? '$m хв' : (m == 0 ? '$h год' : '$h год $m хв');
}

/// Один рядок на карту: чого бракує («Без місця: 37 з 52 · перерв: 2»); null — усе є.
String? gapsLine(TrackGaps g) {
  if (!g.any) return null;
  return [
    if (g.noPlace > 0) 'Без місця: ${g.noPlace} з ${g.total}',
    if (g.gaps.isNotEmpty) 'перерв без перевірок: ${g.gaps.length}',
  ].join(' · ');
}

/// Подробиці для карти: чого бракує, чому і що зробити.
Future<void> showTrackGaps(
  BuildContext context, {
  required TrackGaps gaps,
  required WhereCfg cfg,
  required WhereHealth health,
  VoidCallback? onSetup,
  WhereFixed? onFixed,
}) {
  final issues = health.issues(cfg);
  final placeWhy = issues.any((i) => const {'geo_off', 'loc_off', 'perm', 'bg_perm'}.contains(i.$1));
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Чому на карті не все', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          if (gaps.noPlace > 0)
            Text(
              'Перевірок без місця: ${gaps.noPlace} з ${gaps.total}. Телефон чув мітки, але координат не мав, '
              'тож на карті таких точок немає.${placeWhy ? '' : ' Дозволи є: Android просто не встиг дати місце '
                  '(у фоні так буває).'}',
              style: const TextStyle(fontSize: 13, height: 1.35),
            ),
          if (gaps.gaps.isNotEmpty) ...[
            if (gaps.noPlace > 0) const SizedBox(height: 10),
            const Text('Перерви, коли телефон не перевіряв зовсім:', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 4),
            for (final (a, b) in gaps.gaps.take(4))
              Text('• ${whereRange(a, b)} (${whereSpan(b.difference(a))})',
                  style: const TextStyle(fontSize: 13, color: kMuted)),
            if (gaps.gaps.length > 4)
              Text('…і ще ${gaps.gaps.length - 4}', style: const TextStyle(fontSize: 13, color: kMuted)),
          ],
          WhereIssues(
            issues: issues,
            onSetup: onSetup == null
                ? null
                : () {
                    Navigator.pop(ctx);
                    onSetup();
                  },
            onFixed: onFixed,
          ),
          const SizedBox(height: 10),
          Text(
            cfg.listen == 'fg'
                ? 'Режим «Постійно у фоні»: окрема служба зі сповіщенням пише точку раз на ${cfg.every} хв'
                    '${cfg.trackM > 0 && cfg.geo != 'off' ? ' і кожні ${cfg.trackM} м' : ''}, і коли додаток закритий. '
                    'У її сповіщенні видно, коли була остання точка.'
                : 'У фоні точка буває раз на ~15 хв, і то якщо Android не відкладе. Суцільний трек дає лише «Точно» '
                    '(«Де я» › Як часто слухати): служба зі сповіщенням, точка кожні 2 хв і кожні 100 м.',
            style: const TextStyle(fontSize: 12, color: kMuted, height: 1.35),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              icon: const Icon(Icons.receipt_long_outlined, size: 18),
              label: const Text('Журнал запису'),
              onPressed: () => showWhereLog(ctx),
            ),
          ),
        ]),
      ),
    ),
  );
}

/// «Сьогодні точок: 34 (ще 5 без місця)» — скільки записано за сьогодні; геолокацію вимкнено — «перевірок».
String whereStatLine(WhereStat s, WhereCfg c, {DateTime? now}) {
  final t = s.day == WhereStat.dayOf(now ?? DateTime.now()) ? s : const WhereStat();
  if (t.n == 0) return 'Сьогодні ще нічого не записано';
  if (c.geo == 'off') return 'Сьогодні перевірок: ${t.n}';
  return 'Сьогодні точок: ${t.place}${t.place < t.n ? ' (ще ${t.n - t.place} без місця)' : ''}';
}

/// Журнал запису «Де я»: що робили додаток, фонова служба і фонова перевірка. З нього видно, чому точки немає
/// (служба не працювала, Android не дав місця, сервер не відповів); можна скопіювати й надіслати.
Future<void> showWhereLog(BuildContext context) => showModalBottomSheet(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => const _WhereLogSheet(),
);

class _WhereLogSheet extends StatefulWidget {
  const _WhereLogSheet();

  @override
  State<_WhereLogSheet> createState() => _WhereLogSheetState();
}

class _WhereLogSheetState extends State<_WhereLogSheet> {
  List<WhereLogLine>? lines;
  WhereStat stat = const WhereStat();
  bool copied = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final l = await WhereLog.read(), s = await WhereStat.load();
    if (mounted) {
      setState(() {
        lines = l;
        stat = s;
      });
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: WhereLog.asText(lines ?? const [])));
    if (!mounted) return;
    setState(() => copied = true);
    await Future<void>.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => copied = false);
  }

  static const _whoColors = {'app': kAccent, 'svc': kGood, 'bg': Color(0xFFA78BFA)};

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _hm(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}';

  @override
  Widget build(BuildContext context) {
    final l = lines;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (ctx, sc) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 8, 0),
          child: Row(children: [
            const Expanded(child: Text('Журнал запису', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
            TextButton.icon(
              onPressed: l == null || l.isEmpty ? null : _copy,
              icon: Icon(copied ? Icons.check : Icons.copy_outlined, size: 18),
              label: Text(copied ? 'Скопійовано' : 'Скопіювати'),
            ),
            IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: 'Оновити'),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
          child: Text(
            '${whereStatLine(stat, Whereabouts.cfg)}. Тут видно, хто і коли записував: додаток, служба запису '
            '(«Постійно у фоні») чи фонова перевірка раз на ~15 хв.',
            style: const TextStyle(fontSize: 12, color: kMuted, height: 1.35),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: l == null
              ? const Center(child: CircularProgressIndicator())
              : l.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text(
                      'Журнал порожній. Він заповнюється з кожною перевіркою «Де я».',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kMuted),
                    ),
                  ),
                )
              : ListView.builder(
                  controller: sc,
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  itemCount: l.length,
                  itemBuilder: (_, i) {
                    final x = l[i], t = x.time;
                    final newDay = i == 0 || !DateUtils.isSameDay(l[i - 1].time, t);
                    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (newDay)
                        Padding(
                          padding: EdgeInsets.only(top: i == 0 ? 0 : 10, bottom: 4),
                          child: Text(
                            DateUtils.isSameDay(t, DateTime.now()) ? 'Сьогодні' : '${_two(t.day)}.${_two(t.month)}',
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: kMuted),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          SizedBox(
                            width: 44,
                            child: Text(_hm(t), style: const TextStyle(fontSize: 12.5, fontFeatures: [FontFeature.tabularFigures()])),
                          ),
                          Container(
                            margin: const EdgeInsets.only(top: 1, right: 8),
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                            decoration: BoxDecoration(
                              color: (_whoColors[x.who] ?? kMuted).withValues(alpha: 0.18),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(x.whoName, style: TextStyle(fontSize: 11, color: _whoColors[x.who] ?? kMuted)),
                          ),
                          Expanded(
                            child: Text.rich(
                              TextSpan(text: x.text, children: [
                                if (x.n > 1)
                                  TextSpan(
                                    text: '  ×${x.n}, до ${_hm(x.last ?? t)}',
                                    style: const TextStyle(color: kMuted),
                                  ),
                              ]),
                              style: const TextStyle(fontSize: 12.5, height: 1.3),
                            ),
                          ),
                        ]),
                      ),
                    ]);
                  },
                ),
        ),
      ]),
    );
  }
}
