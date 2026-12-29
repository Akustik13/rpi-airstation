import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/air_report.dart';
import '../services/alerts.dart';
import '../services/app_mode.dart';
import '../services/diary.dart';
import '../services/notif_log.dart';
import '../services/photo_today.dart';
import '../station.dart';
import 'common.dart';
import 'diary_setup_page.dart';
import 'messages_page.dart';
import 'settings_home.dart' show openConnections;

/// Відкрити «Сповіщення» (дзвіночок у шапці, меню, Налаштування › Додаток).
void openNotifications(BuildContext context, Station st) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => NotificationsPage(station: st)));

/// Дзвіночок для шапки: з крапкою-лічильником, коли прийшли нові сповіщення.
class NotifBell extends StatelessWidget {
  const NotifBell({super.key, required this.station, this.compact = false});
  final Station station;
  final bool compact;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
        valueListenable: NotifLog.unread,
        builder: (context, n, _) => IconButton(
          tooltip: 'Сповіщення',
          visualDensity: compact ? VisualDensity.compact : null,
          onPressed: () => openNotifications(context, station),
          icon: Badge(
            isLabelVisible: n > 0,
            label: Text(n > 9 ? '9+' : '$n'),
            child: Icon(n > 0 ? Icons.notifications_active_outlined : Icons.notifications_none),
          ),
        ),
      );
}

