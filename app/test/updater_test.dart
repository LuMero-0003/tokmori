import 'dart:async';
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

const version = '9.9.9';
const assetBase = 'https://github.com/LuMero-0003/tokmori/releases/download/v';

List<int> zipOf(Map<String, String> files) {
  final a = Archive();
  for (final e in files.entries) {
    a.addFile(ArchiveFile.bytes(e.key, utf8.encode(e.value)));
  }
  return ZipEncoder().encodeBytes(a);
}

ReleaseInfo releaseFor(List<int> zip, {String v = version}) => ReleaseInfo(
  version: v,
  notes: '',
  assets: [
    ReleaseAsset(
      name: windowsZipName(v),
      url: Uri.parse('$assetBase$v/${windowsZipName(v)}'),
      size: zip.length,
    ),
    ReleaseAsset(
      name: 'SHA256SUMS.txt',
      url: Uri.parse('$assetBase$v/SHA256SUMS.txt'),
      size: 200,
    ),
  ],
);

/// Serves [zip] and a SHA256SUMS line with [digest] (default: the real one),
/// the zip through a redirect like GitHub does.
MockClient serving(List<int> zip, {String? digest, String v = version}) {
  final sums = utf8.encode(
    '${digest ?? sha256.convert(zip)}  ${windowsZipName(v)}\n',
  );
  return MockClient((req) async {
    if (req.url.host == 'release-assets.githubusercontent.com') {
      return http.Response.bytes(zip, 200);
    }
    if (req.url.path.endsWith('.zip')) {
      return http.Response(
        '',
        302,
        headers: {
          'location': 'https://release-assets.githubusercontent.com/a/1',
        },
      );
    }
    return http.Response.bytes([
      ...sums,
      ...List.filled(200 - sums.length, 32),
    ], 200);
  });
}

/// A fake install whose path has spaces and Korean characters, like
/// `C:\Users\...\설치 폴더\토큰모리 앱\tokmori.exe`.
class FakeInstall {
  FakeInstall({String exeName = 'tokmori.exe'}) {
    root = Directory.systemTemp.createTempSync('tokmori 업데이트 테스트 ');
    tempDir = Directory(p.join(root.path, '임시 폴더'))..createSync();
    install = Directory(p.join(root.path, '설치 폴더', '토큰모리 앱'))
      ..createSync(recursive: true);
    exe = p.join(install.path, exeName);
    File(exe).writeAsStringSync(oldExe);
    File(p.join(install.path, 'data', 'app.so'))
      ..createSync(recursive: true)
      ..writeAsStringSync('old so');
    startLog = p.join(root.path, 'started.txt');
  }

  /// The fake "exe" is a batch file (see the script tests) that records
  /// which version was started.
  static const oldExe = '@echo old>"%TM_STARTLOG%"\r\n';
  static const newExe = '@echo new>"%TM_STARTLOG%"\r\n';

  late final Directory root;
  late final Directory tempDir;
  late final Directory install;
  late final String exe;
  late final String startLog;

  InstallLayout get layout => InstallLayout(exe);

  List<FileSystemEntity> workDirs() => tempDir.listSync();

  void dispose() {
    for (var i = 0; i < 20; i++) {
      try {
        root.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        sleep(const Duration(milliseconds: 250));
      }
    }
  }
}

