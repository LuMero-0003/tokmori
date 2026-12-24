import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_config.dart';
import '../settings.dart' show readStringPref, sharedPrefsProvider;
import '../shared/clock_state.dart';
import '../shared/update_button.dart';
import '../shared/update_files.dart';
import 'native.dart';
import 'phone_state.dart';

const phoneUpdateKey = 'phone.update';

/// The release asset with the phone app (tool/release_android.ps1).
String androidApkName(String version) => 'tokenmori-$version-android.apk';

/// More than any APK of ours will be.
const maxApkBytes = 200 * 1024 * 1024;

/// This app's version, "x.y.z".
final phoneVersionProvider = FutureProvider<String>(
  (ref) async => (await PackageInfo.fromPlatform()).version,
);

enum PhoneUpdatePhase { idle, checking, preparing, downloading, installing }

class PhoneUpdateState {
  const PhoneUpdateState({
    this.phase = PhoneUpdatePhase.idle,
    this.available,
    this.progress,
    this.checkedAt,
    this.checkProblem,
    this.problem,
  });

  final PhoneUpdatePhase phase;

  /// The version of a release newer than this app; null when none is known.
  final String? available;

  /// 0..1 while downloading.
  final double? progress;

  /// When GitHub last answered a check.
  final DateTime? checkedAt;

  /// Why the last check did not work, in Korean.
  final String? checkProblem;

  /// Why the last update did not work, in Korean.
  final String? problem;

  bool get busy => phase != PhoneUpdatePhase.idle;
}

/// Looks for a newer app once a day, or when asked; downloads and hands it
/// to Android's installer only when asked. Android asks the user again.
class PhoneUpdate extends Notifier<PhoneUpdateState> {
  static const every = Duration(days: 1);

  /// The release behind `available`, unless that is from an earlier run.
  ReleaseInfo? _release;

  @override
  PhoneUpdateState build() => const PhoneUpdateState();

  /// Also shows what an earlier run found.
  Future<void> checkIfDue() => _check(asked: false);

  /// Not only once a day, but within the hour's requests and not while
  /// GitHub wants none.
  Future<void> checkNow() => _check(asked: true);

  Map<Object?, Object?> _saved() {
    try {
      final json = jsonDecode(
        readStringPref(ref.read(sharedPrefsProvider), phoneUpdateKey) ?? 'null',
      );
      return json is Map ? json : const {};
    } on FormatException {
      return const {};
    }
  }

  void _set(
    PhoneUpdatePhase phase, {
    required String? available,
    double? progress,
    String? problem,
  }) {
    if (!ref.mounted) return;
    state = PhoneUpdateState(
      phase: phase,
      available: available,
      progress: progress,
      checkedAt: state.checkedAt,
      problem: problem,
    );
  }

  Future<void> _check({required bool asked}) async {
    if (state.busy) return;
    final before = state;
    // Busy from here on: a second call finds that.
    state = PhoneUpdateState(
      phase: PhoneUpdatePhase.checking,
      available: before.available,
      checkedAt: before.checkedAt,
      checkProblem: asked ? null : before.checkProblem,
      problem: asked ? null : before.problem,
    );
    var after = before;
    try {
      after = await _asked(before, asked: asked);
    } finally {
      if (ref.mounted) state = after;
    }
  }

