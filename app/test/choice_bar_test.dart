import 'dart:ui'
    show
        CheckedState,
        SemanticsAction,
        SemanticsActionEvent,
        SemanticsRole,
        Tristate;

import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/choice_bar.dart';
import 'package:tokmori/shared/theme.dart';

/// A bar whose value follows its own callback (like the settings page).
class Host extends StatefulWidget {
  const Host({super.key, required this.choices, this.start = 0, this.log});
  final List<(int, String)> choices;
  final int start;

  final List<int>? log;
  @override
  State<Host> createState() => HostState();
}

class HostState extends State<Host> {
  late int value = widget.start;
  void set(int v) => setState(() => value = v);
  @override
  Widget build(BuildContext context) => ChoiceBar<int>(
    choices: widget.choices,
    value: value,
    onChanged: (v) {
      widget.log?.add(v);
      set(v);
    },
  );
}

const three = [(0, '시스템'), (1, '라이트'), (2, '다크')];
const two = [(0, '바탕화면에 붙이기'), (1, '항상 위')];

Widget app(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool reduced = false,
  TextDirection direction = TextDirection.ltr,
}) => MaterialApp(
  theme: tokTheme(brightness),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: Directionality(
      textDirection: direction,
      child: Scaffold(body: Center(child: child)),
    ),
  ),
);

Finder seg(int i) => find.byKey(ValueKey('choice-seg-$i'));
final thumb = find.byKey(const ValueKey('choice-thumb'));
final bar = find.byType(ChoiceBar<int>);

