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
      expect(alertMuteLabel(null, fixedNow), '알림 1시간 끄기');
      expect(
        alertMuteLabel(fixedNow.add(const Duration(minutes: 37)), fixedNow),
        '알림 끔 · 37분 남음',
      );
      // Rounded up: never "0분".
      expect(
        alertMuteLabel(fixedNow.add(const Duration(seconds: 20)), fixedNow),
        '알림 끔 · 1분 남음',
      );
      expect(
        alertMuteLabel(fixedNow.subtract(const Duration(minutes: 1)), fixedNow),
        '알림 1시간 끄기',
      );
    });

    testWidgets('mutes for an hour, persists, ends by itself', (t) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var now = fixedNow;
      ProviderContainer make() {
        final c = ProviderContainer(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            clockProvider.overrideWithValue(() => now),
          ],
        );
        addTearDown(c.dispose);
        return c;
      }

      final c = make();
      expect(c.read(alertMuteProvider), isNull);
      c.read(alertMuteProvider.notifier).toggle();
      final until = fixedNow.add(alertMuteSpan);
      expect(c.read(alertMuteProvider), until);
      expect(
        readStringPref(prefs, alertMuteKey),
        until.toUtc().toIso8601String(),
      );
      // A restart 20 minutes later keeps the same end.
      now = fixedNow.add(const Duration(minutes: 20));
      final c2 = make();
      expect(c2.read(alertMuteProvider), until);
      // At the end it turns itself off and forgets the time.
      now = until;
      await t.pump(const Duration(minutes: 40));
      expect(c2.read(alertMuteProvider), isNull);
      expect(readStringPref(prefs, alertMuteKey), isNull);
      // Toggling while muted turns it off at once.
      c2.read(alertMuteProvider.notifier).toggle();
      expect(c2.read(alertMuteProvider), isNotNull);
      c2.read(alertMuteProvider.notifier).toggle();
      expect(c2.read(alertMuteProvider), isNull);
      expect(readStringPref(prefs, alertMuteKey), isNull);
      // An end already past is dropped on start.
      await prefs.setString(alertMuteKey, fixedNow.toUtc().toIso8601String());
      now = fixedNow.add(const Duration(minutes: 1));
      expect(make().read(alertMuteProvider), isNull);
      await t.pump(const Duration(hours: 2));
    });

    test('crossings while muted are not sent afterwards', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sent = <String>[];
      final service = AlertService(
        prefs: prefs,
        send: (title, body) async => sent.add(title),
        clock: () => fixedNow,
      );
      final low = {ProviderId.codex: codexSnap(fiveHour: 50)};
      service.onSnapshots(low, thresholds: const [80], notify: true);
      sent.clear();
      final high = {ProviderId.codex: codexSnap(fiveHour: 85)};
      // Muted: notify is false, the crossing is still recorded.
      service.onSnapshots(high, thresholds: const [80], notify: false);
      expect(sent, isEmpty);
      service.onSnapshots(high, thresholds: const [80], notify: true);
      expect(sent, isEmpty);
    });
  });
}
