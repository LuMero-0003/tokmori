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
import 'package:tokmori/shared/update_files.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/temp_tree.dart';

const version = '9.9.9';
const assetBase = 'https://github.com/LuMero-0003/tokmori/releases/download/v';

List<int> zipOf(Map<String, String> files) =>
    zipBytesOf({for (final e in files.entries) e.key: utf8.encode(e.value)});

List<int> zipBytesOf(Map<String, List<int>> files) {
  final a = Archive();
  for (final e in files.entries) {
    a.addFile(ArchiveFile.bytes(e.key, e.value));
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
/// `C:\Users\...\설치 폴더\토큰모리 앱\tokmori.exe`. With [exeBytes] (the
/// compiled fake app, see `support/fake_app.dart`) the exe really runs.
class FakeInstall {
  FakeInstall({
    List<int>? exeBytes,
    String rootName = 'tokmori 업데이트 테스트 ',
    String tempName = '임시 폴더',
  }) {
    root = Directory.systemTemp.createTempSync(rootName);
    tempDir = Directory(p.join(root.path, tempName))..createSync();
    install = Directory(p.join(root.path, '설치 폴더', '토큰모리 앱'))
      ..createSync(recursive: true);
    exe = p.join(install.path, 'tokmori.exe');
    if (exeBytes == null) {
      File(exe).writeAsStringSync(oldExe);
    } else {
      File(exe).writeAsBytesSync(exeBytes);
    }
    File(p.join(install.path, 'cnativeapi.dll')).writeAsStringSync('old');
    File(p.join(install.path, 'data', 'app.so'))
      ..createSync(recursive: true)
      ..writeAsStringSync('old so');
    startLog = p.join(install.parent.path, 'started.txt');
  }

  static const oldExe = 'old exe';

  late final Directory root;
  late final Directory tempDir;
  late final Directory install;
  late final String exe;
  late final String startLog;

  InstallLayout get layout => InstallLayout(exe);

  List<FileSystemEntity> workDirs() => tempDir.listSync();

  void dispose() {
    // A fake app the script started may still run for a few seconds.
    for (var i = 0; i < 40; i++) {
      try {
        root.deleteSync(recursive: true);
        return;
      } on FileSystemException {
        sleep(const Duration(milliseconds: 250));
      }
    }
    // Still there: fail the test rather than leave it in the temp folder.
    root.deleteSync(recursive: true);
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
    // No PowerShell (policies block it), and tasklist prints nothing
    // without a console: the wait is the exe's write lock.
    expect(updateScript.toLowerCase(), isNot(contains('powershell')));
    expect(updateScript.toLowerCase(), isNot(contains('tasklist')));
    expect(updateScript.toLowerCase(), isNot(contains('find.exe')));
    expect(updateScript, contains(afterUpdateArg));
    for (final v in [
      'TM_WAIT',
      'TM_OK',
      'TM_LOCK',
      'TM_INSTALL',
      'TM_NEW',
      'TM_OLD',
      'TM_EXE',
      'TM_FAILED',
      'TM_VERSION',
      'TM_WORK',
      'TM_TRIES',
      'TM_RESUME',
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
    expect(l.okMarker, r'C:\Apps\토큰 모리.update-ok');
    expect(l.lockFile, r'C:\Apps\토큰 모리.update-lock');
  });

  test('the launcher hands cmd only the script name', () async {
    await expectLater(
      launchUpdateScript(r'C:\a\apply.cmd', const {}, r'C:\b'),
      throwsArgumentError,
    );
  });

  test('installer file names', () {
    for (final n in ['unins000.exe', 'UNINS001.DAT', 'unins.msg']) {
      expect(isInstallerFileName(n), isTrue, reason: n);
    }
    for (final n in ['unins.exe.bak', 'xunins000.exe', 'unins000.exe.tmp']) {
      expect(isInstallerFileName(n), isFalse, reason: n);
    }
  });

  test('carryOverInstallerFiles keeps payload files and skips others', () {
    // No .exe is written here: an antivirus scanner holds a fresh .exe in
    // the temp folder open for a moment, which made this test flaky (the
    // name filter is tested above without files).
    final root = Directory.systemTemp.createTempSync('tokmori carry ');
    addTearDown(() => deleteTempTree(root));
    final from = Directory(p.join(root.path, 'old'))..createSync();
    final to = Directory(p.join(root.path, 'new'))..createSync();
    File(p.join(from.path, 'unins000.msg')).writeAsStringSync('old');
    File(p.join(from.path, 'unins000.dat')).writeAsStringSync('old dat');
    File(p.join(from.path, 'unins.dat.bak')).writeAsStringSync('x');
    File(p.join(from.path, 'xunins000.dat')).writeAsStringSync('x');
    File(p.join(to.path, 'unins000.msg')).writeAsStringSync('payload');
    expect(carryOverInstallerFiles(from.path, to.path), ['unins000.dat']);
    expect(File(p.join(to.path, 'unins000.msg')).readAsStringSync(), 'payload');
    expect(to.listSync().map((e) => p.basename(e.path)).toSet(), {
      'unins000.msg',
      'unins000.dat',
    });
    expect(
      carryOverInstallerFiles(p.join(root.path, 'none'), to.path),
      isEmpty,
    );
  });

  test('the installer knows exactly the payload names the updater does', () {
    final iss = File(p.join('..', 'installer', 'tokenmori.iss'))
        .readAsStringSync();
    Set<String> define(String name) =>
        RegExp('#define $name "([^"]*)"')
            .firstMatch(iss)!
            .group(1)!
            .split('|')
            .toSet();
    expect(define('PayloadFiles'), payloadFileNames);
    expect(define('PayloadData'), payloadDataNames);
    // An upgrade removes every old payload name it will not reinstall
    // (the exe is replaced anyway).
    final installDelete = iss.split('[InstallDelete]')[1].split('[Files]')[0];
    for (final n in payloadFileNames.difference({'tokmori.exe'})) {
      expect(installDelete, contains('Name: "{app}\\$n"'), reason: n);
    }
    for (final n in payloadDataNames) {
      expect(installDelete, contains('Name: "{app}\\data\\$n"'), reason: n);
    }
  });

  test('drive roots, the profile and its shell folders are shared', () {
    const env = {
      'USERPROFILE': r'C:\Users\a',
      'OneDrive': r'C:\Users\a\OneDrive',
    };
    for (final dir in [
      r'C:\',
      r'D:\',
      r'C:\Users\a',
      r'c:\users\a\Downloads\',
      r'C:\Users\a\Desktop',
      r'C:\Users\a\OneDrive\Desktop',
      r'C:\Users\a\OneDrive\Documents',
    ]) {
      expect(isSharedFolder(dir, env), isTrue, reason: dir);
    }
    for (final dir in [
      r'C:\Users\a\AppData\Local\Programs\Tokenmori',
      r'C:\Users\a\Downloads\tokenmori-0.1.3',
      r'D:\Apps\Tokenmori',
    ]) {
      expect(isSharedFolder(dir, env), isFalse, reason: dir);
    }
  });

  test('namedMutexExists is false for a name nobody holds', () {
    expect(namedMutexExists(r'Local\tokmori-test-no-such-mutex'), isFalse);
  });

  test('uninstallVersionStale: own entry of this folder only', () {
    const dir = r'C:\Users\a\AppData\Local\Programs\Tokenmori';
    const mine = (location: '$dir\\', version: '0.1.3');
    expect(
      uninstallVersionStale(
        mine,
        installDir: dir.toLowerCase(),
        version: '0.1.4',
      ),
      isTrue,
    );
    expect(
      uninstallVersionStale(mine, installDir: dir, version: '0.1.3'),
      isFalse,
    );
    expect(
      uninstallVersionStale(
        (location: r'D:\scratch\Tokenmori', version: '0.0.1'),
        installDir: dir,
        version: '0.1.4',
      ),
      isFalse,
    );
    expect(
      uninstallVersionStale(
        (location: '', version: '0.0.1'),
        installDir: dir,
        version: '0.1.4',
      ),
      isFalse,
    );
    expect(
      uninstallVersionStale(null, installDir: dir, version: '0.1.4'),
      isFalse,
    );
    // A folder whose name only starts like the install folder is another one.
    expect(
      uninstallVersionStale(
        (location: '${dir}2', version: '0.1.3'),
        installDir: dir,
        version: '0.1.4',
      ),
      isFalse,
    );
  });

  test('samePath', () {
    expect(samePath(r'C:\A\b\', 'c:/a/B'), isTrue);
    expect(samePath(r'C:\A\.\b\..\b', r'C:\a\b'), isTrue);
    expect(samePath(r'C:\A\b', r'C:\A\bc'), isFalse);
  });

  test('deletes are limited to the owned folders', () {
    final t = Directory.systemTemp.createTempSync('tokmori_del');
    addTearDown(() => deleteTempTree(t));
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
      int? scriptPid,
      bool Function(int)? isAlive,
      bool Function()? setupRunning,
    }) => Updater(
      client: client,
      currentVersion: '0.1.0',
      exePath: fake.exe,
      tempDir: fake.tempDir.path,
      pid: 1234,
      isAlive: isAlive,
      setupRunning: setupRunning ?? () => false,
      launch: (script, env, cwd) async {
        launched?.add((script, env));
        return scriptPid;
      },
    );

    test('the phone app in a release is never taken for the update', () async {
      const apk = 'tokenmori-$version-android.apk';
      http.Response release(List<String> names) => http.Response(
        jsonEncode({
          'tag_name': 'v$version',
          'assets': [
            for (final n in names)
              {
                'name': n,
                'browser_download_url': '$assetBase$version/$n',
                'size': 200,
              },
          ],
        }),
        200,
      );
      Future<ReleaseInfo?> check(List<String> names) =>
          updater(MockClient((_) async => release(names))).check();

      final r = await check([apk, windowsZipName(version), 'SHA256SUMS.txt']);
      expect(assetNamed(r!, windowsZipName(version))!.name, endsWith('.zip'));
      // The APK alone is no Windows release (yet).
      await expectLater(
        check([apk, 'SHA256SUMS.txt']),
        throwsA(
          isA<ReleaseCheckException>().having(
            (e) => e.kind,
            'kind',
            ReleaseCheckFailure.incomplete,
          ),
        ),
      );
      // Its line in the checksums changes nothing about the zip's.
      final sums = '${'a' * 64}  $apk\n${'b' * 64}  ${windowsZipName(version)}';
      expect(sha256For(sums, windowsZipName(version)), 'b' * 64);
    });

    test('verified download is staged and the script started', () async {
      final launched = <(String, Map<String, String>)>[];
      final u = updater(serving(newZip), launched: launched);
      final prepared = await u.prepare(releaseFor(newZip));
      expect(File(prepared.zipPath).existsSync(), isTrue);
      expect(p.basename(prepared.zipPath), 'payload.zip');
      expect(await u.apply(prepared), isTrue);

      final (script, env) = launched.single;
      expect(p.basename(script), 'apply.cmd');
      expect(env['TM_INSTALL'], fake.install.path);
      expect(env['TM_OK'], fake.layout.okMarker);
      expect(env['TM_LOCK'], fake.layout.lockFile);
      expect(env['TM_NEW'], fake.layout.stagingDir);
      expect(env['TM_VERSION'], version);
      final staged = fake.layout.stagingDir;
      expect(File(p.join(staged, 'tokmori.exe')).readAsStringSync(), 'new');
      expect(File(fake.exe).readAsStringSync(), FakeInstall.oldExe);
    });

    test('a folder holding only the app is allowed', () {
      File(p.join(fake.install.path, 'unins000.exe')).writeAsStringSync('u');
      File(p.join(fake.install.path, 'version.txt')).writeAsStringSync('0');
      File(p.join(fake.install.path, 'data', 'icudtl.dat'))
          .writeAsStringSync('');
      Directory(p.join(fake.install.path, 'data', 'flutter_assets', 'fonts'))
          .createSync(recursive: true);
      expect(foreignInstallEntries(fake.install.path), isEmpty);
      expect(updater(serving(newZip)).whyCannotInstall(), isNull);
    });

    test('a foreign file refuses the update and nothing is touched', () async {
      final mine = File(p.join(fake.install.path, '여행 사진.jpg'))
        ..writeAsStringSync('photo');
      final u = updater(serving(newZip));
      expect(u.whyCannotInstall(), notOwnFolderMessage);
      await expectLater(
        u.prepare(releaseFor(newZip)),
        throwsA(
          isA<UpdateException>().having(
            (e) => e.message,
            'message',
            notOwnFolderMessage,
          ),
        ),
      );
      expect(fake.workDirs(), isEmpty);
      expect(mine.readAsStringSync(), 'photo');
      expect(File(fake.exe).readAsStringSync(), FakeInstall.oldExe);
    });

    test('foreign entries inside data are found too', () {
      File(p.join(fake.install.path, 'data', 'notes.txt'))
          .writeAsStringSync('');
      Directory(p.join(fake.install.path, 'backup')).createSync();
      expect(foreignInstallEntries(fake.install.path)..sort(), [
        'backup',
        p.join('data', 'notes.txt'),
      ]);
    });

    test('a foreign file appearing after prepare refuses apply', () async {
      final launched = <(String, Map<String, String>)>[];
      final u = updater(serving(newZip), launched: launched);
      final prepared = await u.prepare(releaseFor(newZip));
      final mine = File(p.join(fake.install.path, 'report.docx'))
        ..writeAsStringSync('mine');
      await expectLater(u.apply(prepared), throwsA(isA<UpdateException>()));
      expect(launched, isEmpty);
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
      expect(mine.readAsStringSync(), 'mine');
      expect(File(fake.exe).readAsStringSync(), FakeInstall.oldExe);
    });

    test('while Setup runs nothing is swapped; the download is kept', () async {
      final launched = <(String, Map<String, String>)>[];
      var setup = true;
      final u = updater(
        serving(newZip),
        launched: launched,
        setupRunning: () => setup,
      );
      final prepared = await u.prepare(releaseFor(newZip));
      expect(await u.apply(prepared), isFalse);
      expect(launched, isEmpty);
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
      expect(File(prepared.zipPath).existsSync(), isTrue);
      setup = false;
      expect(await u.apply(prepared), isTrue);
      expect(launched, hasLength(1));
    });

    test('installer files are carried into the staged folder', () async {
      for (final n in ['unins000.exe', 'unins000.dat', 'UNINS001.MSG']) {
        File(p.join(fake.install.path, n)).writeAsStringSync('inno $n');
      }
      final u = updater(serving(newZip));
      expect(await u.apply(await u.prepare(releaseFor(newZip))), isTrue);
      final staged = fake.layout.stagingDir;
      final names = Directory(staged)
          .listSync()
          .map((e) => p.basename(e.path))
          .toSet();
      expect(names, {
        'tokmori.exe',
        'data',
        'version.txt',
        'unins000.exe',
        'unins000.dat',
        'UNINS001.MSG',
      });
      expect(
        File(p.join(staged, 'unins000.dat')).readAsStringSync(),
        'inno unins000.dat',
      );
      // Copied: the old folder stays whole for a rollback.
      expect(
        File(p.join(fake.install.path, 'unins000.exe')).existsSync(),
        isTrue,
      );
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
        launch: (_, _, _) async => null,
      );
      await expectLater(
        u.prepare(releaseFor(newZip, v: '0.1.0')),
        throwsA(isA<UpdateException>()),
      );
    });

    test('review 0.4.1 #10: an unusable release is told before anything is '
        'written', () async {
      final u = Updater(
        client: serving(newZip),
        currentVersion: '0.1.0',
        exePath: fake.exe,
        // No work folder can be made there.
        tempDir: p.join(fake.tempDir.path, 'missing'),
        launch: (_, _, _) async => null,
      );
      final whole = releaseFor(newZip);
      ReleaseInfo release(List<ReleaseAsset> assets) =>
          ReleaseInfo(version: version, notes: '', assets: assets);
      Future<void> refused(ReleaseInfo r, String why) => expectLater(
        u.prepare(r),
        throwsA(
          isA<UpdateException>().having((e) => e.message, 'message', why),
        ),
      );
      await refused(release([whole.assets.first]), '릴리스에 업데이트 파일이 없어요');
      await refused(
        release([
          ReleaseAsset(
            name: whole.assets.first.name,
            url: whole.assets.first.url,
            size: maxZipBytes + 1,
          ),
          whole.assets.last,
        ]),
        '업데이트 파일 크기가 맞지 않아 취소했어요',
      );
      await expectLater(u.prepare(whole), throwsA(isA<FileSystemException>()));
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

    test('the resume argument is taken last and checked', () async {
      for (final (given, passed) in [
        ('--resume-widget', '--resume-widget'),
        ('--resume-dashboard', '--resume-dashboard'),
        ('--resume-widget & calc', ''),
        ('', ''),
      ]) {
        final launched = <(String, Map<String, String>)>[];
        final u = updater(serving(newZip), launched: launched);
        final prepared = await u.prepare(releaseFor(newZip));
        expect(await u.apply(prepared, resumeArg: () => given), isTrue);
        expect(launched.single.$2['TM_RESUME'], passed, reason: given);
        u.discard(prepared);
      }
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

    test('stillWanted is asked again after the script is written', () async {
      final launched = <(String, Map<String, String>)>[];
      final u = updater(serving(newZip), launched: launched);
      final prepared = await u.prepare(releaseFor(newZip));
      var asked = 0;
      // Wanted after extracting, no longer after the file checks.
      expect(await u.apply(prepared, stillWanted: () => ++asked == 1), isFalse);
      expect(asked, 2);
      expect(launched, isEmpty);
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
      expect(File(p.join(prepared.workDir, scriptName)).existsSync(), isFalse);
      u.discard(prepared);
    });

    test('failure marker is read once at the next start', () {
      final u = updater(serving(newZip));
      expect(u.takeFailedVersion(), isNull);
      File(fake.layout.failedMarker).writeAsStringSync('$version \r\n');
      expect(u.takeFailedVersion(), version);
      expect(File(fake.layout.failedMarker).existsSync(), isFalse);
    });

    test('the started script is recorded in the lock', () async {
      final u = updater(serving(newZip), scriptPid: 4242, isAlive: (_) => true);
      expect(await u.apply(await u.prepare(releaseFor(newZip))), isTrue);
      expect(File(fake.layout.lockFile).readAsStringSync(), '4242');
      expect(u.swapInProgress(), isTrue);
    });

    test('a live swap script keeps its folders; a dead one does not', () async {
      var alive = true;
      final launched = <(String, Map<String, String>)>[];
      final u = updater(
        serving(newZip),
        launched: launched,
        isAlive: (pid) => pid == 4242 && alive,
      );
      final staging = Directory(p.join(fake.layout.stagingDir, 'data'))
        ..createSync(recursive: true);
      Directory(fake.layout.backupDir).createSync();
      File(fake.layout.lockFile).writeAsStringSync('4242');

      expect(u.swapInProgress(), isTrue);
      // A second install (an app started by hand meanwhile) waits.
      final prepared = await u.prepare(releaseFor(newZip));
      expect(await u.apply(prepared), isFalse);
      expect(launched, isEmpty);
      expect(staging.existsSync(), isTrue);

      // Hours later it is still the same script: a long sleep does not
      // count against it, only a reused process id would.
      final later = DateTime.now().add(const Duration(minutes: 20));
      expect(u.swapInProgress(now: later), isTrue);

      alive = false;
      expect(u.swapInProgress(), isFalse);
      expect(File(fake.layout.lockFile).existsSync(), isFalse);
      File(fake.layout.okMarker).writeAsStringSync('ok');
      u.cleanUpAfterSwap();
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
      expect(Directory(fake.layout.backupDir).existsSync(), isFalse);
      expect(File(fake.layout.okMarker).existsSync(), isFalse);
    });

    test('a lock older than any script is not trusted', () {
      final u = updater(serving(newZip), isAlive: (_) => true);
      File(fake.layout.lockFile).writeAsStringSync('4242');
      final later = DateTime.now().add(
        Updater.lockMaxAge + const Duration(minutes: 1),
      );
      expect(u.swapInProgress(now: later), isFalse);
    });

    test('the backup is kept after a failed swap', () {
      final u = updater(serving(newZip));
      Directory(fake.layout.backupDir).createSync();
      u.cleanUpAfterSwap(keepBackup: true);
      expect(Directory(fake.layout.backupDir).existsSync(), isTrue);
    });

    test('confirming a start writes the marker the script waits for', () {
      updater(serving(newZip)).confirmStarted();
      expect(File(fake.layout.okMarker).existsSync(), isTrue);
    });

    test('process check: this process is alive, an ended one is not', () async {
      expect(processAlive(pid), isTrue);
      final ended = await Process.start('cmd.exe', ['/d', '/c', 'exit']);
      await ended.exitCode;
      expect(processAlive(ended.pid), isFalse);
    }, skip: !Platform.isWindows);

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

  // The real swap script, started by the production launcher
  // (launchUpdateScript), against fake installs whose exe is a real
  // program (support/fake_app.dart): Windows locks it while it runs, it
  // records which version started and confirms its start like the app.
  group('swap script launched like the app', () {
    late List<int> appExe;
    late Directory build;
    final apps = <Process>[];

    setUpAll(() async {
      // flutter_tester.exe sits in bin/cache/artifacts/engine/<platform>;
      // dart.exe in bin/cache/dart-sdk/bin.
      final cache = p.normalize(
        p.join(p.dirname(Platform.resolvedExecutable), '..', '..', '..'),
      );
      final dart = p.join(cache, 'dart-sdk', 'bin', 'dart.exe');
      build = Directory.systemTemp.createTempSync('tokmori_fake_app');
      final src = File(p.join('test', 'support', 'fake_app.dart'))
          .copySync(p.join(build.path, 'fake_app.dart'));
      final out = p.join(build.path, 'fake_app.exe');
      final r = await Process.run(dart, [
        'compile',
        'exe',
        src.path,
        '-o',
        out,
      ], workingDirectory: build.path);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      appExe = File(out).readAsBytesSync();
    });
    tearDownAll(() => deleteTempTree(build));

    FakeInstall install({String? rootName, String? tempName}) {
      final f = FakeInstall(
        exeBytes: appExe,
        rootName: rootName ?? 'tokmori 업데이트 테스트 ',
        tempName: tempName ?? '임시 폴더',
      );
      // The running apps and folder lockers end first, or the folders they
      // hold could not be removed.
      addTearDown(() {
        for (final a in apps) {
          a.kill();
        }
        apps.clear();
        f.dispose();
      });
      return f;
    }

    List<int> payload({bool crash = false}) => zipBytesOf({
      'tokmori.exe': appExe,
      'cnativeapi.dll': utf8.encode('new'),
      'data/app.so': utf8.encode('new so'),
      'version.txt': utf8.encode(version),
      if (crash) 'crash': const [],
    });

    /// The running app, started from the install folder (its current
    /// folder elsewhere): exits after about [seconds] seconds.
    Future<Process> runningApp(FakeInstall fake, int seconds) async {
      final app = await Process.start(fake.exe, [
        '--hold',
        '$seconds',
      ], workingDirectory: fake.root.path);
      unawaited(app.stdout.drain<void>());
      unawaited(app.stderr.drain<void>());
      apps.add(app);
      return app;
    }

    /// The versions the script started, in order, once it has finished
    /// (work folder and lock gone), or null if it did not within [limit].
    Future<String?> finished(FakeInstall fake, Duration limit) async {
      final log = File(fake.startLog);
      final watch = Stopwatch()..start();
      while (watch.elapsed < limit) {
        if (fake.workDirs().isEmpty &&
            !File(fake.layout.lockFile).existsSync()) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return log.existsSync()
              ? log.readAsLinesSync().where((l) => l.isNotEmpty).join(' ')
              : '';
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return null;
    }

    Updater updaterFor(
      FakeInstall fake,
      List<int> zip, {
      int waitSeconds = 120,
      ScriptLauncher? launch,
    }) => Updater(
      client: serving(zip),
      currentVersion: '0.1.0',
      exePath: fake.exe,
      tempDir: fake.tempDir.path,
      renameTries: 2,
      waitSeconds: waitSeconds,
      launch: launch,
    );

    String installed(FakeInstall fake, String rel) =>
        File(p.join(fake.install.path, rel)).readAsStringSync();

    void expectOldKept(FakeInstall fake) {
      expect(installed(fake, 'cnativeapi.dll'), 'old');
      expect(installed(fake, 'data/app.so'), 'old so');
      expect(File(fake.layout.failedMarker).readAsStringSync().trim(), version);
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
      expect(Directory(fake.layout.backupDir).existsSync(), isFalse);
    }

    Future<void> expectSwapped(FakeInstall fake) async {
      expect(installed(fake, 'cnativeapi.dll'), 'new');
      expect(installed(fake, 'data/app.so'), 'new so');
      expect(Directory(fake.layout.stagingDir).existsSync(), isFalse);
      // Dropped by the script once the new version confirmed its start.
      expect(Directory(fake.layout.backupDir).existsSync(), isFalse);
      expect(File(fake.layout.okMarker).existsSync(), isFalse);
      expect(File(fake.layout.failedMarker).existsSync(), isFalse);
    }

    test(
      'success: swapped after the app exited, new version confirmed',
      () async {
        final fake = install();
        final app = await runningApp(fake, 3);
        var running = true;
        var swappedWhileRunning = false;
        unawaited(app.exitCode.then((_) => running = false));
        final probe = Timer.periodic(const Duration(milliseconds: 50), (_) {
          if (running && Directory(fake.layout.backupDir).existsSync()) {
            swappedWhileRunning = true;
          }
        });
        addTearDown(probe.cancel);

        // Decoys first on PATH, like Git's or MSYS's `find` and `ping`
        // for a user (or a test run from Git Bash): the script must still
        // use the Windows tools.
        final decoys = Directory(p.join(fake.root.path, 'decoys'))
          ..createSync();
        for (final tool in ['find', 'tasklist', 'ping', 'powershell']) {
          File(p.join(decoys.path, '$tool.bat'))
              .writeAsStringSync('@exit /b 1\r\n');
        }
        final path = Platform.environment['PATH'] ?? '';
        File(p.join(fake.install.path, 'unins000.exe')).writeAsStringSync('u');
        File(p.join(fake.install.path, 'unins000.dat')).writeAsStringSync('d');
        final u = updaterFor(
          fake,
          payload(),
          launch: (script, env, cwd) => launchUpdateScript(script, {
            ...env,
            'PATH': '${decoys.path};$path',
          }, cwd),
        );
        expect(await u.apply(await u.prepare(releaseFor(payload()))), isTrue);
        expect(File(fake.layout.lockFile).existsSync(), isTrue);
        expect(await finished(fake, const Duration(seconds: 60)), 'new');
        expect(swappedWhileRunning, isFalse);
        expect(running, isFalse);
        await expectSwapped(fake);
        // The uninstaller survives the swap.
        expect(installed(fake, 'unins000.exe'), 'u');
        expect(installed(fake, 'unins000.dat'), 'd');
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'new version ends before confirming: old put back and started',
      () async {
        final fake = install();
        await runningApp(fake, 2);
        final zip = payload(crash: true);
        final u = updaterFor(fake, zip);
        expect(await u.apply(await u.prepare(releaseFor(zip))), isTrue);
        expect(await finished(fake, const Duration(seconds: 60)), 'new old');
        expectOldKept(fake);
        // The failure marker keeps this version from being retried.
        expect(u.takeFailedVersion(), version);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'app exits late: nothing swapped, old started once it has exited',
      () async {
        final fake = install();
        // Exits after the wait for it (3 s) but within the wait for a
        // restart (3 s more).
        final app = await runningApp(fake, 4);
        DateTime? exitedAt;
        unawaited(app.exitCode.then((_) => exitedAt = DateTime.now()));
        final u = updaterFor(fake, payload(), waitSeconds: 3);
        expect(await u.apply(await u.prepare(releaseFor(payload()))), isTrue);
        expect(await finished(fake, const Duration(seconds: 60)), 'old');
        expect(exitedAt, isNotNull);
        expect(
          File(fake.startLog)
              .lastModifiedSync()
              .isAfter(exitedAt!.subtract(const Duration(milliseconds: 500))),
          isTrue,
          reason: 'started only after the app had exited',
        );
        expectOldKept(fake);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'app never exits: nothing swapped, no second instance started',
      () async {
        final fake = install();
        await runningApp(fake, 10);
        final u = updaterFor(fake, payload(), waitSeconds: 2);
        expect(await u.apply(await u.prepare(releaseFor(payload()))), isTrue);
        // A start now would only meet the running app's single-instance
        // check; the running app stays the instance.
        expect(await finished(fake, const Duration(seconds: 60)), '');
        expectOldKept(fake);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test(
      'new folder cannot move in: old folder restored, old started',
      () async {
        final fake = install();
        await runningApp(fake, 3);
        // Keeps the staged folder in use once apply() has extracted it.
        final staging = fake.layout.stagingDir;
        unawaited(() async {
          while (!File(p.join(staging, 'version.txt')).existsSync()) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          final locker = await Process.start('ping', [
            '-n',
            '60',
            '127.0.0.1',
          ], workingDirectory: staging);
          unawaited(locker.stdout.drain<void>());
          apps.add(locker);
        }());
        final u = updaterFor(fake, payload());
        expect(await u.apply(await u.prepare(releaseFor(payload()))), isTrue);
        expect(await finished(fake, const Duration(seconds: 60)), 'old');
        expect(installed(fake, 'cnativeapi.dll'), 'old');
        expect(installed(fake, 'data/app.so'), 'old so');
        expect(
          File(fake.layout.failedMarker).readAsStringSync().trim(),
          version,
        );
        expect(Directory(fake.layout.backupDir).existsSync(), isFalse);
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('the restarted app keeps the OpenCode key; the script tools do not get it '
        '(review 2 I-4)', () async {
      const marker = 'oc_sk_FAKE_MARKER_updater';
      // The script names the variable itself (it is a raw string).
      expect(updateScript, contains('set "$openCodeGoKeyVariable="'));
      final fake = install();
      // The script's delay tool, found through %SystemRoot% like PING.
      final sys = Directory(p.join(fake.root.path, 'sysroot', 'System32'))
        ..createSync(recursive: true);
      File(p.join(sys.path, 'PING.EXE')).writeAsBytesSync(appExe);
      await runningApp(fake, 2);
      final u = updaterFor(
        fake,
        payload(),
        launch: (script, env, cwd) => launchUpdateScript(script, {
          ...env,
          openCodeGoKeyVariable: marker,
          'SystemRoot': sys.parent.path,
        }, cwd),
      );
      expect(await u.apply(await u.prepare(releaseFor(payload()))), isTrue);
      expect(await finished(fake, const Duration(seconds: 60)), 'new');
      final pings = File(p.join(sys.parent.path, 'ping.txt')).readAsLinesSync();
      expect(pings, isNotEmpty, reason: 'the script waited');
      expect(pings.toSet(), {'clean'});
      expect(
        File(p.join(fake.install.parent.path, 'keys.txt')).readAsLinesSync(),
        ['seen'],
      );
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('paths with CMD special characters still swap', () async {
      final fake = install(
        rootName: 'tm a&b^c %TM_WAIT% (1)!x ',
        tempName: 'tmp&x^y %PATH% (2)',
      );
      await runningApp(fake, 2);
      final u = updaterFor(fake, payload());
      expect(await u.apply(await u.prepare(releaseFor(payload()))), isTrue);
      expect(await finished(fake, const Duration(seconds: 60)), 'new');
      await expectSwapped(fake);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }, skip: !Platform.isWindows);
}
