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
}) => MaterialApp(
  theme: tokTheme(brightness),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: Scaffold(body: Center(child: child)),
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

  testWidgets('keyboard: Tab focuses with a ring, arrows move the choice, '
      'Enter and Space select the focused segment', (t) async {
    final log = <int>[];
    await t.pumpWidget(app(Host(choices: three, log: log)));
    final ring = find.byKey(const ValueKey('choice-focus'));
    expect(ring, findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    expect(ring, findsOneWidget);
    final box = t.widget<DecoratedBox>(ring).decoration as BoxDecoration;
    expect((box.border! as Border).top.width, 2);
    expect((box.border! as Border).top.color, TokPalette.light.link);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(log, [1, 2], reason: 'stops at the last');
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await t.pumpAndSettle();
    expect(log, [1, 2, 1]);
    // Tab to the next segment (focus only), then Enter / Space selects.
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(log, [1, 2, 1, 2]);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.pumpAndSettle();
    expect(log, [1, 2, 1, 2, 1]);
  });

  testWidgets('semantics: a radio group, each with its label and state', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(app(const Host(choices: two)));
    expect(
      t.getSemantics(
        find.descendant(of: seg(0), matching: find.byType(Focus)).first,
      ),
      isSemantics(
        label: '바탕화면에 붙이기',
        isInMutuallyExclusiveGroup: true,
        hasCheckedState: true,
        isChecked: true,
        isFocusable: true,
        hasTapAction: true,
      ),
    );
    expect(
      t.getSemantics(
        find.descendant(of: seg(1), matching: find.byType(Focus)).first,
      ),
      isSemantics(
        label: '항상 위',
        isInMutuallyExclusiveGroup: true,
        hasCheckedState: true,
        isChecked: false,
        hasTapAction: true,
      ),
    );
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
}
