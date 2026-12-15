import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// Перевірка нової версії: останній реліз GitHub (тег app-bN, N = номер збірки CI)
/// порівнюється з buildNumber встановленого APK.
class UpdateInfo {
  UpdateInfo(this.build, this.url, this.name);
  final int build;
  final String url, name;
}

class Updater {
  static const repo = 'Akustik13/rpi-airstation';
  static const apkUrl = 'https://github.com/$repo/releases/latest/download/airstation.apk';

  /// Знайдене оновлення (null — немає або ще не перевіряли).
  static final available = ValueNotifier<UpdateInfo?>(null);
  static String current = '';

  /// [force] — ігнорувати інтервал 6 год між перевірками.
  static Future<UpdateInfo?> check({bool force = false}) async {
    if (kIsWeb) return null;
    final info = await PackageInfo.fromPlatform();
    current = '${info.version} (збірка ${info.buildNumber})';
    final p = await SharedPreferences.getInstance();
    final last = p.getInt('upd_checked') ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - last < 6 * 3600 * 1000) return available.value;
    await p.setInt('upd_checked', now);
    final r = await http
        .get(Uri.parse('https://api.github.com/repos/$repo/releases/latest'),
            headers: {'Accept': 'application/vnd.github+json'})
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
    final skip = p.getInt('upd_skip') ?? 0;
    available.value = (remote > mine && (force || remote != skip)) ? UpdateInfo(remote, url, '${j['name'] ?? tag}') : null;
    return available.value;
  }

  static Future<void> download(UpdateInfo u) =>
      launchUrl(Uri.parse(u.url), mode: LaunchMode.externalApplication);

  static Future<void> skip(UpdateInfo u) async {
    final p = await SharedPreferences.getInstance();
    await p.setInt('upd_skip', u.build);
    available.value = null;
  }
}
