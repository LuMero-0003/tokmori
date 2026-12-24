import 'dart:async';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'app_state.dart';
import 'settings.dart';

/// Writes the sync Gist. Unless `main` gives the real one, `gh` counts as
/// not installed: a test or a debug run never reaches an account.
final gistClientProvider = Provider<GistClient>(
  (ref) => GistClient(run: _noGh),
);

Future<ProcessOutput> _noGh(
  String executable,
  List<String> args, {
  Duration timeout = Duration.zero,
  Map<String, String>? environment,
  String? stdin,
  String? workingDirectory,
  bool Function(String line)? stopWhen,
  bool Function(String name)? keepVariable,
}) async => throw ExecutableNotFound(executable);

/// Whether the link is read from and kept in the settings. Off for sample
/// data, which neither shows nor changes the user's own link.
final mobileLinkSavedProvider = Provider<bool>((ref) => true);

/// Makes the upload policy of a link. Tests give theirs a fake time.
final uploadPolicyProvider = Provider<UploadPolicy Function()>(
  (ref) => UploadPolicy.new,
);

enum LinkWork { linking, unlinking }

@immutable
class MobileLinkState {
  const MobileLinkState({
    this.gistId,
    this.work,
    this.uploadedAt,
    this.failure,
  });

  /// The linked Gist; null while not linked. An address, not a secret, but
  /// never put in the diagnostics or a log.
  final String? gistId;
  final LinkWork? work;

  /// UTC, the latest upload of this run that worked.
  final DateTime? uploadedAt;

  /// Why the latest upload (or linking) failed; null after one that
  /// worked.
  final GistFailure? failure;
}

/// The link to the phone: creates and deletes the Gist when the user asks,
/// and in between uploads what [onSnapshots] brings, when [UploadPolicy]
/// says so. Not linked, it does nothing at all.
class MobileLink extends Notifier<MobileLinkState> {
  late UploadPolicy _policy;
  Map<ProviderId, ProviderSnapshot> _snaps = const {};
  Timer? _timer;
  bool _stopped = false;

  /// The linking or the upload under way.
  Future<void> _running = Future.value();

  @override
  MobileLinkState build() {
    ref.onDispose(() {
      _stopped = true;
      _timer?.cancel();
    });
    _policy = ref.read(uploadPolicyProvider)();
    return MobileLinkState(
      gistId: ref.read(mobileLinkSavedProvider)
          ? ref.read(settingsProvider).mobileGistId
          : null,
    );
  }

  /// Every new map of the enabled services' snapshots.
  void onSnapshots(Map<ProviderId, ProviderSnapshot> snaps) {
    _snaps = snaps;
    if (state.gistId == null && state.work == null) return;
    _policy.onSnapshots(snaps);
    _schedule();
  }

  String _payload() => SyncPayload.of(
    _snaps.values,
    uploadedAt: ref.read(clockProvider)(),
  ).encode();

  void _schedule() {
    _timer?.cancel();
    _timer = null;
    if (_stopped || state.gistId == null || state.work != null) return;
    final due = _policy.dueIn;
    if (due == null) return;
    _timer = Timer(due, () {
      // The policy's clock decides, not the timer's.
      if (_policy.dueIn == Duration.zero) {
        _running = _upload();
      } else {
        _schedule();
      }
    });
  }

  Future<void> _upload() async {
    final id = state.gistId!;
    _policy.started();
    final at = ref.read(clockProvider)().toUtc();
    final r = await ref.read(gistClientProvider).update(id, _payload());
    if (!ref.mounted) return;
    _finish(r, at);
    _schedule();
  }

  void _finish(GistResult r, DateTime at) {
    switch (r) {
      case GistOk(:final id):
        _policy.succeeded();
        state = MobileLinkState(
          gistId: id,
          // Unlinking may wait for this upload.
          work: state.work,
          uploadedAt: at,
        );
      case GistFailed(:final reason):
        _policy.failed();
        state = MobileLinkState(
          gistId: state.gistId,
          work: state.work,
          uploadedAt: state.uploadedAt,
          failure: reason,
        );
    }
  }

  /// Creates the Gist with the current values.
  Future<void> link() async {
    if (state.gistId != null || state.work != null || _stopped) return;
    await (_running = _link());
  }

