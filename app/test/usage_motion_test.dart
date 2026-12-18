import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_motion.dart';
import 'package:tokmori/shared/usage_ring.dart';

import 'support/fixtures.dart';

UsageTarget t(double v, [Color c = TokColors.green]) => UsageTarget(v, c);

void main() {
  group('UsageTimeline', () {
    test('first value fills from 0 after its delay; waits with a dash', () {
      final tl = UsageTimeline()
        ..retarget({'5h': t(42)}, delayMs: 48);
      expect(tl.waiting('5h'), isTrue);
      expect(tl.value('5h'), 0);
      tl.seek(48 + 1);
      // Started, but still rounds to 0 while the target is positive.
      expect(tl.waiting('5h'), isTrue);
      tl.seek(48 + 160);
      expect(tl.waiting('5h'), isFalse);
      expect(tl.value('5h'), inExclusiveRange(0, 42));
      tl.seek(48 + Motion320.ms);
      expect(tl.value('5h'), 42);
      expect(tl.settled, isTrue);
      // The colour is the final one from the start.
      expect(tl.color('5h'), TokColors.green);
    });

    test('a real 0 shows 0, not a dash', () {
      final tl = UsageTimeline()..retarget({'5h': t(0)});
      tl.seek(1);
      expect(tl.waiting('5h'), isFalse);
      expect(tl.value('5h'), 0);
    });

    test('inner ring starts 48 ms after the outer', () {
      final tl = UsageTimeline()
        ..retarget({'o': t(50), 'i': t(50)}, delayMs: 24, innerId: 'i');
      expect(tl.endMs, 24 + 48 + 320);
    });

    test('three cards at once end at 416 ms', () {
      final ends = [
        for (var i = 0; i < 3; i++)
          (UsageTimeline()..retarget(
                {'o': t(50), 'i': t(50)},
                delayMs: 24.0 * i,
                innerId: 'i',
              ))
              .endMs,
      ];
      expect(ends, [368, 392, 416]);
    });

    test('a new value tweens from what is drawn, not from the old target', () {
      final tl = UsageTimeline()..retarget({'5h': t(40)}, snap: true);
      expect(tl.value('5h'), 40);
      tl.retarget({'5h': t(80, TokColors.red)});
      tl.seek(120);
      final mid = tl.value('5h')!;
      expect(mid, inExclusiveRange(40, 80));
      // Another change half way starts from the current arc and colour.
      final midColor = tl.color('5h')!;
      tl.retarget({'5h': t(10)});
      expect(tl.value('5h'), closeTo(mid, 1e-9));
      expect(tl.color('5h'), midColor);
      tl.seek(120 + 240);
      expect(tl.value('5h'), 10);
      expect(tl.color('5h'), TokColors.green);
    });

    test('the same target again does not restart', () {
      final tl = UsageTimeline()..retarget({'5h': t(40)}, snap: true);
      tl.retarget({'5h': t(80)});
      tl.seek(100);
      final v = tl.value('5h');
      tl.retarget({'5h': t(80)});
      expect(tl.value('5h'), v);
      expect(tl.endMs, 240);
    });

    test('snap (reduced motion) shows the end at once', () {
      final tl = UsageTimeline()..retarget({'5h': t(40)}, snap: true);
      expect(tl.value('5h'), 40);
      expect(tl.waiting('5h'), isFalse);
      tl.retarget({'5h': t(90, TokColors.red)}, snap: true);
      expect(tl.value('5h'), 90);
      expect(tl.color('5h'), TokColors.red);
      expect(tl.settled, isTrue);
    });

    test('a limit added later appears without a fill; removed ones go', () {
      final tl = UsageTimeline()..retarget({'5h': t(40)}, snap: true);
      tl.retarget({'5h': t(40), '7d': t(70)});
      expect(tl.value('7d'), 70);
      tl.retarget({'7d': t(70)});
      expect(tl.value('5h'), isNull);
    });
  });

  test('colour uses the unrounded used percent', () {
    // 79.6 % rounds to "80%" but is still below the red band.
    expect(ringColorFor(79.6, stale: false), TokColors.yellow);
    expect(ringColorFor(49.5, stale: false), TokColors.green);
    // Remaining mode keeps the colour of the used share.
    final targets = usageTargets(
      [win('5h', '5시간', 87)],
      stale: false,
      showRemaining: true,
    );
    expect(targets['5h']!.value, closeTo(13, 1e-9));
    expect(targets['5h']!.color, TokColors.red);
  });
}

/// The first-fill duration in ms (Motion.fill).
abstract final class Motion320 {
  static const ms = 320.0;
}
