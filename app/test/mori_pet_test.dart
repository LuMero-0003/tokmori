import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/mori.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/mori_fixture.dart';

class FakeSound implements MoriPetSound {
  final calls = <String>[];
  @override
  Future<bool> play(int index) async {
    calls.add('play $index');
    return true;
  }

  @override
  void stop() => calls.add('stop');
}

void main() {
  final manifest = loadMoriManifest();

  Widget host(Widget child, {MediaQueryData? media, bool ticking = true}) {
    Widget body = Align(
      alignment: Alignment.bottomLeft,
      child: SizedBox(width: 600, height: 120, child: child),
    );
    if (media != null) body = MediaQuery(data: media, child: body);
    return MaterialApp(
      theme: tokTheme(Brightness.light),
      home: Scaffold(
        body: TickerMode(enabled: ticking, child: body),
      ),
    );
  }

  Mori mori(FakeSound sound, {String Function()? petLine, int seed = 1}) =>
      Mori(
        stage: MoriStage.calm,
        summary: 'Codex 87%',
        petLine: petLine ?? () => '헤헤, 고마워요',
        petSound: sound,
        manifest: manifest,
        random: Random(seed),
      );

  Finder hand([int? frame]) => frame == null
      ? find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('mori-pet-hand'),
        )
      : find.byKey(ValueKey('mori-pet-hand-$frame'));

  Matrix4? squash(WidgetTester t) {
    final f = find.ancestor(
      of: find.byWidgetPredicate(
        (w) => w is Image && w.image is ResizeImage && w.key == null,
      ),
      matching: find.byType(Transform),
    );
    for (final e in f.evaluate()) {
      final m = (e.widget as Transform).transform;
      if (m.entry(1, 1) != 1 || m.entry(0, 0) != 1) return m;
    }
    return null;
  }

  /// Right button down on Mori (released with [up]).
  Future<TestGesture> down(WidgetTester t) async {
    final g = await t.startGesture(
      t.getCenter(
        find
            .descendant(of: find.byType(Mori), matching: find.byType(Image))
            .first,
      ),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await t.pump();
    return g;
  }

  Future<void> up(WidgetTester t, TestGesture g) async {
    await g.up();
    await t.pump();
  }

  Future<void> click(WidgetTester t) async => up(t, await down(t));

  test('timing: a pat is 5 frames of 40 ms; 6 sounds; over after 600 ms', () {
    expect(MoriPet.pat, const Duration(milliseconds: 200));
    expect(MoriPet.sounds, 6);
    expect(MoriPet.settle, const Duration(milliseconds: 600));
    expect(MoriPet.squashY[2], 0.85);
    expect(MoriPet.squashX(2), closeTo(1.075, 1e-9));
  });

  testWidgets('one right click: one pat, sound with it, Mori squashed and '
      'still; the line once petting is over', (t) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    await t.pump(const Duration(milliseconds: 500));
    await click(t);
    expect(sound.calls, ['play 0'], reason: 'at once');
    expect(hand(0), findsOneWidget);
    expect(squash(t), isNull, reason: 'frame 0 is full height');
    final x = t.getTopLeft(hand(0)).dx;
    for (var f = 1; f < 5; f++) {
      await t.pump(const Duration(milliseconds: 40));
      expect(hand(f), findsOneWidget);
      expect(squash(t)!.entry(1, 1), closeTo(MoriPet.squashY[f], 1e-6));
      expect(t.getTopLeft(hand(f)).dx, x);
    }
    expect(squash(t)!.entry(0, 0), closeTo(MoriPet.squashX(4), 1e-6));
    await t.pump(const Duration(milliseconds: 40));
    expect(hand(), findsNothing, reason: 'one pat only');
    expect(sound.calls, ['play 0']);
    expect(find.text('헤헤, 고마워요'), findsNothing);
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('헤헤, 고마워요'), findsOneWidget);
  });

  testWidgets('held: pats back to back with the melody; released, the '
      'running pat ends and no more follow', (t) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    final g = await down(t);
    // 7 pats: index wraps after 6.
    for (var i = 0; i < 35; i++) {
      await t.pump(const Duration(milliseconds: 40));
    }
    expect(sound.calls, [for (var i = 0; i < 8; i++) 'play ${i % 6}']);
    expect(hand(0), findsOneWidget, reason: 'pat 8 just started');
    await t.pump(const Duration(milliseconds: 80));
    await up(t, g);
    expect(hand(2), findsOneWidget, reason: 'the running pat goes on');
    await t.pump(const Duration(milliseconds: 120));
    expect(hand(), findsNothing);
    expect(sound.calls, hasLength(8));
    expect(find.text('헤헤, 고마워요'), findsNothing, reason: 'not after every pat');
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('헤헤, 고마워요'), findsOneWidget);
  });

  testWidgets('quick clicks: a pat per click at their pace, the loop and '
      'sound start over; the melody starts over after a pause', (t) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    for (var i = 0; i < 3; i++) {
      await click(t);
      expect(hand(0), findsOneWidget, reason: 'click $i restarts the loop');
      await t.pump(const Duration(milliseconds: 80));
      expect(hand(2), findsOneWidget);
    }
    expect(sound.calls, ['play 0', 'play 1', 'play 2']);
    // Over (no pat for 600 ms): the next pat is the first sound again.
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(milliseconds: 500));
    await t.pump(const Duration(milliseconds: 1200));
    expect(find.text('헤헤, 고마워요'), findsOneWidget);
    await click(t);
    expect(sound.calls.last, 'play 0');
  });

  testWidgets('a held button lost (pointer cancel, leaving Mori) is a '
      'release', (t) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    final g = await down(t);
    await t.pump(const Duration(milliseconds: 100));
    await g.cancel();
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 40));
    expect(hand(), findsNothing);
    expect(sound.calls, ['play 0']);

    await t.pump(const Duration(seconds: 5));
    final h = await down(t);
    await h.moveTo(const Offset(590, 10));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(milliseconds: 40));
    expect(hand(), findsNothing, reason: 'left Mori: no more pats');
    await h.up();
  });

  testWidgets('a hidden window stops petting and its sound, no line', (
    t,
  ) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    final g = await down(t);
    await t.pump(const Duration(milliseconds: 100));
    await t.pumpWidget(host(mori(sound), ticking: false));
    expect(hand(), findsNothing);
    expect(sound.calls, ['play 0', 'stop']);
    await g.up();
    await t.pump(const Duration(seconds: 2));
    expect(find.text('헤헤, 고마워요'), findsNothing);
    expect(t.binding.hasScheduledFrame, isFalse);
  });

  Future<void> lifecycle(WidgetTester t, List<AppLifecycleState> states) async {
    for (final s in states) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  const hideStates = [AppLifecycleState.inactive, AppLifecycleState.hidden];
  const showStates = [AppLifecycleState.inactive, AppLifecycleState.resumed];

  testWidgets('hidden (app lifecycle, before any rebuild): petting, its '
      'sound and its line stop at once; nothing shows on return', (t) async {
    addTearDown(
      () => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    final g = await down(t);
    await t.pump(const Duration(milliseconds: 100));
    await lifecycle(t, hideStates);
    expect(sound.calls, ['play 0', 'stop'], reason: 'at once, no rebuild');
    await g.up();
    // Timers would run on while hidden; nothing must come of them.
    await t.binding.delayed(const Duration(seconds: 2));
    expect(sound.calls, ['play 0', 'stop']);
    await lifecycle(t, showStates);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(hand(), findsNothing);
    expect(find.text('헤헤, 고마워요'), findsNothing);
  });

  testWidgets('hidden (app lifecycle): an open bubble goes, typing stops', (
    t,
  ) async {
    addTearDown(
      () => t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
    );
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    await t.tap(
      find
          .descendant(of: find.byType(Mori), matching: find.byType(Image))
          .first,
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    await lifecycle(t, hideStates);
    await t.binding.delayed(const Duration(seconds: 1));
    await lifecycle(t, showStates);
    await t.pump();
    expect(find.text('Codex 87%'), findsNothing);
  });

  testWidgets('right button let go while the left stays down: the pats '
      'stop (buttons change on a move, not an up)', (t) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    final at = t.getCenter(
      find
          .descendant(of: find.byType(Mori), matching: find.byType(Image))
          .first,
    );
    final p = TestPointer(7, PointerDeviceKind.mouse);
    await t.sendEventToBinding(p.addPointer(location: at));
    await t.sendEventToBinding(p.down(at, buttons: kSecondaryMouseButton));
    await t.pump(const Duration(milliseconds: 100));
    await t.sendEventToBinding(
      p.move(at, buttons: kSecondaryMouseButton | kPrimaryMouseButton),
    );
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 40));
    expect(sound.calls, ['play 0', 'play 1'], reason: 'still held');
    await t.sendEventToBinding(p.move(at, buttons: kPrimaryMouseButton));
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(milliseconds: 200));
    expect(sound.calls, ['play 0', 'play 1'], reason: 'right released');
    // Pressed again while the left is still down: petting again.
    await t.pump(const Duration(seconds: 2));
    await t.sendEventToBinding(
      p.move(at, buttons: kSecondaryMouseButton | kPrimaryMouseButton),
    );
    await t.pump();
    expect(sound.calls.last, 'play 0');
    await t.sendEventToBinding(p.up());
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('a summary asked for during petting is not replaced by the '
      'petting line; the melody still starts over', (t) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    await click(t);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(
      find
          .descendant(of: find.byType(Mori), matching: find.byType(Image))
          .first,
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('Codex 87%'), findsOneWidget);
    expect(find.text('헤헤, 고마워요'), findsNothing);
    await click(t);
    expect(sound.calls.last, 'play 0');
  });

  testWidgets('the melody starts over exactly 600 ms after the last pat', (
    t,
  ) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    await click(t);
    await t.pump(const Duration(milliseconds: 590));
    await click(t);
    expect(sound.calls.last, 'play 1', reason: 'before 600 ms: goes on');
    await t.pump(const Duration(milliseconds: 610));
    await click(t);
    expect(sound.calls.last, 'play 0', reason: 'after 600 ms: over');
    await t.pump(const Duration(seconds: 2));
  });

  testWidgets('TickerMode off with a bubble up: it goes without hiding the '
      'overlay during the build', (t) async {
    final sound = FakeSound();
    await t.pumpWidget(host(mori(sound)));
    await t.tap(
      find
          .descendant(of: find.byType(Mori), matching: find.byType(Image))
          .first,
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Codex 87%'), findsOneWidget);
    await t.pumpWidget(host(mori(sound), ticking: false));
    expect(t.takeException(), isNull);
    await t.pump();
    expect(find.text('Codex 87%'), findsNothing);
    await t.pump(const Duration(seconds: 6));
    await t.pumpWidget(host(mori(sound)));
    await t.pump();
    expect(find.text('Codex 87%'), findsNothing, reason: 'not back');
  });

  testWidgets('reduced motion: the hand and the sound, Mori not squashed', (
    t,
  ) async {
    final sound = FakeSound();
    await t.pumpWidget(
      host(mori(sound), media: const MediaQueryData(disableAnimations: true)),
    );
    await click(t);
    await t.pump(const Duration(milliseconds: 80));
    expect(hand(2), findsOneWidget);
    expect(squash(t), isNull);
    expect(sound.calls, ['play 0']);
  });

  testWidgets('without a pet line (the widget) a right click is not Mori\'s', (
    t,
  ) async {
    final sound = FakeSound();
    var menu = 0;
    await t.pumpWidget(
      host(
        GestureDetector(
          onSecondaryTapUp: (_) => menu++,
          child: Mori(
            stage: MoriStage.calm,
            summary: 's',
            roam: false,
            height: 60,
            petSound: sound,
            manifest: manifest,
            random: Random(1),
          ),
        ),
      ),
    );
    await click(t);
    expect(hand(), findsNothing);
    expect(sound.calls, isEmpty);
    expect(menu, 1, reason: 'the widget menu still opens');
  });
}
