import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../app_state.dart';
import '../settings.dart';
import '../shared/motion.dart';
import '../shared/theme.dart';
import 'updater.dart';

/// A verified download waiting to be swapped in (see [PreparedUpdate]).
const pendingUpdateKey = 'update.pending.v1';

/// Last version whose install failed; never installed automatically again.
const failedUpdateKey = 'update.failed.v1';

/// When GitHub last answered a check (UTC, ISO 8601).
const lastUpdateCheckKey = 'update.lastCheck.v1';

/// What the settings page says about a check that failed (A14): never
/// "up to date", never the address or the answer.
String releaseCheckMessage(ReleaseCheckException e) => switch (e.kind) {
  ReleaseCheckFailure.network => '인터넷에 연결할 수 없어 확인하지 못했어요',
  ReleaseCheckFailure.timeout => '응답이 늦어 확인하지 못했어요',
  ReleaseCheckFailure.rateLimited => '확인 요청이 잠시 제한돼 확인하지 못했어요',
  ReleaseCheckFailure.server => '업데이트 서버에 문제가 있어 확인하지 못했어요',
  ReleaseCheckFailure.badResponse => '응답을 읽지 못해 확인하지 못했어요',
  ReleaseCheckFailure.incomplete => '새 버전 파일이 아직 준비되지 않아 확인하지 못했어요',
};

enum UpdatePhase { idle, checking, downloading, ready, installing }

/// How often GitHub is asked for a new release (and once at start).
const updateCheckInterval = Duration(hours: 1);

/// No keyboard or mouse input for this long counts as away (widget mode).
const autoSwapIdle = Duration(minutes: 10);

/// How often a ready update looks again whether it may be swapped in.
const autoSwapRecheck = Duration(minutes: 1);

/// What the user has on screen.
enum AppView { hidden, widget, dashboard }

/// The view for the update policy, or null when no decision can be made:
/// the window is not attached yet, a mode switch runs, or it is hidden
/// only for that switch (not by the user to the tray, [trayHidden]).
AppView? appViewOf({
  required bool visible,
  required bool trayHidden,
  required bool switching,
  required WindowMode? mode,
}) {
  if (mode == null || switching) return null;
  if (!visible) return trayHidden ? AppView.hidden : null;
  return mode == WindowMode.widget ? AppView.widget : AppView.dashboard;
}

/// The argument the swap script passes to the new version so it opens in
/// [mode] ("" for none); see `resumeModeFromArgs`.
String resumeArgFor(WindowMode? mode) =>
    mode == null ? '' : '$resumeArgPrefix${mode.name}';

/// Whether the `auto` policy may swap in a ready update now: always while
/// hidden (tray); in widget mode only when the user has been away for
/// [autoSwapIdle] and no fullscreen app or presentation runs ([busy]);
/// never while the dashboard is open (its banner offers the update).
bool autoSwapAllowed(
  AppView view, {
  required Duration idle,
  required bool busy,
}) => switch (view) {
  AppView.hidden => true,
  AppView.widget => idle >= autoSwapIdle && !busy,
  AppView.dashboard => false,
};

/// The widget menu's and the tray menu's install item.
String updateMenuLabel(String version) => '업데이트 설치 ($version)';

/// What Mori says when the widget's update dot is clicked.
String updateMoriLine(String version) =>
    '새 버전 $version을 설치할 수 있어요 · 우클릭 메뉴에서 설치';

/// The version the widget offers to install (dot and menu item): a ready
/// download, or a release found while nothing runs. None when updating is
/// blocked here or that version failed to install before (the dashboard
/// banner still tells about it).
String? updateOffered(UpdateStatus s, {String? failedVersion}) {
  if (s.blocked != null) return null;
  final v = switch (s.phase) {
    UpdatePhase.ready => s.readyVersion,
    UpdatePhase.idle => s.available?.version,
    _ => null,
  };
  return v == null || v == failedVersion ? null : v;
}

