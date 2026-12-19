import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

/// The settings file of a 0.2.1 install, as written on a real PC.
const saved021 =
    '{"pollMinutes":5,"thresholds":[80,95],"notifications":true,'
    '"themeMode":"system","launchAtStartup":true,'
    '"launchWidgetAtStartup":false,"widgetPin":"alwaysOnTop",'
    '"widgetLocked":false,"showMori":true,"showRemaining":false,'
    '"enabled":["claude","codex"],"lastMode":"dashboard",'
    '"bounds":{"dashboard":[620.67,497.33,1055.33,689.33],'
    '"widget":[2177.33,53.33,320.0,120.0]},"updatePolicy":"auto",'
    '"closeToWidget":true,"statsEnabled":true}';

ProviderSnapshot snap(ProviderId id, SnapshotStatus status) => ProviderSnapshot(
  provider: id,
  windows: status == SnapshotStatus.ok
      ? [win('5h', '5시간', 10)]
      : const <UsageWindow>[],
  fetchedAt: fixedNow,
  status: status,
);

/// Answers once [gate] completes (never, when it never does).
class GatedCollector implements UsageCollector {
  GatedCollector(this.snapshot, [Future<void>? gate])
    : gate = gate ?? Future.value();
  @override
  ProviderId get id => snapshot.provider;
  final ProviderSnapshot snapshot;
  final Future<void> gate;
  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    await gate;
    return snapshot;
  }
}

