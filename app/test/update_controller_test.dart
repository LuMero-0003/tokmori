import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/desktop/update_controller.dart';
import 'package:tokmori/desktop/updater.dart';
import 'package:tokmori/desktop/user_idle.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/update_files.dart';
import 'package:tokmori_core/tokmori_core.dart';

const release = ReleaseInfo(version: '0.2.0', notes: '', assets: []);

/// An [Updater] that records calls instead of touching GitHub or files.
class FakeUpdater extends Updater {
  FakeUpdater()
    : super(
        client: MockClient((_) async => http.Response('', 500)),
        currentVersion: '0.1.0',
        exePath: r'C:\Apps\Tokenmori\tokmori.exe',
        tempDir: r'C:\Temp',
      );

  ReleaseInfo? latest = release;
  Object? checkError;
  String? failedMarker;
  Completer<void>? prepareGate;
  Completer<void>? applyGate;
  Object? prepareError;
  bool swapRunning = false;
  final calls = <String>[];
  bool lastStillWanted = true;
  String? lastResumeArg;

  @override
  Future<ReleaseInfo?> check() async {
    calls.add('check');
    if (checkError != null) throw checkError!;
    return latest;
  }

  @override
  String? whyCannotInstall() => null;

  /// Download progress to report while [prepareGate] holds (done/total).
  List<(int, int)> progressSteps = const [];

  @override
  Future<PreparedUpdate> prepare(
    ReleaseInfo r, {
    void Function(int done, int total)? progress,
  }) async {
    calls.add('prepare ${r.version}');
    for (final (d, t) in progressSteps) {
      progress?.call(d, t);
    }
    await prepareGate?.future;
    if (prepareError != null) throw prepareError!;
    return PreparedUpdate(
      version: r.version,
      workDir: r'C:\Temp\tokmori-update-1',
      sha256: 'a' * 64,
    );
  }

  @override
  Future<bool> apply(
    PreparedUpdate u, {
    bool Function()? stillWanted,
    String Function()? resumeArg,
  }) async {
    // Re-verifying and extracting take a while.
    await applyGate?.future;
    lastStillWanted = stillWanted?.call() ?? true;
    lastResumeArg = lastStillWanted ? resumeArg?.call() : null;
    if (!lastStillWanted) {
      calls.add('apply declined');
      return false;
    }
    calls.add('apply ${u.version}');
    return true;
  }

  @override
  void discard(PreparedUpdate u) => calls.add('discard');

  @override
  String? takeFailedVersion() {
    final v = failedMarker;
    failedMarker = null;
    return v;
  }

  @override
  bool swapInProgress({DateTime? now}) => swapRunning;

  @override
  void cleanUpAfterSwap({bool keepBackup = false}) =>
      calls.add(keepBackup ? 'cleanUp keepBackup' : 'cleanUp');

  @override
  void confirmStarted() => calls.add('confirm');
}

