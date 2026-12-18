// Generates placeholder pixel-art Mori sprites and tray icons so the app
// runs before the real art lands. Pure Dart, no packages.
//
//   dart run tool/make_placeholder_sprites.dart
//
// Writes assets/mori/<stage>_idle.png, assets/mori/<stage>_walk_<0..3>.png
// (256x256, a 32x32 drawing scaled x8 nearest-neighbour) and
// assets/tray/<stage>.ico (16/24/32/48 px PNG entries).
import 'dart:io';
import 'dart:typed_data';

const stages = ['calm', 'puffed', 'bursting', 'asleep'];

class Canvas32 {
  final int size;
  final Uint32List px; // 0xAARRGGBB
  Canvas32([this.size = 32]) : px = Uint32List(size * size);

  void set(int x, int y, int c) {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    px[y * size + x] = c;
  }

  void disc(double cx, double cy, double rx, double ry, int c) {
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        final dx = (x + 0.5 - cx) / rx;
        final dy = (y + 0.5 - cy) / ry;
        if (dx * dx + dy * dy <= 1) set(x, y, c);
      }
    }
  }

  /// Dark 1-px outline around every opaque pixel.
  void outline(int c) {
    final copy = Uint32List.fromList(px);
    bool opaque(int x, int y) =>
        x >= 0 && y >= 0 && x < size && y < size && copy[y * size + x] != 0;
    for (var y = 0; y < size; y++) {
      for (var x = 0; x < size; x++) {
        if (opaque(x, y)) continue;
        if (opaque(x - 1, y) ||
            opaque(x + 1, y) ||
            opaque(x, y - 1) ||
            opaque(x, y + 1)) {
          set(x, y, c);
        }
      }
    }
  }

  Canvas32 scaled(int target) {
    final out = Canvas32(target);
    for (var y = 0; y < target; y++) {
      for (var x = 0; x < target; x++) {
        out.px[y * target + x] =
            px[(y * size ~/ target) * size + (x * size ~/ target)];
      }
    }
    return out;
  }
}

const orange = 0xFFF2994A;
const cream = 0xFFFFE9C9;
const pink = 0xFFF7A1A1;
const ink = 0xFF4A3728;
const sweat = 0xFF6EC1F0;

Canvas32 drawMori(String stage, {int frame = -1, bool faceOnly = false}) {
  final c = Canvas32();
  final walking = frame >= 0;
  final bob = walking && frame.isOdd ? 1.0 : 0.0;
  final puff = switch (stage) {
    'puffed' => 1.5,
    'bursting' => 2.5,
    _ => 0.0,
  };
  final cy = (faceOnly ? 17.0 : 19.0) + bob;
  final rx = (faceOnly ? 13.0 : 11.0) + puff;
  final ry = (faceOnly ? 12.0 : 10.0) + puff * 0.6;
  // Ears.
  c.disc(16 - rx * 0.6, cy - ry * 0.85, 3, 3, orange);
  c.disc(16 + rx * 0.6, cy - ry * 0.85, 3, 3, orange);
  c.disc(16 - rx * 0.6, cy - ry * 0.85, 1.5, 1.5, pink);
  c.disc(16 + rx * 0.6, cy - ry * 0.85, 1.5, 1.5, pink);
  // Body and belly.
  c.disc(16, cy, rx, ry, orange);
  c.disc(16, cy + ry * 0.3, rx * 0.65, ry * 0.6, cream);
  // Feet alternate while walking.
  if (!faceOnly) {
    final f = walking ? frame % 4 : 0;
    final lx =
        11 +
        (f == 1
            ? -1
            : f == 3
            ? 1
            : 0);
    final rxp =
        21 +
        (f == 1
            ? 1
            : f == 3
            ? -1
            : 0);
    c.disc(lx.toDouble(), cy + ry, 2, 1.2, ink);
    c.disc(rxp.toDouble(), cy + ry, 2, 1.2, ink);
  }
  // Eyes: closed lines when asleep.
  final ey = (cy - ry * 0.25).round();
  if (stage == 'asleep') {
    for (final ex in [12, 13, 19, 20]) {
      c.set(ex, ey, ink);
    }
  } else {
    c.set(12, ey, ink);
    c.set(12, ey - 1, ink);
    c.set(20, ey, ink);
    c.set(20, ey - 1, ink);
  }
  // Cheeks.
  c.disc(10, ey + 3.0, 1.6, 1.2, pink);
  c.disc(22, ey + 3.0, 1.6, 1.2, pink);
  // Mouth.
  c.set(16, ey + 2, ink);
  c.outline(ink);
  if (stage == 'bursting') {
    c.disc(27, 6, 1.5, 2.2, sweat);
  }
  if (stage == 'asleep' && !faceOnly) {
    for (final p in [
      (25, 4),
      (26, 4),
      (27, 4),
      (26, 5),
      (25, 6),
      (26, 6),
      (27, 6),
    ]) {
      c.set(p.$1, p.$2, ink);
    }
  }
  return c;
}

