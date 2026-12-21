import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/diary_health.dart';
import 'common.dart';

/// «Як підключити годинник» — покрокова інструкція: Garmin (та інші браслети) → Health Connect → щоденник.
/// Повертає true, якщо людина натиснула «Підключити браслет» (тоді картка сама просить дозвіл).
class DiaryBandHelpPage extends StatefulWidget {
  const DiaryBandHelpPage({super.key, this.connected = false});
  final bool connected;

  @override
  State<DiaryBandHelpPage> createState() => _DiaryBandHelpPageState();
}

class _DiaryBandHelpPageState extends State<DiaryBandHelpPage> {
  String _hc = '';

  @override
  void initState() {
    super.initState();
    DiaryHealth.status().then((s) {
      if (mounted) setState(() => _hc = s);
    });
  }

  static const _garmin = 'com.garmin.android.apps.connectmobile';

  Future<void> _openGarmin() async {
    final u = Uri.parse('market://details?id=$_garmin');
    if (!await launchUrl(u, mode: LaunchMode.externalApplication)) {
      await launchUrl(Uri.parse('https://play.google.com/store/apps/details?id=$_garmin'),
          mode: LaunchMode.externalApplication);
    }
  }

  Widget _step(int n, String title, String text, {Widget? action, bool done = false}) => Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            CircleAvatar(
              radius: 14,
              backgroundColor: done ? Colors.green : Theme.of(context).colorScheme.primary,
              child: done
                  ? const Icon(Icons.check, size: 16, color: Colors.white)
                  : Text('$n', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                const SizedBox(height: 4),
                Text(text, style: const TextStyle(fontSize: 13, color: kMuted, height: 1.35)),
                if (action != null) ...[const SizedBox(height: 8), action],
              ]),
            ),
          ]),
        ),
      );

  Widget _path(List<String> parts) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        runSpacing: 4,
        children: [
          for (var i = 0; i < parts.length; i++) ...[
            if (i > 0) const Icon(Icons.chevron_right, size: 16, color: kMuted),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(8)),
              child: Text(parts[i], style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
            ),
          ],
        ],
      );

  @override
  Widget build(BuildContext context) {
    final hcOk = _hc == 'available';
    return Scaffold(
      appBar: AppBar(title: const Text('Як підключити годинник')),
      body: ListView(padding: const EdgeInsets.fromLTRB(12, 8, 12, 24), children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 4, 4, 10),
          child: Text(
              'Годинник передає сон, кроки й пульс у Health Connect (сховище здоров\'я Android), '
              'а щоденник бере їх звідти. Налаштовується один раз, приблизно 3 хвилини.',
              style: TextStyle(fontSize: 13, height: 1.35)),
        ),
        _step(1, 'Годинник синхронізується з Garmin Connect',
            'Годинник з\'єднаний з телефоном через Bluetooth, у Garmin Connect видно сьогоднішні кроки. '
                'Оновіть Garmin Connect у Google Play до останньої версії.',
            action: OutlinedButton.icon(
                onPressed: _openGarmin, icon: const Icon(Icons.open_in_new, size: 18), label: const Text('Garmin Connect у Google Play'))),
        _step(
            2,
            'Health Connect на телефоні',
            _hc == ''
                ? 'Перевіряю…'
                : hcOk
                    ? 'Є на телефоні, усе гаразд.'
                    : _hc == 'update'
                        ? 'Health Connect треба оновити.'
                        : 'На Android 14 і новіших він уже вбудований (Налаштування › Health Connect). '
                            'На старших — встановіть з Google Play.',
            done: hcOk,
            action: hcOk
                ? null
                : FilledButton.tonal(
                    onPressed: DiaryHealth.install,
                    child: Text(_hc == 'update' ? 'Оновити Health Connect' : 'Встановити Health Connect'))),
        _step(
            3,
            'Дозволити Garmin передавати дані',
            'У Garmin Connect відкрийте меню і ввімкніть передачу кроків, сну й пульсу, потім «Дозволити».',
            action: _path(const ['☰ Ще', 'Налаштування', 'Health Connect'])),
        _step(
            4,
            'Підключити браслет тут',
            'Натисніть кнопку нижче — Health Connect спитає, чи можна щоденнику читати кроки, сон і пульс спокою. '
                'Дозвольте всі три.',
            done: widget.connected,
            action: widget.connected
                ? null
                : FilledButton(
                    onPressed: () => Navigator.of(context).pop(true), child: const Text('Підключити браслет'))),
        _step(5, 'Перевірити',
            'У Garmin Connect потягніть екран вниз (синхронізація), зачекайте кілька хвилин і натисніть ⟳ на картці «Браслет». '
                'Сон за ніч з\'являється вранці, після синхронізації годинника.'),
        const SizedBox(height: 8),
        const Card(
          child: Padding(
            padding: EdgeInsets.all(12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Якщо щось не так', style: TextStyle(fontWeight: FontWeight.w600)),
              SizedBox(height: 6),
              Text(
                  '• Немає пункту «Health Connect» у Garmin Connect — оновіть Garmin Connect; потрібен Android 14 або новіший.\n'
                  '• Даних немає — Налаштування телефона › Health Connect › Дозволи застосунків: '
                  'у Garmin Connect має бути дозволено «запис», у AirStation — «читання» кроків, сну й пульсу.\n'
                  '• Немає пульсу спокою — Garmin передає його не завжди; сон і кроки все одно враховуються.\n'
                  '• Інший браслет (Samsung, Fitbit, Xiaomi, Huawei через Health Sync) — так само: '
                  'у його застосунку ввімкніть Health Connect, далі кроки 4–5.',
                  style: TextStyle(fontSize: 13, color: kMuted, height: 1.4)),
            ]),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 10, 4, 0),
          child: Text('Дані бачите лише ви: щоденник бере підсумок за день (години сну, кроки, пульс спокою) і нічого не передає Garmin.',
              style: TextStyle(fontSize: 12, color: kMuted)),
        ),
      ]),
    );
  }
}