void main() {
  late ProviderContainer c;
  late FakeUpdater u;
  late bool hidden;
  late int exits;

  Future<void> setUpWith({
    Settings settings = const Settings(),
    Map<String, Object> prefs = const {},
  }) async {
    SharedPreferences.setMockInitialValues({
      ...prefs,
      'flutter.$settingsKey': jsonEncode(settings.toJson()),
    });
    final p = await SharedPreferences.getInstance();
    c = ProviderContainer(
      overrides: [sharedPrefsProvider.overrideWithValue(p)],
    );
    addTearDown(c.dispose);
    u = FakeUpdater();
    hidden = false;
    exits = 0;
    c.read(updateProvider.notifier).isHidden = () => hidden;
  }

  Future<void> start() async {
    await c
        .read(updateProvider.notifier)
        .start(u, onReadyToExit: () => exits++);
    await pumpEventQueue();
  }

  UpdateStatus status() => c.read(updateProvider);

  group('policy', () {
    test('check interval is 1 hour, idle needs 10 minutes', () {
      expect(updateCheckInterval, const Duration(hours: 1));
      expect(autoSwapIdle, const Duration(minutes: 10));
    });

    test('auto swap: hidden always, widget only idle and not busy', () {
      const idle = Duration(minutes: 10);
      const active = Duration(minutes: 9, seconds: 59);
      for (final busy in [false, true]) {
        expect(
          autoSwapAllowed(AppView.hidden, idle: active, busy: busy),
          isTrue,
        );
        expect(
          autoSwapAllowed(AppView.dashboard, idle: idle, busy: busy),
          isFalse,
        );
      }
      expect(autoSwapAllowed(AppView.widget, idle: idle, busy: false), isTrue);
      expect(
        autoSwapAllowed(AppView.widget, idle: active, busy: false),
        isFalse,
      );
      expect(autoSwapAllowed(AppView.widget, idle: idle, busy: true), isFalse);
    });

    test(
      'the widget offers ready or available updates, not blocked or failed',
      () {
        const r = ReleaseInfo(version: '0.3.1', notes: '', assets: []);
        expect(
          updateOffered(
            const UpdateStatus(phase: UpdatePhase.ready, readyVersion: '0.3.1'),
          ),
          '0.3.1',
        );
        expect(updateOffered(const UpdateStatus(available: r)), '0.3.1');
        expect(
          updateOffered(const UpdateStatus(available: r, blocked: '개발 빌드')),
          isNull,
        );
        expect(
          updateOffered(
            const UpdateStatus(
              phase: UpdatePhase.ready,
              readyVersion: '0.3.1',
              blocked: '개발 빌드',
            ),
          ),
          isNull,
        );
        expect(
          updateOffered(
            const UpdateStatus(available: r),
            failedVersion: '0.3.1',
          ),
          isNull,
        );
        for (final busy in [
          UpdatePhase.checking,
          UpdatePhase.downloading,
          UpdatePhase.installing,
        ]) {
          expect(
            updateOffered(UpdateStatus(available: r, phase: busy)),
            isNull,
          );
        }
        expect(updateOffered(const UpdateStatus()), isNull);
      },
    );
  });

  testWidgets('checks again every hour, not sooner', (t) async {
    await t.runAsync(
      () => setUpWith(
        settings: const Settings(updatePolicy: UpdatePolicy.notifyOnly),
      ),
    );
    final n = c.read(updateProvider.notifier);
    await n.start(u, onReadyToExit: () => exits++);
    await t.pump();
    expect(u.calls.where((c) => c == 'check'), hasLength(1));
    await t.pump(const Duration(minutes: 59));
    expect(u.calls.where((c) => c == 'check'), hasLength(1));
    await t.pump(const Duration(minutes: 1));
    expect(u.calls.where((c) => c == 'check'), hasLength(2));
    await n.stop();
  });

  testWidgets('widget: the idle re-check runs every minute', (t) async {
    await t.runAsync(setUpWith);
    var allowed = false;
    final n = c.read(updateProvider.notifier)..autoSwapNow = () => allowed;
    await n.start(u, onReadyToExit: () => exits++);
    await t.pump();
    expect(status().phase, UpdatePhase.ready);
    allowed = true;
    await t.pump(const Duration(seconds: 59));
    expect(exits, 0);
    await t.pump(const Duration(seconds: 1));
    await t.pump();
    expect(u.calls.last, 'apply 0.2.0');
    expect(exits, 1);
    await n.stop();
  });

  test(
    'widget: installs once the user is idle, checked every minute',
    () async {
      await setUpWith();
      var allowed = false;
      final n = c.read(updateProvider.notifier)..autoSwapNow = () => allowed;
      await start();
      expect(status().phase, UpdatePhase.ready);
      expect(n.recheckScheduled, isTrue);
      expect(exits, 0);
      allowed = true;
      n.maybeProceed();
      await pumpEventQueue();
      expect(u.calls.last, 'apply 0.2.0');
      expect(exits, 1);
      expect(n.recheckScheduled, isFalse);
    },
  );

  test('widget: input right before the swap stops it', () async {
    await setUpWith();
    var allowed = true;
    final n = c.read(updateProvider.notifier)
      ..autoSwapNow = () {
        // Idle at the decision, then the user moves the mouse.
        final a = allowed;
        allowed = false;
        return a;
      };
    await start();
    expect(u.calls.last, 'apply declined');
    expect(status().phase, UpdatePhase.ready);
    expect(exits, 0);
    // Looked at again later, not dropped.
    expect(n.recheckScheduled, isTrue);
  });

  test('manual policy: never swaps on its own, offers the update', () async {
    await setUpWith(
      settings: const Settings(updatePolicy: UpdatePolicy.notifyOnly),
    );
    final n = c.read(updateProvider.notifier)..autoSwapNow = () => true;
    await start();
    expect(u.calls, ['cleanUp', 'check']);
    expect(n.recheckScheduled, isFalse);
    expect(n.offeredVersion, '0.2.0');
  });

  test('the mode to come back in is taken at the swap itself', () async {
    await setUpWith();
    var mode = WindowMode.dashboard;
    u.applyGate = Completer<void>();
    c.read(updateProvider.notifier)
      ..autoSwapNow = (() => true)
      ..currentMode = () => mode;
    await start();
    // Switched while the download was checked and unpacked.
    mode = WindowMode.widget;
    u.applyGate!.complete();
    await pumpEventQueue();
    expect(u.calls.last, 'apply 0.2.0');
    expect(u.lastResumeArg, '--resume-widget');
  });

  test('no mode, no resume argument', () async {
    await setUpWith();
    c.read(updateProvider.notifier)
      ..autoSwapNow = (() => true)
      ..currentMode = () => null;
    await start();
    expect(u.lastResumeArg, '');
  });

  test('app view: a hide for a mode switch is not the tray', () {
    AppView? v({
      bool visible = true,
      bool tray = false,
      bool switching = false,
      WindowMode? mode = WindowMode.widget,
    }) => appViewOf(
      visible: visible,
      trayHidden: tray,
      switching: switching,
      mode: mode,
    );
    expect(v(), AppView.widget);
    expect(v(mode: WindowMode.dashboard), AppView.dashboard);
    expect(v(visible: false, tray: true), AppView.hidden);
    // Hidden only while switching modes: no decision.
    expect(v(visible: false), isNull);
    expect(v(switching: true), isNull);
    expect(v(visible: false, tray: true, switching: true), isNull);
    expect(v(mode: null), isNull);
  });

  test('user idle: any failure counts as present and busy', () {
    final r = safeUserIdle(() => throw StateError('LocalAlloc failed'));
    expect(r.busy, isTrue);
    expect(r.idle, Duration.zero);
    final ok = safeUserIdle(
      () => (idle: const Duration(minutes: 11), busy: false),
    );
    expect(ok.busy, isFalse);
  });

  test('auto: downloads while visible, installs only once hidden', () async {
    await setUpWith();
    await start();
    expect(u.calls, ['cleanUp', 'check', 'prepare 0.2.0']);
    expect(status().phase, UpdatePhase.ready);
    expect(status().readyVersion, '0.2.0');
    expect(exits, 0);

    hidden = true;
    c.read(updateProvider.notifier).maybeProceed();
    await pumpEventQueue();
    expect(u.calls.last, 'apply 0.2.0');
    expect(exits, 1);
  });

  test('the visibility is checked again right before the swap', () async {
    await setUpWith();
    await start();
    hidden = true;
    final n = c.read(updateProvider.notifier);
    // Shown again between the decision and the script start.
    n.isHidden = () {
      final h = hidden;
      hidden = false;
      return h;
    };
    n.maybeProceed();
    await pumpEventQueue();
    expect(u.calls.last, 'apply declined');
    expect(status().phase, UpdatePhase.ready);
    expect(exits, 0);
  });

  test('notifyOnly: never downloads on its own', () async {
    await setUpWith(
      settings: const Settings(updatePolicy: UpdatePolicy.notifyOnly),
    );
    await start();
    hidden = true;
    c.read(updateProvider.notifier).maybeProceed();
    await pumpEventQueue();
    expect(u.calls, ['cleanUp', 'check']);
    expect(status().available?.version, '0.2.0');
  });

  test('no check or second install while one is running', () async {
    await setUpWith(
      settings: const Settings(updatePolicy: UpdatePolicy.notifyOnly),
    );
    await start();
    u.prepareGate = Completer<void>();
    final n = c.read(updateProvider.notifier);
    final first = n.installNow();
    await pumpEventQueue();
    expect(status().phase, UpdatePhase.downloading);
    await n.checkNow();
    await n.installNow();
    expect(u.calls.where((c) => c == 'check'), hasLength(1));
    expect(u.calls.where((c) => c.startsWith('prepare')), hasLength(1));
    expect(status().phase, UpdatePhase.downloading);
    u.prepareGate!.complete();
    await first;
    expect(u.calls.last, 'apply 0.2.0');
    expect(exits, 1);
  });

  test('a failed version is not retried automatically', () async {
    await setUpWith();
    u.prepareError = const UpdateException('검증 실패');
    await start();
    expect(status().error, '검증 실패');
    expect(status().phase, UpdatePhase.idle);
    final prefs = c.read(sharedPrefsProvider);
    expect(prefs.getString(failedUpdateKey), '0.2.0');

    u.prepareError = null;
    await c.read(updateProvider.notifier).checkNow();
    await pumpEventQueue();
    expect(u.calls.where((c) => c.startsWith('prepare')), hasLength(1));
    // The user can still install it by hand.
    await c.read(updateProvider.notifier).installNow();
    expect(u.calls.last, 'apply 0.2.0');
  });

  test('a non-update error is reported in Korean and unlocks', () async {
    await setUpWith();
    u.prepareError = const FileSystemExceptionLike();
    await start();
    expect(status().phase, UpdatePhase.idle);
    expect(status().error, isNotEmpty);
  });

  test('a failed swap from the last run is shown and recorded', () async {
    await setUpWith();
    u.failedMarker = '0.2.0';
    await start();
    expect(status().error, contains('업데이트 실패'));
    expect(u.calls.first, 'cleanUp keepBackup');
    expect(u.calls, isNot(contains('prepare 0.2.0')));
  });

  test('started by the swap script: confirms first', () async {
    await setUpWith();
    await c
        .read(updateProvider.notifier)
        .start(u, onReadyToExit: () => exits++, afterUpdate: true);
    await pumpEventQueue();
    expect(u.calls.take(2), ['confirm', 'cleanUp']);
  });

  test('nothing is cleaned up while a swap script still runs', () async {
    await setUpWith();
    u.swapRunning = true;
    await start();
    expect(u.calls.where((c) => c.startsWith('cleanUp')), isEmpty);
  });

  test('a quit cancels an install that has not started the swap', () async {
    final pending = PreparedUpdate(
      version: '0.2.0',
      workDir: r'C:\Temp\tokmori-update-1',
      sha256: 'b' * 64,
    );
    await setUpWith(
      prefs: {'flutter.$pendingUpdateKey': jsonEncode(pending.toJson())},
    );
    u.applyGate = Completer<void>();
    // Started to the tray: the policy lets the earlier download swap.
    hidden = true;
    final n = c.read(updateProvider.notifier);
    // "At next start": the install of the earlier download is running.
    final started = n.start(u, onReadyToExit: () => exits++);
    await pumpEventQueue();
    expect(status().phase, UpdatePhase.installing);
    // The user quits (tray, widget menu, or closing the dashboard).
    var stopped = false;
    final stopping = n.stop().then((_) => stopped = true);
    await pumpEventQueue();
    expect(stopped, isFalse, reason: 'the quit waits for the install');
    u.applyGate!.complete();
    await stopping;
    await started;
    expect(u.calls.last, 'apply declined');
    expect(exits, 0);
    // Installed at the next start instead.
    final prefs = c.read(sharedPrefsProvider);
    expect(
      PreparedUpdate.fromJson(jsonDecode(prefs.getString(pendingUpdateKey)!))
          ?.version,
      '0.2.0',
    );
    // Nothing new starts after the quit.
    await n.checkNow();
    await n.installNow();
    expect(u.calls.where((c) => c == 'check'), isEmpty);
  });

  test('a download finishing after the quit is kept, not installed', () async {
    await setUpWith();
    u.prepareGate = Completer<void>();
    hidden = true;
    final n = c.read(updateProvider.notifier);
    await start();
    expect(status().phase, UpdatePhase.downloading);
    await n.stop();
    u.prepareGate!.complete();
    await pumpEventQueue();
    expect(u.calls.where((c) => c.startsWith('apply')), isEmpty);
    expect(exits, 0);
    expect(c.read(sharedPrefsProvider).getString(pendingUpdateKey), isNotNull);
  });

  test('a download from an earlier run follows the same rule', () async {
    await setUpWith(
      prefs: {
        'flutter.$pendingUpdateKey': jsonEncode(
          PreparedUpdate(
            version: '0.2.0',
            workDir: r'C:\Temp\tokmori-update-1',
            sha256: 'b' * 64,
          ).toJson(),
        ),
      },
    );
    await start();
    // Shown (dashboard or an active widget): kept ready, not swapped.
    expect(u.calls, ['cleanUp']);
    expect(status().phase, UpdatePhase.ready);
    expect(exits, 0);
    expect(c.read(updateProvider.notifier).recheckScheduled, isTrue);
    hidden = true;
    c.read(updateProvider.notifier).maybeProceed();
    await pumpEventQueue();
    expect(u.calls.last, 'apply 0.2.0');
    expect(exits, 1);
  });

  test('a stale pending download is discarded', () async {
    await setUpWith(
      prefs: {
        'flutter.$pendingUpdateKey': jsonEncode(
          PreparedUpdate(
            version: '0.0.9',
            workDir: r'C:\Temp\tokmori-update-1',
            sha256: 'b' * 64,
          ).toJson(),
        ),
      },
    );
    await start();
    expect(u.calls.take(3), ['cleanUp', 'discard', 'check']);
  });
}

/// Something thrown that is not an [UpdateException].
class FileSystemExceptionLike implements Exception {
  const FileSystemExceptionLike();
}
