import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'app_state.dart';
import 'settings.dart';

/// Writes the sync Gist. Unless `main` gives the real one, `gh` counts as
/// not installed: a test or a debug run never reaches an account.
final gistClientProvider = Provider<GistClient>(
  (ref) => const GistClient(run: _noGh),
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

/// Whether the link is read from and kept on disk. Off for sample data,
/// which neither shows nor changes the user's own link.
final mobileLinkSavedProvider = Provider<bool>((ref) => true);

/// Under which key: a debug run with the real `gh` has its own.
final mobileLinkKeyProvider = Provider<String>(
  (ref) => MobileLinkRecord.prefsKey,
);

/// Makes the upload policy of a link that uploaded `last`. Tests give
/// theirs a fake time.
final uploadPolicyProvider =
    Provider<UploadPolicy Function(UploadRecord last, DateTime now)>(
      (ref) =>
          (last, now) => UploadPolicy(last: last, now: now),
    );

/// Where a link stands. Written to disk before the step it names begins,
/// so a quit or a lost answer in between is made up for later.
enum LinkPhase {
  /// The Gist is being created, or may have been.
  creating,
  linked,

  /// The Gist is to be deleted; nothing is uploaded any more.
  unlinking,
}

/// The link as kept on disk.
@immutable
class MobileLinkRecord {
  const MobileLinkRecord({
    required this.phase,
    required this.marker,
    this.gistId,
    this.uploads = const UploadRecord(),
  });

  final LinkPhase phase;

  /// The mark in the Gist's payload that proves it is this link's.
  final String marker;

  /// Always there while [LinkPhase.linked].
  final String? gistId;
  final UploadRecord uploads;

  static const prefsKey = 'mobile_link_v1';

  Map<String, Object> toJson() => {
    'phase': phase.name,
    'marker': marker,
    'gistId': ?gistId,
    'uploads': uploads.toJson(),
  };

  /// Null when there is no (readable) link.
  static MobileLinkRecord? read(
    SharedPreferences prefs,
    DateTime now, {
    String key = prefsKey,
  }) {
    final Object? json;
    try {
      json = jsonDecode(readStringPref(prefs, key) ?? 'null');
    } on FormatException {
      return null;
    }
    if (json case {'phase': final String phase, 'marker': final String marker}
        when isGistMarker(marker)) {
      final id = json['gistId'];
      final known = LinkPhase.values.asNameMap()[phase];
      if (known == null || id is! String?) return null;
      if (id == null ? known == LinkPhase.linked : !isGistId(id)) return null;
      return MobileLinkRecord(
        phase: known,
        marker: marker,
        gistId: id,
        // Only when to upload next hangs on it.
        uploads:
            UploadRecord.fromJson(json['uploads'], now: now) ??
            const UploadRecord(),
      );
    }
    return null;
  }
}

@immutable
class MobileLinkState {
  const MobileLinkState({
    this.phase,
    this.gistId,
    this.busy = false,
    this.uploadedAt,
    this.failure,
    this.unsaved = false,
  });

  /// Null while not linked.
  final LinkPhase? phase;

  /// The linked Gist. An address, not a secret, but never put in the
  /// diagnostics or a log.
  final String? gistId;

  /// The Gist is being created or deleted right now.
  final bool busy;

  /// UTC, the latest upload that worked.
  final DateTime? uploadedAt;

  /// Why the latest step failed; null after one that worked.
  final GistFailure? failure;

  /// The link could not be written to disk.
  final bool unsaved;
}

/// The link to the phone: creates and deletes the Gist when the user asks,
/// and in between uploads what [onSnapshots] brings, when [UploadPolicy]
/// says so. Not linked, it does nothing at all.
class MobileLink extends Notifier<MobileLinkState> {
  MobileLinkRecord? _record;
  late UploadPolicy _policy;
  Map<ProviderId, ProviderSnapshot> _snaps = const {};

  Timer? _timer;
  bool _stopped = false;

  /// No uploads until the user tries again: the Gist is not ours.
  bool _halted = false;
  int _deleteFailures = 0;

  /// The step under way.
  Future<void> _running = Future.value();

  /// The latest write to disk; each waits for the one before.
  Future<bool> _saving = Future.value(true);

  /// The disk refused the latest state of the link.
  bool _unsaved = false;

  @override
  MobileLinkState build() {
    ref.onDispose(() {
      _stopped = true;
      _timer?.cancel();
    });
    ref.listen(settingsProvider.select((s) => s.enabled), (_, _) => _observe());
    final now = _now();
    _record = ref.read(mobileLinkSavedProvider)
        ? MobileLinkRecord.read(
            ref.read(sharedPrefsProvider),
            now,
            key: ref.read(mobileLinkKeyProvider),
          )
        : null;
    _policy = _newPolicy(_record?.uploads ?? const UploadRecord());
    return _view();
  }

  DateTime _now() => ref.read(clockProvider)().toUtc();

  UploadPolicy _newPolicy(UploadRecord last) =>
      ref.read(uploadPolicyProvider)(last, _now());

  MobileLinkState _view({bool busy = false, GistFailure? failure}) =>
      MobileLinkState(
        phase: _record?.phase,
        gistId: _record?.gistId,
        busy: busy,
        uploadedAt: _record?.uploads.payload?.uploadedAt,
        failure: failure,
        unsaved: _unsaved,
      );

  /// At the start of the app: goes on with what the last run left undone.
  void resume() {
    _observe();
    switch (_record?.phase) {
      case LinkPhase.creating:
        _step(_findCreated);
      case LinkPhase.unlinking:
        _step(_delete);
      case LinkPhase.linked || null:
    }
  }

  /// Every new map of the enabled services' snapshots.
  void onSnapshots(Map<ProviderId, ProviderSnapshot> snaps) {
    _snaps = snaps;
    _observe();
  }

  void _observe() {
    if (_record?.phase != LinkPhase.linked) return;
    _policy.onSnapshots(_snaps, enabled: ref.read(settingsProvider).enabled);
    _schedule();
  }

  void _schedule() {
    if (_stopped || _halted || _record?.phase != LinkPhase.linked) return;
    _timer?.cancel();
    final due = _policy.dueIn;
    if (due == null) return;
    _timer = Timer(due, () {
      // The policy's clock decides, not the timer's.
      if (_policy.dueIn == Duration.zero) {
        _step(_upload);
      } else {
        _schedule();
      }
    });
  }

  /// Runs [step] after the one under way.
  Future<void> _step(Future<void> Function() step) =>
      _running = _running.then((_) => step());

  Future<void> _upload() async {
    final record = _record;
    if (record == null || record.phase != LinkPhase.linked) return;
    if (_stopped) return;
    bool same() => ref.mounted && _record?.marker == record.marker;
    // Unlinked, dropped or quitting by now.
    bool wanted() =>
        same() &&
        !_stopped &&
        _record?.phase == LinkPhase.linked &&
        _record?.gistId == record.gistId;
    final payload = _policy.start(_now());
    // On disk first: a crash must not make the next start come too soon.
    await _save(uploads: _policy.record);
    if (!wanted()) return;
    final r = await ref
        .read(gistClientProvider)
        .update(
          record.gistId!,
          marker: record.marker,
          payload: payload.encode(marker: record.marker),
          wanted: wanted,
        );
    if (r is GistUnwanted || !same()) return;
    final failure = r is GistFailed ? r.reason : null;
    if (failure == null) {
      _policy.succeeded();
    } else {
      _policy.failed();
      _halted = failure == GistFailure.notOurs;
    }
    await _save(uploads: _policy.record);
    if (!ref.mounted) return;
    state = _view(busy: _record?.phase != LinkPhase.linked, failure: failure);
    _schedule();
  }

  /// Creates the Gist with the current values.
  Future<void> link() async {
    if (_record == null) await _begin();
  }

  /// Links anew although an earlier creation could not be confirmed: its
  /// Gist, if there is one, stays at GitHub (the user has been told).
  Future<void> startOver() async {
    if (_record?.phase == LinkPhase.creating) await _begin();
  }

  Future<void> _begin() async {
    if (state.busy || _stopped) return;
    final before = _record;
    _snaps = ref.read(snapshotsProvider).value ?? _snaps;
    state = const MobileLinkState(busy: true);
    // On disk first: an answer that gets lost can then be looked up.
    final saved = await _write(
      MobileLinkRecord(phase: LinkPhase.creating, marker: newGistMarker()),
    );
    if (!ref.mounted) return;
    if (!saved) {
      _record = before;
      state = _view();
      return;
    }
    await _step(_create);
  }

  /// Looks for what a creation without an answer made. Only a sure find
  /// links; nothing is ever created here.
  Future<void> _findCreated() async {
    final record = _record;
    if (record == null || record.phase != LinkPhase.creating || _stopped) {
      return;
    }
    state = _view(busy: true);
    final found = await ref.read(gistClientProvider).find(record.marker);
    if (!ref.mounted) return;
    var failure = GistFailure.unconfirmed;
    switch (found) {
      case GistOwn(:final id, :final content):
        if (decodeSyncPayload(content, now: _now()) case SyncPayloadRead(
          :final payload,
        )) {
          // Goes on from what is up there: a service turned off since is
          // taken out.
          _policy = _newPolicy(
            UploadRecord(payload: payload, triedAt: payload.uploadedAt),
          );
          return _linked(id);
        }
      case GistFailed(:final reason):
        failure = reason;
      case GistDone() || GistUnwanted():
    }
    state = _view(failure: failure);
  }

  Future<void> _create() async {
    final record = _record;
    if (record == null || record.phase != LinkPhase.creating || _stopped) {
      return;
    }
    state = _view(busy: true);
    _policy = _newPolicy(const UploadRecord())
      ..onSnapshots(_snaps, enabled: ref.read(settingsProvider).enabled);
    final text = _policy.start(_now()).encode(marker: record.marker);
    final r = await ref
        .read(gistClientProvider)
        .create(text, marker: record.marker);
    if (!ref.mounted) return;
    switch (r) {
      case GistOwn(:final id):
        _policy.succeeded();
        await _linked(id);
      case GistFailed(:final reason):
        final made = switch (reason) {
          GistFailure.ghMissing ||
          GistFailure.notLoggedIn ||
          GistFailure.missingScope ||
          GistFailure.rateLimited => false,
          _ => true, // Perhaps.
        };
        if (!made) await _write(null);
        if (ref.mounted) state = _view(failure: reason);
      case GistDone() || GistUnwanted():
        state = _view(failure: GistFailure.unknown);
    }
  }

  Future<void> _linked(String gistId) async {
    _halted = false;
    await _save(
      phase: LinkPhase.linked,
      gistId: gistId,
      uploads: _policy.record,
    );
    if (!ref.mounted) return;
    state = _view();
    _observe();
  }

  /// Stops the uploads for good, then deletes the Gist. While that fails
  /// it is tried again, also after a restart: unless the disk refused to
  /// keep it ([MobileLinkState.unsaved]), which is tried again as well.
  /// True once the Gist is gone.
  Future<bool> unlink() async {
    final phase = _record?.phase;
    if (phase == null || state.busy || _stopped) return false;
    if (phase != LinkPhase.unlinking) {
      _timer?.cancel();
      _deleteFailures = 0;
      final saving = _save(phase: LinkPhase.unlinking);
      state = _view(busy: true);
      await saving;
      if (!ref.mounted || _stopped) return false;
    }
    await _step(_delete);
    return ref.mounted && _record == null;
  }

  Future<void> _delete() async {
    final record = _record;
    if (record == null || record.phase != LinkPhase.unlinking) return;
    _timer?.cancel();
    state = _view(busy: true);
    final client = ref.read(gistClientProvider);
    var id = record.gistId;
    GistResult? r;
    if (id == null) {
      r = await client.find(record.marker);
      if (r case GistOwn(id: final found)) id = found;
    }
    if (id != null) r = await client.delete(id, marker: record.marker);
    if (!ref.mounted) return;
    var failure = r is GistFailed ? r.reason : null;
    if (failure == GistFailure.gone && id != null && await _reallyGone(id)) {
      failure = null;
    }
    if (!ref.mounted) return;
    if (failure == null) {
      await _write(null);
      if (ref.mounted) state = _view();
      return;
    }
    _deleteFailures++;
    if (_unsaved) await _write(_record);
    if (!ref.mounted) return;
    state = _view(failure: failure);
    // Trying again would find the same: left to the user.
    final settled =
        failure == GistFailure.notOurs || failure == GistFailure.unconfirmed;
    if (_stopped || settled && !_unsaved) return;
    _timer = Timer(
      backoffDelay(UploadPolicy.minGap, _deleteFailures),
      () => _step(_delete),
    );
  }

  /// GitHub also says "not found" about another account's Gist (gh was
  /// switched): it is gone only when the phone cannot read it either.
  Future<bool> _reallyGone(String id) async {
    final read = await GistReader(client: ref.read(httpClientProvider))
        .read(id);
    return read is GistReadFailed && read.reason == GistFailure.gone;
  }

  /// Forgets the link and leaves the Gist at GitHub alone.
  Future<void> dropHere() async {
    if (_record == null || state.busy || _stopped) return;
    _timer?.cancel();
    final dropped = _record!;
    if (!await _write(null)) {
      // Still on disk: shown until it is off, but never uploaded to.
      _record = MobileLinkRecord(
        phase: LinkPhase.unlinking,
        marker: dropped.marker,
        gistId: dropped.gistId,
        uploads: dropped.uploads,
      );
    }
    if (ref.mounted) state = _view();
  }

  /// The user fixed what failed: no waiting for the backoff.
  Future<void> retry() async {
    if (state.busy || _stopped) return;
    switch (_record?.phase) {
      case LinkPhase.creating:
        await _step(_findCreated);
      case LinkPhase.unlinking:
        await _step(_delete);
      case LinkPhase.linked:
        _halted = false;
        _policy.retrySoon();
        _schedule();
      case null:
    }
  }

  Future<bool> _save({
    LinkPhase? phase,
    String? gistId,
    UploadRecord? uploads,
  }) {
    final r = _record!;
    return _write(
      MobileLinkRecord(
        phase: phase ?? r.phase,
        marker: r.marker,
        gistId: gistId ?? r.gistId,
        uploads: uploads ?? r.uploads,
      ),
    );
  }

  /// Keeps [record] here and on disk; false when the disk refused.
  Future<bool> _write(MobileLinkRecord? record) async {
    _record = record;
    if (record == null) _halted = false;
    if (!ref.read(mobileLinkSavedProvider)) return true;
    final prefs = ref.read(sharedPrefsProvider);
    final key = ref.read(mobileLinkKeyProvider);
    final before = _saving;
    final ok = await (_saving = before.then((_) => _put(prefs, key, record)));
    _unsaved = !ok;
    if (!ok) stderr.writeln('mobile link: could not be saved');
    return ok;
  }

  static Future<bool> _put(
    SharedPreferences prefs,
    String key,
    MobileLinkRecord? record,
  ) async {
    try {
      return record == null
          ? await prefs.remove(key)
          : await prefs.setString(key, jsonEncode(record.toJson()));
    } on PlatformException {
      return false;
    }
  }

  /// For quitting: nothing new starts. What is being saved and a Gist being
  /// created or deleted are waited for, not long: what is left then is
  /// taken up by [resume].
  Future<void> stop() async {
    _stopped = true;
    _timer?.cancel();
    final last = [_saving, if (state.busy) _running];
    await Future.wait(last).timeout(quitWait, onTimeout: () => const []);
  }

  static const quitWait = Duration(seconds: 5);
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
    detail:
        '터미널에서 아래 명령으로 로그인해 주세요. '
        'GH_TOKEN 같은 환경 변수의 로그인은 쓰지 않아요',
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
  GistFailure.notOurs => (
    title: '연결을 확인할 수 없어요',
    detail:
        'GitHub의 Gist가 토큰모리가 만든 것과 달라서 올리거나 지우지 않았어요. '
        '이 PC에서만 연결을 끊고 새로 연결해 주세요',
    command: null,
  ),
  GistFailure.unconfirmed => (
    title: '이전 연결 시도를 확인하지 못했어요',
    detail:
        'Gist가 만들어졌는지 알 수 없어요. gh의 GitHub 계정이 연결할 때와 같은지 보고 '
        '다시 확인해 주세요. gist.github.com에서 직접 볼 수도 있어요',
    command: null,
  ),
  GistFailure.rateLimited => (
    title: 'GitHub 요청이 잠시 제한됐어요',
    detail: '잠시 후 다시 시도해 주세요',
    command: null,
  ),
  GistFailure.network => (
    title: 'GitHub에 연결하지 못했어요',
    detail: '인터넷 연결을 확인해 주세요',
    command: null,
  ),
  GistFailure.unknown => (
    title: 'GitHub에서 알 수 없는 답을 받았어요',
    detail: 'gh를 최신 버전으로 업데이트하고 다시 시도해 주세요',
    command: null,
  ),
};