void main() {
  double segW(int n) => ChoiceBar.width / n;
  double thumbLeft(WidgetTester t) =>
      t.getTopLeft(thumb).dx - t.getTopLeft(bar).dx;

  testWidgets('one size for every bar; equal segments; whole segment is '
      'the target', (t) async {
    for (final choices in [three, two]) {
      await t.pumpWidget(app(Host(choices: choices)));
      expect(t.getSize(bar), const Size(ChoiceBar.width, ChoiceBar.height));
      final n = choices.length;
      for (var i = 0; i < n; i++) {
        expect(t.getSize(seg(i)).width, closeTo(segW(n), 0.01));
        expect(t.getSize(seg(i)).height, ChoiceBar.height);
      }
      expect(find.byIcon(Icons.check), findsNothing, reason: 'no checkmark');
    }
  });

  testWidgets('a tap anywhere on a segment selects it, once', (t) async {
    final log = <int>[];
    await t.pumpWidget(app(Host(choices: three, log: log)));
    await t.tapAt(t.getTopLeft(seg(2)) + const Offset(4, 4));
    await t.pumpAndSettle();
    expect(log, [2]);
    await t.tap(seg(2));
    await t.pumpAndSettle();
    expect(log, [2], reason: 'the selected one again: no change');
  });

  testWidgets('the thumb slides over 190 ms (ease out), then no frames', (
    t,
  ) async {
    await t.pumpWidget(app(const Host(choices: three)));
    expect(thumbLeft(t), closeTo(ChoiceBar.inset, 0.01));
    expect(
      t.getSize(thumb).width,
      closeTo(segW(3) - 2 * ChoiceBar.inset, 0.01),
    );
    await t.tap(seg(2));
    await t.pump();
    expect(thumbLeft(t), closeTo(ChoiceBar.inset, 0.01), reason: 'start');
    await t.pump(const Duration(milliseconds: 95));
    final mid = thumbLeft(t);
    final end = ChoiceBar.inset + 2 * segW(3);
    // Half the time, past half the way (ease out).
    expect(mid, greaterThan((ChoiceBar.inset + end) / 2));
    expect(mid, lessThan(end - 1));
    await t.pump(const Duration(milliseconds: 95));
    expect(thumbLeft(t), closeTo(end, 0.01));
    await t.pump(const Duration(milliseconds: 50));
    expect(t.binding.hasScheduledFrame, isFalse, reason: 'no idle ticker');
  });

  testWidgets('a value set from outside moves the thumb too', (t) async {
    await t.pumpWidget(app(const Host(choices: three)));
    t.state<HostState>(find.byType(Host)).set(1);
    await t.pump();
    await t.pump(const Duration(milliseconds: 95));
    expect(thumbLeft(t), lessThan(ChoiceBar.inset + segW(3) - 1));
    await t.pumpAndSettle();
    expect(thumbLeft(t), closeTo(ChoiceBar.inset + segW(3), 0.01));
  });

  testWidgets('reduced motion: the thumb jumps', (t) async {
    await t.pumpWidget(app(const Host(choices: three), reduced: true));
    await t.tap(seg(2));
    await t.pump();
    expect(thumbLeft(t), closeTo(ChoiceBar.inset + 2 * segW(3), 0.01));
    expect(t.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('keyboard: one Tab stop entering on the chosen option, with '
      'a ring; arrows (all four) move and choose, wrapping', (t) async {
    final log = <int>[];
    final other = <int>[];
    await t.pumpWidget(
      app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Host(choices: three, start: 1, log: log),
            Host(choices: two, log: other),
          ],
        ),
      ),
    );
    final ring = find.byKey(const ValueKey('choice-focus'));
    expect(ring, findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    expect(ring, findsOneWidget);
    expect(
      find.descendant(of: seg(1).first, matching: ring),
      findsOneWidget,
      reason: 'on the chosen option',
    );
    final box = t.widget<DecoratedBox>(ring).decoration as BoxDecoration;
    expect((box.border! as Border).top.width, 2);
    expect((box.border! as Border).top.color, TokPalette.light.link);
    for (final k in [
      LogicalKeyboardKey.arrowRight, // 2
      LogicalKeyboardKey.arrowRight, // wraps to 0
      LogicalKeyboardKey.arrowLeft, // wraps to 2
      LogicalKeyboardKey.arrowDown, // 0
      LogicalKeyboardKey.arrowUp, // 2
    ]) {
      await t.sendKeyEvent(k);
      await t.pumpAndSettle();
    }
    expect(log, [2, 0, 2, 0, 2]);
    // Enter or Space on the chosen one: nothing new.
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(log, [2, 0, 2, 0, 2]);
    // The next Tab leaves the bar for the next bar's chosen option.
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    expect(find.descendant(of: seg(0).last, matching: ring), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(other, [1]);
    expect(log, hasLength(5));
  });

  testWidgets('Enter and Space choose the focused option (none chosen yet)', (
    t,
  ) async {
    final log = <int>[];
    await t.pumpWidget(
      app(ChoiceBar<int>(choices: three, value: 9, onChanged: log.add)),
    );
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(log, [0, 0]);
  });

  testWidgets('a click moves keyboard focus to the clicked option, without '
      'the keyboard ring', (t) async {
    final log = <int>[];
    await t.pumpWidget(app(Host(choices: three, log: log)));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    await t.tap(seg(2));
    await t.pumpAndSettle();
    expect(log, [2]);
    expect(find.byKey(const ValueKey('choice-focus')), findsNothing);
    // Space chooses the clicked option, not the one focused before.
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pumpAndSettle();
    expect(log, [2]);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(log, [2, 0], reason: 'from the clicked option, wrapping');
    expect(find.byKey(const ValueKey('choice-focus')), findsOneWidget);
  });

  testWidgets('semantics: one radio group, one node per option (label, '
      'state, tap and focus actions), nothing duplicated', (t) async {
    final handle = t.ensureSemantics();
    final log = <int>[];
    await t.pumpWidget(app(Host(choices: two, log: log)));
    final group = t.getSemantics(bar);
    expect(group.getSemanticsData().role, SemanticsRole.radioGroup);
    final options = <SemanticsNode>[];
    group.visitChildren((n) {
      options.add(n);
      return true;
    });
    expect(options, hasLength(2));
    for (final o in options) {
      var children = 0;
      o.visitChildren((_) {
        children++;
        return true;
      });
      expect(children, 0, reason: 'no second tappable or label node');
    }
    expect(
      options[0],
      isSemantics(
        label: '바탕화면에 붙이기',
        isInMutuallyExclusiveGroup: true,
        hasCheckedState: true,
        isChecked: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    expect(
      options[1],
      isSemantics(
        label: '항상 위',
        isInMutuallyExclusiveGroup: true,
        hasCheckedState: true,
        isChecked: false,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    void act(SemanticsNode n, SemanticsAction a) =>
        t.binding.performSemanticsAction(
          SemanticsActionEvent(type: a, viewId: t.view.viewId, nodeId: n.id),
        );
    act(options[1], SemanticsAction.focus);
    await t.pumpAndSettle();
    final after = <SemanticsNode>[];
    t.getSemantics(bar).visitChildren((n) {
      after.add(n);
      return true;
    });
    expect(
      after[1].getSemanticsData().flagsCollection.isFocused,
      Tristate.isTrue,
      reason: 'the focus action puts keyboard focus on that option',
    );
    act(options[1], SemanticsAction.tap);
    await t.pumpAndSettle();
    expect(log, [1]);
    handle.dispose();
  });

  testWidgets('a label too long for its segment scales down, one line', (
    t,
  ) async {
    await t.pumpWidget(
      app(const Host(choices: [(0, '아주아주 길고 긴 이름의 선택지'), (1, '둘'), (2, '셋')])),
    );
    expect(t.takeException(), isNull);
    final text = find.text('아주아주 길고 긴 이름의 선택지');
    final r = t.getRect(text);
    final s = t.getRect(seg(0));
    expect(r.left, greaterThanOrEqualTo(s.left));
    expect(r.right, lessThanOrEqualTo(s.right));
    expect(r.height, lessThan(20), reason: 'scaled down, not wrapped');
  });

  testWidgets('light and dark: divider border, 20% accent thumb, text colour', (
    t,
  ) async {
    for (final b in Brightness.values) {
      final palette = b == Brightness.dark ? TokPalette.dark : TokPalette.light;
      await t.pumpWidget(app(const Host(choices: three), brightness: b));
      await t.pumpAndSettle();
      final frame =
          t
                  .widget<DecoratedBox>(
                    find.byKey(const ValueKey('choice-frame')),
                  )
                  .decoration
              as BoxDecoration;
      expect((frame.border! as Border).top.color, palette.divider);
      final th =
          t
                  .widget<DecoratedBox>(
                    find.descendant(
                      of: thumb,
                      matching: find.byType(DecoratedBox),
                    ),
                  )
                  .decoration
              as BoxDecoration;
      expect(th.color, TokColors.accent.withValues(alpha: 0.20));
      final selected = t.widget<Text>(find.text('시스템'));
      final style = DefaultTextStyle.of(t.element(find.text('시스템'))).style
          .merge(selected.style);
      expect(style.color, palette.text);
    }
  });

  testWidgets('right to left: the thumb sits under the chosen label, arrows '
      'follow the reading direction', (t) async {
    final log = <int>[];
    await t.pumpWidget(
      app(
        Host(choices: three, log: log),
        direction: TextDirection.rtl,
      ),
    );
    final b = t.getRect(bar);
    expect(t.getRect(seg(0)).right, closeTo(b.right, 0.01));
    expect(t.getRect(thumb).right, closeTo(b.right - ChoiceBar.inset, 0.01));
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(log, [1]);
    final r = t.getRect(thumb);
    expect(r.center.dx, closeTo(t.getRect(seg(1)).center.dx, 0.01));
  });

  testWidgets('a value that is not an option: no thumb, nothing checked; '
      'choosing one shows the thumb there at once', (t) async {
    final handle = t.ensureSemantics();
    var value = 7;
    late StateSetter set;
    await t.pumpWidget(
      app(
        StatefulBuilder(
          builder: (context, s) {
            set = s;
            return ChoiceBar<int>(
              choices: three,
              value: value,
              onChanged: (v) => set(() => value = v),
            );
          },
        ),
      ),
    );
    expect(thumb, findsNothing);
    final group = t.getSemantics(bar);
    group.visitChildren((n) {
      expect(
        n.getSemanticsData().flagsCollection.isChecked,
        isNot(CheckedState.isTrue),
      );
      return true;
    });
    await t.tap(seg(0));
    await t.pump();
    expect(value, 0);
    expect(thumbLeft(t), closeTo(ChoiceBar.inset, 0.01));
    handle.dispose();
  });

  testWidgets('the contract: options, each value once', (t) async {
    await t.pumpWidget(
      app(ChoiceBar<int>(choices: const [], value: 0, onChanged: (_) {})),
    );
    expect(t.takeException(), isAssertionError);
    await t.pumpWidget(
      app(
        ChoiceBar<int>(
          choices: const [(0, 'a'), (0, 'b')],
          value: 0,
          onChanged: (_) {},
        ),
      ),
    );
    expect(t.takeException(), isAssertionError);
  });

  testWidgets('reduced motion turned on during a slide: it lands at once', (
    t,
  ) async {
    await t.pumpWidget(app(const Host(choices: three)));
    await t.tap(seg(2));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    final host = t.state<HostState>(find.byType(Host));
    await t.pumpWidget(
      app(Host(key: host.widget.key, choices: three), reduced: true),
    );
    await t.pump();
    expect(thumbLeft(t), closeTo(ChoiceBar.inset + 2 * segW(3), 0.01));
  });

  testWidgets('a new choice during a slide carries on from where the thumb '
      'is; just before 190 ms it has not arrived', (t) async {
    await t.pumpWidget(app(const Host(choices: three)));
    await t.tap(seg(2));
    await t.pump();
    await t.pump(const Duration(milliseconds: 185));
    final end = ChoiceBar.inset + 2 * segW(3);
    final late = thumbLeft(t);
    expect(late, lessThan(end - 0.01));
    expect(late, greaterThan(end - 2));
    // Back to 0 from wherever it is.
    t.state<HostState>(find.byType(Host)).set(0);
    await t.pump();
    expect(thumbLeft(t), closeTo(late, 0.5), reason: 'no jump');
    await t.pump(const Duration(milliseconds: 95));
    expect(thumbLeft(t), inExclusiveRange(ChoiceBar.inset, late));
    await t.pumpAndSettle();
    expect(thumbLeft(t), closeTo(ChoiceBar.inset, 0.01));
  });

  testWidgets('taps right beside each boundary and at the frame edges', (
    t,
  ) async {
    final log = <int>[];
    await t.pumpWidget(app(Host(choices: three, start: 1, log: log)));
    final b = t.getRect(bar);
    final w = segW(3);
    Future<void> at(double x) async {
      await t.tapAt(Offset(b.left + x, b.center.dy));
      await t.pumpAndSettle();
    }

    await at(0.5);
    await at(w - 0.5);
    await at(w + 0.5);
    await at(2 * w - 0.5);
    await at(2 * w + 0.5);
    await at(ChoiceBar.width - 0.5);
    await at(1.5 * w);
    expect(log, [0, 1, 2, 1]);
  });
}