@immutable
class UpdateStatus {
  final String? currentVersion;
  final ReleaseInfo? available;

  /// Why self-update is not possible here (dev build, read-only folder).
  final String? blocked;
  final UpdatePhase phase;

  /// Version of the prepared download while [phase] is ready.
  final String? readyVersion;

  /// A download or install that failed (also shown by the banner).
  final String? error;

  /// Why the last check failed (settings only; [releaseCheckMessage]).
  final String? checkFailure;

  /// When GitHub last answered a check, also from an earlier run.
  final DateTime? lastCheckedAt;

  /// Share of the update file downloaded (0..1) while [phase] is
  /// downloading, when known.
  final double? progress;

  const UpdateStatus({
    this.currentVersion,
    this.available,
    this.blocked,
    this.phase = UpdatePhase.idle,
    this.readyVersion,
    this.error,
    this.checkFailure,
    this.lastCheckedAt,
    this.progress,
  });

  bool get checking => phase == UpdatePhase.checking;
  bool get busy =>
      phase == UpdatePhase.downloading || phase == UpdatePhase.installing;

  UpdateStatus copyWith({
    String? currentVersion,
    ReleaseInfo? available,
    bool clearAvailable = false,
    String? blocked,
    UpdatePhase? phase,
    String? readyVersion,
    bool clearReady = false,
    String? error,
    bool clearError = false,
    String? checkFailure,
    bool clearCheckFailure = false,
    DateTime? lastCheckedAt,
    double? progress,
    bool clearProgress = false,
  }) => UpdateStatus(
    currentVersion: currentVersion ?? this.currentVersion,
    available: clearAvailable ? null : (available ?? this.available),
    blocked: blocked ?? this.blocked,
    phase: phase ?? this.phase,
    readyVersion: clearReady ? null : (readyVersion ?? this.readyVersion),
    error: clearError ? null : (error ?? this.error),
    checkFailure: clearCheckFailure
        ? null
        : (checkFailure ?? this.checkFailure),
    lastCheckedAt: lastCheckedAt ?? this.lastCheckedAt,
    progress: clearProgress ? null : (progress ?? this.progress),
  );
}

/// Owns the [Updater]: checks at start and every [updateCheckInterval] and
/// applies the update policy.
///
/// Downloading and swapping are separate steps. With the `auto` policy a
/// verified download is swapped in only when [autoSwapNow] allows it (see
/// [autoSwapAllowed]), asked again every [autoSwapRecheck] and right before
/// the swap script starts, or at the next start.
/// Otherwise the banner offers "설치 준비 완료". Only one check, download
/// or install runs at a time.
class UpdateNotifier extends Notifier<UpdateStatus> {
  Updater? _updater;
  Timer? _daily;
  Timer? _recheck;
  VoidCallback? _exit;
  PreparedUpdate? _prepared;

  /// Set once the app quits: nothing new starts, and an install that has
  /// not started the swap script yet gives up (see [stop]).
  bool _stopped = false;
  Future<bool>? _applying;

  /// Set by the app: true while the window is hidden (tray only).
  bool Function() isHidden = () => false;

  /// Set by the app: whether the `auto` policy may swap now (see
  /// [autoSwapAllowed]). Without it: only while hidden.
  late bool Function() autoSwapNow = () => isHidden();

  /// Set by the app: the window mode on screen, read at the moment the
  /// swap script starts (passed on to the new version, [resumeArgFor]).
  WindowMode? Function() currentMode = () => null;

  /// A ready update is waiting for [autoSwapNow].
  bool get recheckScheduled => _recheck != null;

  /// See [updateOffered].
  String? get offeredVersion =>
      updateOffered(state, failedVersion: _failedVersion());

  /// Set by the app: shows a system notification (used while hidden).
  Future<void> Function(String title, String body)? notify;

