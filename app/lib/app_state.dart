import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:tokmori_core/tokmori_core.dart';

import 'opencode_state.dart';
import 'settings.dart';

/// The user's home directory; collectors read CLI files below it.
final homeDirProvider = Provider<String>(
  (ref) =>
      Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '',
);

/// Current time. Overridden in tests.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

/// Where a DeepSeek key may be stored (see [DeepSeekKeySource]).
final deepSeekKeysProvider = Provider<DeepSeekKeySource>(
  (ref) => DeepSeekKeySource(homeDir: ref.watch(homeDirProvider)),
);

/// A DeepSeek setup exists on this PC (a DeepSeek base URL in Claude Code
/// or Codex settings, or the variable name); no key is decoded for this
/// (see [DeepSeekKeySource.hasHint]). Looked at again whenever nothing
/// watches it any more (the settings page opens it afresh).
final deepSeekHintProvider = FutureProvider.autoDispose<DeepSeekHint>(
  (ref) => ref.watch(deepSeekKeysProvider).hasHint(),
);

/// Whether DeepSeek may read its key: on and agreed to.
bool deepSeekAllowed(Settings s) =>
    s.deepseekConsent && s.enabled.contains(ProviderId.deepseek);

/// The DeepSeek consent, kept in step with the settings as they change:
/// turning DeepSeek off (or withdrawing consent) ends the current grant at
/// once, so a fetch already under way reads no further and sends nothing.
final deepSeekConsentProvider = Provider<ConsentGate>((ref) {
  final gate = ConsentGate();
  ref.listen<Settings>(
    settingsProvider,
    (_, s) => gate.set(deepSeekAllowed(s)),
    fireImmediately: true,
  );
  return gate;
});

final collectorsProvider = Provider<List<UsageCollector>>(buildCollectors);

/// The OpenCode Go collector. The key dialog checks through it too, so a
/// check and the polls share one request, the refusal wait and the first
/// answer (see [OpenCodeGoCollector.check]).
final openCodeGoCollectorProvider = Provider<OpenCodeGoCollector>(
  (ref) => OpenCodeGoCollector(
    client: ref.watch(httpClientProvider),
    keys: AppOpenCodeKeys(
      file: ref.watch(openCodeKeyFileProvider),
      env: ref.watch(environmentProvider),
      onUnreadable: () =>
          ref.read(openCodeKeyProvider.notifier).markUnreadable(),
    ),
    // Off: no key is read, nothing is sent.
    consent: ref.watch(openCodeGoConsentProvider),
    userAgent: ref.watch(userAgentProvider),
  ),
);

/// The collectors of [collectorsProvider].
List<UsageCollector> buildCollectors(Ref ref) {
  final client = ref.watch(httpClientProvider);
  final home = ref.watch(homeDirProvider);
  final run = defaultProcessRunner();
  return [
    ClaudeCollector(client: client, run: run, homeDir: home),
    CodexCollector(client: client, run: run, homeDir: home),
    AntigravityCollector(run: run),
    DeepSeekCollector(
      client: client,
      keys: ref.watch(deepSeekKeysProvider),
      // Off or no consent: no key is read.
      consent: ref.watch(deepSeekConsentProvider),
    ),
    ref.watch(openCodeGoCollectorProvider),
  ];
}

/// One collection for a service that is off, so settings can say whether
/// it is connected. Not for DeepSeek or OpenCode Go (a key is read only
/// while they are on): null.
final connectionProbeProvider = FutureProvider.autoDispose
    .family<ProviderSnapshot?, ProviderId>((ref, id) async {
      if (id == ProviderId.deepseek || id == ProviderId.opencodeGo) {
        return null;
      }
      final collector = ref
          .watch(collectorsProvider)
          .where((c) => c.id == id)
          .firstOrNull;
      return collector?.collect();
    });

/// The providers the first-run check asks (DeepSeek and OpenCode Go never:
/// they need the user's consent or key first).
const firstRunProbed = [
  ProviderId.claude,
  ProviderId.codex,
  ProviderId.antigravity,
];

/// Which of [probed] stay on after the first check: a provider is off only
/// when its collector positively saw that the tool or sign-in is missing.
/// No answer, an error or a network failure keeps it on (offline must not
/// leave an empty app).
Set<ProviderId> firstRunEnabled(
  Map<ProviderId, ProviderSnapshot> results,
  Iterable<ProviderId> probed,
) => {
  for (final id in probed)
    if (results[id]?.status
        case null ||
            SnapshotStatus.ok ||
            SnapshotStatus.stale ||
            SnapshotStatus.error ||
            SnapshotStatus.rejected)
      id,
};

