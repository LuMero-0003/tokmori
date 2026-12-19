import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:tokmori_core/tokmori_core.dart';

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
