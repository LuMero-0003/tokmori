import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';
import 'theme.dart';

/// One of a few choices, for the settings page: a pill of [width] x
/// [height] split into equal segments, the choice marked by one thumb
/// that slides to it.
///
/// Every bar has the same size, so bars in a column line up. A label too
/// long for its segment is scaled down, never wrapped or cut. Each
/// segment is focusable: arrows move to the next one and choose it, Enter
/// and Space choose the focused one. Screen readers get a radio group.
class ChoiceBar<T> extends StatefulWidget {
  const ChoiceBar({
    super.key,
    required this.choices,
    required this.value,
    required this.onChanged,
  });

  /// Values and their labels, in order.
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

  /// Where the thumb starts and ends, in segments.
  late double _from = _index.toDouble();
  late double _to = _from;

  int get _index {
    final i = widget.choices.indexWhere((c) => c.$1 == widget.value);
    return i < 0 ? 0 : i;
  }

  late List<FocusNode> _nodes = _makeNodes();
  int? _focused;
  int? _hovered;
  int? _pressed;

  List<FocusNode> _makeNodes() => [
    for (var i = 0; i < widget.choices.length; i++)
      FocusNode(debugLabel: 'choice $i'),
  ];

  double get _position =>
      _from + (_to - _from) * Motion.enter.transform(_anim.value);

  @override
  void didUpdateWidget(ChoiceBar<T> old) {
    super.didUpdateWidget(old);
    if (widget.choices.length != old.choices.length) {
      for (final n in _nodes) {
        n.dispose();
      }
      _nodes = _makeNodes();
      _focused = null;
    }
    final to = _index.toDouble();
    if (to == _to) return;
    if (Motion.reduced(context)) {
      _anim.value = 1;
      _from = _to = to;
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
    for (final n in _nodes) {
      n.dispose();
    }
    super.dispose();
  }

  void _choose(int i) {
    final v = widget.choices[i].$1;
    if (v != widget.value) widget.onChanged(v);
  }

  KeyEventResult _onKey(int i, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    int? to;
    if (k == LogicalKeyboardKey.arrowRight) to = rtl ? i - 1 : i + 1;
    if (k == LogicalKeyboardKey.arrowLeft) to = rtl ? i + 1 : i - 1;
    if (to != null) {
      if (to >= 0 && to < _nodes.length) {
        _nodes[to].requestFocus();
        _choose(to);
      }
      return KeyEventResult.handled;
    }
    if (e is KeyDownEvent &&
        (k == LogicalKeyboardKey.enter ||
            k == LogicalKeyboardKey.numpadEnter ||
            k == LogicalKeyboardKey.space)) {
      _choose(i);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final n = widget.choices.length;
    final seg = ChoiceBar.width / n;
    const radius = Radius.circular(ChoiceBar.height / 2);
    const thumbRadius = Radius.circular(ChoiceBar.height / 2 - ChoiceBar.inset);
    final fade = Motion.of(context, ChoiceBar.slide);
    final selected = _index;
    return SizedBox(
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
            AnimatedBuilder(
              animation: _anim,
              builder: (context, child) => Positioned(
                left: ChoiceBar.inset + _position * seg,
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
        onTap: () => _choose(i),
        container: true,
        focusable: true,
        focused: _focused == i,
        child: Focus(
          focusNode: _nodes[i],
          includeSemantics: false,
          onFocusChange: (f) => setState(() {
            if (f) {
              _focused = i;
            } else if (_focused == i) {
              _focused = null;
            }
          }),
          onKeyEvent: (_, e) => _onKey(i, e),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = i),
            onExit: (_) => setState(() {
              if (_hovered == i) _hovered = null;
              if (_pressed == i) _pressed = null;
            }),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) => setState(() => _pressed = i),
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
                      if (_focused == i)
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
