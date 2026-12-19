import 'dart:math' as math;

import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/shared/mori.dart';
import 'package:tokmori/shared/mori_motion.dart';
import 'package:tokmori/shared/bubble_tail.dart';
import 'package:tokmori/shared/mori_typing.dart';
import 'package:tokmori/shared/mori_reaction.dart';
import 'package:tokmori/shared/mori_sprites.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';
import 'support/mori_fixture.dart';

Widget host(Widget child, {double width = 600, MediaQueryData? media}) {
  Widget body = Align(
    alignment: Alignment.bottomLeft,
    child: SizedBox(width: width, height: 120, child: child),
  );
  if (media != null) body = MediaQuery(data: media, child: body);
  return MaterialApp(
    theme: tokTheme(Brightness.light),
    home: Scaffold(body: body),
  );
}

String? assetOf(WidgetTester t) {
  final img = t.widget<Image>(find.byType(Image));
  var p = img.image;
  if (p is ResizeImage) p = p.imageProvider;
  return p is AssetImage ? p.assetName : null;
}

/// Left edge on screen (a flipped sprite reports its corners mirrored).
double leftOf(WidgetTester t) {
  final img = find.byType(Image);
  return min(t.getTopLeft(img).dx, t.getBottomRight(img).dx);
}

void main() {
  final manifest = loadMoriManifest();

  Mori mori({
    MoriStage stage = MoriStage.calm,
    String summary = 's',
    bool roam = true,
    double height = 64,
    Object? lookUpKey,
    int seed = 1,
  }) => Mori(
    stage: stage,
    summary: summary,
    roam: roam,
    height: height,
    lookUpKey: lookUpKey,
    manifest: manifest,
    random: Random(seed),
  );

  test('every manifest frame is bundled, and nothing else', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, contains('- assets/mori/'));
    final files = manifest.allFiles.toSet();
    for (final f in files) {
      expect(File('assets/mori/$f').existsSync(), isTrue, reason: f);
    }
    final pngs = Directory('assets/mori')
        .listSync()
        .map((e) => e.uri.pathSegments.last)
        .where((n) => n.endsWith('.png'))
        .toSet();
    expect(pngs, files, reason: 'legacy sprites left behind');
    for (final s in MoriStage.values) {
      expect(File(MoriSprites.idle(s)).existsSync(), isTrue);
    }
  });

  test('moriSummary names the highest window', () {
    expect(moriSummary(allSnaps(), fixedNow), 'Codex 5시간 87% 사용 · 35분 뒤 리셋');
    expect(
      moriSummary(allSnaps(), fixedNow, showRemaining: true),
      'Codex 5시간 13% 남음 · 35분 뒤 리셋',
    );
    expect(
      moriSummary({
        ProviderId.claude: claudeSnap(status: SnapshotStatus.stale),
      }, fixedNow),
      'Claude 주간 55% 사용 · 이전 값 · 3일 8시간 뒤 리셋',
    );
    expect(moriSummary(const {}, fixedNow), '아직 사용량을 못 읽었어요');
  });

  test('latestFetch takes the newest ok snapshot', () {
    final a = claudeSnap();
    final b = codexSnap().copyWith(
      fetchedAt: a.fetchedAt.add(const Duration(minutes: 1)),
    );
    final c = agySnap().copyWith(
      fetchedAt: a.fetchedAt.add(const Duration(minutes: 5)),
      status: SnapshotStatus.error,
    );
    expect(latestFetch([a, b, c]), b.fetchedAt);
    expect(latestFetch(const []), isNull);
  });

  testWidgets('asleep Mori sleeps crisp in the right corner', (t) async {
    await t.pumpWidget(host(mori(stage: MoriStage.asleep)));
    expect(assetOf(t), 'assets/mori/asleep_sleep_0.png');
    final img = t.widget<Image>(find.byType(Image));
    expect(img.filterQuality, FilterQuality.none);
    expect(img.isAntiAlias, isFalse);
    expect(img.gaplessPlayback, isTrue);
    // Decoded at the 32x32 art size, not the 256x256 file.
    final r = img.image as ResizeImage;
    expect((r.width, r.height), (32, 32));
    // dpr 3, height 64: 6 physical px per art px, 2 logical; 600 / 2 = 300.
    expect(t.getSize(find.byType(Image)), const Size(64, 64));
    expect(leftOf(t), (300 - 32) * 2.0);
    for (var i = 0; i < 500 ~/ 16; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(assetOf(t), 'assets/mori/asleep_sleep_1.png');
  });

  testWidgets('roaming Mori glides only while walking, at most one step '
      'per walk frame', (t) async {
    await t.pumpWidget(host(mori(seed: 3)));
    expect(assetOf(t), 'assets/mori/calm_idle_0.png');
    var prevLeft = leftOf(t);
    var moves = 0;
    for (var i = 0; i < 30000 ~/ 16; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final a = assetOf(t)!;
      final l = leftOf(t);
      if (l != prevLeft) {
        moves++;
        expect(a, contains('_walk_'), reason: 'moved on $a');
        // 16 ms of a 2-art-px (4 px here) step that takes 90 ms or more.
        expect((l - prevLeft).abs(), lessThanOrEqualTo(1.0));
      }
      prevLeft = l;
    }
    expect(moves, greaterThan(100));
  });

  testWidgets('roam false stays put but breathes', (t) async {
    await t.pumpWidget(host(mori(roam: false)));
    final x0 = leftOf(t);
    final seen = <String>{};
    for (var i = 0; i < 200; i++) {
      await t.pump(const Duration(milliseconds: 16));
      seen.add(assetOf(t)!);
      expect(leftOf(t), x0);
    }
    expect(seen, contains('assets/mori/calm_idle_2.png'));
    expect(seen.where((a) => a.contains('_walk_')), isEmpty);
  });

  testWidgets('standing or asleep, Mori wakes only for sprite changes', (
    t,
  ) async {
    for (final stage in [MoriStage.calm, MoriStage.asleep]) {
      // A fresh Mori per stage (a stage change itself animates).
      await t.pumpWidget(
        KeyedSubtree(
          key: ValueKey(stage),
          child: host(mori(roam: false, stage: stage)),
        ),
      );
      await t.pump();
      var waiting = 0;
      var steps = 0;
      final seen = <String>{};
      // 10 s in 16 ms frames: a frame stays scheduled only while the
      // sprite is about to change, never in between.
      for (var i = 0; i < 10000 ~/ 16; i++) {
        await t.pump(const Duration(milliseconds: 16));
        steps++;
        if (t.binding.hasScheduledFrame) waiting++;
        seen.add(assetOf(t)!);
      }
      expect(seen.length, greaterThan(1), reason: '$stage still animates');
      expect(waiting, 0, reason: '$stage: $waiting of $steps frames');
    }
  });

  testWidgets('walking moves on at every frame that reaches a new pixel', (
    t,
  ) async {
    // dpr 3: a 12 px step in ~100 ms, a new pixel every ~8 ms, so at 16 ms
    // frames a gliding Mori is somewhere else on nearly every frame.
    await t.pumpWidget(host(mori(seed: 3)));
    var gliding = 0;
    var moved = 0;
    var prev = leftOf(t);
    String? prevAsset;
    for (var i = 0; i < 30000 ~/ 16; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final a = assetOf(t)!;
      final l = leftOf(t);
      // Inside one walk sprite (the step's last frame may hold still).
      if (a.contains('_walk_') && a == prevAsset) {
        gliding++;
        if (l != prev) moved++;
      }
      prev = l;
      prevAsset = a;
    }
    expect(gliding, greaterThan(100));
    expect(moved, greaterThan(gliding * 0.6), reason: '$moved/$gliding');
  });

  testWidgets('a glide draws only when Mori reaches another pixel', (t) async {
    // 1 physical px per logical px: a 4 px step takes ~100 ms, so a new
    // pixel every ~25 ms; frames come every 4 ms (a fast display).
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(host(mori(seed: 3)));
    var walking = 0;
    var scheduled = 0;
    var moves = 0;
    var prev = leftOf(t);
    for (var i = 0; i < 30000 ~/ 4; i++) {
      await t.pump(const Duration(milliseconds: 4));
      final l = leftOf(t);
      if (l != prev) moves++;
      prev = l;
      if (assetOf(t)!.contains('_walk_')) {
        walking++;
        if (t.binding.hasScheduledFrame) scheduled++;
      }
    }
    expect(moves, greaterThan(100));
    expect(scheduled, lessThan(walking * 0.6), reason: '$scheduled/$walking');
  });

  testWidgets('walking glides between sprite changes, not in steps', (t) async {
    await t.pumpWidget(host(mori(seed: 3)));
    // Runs of frames showing the same walk sprite, and the positions Mori
    // had during each.
    final runs = <Set<double>>[];
    String? last;
    double? lastX;
    var biggest = 0.0;
    for (var i = 0; i < 30000 ~/ 16; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final a = assetOf(t)!;
      final x = leftOf(t);
      if (a.contains('_walk_')) {
        if (a != last) runs.add({});
        runs.last.add(x);
        if (lastX != null && last != null && last.contains('_walk_')) {
          biggest = math.max(biggest, (x - lastX).abs());
        }
      }
      last = a;
      lastX = x;
    }
    final long = runs.where((r) => r.isNotEmpty).toList();
    expect(long.length, greaterThan(10));
    // Mori moves while a sprite is shown (a step-wise walk would keep one
    // position per sprite) ...
    final moving = long.where((r) => r.length > 1).length;
    expect(moving, greaterThan(long.length * 0.8));
    // ... a pixel or two per frame, never a jump.
    expect(biggest, lessThanOrEqualTo(3));
  });

  testWidgets('new data makes Mori look up', (t) async {
    await t.pumpWidget(host(mori(roam: false, lookUpKey: 1)));
    await t.pump(const Duration(milliseconds: 100));
    await t.pumpWidget(host(mori(roam: false, lookUpKey: 2)));
    final seen = <String>{};
    for (var i = 0; i < 1500 ~/ 16; i++) {
      await t.pump(const Duration(milliseconds: 16));
      seen.add(assetOf(t)!);
    }
    expect(seen, contains('assets/mori/calm_lookup_in_0.png'));
  });

  testWidgets('hidden window pauses; resuming does not jump', (t) async {
    Widget tree(bool on) => TickerMode(enabled: on, child: host(mori()));
    await t.pumpWidget(tree(true));
    await t.pump(const Duration(milliseconds: 100));
    await t.pumpWidget(tree(false));
    final a = assetOf(t);
    final x = leftOf(t);
    await t.pump(const Duration(seconds: 10));
    expect(assetOf(t), a);
    expect(leftOf(t), x);
    await t.pumpWidget(tree(true));
    await t.pump(const Duration(milliseconds: 16));
    await t.pump(const Duration(milliseconds: 16));
    // At most a frame's worth of time passed: still idle frame 0 (300 ms).
    expect(assetOf(t), a);
    expect(leftOf(t), x);
  });

  /// Pumps 4 ms frames until Mori walks with its glide timer armed (no
  /// frame scheduled until the next pixel). Fails the test if it never does.
  Future<void> untilGlidePause(WidgetTester t) async {
    for (var i = 0; i < 30000 ~/ 4; i++) {
      await t.pump(const Duration(milliseconds: 4));
      if (assetOf(t)!.contains('_walk_') && !t.binding.hasScheduledFrame) {
        return;
      }
    }
    fail('never paused while walking');
  }

  testWidgets('with the glide pauses, every frame shows Mori where a '
      'frame-by-frame run of the same walk puts it (or a frame before)', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(host(mori(seed: 3)));
    // The same machine, advanced in plain 4 ms steps: height 64 at dpr 1
    // is 2 px per art pixel; the 600 wide box leaves 300 - 32 art px.
    final ref = MoriMotion(
      manifest: manifest,
      stage: MoriStage.calm,
      roam: true,
      random: Random(3),
    )..setMaxX(600 ~/ 2 - 32);
    var off = 0;
    var walking = 0;
    var prevWant = (ref.smoothX * 2).roundToDouble();
    for (var i = 0; i < 30000 ~/ 4; i++) {
      await t.pump(const Duration(milliseconds: 4));
      ref.advance(4);
      final want = (ref.smoothX * 2).roundToDouble();
      if (ref.walking) walking++;
      // A walk's ticker starts on the frame after the sprite timer, so the
      // widget may run one frame behind the reference; never more, and
      // never a position the reference does not reach.
      final l = leftOf(t);
      if ((l - want).abs() > 0.5 && (l - prevWant).abs() > 0.5) off++;
      prevWant = want;
    }
    expect(walking, greaterThan(500));
    expect(off, 0, reason: '$off frames off');
  });

  testWidgets('a glide timer that fires 10 s late moves Mori a frame, not '
      '10 s', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(host(mori(seed: 3)));
    await untilGlidePause(t);
    final x = leftOf(t);
    // The timer fires on time, but the next frame comes 10 s later (UI
    // thread stalled, sleep): one long frame.
    await t.pump(const Duration(seconds: 10));
    // At most the pause plus one usual step (100 ms): a few px, not 10 s
    // of walking (about 400 px at this scale).
    expect((leftOf(t) - x).abs(), lessThanOrEqualTo(8.0));
  });

  testWidgets('hidden while gliding: paused; shown again, it walks on from '
      'where it was', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetDevicePixelRatio);
    final on = ValueNotifier(true);
    addTearDown(on.dispose);
    await t.pumpWidget(
      ValueListenableBuilder<bool>(
        valueListenable: on,
        builder: (_, v, child) => TickerMode(enabled: v, child: child!),
        child: host(mori(seed: 3)),
      ),
    );
    await untilGlidePause(t);
    on.value = false;
    await t.pump();
    final a = assetOf(t);
    final x = leftOf(t);
    await t.pump(const Duration(seconds: 10));
    expect(assetOf(t), a);
    expect(leftOf(t), x);
    expect(t.binding.hasScheduledFrame, isFalse);
    on.value = true;
    await t.pump();
    var prev = leftOf(t);
    var moved = 0.0;
    for (var i = 0; i < 2000 ~/ 16; i++) {
      await t.pump(const Duration(milliseconds: 16));
      final l = leftOf(t);
      // No jump: a 16 ms frame covers well under one step (4 px here).
      expect((l - prev).abs(), lessThanOrEqualTo(4.0));
      moved += (l - prev).abs();
      prev = l;
    }
    expect(moved, greaterThan(0), reason: 'walks on after showing');
  });

  testWidgets('reduced motion shows the still frame only', (t) async {
    const media = MediaQueryData(disableAnimations: true);
    await t.pumpWidget(host(mori(), media: media));
    expect(assetOf(t), 'assets/mori/calm_idle_0.png');
    final x = leftOf(t);
    await t.pump(const Duration(seconds: 10));
    expect(assetOf(t), 'assets/mori/calm_idle_0.png');
    expect(leftOf(t), x);
    expect(t.binding.hasScheduledFrame, isFalse);

    await t.pumpWidget(host(mori(stage: MoriStage.asleep), media: media));
    expect(assetOf(t), 'assets/mori/asleep_sleep_0.png');
  });

  testWidgets('tapping Mori types the summary, then shows it for 4 seconds', (
    t,
  ) async {
    await t.pumpWidget(
      host(mori(stage: MoriStage.asleep, summary: 'Codex 87%')),
    );
    await t.tap(find.byType(Image));
    await t.pump();
    // A letter at once, then one every 25 ms: 9 letters by 200 ms.
    expect(find.text('C'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('Codex'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('Codex 87%'), findsOneWidget);
    // 4 s from the last letter.
    await t.pump(const Duration(milliseconds: 3900));
    expect(find.text('Codex 87%'), findsOneWidget);
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Codex 87%'), findsNothing);
  });

  testWidgets('the bubble\'s tail points down at Mori and follows it', (
    t,
  ) async {
    await t.pumpWidget(
      host(mori(stage: MoriStage.asleep, summary: 'Codex 87%')),
    );
    await t.tap(find.byType(Image));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final bubble = t.getRect(find.byType(TailedBubble));
    final sprite = t.getRect(find.byType(Image));
    final tail = t
        .renderObject<RenderTailedBubble>(find.byType(TailedBubble))
        .lastTail!;
    expect(tail.side, AxisDirection.down);
    final want = (sprite.center.dx - bubble.left).clamp(17, bubble.width - 17);
    expect(tail.at, closeTo(want, 0.5));
  });

  testWidgets('a long line types in 1.2 s at most, timer-driven: no frames '
      'between letters', (t) async {
    const long =
        'Claude 5시간 42% 사용 · 2시간 14분 뒤 리셋\n'
        'Codex 5시간 87% 사용 · 35분 뒤 리셋\n'
        'Gemini 주간 12% 사용 · 6일 뒤 리셋';
    await t.pumpWidget(host(mori(stage: MoriStage.asleep, summary: long)));
    await t.tap(find.byType(Image));
    await t.pump();
    // Past the fade-in.
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text(long), findsNothing);
    expect(t.binding.hasScheduledFrame, isFalse, reason: 'between letters');
    await t.pump(const Duration(milliseconds: 900));
    expect(find.text(long), findsOneWidget);
  });

  testWidgets('a click on Mori or the bubble while typing shows the rest at '
      'once; the bubble then closes 4 s later', (t) async {
    const text = '해바라기씨 하나만 더 있으면 좋겠어요';
    await t.pumpWidget(host(mori(stage: MoriStage.asleep, summary: text)));
    await t.tap(find.byType(Image));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text(text), findsNothing);
    await t.tap(find.byType(TypedText).first);
    await t.pump();
    expect(find.text(text), findsOneWidget);
    await t.pump(const Duration(milliseconds: 3900));
    expect(find.text(text), findsOneWidget);
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text(text), findsNothing);

    await t.tap(find.byType(Image));
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text(text), findsNothing);
    await t.tap(find.byType(Image));
    await t.pump();
    expect(find.text(text), findsOneWidget, reason: 'Mori clicked again');
  });

  testWidgets('reduced motion: the whole line at once', (t) async {
    await t.pumpWidget(
      host(
        mori(stage: MoriStage.asleep, summary: 'Codex 87%'),
        media: const MediaQueryData(disableAnimations: true),
      ),
    );
    await t.tap(find.byType(Image));
    await t.pump();
    expect(find.text('Codex 87%'), findsOneWidget);
  });

  testWidgets('the summary changing while open (the clock) does not start '
      'the typing again', (t) async {
    Widget at(String s) => host(mori(stage: MoriStage.asleep, summary: s));
    await t.pumpWidget(at('리셋 2시간 14분'));
    await t.tap(find.byType(Image));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('리셋 2시간 14분'), findsOneWidget);
    await t.pumpWidget(at('리셋 2시간 13분'));
    await t.pump();
    expect(find.text('리셋 2시간 13분'), findsOneWidget);
    // Mid-typing: it goes on from where it was.
    await t.pumpWidget(at('리셋 2시간 14분 · 오늘'));
    await t.tap(find.byType(Image));
    await t.pump(const Duration(milliseconds: 4500));
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.byType(Image));
    await t.pump(const Duration(milliseconds: 100));
    final before = t
        .widget<Text>(
          find.descendant(
            of: find.byType(TypedText).first,
            matching: find.byType(Text),
          ),
        )
        .data!;
    await t.pumpWidget(at('리셋 2시간 13분 · 오늘'));
    await t.pump();
    final after = t
        .widget<Text>(
          find.descendant(
            of: find.byType(TypedText).first,
            matching: find.byType(Text),
          ),
        )
        .data!;
    expect(after.length, greaterThanOrEqualTo(before.length));
  });

  testWidgets('screen readers get the whole line from the first letter', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(
      host(mori(stage: MoriStage.asleep, summary: 'Codex 87%')),
    );
    await t.tap(find.byType(Image));
    await t.pump();
    // Still typing (fading in), but the label is all of it.
    await t.pump(const Duration(milliseconds: 60));
    expect(find.text('Codex 87%'), findsNothing);
    expect(find.bySemanticsLabel('Codex 87%'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('the painted tail follows a walking Mori', (t) async {
    // Seed 5 walks right through the whole bubble's time.
    await t.pumpWidget(
      host(mori(stage: MoriStage.calm, summary: 'Codex 87%', seed: 5)),
    );
    await t.pump(const Duration(seconds: 3));
    await t.tap(find.byType(Image));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    final xs = <double>{};
    for (var i = 0; i < 14; i++) {
      final bubble = t.getRect(find.byType(TailedBubble));
      final sprite = t.getRect(find.byType(Image));
      final tail = t
          .renderObject<RenderTailedBubble>(find.byType(TailedBubble))
          .lastTail!;
      expect(tail.side, AxisDirection.down);
      final want = sprite.center.dx - bubble.left;
      final lo = 12 + tail.halfWidth, hi = bubble.width - lo;
      expect(tail.at, closeTo(want.clamp(lo, hi), 0.5), reason: 'step $i');
      xs.add(sprite.left.roundToDouble());
      await t.pump(const Duration(milliseconds: 250));
    }
    expect(xs.length, greaterThan(5), reason: 'Mori walked: $xs');
  });

  testWidgets('the bubble stays inside the widget window', (t) async {
    t.view.physicalSize = const Size(320, 120);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    const text = 'Codex 5시간 87% 사용 · 35분 뒤 리셋';
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          snapshotsProvider.overrideWith((ref) => Stream.value(allSnaps())),
          clockProvider.overrideWithValue(() => fixedNow),
        ],
        child: MaterialApp(
          theme: tokTheme(Brightness.light),
          home: WidgetPage(
            onDoubleTap: () {},
            mori: mori(summary: text, height: 60, roam: false),
          ),
        ),
      ),
    );
    await t.pump();
    await t.tap(find.byType(Image));
    await t.pump();
    await t.pump(const Duration(milliseconds: 1000));
    final bubble = t.getRect(
      find
          .ancestor(
            of: find.text('Codex 5시간 87% 사용\n35분 뒤 리셋'),
            matching: find.byType(TailedBubble),
          )
          .first,
    );
    expect(bubble.left, greaterThanOrEqualTo(0));
    expect(bubble.top, greaterThanOrEqualTo(0));
    expect(bubble.right, lessThanOrEqualTo(320));
    expect(bubble.bottom, lessThanOrEqualTo(120));
    // Not covering Mori.
    final sprite = t.getRect(find.byType(Image));
    expect(bubble.overlaps(sprite), isFalse, reason: '$bubble over $sprite');
    // Its tail, as painted: on the side toward Mori, between the corners.
    // The fade-in's clock starts with the frame after the tap's.
    await t.pump(const Duration(milliseconds: 300));
    final tail = t
        .renderObject<RenderTailedBubble>(find.byType(TailedBubble))
        .lastTail!;
    expect(tail.side, AxisDirection.left);
    expect(tail.at, inInclusiveRange(17, bubble.height - 17));
  });

  testWidgets('the bubble fades in and out; reduced motion snaps', (t) async {
    await t.pumpWidget(
      host(mori(stage: MoriStage.asleep, summary: 'Codex 87%')),
    );
    await t.tap(find.byType(Image));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    double opacity() => t
        .widget<Opacity>(
          find.ancestor(
            of: find.byType(TypedText).first,
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    expect(opacity(), inExclusiveRange(0, 1));
    await t.pump(const Duration(milliseconds: 200));
    expect(opacity(), 1);
    // Esc closes it (fading out).
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    expect(opacity(), inExclusiveRange(0, 1));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();
    expect(find.text('Codex 87%'), findsNothing);

    await t.pumpWidget(
      host(
        mori(stage: MoriStage.asleep, summary: 'Codex 87%'),
        media: const MediaQueryData(disableAnimations: true),
      ),
    );
    await t.tap(find.byType(Image));
    await t.pump();
    expect(opacity(), 1);
  });

  testWidgets('a reaction shows after 240 ms for 1.6 s', (t) async {
    Widget withReaction(MoriReaction? r) => host(
      Mori(
        stage: MoriStage.asleep,
        summary: 's',
        reaction: r,
        manifest: manifest,
        random: Random(1),
      ),
    );
    await t.pumpWidget(withReaction(null));
    await t.pumpWidget(
      withReaction(
        const MoriReaction(1, Icons.priority_high_rounded, '한도가 줄었어요'),
      ),
    );
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('한도가 줄었어요'), findsNothing);
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('한도가 줄었어요'), findsOneWidget);
    expect(find.byIcon(Icons.priority_high_rounded), findsOneWidget);
    await t.pump(const Duration(milliseconds: 1600));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump();
    expect(find.text('한도가 줄었어요'), findsNothing);
  });

  group('MoriSay', () {
    Widget saying(MoriSay? say, {String summary = 'Codex 87%'}) => host(
      Mori(
        stage: MoriStage.calm,
        summary: summary,
        say: say,
        pokeLine: (n) => n >= 3 ? '간지러워요!' : null,
        manifest: manifest,
        random: Random(1),
      ),
    );

    testWidgets('a card click shows that provider, then closes', (t) async {
      await t.pumpWidget(saying(null));
      await t.pumpWidget(
        saying(const MoriSay(1, 'Claude 5시간 42% 사용', userAsked: true)),
      );
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Claude 5시간 42% 사용'), findsOneWidget);
      expect(find.text('Codex 87%'), findsNothing);
      await t.pump(const Duration(seconds: 4));
      await t.pump(const Duration(milliseconds: 300));
      await t.pump();
      expect(find.text('Claude 5시간 42% 사용'), findsNothing);
    });

    testWidgets('a bubble closed under the pointer does not keep the next '
        'one open', (t) async {
      await t.pumpWidget(saying(null));
      await t.pumpWidget(
        saying(const MoriSay(1, 'Claude 5시간 42% 사용', userAsked: true)),
      );
      await t.pump(const Duration(milliseconds: 800));
      final text = find.text('Claude 5시간 42% 사용');
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: t.getCenter(text));
      await t.pump();
      await mouse.moveTo(t.getCenter(text));
      await t.pump();
      // Closed by a click while hovered: the overlay goes, no exit event.
      await t.tap(text);
      await t.pump(const Duration(milliseconds: 400));
      await t.pump();
      expect(text, findsNothing);
      await mouse.moveTo(Offset.zero);
      await t.pump();
      await t.pumpWidget(
        saying(const MoriSay(2, 'Codex 5시간 10% 사용', userAsked: true)),
      );
      await t.pump(const Duration(milliseconds: 800));
      expect(find.text('Codex 5시간 10% 사용'), findsOneWidget);
      await t.pump(const Duration(seconds: 4));
      await t.pump(const Duration(milliseconds: 300));
      await t.pump();
      expect(find.text('Codex 5시간 10% 사용'), findsNothing);
      await mouse.removePointer();
    });

    testWidgets('a long answer in the small widget can be scrolled and stays '
        'while hovered', (t) async {
      t.view.physicalSize = const Size(240, 90);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      Widget small(MoriSay? say) => MaterialApp(
        theme: tokTheme(Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(240, 90),
            textScaler: TextScaler.linear(1.6),
          ),
          child: Scaffold(
            body: Align(
              alignment: Alignment.centerLeft,
              child: SizedBox.square(
                dimension: 40,
                child: Mori(
                  stage: MoriStage.calm,
                  summary: 's',
                  say: say,
                  roam: false,
                  height: 40,
                  manifest: manifest,
                  random: Random(1),
                ),
              ),
            ),
          ),
        ),
      );
      const long =
          'Claude 4시간 57분 뒤 · 08:20\nCodex 2시간 9분 뒤 · 05:32\n'
          'Antigravity 6일 23시간 뒤';
      await t.pumpWidget(small(null));
      await t.pumpWidget(small(const MoriSay(1, long, userAsked: true)));
      await t.pump(const Duration(milliseconds: 1300));
      final scroll = find.descendant(
        of: find.byType(SingleChildScrollView),
        matching: find.byType(Scrollable),
      );
      final pos = t.state<ScrollableState>(scroll).position;
      expect(pos.maxScrollExtent, greaterThan(0), reason: 'it overflows');
      final gesture = await t.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: t.getCenter(scroll));
      await t.pump();
      await gesture.moveTo(t.getCenter(scroll));
      t.binding.handlePointerEvent(
        PointerScrollEvent(
          position: t.getCenter(scroll),
          scrollDelta: const Offset(0, 40),
        ),
      );
      await t.pump(const Duration(milliseconds: 100));
      expect(pos.pixels, greaterThan(0), reason: 'the wheel scrolls it');
      // Hovered: it does not close under the pointer.
      await t.pump(const Duration(seconds: 6));
      expect(find.textContaining('Antigravity'), findsOneWidget);
      await gesture.moveTo(Offset.zero);
      await t.pump(const Duration(seconds: 3));
      await t.pump(const Duration(milliseconds: 300));
      await t.pump();
      expect(find.textContaining('Antigravity'), findsNothing);
      await gesture.removePointer();
    });

    testWidgets('an idle line never covers what the user asked for', (t) async {
      await t.pumpWidget(saying(null));
      await t.pumpWidget(
        saying(const MoriSay(1, 'Claude 5시간 42% 사용', userAsked: true)),
      );
      await t.pump(const Duration(milliseconds: 300));
      await t.pumpWidget(saying(const MoriSay(2, '볼 주머니 정리 중이에요')));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Claude 5시간 42% 사용'), findsOneWidget);
      expect(find.text('볼 주머니 정리 중이에요'), findsNothing);
    });

    testWidgets('an idle line shows when nothing else is up', (t) async {
      await t.pumpWidget(saying(null));
      await t.pumpWidget(saying(const MoriSay(1, '볼 주머니 정리 중이에요')));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('볼 주머니 정리 중이에요'), findsOneWidget);
      await t.pump(const Duration(milliseconds: 3200));
      await t.pump(const Duration(milliseconds: 300));
      await t.pump();
      expect(find.text('볼 주머니 정리 중이에요'), findsNothing);
    });

    testWidgets('clicking Mori always gives the summary; quick taps add a '
        'line', (t) async {
      await t.pumpWidget(saying(null));
      for (var i = 0; i < 3; i++) {
        await t.tap(find.byType(Image));
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Codex 87%'), findsOneWidget);
      expect(find.text('간지러워요!'), findsOneWidget);
    });
  });
}
