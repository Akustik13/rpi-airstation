import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';

import '../services/whereabouts.dart';
import 'common.dart';

/// Чому «Де я» записує не всі місця (дозвіл «Завжди», економія батареї, вимкнене місце) і кнопка, що це
/// виправляє. Одне джерело для сторінки «Де я» і карти.

/// Перевірити ще раз, коли людина повернулась із налаштувань Android.
typedef WhereFixed = Future<void> Function();

/// Кнопка для кожної проблеми з [WhereHealth.issues]: (підпис, дія). Нема — null.
(String, Future<void> Function())? whereFix(String code, {VoidCallback? onSetup}) => switch (code) {
  'geo_off' when onSetup != null => ('Налаштувати', () async => onSetup()),
  'loc_off' => ('Увімкнути місце', () async => Geolocator.openLocationSettings()),
  'perm' => ('Дозволити', () async => Whereabouts.askLocation()),
  'bg_perm' => ('Дозволити завжди', () async => Whereabouts.askLocation(always: true)),
  'battery' => ('Не обмежувати', Whereabouts.askBattery),
  _ => null,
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
          color: kWarn.withValues(alpha: 0.12),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(code == 'battery' ? Icons.battery_alert_outlined : Icons.location_off_outlined, color: kWarn, size: 20),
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
                ? 'Режим «Точно» тримає службу зі сповіщенням: точка щокілька хвилин і кожні ${cfg.trackM > 0 ? cfg.trackM : 250} м.'
                : 'У фоні точка буває раз на ~15 хв, і то якщо Android не відкладе. Суцільний трек дає лише «Точно» '
                    '(«Де я» › Як часто слухати): служба зі сповіщенням, точка кожні 2 хв і кожні 250 м.',
            style: const TextStyle(fontSize: 12, color: kMuted, height: 1.35),
          ),
        ]),
      ),
    ),
  );
}
