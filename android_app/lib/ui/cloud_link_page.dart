import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/connector.dart';
import '../services/pairing.dart';
import '../services/provision.dart';
import '../station.dart';
import '../transport/cloud_transport.dart';
import 'common.dart';

/// «Підключення через інтернет» — одне поле: пароль сервера (веб-панелі).
/// Адреса, ID станції й логін підставляються самі (змінити — у «Додатково»).
/// Сервер віддає дані станції (provision) → якщо станція поруч і ще не в інтернеті, додаток записує їх їй,
/// телефон зберігає свій вхід → перевіряємо зв'язок через інтернет.
class CloudLinkPage extends StatefulWidget {
  const CloudLinkPage({super.key, required this.station});
  final Station station;
  @override
  State<CloudLinkPage> createState() => _CloudLinkPageState();
}

class _CloudLinkPageState extends State<CloudLinkPage> {
  final _pass = TextEditingController();
  final _host = TextEditingController(), _id = TextEditingController(), _user = TextEditingController();
  final _lan = TextEditingController(), _stPass = TextEditingController();
  bool _busy = false, _done = false, _more = false, _show = false, _needLogin = false, _manual = false;
  String? _status, _err;

  Station get st => widget.station;

  @override
  void initState() {
    super.initState();
    _host.text = defaultHost(st);
    _id.text = defaultId(st);
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        if ((p.getString('cloud_host') ?? '').startsWith('http')) _host.text = p.getString('cloud_host')!;
        if ((p.getString('cloud_device_id') ?? '').isNotEmpty && !st.connected) _id.text = p.getString('cloud_device_id')!;
        _user.text = p.getString('hub_user') ?? '';
        _pass.text = p.getString('hub_pass') ?? '';
        _lan.text = p.getString('cloud_lan') ?? kDefaultLanHost;
      });
    });
  }

  Future<void> _go() async {
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _err = null;
      _done = false;
      _status = 'Перевіряю пароль на сервері…';
    });
    try {
      final host = _host.text.trim(), id = _id.text.trim();
      final sp = await SharedPreferences.getInstance();
      await sp.setString('cloud_lan', _lan.text.trim());
      Provision p;
      if (_manual) {
        p = Provision(host: host, id: id, user: id, pass: _stPass.text, appUser: _user.text.trim());
      } else {
        try {
          p = await fetchProvision(host, id, _user.text.trim(), _pass.text);
        } on ProvisionAuth catch (e) {
          setState(() {
            if (e.needLogin) {
              _needLogin = true;
              _more = true;
              _err = 'Сервер ще старої версії — введіть також логін веб-панелі (у «Додатково»).';
            } else {
              _err = 'Сервер не прийняв пароль${_user.text.trim().isEmpty ? '' : ' або логін'}.';
            }
            _status = null;
          });
          return;
        } on ProvisionUnsupported {
          setState(() {
            _manual = true;
            _more = true;
            _status = null;
            _err = 'Сервер не віддав дані станції «$id» (старий сервер або інший ID). '
                'Можна ввести пароль станції вручну в «Додатково».';
          });
          return;
        }
      }
      if (p.pass.isEmpty) throw Exception('сервер не віддав пароль станції');
      final appUser = p.appUser.isNotEmpty ? p.appUser : _user.text.trim();
      final toStation = st.connected && !st.label.startsWith('Демо') && !stationCloudReady(st);
      if (toStation) setState(() => _status = 'Передаю станції дані для інтернету…');
      if (!await applyProvision(st, p, appUser: appUser, appPass: appUser.isEmpty ? '' : _pass.text, toStation: toStation)) {
        throw Exception(st.error ?? 'станція не прийняла налаштування');
      }
      if (toStation) {
        setState(() => _status = 'Станція підключається до сервера…');
        for (var i = 0; i < 20 && mounted; i++) {
          if ((st.moduleStatus['cloud'] ?? '') == 'connected') break;
          await Future.delayed(const Duration(seconds: 1));
        }
      }
      // перевірка: телефон сам через інтернет (окреме з'єднання, поточне не чіпаємо)
      setState(() => _status = 'Перевіряю зв\'язок телефона через інтернет…');
      final cfg = await Connector.savedCloud();
      String? phoneErr;
      if (cfg == null) {
        phoneErr = 'не збережено';
      } else {
        final t = CloudTransport(cfg);
        try {
          await t.open().timeout(const Duration(seconds: 12));
        } catch (e) {
          phoneErr = '$e'.replaceFirst('Exception: ', '');
        } finally {
          await t.close();
        }
      }
      connector.cloudError.value = phoneErr;
      final stCloud = st.moduleStatus['cloud'] ?? '';
      setState(() {
        _done = phoneErr == null;
        _status = null;
        if (phoneErr != null) {
          _err = 'Пароль прийнято, але телефон не зміг підключитися через інтернет: $phoneErr';
        } else {
          _status = [
            '✓ Телефон підключається через інтернет.',
            if (toStation)
              stCloud == 'connected'
                  ? '✓ Станція в інтернеті.'
                  : '… Станція ще підключається (${stCloud.isEmpty ? 'стан невідомий' : stCloud}).',
            'Тепер без Bluetooth додаток сам перейде на інтернет.',
          ].join('\n');
        }
      });
      // нова установка без Bluetooth: одразу підключаємось через інтернет і йдемо на головну
      if (_done && (!st.connected || st.lost)) {
        setState(() => _status = '${_status ?? ''}\nПідключаюсь до станції…');
        if (st.connected) await st.disconnect(keepData: true);
        final ok = await connector.run(manual: true);
        if (!mounted) return;
        if (ok) {
          Navigator.of(context).popUntil((r) => r.isFirst);
          return;
        }
        setState(() => _err = 'Станція не відповідає через інтернет: ${connector.cloudError.value ?? st.error ?? 'немає відповіді'}. '
            'Можливо, вона ще не підключена до сервера — тоді один раз підключіться до неї по Bluetooth.');
      }
    } catch (e) {
      setState(() {
        _status = null;
        _err = '$e'.replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _f(TextEditingController c, String label, {bool obscure = false, String? hint}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: c,
          obscureText: obscure,
          enabled: !_busy,
          decoration: InputDecoration(labelText: label, helperText: hint, border: const OutlineInputBorder()),
        ),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Через інтернет')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          const Text(
            'Введіть пароль сервера (той, з яким входите у веб-панель). Усе інше додаток налаштує сам — '
            'і телефон, і станцію.',
            style: TextStyle(color: kMuted),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _pass,
            obscureText: !_show,
            enabled: !_busy && !_manual,
            autofocus: _pass.text.isEmpty,
            onSubmitted: (_) => _go(),
            decoration: InputDecoration(
              labelText: 'Пароль сервера',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.key),
              suffixIcon: IconButton(
                icon: Icon(_show ? Icons.visibility_off : Icons.visibility),
                onPressed: () => setState(() => _show = !_show),
              ),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _go,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.cloud_done_outlined),
            label: const Text('Підключити'),
          ),
          if (_status != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text(_status!, style: TextStyle(color: _done ? kGood : null))),
          if (_err != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text(_err!, style: const TextStyle(color: kBad))),
          if (_done)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OutlinedButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Готово')),
            ),
          const SizedBox(height: 12),
          Theme(
            data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              key: ValueKey(_more),
              initiallyExpanded: _more,
              tilePadding: EdgeInsets.zero,
              title: const Text('Додатково', style: TextStyle(color: kMuted)),
              children: [
                _f(_host, 'Сервер'),
                _f(_id, 'ID станції'),
                _f(_user, 'Логін веб-панелі', hint: _needLogin ? 'потрібен для цього сервера' : 'зазвичай не потрібен'),
                _f(_lan, 'Сервер у домашній мережі (запасний)'),
                if (_manual) _f(_stPass, 'Пароль станції (STATION_PASS)', obscure: true),
              ],
            ),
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
        ? 'Введіть пароль сервера — і без Bluetooth додаток сам перейде на інтернет'
        : 'Лише пароль сервера — і керуйте звідусіль';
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