/// «Сповіщення» — усе про сповіщення в одному місці: про що повідомляти (перемикачі просто тут), пороги,
/// о котрій звіти, нагадування щоденника, спогади фоторамки — і історія з повним текстом кожного.
class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key, required this.station});
  final Station station;

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  SharedPreferences? _p;
  List<NotifEntry>? _log;
  DiaryProfile? _diary;
  bool _diaryServer = true;
  bool? _permitted;

  /// Пороги розгорнуто (згорнуті — одним рядком зі значеннями, щоб уся сторінка вміщалась).
  bool _thr = false;

  @override
  void initState() {
    super.initState();
    _load();
    NotifLog.markSeen();
  }

  Future<void> _load() async {
    final p = await SharedPreferences.getInstance();
    final log = await NotifLog.all();
    final diary = await Diary.cachedProfile();
    final server = await Diary.configured().catchError((_) => false);
    final ok = await Alerts.permitted();
    if (!mounted) return;
    setState(() {
      _p = p;
      _log = log;
      _diary = diary;
      _diaryServer = server;
      _permitted = ok;
    });
    // профіль щоденника міг змінитись на іншому телефоні — свіжий із сервера (без зв'язку — той самий кеш)
    if (server) {
      final fresh = await Diary.profile();
      if (mounted) setState(() => _diary = fresh);
    }
  }

  Future<void> _reloadLog() async {
    final log = await NotifLog.all();
    if (mounted) setState(() => _log = log);
  }

  Future<void> _set(String key, bool v) async {
    if (v) await Alerts.requestPermission();
    await _p!.setBool(key, v);
    if (mounted) setState(() {});
    _recheck();
  }

  Future<void> _recheck() async {
    final ok = await Alerts.permitted();
    if (mounted && ok != _permitted) setState(() => _permitted = ok);
  }

  Future<void> _time(String key, String def) async {
    final t = await pickHHMM(context, _p!.getString(key) ?? def);
    if (t == null) return;
    await _p!.setString(key, hhmm(t));
    if (mounted) setState(() {});
  }

  /// Рядок: значок, назва, коротко коли/що, перемикач праворуч. Тап по рядку — [onTap] (напр. вибрати час).
  Widget _row(IconData icon, String title, String sub, bool on, ValueChanged<bool> onChanged, {VoidCallback? onTap}) =>
      ListTile(
        leading: Icon(icon, color: on ? kAccent : kMuted),
        title: Text(title),
        subtitle: Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
        trailing: Switch(value: on, onChanged: onChanged),
        onTap: onTap ?? () => onChanged(!on),
      );

  String _diaryText(DiaryProfile p) {
    if (!_diaryServer) return 'Щоденник працює через сервер — торкніться, щоб підключити';
    if (!p.done) return 'Щоденник ще не налаштовано — налаштувати';
    final l = [
      if (p.warn) 'попередження',
      if (p.checkins.isNotEmpty) '«Як ви?» о ${p.checkins.map((h) => '$h:00').join(', ')}',
      if (p.remind) 'нагадати відмітитись',
      switch (p.report) {
        'day' => 'звіт щовечора',
        'week' => 'звіт щотижня',
        'month' => 'звіт щомісяця',
        _ => '',
      },
    ].where((e) => e.isNotEmpty);
    return l.isEmpty ? 'Усе вимкнено' : l.join(' · ');
  }

  Future<void> _openDiary() async {
    final p = _diary ?? DiaryProfile();
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => p.done
          ? DiarySetupPage(initial: p, only: 'Нагадування й звіти')
          : const DiarySetupPage(wizard: true),
    ));
    final d = await Diary.cachedProfile();
    if (mounted) setState(() => _diary = d);
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    final st = widget.station;
    final has = AppMode.hasStation(st) && !AppMode.tagsOnly(st);
    return Scaffold(
      appBar: AppBar(title: const Text('Сповіщення')),
      body: p == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
              if (_permitted == false)
                Card(
                  color: const Color(0xFF3B2A12),
                  child: ListTile(
                    leading: const Icon(Icons.notifications_off_outlined, color: kWarn),
                    title: const Text('Android зараз не показує сповіщення AirStation'),
                    subtitle: const Text('Без дозволу нічого з цього списку не прийде.',
                        style: TextStyle(color: kMuted, fontSize: 12)),
                    trailing: FilledButton(
                      onPressed: () async {
                        await Alerts.requestPermission();
                        _recheck();
                      },
                      child: const Text('Дозволити'),
                    ),
                  ),
                ),
              if (has) ...[
                const SectionTitle('Повітря і станція'),
                Card(
                  child: Column(children: [
                    _row(
                      Icons.air,
                      'Погане повітря',
                      'CO₂, пил, VOC чи оцінка з міток і брелока вище порогу · не частіше, ніж раз на 30 хв, з мітки — на 3 год',
                      Alerts.enabled,
                      (v) async {
                        if (v) await Alerts.requestPermission();
                        setState(() => Alerts.enabled = v);
                        await Alerts.save();
                        _recheck();
                      },
                    ),
                    if (Alerts.enabled)
                      ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.only(left: 72, right: 16),
                        title: const Text('Пороги'),
                        subtitle: Text(
                          [for (final k in alertDefaults.keys) '${alertNames[k]} ${Alerts.thresholds[k]!.round()}'].join(' · '),
                          style: const TextStyle(color: kMuted, fontSize: 12),
                        ),
                        trailing: Icon(_thr ? Icons.expand_less : Icons.expand_more, color: kMuted),
                        onTap: () => setState(() => _thr = !_thr),
                      ),
                    if (Alerts.enabled && _thr) ...[
                      for (final k in alertDefaults.keys)
                        ListTile(
                          dense: true,
                          contentPadding: const EdgeInsets.only(left: 72, right: 24),
                          title: Text('${alertNames[k]} вище'),
                          trailing: Text('${Alerts.thresholds[k]!.round()} ${alertUnits[k]}'.trim(),
                              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                          onTap: () => _threshold(k),
                        ),
                      ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.only(left: 72, right: 24),
                        title: const Text('Надіслати тестове', style: TextStyle(color: kAccent)),
                        onTap: () async {
                          await Alerts.requestPermission();
                          await Alerts.test();
                          _reloadLog();
                        },
                      ),
                    ],
                    const Divider(height: 1, indent: 56),
                    _row(
                      Icons.power_off_outlined,
                      'Станція не на зв\'язку',
                      'Понад 10 хв без зв\'язку з сервером (перевірка у фоні раз на 15 хв)',
                      p.getBool('notify_offline') ?? true,
                      (v) => _set('notify_offline', v),
                    ),
                  ]),
                ),
              ],
              const SectionTitle('Звіти про повітря навколо вас'),
              Card(
                child: Column(children: [
                  _reportRow(Icons.wb_sunny_outlined, 'Ранковий звіт', 'ніч, сон, порада дня', AirReports.morningOn,
                      AirReports.morningAt, AirReports.morningDef),
                  const Divider(height: 1, indent: 56),
                  _reportRow(Icons.nights_stay_outlined, 'Вечірній звіт', 'підсумок дня, у неділю — тижня',
                      AirReports.eveningOn, AirReports.eveningAt, AirReports.eveningDef),
                ]),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 6, 4, 0),
                child: Text(
                  'Звіт може прийти на 15–30 хв пізніше: телефон сам вирішує, коли прокидатися у фоні. '
                  'Ранковий чекає сон із годинника до двох годин.',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
              ),
              const SectionTitle('Самопочуття'),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.favorite_outline, color: kAccent),
                  title: const Text('Нагадування й звіти щоденника'),
                  subtitle: Text(_diaryText(_diary ?? DiaryProfile()), style: const TextStyle(color: kMuted, fontSize: 12)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: _diaryServer ? _openDiary : () => openConnections(context, st),
                ),
              ),
              if (AppMode.showFrame(st)) ...[
                const SectionTitle('Фоторамка'),
                Card(
                  child: ListenableBuilder(
                    listenable: Listenable.merge([PhotoToday.enabled, PhotoToday.time]),
                    builder: (context, _) => _row(
                      Icons.photo_album_outlined,
                      'Спогади дня',
                      PhotoToday.enabled.value
                          ? 'Щодня о ${PhotoToday.time.value} · альбом дня й особливі дати · торкніться, щоб змінити час'
                          : 'Альбом дня й особливі дати',
                      PhotoToday.enabled.value,
                      (v) async {
                        if (v) await Alerts.requestPermission();
                        await PhotoToday.setEnabled(v);
                        _recheck();
                      },
                      onTap: PhotoToday.enabled.value
                          ? () async {
                              final t = await pickHHMM(context, PhotoToday.time.value);
                              if (t != null) await PhotoToday.setTime(hhmm(t));
                            }
                          : null,
                    ),
                  ),
                ),
              ],
              const Padding(
                padding: EdgeInsets.fromLTRB(4, 10, 4, 0),
                child: Text(
                  'Завжди приходять: запит на доступ до вашої станції і чи дійшли фото на рамку.',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
              ),
              const SectionTitle('Що приходило'),
              Card(child: Column(children: _history())),
            ]),
    );
  }

  Widget _reportRow(IconData icon, String title, String what, String onKey, String atKey, String def) {
    final p = _p!, on = p.getBool(onKey) ?? true, at = p.getString(atKey) ?? def;
    return _row(
      icon,
      title,
      on ? 'О $at · $what · торкніться, щоб змінити час' : what,
      on,
      (v) => _set(onKey, v),
      onTap: on ? () => _time(atKey, def) : null,
    );
  }

  Future<void> _threshold(String k) async {
    final c = TextEditingController(text: '${Alerts.thresholds[k]!.round()}');
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Поріг ${alertNames[k]}'),
        content: TextField(
          controller: c,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(suffixText: alertUnits[k]),
        ),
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
  }

  List<Widget> _history() {
    final log = _log ?? const <NotifEntry>[];
    void all() => Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => MessagesPage(station: widget.station, settings: false)))
        .then((_) => _reloadLog());
    if (log.isEmpty) {
      return const [
        ListTile(
          leading: Icon(Icons.inbox_outlined, color: kMuted),
          title: Text('Поки нічого', style: TextStyle(color: kMuted)),
          subtitle: Text('Тут буде повний текст кожного сповіщення', style: TextStyle(color: kMuted, fontSize: 12)),
        ),
      ];
    }
    return [
      for (final e in log.take(3))
        ListTile(
          leading: Icon(notifKind(e.channel).$1, color: kMuted),
          title: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: Text(e.body, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: kMuted, fontSize: 12)),
          onTap: () => Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => MessagesPage(station: widget.station, focus: e.key, settings: false)))
              .then((_) => _reloadLog()),
        ),
      const Divider(height: 1),
      ListTile(
        leading: const Icon(Icons.history, color: kAccent),
        title: Text('Усі повідомлення (${log.length})'),
        trailing: const Icon(Icons.chevron_right),
        onTap: all,
      ),
    ];
  }
}
