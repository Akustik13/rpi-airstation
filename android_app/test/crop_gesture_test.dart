import 'dart:typed_data';

import 'package:airstation_app/ui/frame_preview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  testWidgets('один палець рухає кадр навіть усередині ListView', (t) async {
    final png = Uint8List.fromList(img.encodePng(img.Image(width: 400, height: 300))); // 4:3 — є місце по вертикалі
    var crop = const Crop();
    await t.pumpWidget(MaterialApp(
      home: StatefulBuilder(
        builder: (ctx, set) => Scaffold(
          body: ListView(children: [
            SizedBox(
              width: 320,
              child: CropBox(bytes: png, rot: 0, crop: crop, onChange: (c) => set(() => crop = c)),
            ),
            const SizedBox(height: 2000),
          ]),
        ),
      ),
    ));
    await t.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    final at = t.getCenter(find.byType(CropBox));
    final g = await t.startGesture(at);
    for (var i = 0; i < 10; i++) {
      await g.moveBy(const Offset(0, -8));
      await t.pump();
    }
    await g.up();
    await t.pump();
    expect(crop.cy, greaterThan(0.5)); // тягнули вгору — кадр пішов нижче
  });
}
