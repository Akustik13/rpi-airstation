import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../station.dart';
import '../transport/cloud_transport.dart';
import 'connector.dart';

/// Зменшити фото до розміру екрана станції (1280 по ширині / 1710 по висоті), JPEG 82 %,
/// з урахуванням EXIF-повороту. Важкі фото по BLE йшли б хвилинами.
Future<Uint8List> prepareJpeg(Uint8List raw) => compute(_prepare, raw);

Uint8List _prepare(Uint8List raw) {
  final src = img.decodeImage(raw);
  if (src == null) return raw;
  var im = img.bakeOrientation(src);
  final k = [1280 / im.width, 1710 / im.height, 1.0].reduce((a, b) => a < b ? a : b);
  if (k < 1) im = img.copyResize(im, width: (im.width * k).round(), height: (im.height * k).round());
  return img.encodeJpg(im, quality: 82);
}

String jpgName(String n) {
  final base = n.split('/').last.split('\\').last;
  final dot = base.lastIndexOf('.');
  return '${dot > 0 ? base.substring(0, dot) : base}.jpg';
}

/// Адреса веб-сервера (hub) з налаштувань хмари: лише якщо хмара задана як https://домен.
Uri? hubBase(CloudConfig c) {
  final u = Uri.tryParse(c.host.trim());
  if (u == null || u.host.isEmpty || !(u.scheme == 'https' || u.scheme == 'http')) return null;
  return Uri(scheme: u.scheme, host: u.host, port: u.hasPort ? u.port : null);
}

/// Надіслати через сервер (POST `/api/<id>/photos`, multipart). Сервер сам віддасть фото станції.
/// Повертає імена на станції (`cloud/<ім'я>`).
Future<List<String>> sendViaServer(CloudConfig c, List<(String, Uint8List)> files) async {
  final base = hubBase(c);
  if (base == null) throw Exception('сервер не налаштовано');
  final req = http.MultipartRequest('POST', base.replace(path: '/api/${c.deviceId}/photos'));
  if (c.user.isNotEmpty) req.headers['Authorization'] = 'Basic ${base64Encode(utf8.encode('${c.user}:${c.pass}'))}';
  for (final (name, bytes) in files) {
    req.files.add(http.MultipartFile.fromBytes('file', bytes, filename: name));
  }
  final r = await http.Response.fromStream(await req.send().timeout(const Duration(seconds: 60)));
  if (r.statusCode != 200) throw Exception('сервер: HTTP ${r.statusCode}');
  final j = jsonDecode(r.body) as Map<String, dynamic>;
  final added = ((j['added'] as List?) ?? []).map((e) => 'cloud/${(e as Map)['name']}').toList();
  if (added.isEmpty) throw Exception('сервер не прийняв фото');
  return added;
}

/// Надіслати через підключену станцію (BLE або MQTT): photo_begin → chunk × N → end.
Future<String?> sendViaStation(Station st, String name, Uint8List bytes,
    {bool show = false, void Function(double)? progress, bool Function()? cancelled}) async {
  final b = await st.request('photo_begin', {'name': name, 'size': bytes.length}, const Duration(seconds: 15));
  final tid = '${b['tid']}';
  final chunk = ((b['chunk'] as num?) ?? 3072).toInt();
  var seq = 0;
  for (var off = 0; off < bytes.length; off += chunk) {
    if (cancelled?.call() ?? false) return null;
    final end = (off + chunk < bytes.length) ? off + chunk : bytes.length;
    final b64 = base64Encode(bytes.sublist(off, end));
    for (var attempt = 0;; attempt++) {
      try {
        await st.request('photo_chunk', {'tid': tid, 'seq': seq, 'b64': b64}, const Duration(seconds: 15));
        break;
      } on TimeoutException {
        if (attempt >= 2) rethrow;
      }
    }
    seq++;
    progress?.call(end / bytes.length);
  }
  final r = await st.request('photo_end', {'tid': tid, 'show': show}, const Duration(seconds: 40));
  return '${r['name'] ?? name}';
}

/// Показати фото з сервера, коли станція його синхронізує (кілька спроб).
Future<void> showWhenSynced(Station st, String name) async {
  for (var i = 0; i < 6; i++) {
    await Future.delayed(Duration(seconds: i == 0 ? 3 : 5));
    if (!st.connected) {
      await connector.run();
      if (!st.connected) continue;
    }
    try {
      await st.request('photo_show', {'name': name, 'frame': true});
      return;
    } catch (_) {/* ще не синхронізовано */}
  }
}
