import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:tokmori_core/tokmori_core.dart';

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

/// The running poller. Starts collecting as soon as it is first read.
final pollerProvider = Provider<UsagePoller>((ref) {
  final poller = UsagePoller(collectors: ref.watch(collectorsProvider));
  poller.start();
  ref.onDispose(poller.dispose);
  return poller;
});

/// Latest snapshot per enabled provider.
final snapshotsProvider = StreamProvider<Map<ProviderId, ProviderSnapshot>>((
  ref,
) async* {
  final poller = ref.watch(pollerProvider);
  yield poller.current;
  yield* poller.stream;
});
