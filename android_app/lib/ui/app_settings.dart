import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/alerts.dart';
import 'common.dart';

/// Налаштування самого додатка: сповіщення, автопідключення, Bluetooth у фоні (оновлення — на сторінці «Оновлення»).
class AppSettingsCard extends StatefulWidget {
  const AppSettingsCard({super.key});
  @override
  State<AppSettingsCard> createState() => _AppSettingsCardState();
}

class _AppSettingsCardState extends State<AppSettingsCard> {
  bool _auto = true, _keep = true, _offline = true;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) => setState(() {
          _auto = p.getBool('auto_connect') ?? true;
          _keep = p.getBool('keep_ble') ?? true;
          _offline = p.getBool('notify_offline') ?? true;
        }));
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(children: [
        SwitchListTile(
          secondary: const Icon(Icons.notifications_active_outlined),
          title: const Text('Сповіщення про якість повітря'),
          subtitle: const Text('Коли CO₂, пил чи VOC перевищують поріг'),
          value: Alerts.enabled,
          onChanged: (v) async {
            if (v) await Alerts.requestPermission();
            setState(() => Alerts.enabled = v);
            await Alerts.save();
          },
        ),
        if (Alerts.enabled) ...[
          for (final k in alertDefaults.keys)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.only(left: 72, right: 16),
              title: Text('${alertNames[k]} вище'),
              trailing: Text('${Alerts.thresholds[k]!.round()} ${alertUnits[k]}'.trim(),
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
              onTap: () async {
                final c = TextEditingController(text: '${Alerts.thresholds[k]!.round()}');
                final v = await showDialog<String>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: Text('Поріг ${alertNames[k]}'),
                    content: TextField(controller: c, keyboardType: TextInputType.number, autofocus: true),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
                      FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Зберегти')),
                    ],
                  ),
                );
                final d = double.tryParse(v ?? '');
                if (d != null && d > 0) {
                  setState(() => Alerts.thresholds[k] = d);
                  await Alerts.save();
                }
              },
            ),
          ListTile(
            dense: true,
            contentPadding: const EdgeInsets.only(left: 72, right: 16),
            title: const Text('Надіслати тестове сповіщення', style: TextStyle(color: kAccent)),
            onTap: () async {
              await Alerts.requestPermission();
              await Alerts.test();
            },
          ),
        ],
        SwitchListTile(
          secondary: const Icon(Icons.power_off_outlined),
          title: const Text('Сповіщати, якщо станція офлайн'),
          subtitle: const Text('Коли станція понад 10 хв не на зв\'язку з сервером (перевірка у фоні кожні 15 хв)'),
          value: _offline,
          onChanged: (v) async {
            if (v) await Alerts.requestPermission();
            setState(() => _offline = v);
            (await SharedPreferences.getInstance()).setBool('notify_offline', v);
          },
        ),
        SwitchListTile(
          secondary: const Icon(Icons.bluetooth_searching),
          title: const Text('Автопідключення'),
          subtitle: const Text('Підключатися до знайомої станції, щойно вона поруч'),
          value: _auto,
          onChanged: (v) async {
            setState(() => _auto = v);
            (await SharedPreferences.getInstance()).setBool('auto_connect', v);
          },
        ),
        SwitchListTile(
          secondary: const Icon(Icons.bluetooth_connected),
          title: const Text('Тримати Bluetooth у фоні'),
          subtitle: const Text('Зв\'язок не рветься, коли додаток згорнуто чи відкрито галерею (видно сповіщення)'),
          value: _keep,
          onChanged: (v) async {
            setState(() => _keep = v);
            (await SharedPreferences.getInstance()).setBool('keep_ble', v);
          },
        ),
      ]),
    );
  }
}
