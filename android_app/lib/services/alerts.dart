import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'air_sensor.dart' show iaqWord;
import 'diary_checkin.dart';
import 'notif_log.dart';
import 'photo_today.dart';

/// Пороги сповіщень (за замовчуванням), ключ -> значення.
const alertDefaults = <String, double>{'co2': 1200, 'pm2_5': 35, 'pm10': 75, 'voc_index': 250, 'iaq': 150};
const alertNames = <String, String>{'co2': 'CO₂', 'pm2_5': 'PM2.5', 'pm10': 'PM10', 'voc_index': 'VOC', 'iaq': 'Якість (мітки)'};
const alertUnits = <String, String>{'co2': 'ppm', 'pm2_5': 'мкг/м³', 'pm10': 'мкг/м³', 'voc_index': '', 'iaq': ''};

/// Локальні сповіщення: коли показник перетинає поріг угору (з паузою, щоб не спамити).
/// Працюють, поки додаток запущений (також у фоні, якщо Android його не закрив).
/// Для сповіщень, коли телефон далеко, потрібен сервер (хмара) — план у README.
class Alerts {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;
  static bool enabled = true;
  static final Map<String, double> thresholds = Map.of(alertDefaults);
  static final Map<String, bool> _above = {};
  static final Map<String, DateTime> _lastSent = {};
  static const cooldown = Duration(minutes: 30);

  /// Тап по сповіщенню з власним payload (напр. 'diary' — відкрити «Самопочуття»).
  static void Function(String payload)? onPayload;

  /// Тап по сповіщенню з журналу ([NotifLog]): ключ запису (повний текст) і куди вести далі.
  static void Function(String key, String target)? onMessage;

  static void _onTap(NotificationResponse r) {
    if (DiaryCheckin.handle(r)) return; // кнопка «як ви?» — записати, нічого не відкривати
    if (PhotoToday.handle(r)) return;
    final m = NotifLog.parse(r.payload);
    if (m != null && onMessage != null) {
      onMessage!(m.$1, m.$2);
      return;
    }
    final p = m?.$2 ?? r.payload;
    if (p != null && p.isNotEmpty) onPayload?.call(p);
  }