// --- PNG / ICO encoding ---------------------------------------------------

final _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >> 8);
  }
  return c ^ 0xFFFFFFFF;
}

List<int> _chunk(String type, List<int> data) {
  final out = BytesBuilder();
  final len = ByteData(4)..setUint32(0, data.length);
  out.add(len.buffer.asUint8List());
  final td = [...type.codeUnits, ...data];
  out.add(td);
  final crc = ByteData(4)..setUint32(0, _crc(td));
  out.add(crc.buffer.asUint8List());
  return out.takeBytes();
}

Uint8List encodePng(Canvas32 c) {
  final raw = BytesBuilder();
  for (var y = 0; y < c.size; y++) {
    raw.addByte(0);
    for (var x = 0; x < c.size; x++) {
      final p = c.px[y * c.size + x];
      raw.add([(p >> 16) & 0xFF, (p >> 8) & 0xFF, p & 0xFF, (p >> 24) & 0xFF]);
    }
  }
  final ihdr = ByteData(13)
    ..setUint32(0, c.size)
    ..setUint32(4, c.size)
    ..setUint8(8, 8)
    ..setUint8(9, 6);
  final out = BytesBuilder()
    ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_chunk('IHDR', ihdr.buffer.asUint8List()))
    ..add(_chunk('IDAT', ZLibCodec().encode(raw.takeBytes())))
    ..add(_chunk('IEND', const []));
  return out.takeBytes();
}

Uint8List encodeIco(List<Canvas32> images) {
  final pngs = [for (final i in images) encodePng(i)];
  final header = ByteData(6 + 16 * pngs.length)
    ..setUint16(0, 0, Endian.little)
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, pngs.length, Endian.little);
  var offset = header.lengthInBytes;
  for (var i = 0; i < pngs.length; i++) {
    final e = 6 + 16 * i;
    final s = images[i].size;
    header
      ..setUint8(e, s >= 256 ? 0 : s)
      ..setUint8(e + 1, s >= 256 ? 0 : s)
      ..setUint16(e + 4, 1, Endian.little)
      ..setUint16(e + 6, 32, Endian.little)
      ..setUint32(e + 8, pngs[i].length, Endian.little)
      ..setUint32(e + 12, offset, Endian.little);
    offset += pngs[i].length;
  }
  final out = BytesBuilder()..add(header.buffer.asUint8List());
  for (final p in pngs) {
    out.add(p);
  }
  return out.takeBytes();
}

void main() {
  final mori = Directory('assets/mori')..createSync(recursive: true);
  final tray = Directory('assets/tray')..createSync(recursive: true);
  for (final s in stages) {
    File('${mori.path}/${s}_idle.png')
        .writeAsBytesSync(encodePng(drawMori(s).scaled(256)));
    for (var f = 0; f < 4; f++) {
      File('${mori.path}/${s}_walk_$f.png')
          .writeAsBytesSync(encodePng(drawMori(s, frame: f).scaled(256)));
    }
    final face = drawMori(s, faceOnly: true);
    File('${tray.path}/$s.ico').writeAsBytesSync(
      encodeIco([
        for (final px in [16, 24, 32, 48]) face.scaled(px),
      ]),
    );
  }
  stdout.writeln('placeholder sprites written');
}
