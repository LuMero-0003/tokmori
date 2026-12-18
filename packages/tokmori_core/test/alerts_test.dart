import 'dart:convert';

import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  final now = DateTime.utc(2026, 12, 18, 12);
  final reset1 = DateTime.utc(2026, 12, 18, 15);
  final reset2 = DateTime.utc(2026, 12, 18, 20);

  Map<ProviderId, ProviderSnapshot> snaps(
    double pct, {
    DateTime? resetAt,
    String id = '5h',
    ProviderId provider = ProviderId.codex,
    SnapshotStatus status = SnapshotStatus.ok,
  }) => {
    provider: ProviderSnapshot(
      provider: provider,
      windows: [
        UsageWindow(
          id: id,
          label: '5시간',
          duration: const Duration(hours: 5),
          usedPercent: pct,
          resetAt: resetAt,
        ),
      ],
      fetchedAt: now,
      status: status,
    ),
  };

  List<(AlertKind, int?)> kinds(List<AlertEvent> es) => [
    for (final e in es) (e.kind, e.threshold),
  ];

  group('AlertEvaluator thresholds', () {
    test('70 -> 85 fires 80; 85 -> 90 nothing; 90 -> 96 fires 95', () {
      final ev = AlertEvaluator();
      expect(ev.evaluate(snaps(70, resetAt: reset1), now), isEmpty);
      final e1 = ev.evaluate(snaps(85, resetAt: reset1), now);
      expect(kinds(e1), [(AlertKind.threshold, 80)]);
      expect(e1.single.provider, ProviderId.codex);
      expect(e1.single.window.id, '5h');
      expect(e1.single.window.usedPercent, 85);
      expect(ev.evaluate(snaps(90, resetAt: reset1), now), isEmpty);
      expect(kinds(ev.evaluate(snaps(96, resetAt: reset1), now)), [
        (AlertKind.threshold, 95),
      ]);
      expect(ev.evaluate(snaps(99, resetAt: reset1), now), isEmpty);
    });

    test('10 -> 96 on first sight fires only 95', () {
      final ev = AlertEvaluator();
      expect(kinds(ev.evaluate(snaps(96, resetAt: reset1), now)), [
        (AlertKind.threshold, 95),
      ]);
      expect(ev.evaluate(snaps(97, resetAt: reset1), now), isEmpty);
    });

    test('crossing two thresholds at once fires only the highest', () {
      final ev = AlertEvaluator();
      ev.evaluate(snaps(10, resetAt: reset1), now);
      expect(kinds(ev.evaluate(snaps(96, resetAt: reset1), now)), [
        (AlertKind.threshold, 95),
      ]);
    });

    test('custom thresholds', () {
      final ev = AlertEvaluator(thresholds: const [50, 90]);
      expect(kinds(ev.evaluate(snaps(55), now)), [(AlertKind.threshold, 50)]);
    });
  });

  group('AlertEvaluator reset cycles', () {
    test('resetAt moves later and 96 -> 3 -> reset; then 3 -> 81 fires 80', () {
      final ev = AlertEvaluator();
      ev.evaluate(snaps(96, resetAt: reset1), now);
      final r = ev.evaluate(snaps(3, resetAt: reset2), now);
      expect(kinds(r), [(AlertKind.reset, null)]);
      expect(r.single.window.usedPercent, 3);
      expect(kinds(ev.evaluate(snaps(81, resetAt: reset2), now)), [
        (AlertKind.threshold, 80),
      ]);
    });

    test('new cycle from below 50 emits no reset event', () {
      final ev = AlertEvaluator();
      ev.evaluate(snaps(40, resetAt: reset1), now);
      expect(ev.evaluate(snaps(1, resetAt: reset2), now), isEmpty);
    });

    test('resetAt jitter of a few seconds is not a new cycle', () {
      final ev = AlertEvaluator();
      ev.evaluate(snaps(96, resetAt: reset1), now);
      expect(
        ev.evaluate(
          snaps(96, resetAt: reset1.add(const Duration(seconds: 1))),
          now,
        ),
        isEmpty,
      );
    });

    test('resetAt null: 90 -> 60 is a reset; 90 -> 75 is not', () {
      final a = AlertEvaluator();
      a.evaluate(snaps(90), now);
      expect(kinds(a.evaluate(snaps(60), now)), [(AlertKind.reset, null)]);

      final b = AlertEvaluator();
      b.evaluate(snaps(90), now);
      expect(b.evaluate(snaps(75), now), isEmpty);
    });

    test('first observation never fires a reset', () {
      final ev = AlertEvaluator();
      expect(ev.evaluate(snaps(3, resetAt: reset2), now), isEmpty);
    });

    test('stale snapshot -> no events, state unchanged', () {
      final ev = AlertEvaluator();
      ev.evaluate(snaps(70, resetAt: reset1), now);
      final before = jsonEncode(ev.state.toJson());
      expect(
        ev.evaluate(
          snaps(99, resetAt: reset2, status: SnapshotStatus.stale),
          now,
        ),
        isEmpty,
      );
      expect(jsonEncode(ev.state.toJson()), before);
    });

    test('windows are tracked per provider and window id', () {
      final ev = AlertEvaluator();
      ev.evaluate(snaps(85, provider: ProviderId.claude), now);
      expect(kinds(ev.evaluate(snaps(85, provider: ProviderId.codex), now)), [
        (AlertKind.threshold, 80),
      ]);
      expect(
        kinds(
          ev.evaluate(snaps(85, provider: ProviderId.codex, id: '7d'), now),
        ),
        [(AlertKind.threshold, 80)],
      );
    });
  });

  group('AlertState', () {
    test('JSON round trip', () {
      final ev = AlertEvaluator();
      ev.evaluate(snaps(96, resetAt: reset1), now);
      ev.evaluate(snaps(50, provider: ProviderId.claude, id: '7d'), now);
      final json =
          jsonDecode(jsonEncode(ev.state.toJson())) as Map<String, dynamic>;
      final restored = AlertState.fromJson(json);
      expect(restored, ev.state);

      // A restored evaluator remembers what already fired.
      final ev2 = AlertEvaluator(state: restored);
      expect(ev2.evaluate(snaps(97, resetAt: reset1), now), isEmpty);
    });

    test('garbage JSON -> empty state, no throw', () {
      expect(AlertState.fromJson({'entries': 'x'}), AlertState());
      expect(
        AlertState.fromJson({
          'entries': {
            'codex|5h': {'fired': 'x', 'percent': 'y'},
            'bad': 3,
          },
        }).toJson(),
        isA<Map<String, dynamic>>(),
      );
    });

    test('passing state to an evaluator does not mutate the original', () {
      final original = AlertState();
      final ev = AlertEvaluator(state: original);
      ev.evaluate(snaps(85), now);
      expect(original, AlertState());
      expect(ev.state, isNot(AlertState()));
    });
  });
}
