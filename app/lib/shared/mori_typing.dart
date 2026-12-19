import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

/// Mori's lines appear a letter (a Korean syllable) at a time, like speech:
/// a letter every [step], and never longer than [maxSteps] steps (1.2 s)
/// for the whole line, so a long usage summary is read quickly too.
abstract final class MoriTyping {
  static const step = Duration(milliseconds: 25);
  static const maxSteps = 48;

  /// Steps to type [letters] letters: one per letter, at most [maxSteps].
  static int steps(int letters) => letters.clamp(1, maxSteps);

  /// Letters shown after [done] of [total] steps for a line of [letters]
  /// letters ([from] of them shown at once). The first step already
  /// shows a letter.
  static int shown(int from, int letters, int done, int total) {
    if (done >= total || from >= letters) return letters;
    final rest = letters - from;
    return from + math.min(rest, (rest * done / total).ceil());
  }
}

/// Code unit offsets where each letter (grapheme) of [text] ends.
List<int> letterEnds(String text) {
  final ends = <int>[];
  var at = 0;
  for (final c in text.characters) {
    at += c.length;
    ends.add(at);
  }
  return ends;
}

/// Where [text] wraps by itself (not at its own line breaks) laid out
/// [maxWidth] wide: code unit offsets at which the next line starts.
List<int> softBreaks(
  String text,
  TextStyle style,
  TextScaler scaler,
  TextDirection direction,
  double maxWidth,
) {
  if (text.isEmpty || !maxWidth.isFinite) return const [];
  final p = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: direction,
    textScaler: scaler,
  )..layout(maxWidth: maxWidth);
  final breaks = <int>[];
  final lines = p.computeLineMetrics();
  for (final line in lines.skip(1)) {
    final start = p
        .getPositionForOffset(
          Offset(direction == TextDirection.ltr ? 0 : p.width, line.baseline),
        )
        .offset;
    if (start > 0 && start < text.length && text[start - 1] != '\n') {
      breaks.add(start);
    }
  }
  p.dispose();
  return breaks;
}

/// The first [count] code units of [text], with a line break wherever
/// the whole text wraps by itself ([breaks]) and the shown part goes on
/// past it: typed words stay on the line they end up on.
String typedWithBreaks(String text, int count, List<int> breaks) {
  final b = StringBuffer();
  var from = 0;
  for (final at in breaks) {
    if (at >= count) break;
    b
      ..write(text.substring(from, at))
      ..write('\n');
    from = at;
  }
  b.write(text.substring(from, count));
  return b.toString();
}

/// [text] typed up to [letters] letters, wrapped where the whole text
/// wraps at this width, so the bubble only grows: wider up to its widest
/// line, then a line taller at a time.
class TypedText extends StatelessWidget {
  const TypedText(this.text, {super.key, required this.letters, this.style});

  final String text;
  final int letters;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final s = DefaultTextStyle.of(context).style.merge(style);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final ends = letterEnds(text);
    final count = letters <= 0
        ? 0
        : letters >= ends.length
        ? text.length
        : ends[letters - 1];
    // All of it: the text itself, wrapped as it was while typing.
    if (count >= text.length) {
      return Text(text, style: s, textScaler: scaler);
    }
    return LayoutBuilder(
      builder: (context, c) => Text(
        typedWithBreaks(
          text,
          count,
          softBreaks(text, s, scaler, direction, c.maxWidth),
        ),
        style: s,
        textScaler: scaler,
        softWrap: false,
      ),
    );
  }
}