  Future<PhoneUpdateState> _asked(
    PhoneUpdateState before, {
    required bool asked,
  }) async {
    final prefs = ref.read(sharedPrefsProvider);
    final current = await ref.read(phoneVersionProvider.future);
    if (!ref.mounted) return before;
    final saved = _saved();
    final now = ref.read(clockProvider)().toUtc();
    // This run's own answer first: a reload of the preferences while they are
    // written drops the write from memory.
    final answered = before.checkedAt ?? readTime(saved['answeredAt']);
    final found = before.available ?? saved['latest'];
    PhoneUpdateState known(
      Object? latest, {
      required DateTime? checkedAt,
      required String? checkProblem,
      PhoneUpdatePhase phase = PhoneUpdatePhase.idle,
    }) {
      final version = latest is String ? parseReleaseVersion(latest) : null;
      return PhoneUpdateState(
        phase: phase,
        available: version != null && compareVersions(version, current) > 0
            ? version
            : null,
        checkedAt: checkedAt,
        checkProblem: checkProblem,
        problem: asked ? null : before.problem,
      );
    }

    final checked = readTime(saved['checkedAt']);
    final due =
        checked == null ||
        checked.isAfter(now) ||
        now.difference(checked) >= every;
    if (!asked && !due) {
      return known(
        found,
        checkedAt: answered,
        checkProblem: before.checkProblem,
      );
    }
    // What an earlier run found is there while GitHub is asked.
    state = known(
      found,
      checkedAt: answered,
      checkProblem: null,
      phase: PhoneUpdatePhase.checking,
    );
    final sync = ref.read(phoneSyncProvider);
    if (!await sync.reserveRequest()) {
      return known(
        found,
        checkedAt: answered,
        checkProblem: releaseCheckMessage(
          const ReleaseCheckException(ReleaseCheckFailure.rateLimited),
        ),
      );
    }
    if (!ref.mounted) return before;
    Object? latest = found;
    DateTime? answeredAt = answered;
    String? problem;
    try {
      final r = await checkLatestReleaseBounded(
        ref.read(httpClientProvider),
        owner: githubOwner,
        repo: githubRepo,
        now: now,
      );
      // A release may be for the PC alone.
      final ours = r != null && assetNamed(r, androidApkName(r.version)) != null
          ? r
          : null;
      if (ours != null && assetNamed(ours, checksumsAssetName) == null) {
        throw const ReleaseCheckException(ReleaseCheckFailure.incomplete);
      }
      _release = ours;
      latest = ours?.version;
      answeredAt = now;
    } on ReleaseCheckException catch (e) {
      problem = releaseCheckMessage(e);
      // The Gist is not asked for either while GitHub wants no request.
      if (e.kind == ReleaseCheckFailure.rateLimited) {
        await sync.block(e.retryAfter);
      }
    }
    await prefs.setString(
      phoneUpdateKey,
      jsonEncode({
        'checkedAt': now.toIso8601String(),
        'answeredAt': ?answeredAt?.toIso8601String(),
        'latest': latest,
      }),
    );
    return known(latest, checkedAt: answeredAt, checkProblem: problem);
  }

  /// Downloads the new version, checks it and opens Android's installer.
  /// When that installs it, this app ends. Before that [leave] asks for
  /// Android's leave to install apps, when the app has none.
  Future<void> install(Future<InstallLeave> Function() leave) async {
    if (state.busy) return;
    // Found by an earlier run: its files are not known any more.
    if (_release == null) await checkNow();
    final version = state.available;
    final release = _release;
    if (state.busy || version == null) return;
    if (release?.version != version) {
      // Told where the update was asked for.
      return _set(
        PhoneUpdatePhase.idle,
        available: version,
        problem: state.checkProblem,
      );
    }
    String? problem;
    // Busy from here on: no second question, no second download.
    _set(PhoneUpdatePhase.preparing, available: version);
    try {
      final file = File(await beginUpdate());
      try {
        switch (await leave()) {
          case InstallLeave.given:
            problem = await _install(release!, file);
          case InstallLeave.refused:
            problem = '이 앱의 설치를 허용해야 업데이트할 수 있어요';
          case InstallLeave.notNow:
        }
      } finally {
        await endUpdate();
      }
    } on PlatformException catch (e) {
      problem = e.code == 'busy' ? '이미 업데이트하는 중이에요' : '업데이트를 시작하지 못했어요';
    } on Exception catch (e) {
      problem = UpdateException.from(e).message;
    } finally {
      _set(PhoneUpdatePhase.idle, available: version, problem: problem);
    }
  }

