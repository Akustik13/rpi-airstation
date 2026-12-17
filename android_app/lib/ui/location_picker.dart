import 'package:material_ui/material_ui.dart';

import '../services/astro_loc.dart';
import 'common.dart';

/// Вибір місця для погоди, пилку й астро (у віджетах і на сторінці «Астро»): станція / телефон / місто.
Future<void> showLocationSheet(BuildContext context, ValueChanged<String> onMode) => showModalBottomSheet(
  context: context,
  showDragHandle: true,
  builder: (c) {
    final m = AstroLoc.mode.value;
    Widget item(String key, IconData icon, String title, String sub, Future<bool> Function() pick) => ListTile(
      leading: Icon(icon),
      title: Text(title),
      subtitle: Text(sub),
      trailing: m == key ? const Icon(Icons.check, color: kGood) : null,
      onTap: () async {
        Navigator.pop(c);
        if (await pick()) onMode(key);
      },
    );
    return SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text('Для якого місця', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'Погода, пилок і якість повітря, схід/захід і полярне сяйво — у віджетах і в «Астро»',
              style: TextStyle(color: kMuted, fontSize: 12),
            ),
          ),
          item('station', Icons.router_outlined, 'Місце станції', 'Координати з налаштувань станції', () async => true),
          item(
            'phone',
            Icons.smartphone,
            'Де зараз телефон',
            'Приблизне місце телефону (попросить дозвіл). Для подорожей',
            () async {
              await AstroLoc.phone(); // попросить дозвіл і запам'ятає координати для фону
              return true;
            },
          ),
          item('manual', Icons.location_city, 'Вибрати місто', _manualLabel(), () async {
            final p = await Navigator.of(context)
                .push<Place>(MaterialPageRoute(builder: (_) => const CitySearchPage()));
            if (p == null) return false;
            await AstroLoc.setManual(p);
            return true;
          }),
        ],
      ),
    );
  },
);

String _manualLabel() => AstroLoc.mode.value == 'manual' ? 'Змінити місто' : 'Пошук за назвою, будь-де у світі';

/// Пошук міста (Open-Meteo Geocoding).
class CitySearchPage extends StatefulWidget {
  const CitySearchPage({super.key});
  @override
  State<CitySearchPage> createState() => _CitySearchPageState();
}

class _CitySearchPageState extends State<CitySearchPage> {
  final _q = TextEditingController();
  List<Place> _res = [];
  String? _err;
  bool _busy = false;

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      _res = await AstroLoc.search(_q.text);
      if (_res.isEmpty) _err = 'Нічого не знайдено';
    } catch (e) {
      _err = 'Не вдалося знайти: $e';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Вибрати місто')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _q,
          autofocus: true,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _go(),
          decoration: InputDecoration(
            hintText: 'Назва міста, напр. Мюнхен або Kyiv',
            suffixIcon: _busy
                ? const Padding(padding: EdgeInsets.all(12), child: CircularProgressIndicator(strokeWidth: 2))
                : IconButton(icon: const Icon(Icons.search), onPressed: _go),
          ),
        ),
        if (_err != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_err!, style: const TextStyle(color: kMuted)),
          ),
        for (final p in _res)
          ListTile(
            leading: const Icon(Icons.place_outlined),
            title: Text(p.name),
            subtitle: Text('${p.region} · ${p.lat.toStringAsFixed(2)}, ${p.lon.toStringAsFixed(2)}'),
            onTap: () => Navigator.pop(context, p),
          ),
      ],
    ),
  );
}
