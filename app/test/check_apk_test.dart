// tool/check_apk.ps1, which release_android.ps1 runs: the key, the permissions
// and no Google services in the phone app. Against small made-up APKs.
@TestOn('windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_tree.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('check_apk'));
  tearDown(() => deleteTempTree(dir));

  const permissions = [
    'android.permission.INTERNET',
    'android.permission.CAMERA',
    'android.permission.REQUEST_INSTALL_PACKAGES',
    'android.permission.FOREGROUND_SERVICE',
    'android.permission.WAKE_LOCK',
    'android.permission.ACCESS_NETWORK_STATE',
    'android.permission.RECEIVE_BOOT_COMPLETED',
    'io.github.lumero.tokmori.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION',
  ];
  const signer =
      'a4e9690cdaa9e28f9c6e10d0a5c85b21e95f8fd0778512db93b9b003e9b1bc61';
  const certificate = 'Signer #1 certificate SHA-256 digest: $signer';

  /// The code as R8 leaves it: with the id of its mapping.
  List<int> dex(String id, [String code = '']) =>
      ascii.encode('dex\n035 ~~R8{"backend":"dex","pg-map-id":"$id"} $code');

  /// An APK that passes, except for what is given. [files]: null takes one
  /// out.
  Future<ProcessResult> check({
    Map<String, List<int>?> files = const {},
    String code = 'Lcom/google/zxing/qrcode/QRCodeReader;',
    String mapping = '',
    String Function(String mapping)? damage,
    List<String> badging = const [],
    List<String> asks = permissions,
    List<String> signature = const [certificate],
  }) {
    final body = 'androidx.a.B -> a.b:\n$mapping';
    final id = '${sha256.convert(utf8.encode(body))}';
    final map =
        '# compiler: R8\n# pg_map_id: $id\n'
        '# pg_map_hash: SHA-256 $id\n$body';
    final zip = Archive();
    <String, List<int>?>{
      'AndroidManifest.xml': _utf16(
        'androidx.work.impl.WorkManagerInitializer',
      ),
      'classes.dex': dex(id, code),
      'lib/arm64-v8a/libflutter.so': [0, 1, 2],
      ...files,
    }.forEach((name, bytes) {
      if (bytes != null) zip.addFile(ArchiveFile.bytes(name, bytes));
    });
    String file(String name, List<int> bytes) =>
        (File(p.join(dir.path, name))..writeAsBytesSync(bytes)).path;
    return Process.run('powershell.exe', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      p.absolute('..', 'tool', 'check_apk.ps1'),
      '-Apk',
      file('a.apk', ZipEncoder().encode(zip)),
      '-Mapping',
      file('mapping.txt', utf8.encode(damage?.call(map) ?? map)),
      '-Badging',
      file(
        'badging.txt',
        utf8.encode(
          [
            "package: name='io.github.lumero.tokmori'",
            for (final a in asks) "uses-permission: name='$a'",
            ...badging,
          ].join('\r\n'),
        ),
      ),
      '-Signature',
      file('signature.txt', utf8.encode(signature.join('\r\n'))),
    ]);
  }

  test('an APK as it should be passes', () async {
    final r = await check(
      // Members that only mention one are not in the APK.
      mapping: '    void a(com.google.firebase.X) -> a\n',
    );
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });

  final bad = <String, (String, Future<ProcessResult> Function())>{
    'a service in the manifest': (
      'Google services',
      () => check(
        files: {
          'AndroidManifest.xml': _utf16(
            'com.google.mlkit.common.internal.MlKitComponentDiscoveryService',
          ),
        },
      ),
    ),
    'a class': (
      'Google services',
      () => check(code: 'Lcom/google/android/gms/common/Feature;'),
    ),
    'a class that R8 renamed': (
      'Google services',
      () => check(
        mapping:
            'com.google.android.datatransport.cct.CctBackendFactory -> c.d:\n',
      ),
    ),
    'Firebase': (
      'Google services',
      () => check(
        files: {
          'firebase-common.properties': ascii.encode('com.google.firebase'),
        },
      ),
    ),
    'a native library': (
      'Google services',
      () => check(
        files: {
          'lib/arm64-v8a/libbarhopper_v3.so': [0],
        },
      ),
    ),
    'no manifest': (
      'has no manifest',
      () => check(files: {'AndroidManifest.xml': null}),
    ),
    'an empty manifest': (
      'has no manifest',
      () => check(files: {'AndroidManifest.xml': []}),
    ),
    'no code': ('has no code', () => check(files: {'classes.dex': null})),
    'code that is none': (
      'is not code',
      () => check(files: {'classes.dex': ascii.encode('x')}),
    ),
    'code of another build than the mapping': (
      'from another build',
      () => check(files: {'classes.dex': dex('0' * 64)}),
    ),
    'more code, not of the mapping': (
      'from another build',
      () => check(files: {'classes2.dex': ascii.encode('dex\n035 x')}),
    ),
    'an empty mapping': ('has no id', () => check(damage: (_) => '')),
    'a mapping cut short': (
      'is not whole',
      () => check(
        mapping: 'a.B -> c.d:\n',
        damage: (m) => m.replaceFirst('a.B -> c.d:\n', ''),
      ),
    ),
    'one permission more': (
      'more permissions',
      () => check(asks: [...permissions, 'android.permission.READ_CONTACTS']),
    ),
    'no camera permission': (
      'lacks permissions',
      () => check(asks: [...permissions]..remove('android.permission.CAMERA')),
    ),
    'no permission at all': ('lacks permissions', () => check(asks: const [])),
    'permissions in another form': (
      'Unknown permission line',
      () => check(
        badging: ["uses-permission-sdk-23: name='android.permission.CAMERA'"],
      ),
    ),
    'another key': (
      'not signed with the release key',
      () => check(
        signature: ['Signer #1 certificate SHA-256 digest: ${'0' * 64}'],
      ),
    ),
    'no signature': ('found 0', () => check(signature: const [])),
    'a second signer': (
      'found 2',
      () => check(signature: const [certificate, certificate]),
    ),
    'a certificate that cannot be read': (
      'cannot be read',
      () => check(signature: ['Signer #1 certificate SHA-256 digest: ?']),
    ),
  };
  bad.forEach((what, run) {
    test('$what fails', () async {
      final r = await run.$2();
      expect(r.exitCode, isNot(0));
      // PowerShell breaks the lines of an error where it likes.
      String joined(String s) => s.replaceAll(RegExp(r'\s'), '');
      expect(joined('${r.stderr}'), contains(joined(run.$1)));
    });
  });

  test('a file that is not there fails', () async {
    await check();
    for (final name in [
      'a.apk',
      'mapping.txt',
      'badging.txt',
      'signature.txt',
    ]) {
      final args = {
        '-Apk': 'a.apk',
        '-Mapping': 'mapping.txt',
        '-Badging': 'badging.txt',
        '-Signature': 'signature.txt',
      }.map((k, v) => MapEntry(k, p.join(dir.path, v == name ? 'none' : v)));
      final r = await Process.run('powershell.exe', [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        p.absolute('..', 'tool', 'check_apk.ps1'),
        for (final a in args.entries) ...[a.key, a.value],
      ]);
      expect(r.exitCode, isNot(0), reason: name);
    }
  });
}

List<int> _utf16(String s) => [
  for (final c in s.codeUnits) ...[c & 0xff, c >> 8],
];