/// How long the first-run check waits for the slowest provider.
final firstRunTimeoutProvider = Provider<Duration>(
  (ref) => const Duration(seconds: 20),
);

/// True while the first-run connection check runs (fresh install only).
/// The poller's first results are the probe; when each probed provider
/// answered, or after [firstRunTimeoutProvider], the providers found
/// missing are turned off and the check is saved as done.
class FirstRunCheck extends Notifier<bool> {
  Timer? _timer;
  StreamSubscription<Map<ProviderId, ProviderSnapshot>>? _sub;

  /// Probed services the user switched during the check: their choice
  /// stands and they are not waited for.
  final _touched = <ProviderId>{};

  @override
  bool build() {
    if (ref.read(settingsProvider).providersChecked) return false;
    final poller = ref.read(pollerProvider);
    _timer = Timer(ref.read(firstRunTimeoutProvider), _finish);
    _sub = poller.stream.listen(_check);
    ref.listen(settingsProvider, (prev, next) {
      for (final id in firstRunProbed) {
        if (prev?.enabled.contains(id) != next.enabled.contains(id)) {
          _touched.add(id);
        }
      }
      _check(poller.current);
    });
    ref.onDispose(_stop);
    // Answers that came before this check started.
    scheduleMicrotask(() => _check(poller.current));
    return true;
  }

  /// Done once every service still decided by the check has answered.
  void _check(Map<ProviderId, ProviderSnapshot> answers) {
    // Values saved by an earlier run are no answer; a service counts once
    // it was asked in this run, whatever it answered (saved values stay
    // marked as saved through a failure).
    final poller = ref.read(pollerProvider);
    if (firstRunProbed
        .where((id) => !_touched.contains(id))
        .every(
          (id) =>
              answers[id] != null &&
              poller.diagnostics(id).lastAttemptAt != null,
        )) {
      _finish();
    }
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    unawaited(_sub?.cancel());
    _sub = null;
  }

  void _finish() {
    if (!ref.mounted || !state) return;
    _stop();
    final keep = firstRunEnabled(
      ref.read(pollerProvider).current,
      firstRunProbed,
    );
    state = false;
    unawaited(
      ref
          .read(settingsProvider.notifier)
          .update(
            (s) => s.copyWith(
              enabled: {
                for (final id in s.enabled)
                  // A service the user switched keeps the user's choice.
                  if (!firstRunProbed.contains(id) ||
                      _touched.contains(id) ||
                      keep.contains(id))
                    id,
              },
              providersChecked: true,
            ),
          ),
    );
  }
}

final firstRunProvider = NotifierProvider<FirstRunCheck, bool>(
  FirstRunCheck.new,
);

/// Where the last good values are kept across restarts
/// (`last_usage.json` next to the settings); null keeps nothing (tests,
/// fake services).
final snapshotCacheFileProvider = Provider<String?>((ref) => null);

/// Keeps the cache file ([writeSnapshotCache]) in step with the last good
/// snapshot of each provider: written after each success, an entry
/// dropped when its provider is turned off or its key changes. A failure
/// never replaces a saved value. Writes run one after another.
class SnapshotCacheWriter {
  /// [seed]: the values read at start (marked cached, status stale); they
  /// are written again as they were until a newer answer replaces them,
  /// so dropping one provider does not lose the others.
  SnapshotCacheWriter(this.path, Map<ProviderId, ProviderSnapshot> seed)
    : _good = {
        for (final e in seed.entries)
          e.key: e.value.copyWith(status: SnapshotStatus.ok, cached: false),
      };

  final String path;
  final Map<ProviderId, ProviderSnapshot> _good;
  Future<void> _queue = Future.value();
  bool _closed = false;

  /// Done when every write asked for so far has finished.
  Future<void> get flushed => _queue;

  /// For quitting: takes no more answers (a drop still counts) and
  /// completes once every queued write, a drop's too, is on disk.
  Future<void> close() {
    _closed = true;
    return _queue;
  }

  void onSnapshots(Map<ProviderId, ProviderSnapshot> snaps) {
    if (_closed) return;
    var changed = false;
    for (final e in snaps.entries) {
      final s = e.value;
      if (s.status != SnapshotStatus.ok || s.windows.isEmpty) continue;
      if (e.key == ProviderId.deepseek) continue;
      if (_good[e.key] == s) continue;
      _good[e.key] = s;
      changed = true;
    }
    if (changed) _write();
  }

  void drop(ProviderId id) {
    if (_good.remove(id) != null) _write();
  }

