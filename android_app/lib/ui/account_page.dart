import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../services/account.dart';
import '../services/connector.dart';
import '../station.dart';
import 'common.dart';

/// «Люди і акаунт»: вхід (email + пароль, новий email = новий акаунт), доступ до станції,
/// а для власника — запити на доступ, учасники з їхніми телефонами і запрошення-QR.
class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.station, this.invite = '', this.proof = '', this.afterScan = false});
  final Station station;

  /// Після сканування QR: код запрошення і/або пароль станції (доказ, що ви біля неї).
  final String invite, proof;
  final bool afterScan;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final _email = TextEditingController();
  final _pass = TextEditingController();
  final _name = TextEditingController();
  bool _busy = false, _loggedIn = false, _hidePw = true, _autoJoined = false;
  String? _err;
  String _status = '', _role = '', _myName = '', _myEmail = '';
  Map<String, dynamic>? _members;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _loggedIn = (await Account.token()) != null;
    _myEmail = await Account.email();
    _myName = await Account.name();
    if (_email.text.isEmpty) _email.text = _myEmail;
    if (_loggedIn) {
      try {
        await Account.refresh();
        // після QR або якщо телефон уже знає старий пароль сервера/станції — просимо доступ самі
        if (!_autoJoined &&
            (await Account.stationStatus()) != 'active' &&
            (widget.afterScan || await Account.hasLegacyPass())) {
          await _join();
          return;
        }
      } on AccountError catch (e) {
        _err = e.message;
        _loggedIn = (await Account.token()) != null;
      } catch (e) {
        _err = 'Сервер недоступний: $e';
      }
      _status = await Account.stationStatus();
      _role = await Account.stationRole();
      if (_status == 'active') await _loadMembers();
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadMembers() async {
    try {
      _members = await Account.members();
    } catch (e) {
      _members = null;
    }
  }

  Future<void> _enter() async {
    if (!_email.text.contains('@') || _pass.text.length < 6) {
      setState(() => _err = 'Введіть email і пароль (щонайменше 6 символів)');
      return;
    }
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await Account.enter(_email.text, _pass.text, name: _name.text);
      _pass.clear();
      await _join();
    } on AccountError catch (e) {
      setState(() => _err = e.message);
    } catch (e) {
      setState(() => _err = 'Сервер недоступний: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _join() async {
    _autoJoined = true;
    setState(() => _busy = true);
    try {
      final st = await Account.join(invite: widget.invite, proof: widget.proof);
      if (st == 'active') {
        await Connector.refreshPhoneCloud();
        final s = widget.station;
        if (s.connected && !s.label.startsWith('BLE')) await s.disconnect(); // перепідключитись своїм акаунтом
        if (!s.connected) connector.run(manual: true);
      }
    } on AccountError catch (e) {
      _err = e.message;
    } catch (e) {
      _err = 'Сервер недоступний: $e';
    }
    _busy = false;
    await _load();
  }

  Future<void> _act(Map m, String action, {String? role}) async {
    if (action == 'remove') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Прибрати ${m['name']}?'),
          content: const Text('Людина більше не бачитиме станцію.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Скасувати')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Прибрати')),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      await Account.memberAction('${m['id']}', action, role: role);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    await _loadMembers();
    if (mounted) setState(() {});
  }

  Future<void> _invite() async {
    var owner = false;
    Map<String, dynamic>? inv;
    String? err;
    await showDialog<void>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Запросити людину'),
          content: SizedBox(
            width: 300,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (inv == null) ...[
                const Text('Людина встановлює додаток AirStation, сканує QR і одразу бачить станцію. '
                    'Запрошення діє 24 години, один раз.', style: TextStyle(color: kMuted)),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: owner,
                  onChanged: (v) => set(() => owner = v),
                  title: const Text('Як співвласника'),
                  subtitle: const Text('може дозволяти іншим', style: TextStyle(color: kMuted, fontSize: 12)),
                ),
                if (err != null) Text(err!, style: const TextStyle(color: kBad)),
              ] else ...[
                Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(10),
                  child: QrImageView(data: '${inv!['link']}', size: 220, backgroundColor: Colors.white),
                ),
                const SizedBox(height: 10),
                const Text('або код у додатку:', style: TextStyle(color: kMuted)),
                SelectableText('${inv!['code']}',
                    style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: 3)),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(inv == null ? 'Скасувати' : 'Готово')),
            if (inv == null)
              FilledButton(
                onPressed: () async {
                  try {
                    final r = await Account.newInvite(owner: owner);
                    set(() => inv = r);
                  } catch (e) {
                    set(() => err = '$e');
                  }
                },
                child: const Text('Створити QR'),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _enterCode() async {
    final c = TextEditingController();
    final code = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Код запрошення'),
        content: TextField(
          controller: c,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(hintText: 'напр. K7M2XQ9P'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Приєднатися')),
        ],
      ),
    );
    if (code == null || code.isEmpty) return;
    setState(() => _busy = true);
    try {
      await Account.join(invite: code);
    } catch (e) {
      _err = '$e';
    }
    _busy = false;
    await _load();
  }

  Future<void> _editName() async {
    final c = TextEditingController(text: _myName);
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Ваше ім\'я'),
        content: TextField(controller: c, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text), child: const Text('Зберегти')),
        ],
      ),
    );
    if (v == null || v.trim().isEmpty) return;
    try {
      await Account.setName(v);
    } catch (_) {}
    _load();
  }

  Future<void> _changePw() async {
    final o = TextEditingController(), n = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Змінити пароль'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: o, obscureText: true, decoration: const InputDecoration(labelText: 'Поточний пароль')),
          TextField(controller: n, obscureText: true, decoration: const InputDecoration(labelText: 'Новий (від 6 символів)')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Скасувати')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Змінити')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Account.changePassword(o.text, n.text);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Пароль змінено')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Люди і акаунт')),
        body: RefreshIndicator(
          onRefresh: _load,
          child: ListView(padding: const EdgeInsets.all(16), children: [
            if (!_loggedIn) ..._loginForm() else ..._account(),
            if (_err != null)
              Padding(padding: const EdgeInsets.only(top: 12), child: Text(_err!, style: const TextStyle(color: kBad))),
          ]),
        ),
      );

  List<Widget> _loginForm() => [
        Text(widget.afterScan ? 'Ще один крок' : 'Ваш акаунт',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        const Text(
          'Введіть email і пароль. Якщо такого email ще немає — акаунт створиться сам. '
          'З ним ви бачите станцію з будь-якого телефона і з веб-панелі.',
          style: TextStyle(color: kMuted),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _email,
          keyboardType: TextInputType.emailAddress,
          autofillHints: const [AutofillHints.email],
          decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _pass,
          obscureText: _hidePw,
          autofillHints: const [AutofillHints.password],
          decoration: InputDecoration(
            labelText: 'Пароль',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              icon: Icon(_hidePw ? Icons.visibility : Icons.visibility_off),
              onPressed: () => setState(() => _hidePw = !_hidePw),
            ),
          ),
          onSubmitted: (_) => _enter(),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _name,
          decoration: const InputDecoration(
            labelText: 'Ім\'я (для нового акаунта, необов\'язково)',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: _busy ? null : _enter,
          child: _busy
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Text('Продовжити'),
        ),
        const SizedBox(height: 8),
        const Text('Забули пароль? Попросіть власника сервера задати тимчасовий (вкладка «Люди» у веб-панелі).',
            style: TextStyle(color: kMuted, fontSize: 12)),
      ];

  List<Widget> _account() {
    final owner = _members?['owner'] == true;
    final all = ((_members?['members'] as List?) ?? []).cast<Map>();
    final pend = all.where((m) => m['status'] == 'pending').toList();
    final act = all.where((m) => m['status'] == 'active').toList();
    final me = _members?['me'];
    return [
      Card(
        child: ListTile(
          leading: CircleAvatar(child: Text(_myName.isEmpty ? '?' : _myName[0].toUpperCase())),
          title: Text(_myName.isEmpty ? _myEmail : _myName),
          subtitle: Text(_myEmail, style: const TextStyle(color: kMuted)),
          trailing: PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'name') _editName();
              if (v == 'pw') _changePw();
              if (v == 'out') {
                await Account.logout();
                _load();
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'name', child: Text('Змінити ім\'я')),
              PopupMenuItem(value: 'pw', child: Text('Змінити пароль')),
              PopupMenuItem(value: 'out', child: Text('Вийти з акаунта')),
            ],
          ),
        ),
      ),
      _statusCard(),
      if (_status == 'active' && owner) ...[
        const SizedBox(height: 8),
        FilledButton.icon(onPressed: _invite, icon: const Icon(Icons.qr_code_2), label: const Text('Запросити людину (QR)')),
      ],
      if (pend.isNotEmpty) ...[
        const SizedBox(height: 16),
        const Text('Просять доступ', style: TextStyle(color: kWarn, fontWeight: FontWeight.w600)),
        for (final m in pend)
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 4, 8, 8),
              child: Column(children: [
                _person(m, me),
                Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  TextButton(onPressed: () => _act(m, 'deny'), child: const Text('Відхилити')),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: () => _act(m, 'approve'), child: const Text('Дозволити')),
                ]),
              ]),
            ),
          ),
      ],
      if (act.isNotEmpty) ...[
        const SizedBox(height: 16),
        const Text('Хто має доступ', style: TextStyle(fontWeight: FontWeight.w600)),
        for (final m in act)
          Card(
            child: _person(
              m,
              me,
              trailing: owner && m['id'] != me
                  ? PopupMenuButton<String>(
                      onSelected: (v) => v == 'owner' || v == 'member' ? _act(m, 'role', role: v) : _act(m, v),
                      itemBuilder: (_) => [
                        if (m['role'] != 'owner') const PopupMenuItem(value: 'owner', child: Text('Зробити власником')),
                        if (m['role'] == 'owner') const PopupMenuItem(value: 'member', child: Text('Зробити учасником')),
                        const PopupMenuItem(value: 'remove', child: Text('Прибрати доступ')),
                      ],
                    )
                  : null,
            ),
          ),
        if (_role != 'owner')
          TextButton(
            onPressed: () => _act({'id': me, 'name': 'себе'}, 'remove').then((_) => _load()),
            child: const Text('Покинути станцію'),
          ),
      ],
    ];
  }

  Widget _statusCard() {
    final (IconData ic, Color col, String t, String sub) = switch (_status) {
      'active' => (Icons.verified_user, kGood, _role == 'owner' || _role == 'admin' ? 'Ви власник станції' : 'Доступ є',
          'Станція доступна з будь-якого місця'),
      'pending' => (Icons.hourglass_top, kWarn, 'Чекаємо дозволу власника', 'Він отримає сповіщення. Потягніть вниз, щоб перевірити.'),
      'denied' => (Icons.block, kBad, 'Власник відхилив запит', 'Попросіть у нього QR-запрошення'),
      _ => (Icons.qr_code_scanner, kMuted, 'Ще немає доступу до станції', 'Відскануйте QR станції або запрошення'),
    };
    return Card(
      child: Column(children: [
        ListTile(
          leading: Icon(ic, color: col),
          title: Text(t),
          subtitle: Text(sub, style: const TextStyle(color: kMuted, fontSize: 12)),
          trailing: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : null,
        ),
        if (_status != 'active')
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              if (_status != 'pending')
                OutlinedButton(onPressed: _busy ? null : _join, child: const Text('Попросити доступ')),
              OutlinedButton(onPressed: _busy ? null : _enterCode, child: const Text('Ввести код запрошення')),
            ]),
          ),
      ]),
    );
  }

  Widget _person(Map m, Object? me, {Widget? trailing}) {
    final cs = <Map>[];
    for (final c in ((m['clients'] as List?) ?? []).cast<Map>()) {
      if (!cs.any((x) => x['name'] == c['name'])) cs.add(c);
    }
    final name = '${m['name'] ?? m['email']}';
    return ListTile(
      leading: CircleAvatar(child: Text(name.isEmpty ? '?' : name[0].toUpperCase())),
      title: Row(children: [
        Flexible(child: Text(name, overflow: TextOverflow.ellipsis)),
        if (m['role'] == 'owner') _chip('власник', kAccent),
        if (m['id'] == me) _chip('ви', kMuted),
      ]),
      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${m['email']}${(m['note'] ?? '') != '' ? ' · «${m['note']}»' : ''}',
            style: const TextStyle(color: kMuted, fontSize: 12)),
        for (final c in cs.take(4))
          Row(children: [
            Icon(c['platform'] == 'web' ? Icons.computer : Icons.phone_android,
                size: 14, color: c['online'] == true ? kGood : kMuted),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                '${c['name']}${(c['app_ver'] ?? '') != '' ? ' · ${c['app_ver']}' : ''} · ${c['online'] == true ? 'на зв\'язку' : _ago(c['last_seen'])}',
                style: TextStyle(fontSize: 12, color: c['online'] == true ? kGood : kMuted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ]),
        if (cs.isEmpty) const Text('ще не заходив з телефона', style: TextStyle(color: kMuted, fontSize: 12)),
      ]),
      trailing: trailing,
    );
  }

  Widget _chip(String t, Color c) => Container(
        margin: const EdgeInsets.only(left: 6),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(border: Border.all(color: c), borderRadius: BorderRadius.circular(10)),
        child: Text(t, style: TextStyle(fontSize: 11, color: c)),
      );

  static String _ago(Object? t) {
    if (t is! num) return '—';
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch((t * 1000).round()));
    if (d.inMinutes < 2) return 'щойно';
    if (d.inHours < 1) return '${d.inMinutes} хв тому';
    if (d.inDays < 1) return '${d.inHours} год тому';
    return '${d.inDays} дн тому';
  }
}
