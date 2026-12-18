import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/desktop/notifier.dart';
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
}
