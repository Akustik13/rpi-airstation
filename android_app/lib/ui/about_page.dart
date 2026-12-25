import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/update_check.dart';
import 'common.dart';

/// «Про додаток»: версія, підпис, оновлення і коротка довідка.
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});
  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  bool _checking = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    Updater.loadInfo().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _err = null;
    });
    try {
      await Updater.check(force: true);
    } catch (e) {
      _err = 'Не вдалося перевірити: ${'$e'.replaceFirst('Exception: ', '')}';
    }
    if (mounted) setState(() => _checking = false);
  }

  static String _d(DateTime? t) {
    if (t == null) return '—';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.day)}.${two(t.month)}.${t.year} ${two(t.hour)}:${two(t.minute)}';
  }

  Widget _kv(String k, Widget v) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 130, child: Text(k, style: const TextStyle(color: kMuted))),
          Expanded(child: v),
        ]),
      );

  Widget _versionCard() {
    final mine = int.tryParse(Updater.build) ?? 0;
    final latest = Updater.latestBuild;
    final upd = Updater.available.value;
    final sig = Updater.mySig;
    final (String state, Color stColor) = latest == null
        ? ('ще не перевіряли', kMuted)
        : latest > mine
        ? ('є нова збірка $latest', kWarn)
        : ('найновіша', kGood);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('ВЕРСІЯ', style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2)),
          const SizedBox(height: 4),
          _kv('Встановлено', Text(Updater.version.isEmpty ? '—' : '${Updater.version} · збірка ${Updater.build}',
              style: const TextStyle(fontWeight: FontWeight.w600))),
          _kv(
            'Підпис',
            Text(
              sig.isEmpty
                  ? '—'
                  : Updater.releaseKey
                  ? 'постійний ключ ✓ (${sig.substring(0, 4)}…${sig.substring(sig.length - 4)})'
                  : 'тимчасовий ключ (${sig.substring(0, 4)}…) — наступне оновлення доведеться ставити з перевстановленням',
              style: TextStyle(color: Updater.releaseKey ? kGood : kWarn),
            ),
          ),
          _kv('На GitHub', Text(latest == null ? '—' : 'збірка $latest · ${_d(Updater.latestAt)}')),
          _kv('Стан', Text(state, style: TextStyle(color: stColor, fontWeight: FontWeight.w600))),
          if (Updater.checkedAt != null) _kv('Перевірено', Text(_d(Updater.checkedAt))),
          if (upd != null && upd.sameKey == false)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text('Нова збірка підписана іншим ключем — перед встановленням видаліть старий додаток.',
                  style: TextStyle(color: kWarn, fontSize: 12)),
            ),
          if (_err != null)
            Padding(padding: const EdgeInsets.only(top: 4), child: Text(_err!, style: const TextStyle(color: kBad))),
          const SizedBox(height: 10),
          // Wrap, а не Row: на вузькому екрані дві кнопки не вміщались і «Оновити» вилазила за край
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              onPressed: _checking ? null : _check,
              icon: _checking
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh),
              label: const Text('Перевірити оновлення'),
            ),
            if (upd != null)
              FilledButton.icon(
                onPressed: () => upd.sameKey == false ? Updater.download(upd) : Updater.install(upd),
                icon: const Icon(Icons.system_update),
                label: const Text('Оновити'),
              ),
          ]),
          ValueListenableBuilder<UpdateProgress?>(
            valueListenable: Updater.progress,
            builder: (_, pr, _) => pr == null
                ? const SizedBox.shrink()
                : Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(pr.text, style: TextStyle(fontSize: 12, color: pr.error ? kWarn : kMuted)),
                      if (!pr.error) LinearProgressIndicator(value: pr.frac),
                    ]),
                  ),
          ),
        ]),
      ),
    );
  }

  static const _help = <(IconData, String, String)>[
    (
      Icons.link,
      'Як підключитися',
      '• Через інтернет — лише пароль сервера (той, що до веб-панелі). Працює звідусіль.\n'
          '• QR — на станції Меню → «Підключити телефон», наведіть камеру. Усе налаштується саме.\n'
          '• Bluetooth — коли ви поруч зі станцією. Без Bluetooth додаток сам перейде на інтернет.\n'
          'Як зараз підключено — два значки під назвою станції: зелений активний.',
    ),
    (
      Icons.home_outlined,
      'Головна',
      '• Картка «Поза нормою» — торкніться, щоб побачити всі показники.\n'
          '• Затисніть картку з показником — можна змінити показник, вигляд, порядок або сховати.\n'
          '• Торкніться показника — відкриється графік.',
    ),
    (
      Icons.photo_library_outlined,
      'Фоторамка',
      '• «Додати фото» або «Поділитися → AirStation» з галереї телефона.\n'
          '• Перед відправкою видно, як фото виглядатиме на рамці. «Кадрувати пальцями» — посунути й збільшити.\n'
          '• Торкніться фото в галереї — поворот, кадр, показати, сховати, видалити. Затисніть — вибір кількох.',
    ),
    (
      Icons.notifications_none,
      'Сповіщення і карта',
      '• Дзвіночок угорі — усі сповіщення на одній сторінці: про що повідомляти, пороги, о котрій звіти, '
          'і все, що приходило. Крапка на ньому — є нове.\n'
          '• Карта, де ви ходили і яке там було повітря, — меню › «Для мене» › «Карта: де я був». '
          'Щоб вона заповнювалась, увімкніть «Де я» (на порожній карті є кнопка).',
    ),
    (
      Icons.settings_remote_outlined,
      'Пульт і налаштування',
      '• Пульт станції — увімкнути екран, яскравість, перемкнути екран, автопрокрутка.\n'
          '• Усі налаштування — в одному місці: шестерня вгорі. Три вкладки: Станція, Мітки, Додаток.\n'
          '• Не знаєте, де пункт? Угорі налаштувань — пошук: напишіть «яскравість», «Wi-Fi» чи «PIN».\n'
          '• Простий чи повний вигляд додатка — Налаштування › Додаток.',
    ),
    (
      Icons.system_update_outlined,
      'Оновлення',
      'Додаток сам перевіряє нову версію при запуску. «Оновити» завантажує й відкриває встановлення — '
          'Android один раз попросить дозвіл встановлювати з AirStation.',
    ),
    (
      Icons.help_outline,
      'Якщо щось не працює',
      '• Немає зв\'язку — перевірте, що станція увімкнена; натисніть «Підключити» на жовтій смужці.\n'
          '• Bluetooth не знаходить — на станції Меню → Bluetooth → «Самоперевірка».\n'
          '• Інтернет: помилка — торкніться значка хмари, буде видно причину.',
    ),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Про додаток')),
        body: ValueListenableBuilder<UpdateInfo?>(
          valueListenable: Updater.available,
          builder: (context, _, _) => ListView(padding: const EdgeInsets.all(16), children: [
            Row(children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.asset('assets/logo.png', width: 56, height: 56, errorBuilder: (_, _, _) => const SizedBox()),
              ),
              const SizedBox(width: 14),
              const Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('AirStation', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                  Text('Якість повітря, погода й фоторамка — зі станції на Raspberry Pi, '
                      'через Bluetooth або інтернет.', style: TextStyle(color: kMuted, fontSize: 13)),
                ]),
              ),
            ]),
            const SizedBox(height: 16),
            _versionCard(),
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 18, 4, 6),
              child: Text('ДОВІДКА', style: TextStyle(color: kMuted, fontSize: 12, letterSpacing: 1.2)),
            ),
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                for (final (i, (ic, t, body)) in _help.indexed) ...[
                  if (i > 0) const Divider(height: 1, indent: 56),
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      leading: Icon(ic, color: kAccent),
                      title: Text(t),
                      childrenPadding: const EdgeInsets.fromLTRB(56, 0, 16, 14),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [Text(body, style: const TextStyle(height: 1.4))],
                    ),
                  ),
                ],
              ]),
            ),
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () => launchUrl(Uri.parse('https://github.com/${Updater.repo}/releases'),
                  mode: LaunchMode.externalApplication),
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Усі версії на GitHub'),
            ),
          ]),
        ),
      );
}
