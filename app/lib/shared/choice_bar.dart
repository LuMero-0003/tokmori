import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'theme.dart';

/// One of a few choices, for the settings page: a pill of [width] x
/// [height] split into equal segments, the choice marked by one thumb
/// that slides to it.
///
/// Every bar has the same size, so bars in a column line up. A label too
/// long for its segment is scaled down, never wrapped or cut.
///
/// Keyboard as a radio group: one Tab stop, landing on the chosen option;
/// the arrows move and choose (wrapping at the ends), Enter and Space
/// choose the focused option. A click moves focus there too, without the
/// ring. Screen readers get a radio group of options.
///
/// [choices] must not be empty and each value must appear once. A
/// [value] that is none of them shows no thumb and nothing chosen.
class ChoiceBar<T> extends StatefulWidget {
  const ChoiceBar({
    super.key,
    required this.choices,
    required this.value,
    required this.onChanged,
  });

  /// Values and their labels, in reading order.
  final List<(T, String)> choices;
  final T value;

  /// Called with a choice other than [value].
  final ValueChanged<T> onChanged;

  /// Fits "바탕화면에 붙이기" in half (with 12 px either side), and the
  /// row label beside it in the narrowest dashboard (640 px).
  static const width = 288.0;
  static const height = 36.0;

  /// The thumb's gap to the frame.
  static const inset = 3.0;
  static const slide = Duration(milliseconds: 190);

  @override
  State<ChoiceBar<T>> createState() => _ChoiceBarState<T>();
}

