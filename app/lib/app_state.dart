import 'dart:async';
import 'dart:io';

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
    (prev, next) => applySettingsToPoller(poller, prev, next),
  );
  poller.start();
  ref.onDispose(poller.dispose);
  return poller;
});

/// Pushes interval and enabled-provider changes into [poller].
void applySettingsToPoller(UsagePoller poller, Settings? prev, Settings next) {
  if (prev?.pollMinutes != next.pollMinutes) {
    poller.interval = Duration(minutes: next.pollMinutes);
  }
  for (final id in ProviderId.values) {
    final was = prev?.enabled.contains(id);
    final now = next.enabled.contains(id);
    if (was != now) poller.setEnabled(id, now);
  }
}

/// False while the window is hidden; animations pause.
class AppVisible extends Notifier<bool> {
  @override
  bool build() => true;

  void set(bool visible) => state = visible;
}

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
