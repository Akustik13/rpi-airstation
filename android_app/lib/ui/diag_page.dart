import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'common.dart';

/// Самоперевірка станції (op `diag`, docs/PROTOCOL.md): стан BLE, перевірки, журнал.
class DiagPage extends StatefulWidget {
  const DiagPage({super.key, required this.station});
  final Station station;
  @override
  State<DiagPage> createState() => _DiagPageState();
}

class _DiagPageState extends State<DiagPage> {
  Map<String, dynamic>? _d;
  String? _err;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _run(false);
  }

  Future<void> _run(bool full) async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final r = await widget.station.request('diag', full ? {'run': true} : null);
      _d = r;
    } catch (e) {
      _err = '$e'.contains('unknown_op') ? 'Станція ще не вміє діагностику — оновіть її до v6.41+' : '$e';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final ble = ((_d?['ble'] as Map?) ?? {}).cast<String, dynamic>();
    final status = ((_d?['status'] as Map?) ?? {}).map((k, v) => MapEntry('$k', '$v'));
    final checks = ((ble['checks'] as List?) ?? []).cast<Map>();
    final log = ((ble['log'] as List?) ?? []).map((e) => '$e').toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Діагностика станції')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : () => _run(true),
        icon: _busy
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.play_arrow),
        label: const Text('Перевірити'),
      ),
      body: _d == null && _busy
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 96), children: [
              if (_err != null) Text(_err!, style: const TextStyle(color: kBad)),
              if (status.isNotEmpty)
                Wrap(spacing: 8, runSpacing: 8, children: [
                  for (final mod in ['ble', 'cloud'])
                    if (status.containsKey(mod))
                      () {
                        final (t, c, i) = moduleBadge(mod, status[mod]);
                        return StatusChip(text: t, color: c, icon: i);
                      }(),
                ]),
              if (ble.isNotEmpty) ...[
                const SectionTitle('Bluetooth'),
                Card(
                  child: Column(children: [
                    if (ble['detail'] != null) _kv('Стан', '${ble['state'] ?? ''} ${ble['detail']}'.trim()),
                    if (ble['address'] != null) _kv('Адреса', '${ble['address']}'),
                    if (ble['bluez'] != null) _kv('BlueZ', '${ble['bluez']}'),
                    if (ble['clients'] != null) _kv('Підключено телефонів', '${ble['clients']}'),
                    if (ble['hint'] != null && '${ble['hint']}'.isNotEmpty)
                      ListTile(
                        leading: const Icon(Icons.lightbulb_outline, color: kWarn),
                        title: Text('${ble['hint']}'),
                      ),
                  ]),
                ),
              ],
              if (checks.isNotEmpty) ...[
                const SectionTitle('Перевірки'),
                Card(
                  child: Column(children: [
                    for (final c in checks)
                      ListTile(
                        leading: Icon(
                          c['ok'] == true ? Icons.check_circle : (c['ok'] == false ? Icons.cancel : Icons.help_outline),
                          color: c['ok'] == true ? kGood : (c['ok'] == false ? kBad : kMuted),
                        ),
                        title: Text('${c['title'] ?? c['id']}'),
                        subtitle: (c['detail'] ?? '').toString().isEmpty
                            ? null
                            : Text('${c['detail']}', style: const TextStyle(color: kMuted)),
                      ),
                  ]),
                ),
              ],
              if (log.isNotEmpty) ...[
                const SectionTitle('Журнал'),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(log.join('\n'),
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 12, color: kMuted)),
                  ),
                ),
              ],
            ]),
    );
  }

  Widget _kv(String k, String v) => ListTile(
        dense: true,
        title: Text(k, style: const TextStyle(color: kMuted)),
        trailing: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 220),
          child: Text(v, textAlign: TextAlign.right, overflow: TextOverflow.ellipsis, maxLines: 2),
        ),
      );
}