  Future<String?> _install(ReleaseInfo release, File file) async {
    final version = release.version;
    _set(PhoneUpdatePhase.downloading, available: version);
    var shown = -1;
    final sha256 = await downloadVerified(
      ref.read(httpClientProvider),
      release,
      androidApkName(version),
      file,
      maxBytes: maxApkBytes,
      progress: (done, total) {
        final percent = done * 100 ~/ total;
        if (percent == shown) return;
        shown = percent;
        _set(
          PhoneUpdatePhase.downloading,
          available: version,
          progress: percent / 100,
        );
      },
    );
    if (!ref.mounted) return null;
    _set(PhoneUpdatePhase.installing, available: version);
    return installProblem(
      await installUpdate(version: version, sha256: sha256),
    );
  }
}

/// The user's answer to whether this app may install apps.
enum InstallLeave { given, refused, notNow }

/// What came of `UpdateInstaller.kt`; null when there is nothing to say.
String? installProblem(String result) => switch (result) {
  'installed' => null,
  'aborted' => '설치를 취소했어요',
  'blocked' => '휴대폰이 설치를 막았어요. 보안 설정을 확인해 주세요',
  'storage' => '저장 공간이 부족해서 설치하지 못했어요',
  'unreadable' => '받은 파일이 설치 파일이 아니라서 취소했어요',
  'package' => '받은 파일이 토큰모리가 아니라서 취소했어요',
  'changed' => '받은 파일이 확인한 것과 달라져서 취소했어요',
  'version' => '받은 파일의 버전이 릴리스와 달라서 취소했어요',
  'signer' => '받은 파일의 서명이 이 앱과 달라서 취소했어요',
  _ => '설치하지 못했어요',
};

/// The line below the version: what is going on or what came of it.
UpdateStatusLine phoneUpdateLine(PhoneUpdateState s, DateTime now) {
  UpdateStatusLine line(String key, String text, {bool problem = false}) =>
      (text: text, key: key, problem: problem);
  final checked = s.checkedAt;
  final ago = checked == null ? null : checkedAgo(checked, now);
  switch (s.phase) {
    case PhoneUpdatePhase.checking:
      return line('checking', '새 버전이 있는지 확인하는 중이에요');
    case PhoneUpdatePhase.preparing:
      return line('preparing', '업데이트를 준비하는 중이에요');
    case PhoneUpdatePhase.downloading:
      return line('downloading', '새 버전을 받는 중이에요 (${s.available})');
    case PhoneUpdatePhase.installing:
      return line('installing', '설치가 끝나면 앱이 닫혀요. 다시 열어 주세요');
    case PhoneUpdatePhase.idle:
      break;
  }
  if (s.problem case final problem?) {
    return line('problem', problem, problem: true);
  }
  if (s.checkProblem case final problem?) {
    return line(
      'unchecked',
      ago == null ? problem : '$problem · 마지막 확인 $ago',
      problem: true,
    );
  }
  if (s.available case final version?) {
    return line('offered', '새 버전이 있어요 ($version)');
  }
  return ago == null
      ? line('none', '아직 확인하지 않았어요')
      : line('latest', '최신 버전이에요 · $ago 확인');
}

UpdateButtonKind phoneUpdateButton(PhoneUpdateState s) => switch (s.phase) {
  PhoneUpdatePhase.checking => UpdateButtonKind.checking,
  PhoneUpdatePhase.preparing ||
  PhoneUpdatePhase.downloading => UpdateButtonKind.preparing,
  PhoneUpdatePhase.installing => UpdateButtonKind.installing,
  PhoneUpdatePhase.idle =>
    s.available == null ? UpdateButtonKind.check : UpdateButtonKind.install,
};

final phoneUpdateProvider = NotifierProvider<PhoneUpdate, PhoneUpdateState>(
  PhoneUpdate.new,
);
