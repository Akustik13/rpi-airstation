import 'dart:convert';
import 'dart:typed_data';

/// Дата зйомки, GPS і камера з EXIF — для альбомів і спогадів на станції.
///
/// Телефон зменшує фото перед відправкою, а кодування JPEG губить EXIF. Тому:
/// [readPhotoExif] читає дані з оригіналу, [withExif] вписує в готовий JPEG мінімальний
/// EXIF (Orientation=1 — поворот уже застосовано; DateTimeOriginal; GPS; Make/Model),
/// а sendViaStation ще й передає їх у photo_begin (taken/lat/lon).
class PhotoExif {
  const PhotoExif({this.taken, this.lat, this.lon, this.make = '', this.model = ''});
  final DateTime? taken;
  final double? lat, lon;
  final String make, model;

  bool get isEmpty => taken == null && lat == null && make.isEmpty && model.isEmpty;
  bool get hasGps => lat != null && lon != null;

  /// Аргументи для photo_begin.
  Map<String, dynamic> toArgs() => {
        if (taken != null) 'taken': _fmt(taken!, 'T', '-'),
        if (hasGps) 'lat': lat,
        if (hasGps) 'lon': lon,
      };

  @override
  String toString() => 'PhotoExif($taken, $lat, $lon, $make $model)';
}

String _two(int v) => v.toString().padLeft(2, '0');
String _fmt(DateTime d, String sep, String dsep) =>
    '${d.year.toString().padLeft(4, '0')}$dsep${_two(d.month)}$dsep${_two(d.day)}$sep${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';

DateTime? _parseDt(String s) {
  final m = RegExp(r'^(\d{4})[:\-.](\d{2})[:\-.](\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?').firstMatch(s.trim());
  if (m == null) return null;
  final g = [for (var i = 1; i <= 6; i++) int.tryParse(m.group(i) ?? '0') ?? 0];
  if (g[0] < 1980 || g[1] < 1 || g[1] > 12 || g[2] < 1 || g[2] > 31) return null;
  return DateTime(g[0], g[1], g[2], g[3], g[4], g[5]);
}

/// Сегмент APP1 «Exif» з JPEG: (початок маркера, довжина з маркером) або null.
(int, int)? _findApp1(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 4 <= b.length) {
    if (b[i] != 0xFF) return null;
    final m = b[i + 1];
    if (m == 0xD9 || m == 0xDA) return null;
    final len = (b[i + 2] << 8) | b[i + 3];
    if (m == 0xE1 && i + 10 <= b.length && ascii.decode(b.sublist(i + 4, i + 8), allowInvalid: true) == 'Exif') {
      return (i, len + 2);
    }
    i += 2 + len;
  }
  return null;
}

PhotoExif readPhotoExif(Uint8List b) {
  try {
    final seg = _findApp1(b);
    if (seg == null) return const PhotoExif();
    final t = ByteData.sublistView(b, seg.$1 + 10, seg.$1 + seg.$2);
    final le = t.getUint8(0) == 0x49;
    final en = le ? Endian.little : Endian.big;
    int u16(int o) => t.getUint16(o, en);
    int u32(int o) => t.getUint32(o, en);
    Map<int, (int, int, int)> ifd(int off) {
      final out = <int, (int, int, int)>{};
      if (off <= 0 || off + 2 > t.lengthInBytes) return out;
      final n = u16(off);
      for (var i = 0; i < n && i < 400; i++) {
        final e = off + 2 + 12 * i;
        if (e + 12 > t.lengthInBytes) break;
        final typ = u16(e + 2), cnt = u32(e + 4);
        const size = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 7: 1, 9: 4, 10: 8};
        final ln = (size[typ] ?? 1) * cnt;
        out[u16(e)] = (typ, cnt, ln <= 4 ? e + 8 : u32(e + 8));
      }
      return out;
    }

    String str((int, int, int) v) {
      final (_, cnt, off) = v;
      if (off + cnt > t.lengthInBytes) return '';
      final bytes = Uint8List.sublistView(t, off, off + cnt);
      final z = bytes.indexOf(0);
      return utf8.decode(z >= 0 ? bytes.sublist(0, z) : bytes, allowMalformed: true).trim();
    }

    int uint((int, int, int) v) => v.$1 == 3 ? u16(v.$3) : u32(v.$3);
    List<double> rats((int, int, int) v) => [
          for (var i = 0; i < v.$2; i++)
            if (v.$3 + 8 * i + 8 <= t.lengthInBytes)
              (u32(v.$3 + 8 * i + 4) == 0 ? 0.0 : u32(v.$3 + 8 * i) / u32(v.$3 + 8 * i + 4))
        ];

    final i0 = ifd(u32(4));
    final make = i0[0x010F] != null ? str(i0[0x010F]!) : '';
    final model = i0[0x0110] != null ? str(i0[0x0110]!) : '';
    DateTime? when;
    if (i0[0x8769] != null) {
      final ex = ifd(uint(i0[0x8769]!));
      for (final tag in [0x9003, 0x9004]) {
        if (ex[tag] != null) when ??= _parseDt(str(ex[tag]!));
      }
    }
    if (when == null && i0[0x0132] != null) when = _parseDt(str(i0[0x0132]!));
    double? lat, lon;
    if (i0[0x8825] != null) {
      final g = ifd(uint(i0[0x8825]!));
      if (g[2] != null && g[4] != null) {
        final la = rats(g[2]!), lo = rats(g[4]!);
        if (la.length == 3 && lo.length == 3) {
          var a = la[0] + la[1] / 60 + la[2] / 3600, o = lo[0] + lo[1] / 60 + lo[2] / 3600;
          if (g[1] != null && str(g[1]!).toUpperCase().startsWith('S')) a = -a;
          if (g[3] != null && str(g[3]!).toUpperCase().startsWith('W')) o = -o;
          if (a.abs() <= 90 && o.abs() <= 180 && (a.abs() > 1e-6 || o.abs() > 1e-6)) {
            lat = a;
            lon = o;
          }
        }
      }
    }
    return PhotoExif(taken: when, lat: lat, lon: lon, make: make, model: model);
  } catch (_) {
    return const PhotoExif();
  }
}