  @override
  UpdateStatus build() {
    ref.onDispose(() {
      _daily?.cancel();
      _stopRecheck();
    });
    final last = readStringPref(
      ref.read(sharedPrefsProvider),
      lastUpdateCheckKey,
    );
    return UpdateStatus(
      lastCheckedAt: last == null ? null : DateTime.tryParse(last)?.toLocal(),
    );
  }

  bool get _autoPolicy =>
      ref.read(settingsProvider).updatePolicy == UpdatePolicy.auto;

  /// Starts checking. `onReadyToExit` is called after the swap script
  /// started; the app must then exit. [afterUpdate]: this run was started
  /// by the swap script ([afterUpdateArg]), which waits for its
  /// confirmation.
  Future<void> start(
    Updater updater, {
    required VoidCallback onReadyToExit,
    bool afterUpdate = false,
  }) async {
    _updater = updater;
    _exit = onReadyToExit;
    state = state.copyWith(
      currentVersion: updater.currentVersion,
      blocked: updater.whyCannotInstall(),
    );
    _finishPreviousSwap(updater, afterUpdate: afterUpdate);
    _daily?.cancel();
    _daily = Timer.periodic(updateCheckInterval, (_) => checkNow());
    if (await _resumePending(updater)) return;
    unawaited(checkNow());
  }

  /// The app is quitting (by the user or for an update). Nothing new
  /// starts; an install that has not started the swap script yet gives up
  /// and keeps its download for the next start. Completes once such an
  /// install has settled, so the app does not exit halfway through it.
  Future<void> stop() async {
    _stopped = true;
    _daily?.cancel();
    _daily = null;
    _stopRecheck();
    await _applying;
  }

  /// Confirms a start by the swap script, reports a swap that failed (the
  /// script left a marker) and, unless a swap script still runs, removes
  /// what the last swap left behind.
  void _finishPreviousSwap(Updater u, {required bool afterUpdate}) {
    try {
      if (afterUpdate) u.confirmStarted();
      final failed = u.takeFailedVersion();
      if (failed != null) {
        _recordFailure(failed);
        state = state.copyWith(
          error: '업데이트 실패: $failed 버전으로 바꾸지 못해서 이전 버전으로 다시 켰어요',
        );
      }
      if (!u.swapInProgress()) u.cleanUpAfterSwap(keepBackup: failed != null);
    } on FileSystemException catch (e) {
      stderr.writeln(
        'update: cleanup after swap failed (${e.osError?.errorCode})',
      );
    }
  }

  /// "At next start": a download verified in an earlier run is ready again
  /// and goes through the same policy ([maybeProceed]). Returns true when
  /// it was restored (no new check is needed).
  Future<bool> _resumePending(Updater u) async {
    final prefs = ref.read(sharedPrefsProvider);
    final raw = readStringPref(prefs, pendingUpdateKey);
    if (raw == null) return false;
    await prefs.remove(pendingUpdateKey);
    PreparedUpdate? pending;
    try {
      pending = PreparedUpdate.fromJson(jsonDecode(raw));
    } on FormatException {
      pending = null;
    }
    if (pending == null) return false;
    final usable =
        u.isNewer(pending.version) &&
        state.blocked == null &&
        _autoPolicy &&
        pending.version != _failedVersion();
    if (!usable) {
      _discard(u, pending);
      return false;
    }
    _prepared = pending;
    state = state.copyWith(
      phase: UpdatePhase.ready,
      readyVersion: pending.version,
    );
    // The same rule as a download of this run: swapped only when
    // [autoSwapNow] allows it, else offered and looked at again.
    maybeProceed();
    return true;
  }