  void _write() {
    final snaps = _good.values.toList();
    _queue = _queue.then((_) async {
      try {
        await writeSnapshotCache(path, snaps);
      } on FileSystemException catch (e) {
        // No path: it would name the user's folder.
        stderr.writeln('last usage not saved (${e.osError?.message})');
      }
    });
  }
}

/// The saved values of the enabled providers, read once at start.
Map<ProviderId, ProviderSnapshot> _savedSnapshots(Ref ref, Settings s) {
  final path = ref.read(snapshotCacheFileProvider);
  if (path == null) return const {};
  return {
    for (final e in readSnapshotCache(path).entries)
      if (s.enabled.contains(e.key)) e.key: e.value,
  };
}

/// The values saved by the last run for the providers enabled at start.
final _savedAtStartProvider = Provider<Map<ProviderId, ProviderSnapshot>>(
  (ref) => _savedSnapshots(ref, ref.read(settingsProvider)),
);

/// Keeps the last good values on disk (null without a cache file). The
/// app closes it when quitting, so a pending drop is not lost.
final snapshotCacheWriterProvider = Provider<SnapshotCacheWriter?>((ref) {
  final path = ref.read(snapshotCacheFileProvider);
  return path == null
      ? null
      : SnapshotCacheWriter(path, ref.read(_savedAtStartProvider));
});

/// The running poller. Starts collecting as soon as it is first read and
/// follows the poll interval and enabled providers in the settings. It
/// starts with the values saved by the last run, marked cached.
final pollerProvider = Provider<UsagePoller>((ref) {
  final initial = ref.read(settingsProvider);
  final saved = ref.read(_savedAtStartProvider);
  final poller = UsagePoller(
    collectors: ref.watch(collectorsProvider),
    interval: Duration(minutes: initial.pollMinutes),
    initial: saved,
  );
  final cache = ref.read(snapshotCacheWriterProvider);
  for (final id in ProviderId.values) {
    poller.setEnabled(id, initial.enabled.contains(id));
  }
  ref.listen(
    settingsProvider,
    (prev, next) => applySettingsToPoller(
      poller,
      prev,
      next,
      onDisabled: (id) {
        ref.read(providerRefreshingProvider.notifier).forget(id);
        cache?.drop(id);
      },
    ),
  );
  // A saved key replaced or deleted: nothing of the old key stays (value,
  // backoff, a fetch under way) and the new one is asked at once. Listened
  // to after the collectors were built, so the consent gate (which hears
  // the same change first) has already started its new generation.
  ref.listen<OpenCodeKeyState>(openCodeKeyProvider, (prev, next) {
    if (prev?.revision != next.revision) {
      cache?.drop(ProviderId.opencodeGo);
      poller.reset(ProviderId.opencodeGo);
    }
  });
  if (cache != null) {
    final sub = poller.stream.listen(cache.onSnapshots);
    ref.onDispose(sub.cancel);
  }
  poller.start();
  ref.onDispose(poller.dispose);
  return poller;
});

/// Pushes interval and enabled-provider changes into [poller];
/// [onDisabled] hears of each provider turned off.
void applySettingsToPoller(
  UsagePoller poller,
  Settings? prev,
  Settings next, {
  void Function(ProviderId id)? onDisabled,
}) {
  if (prev?.pollMinutes != next.pollMinutes) {
    poller.interval = Duration(minutes: next.pollMinutes);
  }
  for (final id in ProviderId.values) {
    final was = prev?.enabled.contains(id);
    final now = next.enabled.contains(id);
    if (was == now) continue;
    poller.setEnabled(id, now);
    if (!now) onDisabled?.call(id);
  }
}

/// False while the window is hidden (tray), minimized, or the app lifecycle
/// is hidden or paused; animations, timers and the clock pause. Losing focus
/// alone keeps it true. Collection and alerts go on regardless.
class AppVisible extends Notifier<bool> {
  bool _window = true;
  bool _lifecycle = true;

  @override
  bool build() => true;

  /// The window was shown (true) or hidden or minimized (false).
  void set(bool visible) {
    _window = visible;
    state = _window && _lifecycle;
  }

  void setLifecycle(AppLifecycleState s) {
    _lifecycle = s != AppLifecycleState.hidden && s != AppLifecycleState.paused;
    state = _window && _lifecycle;
  }
}

/// Windows "animation effects" off, as read by the runner. Combined with
/// [MediaQueryData.disableAnimations] at the app root.
class ReduceMotion extends Notifier<bool> {
  @override
  bool build() => false;

  void set(bool reduce) => state = reduce;
}

