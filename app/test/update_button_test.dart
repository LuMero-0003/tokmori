// Settings: one update button that follows the update state, animated.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/update_controller.dart';
import 'package:tokmori/desktop/updater.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/update_button.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'update_controller_test.dart' show FakeUpdater, release;

final t0 = DateTime(2026, 12, 20, 9);

/// The real [Updater.check] over [client]; no files touched.
class _NetUpdater extends Updater {
  _NetUpdater(http.Client client)
    : super(
        client: client,
        currentVersion: '0.1.0',
        exePath: r'C:\Apps\Tokenmori\tokmori.exe',
        tempDir: r'C:\Temp',
      );
  @override
  String? whyCannotInstall() => null;
  @override
  String? takeFailedVersion() => null;
  @override
  bool swapInProgress({DateTime? now}) => false;
  @override
  void cleanUpAfterSwap({bool keepBackup = false}) {}
}

/// No 30 s clock timer in these tests.
class _Hidden extends AppVisible {
  @override
  bool build() => false;
}

/// Lets a test put the controller in any state.
class _Updates extends UpdateNotifier {
  void set(UpdateStatus s) => state = s;
}

void main() {
  group('button state', () {
    UpdateButtonKind kind(UpdateStatus s, [String? offered]) =>
        updateButtonFor(s, offered: offered);

    test('each phase maps to one button', () {
      expect(kind(const UpdateStatus()), UpdateButtonKind.check);
      expect(
        kind(const UpdateStatus(phase: UpdatePhase.checking)),
        UpdateButtonKind.checking,
      );
      expect(
        kind(const UpdateStatus(phase: UpdatePhase.downloading)),
        UpdateButtonKind.preparing,
      );
      expect(
        kind(const UpdateStatus(phase: UpdatePhase.ready)),
        UpdateButtonKind.install,
      );
      expect(
        kind(const UpdateStatus(phase: UpdatePhase.installing)),
        UpdateButtonKind.installing,
      );
      // Found by a check, not downloaded (notifyOnly): offered like the
      // menu's "업데이트 설치".
      expect(
        kind(const UpdateStatus(available: release), '0.2.0'),
        UpdateButtonKind.install,
      );
      // Found but not offered (blocked here, or failed before).
      expect(
        kind(const UpdateStatus(available: release)),
        UpdateButtonKind.check,
      );
      expect(updateButtonLabel(UpdateButtonKind.check), '업데이트 확인');
      expect(updateButtonLabel(UpdateButtonKind.install), '업데이트 하기');
    });

    test('a failed check never reads as up to date', () {
      final now = t0.add(const Duration(hours: 3));
      final failed = UpdateStatus(
        checkFailure: '인터넷에 연결할 수 없어 확인하지 못했어요',
        lastCheckedAt: t0,
      );
      final line = updateStatusLine(failed, now: now);
      expect(line.text, '인터넷에 연결할 수 없어 확인하지 못했어요 · 마지막 확인 3시간 전');
      expect(line.problem, isTrue);
      expect(line.text, isNot(contains('최신')));
      final never = updateStatusLine(
        const UpdateStatus(checkFailure: '응답이 늦어 확인하지 못했어요'),
        now: now,
      );
      expect(never.text, '응답이 늦어 확인하지 못했어요');
      final ok = updateStatusLine(UpdateStatus(lastCheckedAt: t0), now: now);
      expect(ok.text, '최신 버전이에요 · 3시간 전 확인');
      expect(ok.problem, isFalse);
      expect(updateStatusLine(const UpdateStatus(), now: now).text, '');
    });

    test('the download percentage is shown, without a new fade key', () {
      final a = updateStatusLine(
        const UpdateStatus(
          phase: UpdatePhase.downloading,
          available: release,
          progress: 0.42,
        ),
        now: t0,
      );
      final b = updateStatusLine(
        const UpdateStatus(
          phase: UpdatePhase.downloading,
          available: release,
          progress: 0.43,
        ),
        now: t0,
      );
      expect(a.text, '새 버전 0.2.0 준비 중 · 42%');
      expect(a.key, b.key);
    });
  });

  group('controller', () {
    late ProviderContainer c;
    late FakeUpdater u;
    late DateTime now;

    Future<void> setUpWith({
      Settings settings = const Settings(),
      Map<String, Object> prefs = const {},
    }) async {
      SharedPreferences.setMockInitialValues({
        ...prefs,
        'flutter.$settingsKey': jsonEncode(settings.toJson()),
      });
      final p = await SharedPreferences.getInstance();
      now = t0;
      c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(p),
          clockProvider.overrideWithValue(() => now),
        ],
      );
      addTearDown(c.dispose);
      u = FakeUpdater();
    }

    Future<void> start() async {
      await c.read(updateProvider.notifier).start(u, onReadyToExit: () {});
      await pumpEventQueue();
    }

    UpdateStatus status() => c.read(updateProvider);

    test('a successful check is remembered, across a restart', () async {
      await setUpWith();
      u.latest = null;
      await start();
      expect(status().lastCheckedAt, t0);
      expect(status().checkFailure, isNull);
      final prefs = c.read(sharedPrefsProvider);
      // A new run starts with the last successful check.
      final c2 = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(c2.dispose);
      expect(c2.read(updateProvider).lastCheckedAt, t0);
    });

    test('a failed check says why and keeps the last success', () async {
      await setUpWith();
      u.latest = null;
      await start();
      now = t0.add(const Duration(hours: 1));
      u.checkError = const ReleaseCheckException(ReleaseCheckFailure.network);
      await c.read(updateProvider.notifier).checkNow();
      expect(status().phase, UpdatePhase.idle);
      expect(status().checkFailure, '인터넷에 연결할 수 없어 확인하지 못했어요');
      expect(status().lastCheckedAt, t0);
      expect(status().error, isNull, reason: 'not a banner error');
      // The next success clears it.
      u.checkError = null;
      now = t0.add(const Duration(hours: 2));
      await c.read(updateProvider.notifier).checkNow();
      expect(status().checkFailure, isNull);
      expect(status().lastCheckedAt, now);
    });

    test(
      'review 0.3.5 #3: a TLS failure leaves "checking"; checks go on',
      () async {
        await setUpWith();
        var calls = 0;
        final net = _NetUpdater(
          MockClient((_) async {
            calls++;
            throw const HandshakeException('bad certificate');
          }),
        );
        await c.read(updateProvider.notifier).start(net, onReadyToExit: () {});
        await pumpEventQueue();
        expect(status().phase, UpdatePhase.idle);
        expect(status().checkFailure, '인터넷에 연결할 수 없어 확인하지 못했어요');
        await c.read(updateProvider.notifier).checkNow();
        expect(calls, 2, reason: 'the next check runs');
      },
    );

    test('review 0.3.5 #3: any other error from a check also leaves '
        '"checking"', () async {
      await setUpWith();
      u.checkError = StateError('boom');
      await start();
      expect(status().phase, UpdatePhase.idle);
      expect(status().checkFailure, isNotNull);
      expect(status().lastCheckedAt, isNull);
    });

    test('review 0.3.5 #8: a newer release without its files is not "up to '
        'date" and not a successful check', () async {
      await setUpWith();
      final body = jsonEncode({
        'tag_name': 'v9.0.0',
        'body': '',
        'assets': <Object>[],
      });
      final net = _NetUpdater(
        MockClient((_) async => http.Response.bytes(utf8.encode(body), 200)),
      );
      await c.read(updateProvider.notifier).start(net, onReadyToExit: () {});
      await pumpEventQueue();
      expect(status().available, isNull);
      expect(status().lastCheckedAt, isNull);
      expect(status().checkFailure, contains('아직'));
      expect(updateStatusLine(status(), now: t0).text, isNot(contains('최신')));
    });

    test('every failure kind has its own wording', () {
      final texts = {
        for (final k in ReleaseCheckFailure.values)
          releaseCheckMessage(ReleaseCheckException(k, 500)),
      };
      expect(texts, hasLength(ReleaseCheckFailure.values.length));
      for (final t in texts) {
        expect(t, endsWith('확인하지 못했어요'));
        expect(t, isNot(contains('github')));
      }
    });

    test('a found release keeps showing when a later check fails', () async {
      await setUpWith();
      await start();
      expect(status().available?.version, '0.2.0');
      u.checkError = const ReleaseCheckException(
        ReleaseCheckFailure.rateLimited,
        403,
      );
      await c.read(updateProvider.notifier).checkNow();
      expect(status().available?.version, '0.2.0');
      expect(c.read(updateProvider.notifier).offeredVersion, '0.2.0');
    });

    test('download progress is passed on in whole percents', () async {
      await setUpWith(
        settings: const Settings(updatePolicy: UpdatePolicy.auto),
      );
      u.prepareGate = Completer<void>();
      u.progressSteps = [(0, 1000), (420, 1000), (424, 1000)];
      await start();
      expect(status().phase, UpdatePhase.downloading);
      expect(status().progress, 0.42);
      u.prepareGate!.complete();
      await pumpEventQueue();
      expect(status().phase, UpdatePhase.ready);
      expect(status().progress, isNull);
    });
  });

  group('tile', () {
    Future<(ProviderContainer, FakeUpdater)> pumpTile(
      WidgetTester t, {
      Settings settings = const Settings(),
      Map<String, Object> prefs = const {},
      bool start = true,
      bool reduced = false,
    }) async {
      SharedPreferences.setMockInitialValues({
        ...prefs,
        'flutter.$settingsKey': jsonEncode(settings.toJson()),
      });
      final p = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(p),
          clockProvider.overrideWithValue(() => t0),
          appVisibleProvider.overrideWith(_Hidden.new),
        ],
      );
      addTearDown(c.dispose);
      final u = FakeUpdater();
      if (start) {
        await t.runAsync(
          () => c.read(updateProvider.notifier).start(u, onReadyToExit: () {}),
        );
        await t.pump();
      }
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: tokTheme(Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: const Scaffold(
                body: Center(
                  child: SizedBox(width: 520, child: UpdateSettingsTile()),
                ),
              ),
            ),
          ),
        ),
      );
      return (c, u);
    }

    testWidgets('found by the hourly check before Settings opened: '
        '"업데이트 하기" installs by the menu path (notifyOnly)', (t) async {
      final (c, u) = await pumpTile(
        t,
        settings: const Settings(updatePolicy: UpdatePolicy.notifyOnly),
      );
      await t.pumpAndSettle();
      expect(find.text('업데이트 하기'), findsOneWidget);
      expect(find.text('새 버전 0.2.0이 있어요'), findsOneWidget);
      await t.tap(find.text('업데이트 하기'));
      await t.runAsync(pumpEventQueue);
      await t.pump();
      expect(u.calls, containsAllInOrder(['prepare 0.2.0', 'apply 0.2.0']));
      expect(c.read(updateProvider).phase, UpdatePhase.installing);
    });

    testWidgets('a download pending from the last run is ready at once '
        '(auto)', (t) async {
      final pending = PreparedUpdate(
        version: '0.2.0',
        workDir: r'C:\Temp\tokmori-update-1',
        sha256: 'a' * 64,
      );
      final (c, u) = await pumpTile(
        t,
        settings: const Settings(updatePolicy: UpdatePolicy.auto),
        prefs: {'flutter.$pendingUpdateKey': jsonEncode(pending.toJson())},
      );
      await t.pumpAndSettle();
      expect(c.read(updateProvider).phase, UpdatePhase.ready);
      expect(find.text('업데이트 하기'), findsOneWidget);
      expect(find.text('새 버전 0.2.0 설치 준비 완료'), findsOneWidget);
      await t.tap(find.text('업데이트 하기'));
      await t.runAsync(pumpEventQueue);
      expect(u.calls, contains('apply 0.2.0'));
    });

    testWidgets('a failed check: "업데이트 확인" again, with the reason and '
        'the last success', (t) async {
      final (c, u) = await pumpTile(
        t,
        prefs: {
          'flutter.$lastUpdateCheckKey': t0
              .subtract(const Duration(days: 2))
              .toUtc()
              .toIso8601String(),
        },
        start: false,
      );
      u.checkError = const ReleaseCheckException(ReleaseCheckFailure.timeout);
      await t.runAsync(
        () => c.read(updateProvider.notifier).start(u, onReadyToExit: () {}),
      );
      await t.pumpAndSettle();
      expect(find.text('업데이트 확인'), findsOneWidget);
      expect(find.text('응답이 늦어 확인하지 못했어요 · 마지막 확인 2일 전'), findsOneWidget);
      expect(find.textContaining('최신'), findsNothing);
    });
  });

  group('animation', () {
    Future<_Updates> pumpStatic(
      WidgetTester t,
      UpdateStatus s, {
      bool reduced = false,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final p = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(p),
          clockProvider.overrideWithValue(() => t0),
          appVisibleProvider.overrideWith(_Hidden.new),
          updateProvider.overrideWith(_Updates.new),
        ],
      );
      addTearDown(c.dispose);
      final n = c.read(updateProvider.notifier) as _Updates;
      n.set(s);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            theme: tokTheme(Brightness.light),
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: const Scaffold(
                body: Center(
                  child: SizedBox(width: 520, child: UpdateSettingsTile()),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pump();
      return n;
    }

    Finder button() => find.byKey(const ValueKey('update-button'));
    double scaleOf(WidgetTester t) {
      final tr = t.widget<Transform>(
        find
            .descendant(
              of: find.byKey(const ValueKey('update-pulse')),
              matching: find.byType(Transform),
            )
            .first,
      );
      return tr.transform.getMaxScaleOnAxis();
    }

    /// Nothing animates: after the last transition's own frames, no frame
    /// is asked for and no ticker runs.
    Future<bool> resting(WidgetTester t) async {
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      return !t.binding.hasScheduledFrame &&
          SchedulerBinding.instance.transientCallbackCount == 0;
    }

    testWidgets('labels cross-fade and the button resizes over ~190 ms', (
      t,
    ) async {
      final n = await pumpStatic(t, UpdateStatus(lastCheckedAt: t0));
      expect(await resting(t), isTrue, reason: 'nothing ticks while idle');
      final w0 = t.getSize(button()).width;
      final h0 = t.getSize(find.byType(UpdateSettingsTile)).height;

      n.set(UpdateStatus(phase: UpdatePhase.checking, lastCheckedAt: t0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 90));
      expect(find.text('업데이트 확인'), findsOneWidget);
      expect(find.text('확인 중'), findsOneWidget);
      final wMid = t.getSize(button()).width;
      expect(wMid, lessThan(w0));
      await t.pump(const Duration(milliseconds: 150));
      expect(find.text('업데이트 확인'), findsNothing);
      final w1 = t.getSize(button()).width;
      expect(w1, lessThan(wMid));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(t.getSize(find.byType(UpdateSettingsTile)).height, h0);

      n.set(
        const UpdateStatus(
          phase: UpdatePhase.downloading,
          available: release,
          progress: 0.3,
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final bar = t.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.value, 0.3);
      expect(t.getSize(find.byType(UpdateSettingsTile)).height, h0);

      n.set(
        const UpdateStatus(phase: UpdatePhase.ready, readyVersion: '0.2.0'),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));
      expect(scaleOf(t), greaterThan(1.0), reason: 'one gentle pulse');
      await t.pump(const Duration(milliseconds: 600));
      expect(scaleOf(t), 1.0);
      expect(find.text('업데이트 하기'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(t.getSize(find.byType(UpdateSettingsTile)).height, h0);
      expect(
        await resting(t),
        isTrue,
        reason: 'the pulse runs once, then stops',
      );
      await t.pump(const Duration(seconds: 2));
      expect(await resting(t), isTrue);
    });

    testWidgets('the result text fades in', (t) async {
      final n = await pumpStatic(
        t,
        UpdateStatus(phase: UpdatePhase.checking, lastCheckedAt: t0),
      );
      n.set(UpdateStatus(lastCheckedAt: t0));
      await t.pump();
      await t.pump(const Duration(milliseconds: 60));
      final fade = t.widget<FadeTransition>(
        find
            .ancestor(
              of: find.text('최신 버전이에요 · 방금 확인'),
              matching: find.byType(FadeTransition),
            )
            .first,
      );
      expect(fade.opacity.value, inExclusiveRange(0.0, 1.0));
      await t.pump(const Duration(milliseconds: 300));
      expect(await resting(t), isTrue);
    });

    testWidgets('reduced motion: states switch at once, no pulse', (t) async {
      final n = await pumpStatic(t, const UpdateStatus(), reduced: true);
      n.set(const UpdateStatus(phase: UpdatePhase.checking));
      await t.pump();
      expect(find.text('업데이트 확인'), findsNothing);
      expect(find.text('확인 중'), findsOneWidget);
      // A still hourglass, like the dashboard banner (0.3.5 review #12).
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byIcon(Icons.hourglass_empty_rounded), findsOneWidget);
      expect(await resting(t), isTrue, reason: 'nothing turns');
      n.set(
        const UpdateStatus(phase: UpdatePhase.ready, readyVersion: '0.2.0'),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      expect(find.text('확인 중'), findsNothing);
      expect(scaleOf(t), 1.0);
      expect(await resting(t), isTrue);
    });

    testWidgets('review 0.3.5 #12: one button label for assistive tech '
        'during a cross-fade; progress has a value', (t) async {
      final sem = t.ensureSemantics();
      final n = await pumpStatic(t, const UpdateStatus());
      n.set(const UpdateStatus(phase: UpdatePhase.checking));
      await t.pump();
      await t.pump(const Duration(milliseconds: 90));
      expect(find.text('업데이트 확인'), findsOneWidget, reason: 'still fading');
      expect(find.bySemanticsLabel(RegExp('업데이트 확인')), findsNothing);
      expect(find.bySemanticsLabel(RegExp('확인 중')), findsWidgets);
      n.set(
        const UpdateStatus(
          phase: UpdatePhase.downloading,
          available: release,
          progress: 0.42,
        ),
      );
      await t.pump(const Duration(milliseconds: 400));
      final bar = t.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(bar.semanticsValue, '42%');
      sem.dispose();
    });
  });
}
