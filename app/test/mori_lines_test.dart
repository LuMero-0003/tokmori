import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/shared/mori_lines.dart';
import 'package:tokmori_core/tokmori_core.dart';

/// Always the same index: the chatter has to step around repeats itself.
class _Stuck implements math.Random {
  _Stuck(this.values);
  final List<int> values;
  var _i = 0;
  @override
  int nextInt(int max) => values[_i++ % values.length] % max;
  @override
  double nextDouble() => 0.1;
  @override
  bool nextBool() => false;
}

void main() {
  test('other lines instead of the stage, and lines left out', () {
    final chatter = MoriChatter(random: math.Random(3));
    final noon = DateTime(2026, 12, 18, 12);
    final heard = {
      for (var i = 0; i < 400; i++)
        chatter.idleLine(
          MoriStage.calm,
          noon,
          own: const ['own 1', 'own 2'],
          without: {MoriLines.idle.first},
        ),
    };
    expect(heard, containsAll(['own 1', 'own 2', MoriLines.idle[1]]));
    expect(heard, isNot(contains(MoriLines.idle.first)));
    for (final l in MoriLines.stage[MoriStage.calm]!) {
      expect(heard, isNot(contains(l)));
    }
  });

  test('enough lines, short, no emoji', () {
    expect(
      MoriLines.idle.length + MoriLines.mutter.length,
      greaterThanOrEqualTo(40),
    );
    final all = [
      ...MoriLines.idle,
      ...MoriLines.mutter,
      for (final l in MoriLines.stage.values) ...l,
      ...MoriLines.morning,
      ...MoriLines.afternoon,
      ...MoriLines.evening,
      ...MoriLines.night,
      ...MoriLines.reset,
      ...MoriLines.rising,
      ...MoriLines.full,
      ...MoriLines.easing,
      ...MoriLines.poked,
      ...MoriLines.petted,
    ];
    final emoji = RegExp(
      r'[\u{1F000}-\u{1FFFF}\u{2600}-\u{27BF}]',
      unicode: true,
    );
    for (final l in all) {
      expect(l.length, lessThanOrEqualTo(26), reason: l);
      expect(emoji.hasMatch(l), isFalse, reason: l);
      expect(l.contains('\n'), isFalse, reason: l);
    }
    final idle = [...MoriLines.idle, ...MoriLines.mutter];
    expect(idle.toSet().length, idle.length);
    for (final s in MoriStage.values) {
      expect(MoriLines.stage[s], isNotEmpty);
    }
  });

  test('never the same line twice in a row', () {
    final c = MoriChatter(random: _Stuck([0, 0, 0, 1, 1, 2]));
    final a = c.pick(const ['a', 'b', 'c']);
    final b = c.pick(const ['a', 'b', 'c']);
    expect(a, 'a');
    expect(b, isNot(a));
    final seeded = MoriChatter(random: math.Random(7));
    String? last;
    for (var i = 0; i < 200; i++) {
      final l = seeded.idleLine(MoriStage.calm, DateTime(2026, 12, 19, 9));
      expect(l, isNot(last));
      last = l;
    }
  });

  test('quiet moments: mostly to the user, about one in seven to itself', () {
    final c = MoriChatter(random: math.Random(11));
    var mutter = 0, idle = 0;
    const n = 4000;
    for (var i = 0; i < n; i++) {
      final l = c.idleLine(MoriStage.calm, DateTime(2026, 12, 19, 15));
      if (MoriLines.mutter.contains(l)) mutter++;
      if (MoriLines.idle.contains(l)) idle++;
    }
    expect(mutter / n, closeTo(0.15, 0.03));
    expect(idle / n, closeTo(0.45, 0.04));
  });

  test('idle pause is 2 to 5 minutes', () {
    final c = MoriChatter(random: math.Random(1));
    for (var i = 0; i < 100; i++) {
      final d = c.nextIdleDelay();
      expect(d, greaterThanOrEqualTo(const Duration(minutes: 2)));
      expect(d, lessThanOrEqualTo(const Duration(minutes: 5)));
    }
  });

  test('time of day and stage pools', () {
    expect(MoriChatter.forHour(8), MoriLines.morning);
    expect(MoriChatter.forHour(14), MoriLines.afternoon);
    expect(MoriChatter.forHour(19), MoriLines.evening);
    expect(MoriChatter.forHour(2), MoriLines.night);
    // nextDouble 0.1: a full-cheeked Mori talks about its cheeks.
    final c = MoriChatter(random: _Stuck([0]));
    expect(
      MoriLines.stage[MoriStage.bursting],
      contains(c.idleLine(MoriStage.bursting, DateTime(2026, 1, 1, 12))),
    );
  });

  test('poke from the third quick tap; reset names the service', () {
    final c = MoriChatter(random: math.Random(3));
    expect(c.pokeLine(1), isNull);
    expect(c.pokeLine(2), isNull);
    expect(MoriLines.poked, contains(c.pokeLine(3)));
    final r = c.resetLine('Codex');
    expect(r, contains('Codex'));
    expect(r, isNot(contains('{name}')));
  });
}
