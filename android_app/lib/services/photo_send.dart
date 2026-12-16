import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import '../station.dart';
import '../transport/cloud_transport.dart';
import 'connector.dart';
import 'exif_lite.dart';

/// Зменшити фото до розміру екрана станції (1280 по ширині / 1710 по висоті), JPEG 82 %,
/// з урахуванням EXIF-повороту. Важкі фото по BLE йшли б хвилинами.
Future<Uint8List> prepareJpeg(Uint8List raw) => compute(_prepare, raw);

/// Вирізати кадр 16:9 (зум [z], центр [cx],[cy] від картинки, повернутої на [rot]°) → рівно 1280×720.
Future<Uint8List> cropJpeg(Uint8List raw, int rot, double z, double cx, double cy) =>
    compute(_crop, (raw, rot, z, cx, cy));

Uint8List _crop((Uint8List, int, double, double, double) a) {
  final (raw, rot, z, cx, cy) = a;
  final src = img.decodeImage(raw);
  if (src == null) return raw;
  var im = img.bakeOrientation(src);
  if (rot % 360 != 0) im = img.copyRotate(im, angle: rot % 360);
  final w = im.width.toDouble(), h = im.height.toDouble();
  var (cw, ch) = w / h > 16 / 9 ? (h * 16 / 9, h) : (w, w * 9 / 16);
  cw /= z.clamp(1.0, 8.0);
  ch /= z.clamp(1.0, 8.0);
  final x = (cx * w - cw / 2).clamp(0.0, w - cw), y = (cy * h - ch / 2).clamp(0.0, h - ch);
  im = img.copyCrop(im, x: x.round(), y: y.round(), width: cw.round(), height: ch.round());
  im = img.copyResize(im, width: 1280, height: 720, interpolation: img.Interpolation.average);
  // дата зйомки й GPS — для альбомів і спогадів на станції (кодування їх губить)
  return withExif(img.encodeJpg(im, quality: 92), readPhotoExif(raw));
}

Uint8List _prepare(Uint8List raw) {
  final src = img.decodeImage(raw);
  if (src == null) return raw;
  var im = img.bakeOrientation(src);
  final k = [1280 / im.width, 1710 / im.height, 1.0].reduce((a, b) => a < b ? a : b);
  // average (а не типовий nearest!) — інакше зменшення дає «сходинки» й шум на дрібних деталях
  if (k < 1) {
    im = img.copyResize(
      im,
      width: (im.width * k).round(),
      height: (im.height * k).round(),
      interpolation: img.Interpolation.average,
    );
  }
  return withExif(img.encodeJpg(im, quality: 92), readPhotoExif(raw));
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

/// Запит, який переживає обрив: якщо зв'язок упав (згорнули додаток, відкрили галерею) —
/// перепідключаємось і повторюємо той самий запит (повтор шматка станція ігнорує).
Future<Map<String, dynamic>> _robust(
  Station st,
  String op,
  Map<String, dynamic> args,
  Duration t, {
  void Function(String)? onStatus,
}) async {
  for (var attempt = 0; ; attempt++) {
    try {
      if (!st.connected || st.lost) throw Exception('немає зв\'язку');
      return await st.request(op, args, t);
    } catch (e) {
      if (attempt >= 5 || e is StationError) rethrow;
      if (!st.connected || st.lost || e is TimeoutException) {
        onStatus?.call('Зв\'язок перервався — перепідключаюсь…');
        await connector.run(manual: true);
        if (!st.connected) await Future.delayed(const Duration(seconds: 3));
      }
    }
  }
}

/// Надіслати через підключену станцію (BLE або MQTT): photo_begin → chunk × N → end.
/// Обрив зв'язку посередині — перепідключення й продовження з того ж шматка
/// (станція тримає незавершену передачу 5 хв).
Future<String?> sendViaStation(
  Station st,
  String name,
  Uint8List bytes, {
  bool show = false,
  void Function(double)? progress,
  bool Function()? cancelled,
  void Function(String)? onStatus,
}) async {
  // дата/GPS ще й окремо — станція збереже їх, навіть якщо сама перекодує фото
  final info = readPhotoExif(bytes).toArgs();
  final b = await _robust(
    st,
    'photo_begin',
    {'name': name, 'size': bytes.length, ...info},
    const Duration(seconds: 15),
    onStatus: onStatus,
  );
  final tid = '${b['tid']}';
  final chunk = ((b['chunk'] as num?) ?? 3072).toInt();
  var seq = 0;
  for (var off = 0; off < bytes.length; off += chunk) {
    if (cancelled?.call() ?? false) return null;
    final end = (off + chunk < bytes.length) ? off + chunk : bytes.length;
    final b64 = base64Encode(bytes.sublist(off, end));
    await _robust(
      st,
      'photo_chunk',
      {'tid': tid, 'seq': seq, 'b64': b64},
      const Duration(seconds: 15),
      onStatus: onStatus,
    );
    seq++;
    progress?.call(end / bytes.length);
  }
  final r = await _robust(st, 'photo_end', {'tid': tid, 'show': show}, const Duration(seconds: 40), onStatus: onStatus);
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
    } catch (_) {
      /* ще не синхронізовано */
    }
  }
}

/// Налаштування фото з сервера (поворот, вписування) — коли станція його синхронізує.
Future<void> applyMetaWhenSynced(Station st, String name, Map<String, dynamic> meta) async {
  for (var i = 0; i < 6; i++) {
    await Future.delayed(Duration(seconds: i == 0 ? 4 : 5));
    if (!st.connected) continue;
    try {
      await st.request('photo_meta', {'name': name, ...meta});
      return;
    } catch (_) {}
  }
}
