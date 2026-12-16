import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:ota_update/ota_update.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Перевірка нової версії: останній реліз GitHub (тег app-bN, N = номер збірки CI)
/// порівнюється з buildNumber встановленого APK.
class UpdateInfo {
  UpdateInfo(this.build, this.url, this.name, {this.sameKey});
  final int build;
  final String url, name;

  /// Чи нова збірка підписана тим самим ключем (null — невідомо: реліз без позначки sig).
  /// false — Android не поставить її поверх: спершу видалити старий додаток.
  final bool? sameKey;
}

/// Хід завантаження/встановлення в додатку.
class UpdateProgress {
  const UpdateProgress(this.text, {this.frac, this.error = false});
  final String text;
  final double? frac;
  final bool error;
}

class Updater {
  static const repo = 'Akustik13/rpi-airstation';
  static const apkUrl = 'https://github.com/$repo/releases/latest/download/airstation.apk';

  /// Знайдене оновлення (null — немає або ще не перевіряли).
  static final available = ValueNotifier<UpdateInfo?>(null);
  static String current = '';

  /// Для сторінки «Про додаток»: що встановлено і що є на GitHub.
  static String version = '', build = '', mySig = '';
  static int? latestBuild;
  static DateTime? latestAt, checkedAt;
  static bool? latestSameKey;

  /// Постійний ключ підпису (release, з 16.12.2026): SHA-256 сертифіката починається/закінчується так.
  static bool get releaseKey => mySig.startsWith('A868') && mySig.endsWith('2926');

  static Future<void> loadInfo() async {
    if (kIsWeb) return;
    final info = await PackageInfo.fromPlatform();
    version = info.version;
    build = info.buildNumber;
    mySig = info.buildSignature.replaceAll(':', '').toUpperCase();
    current = '${info.version} (збірка ${info.buildNumber})';
  }

  static final progress = ValueNotifier<UpdateProgress?>(null);

  /// [force] — ігнорувати інтервал 6 год між перевірками.
  static Future<UpdateInfo?> check({bool force = false}) async {
    if (kIsWeb) return null;
    final info = await PackageInfo.fromPlatform();
    await loadInfo();
    final p = await SharedPreferences.getInstance();
    final last = p.getInt('upd_checked') ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - last < 3600 * 1000) return available.value;
    await p.setInt('upd_checked', now);
    final r = await http
        .get(
          Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
          headers: {'Accept': 'application/vnd.github+json'},
        )
        .timeout(const Duration(seconds: 10));
    if (r.statusCode != 200) throw Exception('GitHub: HTTP ${r.statusCode}');
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    final tag = '${j['tag_name'] ?? ''}';
    final m = RegExp(r'(\d+)$').firstMatch(tag);
    final remote = int.tryParse(m?.group(1) ?? '') ?? 0;
    final mine = int.tryParse(info.buildNumber) ?? 0;
    String url = apkUrl;
    for (final a in (j['assets'] as List? ?? [])) {
      if ('${a['name']}'.endsWith('.apk')) url = '${a['browser_download_url']}';
    }
    // CI дописує в опис релізу «sig: <SHA-256 сертифіката>» — порівнюємо зі своїм підписом
    final sig = RegExp(r'sig:\s*([0-9A-Fa-f]{64})').firstMatch('${j['body'] ?? ''}')?.group(1)?.toUpperCase();
    final sameKey = (sig == null || mySig.isEmpty) ? null : sig == mySig;
    latestBuild = remote;
    latestAt = DateTime.tryParse('${j['published_at'] ?? ''}')?.toLocal();
    latestSameKey = sameKey;
    checkedAt = DateTime.now();
    final skip = p.getInt('upd_skip') ?? 0;
    available.value = (remote > mine && (force || remote != skip))
        ? UpdateInfo(remote, url, '${j['name'] ?? tag}', sameKey: sameKey)
        : null;
    return available.value;
  }

  static Future<void> download(UpdateInfo u) => launchUrl(Uri.parse(u.url), mode: LaunchMode.externalApplication);

  /// Завантажити APK у додатку і відкрити встановлення. Якщо не вдалося — через браузер.
  static void install(UpdateInfo u) {
    if (progress.value != null && !progress.value!.error) return;
    progress.value = const UpdateProgress('Завантажую оновлення…', frac: 0);
    try {
      OtaUpdate()
          .execute(u.url, destinationFilename: 'airstation.apk')
          .listen(
            (e) {
              switch (e.status) {
                case OtaStatus.DOWNLOADING:
                  final pc = double.tryParse(e.value ?? '') ?? 0;
                  progress.value = UpdateProgress('Завантажую оновлення… ${pc.round()}%', frac: pc / 100);
                case OtaStatus.INSTALLING:
                  progress.value = const UpdateProgress('Відкриваю встановлення — натисніть «Оновити» / «Встановити»');
                case OtaStatus.INSTALLATION_DONE:
                  progress.value = null;
                case OtaStatus.PERMISSION_NOT_GRANTED_ERROR:
                  progress.value = const UpdateProgress(
                    'Дозвольте AirStation встановлювати додатки (Android спитає) і натисніть «Оновити» ще раз',
                    error: true,
                  );
                default:
                  progress.value = UpdateProgress(
                    'Не вдалося (${e.status.name}) — відкриваю завантаження в браузері',
                    error: true,
                  );
                  download(u);
              }
            },
            onError: (Object e) {
              progress.value = const UpdateProgress('Не вдалося завантажити — відкриваю в браузері', error: true);
              download(u);
            },
          );
    } catch (_) {
      progress.value = null;
      download(u);
    }
  }

  static Future<void> skip(UpdateInfo u) async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('upd_skip', u.build);
    available.value = null;
  }
}
