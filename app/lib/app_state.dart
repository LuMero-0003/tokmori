import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:tokmori_core/tokmori_core.dart';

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

final collectorsProvider = Provider<List<UsageCollector>>((ref) {
  final client = ref.watch(httpClientProvider);
  final home = ref.watch(homeDirProvider);
  final run = defaultProcessRunner();
  return [
    ClaudeCollector(client: client, run: run, homeDir: home),
    CodexCollector(client: client, run: run, homeDir: home),
    AntigravityCollector(run: run),
  ];
});

/// The running poller. Starts collecting as soon as it is first read and
/// follows the poll interval and enabled providers in the settings.
final pollerProvider = Provider<UsagePoller>((ref) {
  final initial = ref.read(settingsProvider);
  final poller = UsagePoller(
    collectors: ref.watch(collectorsProvider),
    interval: Duration(minutes: initial.pollMinutes),
  );
  for (final id in ProviderId.values) {
    poller.setEnabled(id, initial.enabled.contains(id));
  }
  ref.listen(
    settingsProvider,
    (prev, next) => applySettingsToPoller(
      poller,
      prev,
      next,
      onDisabled: (id) =>
          ref.read(providerRefreshingProvider.notifier).forget(id),
    ),
  );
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
