import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/notifier.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

void main() {
  final codex5h = codexSnap().windows.first;

  test('threshold title and body', () {
    final e = AlertEvent(
      kind: AlertKind.threshold,
      provider: ProviderId.codex,
      window: codex5h,
      threshold: 80,
    );
    expect(alertTitle(e), 'Codex 5시간 한도 80% 도달');
    expect(alertBody(e, fixedNow), '35분 뒤 리셋돼요');
  });

  test('reset title', () {
    final e = AlertEvent(
      kind: AlertKind.reset,
      provider: ProviderId.claude,
      window: claudeSnap().windows[1],
    );
    expect(alertTitle(e), 'Claude 주간 한도가 리셋됐어요');
  });

  test('alerts are sent only when enabled and state persists', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final sent = <String>[];
    final service = AlertService(
      prefs: prefs,
      send: (title, body) async => sent.add(title),
      clock: () => fixedNow,
    );
    service.onSnapshots(
      {ProviderId.codex: codexSnap(fiveHour: 70)},
      thresholds: const [80, 95],
      notify: true,
    );
    expect(sent, isEmpty);
    service.onSnapshots(
      {ProviderId.codex: codexSnap(fiveHour: 85)},
      thresholds: const [80, 95],
      notify: false,
    );
    expect(sent, isEmpty);
    await service.flush();
    expect(prefs.getString(alertsKey), isNotNull);

    // A new service (the app after a restart) reads the persisted state:
    // the same 85% must not alert again, because 80 already fired. Without
    // the restored state this would send the 80% alert.
    final again = AlertService(
      prefs: prefs,
      send: (title, body) async => sent.add(title),
      clock: () => fixedNow,
    );
    again.onSnapshots(
      {ProviderId.codex: codexSnap(fiveHour: 85)},
      thresholds: const [80, 95],
      notify: true,
    );
    expect(sent, isEmpty);
    again.onSnapshots(
      {ProviderId.codex: codexSnap(fiveHour: 96)},
      thresholds: const [80, 95],
      notify: true,
    );
    expect(sent, ['Codex 5시간 한도 95% 도달']);
  });

  test('a damaged alerts value of the wrong type is reset', () async {
    SharedPreferences.setMockInitialValues({alertsKey: 42});
    final prefs = await SharedPreferences.getInstance();
    final sent = <String>[];
    final service = AlertService(
      prefs: prefs,
      send: (title, body) async => sent.add(title),
      clock: () => fixedNow,
    );
    service.onSnapshots(
      {ProviderId.codex: codexSnap(fiveHour: 85)},
      thresholds: const [80, 95],
      notify: true,
    );
    expect(sent, ['Codex 5시간 한도 80% 도달']);
    await service.flush();
    expect(prefs.get(alertsKey), isA<String>());
  });

  group('알림 1시간 끄기', () {
    test('labels say what is left', () {
      expect(alertMuteLabel(null), '알림 1시간 끄기');
      expect(alertMuteLabel(const Duration(minutes: 37)), '알림 끔 · 37분 남음');
      // Rounded up: never "0분".
      expect(alertMuteLabel(const Duration(seconds: 20)), '알림 끔 · 1분 남음');
      expect(alertMuteLabel(Duration.zero), '알림 1시간 끄기');
    });

    late SharedPreferences prefs;
    late DateTime wall;
    late Duration mono;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      wall = fixedNow;
      mono = Duration.zero;
    });
    ProviderContainer make() {
      final c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          clockProvider.overrideWithValue(() => wall),
          monotonicProvider.overrideWithValue(() => mono),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    String? saved() => readStringPref(prefs, alertMuteKey);

    testWidgets('an hour of running time, whatever the wall clock does', (
      t,
    ) async {
      final c = make();
      final mute = c.read(alertMuteProvider.notifier);
      expect(mute.active, isFalse);
      mute.toggle();
      expect(mute.active, isTrue);
      expect(saved(), fixedNow.add(alertMuteSpan).toUtc().toIso8601String());
      // 10 minutes later the clock jumps 2 hours ahead: still 50 left, and
      // the end kept for a restart follows the clock.
      mono = const Duration(minutes: 10);
      wall = fixedNow.add(const Duration(hours: 2, minutes: 10));
      await t.pump(const Duration(minutes: 10));
      expect(mute.active, isTrue);
      expect(mute.left, const Duration(minutes: 50));
      expect(
        saved(),
        wall.add(const Duration(minutes: 50)).toUtc().toIso8601String(),
      );
      // Then 3 hours back: it still ends 60 minutes after it began.
      wall = wall.subtract(const Duration(hours: 3));
      mono = const Duration(minutes: 59);
      await t.pump(const Duration(minutes: 49));
      expect(mute.active, isTrue);
      mono = const Duration(minutes: 60);
      await t.pump(const Duration(minutes: 1));
      expect(c.read(alertMuteProvider), isNull);
      expect(mute.active, isFalse);
      expect(saved(), isNull);
      // Toggling while muted turns it off at once.
      mute.toggle();
      expect(mute.active, isTrue);
      mute.toggle();
      expect(mute.active, isFalse);
      expect(saved(), isNull);
    });

    testWidgets('set: an explicit target, never a toggle (review 2 M-1)', (
      t,
    ) async {
      final c = make();
      final mute = c.read(alertMuteProvider.notifier);
      mute.set(on: false);
      expect(mute.active, isFalse, reason: 'off stays off');
      mute.set(on: true);
      expect(mute.active, isTrue);
      mono = const Duration(minutes: 30);
      mute.set(on: true);
      expect(mute.left, const Duration(minutes: 30), reason: 'not restarted');
      mute.set(on: false);
      expect(mute.active, isFalse);
      expect(saved(), isNull);
    });

    testWidgets('a restart keeps what is left, at most an hour', (t) async {
      await prefs.setString(
        alertMuteKey,
        fixedNow.add(const Duration(minutes: 40)).toUtc().toIso8601String(),
      );
      expect(
        make().read(alertMuteProvider.notifier).left,
        const Duration(minutes: 40),
      );
      // Saved before the clock went back a day: no longer than an hour.
      await prefs.setString(
        alertMuteKey,
        fixedNow.add(const Duration(days: 1)).toUtc().toIso8601String(),
      );
      expect(make().read(alertMuteProvider.notifier).left, alertMuteSpan);
      // An end already past is dropped.
      await prefs.setString(alertMuteKey, fixedNow.toUtc().toIso8601String());
      final c = make();
      expect(c.read(alertMuteProvider.notifier).active, isFalse);
      expect(saved(), isNull);
      await t.pump(const Duration(hours: 2));
    });

    testWidgets('sending follows the pause', (t) async {
      final c = make();
      final mute = c.read(alertMuteProvider.notifier);
      final sent = <String>[];
      final service = AlertService(
        prefs: prefs,
        send: (title, body) async => sent.add(title),
        clock: () => fixedNow,
      );
      void evaluate(Map<ProviderId, ProviderSnapshot> snaps) =>
          service.onSnapshots(
            snaps,
            thresholds: const [80, 95],
            notify: alertsAllowed(enabled: true, mute: mute),
          );
      evaluate({ProviderId.codex: codexSnap(fiveHour: 50)});
      mute.toggle();
      // Crossed while paused: recorded, not sent, and not sent afterwards.
      evaluate({ProviderId.codex: codexSnap(fiveHour: 85)});
      expect(sent, isEmpty);
      mono = alertMuteSpan;
      await t.pump(alertMuteSpan);
      expect(alertsAllowed(enabled: true, mute: mute), isTrue);
      expect(alertsAllowed(enabled: false, mute: mute), isFalse);
      evaluate({ProviderId.codex: codexSnap(fiveHour: 85)});
      expect(sent, isEmpty);
      // A new crossing after the pause is sent.
      evaluate({ProviderId.codex: codexSnap(fiveHour: 96)});
      expect(sent, ['Codex 5시간 한도 95% 도달']);
    });
  });
}