  Future<void> _link() async {
    state = const MobileLinkState(work: LinkWork.linking);
    _snaps = ref.read(snapshotsProvider).value ?? _snaps;
    _policy = ref.read(uploadPolicyProvider)()
      ..onSnapshots(_snaps)
      ..started();
    final at = ref.read(clockProvider)().toUtc();
    final r = await ref.read(gistClientProvider).create(_payload());
    if (!ref.mounted) return;
    _finish(r, at);
    state = MobileLinkState(
      gistId: state.gistId,
      uploadedAt: state.uploadedAt,
      failure: state.failure,
    );
    if (state.gistId case final id?) await _save(id);
    if (ref.mounted) _schedule();
  }

  Future<void> _save(String? id) async {
    if (!ref.read(mobileLinkSavedProvider)) return;
    await ref
        .read(settingsProvider.notifier)
        .update((s) => s.copyWith(mobileGistId: id));
  }

  /// Deletes the Gist and forgets it. When it could not be deleted the
  /// link stays as it was, and the reason is returned.
  Future<GistFailure?> unlink() async {
    final id = state.gistId;
    if (id == null || state.work != null || _stopped) return null;
    _timer?.cancel();
    state = MobileLinkState(
      gistId: id,
      work: LinkWork.unlinking,
      uploadedAt: state.uploadedAt,
      failure: state.failure,
    );
    await _running;
    if (!ref.mounted) return null;
    final r = await ref.read(gistClientProvider).delete(id);
    if (!ref.mounted) return null;
    var failure = r is GistFailed ? r.reason : null;
    if (failure == GistFailure.gone) {
      // GitHub also says "not found" about another account's Gist (gh was
      // switched): it is gone only when the phone cannot read it either.
      final read = await GistReader(client: ref.read(httpClientProvider))
          .read(id);
      if (!ref.mounted) return null;
      if (read case GistReadFailed(reason: GistFailure.gone)) failure = null;
    }
    if (failure != null) {
      state = MobileLinkState(
        gistId: id,
        uploadedAt: state.uploadedAt,
        failure: state.failure,
      );
      _schedule();
      return failure;
    }
    state = const MobileLinkState();
    await _save(null);
    return null;
  }

  /// The user fixed what failed: no waiting for the backoff.
  void retry() {
    _policy.retrySoon();
    _schedule();
  }

  /// For quitting: no upload starts any more. A Gist being created is
  /// waited for (not long), or its address would be lost while it exists.
  Future<void> stop() async {
    _stopped = true;
    _timer?.cancel();
    if (state.work == LinkWork.linking) {
      await _running.timeout(const Duration(seconds: 5), onTimeout: () {});
    }
  }
}

final mobileLinkProvider = NotifierProvider<MobileLink, MobileLinkState>(
  MobileLink.new,
);

/// What went wrong with the Gist and what to do about it; [command] is to
/// be run in a terminal.
typedef GistFailureCopy = ({String title, String detail, String? command});

GistFailureCopy gistFailureCopy(GistFailure f) => switch (f) {
  GistFailure.ghMissing => (
    title: 'GitHub CLI(gh)를 찾지 못했어요',
    detail: 'cli.github.com에서 설치하고 로그인한 뒤 토큰모리를 다시 켜 주세요',
    command: null,
  ),
  GistFailure.notLoggedIn => (
    title: 'GitHub CLI(gh)에 로그인해 주세요',
    detail: '터미널에서 아래 명령을 실행해 주세요',
    command: 'gh auth login',
  ),
  GistFailure.missingScope => (
    title: 'gh에 Gist 권한이 없어요',
    detail: '터미널에서 아래 명령을 실행해 주세요',
    command: 'gh auth refresh -s gist',
  ),
  GistFailure.gone => (
    title: '연결된 Gist를 찾지 못했어요',
    detail:
        '지워졌거나 gh의 GitHub 계정이 바뀌었어요. 연결할 때 쓴 계정으로 바꾸거나, '
        '연결을 해제하고 다시 연결해 주세요',
    command: null,
  ),
  GistFailure.rateLimited => (
    title: 'GitHub 요청이 잠시 제한됐어요',
    detail: '잠시 후 자동으로 다시 시도해요',
    command: null,
  ),
  GistFailure.network => (
    title: 'GitHub에 연결하지 못했어요',
    detail: '인터넷 연결을 확인해 주세요',
    command: null,
  ),
  GistFailure.unknown => (
    title: 'GitHub에 올리지 못했어요',
    detail: 'gh를 최신 버전으로 업데이트하고 다시 시도해 주세요',
    command: null,
  ),
};
