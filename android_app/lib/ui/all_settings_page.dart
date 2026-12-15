import 'package:material_ui/material_ui.dart';

import '../station.dart';
import 'common.dart';

/// «Усі налаштування станції»: будується зі схеми станції (op `settings_schema`),
/// тож нові налаштування з'являються в додатку без його оновлення.
/// Якщо станція схеми ще не має — показує всі ключі з settings_get як текстові поля.
class AllSettingsPage extends StatefulWidget {
  const AllSettingsPage({super.key, required this.station});
  final Station station;
  @override
  State<AllSettingsPage> createState() => _AllSettingsPageState();
}

class _AllSettingsPageState extends State<AllSettingsPage> {
  List<Map<String, dynamic>>? _schema;
  bool _fallback = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await widget.station.request('settings_schema');
      final list = (r['items'] ?? r['schema'] ?? r['list']) as List?;
      _schema = (list ?? []).map((e) => (e as Map).cast<String, dynamic>()).toList();
    } catch (e) {
      _fallback = true;
      _schema = [
        for (final k in widget.station.settings.keys.toList()..sort())
          {'key': k, 'group': 'Усі', 'title': k, 'type': k.contains('pass') || k.contains('pin') ? 'secret' : 'text'},
      ];
    }
    try {
      await widget.station.refreshAll();
    } catch (e) {
      _err = '$e';
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final sc = _schema;
    return Scaffold(
      appBar: AppBar(title: const Text('Усі налаштування станції')),
      body: sc == null
          ? const Center(child: CircularProgressIndicator())
          : ListenableBuilder(
              listenable: widget.station,
              builder: (context, _) {
                final groups = <String, List<Map<String, dynamic>>>{};
                for (final it in sc) {
                  groups.putIfAbsent('${it['group'] ?? 'Інше'}', () => []).add(it);
                }
                return ListView(padding: const EdgeInsets.all(16), children: [
                  if (_fallback)
                    const Text('Станція ще не надсилає опис налаштувань — показую всі ключі як є. '
                        'Після оновлення станції тут будуть зручні перемикачі.',
                        style: TextStyle(color: kMuted)),
                  if (_err != null) Text(_err!, style: const TextStyle(color: kBad)),
                  for (final g in groups.entries) ...[
                    SectionTitle(g.key),
                    Card(child: Column(children: [for (final it in g.value) _item(context, it)])),
                  ],
                ]);
              },
            ),
    );
  }

  Widget _item(BuildContext context, Map<String, dynamic> it) {
    final st = widget.station;
    final key = '${it['key']}';
    final title = '${it['title'] ?? key}';
    final hintText = [
      if (it['hint'] != null && '${it['hint']}'.isNotEmpty) '${it['hint']}',
      if (it['restart'] == true) 'діє після перезапуску станції',
    ].join(' · ');
    final hint = hintText.isEmpty ? null : Text(hintText, style: const TextStyle(color: kMuted, fontSize: 12));
    final unit = it['unit'] == null ? '' : ' ${it['unit']}';
    final v = st.settings[key] ?? '${it['value'] ?? it['default'] ?? ''}';
    switch ('${it['type']}') {
      case 'bool':
        return SwitchListTile(
          title: Text(title),
          subtitle: hint,
          value: v == '1' || v == 'true',
          onChanged: (x) => st.saveSettings({key: x ? '1' : '0'}),
        );
      case 'choice':
        final opts = ((it['options'] as List?) ?? []).map((o) => o is List ? ['${o[0]}', '${o[1]}'] : ['$o', '$o']).toList();
        return ListTile(
          title: Text(title),
          subtitle: hint,
          trailing: DropdownButton<String>(
            value: opts.any((o) => o[0] == v) ? v : null,
            underline: const SizedBox(),
            items: [for (final o in opts) DropdownMenuItem(value: o[0], child: Text(o[1]))],
            onChanged: (x) => st.saveSettings({key: x!}),
          ),
        );
      case 'time':
        return ListTile(
          title: Text(title),
          subtitle: hint,
          trailing: Text(v.isEmpty ? '—' : v, style: const TextStyle(fontSize: 18)),
          onTap: () async {
            final t = await pickHHMM(context, v.isEmpty ? '00:00' : v);
            if (t != null) await st.saveSettings({key: hhmm(t)});
          },
        );
      case 'int':
      case 'float':
        final mn = (it['min'] as num?)?.toDouble(), mx = (it['max'] as num?)?.toDouble();
        final cur = double.tryParse(v);
        if (mn != null && mx != null && cur != null && (mx - mn) <= 200) {
          return _SliderItem(
            title: title,
            unit: unit,
            min: mn,
            max: mx,
            step: (it['step'] as num?)?.toDouble() ?? (it['type'] == 'int' ? 1 : 0.1),
            value: cur.clamp(mn, mx),
            isInt: it['type'] == 'int',
            onSave: (x) => st.saveSettings({key: x}),
          );
        }
        return _textTile(context, key, title, '$v$unit', hint, kb: TextInputType.number);
      case 'action':
        return ListTile(
          leading: const Icon(Icons.play_circle_outline, color: kAccent),
          title: Text(title),
          subtitle: hint,
          onTap: () async {
            if (it['confirm'] == true) {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(title),
                  content: const Text('Виконати на станції?'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ні')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Так')),
                  ],
                ),
              );
              if (ok != true) return;
            }
            final done = await st.command('action', {'name': key});
            if (done && key == 'ota_check') {
              try {
                final r = await st.request('action', {'name': 'ota_check'});
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text('Станція: ${r['local'] ?? '?'} · на GitHub: ${r['remote'] ?? '?'}'
                          '${r['avail'] == true ? ' — є оновлення' : ''}')));
                }
                return;
              } catch (_) {}
            }
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(done ? 'Готово: $title' : (st.error ?? 'Помилка'))));
            }
          },
        );
      case 'secret':
        return _textTile(context, key, title, (v.isEmpty) ? 'не задано' : 'задано', hint, secret: true);
      default:
        return _textTile(context, key, title, v.isEmpty ? '—' : '$v$unit', hint);
    }
  }

  Widget _textTile(BuildContext context, String key, String title, String shown, Widget? hint,
          {bool secret = false, TextInputType? kb}) =>
      ListTile(
        title: Text(title),
        subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(shown, style: const TextStyle(color: kAccent)),
          ?hint,
        ]),
        onTap: () async {
          final c = TextEditingController(text: secret ? '' : (widget.station.settings[key] ?? ''));
          final v = await showDialog<String>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: Text(title),
              content: TextField(controller: c, autofocus: true, obscureText: secret, keyboardType: kb),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
                FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Зберегти')),
              ],
            ),
          );
          if (v != null) await widget.station.saveSettings({key: v});
        },
      );
}

class _SliderItem extends StatefulWidget {
  const _SliderItem({
    required this.title,
    required this.unit,
    required this.min,
    required this.max,
    required this.step,
    required this.value,
    required this.isInt,
    required this.onSave,
  });
  final String title, unit;
  final double min, max, step, value;
  final bool isInt;
  final ValueChanged<String> onSave;
  @override
  State<_SliderItem> createState() => _SliderItemState();
}

class _SliderItemState extends State<_SliderItem> {
  double? _v;
  String _f(double x) => widget.isInt ? x.round().toString() : x.toStringAsFixed(1);
  @override
  Widget build(BuildContext context) {
    final v = _v ?? widget.value;
    final div = ((widget.max - widget.min) / widget.step).round();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(widget.title)),
          Text('${_f(v)}${widget.unit}', style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
        Slider(
          value: v,
          min: widget.min,
          max: widget.max,
          divisions: div > 0 && div <= 400 ? div : null,
          onChanged: (x) => setState(() => _v = x),
          onChangeEnd: (x) {
            widget.onSave(_f(x));
            setState(() => _v = null);
          },
        ),
      ]),
    );
  }
}