class _ChoiceBarState<T> extends State<ChoiceBar<T>>
    with SingleTickerProviderStateMixin {
  late final _anim = AnimationController(
    vsync: this,
    duration: ChoiceBar.slide,
  );
  final _node = FocusNode(debugLabel: 'ChoiceBar');

  /// Where the thumb starts and ends, in segments; no end: no thumb (the
  /// value is not one of the choices).
  double? _from;
  double? _to;

  /// The option keyboard focus is on, while the bar has it.
  int _cursor = 0;
  bool _focused = false;

  /// The focus ring shows when focus came from the keyboard; a click
  /// moves focus silently.
  bool _ring = false;

  /// Focus asked for on one option (a click or a screen reader), not by
  /// Tab: where it lands, and whether to show the ring.
  ({int index, bool click})? _asked;
  int? _hovered;
  int? _pressed;

  /// The chosen option, or -1.
  int get _index => widget.choices.indexWhere((c) => c.$1 == widget.value);

  bool get _valid {
    final c = widget.choices;
    return c.isNotEmpty && {for (final x in c) x.$1}.length == c.length;
  }

  double? get _position {
    final to = _to;
    if (to == null) return null;
    final from = _from ?? to;
    return from + (to - from) * Motion.enter.transform(_anim.value);
  }

  void _snap() {
    _anim.stop();
    final i = _index;
    _from = _to = i < 0 ? null : i.toDouble();
  }

  @override
  void initState() {
    super.initState();
    assert(_valid, 'ChoiceBar: options needed, each value once');
    _snap();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Less motion asked for during a slide: it lands now.
    if (_anim.isAnimating && Motion.reduced(context)) _snap();
  }

  @override
  void didUpdateWidget(ChoiceBar<T> old) {
    super.didUpdateWidget(old);
    assert(_valid, 'ChoiceBar: options needed, each value once');
    final n = widget.choices.length;
    if (n != old.choices.length) {
      _cursor = _cursor.clamp(0, n == 0 ? 0 : n - 1);
      _snap();
      return;
    }
    final i = _index;
    final to = i < 0 ? null : i.toDouble();
    if (to == _to) return;
    if (to == null || _to == null || Motion.reduced(context)) {
      _snap();
      return;
    }
    // From wherever the thumb is now, also in the middle of a slide.
    _from = _position;
    _to = to;
    _anim.forward(from: 0);
  }

  @override
  void dispose() {
    _anim.dispose();
    _node.dispose();
    super.dispose();
  }

  void _choose(int i) {
    final v = widget.choices[i].$1;
    if (v != widget.value) widget.onChanged(v);
  }

  void _onFocus(bool f) {
    setState(() {
      _focused = f;
      final asked = _asked;
      _asked = null;
      if (!f) return;
      if (asked != null) {
        _cursor = asked.index;
        _ring = !asked.click;
      } else {
        // By Tab: on the chosen option.
        final i = _index;
        _cursor = i < 0 ? 0 : i;
        _ring = true;
      }
    });
  }

  /// Focus to option [i]: from a click (no ring) or a screen reader.
  void _focusOn(int i, {required bool click}) {
    if (_node.hasFocus) {
      setState(() {
        _cursor = i;
        _ring = !click;
      });
      return;
    }
    _asked = (index: i, click: click);
    _node.requestFocus();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final n = widget.choices.length;
    final k = e.logicalKey;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    int? step;
    if (k == LogicalKeyboardKey.arrowRight) step = rtl ? -1 : 1;
    if (k == LogicalKeyboardKey.arrowLeft) step = rtl ? 1 : -1;
    if (k == LogicalKeyboardKey.arrowDown) step = 1;
    if (k == LogicalKeyboardKey.arrowUp) step = -1;
    if (step != null) {
      final to = (_cursor + step) % n;
      setState(() {
        _cursor = to;
        _ring = true;
      });
      _choose(to);
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent &&
        (k == LogicalKeyboardKey.enter ||
            k == LogicalKeyboardKey.numpadEnter ||
            k == LogicalKeyboardKey.space)) {
      setState(() => _ring = true);
      _choose(_cursor);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    if (!_valid) {
      // Release builds: an empty or ambiguous list draws nothing.
      return const SizedBox(width: ChoiceBar.width, height: ChoiceBar.height);
    }
    final palette = TokPalette.of(context);
    final n = widget.choices.length;
    final seg = ChoiceBar.width / n;
    const radius = Radius.circular(ChoiceBar.height / 2);
    const thumbRadius = Radius.circular(ChoiceBar.height / 2 - ChoiceBar.inset);
    final fade = Motion.of(context, ChoiceBar.slide);
    final selected = _index;
    return Semantics(
      role: SemanticsRole.radioGroup,
      container: true,
      explicitChildNodes: true,
      child: Focus(
        focusNode: _node,
        includeSemantics: false,
        onFocusChange: _onFocus,
        onKeyEvent: _onKey,
        child: SizedBox(
          width: ChoiceBar.width,
          height: ChoiceBar.height,
          child: DecoratedBox(
            key: const ValueKey('choice-frame'),
            decoration: BoxDecoration(
              borderRadius: const BorderRadius.all(radius),
              border: Border.all(color: palette.divider),
            ),
            child: Stack(
              children: [
                // The thumb: only this rebuilds while it slides.
                if (_to != null)
                  AnimatedBuilder(
                    animation: _anim,
                    builder: (context, child) => PositionedDirectional(
                      start: ChoiceBar.inset + _position! * seg,
                      top: ChoiceBar.inset,
                      width: seg - 2 * ChoiceBar.inset,
                      height: ChoiceBar.height - 2 * ChoiceBar.inset,
                      child: child!,
                    ),
                    child: KeyedSubtree(
                      key: const ValueKey('choice-thumb'),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: TokColors.accent.withValues(alpha: 0.20),
                          borderRadius: const BorderRadius.all(thumbRadius),
                        ),
                      ),
                    ),
                  ),
                Row(
                  children: [
                    for (var i = 0; i < n; i++)
                      _segment(context, palette, i, i == selected, seg, fade),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _segment(
    BuildContext context,
    TokPalette palette,
    int i,
    bool selected,
    double width,
    Duration fade,
  ) {
    final label = widget.choices[i].$2;
    // Hover and press tint the segment under the thumb's shape.
    final tint = _pressed == i
        ? TokColors.accent.withValues(alpha: 0.16)
        : _hovered == i
        ? TokColors.accent.withValues(alpha: 0.08)
        : TokColors.accent.withValues(alpha: 0);
    const thumbRadius = BorderRadius.all(
      Radius.circular(ChoiceBar.height / 2 - ChoiceBar.inset),
    );
    return SizedBox(
      key: ValueKey('choice-seg-$i'),
      width: width,
      height: ChoiceBar.height,
      child: Semantics(
        inMutuallyExclusiveGroup: true,
        checked: selected,
        label: label,
        container: true,
        excludeSemantics: true,
        focusable: true,
        focused: _focused && _cursor == i,
        onTap: () {
          _focusOn(i, click: true);
          _choose(i);
        },
        onFocus: () => _focusOn(i, click: false),
        child: Builder(
          // The text style below reads the page's DefaultTextStyle.
          builder: (context) => MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = i),
            onExit: (_) => setState(() {
              if (_hovered == i) _hovered = null;
              if (_pressed == i) _pressed = null;
            }),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) {
                setState(() => _pressed = i);
                // Keyboard focus follows the click (no ring).
                _focusOn(i, click: true);
              },
              onTapCancel: () => setState(() => _pressed = null),
              onTap: () {
                setState(() => _pressed = null);
                _choose(i);
              },
              child: Padding(
                padding: const EdgeInsets.all(ChoiceBar.inset),
                child: AnimatedContainer(
                  duration: Motion.of(context, Motion.fast),
                  decoration: BoxDecoration(
                    color: tint,
                    borderRadius: thumbRadius,
                  ),
                  foregroundDecoration: null,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 9),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: AnimatedDefaultTextStyle(
                              duration: fade,
                              curve: Motion.enter,
                              // The page's font (and its fallbacks), not
                              // a bare style.
                              style: DefaultTextStyle.of(context).style.merge(
                                TextStyle(
                                  fontSize: 14,
                                  height: 20 / 14,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: selected
                                      ? palette.text
                                      : palette.mutedText,
                                ),
                              ),
                              child: Text(label, maxLines: 1, softWrap: false),
                            ),
                          ),
                        ),
                      ),
                      if (_focused && _ring && _cursor == i)
                        DecoratedBox(
                          key: const ValueKey('choice-focus'),
                          decoration: BoxDecoration(
                            borderRadius: thumbRadius,
                            border: Border.all(color: palette.link, width: 2),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
