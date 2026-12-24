import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../mobile_link_state.dart';

/// Debug builds only: `TOKMORI_DEBUG_FAKE_DEEPSEEK=1` replaces the DeepSeek
/// collector with [DebugDeepSeekCollector] (fixed balances; no key, file
/// or network is touched), to look at the balance card and tile without
/// an account. Null when not asked for or in a release build.
List<UsageCollector>? debugFakeDeepSeek(
  List<UsageCollector> collectors,
  Map<String, String> env, {
  bool debug = kDebugMode,
}) {
  if (!debug || env['TOKMORI_DEBUG_FAKE_DEEPSEEK'] != '1') return null;
  return [
    for (final c in collectors)
      c.id == ProviderId.deepseek ? DebugDeepSeekCollector() : c,
  ];
}

/// Debug builds only: `TOKMORI_DEBUG_FAKE_OPENCODE=1` replaces the OpenCode
/// Go collector with [DebugOpenCodeCollector] (fixed 5시간, 주간 and 월간
/// windows; no key, file or network is touched). Null when not asked for
/// or in a release build.
List<UsageCollector>? debugFakeOpenCode(
  List<UsageCollector> collectors,
  Map<String, String> env, {
  bool debug = kDebugMode,
}) {
  if (!debug || env['TOKMORI_DEBUG_FAKE_OPENCODE'] != '1') return null;
  return [
    for (final c in collectors)
      c.id == ProviderId.opencodeGo ? DebugOpenCodeCollector() : c,
  ];
}

/// The key places while [debugFakeDeepSeek] is on: a home folder that is
/// never created and no variables, so no real file or variable is ever
/// looked at.
final debugNoKeys = DeepSeekKeySource(
  homeDir:
      '${Directory.systemTemp.path}${Platform.pathSeparator}tokmori-debug-no-home',
  hasVariable: (_) => false,
  readVariable: (_) => null,
);

/// Debug builds only: `TOKMORI_DEBUG_UPDATE_READY=X.Y.Z` shows that
/// version as a ready download instead of starting the updater (nothing is
/// checked, downloaded or swapped). Null when not asked for or in a
/// release build.
String? debugUpdateReady(Map<String, String> env, {bool debug = kDebugMode}) {
  if (!debug) return null;
  final v = env['TOKMORI_DEBUG_UPDATE_READY'];
  return v != null && RegExp(r'^\d+\.\d+\.\d+$').hasMatch(v) ? v : null;
}

