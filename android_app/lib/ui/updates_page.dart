import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../services/hub_update.dart';
import '../services/station_ota.dart';
import '../services/update_check.dart';
import '../station.dart';
import 'common.dart';

/// Усі оновлення в одному місці: додаток, сервер (хаб на NAS), станція.
class UpdatesPage extends StatefulWidget {
  const UpdatesPage({super.key, required this.station});
  final Station station;
  @override
  State<UpdatesPage> createState() => _UpdatesPageState();
}

class _UpdatesPageState extends State<UpdatesPage> {
  Station get st => widget.station;

  // додаток
  UpdateInfo? _app;
  String _appMsg = '';
  bool _appBusy = false;

  // сервер
  HubVersion? _hub;
  String _hubMsg = '';
  bool _hubBusy = false, _hubFollow = false;

  // станція: оновлення стежиться й тоді, коли сторінку закрили
  late final StationOta _sta = StationOta.of(st);

  @override
  void initState() {
    super.initState();
    _checkApp();
    _checkHub();
    if (kIsWeb && Uri.base.queryParameters['otarun'] == '1') {
      _sta.check().then((_) => _sta.apply()); // демо: хід оновлення
    } else {
      _checkStation();
    }
  }

  Future<void> _checkApp() async {
    setState(() => _appBusy = true);
    try {
      _app = await Updater.check(force: true);
      _appMsg = _app == null ? 'Найновіша версія' : 'Є нова збірка ${_app!.build}';
    } catch (e) {
      _appMsg = 'Не вдалося перевірити: $e';
    }
    if (mounted) setState(() => _appBusy = false);
  }

  Future<void> _checkHub({bool force = false}) async {
    setState(() {
      _hubBusy = true;
      if (force) _hubMsg = 'Перевіряю…';
    });
    try {
      _hub = await HubUpdate.version(force: force);
      _hubMsg = _hub!.error != null
          ? 'Не вдалося перевірити: ${_hub!.error}'
          : _hub!.building
          ? 'Нова версія ще збирається на GitHub — спробуйте за кілька хвилин'
          : _hub!.available
          ? 'Є оновлення: ${HubVersion.label('${_hub!.latest['sha'] ?? ''}', '${_hub!.latest['date'] ?? ''}')}'
          : 'Найновіша версія';
    } catch (e) {
      _hubMsg = '$e'.replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => _hubBusy = false);
  }

  Future<void> _updateHub() async {
    final old = _hub?.sha ?? '';
    setState(() {
      _hubFollow = true;
      _hubMsg = 'Запускаю оновлення…';
    });
    final err = await HubUpdate.start();
    if (err != null) {
      if (mounted) {
        setState(() {
          _hubFollow = false;
          _hubMsg = 'Не запустилось: $err';
        });
      }
      return;
    }
    await for (final m in HubUpdate.follow(old)) {
      if (!mounted) return;
      setState(() => _hubMsg = m);
    }
    if (mounted) setState(() => _hubFollow = false);
    _checkHub();
  }

  void _checkStation() {
    if (st.connected) unawaited(_sta.check());
  }

  Future<void> _updateStation(OtaInfo i) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Оновити станцію до ${i.remote}?'),
        content: const Text(
          'Станція завантажить нову версію і перезавантажиться: 1–2 хв без зв\'язку. Сторінку можна закрити.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Ні')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Оновити')),
        ],
      ),
    );
    if (ok == true) unawaited(_sta.apply());
  }

  // слухає і станцію: після перезапуску вона з'єднується знову — «Перевірити» має ожити
  Widget _stationCard() => ListenableBuilder(
    listenable: Listenable.merge([_sta.state, st]),
    builder: (context, _) {
      final s = _sta.state.value;
      final i = s.info;
      final upd = s.stage == OtaStage.updating;
      final ver = s.stage == OtaStage.done ? s.version : (i?.local ?? st.state?['ver']?.toString());
      return _card(
        icon: Icons.router_outlined,
        title: 'Станція',
        version: [
          if (ver != null) 'Встановлено: $ver',
          if (i != null && i.hasUpdate && s.stage != OtaStage.done) 'нова: ${i.remote}',
        ].join(' · '),
        msg: s.stage == OtaStage.idle && !st.connected ? 'Немає зв\'язку зі станцією' : s.text,
        msgColor: switch (s.stage) {
          OtaStage.done => kGood,
          OtaStage.failed => kBad,
          _ => null,
        },
        busy: s.stage == OtaStage.checking,
        onCheck: st.connected && !upd ? _checkStation : null,
        action: upd
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(value: (s.step + 1) / (otaSteps + 1)),
                  const SizedBox(height: 6),
                  const Text(
                    'Сторінку можна закрити — станція оновиться сама.',
                    style: TextStyle(color: kMuted, fontSize: 12),
                  ),
                ],
              )
            : s.stage == OtaStage.failed
            ? const Text(
                'Можна оновити й на самій станції: «Про пристрій» → «Оновити».',
                style: TextStyle(color: kMuted, fontSize: 12),
              )
            : i != null && i.hasUpdate && s.stage == OtaStage.ready
            ? FilledButton.icon(
                onPressed: () => _updateStation(i),
                icon: const Icon(Icons.system_update),
                label: Text('Оновити станцію до ${i.remote}'),
              )
            : null,
      );
    },
  );

  Widget _card({
    required IconData icon,
    required String title,
    required String version,
    required String msg,
    required bool busy,
    required VoidCallback? onCheck,
    Widget? action,
    Color? msgColor,
  }) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: kAccent),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                    if (version.isNotEmpty) Text(version, style: const TextStyle(color: kMuted, fontSize: 12)),
                  ],
                ),
              ),
              if (busy)
                const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              else
                TextButton(onPressed: onCheck, child: const Text('Перевірити')),
            ],
          ),
          if (msg.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 36, top: 4),
              child: Text(msg, style: TextStyle(color: msgColor)),
            ),
          if (action != null) Padding(padding: const EdgeInsets.only(left: 36, top: 8), child: action),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final hub = _hub;
    return Scaffold(
      appBar: AppBar(title: const Text('Оновлення')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _card(
            icon: Icons.phone_android,
            title: 'Додаток',
            version: Updater.current.isEmpty ? '' : 'Встановлено: ${Updater.current}',
            msg: _appMsg,
            busy: _appBusy,
            onCheck: _checkApp,
            action: _app == null
                ? null
                : FilledButton.icon(
                    onPressed: () => Updater.install(_app!),
                    icon: const Icon(Icons.system_update),
                    label: const Text('Оновити додаток'),
                  ),
          ),
          _card(
            icon: Icons.dns_outlined,
            title: 'Сервер (NAS)',
            version: hub == null ? '' : 'Версія: ${HubVersion.label(hub.sha, hub.built)}',
            msg: _hubMsg,
            busy: _hubBusy || _hubFollow,
            onCheck: () => _checkHub(force: true),
            action: hub != null && hub.available && !_hubFollow
                ? hub.updater
                      ? FilledButton.icon(
                          onPressed: _updateHub,
                          icon: const Icon(Icons.system_update),
                          label: const Text('Оновити сервер'),
                        )
                      : const Text(
                          'Автооновлення на NAS не налаштовано — оновіть контейнер у Container Manager.',
                          style: TextStyle(color: kMuted, fontSize: 12),
                        )
                : null,
          ),
          _stationCard(),
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text(
              'Сервер оновлюється з GitHub (нові образи збираються автоматично після змін). '
              'Під час оновлення сервер і хмара недоступні до хвилини.',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
