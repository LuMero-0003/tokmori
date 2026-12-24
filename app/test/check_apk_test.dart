// tool/check_apk.ps1, which release_android.ps1 runs: no Google services in
// the phone app. Against small made-up APKs.
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_tree.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('check_apk'));
  tearDown(() => deleteTempTree(dir));

  Future<ProcessResult> check({
    Map<String, List<int>> files = const {},
    String mapping = '',
  }) {
    final zip = Archive();
    final all = {
      'AndroidManifest.xml': _utf16(
        'androidx.work.impl.WorkManagerInitializer',
      ),
      'classes.dex': ascii.encode('Lcom/google/zxing/qrcode/QRCodeReader;'),
      'lib/arm64-v8a/libflutter.so': [0, 1, 2],
      ...files,
    };
    all.forEach((name, bytes) => zip.addFile(ArchiveFile.bytes(name, bytes)));
    final apk = File(p.join(dir.path, 'a.apk'))
      ..writeAsBytesSync(ZipEncoder().encode(zip));
    final map = File(p.join(dir.path, 'mapping.txt'))
      ..writeAsStringSync('# compiler: R8\nandroidx.a.B -> a.b:\n$mapping');
    return Process.run('powershell.exe', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      p.absolute('..', 'tool', 'check_apk.ps1'),
      '-Apk',
      apk.path,
      '-Mapping',
      map.path,
    ]);
  }

  test('an APK without them passes', () async {
    final r = await check(
      // Members that only mention one are not in the APK.
      mapping: '    void a(com.google.firebase.X) -> a\n',
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });

  final bad = <String, Future<ProcessResult> Function()>{
    'a service in the manifest': () => check(
      files: {
        'AndroidManifest.xml': _utf16(
          'com.google.mlkit.common.internal.MlKitComponentDiscoveryService',
        ),
      },
    ),
    'a class': () => check(
      files: {
        'classes2.dex': ascii.encode(
          'x Lcom/google/android/gms/common/Feature;',
        ),
      },
    ),
    'a class that R8 renamed': () => check(
      mapping:
          'com.google.android.datatransport.cct.CctBackendFactory -> c.d:\n',
    ),
    'Firebase': () => check(
      files: {
        'firebase-common.properties': ascii.encode('com.google.firebase'),
      },
    ),
    'a native library': () => check(
      files: {
        'lib/arm64-v8a/libbarhopper_v3.so': [0],
      },
    ),
  };
  bad.forEach((what, run) {
    test('$what fails', () async {
      final r = await run();
      expect(r.exitCode, isNot(0));
      expect('${r.stderr}', contains('Google services'));
    });
  });
}

List<int> _utf16(String s) => [
  for (final c in s.codeUnits) ...[c & 0xff, c >> 8],
];
