import 'dart:io';

import 'package:tokmori/shared/mori_manifest.dart';

/// The real app manifest, read from disk (tests run from `app/`).
MoriManifest loadMoriManifest() =>
    MoriManifest.parse(File('assets/mori/manifest.json').readAsStringSync());
