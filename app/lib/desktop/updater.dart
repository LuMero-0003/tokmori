import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:io' as io show pid;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:tokmori_core/tokmori_core.dart';

import '../app_config.dart';
import 'native_shell.dart' show UninstallEntry;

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

/// Passed by the swap script to the version it starts: the runner then
/// waits for the previous instance to let go of the single-instance mutex,
/// and the app confirms its start (see [Updater.confirmStarted]).
const afterUpdateArg = '--after-update';

/// "--resume-widget" / "--resume-dashboard": the mode the swapped-in
/// version opens in (passed by the swap script with [afterUpdateArg]).
const resumeArgPrefix = '--resume-';

final _resumeArg = RegExp(r'^--resume-(widget|dashboard)$');

String windowsZipName(String version) => 'tokenmori-$version-windows-x64.zip';

/// True when the exe runs from a Flutter `build\` output (a dev run).
bool isDevBuildPath(String exePath) {
  final norm = exePath.replaceAll('/', r'\').toLowerCase();
  return norm.contains(r'\build\windows\');
}

/// Whether the installer's entry ([UninstallEntry], always the app's own
/// AppId) belongs to the copy in [installDir] and still names another
/// version than [version]: a self-update replaced the files, not the entry.
/// An entry of a copy in another folder is left alone.
bool uninstallVersionStale(
  UninstallEntry? entry, {
  required String installDir,
  required String version,
}) {
  if (entry == null || entry.location.trim().isEmpty) return false;
  return samePath(entry.location, installDir) && entry.version != version;
}

/// Whether two Windows paths name the same place (case, separators,
/// `.`/`..` and a trailing separator ignored).
bool samePath(String a, String b) {
  String norm(String path) => p
      .normalize(path.trim())
      .replaceAll('/', r'\')
      .replaceAll(RegExp(r'\\+$'), '')
      .toLowerCase();
  return norm(a) == norm(b);
}

/// Files the installer (Inno Setup) keeps in the install folder that no
/// update payload carries: the uninstaller and its data. Only these names,
/// at the top level, are ever carried over.
final _installerFile = RegExp(
  r'^unins\d*\.(exe|dat|msg)$',
  caseSensitive: false,
);

/// Whether [name] is one of the installer's own files ([_installerFile]).
bool isInstallerFileName(String name) => _installerFile.hasMatch(name);

/// Copies the installer's own files ([_installerFile]) from [installDir]
/// into the staged [stagingDir], so Apps & features can still uninstall
/// after the folders are swapped. Copies, not moves: the old folder stays
/// whole for a rollback. A name the payload already has is left alone.
/// Returns the names copied.
List<String> carryOverInstallerFiles(String installDir, String stagingDir) {
  final copied = <String>[];
  final dir = Directory(installDir);
  if (!dir.existsSync()) return copied;
  for (final e in dir.listSync(followLinks: false)) {
    if (e is! File) continue;
    final name = p.basename(e.path);
    if (!_installerFile.hasMatch(name)) continue;
    final target = File(p.join(stagingDir, name));
    if (target.existsSync()) continue;
    e.copySync(target.path);
    copied.add(name);
  }
  return copied;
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

  /// Written by a version the script started once it is up (see
  /// [Updater.confirmStarted]); the script waits for it.
  String get okMarker => p.join(parentDir, '$_base.update-ok');

  /// The running swap script's process id; the script removes it when it
  /// ends. While it is there and alive, nothing else touches the swap
  /// folders (see [Updater.swapInProgress]).
  String get lockFile => p.join(parentDir, '$_base.update-lock');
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
/// 1. It waits (TM_WAIT seconds at most) until no process runs the
///    installed exe. Windows refuses to open a running exe for writing, so
///    an append of nothing tells it apart without PowerShell, tasklist or a
///    console (and without a process id that could be reused). A folder
///    rename cannot tell: Windows renames a folder while an exe in it runs.
/// 2. It renames the install folder to the backup name and the staged
///    folder to the install name, then starts the new exe with
///    [afterUpdateArg] and waits for its confirmation ([Updater.confirmStarted]).
/// 3. Confirmed: the backup is removed. The new exe ended without
///    confirming: it is moved out again, the backup is put back, the
///    failure marker is written and the old exe started. Still running but
///    silent after TM_WAIT: it is left running and the backup kept.
///
/// If the app does not exit in time or a rename fails, the old folder
/// stays (or is put back), the failure marker is written and the old exe
/// is started once nothing runs it any more, so the single-instance check
/// of a late exit cannot swallow the restart. External tools are called by
/// their full System32 path, so a `ping` from Git, Cygwin or MSYS earlier
/// on PATH is never used.
///
/// The OpenCode key variable ([openCodeGoKeyVariable]), when the app has
/// it, stays in the script's environment only so the restarted app has it
/// too: cmd itself starts that app, so it cannot pass on a variable it
/// does not hold. The only external tool the script runs (PING, its
/// delay) gets it cleared.
const updateScript = r"""@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Tokenmori self-update. Inputs: TM_WAIT TM_INSTALL TM_NEW TM_OLD TM_EXE
rem TM_FAILED TM_OK TM_LOCK TM_VERSION TM_WORK TM_TRIES TM_RESUME
rem (see updater.dart).
set "SYS=%SystemRoot%\System32"
set "APP=%TM_INSTALL%\%TM_EXE%"
set /a N=0
:wait
call :busy
if not defined BUSY goto exited
set /a N+=1
if %N% GEQ %TM_WAIT% goto late
call :sleep
goto wait
:late
call :abandon
set /a N=0
:late_wait
call :busy
if not defined BUSY goto relaunch
set /a N+=1
if %N% GEQ %TM_WAIT% goto done
call :sleep
goto late_wait
:exited
if not exist "%TM_NEW%\%TM_EXE%" goto untouched
if exist "%TM_OLD%" rmdir /s /q "%TM_OLD%"
if exist "%TM_OLD%" goto untouched
set /a N=0
:backup
move "%TM_INSTALL%" "%TM_OLD%" >NUL 2>&1
if not errorlevel 1 goto install
set /a N+=1
if %N% GEQ %TM_TRIES% goto untouched
call :sleep
goto backup
:install
move "%TM_NEW%" "%TM_INSTALL%" >NUL 2>&1
if errorlevel 1 goto restore
if exist "%TM_OK%" del /f /q "%TM_OK%" >NUL 2>&1
if not exist "%APP%" goto died
start "" /d "%TM_INSTALL%" /b "%APP%" --after-update %TM_RESUME%
set /a N=0
:confirm
if exist "%TM_OK%" goto confirmed
call :busy
if not defined BUSY goto died
set /a N+=1
if %N% GEQ %TM_WAIT% goto done
call :sleep
goto confirm
:died
if exist "%TM_OK%" goto confirmed
set /a N=0
:takeout
move "%TM_INSTALL%" "%TM_NEW%" >NUL 2>&1
if not errorlevel 1 goto restore
set /a N+=1
if %N% GEQ %TM_TRIES% goto lost
call :sleep
goto takeout
:restore
set /a N=0
:restore_try
move "%TM_OLD%" "%TM_INSTALL%" >NUL 2>&1
if not errorlevel 1 goto untouched
set /a N+=1
if %N% GEQ 30 goto lost
call :sleep
goto restore_try
:untouched
call :abandon
:relaunch
if exist "%APP%" start "" /d "%TM_INSTALL%" /b "%APP%" --after-update %TM_RESUME%
goto done
:lost
rem The previous version could not be put back; it stays in TM_OLD.
if not exist "%TM_INSTALL%" if exist "%TM_NEW%" move "%TM_NEW%" "%TM_INSTALL%" >NUL 2>&1
>"%TM_FAILED%" echo %TM_VERSION%
goto done
:confirmed
del /f /q "%TM_OK%" >NUL 2>&1
rmdir /s /q "%TM_OLD%"
:done
rem "(goto)" ends the batch first, so nothing holds this file when its
rem folder is removed. Ending the batch also restores the starting folder
rem (the work folder), hence the cd after it.
(goto) 2>NUL & cd /d "%TEMP%" & del /f /q "%TM_LOCK%" >NUL 2>&1 & rmdir /s /q "%TM_WORK%"
:busy
rem BUSY is set while a process runs the installed exe.
set "BUSY="
if not exist "%APP%" goto :eof
2>NUL (>>"%APP%" call ) || set "BUSY=1"
goto :eof
:abandon
if exist "%TM_NEW%" rmdir /s /q "%TM_NEW%"
>"%TM_FAILED%" echo %TM_VERSION%
goto :eof
:sleep
rem About a second. The app's own secret is only for the restarted app,
rem so PING runs without it.
setlocal
set "TOKENMORI_OPENCODE_GO_KEY="
"%SYS%\PING.EXE" -n 2 127.0.0.1 >NUL
endlocal
goto :eof
""";

/// [updateScript] with CRLF line ends whatever the source file uses (a
/// checkout may already have turned the literal's line ends into CRLF).
String updateScriptText() =>
    updateScript.replaceAll('\r\n', '\n').replaceAll('\n', '\r\n');

/// Inputs of [updateScript].
Map<String, String> updateScriptEnvironment({
  required InstallLayout layout,
  required String version,
  required String workDir,
  int renameTries = 20,
  int waitSeconds = 120,
  String resumeArg = '',
}) => {
  'TM_WAIT': '$waitSeconds',
  'TM_INSTALL': layout.installDir,
  'TM_NEW': layout.stagingDir,
  'TM_OLD': layout.backupDir,
  'TM_EXE': layout.exeName,
  'TM_FAILED': layout.failedMarker,
  'TM_OK': layout.okMarker,
  'TM_LOCK': layout.lockFile,
  'TM_VERSION': version,
  'TM_WORK': workDir,
  'TM_TRIES': '$renameTries',
  // Only the two known arguments ever reach cmd's command line.
  'TM_RESUME': _resumeArg.hasMatch(resumeArg) ? resumeArg : '',
};

/// Starts the swap script and returns its process id (null when nothing
/// was started, in tests).
typedef ScriptLauncher = Future<int?> Function(
  String scriptPath,
  Map<String, String> environment,
  String workingDirectory,
);

/// Starts the swap script; it outlives the app.
///
/// cmd gets only `.\` and the script's file name, run from the script's
/// folder: a temp path with `&`, `^`, `%` or brackets never reaches cmd's
/// command line, and `.\` finds the script even where
/// NoDefaultCurrentDirectoryInExePath is set.
///
/// Not [ProcessStartMode.detached]: Dart starts that with DETACHED_PROCESS,
/// so cmd has no console and every tool it runs opens a visible console
/// window of its own. The normal mode starts cmd with CREATE_NO_WINDOW: a
/// hidden console the tools share. Nothing ends the script when the app
/// exits; its output is drained until then (all of it goes to NUL anyway).
Future<int?> launchUpdateScript(
  String scriptPath,
  Map<String, String> environment,
  String workingDirectory,
) async {
  if (!p.equals(p.dirname(scriptPath), workingDirectory)) {
    throw ArgumentError('the script must sit in its working folder');
  }
  final proc = await Process.start(
    'cmd.exe',
    ['/d', '/c', '.\\${p.basename(scriptPath)}'],
    environment: environment,
    workingDirectory: workingDirectory,
  );
  unawaited(proc.stdout.drain<void>());
  unawaited(proc.stderr.drain<void>());
  return proc.pid;
}

typedef _OpenProcessC = IntPtr Function(Uint32, Int32, Uint32);
typedef _OpenProcessDart = int Function(int, int, int);
typedef _WaitC = Uint32 Function(IntPtr, Uint32);
typedef _WaitDart = int Function(int, int);
typedef _CloseC = Int32 Function(IntPtr);
typedef _CloseDart = int Function(int);

/// Whether process [pid] is running (Windows; false elsewhere).
bool processAlive(int pid) {
  if (!Platform.isWindows || pid <= 0) return false;
  final k32 = DynamicLibrary.open('kernel32.dll');
  final open = k32.lookupFunction<_OpenProcessC, _OpenProcessDart>(
    'OpenProcess',
  );
  final wait = k32.lookupFunction<_WaitC, _WaitDart>('WaitForSingleObject');
  final close = k32.lookupFunction<_CloseC, _CloseDart>('CloseHandle');
  const synchronize = 0x00100000;
  const waitTimeout = 0x102;
  final h = open(synchronize, 0, pid);
  if (h == 0) return false;
  try {
    return wait(h, 0) == waitTimeout;
  } finally {
    close(h);
  }
}

/// Held by the installer (installer/tokenmori.iss) while Setup or the
/// uninstaller works on the install folder; no swap starts meanwhile.
const setupMutexName = r'Local\io.github.lumero.tokmori.setup';

typedef _OpenMutexC = IntPtr Function(Uint32, Int32, Pointer<Uint16>);
typedef _OpenMutexDart = int Function(int, int, Pointer<Uint16>);
typedef _LocalAllocC = Pointer<Uint16> Function(Uint32, IntPtr);
typedef _LocalAllocDart = Pointer<Uint16> Function(int, int);
typedef _LocalFreeC = IntPtr Function(Pointer<Uint16>);
typedef _LocalFreeDart = int Function(Pointer<Uint16>);

/// Whether a mutex named [name] exists in this session (Windows; false
/// elsewhere).
bool namedMutexExists(String name) {
  if (!Platform.isWindows) return false;
  final k32 = DynamicLibrary.open('kernel32.dll');
  final openMutex = k32.lookupFunction<_OpenMutexC, _OpenMutexDart>(
    'OpenMutexW',
  );
  final alloc = k32.lookupFunction<_LocalAllocC, _LocalAllocDart>('LocalAlloc');
  final free = k32.lookupFunction<_LocalFreeC, _LocalFreeDart>('LocalFree');
  final close = k32.lookupFunction<_CloseC, _CloseDart>('CloseHandle');
  const lptr = 0x0040; // LMEM_ZEROINIT | LMEM_FIXED
  const synchronize = 0x00100000;
  final units = name.codeUnits;
  final buf = alloc(lptr, (units.length + 1) * 2);
  if (buf.address == 0) throw StateError('LocalAlloc failed');
  try {
    buf.asTypedList(units.length + 1)
      ..setAll(0, units)
      ..[units.length] = 0;
    final h = openMutex(synchronize, 0, buf);
    if (h == 0) return false;
    close(h);
    return true;
  } finally {
    free(buf);
  }
}

/// Top-level names the release folder has ever held (tool/release_windows.ps1
/// checks every build against this list; never remove a name, an older
/// install may still have it). `data` may only hold [payloadDataNames].
const payloadFileNames = {
  'tokmori.exe',
  'version.txt',
  'flutter_windows.dll',
  'cnativeapi.dll',
  'local_notifier_plugin.dll',
};
const payloadDataNames = {'app.so', 'icudtl.dat', 'flutter_assets'};

/// Entries of [installDir] that are not the app's own: anything but
/// [payloadFileNames] (as files), `data` (holding only [payloadDataNames])
/// and the installer's files. The swap moves and later deletes the whole
/// folder, so any of these would be lost.
List<String> foreignInstallEntries(String installDir) {
  final foreign = <String>[];
  for (final e in Directory(installDir).listSync(followLinks: false)) {
    final name = p.basename(e.path);
    final lower = name.toLowerCase();
    if (e is File &&
        (payloadFileNames.contains(lower) || _installerFile.hasMatch(name))) {
      continue;
    }
    if (e is Directory && lower == 'data') {
      for (final d in e.listSync(followLinks: false)) {
        final inner = p.basename(d.path).toLowerCase();
        final ok = inner == 'flutter_assets'
            ? d is Directory
            : d is File && payloadDataNames.contains(inner);
        if (!ok) foreign.add(p.join(name, p.basename(d.path)));
      }
      continue;
    }
    foreign.add(name);
  }
  return foreign;
}

/// Folders a user may unzip the app into that are never the app's own:
/// a drive root, the profile and its shell folders (also under OneDrive).
bool isSharedFolder(String dir, Map<String, String> env) {
  String norm(String path) =>
      p.normalize(path.trim()).replaceAll(RegExp(r'[\\/]+$'), '').toLowerCase();
  final d = norm(dir);
  if (d == norm(p.rootPrefix(dir)) || !d.contains(r'\')) return true;
  const shell = [
    'Desktop',
    'Downloads',
    'Documents',
    'Pictures',
    'Music',
    'Videos',
  ];
  final roots = [
    ?env['USERPROFILE'],
    ?env['OneDrive'],
    ?env['OneDriveConsumer'],
    ?env['OneDriveCommercial'],
    ?env['PUBLIC'],
  ].where((r) => r.trim().isNotEmpty);
  for (final r in roots) {
    if (d == norm(r)) return true;
    for (final s in shell) {
      if (d == norm(p.join(r, s))) return true;
    }
  }
  return false;
}

const notOwnFolderMessage = '앱 전용 폴더에 설치해야 자동 업데이트돼요. 새 버전은 릴리스 페이지에서 받아 주세요';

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
    bool Function(int pid)? isAlive,
    bool Function()? setupRunning,
    Map<String, String>? environment,
    this.renameTries = 20,
    this.waitSeconds = 120,
  }) : layout = InstallLayout(exePath ?? Platform.resolvedExecutable),
       tempDir = tempDir ?? Directory.systemTemp.path,
       pid = pid ?? io.pid,
       _launch = launch ?? launchUpdateScript,
       _isAlive = isAlive ?? processAlive,
       _setupRunning = setupRunning ?? (() => namedMutexExists(setupMutexName)),
       _env = environment ?? Platform.environment;

  final http.Client client;
  final String currentVersion;
  final InstallLayout layout;
  final String tempDir;
  final int pid;
  final int renameTries;

  /// How long the swap script waits for this process to exit (and for the
  /// new version to confirm its start).
  final int waitSeconds;
  final ScriptLauncher _launch;
  final bool Function(int pid) _isAlive;
  final bool Function() _setupRunning;
  final Map<String, String> _env;

  String get exePath => layout.exePath;
  String get installDir => layout.installDir;

  bool isNewer(String version) => compareVersions(version, currentVersion) > 0;

  /// The newer release with both Windows assets, or null when there is
  /// none. Throws [ReleaseCheckException] when GitHub could not be asked,
  /// its answer named no version, or a newer release lacks its update
  /// files (still uploading): none of these means "up to date".
  Future<ReleaseInfo?> check() async {
    if (githubOwner.isEmpty) return null;
    final r = await checkLatestRelease(
      client,
      owner: githubOwner,
      repo: githubRepo,
    );
    if (r == null || !isNewer(r.version)) return null;
    if (assetNamed(r, windowsZipName(r.version)) == null ||
        assetNamed(r, checksumsAssetName) == null) {
      throw const ReleaseCheckException(ReleaseCheckFailure.incomplete);
    }
    return r;
  }

  /// Null when self-update is allowed, else the Korean reason.
  String? whyCannotInstall() {
    if (isDevBuildPath(exePath)) return '개발 빌드에서는 자동 업데이트를 하지 않아요';
    if (isSharedFolder(installDir, _env) ||
        foreignInstallEntries(installDir).isNotEmpty) {
      return notOwnFolderMessage;
    }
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

  /// Downloads and verifies [r] into a new work folder. [progress] gets
  /// the bytes of the update file so far and its size.
  Future<PreparedUpdate> prepare(
    ReleaseInfo r, {
    void Function(int done, int total)? progress,
  }) async {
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
      var done = 0;
      progress?.call(0, zipAsset.size);
      try {
        actual = await downloadHashed(
          client,
          zipAsset.url,
          (chunk) {
            sink.writeFromSync(chunk);
            done += chunk.length;
            progress?.call(done, zipAsset.size);
          },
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
  /// swap script. [stillWanted] is asked after extracting and again after
  /// the last file step, right before the script starts; when it says no,
  /// nothing is started and the staging folder (and script) is removed.
  /// While an earlier swap script still runs, or the installer holds
  /// [setupMutexName], nothing is touched (false, kept for later).
  /// Returns whether the script was started (the caller then exits).
  Future<bool> apply(
    PreparedUpdate u, {
    bool Function()? stillWanted,
    String Function()? resumeArg,
  }) async {
    if (swapInProgress() || _setupRunning()) return false;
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
      carryOverInstallerFiles(layout.installDir, staging);
      if (stillWanted != null && !stillWanted()) {
        deleteOwnedDir(staging, expected: layout.stagingDir);
        return false;
      }
      // Checked again last: the folder may have changed while extracting.
      final whyNow = whyCannotInstall();
      if (whyNow != null) throw UpdateException(whyNow);
      // Setup or the uninstaller works on the folder: kept for later.
      if (_setupRunning()) {
        deleteOwnedDir(staging, expected: layout.stagingDir);
        return false;
      }
      final script = File(p.join(u.workDir, scriptName));
      script.writeAsStringSync(updateScriptText());
      // Asked again after every file step (each may be slow): the user may
      // have come back meanwhile.
      if (stillWanted != null && !stillWanted()) {
        script.deleteSync();
        deleteOwnedDir(staging, expected: layout.stagingDir);
        return false;
      }
      // Taken last, right before the script starts: the mode on screen now.
      final resume = resumeArg?.call() ?? '';
      final scriptPid = await _launch(
        script.path,
        updateScriptEnvironment(
          layout: layout,
          version: u.version,
          workDir: u.workDir,
          renameTries: renameTries,
          waitSeconds: waitSeconds,
          resumeArg: resume,
        ),
        u.workDir,
      );
      if (scriptPid != null) {
        File(layout.lockFile).writeAsStringSync('$scriptPid', flush: true);
      }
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

  /// Longer than any swap script runs (three waits of [waitSeconds] plus
  /// the rename retries). A lock older than this names a reused process id.
  static const lockMaxAge = Duration(minutes: 30);

  /// Whether a swap script is still running: its lock file names a live
  /// process and is younger than [lockMaxAge]. A lock left by a script
  /// that died is removed.
  bool swapInProgress({DateTime? now}) {
    final lock = File(layout.lockFile);
    if (!lock.existsSync()) return false;
    final scriptPid = int.tryParse(lock.readAsStringSync().trim());
    final age = (now ?? DateTime.now()).difference(lock.lastModifiedSync());
    if (scriptPid != null && age < lockMaxAge && _isAlive(scriptPid)) {
      return true;
    }
    lock.deleteSync();
    return false;
  }

  /// Called by a version the swap script started ([afterUpdateArg]) once it
  /// is up: the script then keeps it and drops the backup.
  void confirmStarted() =>
      File(layout.okMarker).writeAsStringSync('ok', flush: true);

  /// At start, when no swap script runs ([swapInProgress]): removes what a
  /// script that stopped halfway left behind (the staged folder, a
  /// confirmation nobody waits for) and, unless [keepBackup], the backup of
  /// the previous version.
  void cleanUpAfterSwap({bool keepBackup = false}) {
    deleteOwnedDir(layout.stagingDir, expected: layout.stagingDir);
    final ok = File(layout.okMarker);
    if (ok.existsSync()) ok.deleteSync();
    if (!keepBackup) {
      deleteOwnedDir(layout.backupDir, expected: layout.backupDir);
    }
  }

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
