import 'dart:async';

import 'package:geolocator/geolocator.dart';
import 'package:material_ui/material_ui.dart';

import '../services/tag_store.dart';
import '../services/whereabouts.dart';
import '../services/with_me.dart';
import '../station.dart';
import 'common.dart';
import 'where_health.dart';
import 'where_map_page.dart';

/// «Де я — мікроклімат»: брелок, мітки кімнат, спальня, станція і геолокація → щоденник бере повітря там,
/// де людина. Угорі — де ви зараз і звідки дані; «Зі мною» (не вдома — брелок на Головній і у віджеті); далі — як часто
/// слухати (готові набори + «Детально»), ваші мітки, день відрізками, як це працює.
class WhereaboutsPage extends StatefulWidget {
  const WhereaboutsPage({super.key, required this.station});
  final Station station;

  @override
  State<WhereaboutsPage> createState() => _WhereaboutsPageState();
}

class _WhereaboutsPageState extends State<WhereaboutsPage> {
  WhereCfg c = Whereabouts.cfg.copy();
  Map<String, dynamic>? srv;
  List<WhereSeg>? segs;
  bool checking = false, more = false, how = false;
  int queued = 0;
  (double, double)? home;

  /// Домашні мережі «Зі мною», мережа телефона зараз і дозвіл на місце (без нього Android назви не показує).
  List<String> wifi = [];
  String? wifiNow;
  LocationPermission? perm;

  /// Що заважає записувати місця у фоні (дозвіл «Завжди», економія батареї, зупинена служба запису).
  WhereHealth health = const WhereHealth();

  /// Скільки записано сьогодні (лічать додаток, служба запису і фонова перевірка).
  WhereStat stat = const WhereStat();

  @override
  void initState() {
    super.initState();
    WhereCfg.load().then((v) {
      if (mounted) setState(() => c = v);
      _reload();
    });
    _wifi();
  }

  Future<void> _health() async {
    final h = await Whereabouts.health(), s = await WhereStat.load();
    if (mounted) {
      setState(() {
        health = h;
        stat = s;
      });
    }
  }

  Future<void> _wifi() async {
    unawaited(_health());
    final l = await WithMe.homeWifi(), n = await WithMe.wifiName();
    LocationPermission? pm;
    try {
      pm = await Geolocator.checkPermission();
    } catch (_) {}
    if (mounted) {
      setState(() {
        wifi = l;
        wifiNow = n;
        perm = pm;
      });
    }
  }

  Future<void> _reload() async {
    final s = await Whereabouts.serverNow();
    final q = await Whereabouts.queued();
    List<WhereSeg>? d;
    try {
      d = await Whereabouts.day();
    } catch (_) {}
    if (mounted) {
      setState(() {
        srv = s;
        segs = d;
        queued = q;
      });
    }
  }

  Future<void> _save(WhereCfg n, {bool askLoc = false}) async {
    setState(() => c = n);
    if (askLoc && n.on && n.geo != 'off') await _askLocation(n);
    await Whereabouts.apply(n);
    await Whereabouts.serviceSettled(); // службі запису треба секунда-дві, щоб запуститись
    await _health();
    if (mounted) setState(() {});
  }

