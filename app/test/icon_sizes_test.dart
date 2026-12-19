import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

/// The square sizes an .ico file holds (0 in the directory means 256).
List<int> icoSizes(String path) {
  final d = ByteData.sublistView(File(path).readAsBytesSync());
  final n = d.getUint16(4, Endian.little);
  return [for (var i = 0; i < n; i++) d.getUint8(6 + 16 * i)]
      .map((w) => w == 0 ? 256 : w)
      .toList();
}

void main() {
  // 100 % to 400 % for the small icons (tray, title bar, taskbar).
  const small = [16, 20, 24, 32, 40, 48, 64];
  test('the exe and installer icon has every size Windows asks for', () {
    expect(
      icoSizes('windows/runner/resources/app_icon.ico'),
      containsAll([...small, 256]),
    );
  });
  test('the tray icon has every scale up to 400 %', () {
    expect(icoSizes('assets/tray/app.ico'), containsAll(small));
  });
}
