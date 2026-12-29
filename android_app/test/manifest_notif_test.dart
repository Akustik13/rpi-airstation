import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  // Плагін сам приймач не додає; без нього Android мовчки ігнорує кнопки в сповіщеннях.
  test('маніфест: приймач кнопок у сповіщеннях оголошено', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final app = m.substring(m.indexOf('<application'), m.indexOf('</application>'));
    expect(app, contains('com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver'));
  });

  // Інакше Flutter на кожен тап з адресою airstation://… (віджет, сповіщення служби) кладе зверху другу Головну.
  test('маніфест: адреси розбирає сам додаток, не Flutter', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(m, contains('android:name="flutter_deeplinking_enabled" android:value="false"'));
  });
}