  /// Дозвіл на місце: «під час використання»; для фону (bg) — ще й «Завжди», з поясненням.
  Future<void> _askLocation(WhereCfg n) async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Whereabouts.askLocation();
    if (n.listen == 'bg' && perm == LocationPermission.whileInUse && mounted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Місце у фоні'),
          content: const Text(
            'Щоб раз на 15 хв брати місце, коли додаток закритий, Android попросить «Дозволити завжди».\n\n'
            'Без цього місце береться лише тоді, коли додаток відкритий, а мітки слухаються як і раніше.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Не треба')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Дозволити')),
          ],
        ),
      );
      if (ok == true) await Whereabouts.askLocation(always: true);
    }
  }

  Future<void> _checkNow() async {
    setState(() => checking = true);
    await Whereabouts.check(why: 'manual', manual: true);
    await _reload();
    await _health();
    if (mounted) setState(() => checking = false);
  }

  @override
  Widget build(BuildContext context) {
    final metas = TagStore.tags.value;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Де я — мікроклімат'),
        actions: [
          IconButton(
            tooltip: 'Карта',
            icon: const Icon(Icons.map_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WhereMapPage())),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          ValueListenableBuilder(
            valueListenable: Whereabouts.now,
            builder: (_, now, _) => _NowCard(
              now: now,
              srv: srv,
              checking: checking,
              on: c.on,
              onCheck: _checkNow,
            ),
          ),
          ValueListenableBuilder(valueListenable: Whereabouts.problem, builder: (_, p, _) => _problem(p)),
          // дозвіл «Завжди», економія батареї: без них у фоні місця не пишуться чи перевірки пропускаються
          WhereIssues(issues: health.issues(c), onFixed: _health),
          const SizedBox(height: 12),
          _withMe(metas),
          const SizedBox(height: 8),
          Card(
            child: SwitchListTile(
              secondary: const Icon(Icons.my_location, color: kAccent),
              title: const Text('Визначати, де я'),
              subtitle: const Text(
                'Брелок, мітки кімнат і станція підкажуть щоденнику, яким повітрям ви дихаєте',
                style: TextStyle(color: kMuted, fontSize: 12),
              ),
              value: c.on,
              onChanged: (v) => _save(c.copy()..on = v, askLoc: v),
            ),
          ),
          if (c.on) ...[
            const SectionTitle('Як часто слухати'),
            _presets(),
            const SizedBox(height: 8),
            _recording(),
            const SectionTitle('Мої мітки'),
            _myTags(metas),
            const SizedBox(height: 8),
            _details(),
          ],
          const SectionTitle('Остання доба'),
          _day(),
          const SizedBox(height: 8),
          _howItWorks(),
        ],
      ),
    );
  }

  Widget _problem(String p) {
    final (String text, String? btn, VoidCallback? go) = switch (p) {
      'bt_off' => ('Bluetooth вимкнено — телефон не чує міток', null, null),
      'no_server' => ('Сервер не підключено: щоденник не знатиме, де ви. Налаштування › Додаток › Підключення', null, null),
      'old_server' => ('Сервер ще не вміє «Де я» — оновіть його: Налаштування › Додаток › Оновлення', null, null),
      _ => ('', null, null),
    };
    if (text.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Card(
        color: kWarn.withValues(alpha: 0.12),
        child: ListTile(
          dense: true,
          leading: const Icon(Icons.info_outline, color: kWarn),
          title: Text(text, style: const TextStyle(fontSize: 13)),
          trailing: btn == null ? null : TextButton(onPressed: go, child: Text(btn)),
        ),
      ),
    );
  }

  Widget _presets() {
    final cur = c.matchingPreset;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: [
                for (final p in WhereCfg.presets)
                  ButtonSegment(value: p, label: Text(WhereCfg.presetNames[p]!, style: const TextStyle(fontSize: 13))),
              ],
              selected: {if (cur != 'custom') cur},
              emptySelectionAllowed: true,
              onSelectionChanged: (s) {
                if (s.isEmpty) return;
                _save(c.copy()..applyPreset(s.first), askLoc: true);
              },
            ),
          ),
          const SizedBox(height: 8),
          Text(WhereCfg.presetHints[cur]!, style: const TextStyle(color: kMuted, fontSize: 12)),
        ]),
      ),
    );
  }

  /// Що записано сьогодні й чи працює служба запису; тап — журнал запису.
  Widget _recording() {
    final fg = c.listen == 'fg';
    String hm(int ts) {
      final t = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }

    final today = stat.day == WhereStat.dayOf(DateTime.now()) ? stat : const WhereStat();
    final last = c.geo == 'off' ? today.last : today.lastPlace;
    final live = fg && health.service == true;
    return Card(
      child: ListTile(
        leading: Icon(
          live ? Icons.fiber_manual_record : Icons.receipt_long_outlined,
          color: live ? kGood : (fg && health.service == false ? kWarn : kAccent),
        ),
        title: Text(whereStatLine(stat, c)),
        subtitle: Text(
          [
            if (fg) health.service == false ? 'Служба запису не працює' : 'Служба запису працює і без відкритого додатка',
            if (last > 0) 'остання ${c.geo == 'off' ? 'перевірка' : 'точка'} о ${hm(last)}',
            'журнал запису',
          ].join(' · '),
          style: const TextStyle(color: kMuted, fontSize: 12),
        ),
        trailing: const Icon(Icons.chevron_right),
        onTap: () async {
          await showWhereLog(context);
          await _health();
        },
      ),
    );
  }

  String _names(List<String> macs, List<TagMeta> metas) => macs
      .map((m) {
        final t = TagStore.byMac(m);
        return t == null ? 'мітка ${m.length > 5 ? m.substring(m.length - 5) : m}' : TagView(t).title;
      })
      .join(', ');

  Widget _wearTile(List<TagMeta> metas) {
    final wear = Whereabouts.wearOf(c, metas);
    return ListTile(
      leading: const Icon(Icons.key_outlined, color: kAccent),
      title: const Text('Брелок'),
      subtitle: Text(
        wear.isEmpty
            ? 'Немає. Позначте мітку як «Брелок» (Мітки → Де стоять мітки) або виберіть тут'
            : '${_names(wear, metas)}${c.wear.isEmpty ? ' · вибрано за типом мітки' : ''}',
        style: const TextStyle(color: kMuted, fontSize: 12),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _pickWear(metas),
    );
  }

  /// «Зі мною»: увімкнути, що зараз (удома, виходите, не вдома з брелоком), брелок і домашній Wi-Fi.
  Widget _withMe(List<TagMeta> metas) {
    final hasFob = Whereabouts.wearOf(c, metas).isNotEmpty;
    return ValueListenableBuilder(
      valueListenable: WithMe.on,
      builder: (_, on, _) => ValueListenableBuilder(
        valueListenable: WithMe.state,
        builder: (_, s, _) {
          final (icon, title, sub) = _withMeNow(s, hasFob);
          return Card(
            child: Column(children: [
              SwitchListTile(
                secondary: const Icon(Icons.key_outlined, color: kAccent),
                title: const Text('Зі мною'),
                subtitle: const Text(
                  'Коли ви не вдома, дані брелока — першими на Головній і у віджеті. У фоні телефон слухає його раз на ~15 хв, без сповіщення',
                  style: TextStyle(color: kMuted, fontSize: 12),
                ),
                value: on,
                onChanged: (v) async {
                  await WithMe.setOn(v);
                  if (v) unawaited(Whereabouts.live());
                },
              ),
              if (on) ...[
                const Divider(height: 1, indent: 56),
                ListTile(
                  leading: Icon(icon, color: s.away ? kAccent : kMuted),
                  title: Text(title),
                  subtitle: Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
                ),
                // з «Де я» брелок вибирають у «Мої мітки»; без нього — тут
                if (!c.on) ...[const Divider(height: 1, indent: 56), _wearTile(metas)],
                const Divider(height: 1, indent: 56),
                _wifiTile(),
              ],
            ]),
          );
        },
      ),
    );
  }

  static String _hm(int ts) {
    final t = DateTime.fromMillisecondsSinceEpoch(ts * 1000), n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final hm = '${two(t.hour)}:${two(t.minute)}';
    if (t.year == n.year && t.month == n.month && t.day == n.day) return hm;
    final y = n.subtract(const Duration(days: 1));
    return t.year == y.year && t.month == y.month && t.day == y.day ? 'учора $hm' : '${two(t.day)}.${two(t.month)} $hm';
  }

  /// Що зараз: значок, заголовок, пояснення.
  (IconData, String, String) _withMeNow(WithMeState s, bool hasFob) {
    if (!hasFob) return (Icons.key_off_outlined, 'Немає брелока', 'Виберіть мітку, яку носите з собою');
    if (s.checked == 0) return (Icons.hourglass_empty, 'Ще не перевіряли', 'Перевірю, щойно телефон почує мітки');
    String cap(String t) => t.isEmpty ? t : '${t[0].toUpperCase()}${t.substring(1)}';
    if (s.away) {
      final f = s.fob;
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final t = f?.vals['temperature'], h = f?.vals['humidity'];
      final fob = f == null
          ? 'Брелок ще не чули'
          : s.showAt(now)
          ? 'Брелок: ${[if (t != null) fmtParam('temperature', t), if (h != null) fmtParam('humidity', h), 'о ${_hm(f.ts)}'].join(' · ')}'
          : 'Брелок не чути з ${_hm(f.ts)}';
      return (Icons.directions_walk, 'Не вдома з ${_hm(s.since)}', fob);
    }
    if (s.leaving) return (Icons.directions_walk, 'Схоже, ви виходите', 'Ще кілька хвилин перевіряю: ${s.why}');
    return (Icons.home_outlined, 'Вдома', '${cap(s.why)} · перевірено о ${_hm(s.checked)}');
  }

  Widget _wifiTile() {
    final noPerm = perm == LocationPermission.denied || perm == LocationPermission.deniedForever;
    final String sub;
    if (wifi.isNotEmpty) {
      sub = '${wifi.map((n) => '«$n»').join(', ')}${wifiNow != null && wifi.contains(wifiNow) ? ' · телефон зараз у ньому' : ''}';
    } else if (noPerm) {
      sub = 'Назву мережі Android показує лише з дозволом на місце. Без нього дім видно з міток і станції';
    } else {
      sub = 'Запам\'ятається сам, коли телефон буде вдома в Wi-Fi';
    }
    return ListTile(
      leading: const Icon(Icons.wifi, color: kAccent),
      title: const Text('Домашній Wi-Fi'),
      subtitle: Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
      trailing: wifi.isNotEmpty
          ? TextButton(
              onPressed: () async {
                await WithMe.forgetWifi();
                await _wifi();
              },
              child: const Text('Забути'),
            )
          : noPerm && perm != LocationPermission.deniedForever
          ? TextButton(
              onPressed: () async {
                await Whereabouts.askLocation();
                await _wifi();
              },
              child: const Text('Дозволити'),
            )
          : null,
    );
  }

  Widget _myTags(List<TagMeta> metas) {
    final bed = Whereabouts.bedOf(c, metas);
    final guess = srv?['bed_guess'] as Map?;
    final showGuess = c.bed.isEmpty && guess != null && guess['mac'] != bed;
    return Card(
      child: Column(children: [
        _wearTile(metas),
        const Divider(height: 1, indent: 56),
        ListTile(
          leading: const Icon(Icons.bed_outlined, color: kAccent),
          title: const Text('Спальня'),
          subtitle: Text(
            bed.isEmpty ? 'Не вибрано — уночі важать усі кімнати однаково' : '${_names([bed], metas)}${c.bed.isEmpty ? ' · вибрано за кімнатою' : ''}',
            style: const TextStyle(color: kMuted, fontSize: 12),
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _pickBed(metas),
        ),
        if (showGuess)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
            child: Row(children: [
              Expanded(
                child: Text(
                  'Уночі телефон найчастіше чує «${guess['name'] ?? ''}» (${guess['nights']} ночей). Це спальня?',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              TextButton(onPressed: () => _save(c.copy()..bed = '${guess['mac']}'), child: const Text('Так')),
            ]),
          ),
      ]),
    );
  }

  Future<void> _pickWear(List<TagMeta> metas) async {
    final sel = {...Whereabouts.wearOf(c, metas)};
    final list = [...metas]..sort((a, b) => (Whereabouts.kindOf(a) == 'carry' ? 0 : 1).compareTo(Whereabouts.kindOf(b) == 'carry' ? 0 : 1));
    final ok = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('Які мітки ви носите з собою', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            if (list.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('Ще немає міток')),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final m in list)
                  CheckboxListTile(
                    value: sel.contains(m.mac),
                    title: Text(TagView(m).title),
                    subtitle: Text(TagView(m).place.isEmpty ? m.mac : TagView(m).place, style: const TextStyle(color: kMuted, fontSize: 12)),
                    onChanged: (v) => set(() => v == true ? sel.add(m.mac) : sel.remove(m.mac)),
                  ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                TextButton(onPressed: () => Navigator.pop(ctx, null), child: const Text('Скасувати')),
                const Spacer(),
                FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Готово')),
              ]),
            ),
          ]),
        ),
      ),
    );
    if (ok != true) return;
    // збіг з «усі брелоки за типом» — лишаємо автоматичний вибір (нові брелоки підхопляться самі)
    final auto = Whereabouts.wearOf(WhereCfg(), metas).toSet();
    await _save(c.copy()..wear = sel.length == auto.length && sel.containsAll(auto) ? [] : sel.toList());
  }

  Future<void> _pickBed(List<TagMeta> metas) async {
    final rooms = [for (final m in metas) if (Whereabouts.kindOf(m) == 'room') m];
    final cur = Whereabouts.bedOf(c, metas);
    final r = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text('Мітка, що стоїть там, де ви спите', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
          for (final m in rooms)
            ListTile(
              leading: Icon(m.mac == cur ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: kAccent),
              title: Text(TagView(m).title),
              subtitle: Text(m.group.isEmpty ? m.mac : m.group, style: const TextStyle(color: kMuted, fontSize: 12)),
              onTap: () => Navigator.pop(ctx, m.mac),
            ),
          ListTile(
            leading: Icon(cur.isEmpty ? Icons.radio_button_checked : Icons.radio_button_unchecked, color: kMuted),
            title: const Text('Без спальні'),
            onTap: () => Navigator.pop(ctx, ''),
          ),
        ]),
      ),
    );
    if (r == null) return;
    // «Без спальні» — явна відмова «-»: інакше мітка в кімнаті «Спальня» вибралась би сама
    await _save(c.copy()..bed = r.isEmpty ? '-' : r);
  }

  Widget _details() {
    Widget chips<T>(String title, List<(T, String)> opts, T value, void Function(T) set, {String? hint}) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
        if (hint != null) Text(hint, style: const TextStyle(color: kMuted, fontSize: 12)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final (v, l) in opts) ChoiceChip(label: Text(l), selected: v == value, onSelected: (_) => set(v)),
        ]),
      ]),
    );
    void upd(void Function(WhereCfg) f, {bool askLoc = false}) {
      final n = c.copy();
      f(n);
      n.preset = n.matchingPreset;
      _save(n, askLoc: askLoc);
    }

    return Card(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ListTile(
          leading: const Icon(Icons.tune, color: kAccent),
          title: const Text('Детально'),
          subtitle: Text(
            '${WhereCfg.listenNames[c.listen]} · ${WhereCfg.geoNames[c.geo]}${c.send ? '' : ' · без сервера'}',
            style: const TextStyle(color: kMuted, fontSize: 12),
          ),
          trailing: Icon(more ? Icons.expand_less : Icons.expand_more),
          onTap: () => setState(() => more = !more),
        ),
        if (more) ...[
          chips('Коли слухати мітки', [for (final e in WhereCfg.listenNames.entries) (e.key, e.value)], c.listen,
              (v) => upd((n) => n.listen = v, askLoc: v != 'open')),
          chips(
            'Як часто перевіряти',
            [for (final m in const [1, 2, 5, 10, 15, 30]) (m, '$m хв')],
            c.every,
            (v) => upd((n) => n.every = v),
            hint: c.listen == 'bg' ? 'Поки додаток відкритий; у фоні Android дозволяє раз на ~15 хв' : null,
          ),
          chips('Скільки слухати за раз', [for (final s in const [6, 10, 12, 20]) (s, '$s с')], c.scanS,
              (v) => upd((n) => n.scanS = v),
              hint: 'Мітки шлють пакет раз на 1–10 с: довше — надійніше, але трохи більше батареї'),
          chips('Геолокація', [for (final e in WhereCfg.geoNames.entries) (e.key, e.value)], c.geo,
              (v) => upd((n) => n.geo = v, askLoc: true),
              hint: 'Для погоди там, де ви, і щоб знати «не вдома»'),
          if (c.geo != 'off')
            chips(
                'Трек',
                [(0, 'Лише під час перевірок'), (25, 'кожні 25 м'), (50, '50 м'), (100, '100 м'), (250, '250 м'), (500, '500 м')],
                c.trackM,
                (v) => upd((n) => n.trackM = v),
                hint: c.listen == 'fg' ? 'Додаткова точка, коли телефон зрушив. У дорозі мітки слухаємо щохвилини' : 'Точки між перевірками — лише в режимі «Постійно у фоні»'),
          chips('Дім — у радіусі', [for (final m in const [150, 300, 500, 1000]) (m, m >= 1000 ? '1 км' : '$m м')], c.homeR,
              (v) => upd((n) => n.homeR = v),
              hint: 'Далі від станції — «не вдома»: дані кімнат станції вам не підставляються'),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
            child: TextButton.icon(
              icon: const Icon(Icons.home_outlined, size: 18),
              label: const Text('Мій дім тут (якщо станція не знає свого місця)'),
              onPressed: () async {
                final ok = await Whereabouts.setHomeHere();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(ok ? 'Запам\'ятав це місце як дім' : 'Не вдалось визначити місце — перевірте дозвіл і GPS'),
                  ));
                }
              },
            ),
          ),
          SwitchListTile(
            title: const Text('Надсилати на сервер'),
            subtitle: Text(
              c.send
                  ? 'Щоденник бере повітря там, де ви${queued > 0 ? ' · чекає: $queued' : ''}'
                  : 'Лише на цьому телефоні — щоденник про це не знає',
              style: const TextStyle(color: kMuted, fontSize: 12),
            ),
            value: c.send,
            onChanged: (v) => upd((n) => n.send = v),
          ),
        ],
      ]),
    );
  }

  Widget _day() {
    final s = segs;
    if (s == null) {
      return const Card(
        child: ListTile(
          dense: true,
          title: Text('Трек дня з\'явиться, коли телефон передасть перевірки на сервер', style: TextStyle(color: kMuted, fontSize: 13)),
        ),
      );
    }
    if (s.isEmpty) {
      return const Card(child: ListTile(dense: true, title: Text('За добу ще не перевіряли', style: TextStyle(color: kMuted, fontSize: 13))));
    }
    String hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    final shown = s.reversed.take(12).toList();
    return Card(
      child: Column(children: [
        for (final (i, g) in shown.indexed) ...[
          if (i > 0) const Divider(height: 1, indent: 56),
          ListTile(
            dense: true,
            leading: Icon(whereIcon(g.d.src), color: kAccent, size: 22),
            title: Text(g.d.title),
            subtitle: Text(
              [
                g.from == g.to ? hm(g.from) : '${hm(g.from)}–${hm(g.to)}',
                if (g.t != null) '${g.t!.toStringAsFixed(1)}°',
                if (g.h != null) '${g.h!.round()} %',
              ].join(' · '),
              style: const TextStyle(color: kMuted, fontSize: 12),
            ),
          ),
        ],
        Row(children: [
          TextButton.icon(
            icon: const Icon(Icons.map_outlined, size: 18),
            label: const Text('На карті'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const WhereMapPage())),
          ),
          const Spacer(),
          TextButton(
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Стерти мій трек?'),
                  content: const Text('Сервер забуде, де був телефон і що він чув, і зітре пораховані з цього звіти про повітря за весь час. Записи щоденника лишаться.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Ні')),
                    FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Стерти')),
                  ],
                ),
              );
              if (ok != true) return;
              try {
                await Whereabouts.forget();
              } catch (_) {}
              await _reload();
            },
            child: const Text('Стерти мій трек'),
          ),
        ]),
      ]),
    );
  }

  Widget _howItWorks() => Card(
    child: InkWell(
      onTap: () => setState(() => how = !how),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.help_outline, color: kMuted, size: 20),
            const SizedBox(width: 10),
            const Expanded(child: Text('Як це працює', style: TextStyle(fontWeight: FontWeight.w600))),
            Icon(how ? Icons.expand_less : Icons.expand_more, color: kMuted),
          ]),
          const SizedBox(height: 6),
          Text(
            how
                ? 'Телефон час від часу слухає мітки поруч і вирішує, де ви:\n'
                      '• уночі чує мітку спальні — спальня, вона найголовніша;\n'
                      '• біля станції (телефон з нею на зв\'язку або станція теж чує ваш брелок) — беруться її точніші CO₂ і пил;\n'
                      '• чує мітку кімнати — повітря цієї кімнати;\n'
                      '• чує лише брелок — температура й вологість з брелока (у кишені він трохи теплішає);\n'
                      '• далеко від дому без міток — погода з інтернету там, де телефон.\n'
                      'Брелок доповнює кімнату тим, чого в ній немає. Щоденник шукає зв\'язок самопочуття саме з цим повітрям.\n\n'
                      '«Зі мною»: телефон чує брелок, а міток дому, станції й домашнього Wi-Fi — ні, і так кілька хвилин. '
                      'Тоді ви не вдома: Головна й віджет показують повітря брелока першим, а дім — одним рядком. '
                      'Повернулись — одразу знову дім.\n\n'
                      'Що частіше слухати, то точніше, але більше батареї. Трек бачите лише ви, сервер тримає його 180 днів.'
                : 'Брелок поруч — ви тут; спальня вночі важливіша; біля станції — її точніші CO₂ і пил.',
            style: const TextStyle(color: kMuted, fontSize: 12.5, height: 1.35),
          ),
        ]),
      ),
    ),
  );
}