  Future<void> checkNow() async {
    final u = _updater;
    if (u == null || _stopped || state.phase != UpdatePhase.idle) return;
    // An error (also "the last swap failed") stays until a new download or
    // install starts, so a background check does not hide it.
    state = state.copyWith(phase: UpdatePhase.checking);
    final ReleaseInfo? r;
    try {
      r = await u.check();
    } on Object catch (e) {
      // Whatever went wrong, the check is over (a later one must run).
      // What was found before stays offered; only the settings say so.
      if (e is! ReleaseCheckException) {
        stderr.writeln('update: check failed (${e.runtimeType})');
      }
      state = state.copyWith(
        phase: UpdatePhase.idle,
        checkFailure: e is ReleaseCheckException
            ? releaseCheckMessage(e)
            : '업데이트를 확인하지 못했어요',
      );
      maybeProceed();
      return;
    }
    final at = ref.read(clockProvider)();
    state = state.copyWith(
      phase: UpdatePhase.idle,
      available: r,
      clearAvailable: r == null,
      clearCheckFailure: true,
      lastCheckedAt: at,
    );
    unawaited(
      ref
          .read(sharedPrefsProvider)
          .setString(lastUpdateCheckKey, at.toUtc().toIso8601String()),
    );
    maybeProceed();
  }

  /// Re-evaluates the policy; the app calls this when the window is hidden
  /// or shown and when the policy changes.
  void maybeProceed() {
    final s = state;
    switch (s.phase) {
      case UpdatePhase.ready:
        if (!_autoPolicy || _stopped) {
          _stopRecheck();
        } else if (autoSwapNow()) {
          _stopRecheck();
          unawaited(_apply(auto: true));
        } else {
          _startRecheck();
        }
      case UpdatePhase.idle:
        _stopRecheck();
        final r = s.available;
        if (r == null || s.blocked != null || !_autoPolicy) return;
        if (r.version == _failedVersion()) return;
        unawaited(_prepare(r, auto: true));
      case UpdatePhase.checking ||
          UpdatePhase.downloading ||
          UpdatePhase.installing:
        return;
    }
  }

  /// Debug builds only ([debugUpdateReady]): [version] shown as a ready
  /// download with no updater behind it, so installing does nothing.
  void debugShowReady(String version, String current) {
    if (!kDebugMode) return;
    state = UpdateStatus(
      currentVersion: current,
      phase: UpdatePhase.ready,
      readyVersion: version,
    );
  }

  /// The banner button: downloads if needed and installs now.
  Future<void> installNow() async {
    final s = state;
    if (s.phase == UpdatePhase.ready) {
      await _apply(auto: false);
      return;
    }
    final r = s.available;
    if (s.phase != UpdatePhase.idle || r == null || s.blocked != null) return;
    if (await _prepare(r, auto: false)) await _apply(auto: false);
  }

  void _startRecheck() =>
      _recheck ??= Timer.periodic(autoSwapRecheck, (_) => maybeProceed());

  void _stopRecheck() {
    _recheck?.cancel();
    _recheck = null;
  }

  Future<bool> _prepare(ReleaseInfo r, {required bool auto}) async {
    final u = _updater;
    if (u == null) return false;
    state = state.copyWith(
      phase: UpdatePhase.downloading,
      clearError: true,
      clearProgress: true,
    );
    try {
      final prepared = await u.prepare(r, progress: _onProgress);
      _prepared = prepared;
      await ref
          .read(sharedPrefsProvider)
          .setString(pendingUpdateKey, jsonEncode(prepared.toJson()));
      state = state.copyWith(
        phase: UpdatePhase.ready,
        readyVersion: prepared.version,
        clearProgress: true,
      );
    } on Exception catch (e) {
      _fail(r.version, UpdateException.from(e));
      return false;
    }
    if (auto) maybeProceed();
    return true;
  }

  /// Swaps in the prepared update. Right before the script starts, a quit
  /// ([stop]) and, with [auto], the policy and the hidden window are
  /// checked again.
  Future<bool> _apply({required bool auto}) {
    final f = _applyNow(auto: auto);
    _applying = f;
    return f;
  }