void main() {
  test('dev build paths are refused', () {
    expect(
      isDevBuildPath(r'C:\x\app\build\windows\x64\runner\Debug\tokmori.exe'),
      isTrue,
    );
    expect(isDevBuildPath(r'C:\Apps\Tokenmori\tokmori.exe'), isFalse);
  });

  test('the swap script is plain ASCII and takes no paths', () {
    expect(updateScript.codeUnits.every((c) => c < 128), isTrue);
    expect(updateScript, isNot(contains(':\\')));
    for (final v in [
      'TM_PID',
      'TM_INSTALL',
      'TM_NEW',
      'TM_OLD',
      'TM_EXE',
      'TM_FAILED',
      'TM_VERSION',
      'TM_WORK',
      'TM_TRIES',
    ]) {
      expect(updateScript, contains('%$v%'));
    }
  });

  test('the written script has CRLF line ends only', () {
    final text = updateScriptText();
    expect(text, isNot(contains('\r\r')));
    expect(RegExp(r'(?<!\r)\n').hasMatch(text), isFalse);
  });

  test('layout keeps every swap folder next to the install folder', () {
    final l = InstallLayout(r'C:\Apps\토큰 모리\tokmori.exe');
    expect(l.stagingDir, r'C:\Apps\토큰 모리.update-new');
    expect(l.backupDir, r'C:\Apps\토큰 모리.update-old');
    expect(l.failedMarker, r'C:\Apps\토큰 모리.update-failed');
  });

  test('deletes are limited to the owned folders', () {
    final t = Directory.systemTemp.createTempSync('tokmori_del');
    addTearDown(() => t.deleteSync(recursive: true));
    final other = Directory(p.join(t.path, 'other'))..createSync();
    expect(
      () => deleteOwnedDir(other.path, expected: p.join(t.path, 'x')),
      throwsStateError,
    );
    expect(() => deleteWorkDir(other.path, tempRoot: t.path), throwsStateError);
    final nested = Directory(p.join(other.path, '${workDirPrefix}1'))
      ..createSync();
    expect(
      () => deleteWorkDir(nested.path, tempRoot: t.path),
      throwsStateError,
    );
    final work = Directory(p.join(t.path, '${workDirPrefix}2'))..createSync();
    deleteWorkDir(work.path, tempRoot: t.path);
    expect(work.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
  });

  group('prepare and apply', () {
    late FakeInstall fake;
    setUp(() => fake = FakeInstall());
    tearDown(() => fake.dispose());

    final newZip = zipOf({
      'tokmori.exe': 'new',
      'data/app.so': 'new so',
      'version.txt': version,
    });

    Updater updater(
      http.Client client, {
      List<(String, Map<String, String>)>? launched,
    }) => Updater(
      client: client,
      currentVersion: '0.1.0',
      exePath: fake.exe,
      tempDir: fake.tempDir.path,
      pid: 1234,
      launch: (script, env, cwd) async => launched?.add((script, env)),
    );

    test('verified download is staged and the script started', () async {
      final launched = <(String, Map<String, String>)>[];
      final u = updater(serving(newZip), launched: launched);
      final prepared = await u.prepare(releaseFor(newZip));
      expect(File(prepared.zipPath).existsSync(), isTrue);
      expect(p.basename(prepared.zipPath), 'payload.zip');
      expect(await u.apply(prepared), isTrue);

      final (script, env) = launched.single;
      expect(p.basename(script), 'apply.cmd');
      expect(env['TM_PID'], '1234');
      expect(env['TM_INSTALL'], fake.install.path);
      expect(env['TM_NEW'], fake.layout.stagingDir);
      expect(env['TM_VERSION'], version);
      final staged = fake.layout.stagingDir;
      expect(File(p.join(staged, 'tokmori.exe')).readAsStringSync(), 'new');
      expect(File(fake.exe).readAsStringSync(), FakeInstall.oldExe);
    });

    test('checksum mismatch: nothing staged, work folder removed', () async {
      final u = updater(serving(newZip, digest: 'ab' * 32));
      await expectLater(
        u.prepare(releaseFor(newZip)),
        throwsA(isA<UpdateException>()),
      );
      expect(fake.workDirs(), isEmpty);
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
    });

    test('a release larger than the cap is not downloaded', () async {
      var requests = 0;
      final u = updater(
        MockClient((_) async {
          requests++;
          return http.Response('', 200);
        }),
      );
      final r = releaseFor(newZip);
      final big = ReleaseInfo(
        version: version,
        notes: '',
        assets: [
          ReleaseAsset(
            name: r.assets.first.name,
            url: r.assets.first.url,
            size: maxZipBytes + 1,
          ),
          r.assets.last,
        ],
      );
      await expectLater(u.prepare(big), throwsA(isA<UpdateException>()));
      expect(requests, 0);
    });

    test('same or older version is refused', () async {
      final u = Updater(
        client: serving(newZip, v: '0.1.0'),
        currentVersion: '0.1.0',
        exePath: fake.exe,
        tempDir: fake.tempDir.path,
        launch: (_, _, _) async {},
      );
      await expectLater(
        u.prepare(releaseFor(newZip, v: '0.1.0')),
        throwsA(isA<UpdateException>()),
      );
    });

    test('payload version must match the release', () async {
      final wrong = zipOf({'tokmori.exe': 'new', 'version.txt': '0.0.9'});
      final launched = <(String, Map<String, String>)>[];
      final u = updater(serving(wrong), launched: launched);
      final prepared = await u.prepare(releaseFor(wrong));
      await expectLater(u.apply(prepared), throwsA(isA<UpdateException>()));
      expect(launched, isEmpty);
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
    });

    test('payload without the exe is refused', () async {
      final noExe = zipOf({'data/app.so': 'x', 'version.txt': version});
      final u = updater(serving(noExe));
      final prepared = await u.prepare(releaseFor(noExe));
      await expectLater(u.apply(prepared), throwsA(isA<UpdateException>()));
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
    });

    test('entries escaping the folder are refused', () async {
      final evil = zipOf({
        'tokmori.exe': 'new',
        'version.txt': version,
        '../escape.txt': 'x',
      });
      final u = updater(serving(evil));
      final prepared = await u.prepare(releaseFor(evil));
      await expectLater(u.apply(prepared), throwsA(isA<UpdateException>()));
      expect(
        File(p.join(fake.install.parent.path, 'escape.txt')).existsSync(),
        isFalse,
      );
    });

    test('a corrupt zip with the right checksum fails cleanly', () async {
      final junk = utf8.encode('PK not really a zip');
      final u = updater(serving(junk));
      final prepared = await u.prepare(releaseFor(junk));
      await expectLater(
        u
            .apply(prepared)
            .catchError((Object e) => throw UpdateException.from(e)),
        throwsA(isA<UpdateException>()),
      );
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
    });

    test('a payload changed after download is refused', () async {
      final u = updater(serving(newZip));
      final prepared = await u.prepare(releaseFor(newZip));
      File(prepared.zipPath).writeAsBytesSync(
        zipOf({'tokmori.exe': 'evil', 'version.txt': version}),
      );
      await expectLater(u.apply(prepared), throwsA(isA<UpdateException>()));
    });

    test('stillWanted=false: no script, staging removed', () async {
      final launched = <(String, Map<String, String>)>[];
      final u = updater(serving(newZip), launched: launched);
      final prepared = await u.prepare(releaseFor(newZip));
      expect(await u.apply(prepared, stillWanted: () => false), isFalse);
      expect(launched, isEmpty);
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
      expect(File(prepared.zipPath).existsSync(), isTrue);
      u.discard(prepared);
      expect(fake.workDirs(), isEmpty);
    });

    test('failure marker and backup are handled at the next start', () {
      final u = updater(serving(newZip));
      expect(u.takeFailedVersion(), isNull);
      File(fake.layout.failedMarker).writeAsStringSync('$version \r\n');
      expect(u.takeFailedVersion(), version);
      expect(File(fake.layout.failedMarker).existsSync(), isFalse);
      Directory(p.join(fake.layout.backupDir, 'data'))
          .createSync(recursive: true);
      u.removeBackup();
      expect(Directory(fake.layout.backupDir).existsSync(), isFalse);
    });

    test('UpdateException.from classifies errors in Korean', () {
      expect(
        UpdateException.from(const DownloadException(DownloadFailure.redirect))
            .message,
        contains('허용되지 않은 주소'),
      );
      expect(
        UpdateException.from(const FileSystemException('x')).message,
        contains('디스크'),
      );
      expect(
        UpdateException.from(const FormatException('x')).message,
        contains('손상'),
      );
    });
  });

  // Runs the real swap script with cmd.exe against a fake install whose
  // path has spaces and Korean characters. The "exe" is a batch file that
  // records which version got started.
  group('swap script on Windows', () {
    late FakeInstall fake;
    late Future<int> scriptExit;
    final scriptOutput = <int>[];
    final lockers = <Process>[];

    setUp(() => fake = FakeInstall(exeName: 'tokmori.cmd'));
    tearDown(() {
      for (final l in lockers) {
        l.kill();
      }
      lockers.clear();
      fake.dispose();
    });

    final newZip = zipOf({
      'tokmori.cmd': FakeInstall.newExe,
      'data/app.so': 'new so',
      'version.txt': version,
    });

    /// A process whose current directory is [dir]: Windows then refuses to
    /// rename [dir], like a file in use would.
    Future<void> lock(String dir) async {
      final l = await Process.start('ping', [
        '-n',
        '60',
        '127.0.0.1',
      ], workingDirectory: dir);
      unawaited(l.stdout.drain<void>());
      unawaited(l.stderr.drain<void>());
      lockers.add(l);
    }

    Future<String?> runSwap() async {
      // The app being replaced: exits after about two seconds.
      final app = await Process.start('ping', ['-n', '3', '127.0.0.1']);
      unawaited(app.stdout.drain<void>());
      final u = Updater(
        client: serving(newZip),
        currentVersion: '0.1.0',
        exePath: fake.exe,
        tempDir: fake.tempDir.path,
        pid: app.pid,
        renameTries: 2,
        launch: (script, env, cwd) async {
          // Decoys first on PATH, like Git's or MSYS's `find` and `ping`
          // for a user (or a test run from Git Bash): the script must
          // still use the Windows tools.
          final decoys = Directory(p.join(fake.root.path, 'decoys'))
            ..createSync();
          for (final tool in ['find', 'tasklist', 'ping']) {
            File(
              p.join(decoys.path, '$tool.bat'),
            ).writeAsStringSync('@exit /b 1\r\n');
          }
          final path = Platform.environment['PATH'] ?? '';
          final proc = await Process.start(
            'cmd.exe',
            ['/d', '/c', script],
            environment: {
              ...env,
              'TM_STARTLOG': fake.startLog,
              'PATH': '${decoys.path};$path',
            },
            workingDirectory: cwd,
          );
          proc.stdout.listen(scriptOutput.addAll);
          proc.stderr.listen(scriptOutput.addAll);
          scriptExit = proc.exitCode;
        },
      );
      final prepared = await u.prepare(releaseFor(newZip));
      expect(await u.apply(prepared), isTrue);
      final watch = Stopwatch()..start();
      await scriptExit.timeout(const Duration(seconds: 90));
      // The script must have waited for the app to exit.
      expect(watch.elapsed, greaterThan(const Duration(milliseconds: 1200)));
      final log = File(fake.startLog);
      for (var i = 0; i < 100 && !log.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      // The work folder (with the script itself) is gone.
      expect(
        fake.workDirs(),
        isEmpty,
        reason: const SystemEncoding().decode(scriptOutput),
      );
      return log.existsSync() ? log.readAsStringSync().trim() : null;
    }

    String installed(String rel) =>
        File(p.join(fake.install.path, rel)).readAsStringSync();

    test(
      'success: new version in place, backup kept, new exe started',
      () async {
        expect(await runSwap(), 'new');
        expect(installed('tokmori.cmd'), FakeInstall.newExe);
        expect(installed('data/app.so'), 'new so');
        expect(installed('version.txt'), version);
        expect(
          File(p.join(fake.layout.backupDir, 'data', 'app.so'))
              .readAsStringSync(),
          'old so',
        );
        expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
        expect(File(fake.layout.failedMarker).existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'install folder in use: untouched, marker written, old restarted',
      () async {
        await lock(fake.install.path);
        expect(await runSwap(), 'old');
        expect(installed('tokmori.cmd'), FakeInstall.oldExe);
        expect(installed('data/app.so'), 'old so');
        expect(
          File(fake.layout.failedMarker).readAsStringSync().trim(),
          version,
        );
        expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
        expect(Directory(fake.layout.backupDir).existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'new folder cannot move in: old folder restored, old restarted',
      () async {
        // Locks the staged folder once apply() has created it, before the
        // script runs (the app process takes about two seconds to exit).
        final staging = fake.layout.stagingDir;
        unawaited(() async {
          while (!File(p.join(staging, 'version.txt')).existsSync()) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          await lock(staging);
        }());
        expect(await runSwap(), 'old');
        expect(installed('tokmori.cmd'), FakeInstall.oldExe);
        expect(installed('data/app.so'), 'old so');
        expect(
          File(fake.layout.failedMarker).readAsStringSync().trim(),
          version,
        );
        expect(Directory(fake.layout.backupDir).existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }, skip: !Platform.isWindows);
}
