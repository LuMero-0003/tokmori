import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/shared/mori_manifest.dart';
import 'package:tokmori/shared/mori_motion.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/mori_fixture.dart';

/// One observed tick of the machine.
class Obs {
  Obs(this.t, this.stage, this.clip, this.frame, this.x, this.facing);
  final double t;
  final MoriStage stage;
  final String clip;
  final int frame;
  final int x;
  final int facing;
}

/// Drives [m] in 16 ms steps (a fake clock) for [ms], recording each tick.
List<Obs> run(MoriMotion m, int ms, {double step = 16, List<Obs>? into}) {
  final out = into ?? <Obs>[];
  if (out.isEmpty) {
    out.add(Obs(m.elapsedMs, m.stage, m.clip, m.frameIndex, m.x, m.facing));
  }
  final end = m.elapsedMs + ms;
  while (m.elapsedMs < end) {
    m.advance(step);
    out.add(Obs(m.elapsedMs, m.stage, m.clip, m.frameIndex, m.x, m.facing));
  }
  return out;
}

/// Times at which [clip] starts (changes into it at frame 0).
List<double> starts(List<Obs> log, String clip) => [
  for (var i = 1; i < log.length; i++)
    if (log[i].clip == clip && log[i - 1].clip != clip) log[i].t,
];

const oneShots = [
  MoriClips.blink,
  MoriClips.fidget,
  MoriClips.lookupIn,
  MoriClips.sleepTwitch,
];