final reduceMotionProvider = NotifierProvider<ReduceMotion, bool>(
  ReduceMotion.new,
);

final appVisibleProvider = NotifierProvider<AppVisible, bool>(AppVisible.new);

/// "Now" for countdowns, "N분 전 갱신" and Mori's summary, shared by every
/// page. Ticks every 30 s while the window is visible, stops while hidden
/// and jumps to the current time as soon as the window is shown again.
final nowProvider = NotifierProvider<NowTicker, DateTime>(NowTicker.new);

class NowTicker extends Notifier<DateTime> {
  static const period = Duration(seconds: 30);

  @override
  DateTime build() {
    final clock = ref.watch(clockProvider);
    if (ref.watch(appVisibleProvider)) {
      final t = Timer.periodic(period, (_) => state = clock());
      ref.onDispose(t.cancel);
    }
    return clock();
  }
}

/// Latest snapshot per enabled provider. Subscribes before anything can
/// be emitted: a collector that answers at once (not installed, a fake)
/// would otherwise finish before the subscription and its result be lost
/// until the next poll.
final snapshotsProvider = StreamProvider<Map<ProviderId, ProviderSnapshot>>((
  ref,
) {
  final poller = ref.watch(pollerProvider);
  final out = StreamController<Map<ProviderId, ProviderSnapshot>>();
  final sub = poller.stream.listen(out.add);
  out.add(poller.current);
  ref.onDispose(() async {
    await sub.cancel();
    await out.close();
  });
  return out.stream;
});

/// How the last manual refresh ended: which providers still failed
/// (status line pulses once). [seq] tells one refresh from the next.
typedef RefreshOutcome = ({int seq, Set<ProviderId> failed});

class RefreshOutcomes extends Notifier<RefreshOutcome?> {
  var _seq = 0;

  @override
  RefreshOutcome? build() => null;

  void report(Iterable<ProviderId> ids) {
    final current = ref.read(pollerProvider).current;
    state = (
      seq: ++_seq,
      failed: {
        for (final id in ids)
          if (current[id]?.status
              case SnapshotStatus.error || SnapshotStatus.stale)
            id,
      },
    );
  }
}

final refreshOutcomeProvider =
    NotifierProvider<RefreshOutcomes, RefreshOutcome?>(RefreshOutcomes.new);

/// The one manual refresh in flight, shared by the header button, the tray
/// and the widget menu (motion spec §5). True from the request until the
/// later of the refresh finishing and [minShown]; repeats are ignored.
class Refreshing extends Notifier<bool> {
  static const minShown = Duration(milliseconds: 400);

  @override
  bool build() => false;

  Future<void> run() async {
    if (state) return;
    state = true;
    try {
      await Future.wait([
        ref.read(pollerProvider).refreshNow(),
        Future<void>.delayed(minShown),
      ]);
    } finally {
      state = false;
    }
    if (ref.mounted) {
      ref
          .read(refreshOutcomeProvider.notifier)
          .report(ref.read(pollerProvider).current.keys);
    }
  }
}

final refreshingProvider = NotifierProvider<Refreshing, bool>(Refreshing.new);

/// Providers whose own refresh (a card's retry button or its "새로고침")
/// is in flight. It shares a collection already running for the provider,
/// also one of a global refresh; a repeat for the same provider is ignored.
class ProviderRefreshing extends Notifier<Set<ProviderId>> {
  /// The refresh each provider in [state] belongs to, so one that was
  /// forgotten ([forget]) cannot end a newer one when it finally returns.
  final _runs = <ProviderId, Object>{};

  @override
  Set<ProviderId> build() => const {};

  Future<void> run(ProviderId id) async {
    if (state.contains(id)) return;
    final token = Object();
    _runs[id] = token;
    var current = false;
    state = {...state, id};
    try {
      await Future.wait([
        ref.read(pollerProvider).refreshOne(id),
        Future<void>.delayed(Refreshing.minShown),
      ]);
    } finally {
      current = identical(_runs[id], token);
      if (current) forget(id);
    }
    // A forgotten run (the provider was turned off) shows no outcome.
    if (current && ref.mounted) {
      ref.read(refreshOutcomeProvider.notifier).report([id]);
    }
  }

  /// Drops [id]'s refresh (the provider was turned off; the poller no
  /// longer adopts its result), so the card can be refreshed again at once.
  void forget(ProviderId id) {
    _runs.remove(id);
    if (state.contains(id)) state = {...state}..remove(id);
  }
}

final providerRefreshingProvider =
    NotifierProvider<ProviderRefreshing, Set<ProviderId>>(
      ProviderRefreshing.new,
    );
