import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// One image of an .ico file: the size its directory entry claims and
/// the image bytes (PNG or a DIB).
typedef IcoEntry = ({int width, int height, Uint8List bytes});

List<IcoEntry> icoEntries(String path) {
  final bytes = File(path).readAsBytesSync();
  final d = ByteData.sublistView(bytes);
  expect(d.getUint16(2, Endian.little), 1, reason: '$path: not an icon');
  final n = d.getUint16(4, Endian.little);
  int px(int b) => b == 0 ? 256 : b;
  return [
    for (var i = 0; i < n; i++)
      (
        width: px(d.getUint8(6 + 16 * i)),
        height: px(d.getUint8(7 + 16 * i)),
        bytes: Uint8List.sublistView(
          bytes,
          d.getUint32(6 + 16 * i + 12, Endian.little),
          d.getUint32(6 + 16 * i + 12, Endian.little) +
              d.getUint32(6 + 16 * i + 8, Endian.little),
        ),
      ),
  ];
}

bool isPng(Uint8List b) =>
    b.length > 24 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E;

/// The width and height an entry's image really has: from the PNG
/// header, or from a DIB's header (its height counts the AND mask too).
(int, int) imageSize(Uint8List b) {
  final d = ByteData.sublistView(b);
  if (isPng(b)) return (d.getUint32(16), d.getUint32(20));
  return (
    d.getInt32(4, Endian.little),
    d.getInt32(8, Endian.little).abs() ~/ 2,
  );
}

Future<void> expectIcon(String path, List<int> sizes) async {
  final entries = icoEntries(path);
  expect([for (final e in entries) e.width], containsAll(sizes));
  for (final e in entries) {
    final what = '$path ${e.width}x${e.height}';
    expect(e.height, e.width, reason: '$what: not square');
    expect(imageSize(e.bytes), (e.width, e.height), reason: what);
    if (isPng(e.bytes)) {
      final codec = await ui.instantiateImageCodec(e.bytes);
      final frame = await codec.getNextFrame();
      expect(
        (frame.image.width, frame.image.height),
        (e.width, e.height),
        reason: '$what: decodes to another size',
      );
      frame.image.dispose();
      codec.dispose();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 100 % to 400 % for the small icons (tray, title bar, taskbar).
  const small = [16, 20, 24, 32, 40, 48, 64];
  test('the exe and installer icon has every size Windows asks for, each '
      'image the size its entry says', () async {
    await expectIcon('windows/runner/resources/app_icon.ico', [...small, 256]);
  });
  test('the tray icon has every scale up to 400 %, each image the size '
      'its entry says', () async {
    await expectIcon('assets/tray/app.ico', small);
  });
}
