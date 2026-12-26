import 'package:material_ui/material_ui.dart';

import '../services/notif_log.dart';
import '../station.dart';
import 'account_page.dart';
import 'air_report_page.dart';
import 'common.dart';
import 'diary_page.dart';
import 'diary_risk_page.dart';
import 'notifications_page.dart';

/// «Повідомлення»: повний текст сповіщень, які показував додаток.
///
/// Тап по сповіщенню відкриває цю сторінку з ним угорі (повністю, текст можна виділити й скопіювати)
/// і кнопкою «Відкрити…», якщо воно стосується якоїсь сторінки. Нижче — попередні, тап розгортає.
class MessagesPage extends StatefulWidget {
  const MessagesPage({super.key, required this.station, this.focus, this.settings = true});
  final Station station;

  /// Кнопка «Що надсилати» → «Сповіщення» (немає, коли прийшли саме звідти).
  final bool settings;

  /// Ключ сповіщення, по якому тапнули ([NotifEntry.key]).
  final String? focus;

  @override
  State<MessagesPage> createState() => _MessagesPageState();
}

/// Що за сповіщення: значок і підпис каналу.
(IconData, String) notifKind(String channel) => switch (channel) {
  'diary' => (Icons.favorite_outline, 'Самопочуття'),
  'station' => (Icons.router_outlined, 'Стан станції'),
  'people' => (Icons.group_outlined, 'Люди'),
  'air_report' => (Icons.assessment_outlined, 'Звіти про повітря'),
  'air_alerts' => (Icons.air, 'Якість повітря'),
  'photo_send' => (Icons.photo_library_outlined, 'Фото на рамку'),
  'photo_today' => (Icons.wb_sunny_outlined, 'Спогади'),
  _ => (Icons.notifications_none, 'AirStation'),
};

String _when(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  final d0 = DateTime(n.year, n.month, n.day), d = DateTime(t.year, t.month, t.day);
  final days = d0.difference(d).inDays;
  if (days == 0) return 'сьогодні, $hm';
  if (days == 1) return 'вчора, $hm';
  return '${t.day.toString().padLeft(2, '0')}.${t.month.toString().padLeft(2, '0')}, $hm';
}

class _MessagesPageState extends State<MessagesPage> {
  List<NotifEntry>? _all;
  final _open = <String>{};

  @override
  void initState() {
    super.initState();
    _load();
    NotifLog.markSeen();
  }

  Future<void> _load() async {
    final l = await NotifLog.all();
    if (mounted) setState(() => _all = l);
  }

  /// Куди веде кнопка під повідомленням: (підпис, дія) або null.
  (String, VoidCallback)? _action(NotifEntry e) {
    void go(Widget Function() b) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => b()));
    if (e.target == 'diary' || (e.target.isEmpty && e.channel == 'diary')) {
      return ('Відкрити «Самопочуття»', () => go(() => const DiaryPage()));
    }
    if (e.target.startsWith('diary_risk')) {
      final i = e.target.indexOf(':');
      return ('Дізнатись більше', () => go(() => DiaryRiskPage(focus: i < 0 ? null : e.target.substring(i + 1))));
    }
    if (e.target.startsWith('air_report:')) {
      return (
        'Відкрити звіт',
        () => go(() => AirReportPage(station: widget.station, initial: e.target.substring('air_report:'.length))),
      );
    }
    if (e.target == 'airstation://people' || e.channel == 'people') {
      return ('Відкрити «Люди і акаунт»', () => go(() => AccountPage(station: widget.station)));
    }
    return null;
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Очистити повідомлення?'),
        content: const Text('Список у додатку стане порожнім. Сповіщення в шторці телефона не зміняться.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Скасувати')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Очистити')),
        ],
      ),
    );
    if (ok != true) return;
    await NotifLog.clear();
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final all = _all;
    final focus = all?.where((e) => e.key == widget.focus).firstOrNull;
    final rest = all?.where((e) => e != focus).toList() ?? const <NotifEntry>[];
    return Scaffold(
      appBar: AppBar(
        title: const Text('Повідомлення'),
        actions: [
          if (all != null && all.isNotEmpty)
            IconButton(tooltip: 'Очистити', icon: const Icon(Icons.delete_sweep_outlined), onPressed: _clear),
          if (widget.settings)
            IconButton(
              tooltip: 'Що надсилати',
              icon: const Icon(Icons.tune),
              onPressed: () => openNotifications(context, widget.station),
            ),
        ],
      ),
      body: all == null
          ? const Center(child: CircularProgressIndicator())
          : all.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  'Поки що повідомлень немає.\nТут буде повний текст кожного сповіщення додатка.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kMuted),
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (focus != null) _Full(e: focus, action: _action(focus)),
                if (widget.focus != null && focus == null)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text('Це сповіщення вже не збереглось.', style: TextStyle(color: kMuted)),
                  ),
                if (rest.isNotEmpty) SectionTitle(focus == null ? 'Усі повідомлення' : 'Раніше'),
                for (final e in rest)
                  _Item(
                    e: e,
                    open: _open.contains(e.key),
                    action: _action(e),
                    onTap: () => setState(() => _open.contains(e.key) ? _open.remove(e.key) : _open.add(e.key)),
                  ),
              ],
            ),
    );
  }
}

class _Head extends StatelessWidget {
  const _Head(this.e);
  final NotifEntry e;
  @override
  Widget build(BuildContext context) {
    final (icon, kind) = notifKind(e.channel);
    return Row(
      children: [
        Icon(icon, size: 16, color: kAccent),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            '$kind · ${_when(e.at)}',
            style: const TextStyle(color: kMuted, fontSize: 12),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

/// Сповіщення, по якому тапнули: повністю, текст виділяється.
class _Full extends StatelessWidget {
  const _Full({required this.e, this.action});
  final NotifEntry e;
  final (String, VoidCallback)? action;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Head(e),
          const SizedBox(height: 10),
          SelectableText(e.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          SelectableText(e.body, style: const TextStyle(fontSize: 16, height: 1.4)),
          if (action != null) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.tonal(onPressed: action!.$2, child: Text(action!.$1)),
            ),
          ],
        ],
      ),
    ),
  );
}

/// Попереднє сповіщення: два рядки, тап — повністю.
class _Item extends StatelessWidget {
  const _Item({required this.e, required this.open, required this.onTap, this.action});
  final NotifEntry e;
  final bool open;
  final VoidCallback onTap;
  final (String, VoidCallback)? action;
  @override
  Widget build(BuildContext context) => Card(
    margin: const EdgeInsets.only(bottom: 8),
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _Head(e),
            const SizedBox(height: 4),
            Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            open
                ? SelectableText(e.body, style: const TextStyle(height: 1.35))
                : Text(
                    e.body,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: kMuted, height: 1.35),
                  ),
            if (open && action != null)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(onPressed: action!.$2, child: Text(action!.$1)),
              ),
          ],
        ),
      ),
    ),
  );
}
