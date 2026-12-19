import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/mori_typing.dart';

void main() {
  test('one letter a step, never more than 48 steps', () {
    expect(MoriTyping.steps(1), 1);
    expect(MoriTyping.steps(20), 20);
    expect(MoriTyping.steps(48), 48);
    expect(MoriTyping.steps(130), 48);
    expect(
      MoriTyping.step * MoriTyping.maxSteps,
      const Duration(milliseconds: 1200),
    );
  });

  test('letters shown grow by one a step for short lines, evenly for long '
      'ones, and the first step shows a letter', () {
    expect(
      [for (var d = 1; d <= 5; d++) MoriTyping.shown(0, 5, d, 5)],
      [1, 2, 3, 4, 5],
    );
    var last = 0;
    for (var d = 1; d <= 48; d++) {
      final n = MoriTyping.shown(0, 130, d, 48);
      expect(n, greaterThanOrEqualTo(last));
      expect(n - last, lessThanOrEqualTo(3));
      last = n;
    }
    expect(last, 130);
    // Already said: shown at once, only the rest is typed.
    expect(MoriTyping.shown(10, 14, 1, 4), 11);
    expect(MoriTyping.shown(10, 14, 4, 4), 14);
  });

  test('letters: a Korean syllable is one', () {
    expect(letterEnds('볼 빵빵'), [1, 2, 3, 4]);
  });

  test('letters are whole graphemes, never part of one', () {
    // Hangul written as jamo (ᄇ ᅩ ᆯ = 볼): one letter of three units.
    expect(letterEnds('\u1107\u1169\u11AF \u1107'), [3, 4, 5]);
    // A letter with a combining accent.
    expect(letterEnds('e\u0301a'), [2, 3]);
    // A character outside the BMP (a surrogate pair).
    expect(letterEnds('a\u{1F439}b'), [1, 3, 4]);
    // A flag (two regional indicators, four units).
    expect(letterEnds('\u{1F1F0}\u{1F1F7}!'), [4, 5]);
    // A ZWJ sequence (family: man, ZWJ, woman, ZWJ, girl).
    expect(letterEnds('\u{1F468}\u200D\u{1F469}\u200D\u{1F467}.'), [8, 9]);
  });

  test('typed text breaks where the whole text wraps', () {
    expect(typedWithBreaks('abc def ghi', 5, [4, 8]), 'abc \nd');
    expect(typedWithBreaks('abc def ghi', 4, [4, 8]), 'abc ');
    expect(typedWithBreaks('abc def ghi', 11, [4, 8]), 'abc \ndef \nghi');
  });

  testWidgets('soft breaks match the wrapping of the whole text, and every '
      'hard line break is not one', (t) async {
    const text = '해바라기씨 하나만 더 있으면 좋겠어요 정말로요';
    const style = TextStyle(fontSize: 13);
    late List<int> breaks;
    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (context) {
            breaks = softBreaks(
              text,
              style,
              TextScaler.noScaling,
              TextDirection.ltr,
              90,
            );
            return const SizedBox();
          },
        ),
      ),
    );
    expect(breaks, isNotEmpty);
    // The same lines as the whole text: each piece between breaks is one
    // line of it (Korean may break between syllables; that is the
    // engine's choice, kept as it is).
    final whole = TextPainter(
      text: const TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 90);
    expect(breaks.length, whole.computeLineMetrics().length - 1);
    for (final b in breaks) {
      final pos = whole.getOffsetForCaret(TextPosition(offset: b), Rect.zero);
      expect(pos.dx, 0, reason: 'break at $b starts a line');
    }
    whole.dispose();
    // A hard line break is not a soft one.
    final hard = softBreaks(
      '짧은 줄\n다음 줄',
      style,
      TextScaler.noScaling,
      TextDirection.ltr,
      500,
    );
    expect(hard, isEmpty);
  });

  testWidgets('the typed bubble text only grows: wider, then taller', (
    t,
  ) async {
    const text = '해바라기씨 하나만 더 있으면 좋겠어요 정말로요';
    final n = letterEnds(text).length;
    Size? last;
    var wrapped = false;
    for (var k = 1; k <= n; k++) {
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Align(
            alignment: Alignment.topLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 120),
              child: TypedText(
                text,
                letters: k,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ),
        ),
      );
      final s = t.getSize(find.byType(TypedText));
      if (last != null) {
        expect(s.width, greaterThanOrEqualTo(last.width), reason: 'k=$k');
        expect(s.height, greaterThanOrEqualTo(last.height), reason: 'k=$k');
        if (s.height > last.height) wrapped = true;
      }
      last = s;
    }
    expect(wrapped, isTrue);
    expect(last!.width, lessThanOrEqualTo(120));
    // Fully typed: the same lines as the whole text laid out at that width.
    final whole = TextPainter(
      text: const TextSpan(text: text, style: TextStyle(fontSize: 13)),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 120);
    expect(last.height, closeTo(whole.height, 0.01));
    whole.dispose();
  });
}
