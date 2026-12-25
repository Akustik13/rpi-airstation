import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Як додаток тримає зв'язок зі станцією: автопідключення і Bluetooth у фоні (сторінка «Підключення»).
/// Сповіщення — на сторінці «Сповіщення» (notifications_page.dart), оновлення — на «Оновлення».
class ConnectionPrefsCard extends StatefulWidget {
  const ConnectionPrefsCard({super.key});
  @override
  State<ConnectionPrefsCard> createState() => _ConnectionPrefsCardState();
}

class _ConnectionPrefsCardState extends State<ConnectionPrefsCard> {
  bool _auto = true, _keep = true;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        _auto = p.getBool('auto_connect') ?? true;
        _keep = p.getBool('keep_ble') ?? true;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Column(children: [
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
