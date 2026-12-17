import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/account.dart';
import '../services/connector.dart';
import '../services/pairing.dart';
import '../services/provision.dart';
import '../station.dart';
import 'account_page.dart';
import 'cloud_link_page.dart';
import 'common.dart';

/// Сканувати QR на станції («Підключити телефон») — і все налаштується саме.
class PairScanPage extends StatefulWidget {
  const PairScanPage({super.key, required this.station});
  final Station station;
  @override
  State<PairScanPage> createState() => _PairScanPageState();
}

class _PairScanPageState extends State<PairScanPage> {
  final _cam = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  PairInfo? _info;
  String? _wrong;
  String? _status;
  bool _busy = false;

  @override
  void dispose() {
    _cam.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture c) {
    if (_info != null || _busy) return;
    for (final b in c.barcodes) {
      final raw = b.rawValue ?? '';
      final i = PairInfo.parse(raw);
      if (i != null) {
        _cam.stop();
        setState(() => _info = i);
        _apply(i);
        return;
      }
      if (raw.isNotEmpty) {
        setState(() => _wrong = raw.startsWith('http')
            ? 'Це QR для завантаження додатку. На станції відкрийте «Підключити телефон».'
            : 'Це не QR станції AirStation');
      }
    }
  }

  Future<void> _apply(PairInfo i) async {
    setState(() {
      _busy = true;
      _status = 'Зберігаю дані станції…';
    });
    // сервер з особистими акаунтами: телефон заходить своїм email, а не паролем станції
    final accounts = i.hasCloud && await Account.serverSupports(hostOverride: i.host);
    await i.save(accounts: accounts);
    final st = widget.station;
    if (accounts) {
      var active = false;
      if (await Account.token() != null) {
        setState(() => _status = 'Перевіряю доступ…');
        try {
          active = await Account.join(invite: i.invite, proof: i.proof) == 'active';
          await Connector.refreshPhoneCloud();
        } catch (_) {}
      }
      if (!active) {
        if (!mounted) return;
        // вхід/реєстрація однією формою, далі запит доступу (або одразу — із запрошенням)
        await Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => AccountPage(station: st, invite: i.invite, proof: i.proof, afterScan: true),
        ));
        final ok = await Account.stationStatus() == 'active';
        if (!mounted) return;
        if (!ok && !i.hasBle) {
          Navigator.of(context).popUntil((r) => r.isFirst);
          return;
        }
      }
    }
    if (st.connected) await st.disconnect();
    setState(() => _status = 'Підключаюсь…');
    final sub = connector.status;
    void upd() {
      if (mounted && sub.value != null) setState(() => _status = sub.value);
    }
    sub.addListener(upd);
    final ok = await connector.run(manual: true);
    sub.removeListener(upd);
    if (!mounted) return;
    if (ok && st.label.startsWith('BLE') && !stationCloudReady(st)) {
      // по Bluetooth є, а станція ще не в інтернеті — одразу пропонуємо зв'язати
      Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => CloudLinkPage(station: st)));
    } else if (ok) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('Підключено: ${st.label}')));
    } else {
      setState(() {
        _busy = false;
        _status = 'Дані збережено, але станція зараз недоступна. Додаток підключиться сам, щойно вона з\'явиться.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Підключити станцію по QR')),
        body: ListView(padding: const EdgeInsets.all(16), children: [
          const Text('На станції: Меню → Додаток → «Підключити телефон». Наведіть камеру на QR — '
              'Bluetooth, PIN і сервер налаштуються самі.', style: TextStyle(color: kMuted)),
          const SizedBox(height: 12),
          if (_info == null)
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AspectRatio(
                aspectRatio: 1,
                child: Stack(fit: StackFit.expand, children: [
                  MobileScanner(
                    controller: _cam,
                    onDetect: _onDetect,
                    errorBuilder: (_, e) => Container(
                      color: kCard,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(24),
                      child: Text('Камера недоступна: ${e.errorCode.name}', textAlign: TextAlign.center),
                    ),
                  ),
                  IgnorePointer(
                    child: Center(
                      child: Container(
                        width: 220,
                        height: 220,
                        decoration: BoxDecoration(
                          border: Border.all(color: kAccent, width: 3),
                          borderRadius: BorderRadius.circular(18),
                        ),
                      ),
                    ),
                  ),
                ]),
              ),
            )
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  const Row(children: [
                    Icon(Icons.qr_code_2, color: kAccent),
                    SizedBox(width: 8),
                    Text('Станцію знайдено', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                  ]),
                  const SizedBox(height: 8),
                  for (final s in _info!.summary()) Text('• $s'),
                ]),
              ),
            ),
          if (_wrong != null && _info == null)
            Padding(padding: const EdgeInsets.only(top: 12), child: Text(_wrong!, style: const TextStyle(color: kWarn))),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Row(children: [
                if (_busy) const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                if (_busy) const SizedBox(width: 10),
                Expanded(child: Text(_status!)),
              ]),
            ),
          if (_info != null && !_busy)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: OutlinedButton.icon(
                onPressed: () => setState(() {
                  _info = null;
                  _status = null;
                  _cam.start();
                }),
                icon: const Icon(Icons.qr_code_scanner),
                label: const Text('Сканувати ще раз'),
              ),
            ),
        ]),
      );
}