/// Готовий JPEG + мінімальний EXIF (старий APP1 «Exif», якщо є, замінюється).
Uint8List withExif(Uint8List jpeg, PhotoExif e) {
  if (jpeg.length < 4 || jpeg[0] != 0xFF || jpeg[1] != 0xD8) return jpeg;
  var body = jpeg;
  final old = _findApp1(jpeg);
  if (old != null) {
    body = Uint8List.fromList([...jpeg.sublist(0, old.$1), ...jpeg.sublist(old.$1 + old.$2)]);
  }
  final app1 = _buildApp1(e);
  return Uint8List.fromList([0xFF, 0xD8, ...app1, ...body.sublist(2)]);
}

/// TIFF (little-endian): IFD0 [Make, Model, Orientation, ExifIFD, GPS] → ExifIFD [DateTimeOriginal] → GPS.
Uint8List _buildApp1(PhotoExif e) {
  final make = e.make.isEmpty ? null : ascii.encode(_ascii(e.make));
  final model = e.model.isEmpty ? null : ascii.encode(_ascii(e.model));
  final dt = e.taken == null ? null : ascii.encode(_fmt(e.taken!, ' ', ':'));
  final gps = e.hasGps;

  // Записи: (tag, type, count, inline-значення або дані «збоку»)
  final ifd0 = <(int, int, int, List<int>)>[];
  if (make != null) ifd0.add((0x010F, 2, make.length + 1, [...make, 0]));
  if (model != null) ifd0.add((0x0110, 2, model.length + 1, [...model, 0]));
  ifd0.add((0x0112, 3, 1, [1, 0]));
  if (dt != null) ifd0.add((0x8769, 4, 1, const [])); // offset підставимо
  if (gps) ifd0.add((0x8825, 4, 1, const []));

  List<int> rat(int num, int den) => [..._le32(num), ..._le32(den)];
  List<int> dms(double v) {
    v = v.abs();
    final d = v.floor();
    final m = ((v - d) * 60).floor();
    final s = ((v - d - m / 60) * 3600 * 1000).round();
    return [...rat(d, 1), ...rat(m, 1), ...rat(s, 1000)];
  }

  final exifIfd = <(int, int, int, List<int>)>[if (dt != null) (0x9003, 2, dt.length + 1, [...dt, 0])];
  final gpsIfd = <(int, int, int, List<int>)>[
    if (gps) (0x0000, 1, 4, [2, 3, 0, 0]),
    if (gps) (0x0001, 2, 2, [e.lat! >= 0 ? 0x4E : 0x53, 0]),
    if (gps) (0x0002, 5, 3, dms(e.lat!)),
    if (gps) (0x0003, 2, 2, [e.lon! >= 0 ? 0x45 : 0x57, 0]),
    if (gps) (0x0004, 5, 3, dms(e.lon!)),
  ];

  int ifdSize(List<(int, int, int, List<int>)> l) =>
      2 + 12 * l.length + 4 + l.fold(0, (a, x) => a + (x.$4.length > 4 ? x.$4.length + (x.$4.length & 1) : 0));

  final off0 = 8;
  final offExif = off0 + ifdSize(ifd0);
  final offGps = offExif + (exifIfd.isEmpty ? 0 : ifdSize(exifIfd));
  final out = BytesBuilder();
  out.add([0x49, 0x49, 0x2A, 0x00, ..._le32(off0)]);

  void writeIfd(List<(int, int, int, List<int>)> l, int start) {
    final sorted = [...l]..sort((a, b) => a.$1.compareTo(b.$1));
    var extra = start + 2 + 12 * sorted.length + 4;
    final tail = BytesBuilder();
    out.add(_le16(sorted.length));
    for (final (tag, typ, cnt, data) in sorted) {
      out.add([..._le16(tag), ..._le16(typ), ..._le32(cnt)]);
      if (tag == 0x8769) {
        out.add(_le32(offExif));
      } else if (tag == 0x8825) {
        out.add(_le32(offGps));
      } else if (data.length <= 4) {
        out.add([...data, ...List.filled(4 - data.length, 0)]);
      } else {
        out.add(_le32(extra));
        tail.add(data);
        if (data.length & 1 == 1) tail.addByte(0);
        extra += data.length + (data.length & 1);
      }
    }
    out.add(_le32(0));
    out.add(tail.takeBytes());
  }

  writeIfd(ifd0, off0);
  if (exifIfd.isNotEmpty) writeIfd(exifIfd, offExif);
  if (gpsIfd.isNotEmpty) writeIfd(gpsIfd, offGps);
  final tiff = out.takeBytes();
  final len = tiff.length + 8;
  return Uint8List.fromList([0xFF, 0xE1, (len >> 8) & 0xFF, len & 0xFF, 0x45, 0x78, 0x69, 0x66, 0, 0, ...tiff]);
}

String _ascii(String s) => String.fromCharCodes(s.runes.where((c) => c >= 32 && c < 127)).trim();
List<int> _le16(int v) => [v & 0xFF, (v >> 8) & 0xFF];
List<int> _le32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
