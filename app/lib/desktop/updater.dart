import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:io' as io show pid;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:tokmori_core/tokmori_core.dart';

import '../app_config.dart';

class UpdateException implements Exception {
  /// Korean, shown to the user.
  final String message;
  const UpdateException(this.message);

  /// Turns anything thrown while updating into a Korean message.
  factory UpdateException.from(Object e) {
    if (e is UpdateException) return e;
    if (e is DownloadException) {
      return UpdateException(switch (e.kind) {
        DownloadFailure.network => '업데이트를 내려받지 못했어요',
        DownloadFailure.timeout => '업데이트를 내려받는 시간이 너무 오래 걸렸어요',
        DownloadFailure.status => '업데이트를 내려받지 못했어요 (${e.statusCode})',
        DownloadFailure.redirect => '허용되지 않은 주소로 연결돼서 업데이트를 취소했어요',
        DownloadFailure.tooLarge ||
        DownloadFailure.size => '업데이트 파일 크기가 맞지 않아 취소했어요',
      });
    }
    if (e is FormatException) {
      return const UpdateException('업데이트 파일이 손상돼서 설치를 취소했어요');
    }
    if (e is FileSystemException) {
      return const UpdateException('업데이트 파일을 쓰지 못했어요. 디스크 공간과 권한을 확인해 주세요');
    }
    if (e is ProcessException) {
      return const UpdateException('업데이트를 시작하지 못했어요');
    }
    return const UpdateException('업데이트 중 문제가 생겼어요');
  }

  @override
  String toString() => 'UpdateException($message)';
}

/// Hard limits for a release download and its contents.
const maxZipBytes = 200 * 1024 * 1024;
const maxChecksumBytes = 64 * 1024;
const maxExtractedBytes = 600 * 1024 * 1024;
const maxZipEntries = 5000;

/// Fixed local names; nothing from the release ends up in a path.
const payloadName = 'payload.zip';
const scriptName = 'apply.cmd';
const versionFileName = 'version.txt';
const workDirPrefix = 'tokmori-update-';

String windowsZipName(String version) => 'tokenmori-$version-windows-x64.zip';

