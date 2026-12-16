import 'package:material_ui/material_ui.dart';

import '../services/update_check.dart';
import 'common.dart';

/// Смужка «є нова версія» зверху: завантаження й встановлення прямо з додатку.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({super.key, required this.info, required this.nav});
  final UpdateInfo info;

  /// Банер стоїть над Navigator — діалог відкриваємо через його ключ.
  final GlobalKey<NavigatorState> nav;

  @override
  Widget build(BuildContext context) => Material(
        color: const Color(0xFF12324A),
        child: SafeArea(
          bottom: false,
          child: ValueListenableBuilder<UpdateProgress?>(
            valueListenable: Updater.progress,
            builder: (context, pr, _) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 8, 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  const Icon(Icons.system_update, color: kAccent),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text('Нова версія додатку (збірка ${info.build})',
                        style: const TextStyle(fontWeight: FontWeight.w600)),
                  ),
                ]),
                if (pr == null || pr.error)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(spacing: 4, children: [
                      TextButton(onPressed: () => Updater.skip(info), child: const Text('Пізніше')),
                      FilledButton(onPressed: _install, child: const Text('Оновити')),
                    ]),
                  ),
                if (info.sameKey == false)
                  const Padding(
                    padding: EdgeInsets.only(left: 36, top: 2),
                    child: Text(
                      'Ця збірка підписана іншим ключем — Android не поставить її поверх. '
                      'Спершу видаліть AirStation, потім встановіть нову (підключення доведеться налаштувати знову).',
                      style: TextStyle(color: kWarn, fontSize: 12),
                    ),
                  ),
                if (pr != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 36, top: 4),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(pr.text, style: TextStyle(fontSize: 12, color: pr.error ? kWarn : kMuted)),
                      if (!pr.error) ...[
                        const SizedBox(height: 4),
                        LinearProgressIndicator(value: pr.frac),
                      ],
                    ]),
                  ),
              ]),
            ),
          ),
        ),
      );

  Future<void> _install() async {
    final ctx0 = nav.currentContext;
    if (info.sameKey == false && ctx0 != null) {
      final go = await showDialog<bool>(
        context: ctx0,
        builder: (ctx) => AlertDialog(
          title: const Text('Потрібно перевстановити'),
          content: const Text(
            'Нова збірка підписана іншим ключем, тому Android напише «Додаток не встановлено» або «конфлікт пакетів».\n\n'
            '1. Завантажте оновлення (кнопка нижче).\n'
            '2. Видаліть AirStation (затисніть значок → Видалити).\n'
            '3. Відкрийте завантажений airstation.apk у «Файли → Завантаження».\n\n'
            'Це один раз — далі оновлення ставитимуться поверх.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Скасувати')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Завантажити')),
          ],
        ),
      );
      if (go == true) Updater.download(info); // через браузер — файл лишиться в «Завантаженнях»
      return;
    }
    Updater.install(info);
  }
}
