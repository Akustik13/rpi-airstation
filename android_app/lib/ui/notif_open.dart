import 'package:material_ui/material_ui.dart';

import '../services/alerts.dart' show alertNames;
import '../services/notif_log.dart';
import '../station.dart';
import 'account_page.dart';
import 'air_report_page.dart';
import 'charts_page.dart';
import 'diary_page.dart';
import 'diary_quick_page.dart';
import 'diary_risk_page.dart';
import 'link_map.dart';
import 'photos_page.dart';
import 'tags_pages.dart' show TagPage;
import 'where_map_page.dart';
import 'whereabouts_page.dart';

/// Куди веде сповіщення: [id] — щоб не відкривати ту саму сторінку двічі, [label] — напис кнопки в
/// «Повідомленнях», [page] — сторінка (null — аркуш «Хто з ким з'єднаний»).
typedef NotifDest = ({String id, String label, Widget Function()? page});

/// Єдине місце, де записано, яка сторінка в якого сповіщення: і тап у шторці, і кнопка в «Повідомленнях».
///
/// [channel] і [body] — для записів журналу без [target] (старі сповіщення). null — окремої сторінки немає.
/// Нове сповіщення додатка: дати йому `payload` і рядок тут.
NotifDest? notifDest(Station st, String target, {String channel = '', String body = ''}) {
  final i = target.indexOf(':');
  final kind = i < 0 ? target : target.substring(0, i);
  final arg = i < 0 ? null : target.substring(i + 1);
  NotifDest to(String label, Widget Function() page) => (id: target, label: label, page: page);

  switch (target) {
    case 'airstation://people':
      return to('Відкрити «Люди і акаунт»', () => AccountPage(station: st));
    case 'airstation://wheremap':
      return to('Відкрити карту', () => WhereMapPage(station: st));
    case 'airstation://where':
      return to('Відкрити «Де я»', () => WhereaboutsPage(station: st));
    case 'airstation://link':
      return (id: target, label: 'Хто з ким з\'єднаний', page: null);
  }
  switch (kind) {
    case 'diary' || 'diary_day':
      return to('Відкрити «Самопочуття»', () => const DiaryPage());
    case 'diary_quick':
      return to('Відмітити', () => DiaryQuickPage(risk: arg));
    case 'diary_risk':
      return to('Дізнатись більше', () => DiaryRiskPage(focus: arg));
    case 'air_report':
      return to('Відкрити звіт', () => AirReportPage(station: st, initial: arg));
    case 'air':
      return to('Відкрити графік', () => ChartsPage(station: st, initial: arg ?? 'co2'));
    case 'tag' when arg != null:
      return to('Відкрити мітку', () => TagPage(station: st, mac: arg));
    case 'photos':
      return to('Відкрити фоторамку', () => PhotosPage(station: st));
  }
  if (target.isNotEmpty) return null;
  return switch (channel) {
    'diary' => notifDest(st, 'diary'),
    'people' => notifDest(st, 'airstation://people'),
    'station' => notifDest(st, 'airstation://link'),
    'photo_send' => notifDest(st, 'photos'),
    // «VOC 333 — вище порогу 250.»: показник — перше слово
    'air_alerts' => notifDest(
      st,
      'air:${alertNames.entries.where((e) => body.startsWith('${e.value} ')).firstOrNull?.key ?? 'co2'}',
    ),
    _ => null,
  };
}

/// Відкрити сторінку сповіщення. Якщо вона вже відкрита зверху (тапнули вдруге) — оновити її, а не класти
/// другу таку саму поверх.
void openNotifDest(NavigatorState nav, Station st, NotifDest d) {
  Route<dynamic>? top;
  nav.popUntil((r) {
    top = r;
    return true;
  });
  // Назву маршруту Flutter розбирає як адресу, а «diary_risk:dry» — не адреса («_» перед «:»): виняток посеред
  // переходу, і замість сторінки лишається порожній чорний екран. Тому — закодована, як шлях.
  final name = '/notif/${Uri.encodeComponent(d.id)}';
  final same = top?.settings.name == name;
  final settings = RouteSettings(name: name);
  final page = d.page;
  if (page == null) {
    if (!same) showLinkMapSheet(nav.context, st, routeSettings: settings); // аркуш і так живий
    return;
  }
  final r = MaterialPageRoute<void>(settings: settings, builder: (_) => page());
  same ? nav.pushReplacement(r) : nav.push(r);
}

/// Тап по сповіщенню з журналу: одразу його сторінка. → false — сторінки немає, показати повний текст.
Future<bool> openNotif(NavigatorState? Function() nav, Station st, String key, String target) async {
  var d = notifDest(st, target);
  if (d == null) {
    // сповіщення без адреси (надіслала попередня версія): що це було — знає журнал
    final e = (await NotifLog.all()).where((e) => e.key == key).firstOrNull;
    if (e != null) d = notifDest(st, e.target, channel: e.channel, body: e.body);
  }
  final n = nav();
  if (d == null || n == null || !n.mounted) return false;
  openNotifDest(n, st, d);
  NotifLog.markRead(key);
  return true;
}