IconData whereIcon(String src) => switch (src) {
  'bed' => Icons.bed_outlined,
  'station' => Icons.router_outlined,
  'room' => Icons.meeting_room_outlined,
  'keyfob' => Icons.key_outlined,
  'away' => Icons.directions_walk,
  _ => Icons.home_outlined,
};

/// Де ви зараз, звідки дані щоденника і що там зараз (за сервером або з того, що чув телефон).
class _NowCard extends StatelessWidget {
  const _NowCard({required this.now, required this.srv, required this.checking, required this.on, required this.onCheck});
  final (WhereRow, WhereDecision)? now;
  final Map<String, dynamic>? srv;
  final bool checking, on;
  final VoidCallback onCheck;

  @override
  Widget build(BuildContext context) {
    final local = now;
    // свіже рішення телефона — головне; сервер додає значення з історії (станція, мітка)
    final d = local?.$2 ?? (srv == null ? null : WhereDecision.fromJson(srv!));
    final at = local == null
        ? (srv?['at'] is num ? DateTime.fromMillisecondsSinceEpoch((srv!['at'] as num).toInt() * 1000) : null)
        : DateTime.fromMillisecondsSinceEpoch(local.$1.ts * 1000);
    final vals = <String, num>{};
    final sv = srv?['vals'];
    if (sv is Map && (local == null || srv?['src'] == d?.src)) {
      for (final e in sv.entries) {
        if (e.value is num) vals['${e.key}'] = e.value as num;
      }
    }
    if (local != null) {
      for (final mac in [d?.mac, d?.extra]) {
        final v = mac == null ? null : local.$1.heard[mac]?.vals;
        if (v == null) continue;
        vals.putIfAbsent('t_in', () => v['temperature'] ?? double.nan);
        vals.putIfAbsent('h_in', () => v['humidity'] ?? double.nan);
      }
      vals.removeWhere((_, v) => v is double && v.isNaN);
    }
    final ago = at == null ? '' : _ago(DateTime.now().difference(at));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(d == null ? Icons.location_searching : whereIcon(d.src), size: 34, color: kAccent),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d?.title ?? (on ? 'Ще не перевіряли' : 'Вимкнено'),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                Text(
                  d == null ? 'Щоденник бере дані станції' : 'Для щоденника: ${d.dataFrom}',
                  style: const TextStyle(color: kMuted, fontSize: 12),
                ),
              ]),
            ),
          ]),
          if (vals.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final (k, unit, nd) in const [
                ('t_in', '°', 1),
                ('h_in', ' %', 0),
                ('co2', ' ppm CO₂', 0),
                ('pm25_in', ' PM2.5', 0),
                ('t_out', '° надворі', 1),
              ])
                if (vals[k] != null)
                  Chip(
                    visualDensity: VisualDensity.compact,
                    label: Text('${vals[k]!.toStringAsFixed(nd)}$unit', style: const TextStyle(fontSize: 13)),
                  ),
            ]),
          ],
          if (d != null && d.why.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('${d.why[0].toUpperCase()}${d.why.substring(1)}${ago.isEmpty ? '' : ' · $ago'}',
                style: const TextStyle(color: kMuted, fontSize: 12)),
          ],
          if (on) ...[
            const SizedBox(height: 6),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: checking ? null : onCheck,
                icon: checking
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh, size: 18),
                label: Text(checking ? 'Слухаю мітки…' : 'Перевірити зараз'),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  static String _ago(Duration d) => d.inMinutes < 1
      ? 'щойно'
      : d.inMinutes < 60
      ? '${d.inMinutes} хв тому'
      : d.inHours < 24
      ? '${d.inHours} год тому'
      : '${d.inDays} дн тому';
}
