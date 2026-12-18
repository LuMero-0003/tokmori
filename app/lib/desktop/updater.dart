import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:io' as io show pid;

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:tokmori_core/tokmori_core.dart';

import '../app_config.dart';

class UpdateException implements Exception {
  /// Korean, shown to the user.
  final String message;
  const UpdateException(this.message);

  @override
  String toString() => 'UpdateException($message)';
}

/// True when the exe runs from a Flutter `build\` output (a dev run).
bool isDevBuildPath(String exePath) {
  final norm = exePath.replaceAll('/', r'\').toLowerCase();
  return norm.contains(r'\build\windows\');
}

/// A `.cmd` that waits for [pid] to exit, copies [stagingDir] over
/// [installDir], restarts [exePath], removes the staging dir and itself.
String buildUpdateScript({
  required int pid,
  required String stagingDir,
  required String installDir,
  required String exePath,
}) {
  return [
    '@echo off',
    'chcp 65001 >NUL',
    'setlocal',
    ':wait',
    'tasklist /FI "PID eq $pid" /NH 2>NUL | find " $pid " >NUL',
    'if not errorlevel 1 (',
    '  timeout /t 1 /nobreak >NUL',
    '  goto wait',
    ')',
    'robocopy "$stagingDir" "$installDir" /E /R:5 /W:1 /NFL /NDL /NJH /NJS /NP >NUL',
    'set RC=%ERRORLEVEL%',
    'start "" "$exePath"',
    'if %RC% LSS 8 rmdir /S /Q "$stagingDir"',
    '(goto) 2>NUL & del "%~f0"',
    '',
  ].join('\r\n');
}

typedef ScriptLauncher = Future<void> Function(String scriptPath);

Future<void> launchDetachedScript(String scriptPath) async {
  await Process.start('cmd.exe', [
    '/c',
    scriptPath,
  ], mode: ProcessStartMode.detached);
}

/// Checks GitHub Releases and stages a verified Windows update.
class Updater {
  Updater({
    required this.client,
    required this.currentVersion,
    String? exePath,
    String? tempDir,
    int? pid,
    ScriptLauncher? launch,
  }) : exePath = exePath ?? Platform.resolvedExecutable,
       tempDir = tempDir ?? Directory.systemTemp.path,
       pid = pid ?? io.pid,
       _launch = launch ?? launchDetachedScript;

  final http.Client client;
  final String currentVersion;
  final String exePath;
  final String tempDir;
  final int pid;
  final ScriptLauncher _launch;

  String get installDir => p.dirname(exePath);
  String get workDir => p.join(tempDir, 'tokmori-update');

  /// Newer release with a Windows zip, or null (also on any failure).
  Future<ReleaseInfo?> check() async {
    if (githubOwner.isEmpty) return null;
    final r = await fetchLatestRelease(
      client,
      owner: githubOwner,
      repo: githubRepo,
    );
    if (r == null) return null;
    if (compareVersions(r.version, currentVersion) <= 0) return null;
    if (pickAsset(r, suffix: windowsZipSuffix) == null) return null;
    return r;
  }

  /// Null when self-update is allowed, else the Korean reason.
  String? whyCannotInstall() {
    if (isDevBuildPath(exePath)) return '개발 빌드에서는 자동 업데이트를 하지 않아요';
    final probe = File(p.join(installDir, '.tokmori-write-test'));
    try {
      probe.writeAsStringSync('ok');
      probe.deleteSync();
      return null;
    } on FileSystemException {
      return '설치 폴더에 쓸 수 없어 자동 업데이트를 할 수 없어요';
    }
  }

  /// Downloads, verifies and extracts [r], writes the swap script and
  /// starts it. The caller exits the app right after this returns.
  Future<void> install(ReleaseInfo r) async {
    final why = whyCannotInstall();
    if (why != null) throw UpdateException(why);
    final zipAsset = pickAsset(r, suffix: windowsZipSuffix);
    final sumsAsset = pickAsset(r, suffix: checksumsAssetName);
    if (zipAsset == null || sumsAsset == null) {
      throw const UpdateException('릴리스에 업데이트 파일이 없어요');
    }

    final work = Directory(workDir)..createSync(recursive: true);
    final sums = await _download(sumsAsset.url);
    final expected = sha256For(utf8.decode(sums), zipAsset.name);
    if (expected == null) {
      throw const UpdateException('업데이트 파일의 체크섬을 찾지 못했어요');
    }
    final zipBytes = await _download(zipAsset.url);
    final zipFile = File(p.join(work.path, zipAsset.name));
    if (!verifySha256(zipBytes, expected)) {
      if (zipFile.existsSync()) zipFile.deleteSync();
      throw const UpdateException('업데이트 파일 검증에 실패해서 설치를 취소했어요');
    }
    zipFile.writeAsBytesSync(zipBytes);

    final staging = Directory(p.join(work.path, 'staging-${r.version}'));
    if (staging.existsSync()) staging.deleteSync(recursive: true);
    staging.createSync(recursive: true);
    final archive = ZipDecoder().decodeBytes(zipBytes);
    extractArchiveToDiskSync(archive, staging.path, throwOnError: true);
    zipFile.deleteSync();

    final root = _contentRoot(staging);
    final exeName = p.basename(exePath);
    if (!File(p.join(root.path, exeName)).existsSync()) {
      staging.deleteSync(recursive: true);
      throw UpdateException('업데이트 파일에 $exeName 이 없어요');
    }

    final script = File(p.join(work.path, 'apply-${r.version}.cmd'));
    script.writeAsStringSync(
      buildUpdateScript(
        pid: pid,
        stagingDir: root.path,
        installDir: installDir,
        exePath: exePath,
      ),
    );
    await _launch(script.path);
  }

  /// The zip may hold the files directly or inside one top-level folder.
  Directory _contentRoot(Directory staging) {
    final entries = staging.listSync();
    if (entries.length == 1 && entries.single is Directory) {
      return entries.single as Directory;
    }
    return staging;
  }

  Future<List<int>> _download(Uri url) async {
    final http.Response res;
    try {
      res = await client.get(url).timeout(const Duration(minutes: 5));
    } on http.ClientException {
      throw const UpdateException('업데이트를 내려받지 못했어요');
    } on TimeoutException {
      throw const UpdateException('업데이트를 내려받는 시간이 너무 오래 걸렸어요');
    }
    if (res.statusCode != 200) {
      throw UpdateException('업데이트를 내려받지 못했어요 (${res.statusCode})');
    }
    return res.bodyBytes;
  }
}