  Future<bool> _applyNow({required bool auto}) async {
    final u = _updater;
    final prepared = _prepared;
    if (u == null ||
        prepared == null ||
        _stopped ||
        state.phase != UpdatePhase.ready) {
      return false;
    }
    state = state.copyWith(phase: UpdatePhase.installing, clearError: true);
    try {
      final started = await u.apply(
        prepared,
        stillWanted: () => !_stopped && (!auto || _autoPolicy && autoSwapNow()),
        resumeArg: () => resumeArgFor(currentMode()),
      );
      if (!started) {
        state = state.copyWith(phase: UpdatePhase.ready);
        // Declined at the last moment (input, shown again): look later.
        if (auto && !_stopped) _startRecheck();
        // Kept for later, or for the next start after a quit.
        await ref
            .read(sharedPrefsProvider)
            .setString(pendingUpdateKey, jsonEncode(prepared.toJson()));
        return false;
      }
      await ref.read(sharedPrefsProvider).remove(pendingUpdateKey);
      _prepared = null;
      _exit?.call();
      return true;
    } on Exception catch (e) {
      _discard(u, prepared);
      _prepared = null;
      await ref.read(sharedPrefsProvider).remove(pendingUpdateKey);
      _fail(prepared.version, UpdateException.from(e));
      return false;
    }
  }

  /// Download progress, passed on in whole percents (not per chunk).
  void _onProgress(int done, int total) {
    if (state.phase != UpdatePhase.downloading || total <= 0) return;
    final share = (done * 100 ~/ total).clamp(0, 100) / 100;
    if (share != state.progress) state = state.copyWith(progress: share);
  }

  void _fail(String version, UpdateException e) {
    _recordFailure(version);
    state = state.copyWith(
      phase: UpdatePhase.idle,
      clearReady: true,
      clearProgress: true,
      error: e.message,
    );
    if (isHidden()) unawaited(notify?.call('토큰모리 업데이트 실패', e.message));
  }

  void _discard(Updater u, PreparedUpdate p) {
    try {
      u.discard(p);
    } on FileSystemException catch (e) {
      stderr.writeln(
        'update: could not remove download (${e.osError?.errorCode})',
      );
    } on StateError catch (e) {
      stderr.writeln('update: ${e.message}');
    }
  }

  String? _failedVersion() =>
      readStringPref(ref.read(sharedPrefsProvider), failedUpdateKey);

  void _recordFailure(String version) => unawaited(
    ref.read(sharedPrefsProvider).setString(failedUpdateKey, version),
  );
}

final updateProvider = NotifierProvider<UpdateNotifier, UpdateStatus>(
  UpdateNotifier.new,
);

/// Dashboard banner for an available update; empty when there is none.
/// Whether [UpdateBanner] shows anything for [s].
bool bannerShown(UpdateStatus s) =>
    s.phase != UpdatePhase.idle && s.phase != UpdatePhase.checking ||
    s.error != null ||
    s.available != null;

