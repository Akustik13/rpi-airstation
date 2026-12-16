import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/connector.dart';
import '../services/provision.dart';
import '../station.dart';
import 'common.dart';

/// «Підключити станцію до інтернету»: логін веб-панелі → сервер віддає пароль станції →
/// додаток записує його на станцію (по поточному зв'язку, зазвичай Bluetooth) і вмикає хмару.
class CloudLinkPage extends StatefulWidget {
  const CloudLinkPage({super.key, required this.station});
  final Station station;
  @override
  State<CloudLinkPage> createState() => _CloudLinkPageState();
}

class _CloudLinkPageState extends State<CloudLinkPage> {
  final _host = TextEditingController(), _user = TextEditingController(), _pass = TextEditingController();
  final _stPass = TextEditingController();
  bool _manual = false, _busy = false, _done = false;
  String? _status, _err;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    _host.text = defaultHost(st);
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        _user.text = p.getString('hub_user') ?? '';
        _pass.text = p.getString('hub_pass') ?? '';
      });
    });
  }

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _err = null;
      _status = 'Отримую дані станції з сервера…';
    });
    try {
      final id = defaultId(st);
      Provision p;
      if (_manual) {
        p = Provision(host: _host.text.trim(), id: id, user: id, pass: _stPass.text);
      } else {
        try {
          p = await fetchProvision(_host.text.trim(), id, _user.text.trim(), _pass.text);
        } on ProvisionUnsupported {
          setState(() {
            _manual = true;
            _busy = false;
            _status = null;
            _err = 'Сервер не віддав дані станції «${defaultId(st)}» (ще не оновлений або інший ID). '
                'Можна ввести пароль станції вручну (STATION_PASS з налаштувань сервера).';
          });
          return;
        }
      }
      if (p.pass.isEmpty) throw Exception('порожній пароль станції');
      final toStation = st.connected && !stationCloudReady(st);
      setState(() => _status = toStation ? 'Записую на станцію і вмикаю інтернет…' : 'Зберігаю в телефоні…');
      if (!await applyProvision(st, p,
          appUser: _manual ? '' : _user.text.trim(), appPass: _manual ? '' : _pass.text, toStation: toStation)) {
        throw Exception(st.error ?? 'станція не прийняла налаштування');
      }
      if (!toStation) {
        setState(() {
          _done = true;
          _status = 'Готово! Станція вже в інтернеті, тепер і телефон знає дорогу до неї. '
              'Без Bluetooth додаток сам перейде на інтернет.';
        });
        return;
      }
      setState(() => _status = 'Станція підключається до сервера…');
      for (var i = 0; i < 30 && mounted; i++) {
        final c = st.moduleStatus['cloud'] ?? '';
        if (c == 'connected') break;
        await Future.delayed(const Duration(seconds: 1));
      }
      final c = st.moduleStatus['cloud'] ?? '';
      setState(() {
        _done = true;
        _status = c == 'connected'
            ? 'Готово! Станція на зв\'язку через інтернет — тепер нею можна керувати звідусіль.'
            : c.startsWith('error')
                ? 'Налаштування записано, але станція повідомляє: $c'
                : 'Налаштування записано. Станція підключиться за хвилину (стан: ${c.isEmpty ? 'невідомо' : c}).';
      });
    } catch (e) {
      setState(() => _err = '$e'.replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _f(TextEditingController c, String label, {bool obscure = false}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          obscureText: obscure,
          enabled: !_busy,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Станція в інтернеті')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          const Text(
            'Один раз введіть логін і пароль веб-панелі сервера. Додаток сам візьме з сервера дані станції, '
            'передасть їх станції й увімкне на ній інтернет-зв\'язок.',
            style: TextStyle(color: kMuted),
          ),
          const SizedBox(height: 16),
          _f(_host, 'Сервер'),
          if (!_manual) ...[
            _f(_user, 'Логін веб-панелі'),
            _f(_pass, 'Пароль веб-панелі', obscure: true),
          ] else
            _f(_stPass, 'Пароль станції (STATION_PASS)', obscure: true),
          FilledButton.icon(
            onPressed: _busy ? null : _go,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.cloud_upload_outlined),
            label: Text(_done ? 'Ще раз' : 'Підключити'),
          ),
          if (_status != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text(_status!)),
          if (_err != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text(_err!, style: const TextStyle(color: kBad))),
          if (_done)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OutlinedButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Готово')),
            ),
        ]),
      );
}

/// Картка на головній: станція ще не в інтернеті, або телефон не знає, як до неї через інтернет.
class CloudLinkBanner extends StatelessWidget {
  const CloudLinkBanner({super.key, required this.station});
  final Station station;
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool?>(
        valueListenable: Connector.phoneCloudReady,
        builder: (context, phoneOk, _) => _build(context, phoneOk),
      );

  Widget _build(BuildContext context, bool? phoneOk) {
    if (!station.connected || station.lost || station.settings.isEmpty || station.label.startsWith('Демо')) {
      return const SizedBox.shrink();
    }
    final stationOk = stationCloudReady(station);
    if (stationOk && phoneOk != false) return const SizedBox.shrink();
    final title = stationOk ? 'Телефон не знає дороги через інтернет' : 'Станція ще не в інтернеті';
    final sub = stationOk
        ? 'Збережіть вхід до сервера — без Bluetooth додаток сам перейде на інтернет'
        : 'Підключіть її до сервера — і керуйте звідусіль';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        color: const Color(0xFF12324A),
        child: ListTile(
          leading: const Icon(Icons.cloud_off, color: kWarn),
          title: Text(title),
          subtitle: Text(sub, style: const TextStyle(color: kMuted)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => CloudLinkPage(station: station))),
        ),
      ),
    );
  }
}
