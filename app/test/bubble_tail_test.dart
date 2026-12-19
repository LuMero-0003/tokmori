import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/bubble_tail.dart';

void main() {
  const r = 12.0, hw = 5.0;
  const bubble = Rect.fromLTWH(100, 50, 200, 60);

  test('the tail is on the side facing Mori, at the nearest point', () {
    // Mori below: bottom side, right under the head.
    expect(
      bubbleTail(bubble, const Offset(180, 140), radius: r, halfWidth: hw),
      (side: AxisDirection.down, at: 80.0, halfWidth: hw),
    );
    // Above, left, right.
    expect(
      bubbleTail(bubble, const Offset(150, 10), radius: r, halfWidth: hw),
      (side: AxisDirection.up, at: 50.0, halfWidth: hw),
    );
    expect(bubbleTail(bubble, const Offset(60, 75), radius: r, halfWidth: hw), (
      side: AxisDirection.left,
      at: 25.0,
      halfWidth: hw,
    ));
    expect(
      bubbleTail(bubble, const Offset(340, 70), radius: r, halfWidth: hw),
      (side: AxisDirection.right, at: 20.0, halfWidth: hw),
    );
  });

  test('a target off a corner: the side the line from the centre leaves '
      'through, or the placement\'s axis', () {
    // A short one-line bubble beside Mori, its head above the bubble's top
    // but far to the left: the left side, not the top.
    const short = Rect.fromLTWH(100, 50, 150, 30);
    expect(
      bubbleTail(short, const Offset(40, 40), radius: r, halfWidth: hw)!.side,
      AxisDirection.left,
    );
    expect(
      bubbleTail(
        short,
        const Offset(140, 20),
        radius: r,
        halfWidth: hw,
        axis: Axis.horizontal,
      )!.side,
      AxisDirection.left,
      reason: 'beside: left or right only',
    );
    expect(
      bubbleTail(
        bubble,
        const Offset(900, 140),
        radius: r,
        halfWidth: hw,
        axis: Axis.vertical,
      )!.side,
      AxisDirection.down,
      reason: 'above Mori: top or bottom only',
    );
  });

  test('clamped at a window edge: the tail stays off the corners and on '
      'the side toward Mori', () {
    // Mori far left of a bubble pushed against the window's left edge.
    final t = bubbleTail(
      bubble,
      const Offset(20, 140),
      radius: r,
      halfWidth: hw,
      axis: Axis.vertical,
    )!;
    expect(t.side, AxisDirection.down);
    expect(t.at, r + hw);
    final u = bubbleTail(
      bubble,
      const Offset(900, 140),
      radius: r,
      halfWidth: hw,
      axis: Axis.vertical,
    )!;
    expect(u.at, 200 - r - hw);
  });

  test('small bubbles: the corners shrink with the size, the base narrows, '
      'no tail when there is no room', () {
    BubbleTail? on(double w, double h) => bubbleTail(
      Rect.fromLTWH(0, 0, w, h),
      Offset(w / 2, 80),
      radius: r,
      halfWidth: hw,
    );
    expect(on(30, 20), (side: AxisDirection.down, at: 15.0, halfWidth: 5.0));
    expect(on(20, 14), (side: AxisDirection.down, at: 10.0, halfWidth: 3.0));
    expect(on(8, 6), isNull);
    expect(on(0, 0), isNull);
  });

  test('one outline: the tail joins the body, its tip toward Mori', () {
    const size = Size(200, 60);
    final path = bubblePath(
      size,
      (side: AxisDirection.down, at: 80.0, halfWidth: hw),
      radius: r,
      length: 6,
      target: const Offset(80, 90),
    );
    final b = path.getBounds();
    expect(b.bottom, closeTo(66, 0.01), reason: 'the tip sticks out 6');
    expect(b.top, 0);
    // The tip is filled, the body is filled, and the join between them.
    expect(path.contains(const Offset(80, 64)), isTrue);
    expect(path.contains(const Offset(80, 59.5)), isTrue);
    expect(path.contains(const Offset(80, 30)), isTrue);
    // Beside the tail, below the body: empty.
    expect(path.contains(const Offset(60, 63)), isFalse);
    // A single contour.
    expect(path.computeMetrics().length, 1);
    // No tail: the body alone.
    expect(
      bubblePath(
        size,
        null,
        radius: r,
        length: 6,
        target: Offset.zero,
      ).getBounds(),
      Offset.zero & size,
    );
  });

  testWidgets('the painted tail follows Mori', (t) async {
    Future<RenderTailedBubble> at(Offset target) async {
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Stack(
            children: [
              Positioned(
                left: 100,
                top: 50,
                child: TailedBubble(
                  target: target,
                  color: const Color(0xFFFFFFFF),
                  borderColor: const Color(0xFF000000),
                  shadowColor: const Color(0x33000000),
                  child: const SizedBox(width: 200, height: 60),
                ),
              ),
            ],
          ),
        ),
      );
      return t.renderObject<RenderTailedBubble>(find.byType(TailedBubble));
    }

    expect((await at(const Offset(180, 140))).lastTail, (
      side: AxisDirection.down,
      at: 80.0,
      halfWidth: 5.0,
    ));
    expect((await at(const Offset(260, 140))).lastTail, (
      side: AxisDirection.down,
      at: 160.0,
      halfWidth: 5.0,
    ));
    expect((await at(const Offset(60, 75))).lastTail, (
      side: AxisDirection.left,
      at: 25.0,
      halfWidth: 5.0,
    ));
    // Pushed against an edge, Mori far off: the tail stops at the corner.
    expect((await at(const Offset(20, 140))).lastTail, (
      side: AxisDirection.down,
      at: 17.0,
      halfWidth: 5.0,
    ));
  });
}
