import 'dart:convert';

import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

UsageWindow w(String id, double pct, {Duration? d, DateTime? resetAt}) =>
    UsageWindow(
      id: id,
      label: id,
      duration: d,
      usedPercent: pct,
      resetAt: resetAt,
    );

ProviderSnapshot snap(
  ProviderId p,
  List<UsageWindow> windows, {
  SnapshotStatus status = SnapshotStatus.ok,
}) => ProviderSnapshot(
  provider: p,
  windows: windows,
  fetchedAt: DateTime.utc(2026, 12, 18),
  status: status,
);

void main() {
  const h5 = Duration(hours: 5);
  const d7 = Duration(days: 7);

  group('selectRings', () {
    test('5h, 7d, 7d:fable -> outer 5h, inner 7d, extras fable', () {
      final fable = w('7d:fable', 5, d: d7);
      final sel = selectRings([w('7d', 27, d: d7), fable, w('5h', 2, d: h5)]);
      expect(sel.outer!.id, '5h');
      expect(sel.inner!.id, '7d');
      expect(sel.extras, [fable]);
    });

    test('one window -> outer only', () {
      final sel = selectRings([w('weekly', 3, d: d7)]);
      expect(sel.outer!.id, 'weekly');
      expect(sel.inner, isNull);
      expect(sel.extras, isEmpty);
    });

    test('empty -> nothing', () {
      final sel = selectRings(const []);
      expect(sel.outer, isNull);
      expect(sel.inner, isNull);
      expect(sel.extras, isEmpty);
    });

    test('scoped ids always go to extras', () {
      final sel = selectRings([w('7d:fable', 5, d: d7), w('5h', 1, d: h5)]);
      expect(sel.outer!.id, '5h');
      expect(sel.inner, isNull);
      expect(sel.extras.map((e) => e.id), ['7d:fable']);
    });

    test('scoped only: the fullest scoped window becomes the outer ring', () {
      final opus = w('7d:opus', 12, d: d7);
      final fable = w('7d:fable', 40, d: d7);
      final sel = selectRings([opus, fable]);
      expect(sel.outer, fable);
      expect(sel.inner, isNull);
      expect(sel.extras, [opus]);
    });

    test('scoped only: a tie keeps input order', () {
      final a = w('7d:a', 30, d: d7);
      final b = w('7d:b', 30, d: d7);
      final sel = selectRings([a, b]);
      expect(sel.outer, a);
      expect(sel.extras, [b]);
    });

    test('scoped only: one window -> outer only', () {
      final fable = w('7d:fable', 5, d: d7);
      final sel = selectRings([fable]);
      expect(sel.outer, fable);
      expect(sel.inner, isNull);
      expect(sel.extras, isEmpty);
    });

    test('shortest outer, next shortest inner, the rest ascending', () {
      const d30 = Duration(days: 30);
      final sel = selectRings([
        w('30d', 1, d: d30),
        w('7d', 2, d: d7),
        w('5h', 3, d: h5),
      ]);
      expect(sel.outer!.id, '5h');
      expect(sel.inner!.id, '7d');
      expect(sel.extras.map((e) => e.id), ['30d']);
      final more = selectRings([
        w('30d', 1, d: d30),
        w('24h', 2, d: const Duration(hours: 24)),
        w('7d', 2, d: d7),
        w('5h', 3, d: h5),
      ]);
      expect(more.inner!.id, '24h');
      expect(more.extras.map((e) => e.id), ['7d', '30d']);
    });

    test('scoped extras follow the unscoped ones in input order', () {
      const d30 = Duration(days: 30);
      final sel = selectRings([
        w('7d:fable', 5, d: d7),
        w('30d', 1, d: d30),
        w('5h:x', 5, d: h5),
        w('7d', 2, d: d7),
        w('5h', 3, d: h5),
      ]);
      expect(sel.outer!.id, '5h');
      expect(sel.inner!.id, '7d');
      expect(sel.extras.map((e) => e.id), ['30d', '7d:fable', '5h:x']);
    });
  });

  group('inGrace / showsStale (review A1)', () {
    final t = DateTime.utc(2026, 12, 18, 12);
    final failed =
        snap(ProviderId.claude, [
          w('5h', 10, d: h5),
        ], status: SnapshotStatus.stale).copyWith(
          failure: FailureReason.rateLimited,
          graceUntil: t.add(const Duration(minutes: 5)),
        );

    test('recent values after a passing failure show as current', () {
      expect(inGrace(failed, t), isTrue);
      expect(showsStale(failed, t), isFalse);
    });

    test('past the grace they show as old', () {
      final later = t.add(const Duration(minutes: 5));
      expect(inGrace(failed, later), isFalse);
      expect(showsStale(failed, later), isTrue);
    });

    test('no grace without values, without graceUntil, or when ok', () {
      expect(inGrace(failed.copyWith(windows: const []), t), isFalse);
      expect(inGrace(failed.copyWith(graceUntil: null), t), isFalse);
      expect(showsStale(failed.copyWith(graceUntil: null), t), isTrue);
      final ok = failed.copyWith(status: SnapshotStatus.ok);
      expect(inGrace(ok, t), isFalse);
      expect(showsStale(ok, t), isFalse);
    });
  });

  group('moriStageFor', () {
    MoriStage stageAt(double pct) => moriStageFor([
      snap(ProviderId.claude, [w('5h', pct, d: h5)]),
    ]);

    test('thresholds', () {
      expect(stageAt(49.9), MoriStage.calm);
      expect(stageAt(50), MoriStage.puffed);
      expect(stageAt(79.9), MoriStage.puffed);
      expect(stageAt(80), MoriStage.bursting);
      expect(stageAt(99.9), MoriStage.bursting);
      expect(stageAt(100), MoriStage.asleep);
    });

    test('uses highest window across snapshots, including stale', () {
      final stage = moriStageFor([
        snap(ProviderId.claude, [w('5h', 10, d: h5)]),
        snap(ProviderId.codex, [
          w('5h', 85, d: h5),
        ], status: SnapshotStatus.stale),
      ]);
      expect(stage, MoriStage.bursting);
    });

    test('ignores needsLogin/notInstalled/error and empty snapshots', () {
      final stage = moriStageFor([
        snap(ProviderId.claude, [
          w('5h', 100, d: h5),
        ], status: SnapshotStatus.error),
        snap(ProviderId.codex, [
          w('5h', 100, d: h5),
        ], status: SnapshotStatus.needsLogin),
        snap(ProviderId.antigravity, [
          w('weekly', 100, d: d7),
        ], status: SnapshotStatus.notInstalled),
        snap(ProviderId.claude, const []),
      ]);
      expect(stage, MoriStage.calm);
    });

    test('nothing to read -> calm', () {
      expect(moriStageFor(const []), MoriStage.calm);
    });
  });

  group('levelFor', () {
    test('levels', () {
      expect(levelFor(49.9, stale: false), UsageLevel.low);
      expect(levelFor(50, stale: false), UsageLevel.mid);
      expect(levelFor(79.9, stale: false), UsageLevel.mid);
      expect(levelFor(80, stale: false), UsageLevel.high);
      expect(levelFor(10, stale: true), UsageLevel.stale);
    });
  });

  group('formatCountdown', () {
    final now = DateTime.utc(2026, 12, 18, 12);

    test('formats', () {
      expect(
        formatCountdown(now.add(const Duration(hours: 2, minutes: 10)), now),
        '2시간 10분',
      );
      expect(formatCountdown(now.add(const Duration(minutes: 35)), now), '35분');
      expect(
        formatCountdown(now.add(const Duration(days: 3, hours: 4)), now),
        '3일 4시간',
      );
      expect(formatCountdown(now.add(const Duration(hours: 4)), now), '4시간');
      expect(formatCountdown(now.add(const Duration(days: 2)), now), '2일');
    });

    test('past -> 갱신 대기, under a minute -> 곧 갱신', () {
      // A reset time that has passed belongs to a value waiting for the
      // next refresh: it is not "about to reset" any more.
      expect(
        formatCountdown(now.subtract(const Duration(hours: 3)), now),
        resetPassedText,
      );
      expect(formatCountdown(now, now), resetPassedText);
      expect(
        formatCountdown(now.add(const Duration(seconds: 59)), now),
        resetSoonText,
      );
      expect(resetPassedText, '갱신 대기');
      expect(resetSoonText, '곧 갱신');
    });

    test('resetClockLabel: today, tomorrow, weekday, date (local time)', () {
      // 2026-12-19 is a Saturday.
      final local = DateTime(2026, 12, 19, 22, 10);
      expect(resetClockLabel(DateTime(2026, 12, 19, 23, 5), local), '오늘 23:05');
      // Across midnight.
      expect(resetClockLabel(DateTime(2026, 12, 20, 0, 30), local), '내일 00:30');
      expect(resetClockLabel(DateTime(2026, 12, 21, 9, 0), local), '월요일 09:00');
      expect(resetClockLabel(DateTime(2026, 12, 25, 9, 0), local), '금요일 09:00');
      // A week or more ahead: the date.
      expect(
        resetClockLabel(DateTime(2026, 12, 26, 9, 0), local),
        '12/26 09:00',
      );
      expect(resetClockLabel(DateTime(2027, 1, 3, 9, 0), local), '1/3 09:00');
      // UTC in, local out, minutes included (India is UTC+5:30, Nepal
      // +5:45), and the day is the local one an hour before (which may be
      // the day before in local time).
      final utc = DateTime.utc(2026, 12, 19, 14, 0);
      final l = utc.toLocal();
      final before = l.subtract(const Duration(hours: 1));
      String two(int n) => n.toString().padLeft(2, '0');
      final day = before.day == l.day ? '오늘' : '내일';
      expect(
        resetClockLabel(utc, before),
        '$day ${two(l.hour)}:${two(l.minute)}',
      );
    });

    test('null -> empty', () {
      expect(formatCountdown(null, now), '');
    });

    test('local now vs UTC resetAt compares instants', () {
      final local = now.toLocal();
      expect(
        formatCountdown(now.add(const Duration(minutes: 35)), local),
        '35분',
      );
    });
  });

  group('models', () {
    test('usedPercent is clamped to 0..100', () {
      expect(w('a', 140).usedPercent, 100);
      expect(w('a', -3).usedPercent, 0);
    });

    test('ProviderSnapshot JSON round trip', () {
      final x = ProviderSnapshot(
        provider: ProviderId.claude,
        plan: 'pro',
        windows: [
          UsageWindow(
            id: '5h',
            label: '5시간',
            duration: h5,
            usedPercent: 42.5,
            resetAt: DateTime.utc(2026, 12, 18, 18, 20),
          ),
          UsageWindow(id: '7d:fable', label: '주간 · Fable', usedPercent: 5),
        ],
        fetchedAt: DateTime.utc(2026, 12, 18, 12, 0, 1),
        status: SnapshotStatus.stale,
        message: 'Claude 사용량을 가져오지 못했어요',
      );
      expect(ProviderSnapshot.fromJson(x.toJson()), x);
      expect(
        ProviderSnapshot.fromJson(
          jsonDecode(jsonEncode(x.toJson())) as Map<String, dynamic>,
        ),
        x,
      );
      expect(ProviderSnapshot.fromJson(x.toJson()).hashCode, x.hashCode);
    });

    test('copyWith keeps and replaces fields, can clear message', () {
      final x = snap(ProviderId.codex, [
        w('5h', 1, d: h5),
      ]).copyWith(message: 'hi');
      expect(x.message, 'hi');
      final y = x.copyWith(status: SnapshotStatus.stale, message: null);
      expect(y.status, SnapshotStatus.stale);
      expect(y.message, isNull);
      expect(y.windows, x.windows);
    });
  });
}
