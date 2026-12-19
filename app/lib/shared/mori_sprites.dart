import 'package:flutter/widgets.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'mori_manifest.dart';

/// Mori's pixel-art sprites in `assets/mori/` (256x256 PNGs, a 32x32
/// drawing scaled x8) and their manifest.
abstract final class MoriSprites {
  static const dir = 'assets/mori/';
  static const manifestPath = '${dir}manifest.json';

  static String path(String file) => '$dir$file';

  /// A sprite decoded at its art size ([frameSize] square; the files are
  /// stored 8x larger): drawn nearest-neighbour at whole multiples, it
  /// looks the same and takes 1/64 of the memory.
  static ImageProvider image(String file, int frameSize) =>
      ResizeImage(AssetImage(path(file)), width: frameSize, height: frameSize);

  /// Still sprite for headers and icons.
  static String idle(MoriStage s) => path(
    s == MoriStage.asleep ? 'asleep_sleep_0.png' : '${s.name}_idle_0.png',
  );

  static MoriManifest? _manifest;
  static Future<MoriManifest?>? _loading;

  /// The manifest once [load] finished, else null.
  static MoriManifest? get manifest => _manifest;

  /// Reads and parses the manifest once; later calls share the result.
  /// Resolves to null (and reports the error) when it cannot be read.
  static Future<MoriManifest?> load(AssetBundle bundle) =>
      _loading ??= _read(bundle);

  static Future<MoriManifest?> _read(AssetBundle bundle) async {
    try {
      return _manifest = MoriManifest.parse(
        await bundle.loadString(manifestPath, cache: false),
      );
    } on Object catch (e, st) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: e,
          stack: st,
          library: 'tokmori',
          context: ErrorDescription('loading $manifestPath'),
        ),
      );
      return null;
    }
  }
}