/// Update notice under the dashboard header. Grows open (height 0→its own,
/// then the content fades in) and closes the same way; text and button
/// changes cross-fade. A busy phase turns a small arc (a still hourglass
/// under reduced motion).
class UpdateBanner extends ConsumerWidget {
  const UpdateBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(updateProvider);
    final r = s.available;
    String? text;
    String? action;
    switch (s.phase) {
      case UpdatePhase.ready:
        text = '새 버전 ${s.readyVersion} 설치 준비 완료';
        action = '다시 시작해 업데이트';
      case UpdatePhase.downloading:
        text = '새 버전 ${r?.version ?? ''} 내려받는 중…';
      case UpdatePhase.installing:
        text = '새 버전 설치 중…';
      case UpdatePhase.idle || UpdatePhase.checking:
        if (s.error != null) {
          text = s.error!;
        } else if (r == null) {
          text = null;
        } else if (s.blocked != null) {
          text = '새 버전 ${r.version}이 있어요. ${s.blocked}';
        } else {
          text = '새 버전 ${r.version}이 있어요';
          action = '지금 업데이트';
        }
    }
    final palette = TokPalette.of(context);
    final reduced = Motion.reduced(context);
    Widget content = const SizedBox(width: double.infinity, height: 0);
    if (text != null) {
      content = Padding(
        key: ValueKey('$text|$action|${s.busy}'),
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: TokColors.accent.withValues(alpha: 0.16),
            borderRadius: BorderRadius.circular(12),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
              child: Row(
                children: [
                  const Icon(Icons.system_update_alt_rounded, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      text,
                      style: TextStyle(
                        fontSize: 13,
                        height: 18 / 13,
                        color: palette.text,
                      ),
                    ),
                  ),
                  if (action != null)
                    TextButton(
                      onPressed: () =>
                          ref.read(updateProvider.notifier).installNow(),
                      child: Text(action),
                    )
                  else if (s.busy)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: reduced
                          ? const Icon(Icons.hourglass_empty_rounded, size: 16)
                          : const SizedBox.square(
                              dimension: 16,
                              child: RepaintBoundary(
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return ClipRect(
      child: AnimatedSize(
        duration: Motion.of(context, Motion.base),
        reverseDuration: Motion.of(context, Motion.fast),
        curve: Motion.enter,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: Motion.of(context, Motion.fast),
          switchInCurve: Motion.blend,
          switchOutCurve: Motion.blend,
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [
              // Leaving content never catches clicks.
              for (final p in previous) IgnorePointer(child: p),
              ?current,
            ],
          ),
          child: content,
        ),
      ),
    );
  }
}

/// What the settings page's one update button does.
enum UpdateButtonKind { check, checking, preparing, install, installing }

/// The button for [s]; [offered] is [UpdateNotifier.offeredVersion]: a
/// release found but not downloaded is installed by the same path as the
/// menus' "업데이트 설치".
UpdateButtonKind updateButtonFor(UpdateStatus s, {String? offered}) =>
    switch (s.phase) {
      UpdatePhase.checking => UpdateButtonKind.checking,
      UpdatePhase.downloading => UpdateButtonKind.preparing,
      UpdatePhase.installing => UpdateButtonKind.installing,
      UpdatePhase.ready => UpdateButtonKind.install,
      UpdatePhase.idle =>
        offered != null ? UpdateButtonKind.install : UpdateButtonKind.check,
    };

String updateButtonLabel(UpdateButtonKind k) => switch (k) {
  UpdateButtonKind.check => '업데이트 확인',
  UpdateButtonKind.checking => '확인 중',
  UpdateButtonKind.preparing => '준비 중',
  UpdateButtonKind.install => '업데이트 하기',
  UpdateButtonKind.installing => '설치 중',
};

/// "3시간 전" for the last successful check.
String _checkedAgo(DateTime at, DateTime now) {
  final ago = now.difference(at);
  if (ago < const Duration(minutes: 1)) return '방금';
  if (ago < const Duration(hours: 1)) return '${ago.inMinutes}분 전';
  if (ago < const Duration(days: 1)) return '${ago.inHours}시간 전';
  return '${ago.inDays}일 전';
}

/// The line under the version: [text] to show, [key] that changes only
/// when the meaning does (the line fades then, not on every percent or
/// minute), and whether it reports a [problem].
typedef UpdateStatusLine = ({String text, String key, bool problem});

UpdateStatusLine updateStatusLine(
  UpdateStatus s, {
  String? offered,
  required DateTime now,
}) {
  UpdateStatusLine line(String key, String text, {bool problem = false}) =>
      (text: text, key: key, problem: problem);
  switch (s.phase) {
    case UpdatePhase.checking:
      return line('checking', '새 버전이 있는지 확인하는 중이에요');
    case UpdatePhase.downloading:
      final v = s.available?.version;
      final p = s.progress;
      return line(
        'preparing',
        '새 버전 ${v ?? ''} 준비 중'
            '${p == null ? '' : ' · ${(p * 100).round()}%'}',
      );
    case UpdatePhase.installing:
      return line('installing', '새 버전으로 바꾸는 중이에요');
    case UpdatePhase.ready:
      return line('ready', '새 버전 ${s.readyVersion} 설치 준비 완료');
    case UpdatePhase.idle:
      break;
  }
  if (s.error != null) return line('error', s.error!, problem: true);
  if (offered != null) return line('offered', '새 버전 $offered이 있어요');
  final last = s.lastCheckedAt;
  if (s.checkFailure != null) {
    return line(
      'failed',
      last == null
          ? s.checkFailure!
          : '${s.checkFailure} · 마지막 확인 ${_checkedAgo(last, now)}',
      problem: true,
    );
  }
  final r = s.available;
  if (r != null) {
    return line(
      'found',
      s.blocked == null
          ? '새 버전 ${r.version}이 있어요'
          : '새 버전 ${r.version}이 있어요 · ${s.blocked}',
    );
  }
  if (last != null) {
    return line('latest', '최신 버전이에요 · ${_checkedAgo(last, now)} 확인');
  }
  return line('none', '');
}

/// Version line and the update button for the settings page. The button
/// follows the update state: 업데이트 확인 → 확인 중 → 준비 중 → 업데이트
/// 하기 (or back, with the reason underneath). Its label cross-fades and
/// its width eases to the new label; the line underneath fades. The row
/// keeps its height in every state; nothing animates while it rests.
class UpdateSettingsTile extends ConsumerWidget {
  const UpdateSettingsTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(updateProvider);
    final notifier = ref.read(updateProvider.notifier);
    final offered = s.phase == UpdatePhase.idle
        ? notifier.offeredVersion
        : null;
    final kind = updateButtonFor(s, offered: offered);
    final now = ref.watch(nowProvider);
    final line = updateStatusLine(s, offered: offered, now: now);
    final palette = TokPalette.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final lineHeight = scaler.scale(18);
    final VoidCallback? onPressed = switch (kind) {
      UpdateButtonKind.check => notifier.checkNow,
      UpdateButtonKind.install => notifier.installNow,
      _ => null,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SizedBox(
        // Two lines of text or the button, whichever is taller; the same
        // in every state.
        height: math.max(2 * lineHeight + 2, 40),
        child: Row(
          children: [
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '현재 버전 ${s.currentVersion ?? '-'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  SizedBox(
                    height: lineHeight,
                    child: AnimatedSwitcher(
                      duration: Motion.of(context, Motion.base),
                      switchInCurve: Motion.enter,
                      switchOutCurve: Motion.blend,
                      layoutBuilder: (current, previous) => Stack(
                        alignment: Alignment.centerLeft,
                        children: [
                          for (final p in previous) ExcludeSemantics(child: p),
                          ?current,
                        ],
                      ),
                      child: Text(
                        line.text,
                        key: ValueKey(line.key),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 18 / 12,
                          color: line.problem
                              ? TokColors.red
                              : palette.mutedText,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            _UpdateButton(
              kind: kind,
              progress: kind == UpdateButtonKind.preparing ? s.progress : null,
              onPressed: onPressed,
            ),
          ],
        ),
      ),
    );
  }
}

/// The animated button of [UpdateSettingsTile].
class _UpdateButton extends StatefulWidget {
  const _UpdateButton({
    required this.kind,
    required this.progress,
    required this.onPressed,
  });

  final UpdateButtonKind kind;
  final double? progress;
  final VoidCallback? onPressed;

  /// The same feel as ChoiceBar's thumb.
  static const morph = Duration(milliseconds: 190);
  static const pulse = Duration(milliseconds: 420);

  @override
  State<_UpdateButton> createState() => _UpdateButtonState();
}

class _UpdateButtonState extends State<_UpdateButton>
    with SingleTickerProviderStateMixin {
  // Runs once when the button becomes "업데이트 하기"; idle otherwise.
  late final _pulse = AnimationController(
    vsync: this,
    duration: _UpdateButton.pulse,
  );

  @override
  void didUpdateWidget(_UpdateButton old) {
    super.didUpdateWidget(old);
    if (widget.kind == UpdateButtonKind.install &&
        old.kind != UpdateButtonKind.install &&
        !Motion.reduced(context)) {
      _pulse.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final kind = widget.kind;
    final install = kind == UpdateButtonKind.install;
    final busy =
        kind == UpdateButtonKind.checking ||
        kind == UpdateButtonKind.preparing ||
        kind == UpdateButtonKind.installing;
    final reduced = Motion.reduced(context);
    final morph = Motion.of(context, _UpdateButton.morph);
    final fg = install ? TokColors.onAccent : null;
    // Reduced motion: a still hourglass, like the dashboard banner.
    final Widget lead = busy && reduced
        ? const Icon(Icons.hourglass_empty_rounded, size: 16)
        : busy
        ? SizedBox.square(
            dimension: 14,
            child: RepaintBoundary(
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.mutedText,
              ),
            ),
          )
        : Icon(
            install ? Icons.system_update_alt_rounded : Icons.refresh_rounded,
            size: 16,
          );
    final label = Row(
      key: ValueKey(kind),
      mainAxisSize: MainAxisSize.min,
      children: [lead, const SizedBox(width: 6), Text(updateButtonLabel(kind))],
    );
    final progress = widget.progress;
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: install ? TokColors.accent : Colors.transparent),
      duration: morph,
      curve: Motion.enter,
      builder: (context, fill, child) => AnimatedBuilder(
        key: const ValueKey('update-pulse'),
        animation: _pulse,
        builder: (context, child) => Transform.scale(
          // One gentle swell and back.
          scale: 1 + 0.05 * math.sin(math.pi * _pulse.value),
          child: child,
        ),
        child: Stack(
          children: [
            OutlinedButton(
              key: const ValueKey('update-button'),
              onPressed: widget.onPressed,
              style: OutlinedButton.styleFrom(
                backgroundColor: fill,
                foregroundColor: fg,
                disabledForegroundColor: palette.mutedText,
                side: install
                    ? BorderSide(color: fill ?? TokColors.accent)
                    : null,
              ),
              child: reduced
                  // States switch directly (AnimatedSize cannot run at
                  // zero duration).
                  ? label
                  : AnimatedSize(
                      duration: morph,
                      curve: Motion.enter,
                      child: AnimatedSwitcher(
                        duration: morph,
                        switchInCurve: Motion.enter,
                        switchOutCurve: Motion.blend,
                        // The new label alone sets the size, so the width
                        // eases while the labels cross-fade; the old one
                        // is clipped by AnimatedSize.
                        layoutBuilder: (current, previous) => Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.center,
                          children: [
                            // Fading out: not read out, not clickable.
                            for (final p in previous)
                              Positioned.fill(
                                child: ExcludeSemantics(
                                  child: OverflowBox(
                                    maxWidth: double.infinity,
                                    child: p,
                                  ),
                                ),
                              ),
                            ?current,
                          ],
                        ),
                        child: label,
                      ),
                    ),
            ),
            if (progress != null)
              Positioned(
                left: 10,
                right: 10,
                bottom: 4,
                height: 2,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(1),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: progress),
                    duration: morph,
                    curve: Motion.enter,
                    builder: (context, v, _) => LinearProgressIndicator(
                      value: v,
                      semanticsLabel: '내려받기',
                      semanticsValue: '${(progress * 100).round()}%',
                      minHeight: 2,
                      color: TokColors.accent,
                      backgroundColor: palette.track,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
