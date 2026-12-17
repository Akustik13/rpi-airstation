import 'package:airstation_app/services/home_widget_sync.dart';
import 'package:airstation_app/services/link_diag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final now = DateTime(2026, 12, 17, 15, 0);
  double ts(DateTime t) => t.millisecondsSinceEpoch / 1000;

  test('діагностика: сервер є, станція офлайн за LWT або давніми даними', () {
    final d = LinkDiag.of(brokerUp: true, peerStatus: 'offline', stateTs: ts(DateTime(2026, 12, 17, 14, 5)), now: now)!;
    expect(d.problem, LinkProblem.stationOffline);
    expect(d.title, contains('з 14:05'));
    expect(
      LinkDiag.of(brokerUp: true, stateTs: ts(now.subtract(const Duration(minutes: 5))), now: now)?.problem,
      LinkProblem.stationOffline,
    );
    expect(LinkDiag.of(brokerUp: true, peerStatus: 'online', stateTs: ts(now), now: now), isNull);
  });

  test('діагностика: немає інтернету чи сервер недоступний', () {
    expect(LinkDiag.of(brokerUp: false, dnsOk: false)!.problem, LinkProblem.noInternet);
    final s = LinkDiag.of(brokerUp: false, host: 'example.org')!;
    expect(s.problem, LinkProblem.server);
    expect(s.detail, contains('example.org'));
    expect(LinkDiag.sinceText(DateTime(2026, 12, 16, 9, 3), now: now), 'з 16.12 09:03');
  });

  test('віджет: давні дані — час даних і попередження', () {
    final st = {
      'ts': ts(DateTime(2026, 12, 17, 13, 40)),
      'sensors': {'co2': 600},
    };
    final v = HomeWidgetSync.compose(st, at: now);
    expect(v['w_time'], '13:40');
    expect(v['w_note'], contains('Станція офлайн з 13:40'));
    final fresh = HomeWidgetSync.compose({...st, 'ts': ts(now)}, at: now);
    expect(fresh['w_note'], isNot(contains('офлайн')));
  });

  test('сповіщення «офлайн» — один раз на випадок', () async {
    SharedPreferences.setMockInitialValues({});
    final old = ts(DateTime(2026, 12, 17, 14, 0));
    await HomeWidgetSync.offlineCheck(old, 'offline', now: now);
    final p = await SharedPreferences.getInstance();
    expect(p.getString('offline_notified'), '$old');
    await HomeWidgetSync.offlineCheck(ts(now), 'online', now: now);
    expect(p.getString('offline_notified'), isNull);
  });
}
