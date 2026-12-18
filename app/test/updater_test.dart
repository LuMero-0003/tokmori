import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:tokmori/desktop/updater.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  test('dev build paths are refused', () {
    expect(
      isDevBuildPath(r'C:\x\app\build\windows\x64\runner\Debug\tokmori.exe'),
      isTrue,
    );
    expect(isDevBuildPath(r'C:\Apps\Tokenmori\tokmori.exe'), isFalse);
  });

  test('update script waits, copies, restarts', () {
    final s = buildUpdateScript(
      pid: 42,
      stagingDir: r'C:\t\staging',
      installDir: r'C:\Apps\Tokenmori',
      exePath: r'C:\Apps\Tokenmori\tokmori.exe',
    );
    expect(s, contains('PID eq 42'));
    expect(s, contains(r'robocopy "C:\t\staging" "C:\Apps\Tokenmori" /E'));
    expect(s, contains(r'start "" "C:\Apps\Tokenmori\tokmori.exe"'));
    expect(s, contains('del "%~f0"'));
  });

  group('install', () {
    late Directory tmp;
    late String exe;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('tokmori_upd_test');
      final install = Directory(p.join(tmp.path, 'install'))..createSync();
      exe = p.join(install.path, 'tokmori.exe');
      File(exe).writeAsStringSync('old');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    List<int> zipWith(String exeContent) {
      final a = Archive()
        ..addFile(ArchiveFile.bytes('tokmori.exe', utf8.encode(exeContent)))
        ..addFile(ArchiveFile.bytes('data/app.so', [1, 2, 3]));
      return ZipEncoder().encodeBytes(a);
    }

    ReleaseInfo release() => ReleaseInfo(
      version: '9.9.9',
      notes: '',
      assets: [
        ReleaseAsset(
          name: 'tokenmori-9.9.9-windows-x64.zip',
          url: Uri.parse('https://x/zip'),
          size: 0,
        ),
        ReleaseAsset(
          name: 'SHA256SUMS.txt',
          url: Uri.parse('https://x/sums'),
          size: 0,
        ),
      ],
    );

    Updater updater(List<int> zip, String digest, List<String> launched) =>
        Updater(
          client: MockClient((req) async {
            if (req.url.path == '/zip') return http.Response.bytes(zip, 200);
            return http.Response(
              '$digest  tokenmori-9.9.9-windows-x64.zip\n',
              200,
            );
          }),
          currentVersion: '0.1.0',
          exePath: exe,
          tempDir: tmp.path,
          pid: 1234,
          launch: (path) async => launched.add(path),
        );

    test('verified zip is staged and the script launched', () async {
      final zip = zipWith('new');
      final launched = <String>[];
      await updater(
        zip,
        sha256.convert(zip).toString(),
        launched,
      ).install(release());
      expect(launched, hasLength(1));
      final script = File(launched.single).readAsStringSync();
      expect(script, contains('PID eq 1234'));
      final staged = File(
        p.join(tmp.path, 'tokmori-update', 'staging-9.9.9', 'tokmori.exe'),
      );
      expect(staged.readAsStringSync(), 'new');
      expect(File(exe).readAsStringSync(), 'old');
    });

    test('checksum mismatch aborts without staging', () async {
      final launched = <String>[];
      await expectLater(
        updater(zipWith('new'), 'ab' * 32, launched).install(release()),
        throwsA(isA<UpdateException>()),
      );
      expect(launched, isEmpty);
      expect(
        Directory(p.join(tmp.path, 'tokmori-update', 'staging-9.9.9'))
            .existsSync(),
        isFalse,
      );
    });
  });
}