/// True when the exe runs from a Flutter `build\` output (a dev run).
bool isDevBuildPath(String exePath) {
  final norm = exePath.replaceAll('/', r'\').toLowerCase();
  return norm.contains(r'\build\windows\');
}

/// The install folder and the siblings the swap uses. All of them sit in
/// the same parent folder, so the swap is a pair of renames on one volume.
class InstallLayout {
  InstallLayout(this.exePath);

  final String exePath;
  String get installDir => p.dirname(exePath);
  String get exeName => p.basename(exePath);
  String get parentDir => p.dirname(installDir);
  String get _base => p.basename(installDir);

  /// The new version, fully extracted, waiting to be renamed in.
  String get stagingDir => p.join(parentDir, '$_base.update-new');

  /// The previous version after the swap; removed at the next good start.
  String get backupDir => p.join(parentDir, '$_base.update-old');

  /// Written by the script when the swap failed; holds the version.
  String get failedMarker => p.join(parentDir, '$_base.update-failed');
}

/// Deletes [dir] recursively, but only if it is exactly [expected] and a
/// real folder (not a link), so a bad path can never widen a delete.
void deleteOwnedDir(String dir, {required String expected}) {
  if (!p.equals(p.normalize(dir), p.normalize(expected))) {
    throw StateError('refusing to delete $dir');
  }
  if (FileSystemEntity.isLinkSync(dir)) {
    throw StateError('refusing to delete a link: $dir');
  }
  final d = Directory(dir);
  if (d.existsSync()) d.deleteSync(recursive: true);
}

/// Deletes a per-update work folder: a direct child of [tempRoot] whose
/// name starts with [workDirPrefix].
void deleteWorkDir(String dir, {required String tempRoot}) {
  final ok =
      p.equals(p.dirname(p.normalize(dir)), p.normalize(tempRoot)) &&
      p.basename(dir).startsWith(workDirPrefix);
  if (!ok) throw StateError('refusing to delete $dir');
  deleteOwnedDir(dir, expected: dir);
}

/// The swap script. It contains no paths: everything comes from the
/// environment (see [updateScriptEnvironment]), so release data or unusual
/// characters in paths cannot change what the script does.
///
/// It waits up to TM_WAIT seconds for the app (TM_PID) to exit, renames
/// the install folder to the backup name and the staged folder to the
/// install name, then starts the new exe. If the app does not exit in time
/// or either rename fails, the old folder stays (or is put back), a failure
/// marker is written and the old exe is started again.
///
/// The wait is PowerShell's Wait-Process: the folder rename cannot tell
/// whether the app has exited (Windows renames a folder while an exe in it
/// runs, unless it is the process's current folder), and tasklist prints
/// nothing without a console. Any failure of the wait counts as "still
/// running". External tools are called by their full System32 path, so a
/// `ping` from Git, Cygwin or MSYS earlier on PATH is never used.
const updateScript = r'''@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Tokenmori self-update. Inputs: TM_PID TM_WAIT TM_INSTALL TM_NEW TM_OLD
rem TM_EXE TM_FAILED TM_VERSION TM_WORK TM_TRIES (see updater.dart).
set "SYS=%SystemRoot%\System32"
"%SYS%\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -Command "try { Wait-Process -Id ([int]$env:TM_PID) -Timeout ([int]$env:TM_WAIT) -ErrorAction Stop } catch { if (Get-Process -Id ([int]$env:TM_PID) -ErrorAction SilentlyContinue) { exit 3 } }; exit 0" >NUL 2>&1
if errorlevel 1 goto untouched
if not exist "%TM_NEW%\%TM_EXE%" goto untouched
if exist "%TM_OLD%" rmdir /s /q "%TM_OLD%"
if exist "%TM_OLD%" goto untouched
set /a N=0
:backup
move "%TM_INSTALL%" "%TM_OLD%" >NUL 2>&1
if not errorlevel 1 goto install
set /a N+=1
if %N% GEQ %TM_TRIES% goto untouched
"%SYS%\PING.EXE" -n 2 127.0.0.1 >NUL
goto backup
:install
move "%TM_NEW%" "%TM_INSTALL%" >NUL 2>&1
if errorlevel 1 goto restore
goto launch
:restore
set /a N=0
:restore_try
move "%TM_OLD%" "%TM_INSTALL%" >NUL 2>&1
if not errorlevel 1 goto untouched
set /a N+=1
if %N% GEQ 30 goto failed
"%SYS%\PING.EXE" -n 2 127.0.0.1 >NUL
goto restore_try
:untouched
if exist "%TM_NEW%" rmdir /s /q "%TM_NEW%"
:failed
>"%TM_FAILED%" echo %TM_VERSION%
:launch
rem "(goto)" ends the batch first, so the started app does not inherit an
rem open handle to this file. Ending the batch also restores the starting
rem folder (the work folder), hence the cd after it.
(goto) 2>NUL & cd /d "%TEMP%" & start "" /d "%TM_INSTALL%" /b "%TM_INSTALL%\%TM_EXE%" & rmdir /s /q "%TM_WORK%"
''';

/// [updateScript] with CRLF line ends whatever the source file uses (a
/// checkout may already have turned the literal's line ends into CRLF).
String updateScriptText() =>
    updateScript.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');

/// Inputs of [updateScript].
Map<String, String> updateScriptEnvironment({
  required int pid,
  required InstallLayout layout,
  required String version,
  required String workDir,
  int renameTries = 20,
  int waitSeconds = 120,
}) => {
  'TM_PID': '$pid',
  'TM_WAIT': '$waitSeconds',
  'TM_INSTALL': layout.installDir,
  'TM_NEW': layout.stagingDir,
  'TM_OLD': layout.backupDir,
  'TM_EXE': layout.exeName,
  'TM_FAILED': layout.failedMarker,
  'TM_VERSION': version,
  'TM_WORK': workDir,
  'TM_TRIES': '$renameTries',
};

typedef ScriptLauncher = Future<void> Function(
  String scriptPath,
  Map<String, String> environment,
  String workingDirectory,
);

/// Starts the swap script; it outlives the app.
///
/// Not [ProcessStartMode.detached]: Dart starts that with DETACHED_PROCESS,
/// so cmd has no console and every tool it runs opens a visible console
/// window of its own. The normal mode starts cmd with CREATE_NO_WINDOW: a
/// hidden console the tools share. Nothing ends the script when the app
/// exits; its output is drained until then (all of it goes to NUL anyway).
Future<void> launchUpdateScript(
  String scriptPath,
  Map<String, String> environment,
  String workingDirectory,
) async {
  final proc = await Process.start(
    'cmd.exe',
    ['/d', '/c', scriptPath],
    environment: environment,
    workingDirectory: workingDirectory,
  );
  unawaited(proc.stdout.drain<void>());
  unawaited(proc.stderr.drain<void>());
}

/// A verified download waiting in its own work folder.
class PreparedUpdate {
  final String version;
  final String workDir;

  /// SHA-256 of `payload.zip`, checked again right before the swap.
  final String sha256;

  const PreparedUpdate({
    required this.version,
    required this.workDir,
    required this.sha256,
  });

  String get zipPath => p.join(workDir, payloadName);

  Map<String, Object> toJson() => {
    'version': version,
    'workDir': workDir,
    'sha256': sha256,
  };

  static PreparedUpdate? fromJson(Object? json) {
    if (json is! Map) return null;
    final v = json['version'];
    final w = json['workDir'];
    final h = json['sha256'];
    if (v is! String || w is! String || h is! String) return null;
    if (parseReleaseVersion(v) != v) return null;
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(h)) return null;
    return PreparedUpdate(version: v, workDir: w, sha256: h);
  }
}

/// Checks GitHub Releases, downloads and verifies a Windows update, and
/// swaps it in through [updateScript].
class Updater {
  Updater({
    required this.client,
    required this.currentVersion,
    String? exePath,
    String? tempDir,
    int? pid,
    ScriptLauncher? launch,
    this.renameTries = 20,
    this.waitSeconds = 120,
  }) : layout = InstallLayout(exePath ?? Platform.resolvedExecutable),
       tempDir = tempDir ?? Directory.systemTemp.path,
       pid = pid ?? io.pid,
       _launch = launch ?? launchUpdateScript;

  final http.Client client;
  final String currentVersion;
  final InstallLayout layout;
  final String tempDir;
  final int pid;
  final int renameTries;

  /// How long the swap script waits for this process to exit.
  final int waitSeconds;
  final ScriptLauncher _launch;

  String get exePath => layout.exePath;
  String get installDir => layout.installDir;

  bool isNewer(String version) => compareVersions(version, currentVersion) > 0;

  /// Newer release with both Windows assets, or null (also on any failure).
  Future<ReleaseInfo?> check() async {
    if (githubOwner.isEmpty) return null;
    final r = await fetchLatestRelease(
      client,
      owner: githubOwner,
      repo: githubRepo,
    );
    if (r == null || !isNewer(r.version)) return null;
    if (assetNamed(r, windowsZipName(r.version)) == null ||
        assetNamed(r, checksumsAssetName) == null) {
      return null;
    }
    return r;
  }

  /// Null when self-update is allowed, else the Korean reason.
  String? whyCannotInstall() {
    if (isDevBuildPath(exePath)) return '개발 빌드에서는 자동 업데이트를 하지 않아요';
    for (final dir in [installDir, layout.parentDir]) {
      final probe = File(p.join(dir, '.tokmori-write-test-$pid'));
      try {
        probe.writeAsStringSync('ok');
        probe.deleteSync();
      } on FileSystemException {
        return '설치 폴더에 쓸 수 없어 자동 업데이트를 할 수 없어요';
      }
    }
    return null;
  }

  /// Downloads and verifies [r] into a new work folder.
  Future<PreparedUpdate> prepare(ReleaseInfo r) async {
    final why = whyCannotInstall();
    if (why != null) throw UpdateException(why);
    if (parseReleaseVersion(r.version) != r.version || !isNewer(r.version)) {
      throw const UpdateException('설치할 수 없는 버전이에요');
    }
    final zipAsset = assetNamed(r, windowsZipName(r.version));
    final sumsAsset = assetNamed(r, checksumsAssetName);
    if (zipAsset == null || sumsAsset == null) {
      throw const UpdateException('릴리스에 업데이트 파일이 없어요');
    }
    if (zipAsset.size > maxZipBytes || sumsAsset.size > maxChecksumBytes) {
      throw const UpdateException('업데이트 파일 크기가 맞지 않아 취소했어요');
    }

    final work = Directory(tempDir).createTempSync(workDirPrefix);
    try {
      final sums = BytesBuilder(copy: false);
      await downloadHashed(
        client,
        sumsAsset.url,
        sums.add,
        maxBytes: maxChecksumBytes,
        expectedBytes: sumsAsset.size,
      );
      final expected = sha256For(utf8.decode(sums.takeBytes()), zipAsset.name);
      if (expected == null) {
        throw const UpdateException('업데이트 파일의 체크섬을 찾지 못했어요');
      }

      final zip = File(p.join(work.path, payloadName));
      final sink = zip.openSync(mode: FileMode.writeOnly);
      final String actual;
      try {
        actual = await downloadHashed(
          client,
          zipAsset.url,
          (chunk) => sink.writeFromSync(chunk),
          maxBytes: maxZipBytes,
          expectedBytes: zipAsset.size,
        );
      } finally {
        sink.closeSync();
      }
      if (actual != expected) {
        throw const UpdateException('업데이트 파일 검증에 실패해서 설치를 취소했어요');
      }
      return PreparedUpdate(
        version: r.version,
        workDir: work.path,
        sha256: actual,
      );
    } on Object {
      _deleteWork(work.path);
      rethrow;
    }
  }

  /// Re-verifies [u], extracts it next to the install folder and starts the
  /// swap script. [stillWanted] is asked last, right before the script
  /// starts; when it says no, nothing is started and the staging folder is
  /// removed. Returns whether the script was started (the caller then exits).
  Future<bool> apply(PreparedUpdate u, {bool Function()? stillWanted}) async {
    final why = whyCannotInstall();
    if (why != null) throw UpdateException(why);
    if (!isNewer(u.version)) {
      throw const UpdateException('이미 같거나 더 새 버전이에요');
    }
    final zip = File(u.zipPath);
    if (!zip.existsSync() || zip.lengthSync() > maxZipBytes) {
      throw const UpdateException('받아 둔 업데이트 파일이 없어요');
    }
    if (await sha256OfStream(zip.openRead()) != u.sha256) {
      throw const UpdateException('받아 둔 업데이트 파일이 바뀌어서 설치를 취소했어요');
    }

    final staging = layout.stagingDir;
    deleteOwnedDir(staging, expected: layout.stagingDir);
    try {
      _extract(zip.path, staging);
      if (!File(p.join(staging, layout.exeName)).existsSync()) {
        throw UpdateException('업데이트 파일에 ${layout.exeName} 이 없어요');
      }
      final versionFile = File(p.join(staging, versionFileName));
      final payloadVersion = versionFile.existsSync()
          ? versionFile.readAsStringSync().trim()
          : null;
      if (payloadVersion != u.version) {
        throw const UpdateException('업데이트 파일의 버전이 릴리스와 달라서 취소했어요');
      }
      if (stillWanted != null && !stillWanted()) {
        deleteOwnedDir(staging, expected: layout.stagingDir);
        return false;
      }
      final script = File(p.join(u.workDir, scriptName));
      script.writeAsStringSync(updateScriptText());
      await _launch(
        script.path,
        updateScriptEnvironment(
          pid: pid,
          layout: layout,
          version: u.version,
          workDir: u.workDir,
          renameTries: renameTries,
          waitSeconds: waitSeconds,
        ),
        u.workDir,
      );
      return true;
    } on Object {
      deleteOwnedDir(staging, expected: layout.stagingDir);
      rethrow;
    }
  }

  /// Removes a prepared download that will not be installed.
  void discard(PreparedUpdate u) => _deleteWork(u.workDir);

  /// Version the last swap failed for (and clears the marker), or null.
  String? takeFailedVersion() {
    final marker = File(layout.failedMarker);
    if (!marker.existsSync()) return null;
    final text = marker.readAsStringSync().trim();
    marker.deleteSync();
    return parseReleaseVersion(text) ?? '?';
  }

  /// The longest a swap script can still be using the staged folder (its
  /// wait plus the rename retries), with a wide margin.
  static const stagingMaxAge = Duration(minutes: 10);

  /// At start: removes a staged folder that no swap script can still be
  /// using (one that stopped halfway leaves it behind). A younger one may
  /// belong to a script still running and is left alone. Returns whether it
  /// was removed.
  bool removeStaleStaging({DateTime? now}) {
    final dir = Directory(layout.stagingDir);
    if (!dir.existsSync()) return false;
    final st = dir.statSync();
    final touched = st.modified.isAfter(st.changed) ? st.modified : st.changed;
    if ((now ?? DateTime.now()).difference(touched) < stagingMaxAge) {
      return false;
    }
    deleteOwnedDir(layout.stagingDir, expected: layout.stagingDir);
    return true;
  }

  /// After a successful start of a swapped-in version: drops the backup.
  void removeBackup() =>
      deleteOwnedDir(layout.backupDir, expected: layout.backupDir);

  void _deleteWork(String dir) => deleteWorkDir(dir, tempRoot: tempDir);

  void _extract(String zipPath, String outDir) {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeStream(input, verify: true);
      if (archive.length > maxZipEntries) {
        throw const UpdateException('업데이트 파일이 너무 커서 취소했어요');
      }
      var total = 0;
      for (final f in archive) {
        final name = f.name.replaceAll('\\', '/');
        if (f.isSymbolicLink ||
            name.startsWith('/') ||
            name.contains(':') ||
            name.split('/').contains('..')) {
          throw const UpdateException('업데이트 파일에 허용되지 않는 항목이 있어요');
        }
        total += f.size;
        if (total > maxExtractedBytes) {
          throw const UpdateException('업데이트 파일이 너무 커서 취소했어요');
        }
      }
      Directory(outDir).createSync(recursive: true);
      extractArchiveToDiskSync(
        archive,
        outDir,
        throwOnError: true,
        maxSize: maxExtractedBytes,
      );
    } finally {
      input.closeSync();
    }
  }
}