/// See [debugFakeDeepSeek].
class DebugDeepSeekCollector implements UsageCollector {
  DebugDeepSeekCollector({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  @override
  ProviderId get id => ProviderId.deepseek;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async =>
      ProviderSnapshot(
        provider: ProviderId.deepseek,
        windows: const [],
        fetchedAt: _clock(),
        status: SnapshotStatus.ok,
        balanceAvailable: true,
        balances: const [
          Balance(
            currency: BalanceCurrency.cny,
            total: '110.00',
            granted: '10.00',
            toppedUp: '100.00',
          ),
        ],
      );
}

/// See [debugFakeOpenCode].
class DebugOpenCodeCollector implements UsageCollector {
  DebugOpenCodeCollector({DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  @override
  ProviderId get id => ProviderId.opencodeGo;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = _clock().toUtc();
    return ProviderSnapshot(
      provider: ProviderId.opencodeGo,
      windows: [
        UsageWindow(
          id: '5h',
          label: '5시간',
          duration: const Duration(hours: 5),
          usedPercent: 42,
          resetAt: now.add(const Duration(hours: 3, minutes: 20)),
        ),
        UsageWindow(
          id: '7d',
          label: '주간',
          duration: const Duration(days: 7),
          usedPercent: 63,
          resetAt: now.add(const Duration(days: 2, hours: 5)),
        ),
        UsageWindow(
          id: '30d',
          label: '월간',
          duration: const Duration(days: 30),
          usedPercent: 27,
          resetAt: now.add(const Duration(days: 19)),
        ),
      ],
      fetchedAt: now,
      status: SnapshotStatus.ok,
    );
  }
}

/// Debug builds only: `TOKMORI_DEBUG_SAMPLE=<absolute folder>` runs the
/// app on sample data, for screenshots: every service is a fixed fake
/// ([debugSampleCollectors], no plan names, nothing read or sent), the
/// home folder (where the statistics read logs) is `<folder>\home` and
/// the statistics files are in `<folder>\stats`. Null when not asked for,
/// for a relative path, or in a release build.
String? debugSampleDir(Map<String, String> env, {bool debug = kDebugMode}) {
  if (!debug) return null;
  final dir = env['TOKMORI_DEBUG_SAMPLE'];
  if (dir == null || !RegExp(r'^[A-Za-z]:\\').hasMatch(dir)) return null;
  return dir;
}

/// See [debugSampleDir]: the app's HTTP client, which sends nothing. The
/// OpenCode key dialog's check gets 403 for a key ending in "403" and 401
/// for any other (never a working key); every other request fails.
http.Client debugSampleHttpClient() => MockClient((request) async {
  if (request.url.toString() == openCodeGoUsageUrl) {
    final auth = request.headers['Authorization'] ?? '';
    return http.Response('', auth.endsWith('403') ? 403 : 401);
  }
  throw http.ClientException('sample data: nothing is sent', request.url);
});

/// Where a debug run with the real `gh` keeps its link.
const debugMobileLinkKey = 'mobile_link_debug_v1';

/// How the link to the phone reaches GitHub in this run: with [realRunner]
/// only in a release build. Sample data gets a pretend `gh`.
///
/// The one exception is a debug build started with
/// `TOKMORI_DEBUG_REAL_GH=1`: "연결" there creates a real Gist in the account
/// `gh` is signed in with. It is for trying the whole way to GitHub by hand,
/// watched, and never set for tests or by a script; unlink before closing,
/// or the Gist stays. Its link has a key of its own ([debugMobileLinkKey]),
/// so in no debug run is the user's own link read or changed.
List<Override> mobileLinkOverrides(
  Map<String, String> env, {
  required bool sample,
  required bool fakeServices,
  required ProcessRunner realRunner,
  bool debug = kDebugMode,
}) {
  if (sample) {
    return [
      gistClientProvider.overrideWithValue(GistClient(run: DebugGh().run)),
      mobileLinkSavedProvider.overrideWithValue(false),
    ];
  }
  if (fakeServices || debug && env['TOKMORI_DEBUG_REAL_GH'] != '1') {
    return [mobileLinkSavedProvider.overrideWithValue(false)];
  }
  return [
    gistClientProvider.overrideWithValue(GistClient(run: realRunner)),
    if (debug) mobileLinkKeyProvider.overrideWithValue(debugMobileLinkKey),
  ];
}

/// A pretend `gh` that keeps one Gist in memory and starts nothing; the
/// address it gives is no real Gist's.
class DebugGh {
  static final id = '0' * 32;

  Map<String, dynamic>? gist;

  Future<ProcessOutput> run(
    String executable,
    List<String> args, {
    Duration timeout = Duration.zero,
    Map<String, String>? environment,
    String? stdin,
    String? workingDirectory,
    bool Function(String line)? stopWhen,
    bool Function(String name)? keepVariable,
  }) async {
    final method = args[args.indexOf('--method') + 1];
    final path = args[args.indexOf('--method') + 2];
    final body = stdin == null
        ? null
        : jsonDecode(stdin) as Map<String, dynamic>;
    ProcessOutput ok(Object? json) =>
        ProcessOutput(exitCode: 0, stdout: jsonEncode(json), stderr: '');
    if (method == 'GET' && path == 'gists') {
      final g = gist;
      return ok({
        'n': g == null ? 0 : 1,
        'gists': [
          if (g != null)
            [
              g['id'],
              g['public'],
              g['description'],
              [syncFileName],
            ],
        ],
      });
    }
    if (method == 'POST') {
      gist = {
        'id': id,
        'public': body!['public'],
        'description': body['description'],
      };
    } else if (gist == null) {
      return const ProcessOutput(
        exitCode: 1,
        stdout: '',
        stderr: 'gh: Not Found (HTTP 404)',
      );
    }
    if (body != null) {
      final file = (body['files'] as Map)[syncFileName] as Map;
      gist!['files'] = [
        {
          'filename': syncFileName,
          'truncated': false,
          'content': file['content'],
        },
      ];
    }
    final answer = ok(gist);
    if (method == 'DELETE') gist = null;
    return answer;
  }
}

/// See [debugSampleDir]: one fake per service, in [ProviderId] order.
List<UsageCollector> debugSampleCollectors() => [
  for (final id in ProviderId.values)
    switch (id) {
      ProviderId.claude => _DebugLimits(id, five: 34, week: 58),
      ProviderId.codex => _DebugLimits(id, five: 71, week: 40),
      ProviderId.antigravity => _DebugLimits(id, five: 12, week: 25),
      ProviderId.deepseek => DebugDeepSeekCollector(),
      ProviderId.opencodeGo => DebugOpenCodeCollector(),
    },
];

/// Fixed 5시간 and 주간 windows.
class _DebugLimits implements UsageCollector {
  _DebugLimits(this.id, {required this.five, required this.week});

  @override
  final ProviderId id;
  final double five;
  final double week;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    final now = DateTime.now().toUtc();
    return ProviderSnapshot(
      provider: id,
      windows: [
        UsageWindow(
          id: '5h',
          label: '5시간',
          duration: const Duration(hours: 5),
          usedPercent: five,
          resetAt: now.add(const Duration(hours: 2, minutes: 15)),
        ),
        UsageWindow(
          id: '7d',
          label: '주간',
          duration: const Duration(days: 7),
          usedPercent: week,
          resetAt: now.add(const Duration(days: 3, hours: 4)),
        ),
      ],
      fetchedAt: now,
      status: SnapshotStatus.ok,
    );
  }
}
