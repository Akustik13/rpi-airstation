import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import '../station.dart';
import '../ui/send_photos_page.dart';

/// Фото, якими «поділилися» з галереї (Android: Поділитися → AirStation).
class ShareIn {
  static StreamSubscription? _sub;

  static void init(GlobalKey<NavigatorState> nav, Station st) {
    if (kIsWeb) return;
    void handle(List<SharedMediaFile> list) {
      final files = [
        for (final f in list)
          if (f.type == SharedMediaType.image || (f.mimeType ?? '').startsWith('image/')) XFile(f.path),
      ];
      if (files.isEmpty) return;
      ReceiveSharingIntent.instance.reset();
      nav.currentState?.push(MaterialPageRoute(builder: (_) => SendPhotosPage(station: st, files: files)));
    }

    try {
      _sub = ReceiveSharingIntent.instance.getMediaStream().listen(handle, onError: (_) {});
      ReceiveSharingIntent.instance.getInitialMedia().then((l) {
        // дати MaterialApp побудуватися
        WidgetsBinding.instance.addPostFrameCallback((_) => handle(l));
      }).catchError((_) {});
    } catch (_) {/* платформа без share-intent */}
  }

  static void dispose() => _sub?.cancel();
}