void main() {
  final manifest = loadMoriManifest();
  final idleCycle = manifest.clip(MoriStage.calm, MoriClips.idle).totalMs;

  MoriMotion make({
    MoriStage stage = MoriStage.calm,
    bool roam = true,
    int seed = 7,
    int maxX = 300,
  }) => MoriMotion(
    manifest: manifest,
    stage: stage,
    roam: roam,
    random: Random(seed),
  )..setMaxX(maxX);

  test('starts standing on idle frame 0, or asleep on sleep frame 0', () {
    final m = make();
    expect(m.clip, MoriClips.idle);
    expect(m.frameIndex, 0);
    final s = make(stage: MoriStage.asleep);
    expect(s.clip, MoriClips.sleep);
    expect(s.frameIndex, 0);
  });

  for (final seed in [1, 7, 42]) {
    test('walk plays only while translating, 2 px per frame (seed $seed)', () {
      final m = make(seed: seed);
      final log = run(m, 10 * 60 * 1000);
      var walkFrames = 0;
      for (var i = 1; i < log.length; i++) {
        final a = log[i - 1], b = log[i];
        final frameChanged = a.clip != b.clip || a.frame != b.frame;
        if (b.x != a.x) {
          expect(
            b.clip,
            MoriClips.walk,
            reason: 'moved outside walk at ${b.t}',
          );
          expect(a.clip, MoriClips.walk, reason: 'moved on walk entry');
          expect(frameChanged, isTrue, reason: 'moved within a frame');
          expect((b.x - a.x).abs(), MoriMotion.stepPx);
        }
        if (a.clip == MoriClips.walk &&
            b.clip == MoriClips.walk &&
            frameChanged) {
          walkFrames++;
          expect(
            (b.x - a.x).abs(),
            MoriMotion.stepPx,
            reason: 'walk frame without a step at ${b.t}',
          );
        }
        expect(b.x, inInclusiveRange(0, 300));
      }
      expect(walkFrames, greaterThan(50), reason: 'Mori should roam');
      expect(starts(log, MoriClips.idle), isNotEmpty);
    });
  }

  test('turns at the box edges', () {
    final m = make(maxX: 20, seed: 3);
    final log = run(m, 5 * 60 * 1000);
    expect(log.map((o) => o.x).reduce(max), lessThanOrEqualTo(20));
    expect(log.map((o) => o.x).reduce(min), greaterThanOrEqualTo(0));
    expect(log.any((o) => o.x == 20) && log.any((o) => o.x == 0), isTrue);
  });

  test('a box too narrow for one step cycle: no walking', () {
    final m = make(maxX: 6);
    final log = run(m, 2 * 60 * 1000);
    expect(log.where((o) => o.clip == MoriClips.walk), isEmpty);
  });

  test('stands for 2-6 s between walks', () {
    final m = make(seed: 11);
    final log = run(m, 10 * 60 * 1000);
    double? walkEnd;
    var stands = 0;
    for (var i = 1; i < log.length; i++) {
      final a = log[i - 1], b = log[i];
      if (a.clip == MoriClips.walk && b.clip != MoriClips.walk) walkEnd = b.t;
      if (a.clip != MoriClips.walk &&
          b.clip == MoriClips.walk &&
          walkEnd != null) {
        stands++;
        expect(b.t - walkEnd, greaterThanOrEqualTo(2000 - 16));
      }
    }
    expect(stands, greaterThan(5));
  });

  test('blink every 3-6 s, fidget every 12-25 s, lookup every 30-60 s', () {
    final m = make(roam: false, seed: 5);
    final log = run(m, 20 * 60 * 1000);
    final blinks = starts(log, MoriClips.blink);
    final fidgets = starts(log, MoriClips.fidget);
    final looks = starts(log, MoriClips.lookupIn);
    expect(blinks.length, greaterThan(150));
    expect(fidgets.length, greaterThan(30));
    expect(looks.length, greaterThan(15));

    bool otherBetween(double a, double b, List<double> others) =>
        others.any((t) => t > a && t < b);

    // One-shots wait for the idle loop point, so a gap may run up to one
    // idle cycle (plus the one-shot that was playing) past its range.
    final slack = idleCycle + 1000;
    for (var i = 1; i < blinks.length; i++) {
      final gap = blinks[i] - blinks[i - 1];
      expect(gap, greaterThanOrEqualTo(3000 - 16));
      if (!otherBetween(blinks[i - 1], blinks[i], [...fidgets, ...looks])) {
        expect(gap, lessThanOrEqualTo(6000 + slack));
      }
    }
    for (var i = 1; i < fidgets.length; i++) {
      final gap = fidgets[i] - fidgets[i - 1];
      expect(gap, greaterThanOrEqualTo(12000 - 16));
      if (!otherBetween(fidgets[i - 1], fidgets[i], looks)) {
        expect(gap, lessThanOrEqualTo(25000 + slack));
      }
    }
    for (var i = 1; i < looks.length; i++) {
      final gap = looks[i] - looks[i - 1];
      expect(gap, greaterThanOrEqualTo(30000 - 16));
      // Plus the look itself (in + up to 3 s hold + a hold cycle + out).
      expect(gap, lessThanOrEqualTo(60000 + 5000 + slack));
    }
  });

  test('lookup holds 1.5-3 s then comes back through lookup_out', () {
    final m = make(roam: false, seed: 9);
    final log = run(m, 10 * 60 * 1000);
    final holdCycle = manifest
        .clip(MoriStage.calm, MoriClips.lookupHold)
        .totalMs;
    final holds = starts(log, MoriClips.lookupHold);
    final outs = starts(log, MoriClips.lookupOut);
    expect(holds, isNotEmpty);
    for (final h in holds) {
      final out = outs.firstWhere((o) => o > h);
      expect(out - h, inInclusiveRange(1500 - 16, 3000 + holdCycle + 16));
    }
  });

  test('one-shots start at a loop point and return to frame 0', () {
    final m = make(seed: 13);
    final log = run(m, 15 * 60 * 1000);
    m.setStage(MoriStage.asleep);
    run(m, 5 * 60 * 1000, into: log);
    var checked = 0;
    for (var i = 1; i < log.length; i++) {
      final a = log[i - 1], b = log[i];
      if (a.clip == b.clip) continue;
      if (oneShots.contains(b.clip)) {
        checked++;
        expect(b.frame, 0);
        final from = manifest.clip(a.stage, a.clip);
        expect(
          a.frame,
          from.frames.length - 1,
          reason: '${b.clip} cut into ${a.clip} at ${b.t}',
        );
        expect([
          MoriClips.idle,
          MoriClips.walk,
          MoriClips.sleep,
        ], contains(a.clip));
      }
      if ([
        MoriClips.blink,
        MoriClips.fidget,
        MoriClips.lookupOut,
        MoriClips.sleepTwitch,
      ].contains(a.clip)) {
        expect(a.frame, manifest.clip(a.stage, a.clip).frames.length - 1);
        expect(b.frame, 0);
        expect([MoriClips.idle, MoriClips.sleep], contains(b.clip));
      }
    }
    expect(checked, greaterThan(20));
  });

  test('new usage data makes Mori look up at the next idle loop point', () {
    final m = make(roam: false);
    run(m, 500);
    m.requestLookUp();
    final log = run(m, idleCycle + 100);
    final looks = starts(log, MoriClips.lookupIn);
    expect(looks, hasLength(1));
    // Requests while already looking up do not queue a second look.
    m.requestLookUp();
    final after = run(m, 6000);
    expect(starts(after, MoriClips.lookupIn), isEmpty);
    expect(after.last.clip, isNot(MoriClips.lookupHold));
  });

  test('a walking Mori finishes the step cycle, stops, then looks up', () {
    final m = make(seed: 21);
    final pre = <Obs>[];
    while (m.clip != MoriClips.walk) {
      run(m, 16, into: pre);
    }
    run(m, 100); // into the cycle
    m.requestLookUp();
    final log = run(m, 1500);
    final i = log.indexWhere((o) => o.clip != MoriClips.walk);
    expect(log[i].clip, MoriClips.lookupIn);
    expect(
      log[i - 1].frame,
      manifest.clip(MoriStage.calm, MoriClips.walk).frames.length - 1,
    );
    // No translation once the walk stopped.
    expect(log.skip(i).every((o) => o.x == log[i].x), isTrue);
  });

  test('looks toward the middle of the box (where the panels are)', () {
    final m = make(seed: 4, maxX: 300);
    // Drive until Mori stands near an edge, then request.
    for (var n = 0; n < 2000; n++) {
      run(m, 16);
      if (m.clip == MoriClips.idle && m.frameIndex == 1) {
        m.requestLookUp();
        break;
      }
    }
    final log = run(m, 2000);
    final o = log.firstWhere((o) => o.clip == MoriClips.lookupIn);
    expect(o.facing, o.x * 2 < 300 ? 1 : -1);
  });

  test('stage change switches the clip set at the next loop point', () {
    final m = make(roam: false);
    run(m, 400); // idle frame 1
    expect(m.frameIndex, isNot(0));
    m.setStage(MoriStage.puffed);
    expect(m.stage, MoriStage.calm);
    final log = run(m, idleCycle);
    final i = log.indexWhere((o) => o.stage == MoriStage.puffed);
    expect(i, greaterThan(0));
    expect(log[i].frame, 0);
    expect(
      log[i - 1].frame,
      manifest.clip(MoriStage.calm, log[i - 1].clip).frames.length - 1,
    );
  });

  test('stage change while walking waits for the walk loop point', () {
    final m = make(seed: 21);
    while (m.clip != MoriClips.walk) {
      m.advance(16);
    }
    m.advance(120);
    m.setStage(MoriStage.bursting);
    final log = run(m, 2000);
    final i = log.indexWhere((o) => o.stage == MoriStage.bursting);
    expect(log[i].frame, 0);
    expect(log[i - 1].clip, MoriClips.walk);
    expect(log[i - 1].frame, 5);
  });

  test('asleep: stops in the corner, sleeps, twitches every 20-40 s', () {
    final m = make(seed: 8);
    while (m.clip != MoriClips.walk) {
      m.advance(16);
    }
    m.setStage(MoriStage.asleep);
    m.requestLookUp();
    final log = run(m, 10 * 60 * 1000);
    final asleep = log.skipWhile((o) => o.stage != MoriStage.asleep).toList();
    expect(asleep.first.clip, MoriClips.sleep);
    expect(asleep.first.frame, 0);
    expect(asleep.every((o) => o.x == 300), isTrue);
    expect(
      asleep.every(
        (o) => o.clip == MoriClips.sleep || o.clip == MoriClips.sleepTwitch,
      ),
      isTrue,
    );
    final sleepCycle = manifest.clip(MoriStage.asleep, MoriClips.sleep).totalMs;
    final twitches = starts(asleep, MoriClips.sleepTwitch);
    expect(twitches.length, greaterThan(10));
    for (var i = 1; i < twitches.length; i++) {
      final gap = twitches[i] - twitches[i - 1];
      expect(gap, inInclusiveRange(20000 - 16, 40000 + sleepCycle + 500));
    }
  });

  test('waking up goes back to idle at the sleep loop point', () {
    final m = make(stage: MoriStage.asleep);
    run(m, 500);
    m.setStage(MoriStage.calm);
    final log = run(m, 4000);
    final i = log.indexWhere((o) => o.stage == MoriStage.calm);
    expect(log[i].clip, MoriClips.idle);
    expect(log[i].frame, 0);
    expect(log[i - 1].frame, 7);
  });

  test('roam false: never walks, still blinks, fidgets and looks up', () {
    final m = make(roam: false, seed: 2);
    final log = run(m, 5 * 60 * 1000);
    expect(log.any((o) => o.clip == MoriClips.walk), isFalse);
    expect(log.every((o) => o.x == log.first.x), isTrue);
    for (final c in [MoriClips.blink, MoriClips.fidget, MoriClips.lookupIn]) {
      expect(starts(log, c), isNotEmpty, reason: c);
    }
  });

  test('frame durations come from the manifest', () {
    final m = make(roam: false);
    final idle = manifest.clip(MoriStage.calm, MoriClips.idle);
    m.advance(idle.frames[0].ms - 1.0);
    expect(m.frameIndex, 0);
    expect(m.advance(1), isTrue);
    expect(m.frameIndex, 1);
    expect(m.advance(idle.frames[1].ms - 1.0), isFalse);
  });

  test('same seed, same performance', () {
    final a = run(make(seed: 99), 60000);
    final b = run(make(seed: 99), 60000);
    expect(
      a.map((o) => '${o.clip}${o.frame}${o.x}').join(),
      b.map((o) => '${o.clip}${o.frame}${o.x}').join(),
    );
  });

  test('glideSpeed is how fast smoothX moves inside a frame', () {
    final m = make(seed: 3);
    var checked = 0;
    for (var i = 0; i < 40000; i++) {
      m.advance(4);
      final v = m.glideSpeed;
      if (!m.walking) expect(v, 0);
      // Far from a frame change: 1 ms on gives v art px.
      if (m.walking && m.msToNextFrame > 2) {
        final s0 = m.smoothX;
        final copy = make(seed: 3)..advance(m.elapsedMs + 1);
        if (copy.clip == m.clip && copy.frameIndex == m.frameIndex) {
          expect(copy.smoothX - s0, closeTo(v, 1e-9));
          checked++;
        }
      }
    }
    expect(checked, greaterThan(100));
  });

  test('msToNextPixel: until the rounded position changes', () {
    expect(msToNextPixel(10.0, 0.25), closeTo(2, 1e-9));
    expect(msToNextPixel(10.4, 0.25), closeTo(0.4, 1e-9));
    expect(msToNextPixel(10.0, -0.5), closeTo(1, 1e-9));
    expect(msToNextPixel(10.0, 0), double.infinity);
  });

  test('smoothX glides between steps and meets x at frame changes', () {
    final m = make(seed: 3);
    var prevX = m.x, prevFrame = m.frameIndex, prevClip = m.clip;
    var prevSmooth = m.smoothX;
    var gliding = 0;
    for (var i = 0; i < 40000; i++) {
      m.advance(4);
      final s = m.smoothX;
      // Never further than one step from the grid position, never past it.
      expect((s - m.x).abs(), lessThanOrEqualTo(MoriMotion.stepPx));
      expect(s, inInclusiveRange(0, 300));
      if (!m.walking) expect(s, m.x.toDouble());
      final sameFrame = m.clip == prevClip && m.frameIndex == prevFrame;
      if (m.walking && sameFrame) {
        // Inside a frame: moves forward only, in small increments.
        expect((s - prevSmooth) * m.facing, greaterThanOrEqualTo(0));
        expect((s - prevSmooth).abs(), lessThan(0.5));
        if (s != prevSmooth) gliding++;
      } else if (m.walking && prevClip == MoriClips.walk && m.x != prevX) {
        // Frame change with a step: no jump on screen.
        expect((s - prevSmooth).abs(), lessThan(0.5));
      }
      prevX = m.x;
      prevFrame = m.frameIndex;
      prevClip = m.clip;
      prevSmooth = s;
    }
    expect(gliding, greaterThan(500));
  });
}