void main() {
  group('settings migration', () {
    test('a 0.2.1 file keeps its choices and is never probed', () async {
      SharedPreferences.setMockInitialValues({settingsKey: saved021});
      final prefs = await SharedPreferences.getInstance();
      final s = readSettings(prefs);
      expect(s.providersChecked, isTrue);
      expect(s.enabled, {ProviderId.claude, ProviderId.codex});
      expect(s.deepseekConsent, isFalse);
      expect(s.deepseekHintDismissed, isFalse);
      expect(s.widgetPin, WidgetPin.alwaysOnTop);
    });

    test('a fresh install probes; an unreadable file does not', () async {
      SharedPreferences.setMockInitialValues({});
      expect(
        readSettings(await SharedPreferences.getInstance()).providersChecked,
        isFalse,
      );
      SharedPreferences.setMockInitialValues({settingsKey: '{broken'});
      expect(
        readSettings(await SharedPreferences.getInstance()).providersChecked,
        isTrue,
      );
    });

    test('DeepSeek is off by default and never on without consent', () {
      expect(const Settings().enabled.contains(ProviderId.deepseek), isFalse);
      final j = jsonDecode(saved021) as Map<String, dynamic>;
      j['enabled'] = ['claude', 'deepseek'];
      expect(Settings.fromJson(j).enabled, {ProviderId.claude});
      j['deepseekConsent'] = true;
      expect(Settings.fromJson(j).enabled, {
        ProviderId.claude,
        ProviderId.deepseek,
      });
      // Round trip keeps the new fields.
      final s = Settings.fromJson(j).copyWith(deepseekHintDismissed: true);
      expect(Settings.fromJson(s.toJson()), s);
    });
  });

  test('firstRunEnabled: only a positive "missing" turns a service off', () {
    const probed = [
      ProviderId.claude,
      ProviderId.codex,
      ProviderId.antigravity,
    ];
    Set<ProviderId> run(Map<ProviderId, SnapshotStatus> r) => firstRunEnabled({
      for (final e in r.entries) e.key: snap(e.key, e.value),
    }, probed);

    expect(
      run({
        ProviderId.claude: SnapshotStatus.ok,
        ProviderId.codex: SnapshotStatus.notInstalled,
        ProviderId.antigravity: SnapshotStatus.needsLogin,
      }),
      {ProviderId.claude},
    );
    // Offline: nothing could be told, all stay on.
    expect(
      run({
        ProviderId.claude: SnapshotStatus.stale,
        ProviderId.codex: SnapshotStatus.error,
      }),
      probed.toSet(),
    );
    // Nothing connected.
    expect(
      run({
        ProviderId.claude: SnapshotStatus.needsLogin,
        ProviderId.codex: SnapshotStatus.notInstalled,
        ProviderId.antigravity: SnapshotStatus.notInstalled,
      }),
      isEmpty,
    );
  });

  group('FirstRunCheck', () {
    Future<ProviderContainer> container(
      List<UsageCollector> collectors, {
      Map<String, Object> prefsValues = const {},
      Duration timeout = const Duration(seconds: 20),
    }) async {
      SharedPreferences.setMockInitialValues(prefsValues);
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          collectorsProvider.overrideWithValue(collectors),
          firstRunTimeoutProvider.overrideWithValue(timeout),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    Future<void> settle(ProviderContainer c) async {
      for (var i = 0; i < 20 && c.read(firstRunProvider); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    test('fresh install: enables what answered, writes once', () async {
      final c = await container([
        GatedCollector(snap(ProviderId.claude, SnapshotStatus.ok)),
        GatedCollector(snap(ProviderId.codex, SnapshotStatus.notInstalled)),
        GatedCollector(snap(ProviderId.antigravity, SnapshotStatus.stale)),
      ]);
      expect(c.read(firstRunProvider), isTrue);
      await settle(c);
      expect(c.read(firstRunProvider), isFalse);
      final s = c.read(settingsProvider);
      expect(s.providersChecked, isTrue);
      expect(s.enabled, {ProviderId.claude, ProviderId.antigravity});
      final saved = readSettings(c.read(sharedPrefsProvider));
      expect(saved.providersChecked, isTrue);
      expect(saved.enabled, s.enabled);
    });

    test('a provider that never answers counts as unknown', () async {
      final c = await container([
        GatedCollector(snap(ProviderId.claude, SnapshotStatus.needsLogin)),
        GatedCollector(snap(ProviderId.codex, SnapshotStatus.ok)),
        GatedCollector(
          snap(ProviderId.antigravity, SnapshotStatus.ok),
          Completer<void>().future,
        ),
      ], timeout: const Duration(milliseconds: 50));
      c.read(firstRunProvider);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(c.read(firstRunProvider), isFalse);
      expect(c.read(settingsProvider).enabled, {
        ProviderId.codex,
        ProviderId.antigravity,
      });
    });

    test('the check writes settings once', () async {
      final c = await container([
        GatedCollector(snap(ProviderId.claude, SnapshotStatus.ok)),
        GatedCollector(snap(ProviderId.codex, SnapshotStatus.notInstalled)),
        GatedCollector(snap(ProviderId.antigravity, SnapshotStatus.ok)),
      ]);
      var writes = 0;
      c.listen(settingsProvider, (_, _) => writes++);
      c.read(firstRunProvider);
      await settle(c);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(writes, 1);
    });

    test('a choice the user makes during the check is kept', () async {
      final codexGate = Completer<void>();
      final c = await container([
        GatedCollector(snap(ProviderId.claude, SnapshotStatus.ok)),
        GatedCollector(
          snap(ProviderId.codex, SnapshotStatus.needsLogin),
          codexGate.future,
        ),
        // Never answers: turned off by the user, so not waited for.
        GatedCollector(
          snap(ProviderId.antigravity, SnapshotStatus.ok),
          Completer<void>().future,
        ),
      ]);
      expect(c.read(firstRunProvider), isTrue);
      final n = c.read(settingsProvider.notifier);
      // Codex off and on again, Antigravity off.
      await n.update(
        (s) => s.copyWith(enabled: {ProviderId.claude, ProviderId.antigravity}),
      );
      await n.update(
        (s) => s.copyWith(enabled: {ProviderId.claude, ProviderId.codex}),
      );
      codexGate.complete();
      // Finishes without the 20 s timeout.
      await settle(c);
      expect(c.read(firstRunProvider), isFalse);
      expect(c.read(settingsProvider).enabled, {
        ProviderId.claude,
        ProviderId.codex,
      });
      expect(c.read(settingsProvider).providersChecked, isTrue);
    });

    test('an existing install is never probed or changed', () async {
      final c = await container(
        [
          GatedCollector(snap(ProviderId.claude, SnapshotStatus.notInstalled)),
          GatedCollector(snap(ProviderId.codex, SnapshotStatus.notInstalled)),
          GatedCollector(snap(ProviderId.antigravity, SnapshotStatus.ok)),
        ],
        prefsValues: {settingsKey: saved021},
      );
      expect(c.read(firstRunProvider), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(c.read(settingsProvider).enabled, {
        ProviderId.claude,
        ProviderId.codex,
      });
      expect(c.read(sharedPrefsProvider).getString(settingsKey), saved021);
    });
  });
}