  static Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    enabled = p.getBool('alerts_on') ?? true;
    for (final k in alertDefaults.keys) {
      thresholds[k] = p.getDouble('alert_$k') ?? alertDefaults[k]!;
    }
    if (kIsWeb) return;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveNotificationResponse: _onTap,
        onDidReceiveBackgroundNotificationResponse: diaryCheckinBg,
      );
      _ready = true;
      // додаток запустили тапом по сповіщенню «Що за день»
      final launch = await _plugin.getNotificationAppLaunchDetails();
      final r = launch?.notificationResponse;
      if ((launch?.didNotificationLaunchApp ?? false) && r != null) {
        Future.delayed(const Duration(seconds: 2), () => _onTap(r));
      }
    } catch (e) {
      debugPrint('alerts init: $e');
    }
  }

  /// Запит дозволу (Android 13+). Повертає true, якщо дозволено.
  static Future<bool> requestPermission() async {
    if (!_ready) return false;
    final a = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    return await a?.requestNotificationsPermission() ?? true;
  }

  /// Чи дозволені сповіщення AirStation в Android (null — невідомо: веб, тест, плагін не готовий).
  static Future<bool?> permitted() async {
    if (!_ready) return null;
    try {
      final a = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      return await a?.areNotificationsEnabled();
    } catch (_) {
      return null;
    }
  }

  static Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool('alerts_on', enabled);
    for (final e in thresholds.entries) {
      await p.setDouble('alert_${e.key}', e.value);
    }
  }

  /// Викликається на кожен новий стан станції.
  static void check(Map<String, dynamic>? sensors) {
    if (!enabled || sensors == null) return;
    for (final k in thresholds.keys) {
      if (k == 'iaq') continue; // оцінка з міток — [checkTagAir]
      final v = (sensors[k] as num?)?.toDouble();
      if (v == null) continue;
      final lim = thresholds[k]!;
      final wasAbove = _above[k] ?? false;
      // гістерезис 5%, щоб не мигтіло біля порогу
      final nowAbove = wasAbove ? v > lim * 0.95 : v > lim;
      _above[k] = nowAbove;
      if (nowAbove && !wasAbove) {
        final last = _lastSent[k];
        if (last == null || DateTime.now().difference(last) > cooldown) {
          _lastSent[k] = DateTime.now();
          _show(k, v, lim);
        }
      }
    }
  }

  static const tagCooldown = Duration(hours: 3);
  static const _tagKey = 'alert_tag_air';
  static final Map<String, DateTime> _tagSeen = {};

  /// Чи сказати про якість повітря [iaq] з мітки за порогу [lim]: лише коли вона щойно стала гіршою за поріг (а не
  /// щоразу, поки погано) і минуло [tagCooldown]. [s] — {a: гірше порогу, t: коли казали, с}. → (сказати, новий стан).
  static (bool, Map<String, dynamic>) tagAirStep(Map? s, num iaq, double lim, int now) {
    final was = s?['a'] == true;
    final told = (s?['t'] as num?)?.toInt() ?? 0;
    // оцінка плаває сильніше за CO₂ — «знову добре» лише з запасом 15%
    final above = was ? iaq > lim * 0.85 : iaq > lim;
    final say = above && !was && now - told >= tagCooldown.inSeconds;
    return (say, {'a': above, 't': say ? now : told});
  }

  /// Якість повітря з газового датчика мітки [mac] ([where] — «Спальня», «Біля вас»). Стан — у prefs, спільний
  /// для відкритого додатка й фону, щоб про те саме не сказали обоє.
  static Future<void> checkTagAir(String mac, String where, num iaq, {DateTime? now}) async {
    final t = now ?? DateTime.now();
    final seen = _tagSeen[mac];
    if (kIsWeb || seen != null && t.difference(seen).inSeconds < 60) return;
    _tagSeen[mac] = t;
    final p = await SharedPreferences.getInstance();
    try {
      await p.reload();
    } catch (_) {}
    if (!(p.getBool('alerts_on') ?? true)) return;
    final lim = p.getDouble('alert_iaq') ?? alertDefaults['iaq']!;
    Map<String, dynamic> all = {};
    try {
      all = (jsonDecode(p.getString(_tagKey) ?? '{}') as Map).cast<String, dynamic>();
    } catch (_) {}
    final old = all[mac];
    final (say, next) = tagAirStep(old is Map ? old : null, iaq, lim, t.millisecondsSinceEpoch ~/ 1000);
    if (old is! Map || old['a'] != next['a'] || old['t'] != next['t']) {
      all[mac] = next;
      await p.setString(_tagKey, jsonEncode(all));
    }
    if (!say) return;
    await notify(
      'tag_air:$mac'.hashCode & 0x7fffffff,
      '$where: повітря погіршилось',
      'Якість ${iaq.round()}, ${iaqWord(iaq)} (оцінка з мітки, поріг ${lim.round()}). Провітріть.',
      channel: 'air_alerts',
      payload: 'tag:$mac',
    );
  }

  static Future<void> _show(String k, double v, double lim) async {
    if (!_ready) return;
    final unit = alertUnits[k]!.isEmpty ? '' : ' ${alertUnits[k]}';
    final body = k == 'co2'
        ? 'CO₂ ${v.round()}$unit (поріг ${lim.round()}). Провітріть приміщення.'
        : '${alertNames[k]} ${v.toStringAsFixed(0)}$unit — вище порогу ${lim.toStringAsFixed(0)}.';
    const title = 'AirStation: якість повітря погіршилась';
    final e = await NotifLog.add(title, body, channel: 'air_alerts', target: 'air:$k');
    await _plugin.show(
      id: k.hashCode & 0x7fffffff,
      title: title,
      body: body,
      payload: NotifLog.payloadFor(e),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'air_alerts',
          'Якість повітря',
          channelDescription: 'Сповіщення, коли CO₂, пил, VOC чи оцінка з мітки перевищують поріг',
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: _big(title, body),
        ),
      ),
    );
  }

  /// Ініціалізація без обробки запуску — для фонових задач (там init() не викликали).
  static Future<bool> _ensure() async {
    if (_ready || kIsWeb) return _ready;
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveNotificationResponse: _onTap,
        onDidReceiveBackgroundNotificationResponse: diaryCheckinBg,
      );
      _ready = true;
    } catch (e) {
      debugPrint('alerts bg init: $e');
    }
    return _ready;
  }

  static const _channels = <String, (String, String)>{
    'photo_send': ('Фото на рамку', 'Чи дійшли фото, надіслані на фоторамку'),
    'photo_today': ('Спогади й особливі дні', 'Ранковий альбом дня і особливі дати'),
    'station': ('Стан станції', 'Коли станція довго не на зв\'язку'),
    'people': ('Люди', 'Хтось просить доступ до вашої станції'),
    'air_alerts': ('Якість повітря', 'Сповіщення, коли CO₂, пил, VOC чи оцінка з мітки перевищують поріг'),
    'air_report': ('Звіти про повітря', 'Зранку — ніч і порада дня, увечері — підсумок дня, тижня, місяця чи року'),
    'diary': ('Самопочуття', 'Нагадування відмітитись і звіти щоденника (вмикаються в його налаштуваннях)'),
  };

  /// Довгий текст розгортається в шторці повністю (а не обрізається одним рядком).
  static BigTextStyleInformation _big(String title, String body) =>
      BigTextStyleInformation(body, contentTitle: title);

  /// Звичайне сповіщення (результат відправки фото, ранковий альбом…).
  /// Текст зберігається в журналі «Повідомлення»; [payload] — яку сторінку відкриє тап (ui/notif_open.dart),
  /// без нього — повний текст (див. [onMessage]).
  static Future<void> notify(
    int id,
    String title,
    String body, {
    String channel = 'photo_send',
    String? payload,
    List<AndroidNotificationAction>? actions,
  }) async {
    if (!await _ensure()) return;
    final (name, desc) = _channels[channel] ?? (channel, '');
    try {
      final e = await NotifLog.add(title, body, channel: channel, target: payload ?? '');
      // ранковий альбом відкриває свою сторінку — там і так усе видно;
      // звіт про повітря — одразу свою сторінку з графіками;
      // «як ви?» — одразу швидка відмітка (смужки), а не стрічка повідомлень
      final pl = channel == 'photo_today' || (payload ?? '').startsWith('diary_quick') || payload == 'diary_day' ||
              (payload ?? '').startsWith('diary_risk') ||
              (payload ?? '').startsWith('air_report:')
          ? payload : NotifLog.payloadFor(e);
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        payload: pl,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            channel,
            name,
            channelDescription: desc,
            importance: channel == 'air_alerts' ? Importance.high : Importance.defaultImportance,
            styleInformation: _big(title, body),
            actions: actions,
          ),
        ),
      );
    } catch (e) {
      debugPrint('notify: $e');
    }
  }

  /// Тихе сповіщення з прогресом (не можна змахнути, поки триває).
  static Future<void> progress(int id, String title, String body, (int, int)? p) async {
    if (!await _ensure()) return;
    try {
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        payload: 'photos',
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'photo_send_progress',
            'Надсилання фото',
            channelDescription: 'Хід відправки фото на рамку',
            importance: Importance.low,
            priority: Priority.low,
            ongoing: true,
            onlyAlertOnce: true,
            showProgress: p != null,
            maxProgress: p?.$2 ?? 0,
            progress: p?.$1 ?? 0,
            indeterminate: p == null,
          ),
        ),
      );
    } catch (e) {
      debugPrint('progress: $e');
    }
  }

  static Future<void> cancel(int id) async {
    if (!_ready) return;
    try {
      await _plugin.cancel(id: id);
    } catch (_) {}
  }

  /// Тестове сповіщення з налаштувань.
  static Future<void> test() => _show('co2', 1350, thresholds['co2']!);
}
