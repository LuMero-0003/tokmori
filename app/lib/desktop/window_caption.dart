import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../shared/motion.dart';
import '../shared/theme.dart';
import 'native_shell.dart';

/// Width of the window buttons group (three 44 px buttons, 8 px margin).
const captionButtonsWidth = 3 * 44.0 + 8;
const _buttonWidth = 44.0;
const captionButtonHeight = 34.0;

/// The maximize button's area for a caption [captionHeight] tall, with the
/// buttons centred in it at the window's right edge.
ButtonArea maxButtonArea(double captionHeight) => (
  right: 8 + _buttonWidth,
  top: (captionHeight - captionButtonHeight) / 2,
  width: _buttonWidth,
  height: captionButtonHeight,
);

/// The dashboard's minimize / maximize-restore / close buttons, drawn by
/// Flutter in the app's header (the runner gives the caption to the client
/// area). Close goes to widget mode like the system close did.
class WindowCaptionButtons extends StatelessWidget {
  const WindowCaptionButtons({
    super.key,
    required this.maximized,
    required this.onMinimize,
    required this.onToggleMaximize,
    required this.onClose,
    this.maxButton,
  });

  final ValueListenable<bool> maximized;

  /// The runner's hover / press of the maximize button (it is a non-client
  /// button so that Windows 11 shows Snap Layouts over it); the mouse
  /// never reaches Flutter there.
  final ValueListenable<CaptionButtonState>? maxButton;
  final VoidCallback onMinimize;
  final VoidCallback onToggleMaximize;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: maximized,
      builder: (context, max, _) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CaptionButton(tooltip: '최소화', glyph: 0xE921, onPressed: onMinimize),
          _CaptionButton(
            tooltip: max ? '이전 크기로' : '최대화',
            glyph: max ? 0xE923 : 0xE922,
            onPressed: onToggleMaximize,
            native: maxButton,
          ),
          _CaptionButton(
            tooltip: '위젯으로 전환',
            glyph: 0xE8BB,
            onPressed: onClose,
            close: true,
          ),
          const SizedBox(width: 8),
        ],
      ),
    );
  }
}

class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.tooltip,
    required this.glyph,
    required this.onPressed,
    this.close = false,
    this.native,
  });

  final String tooltip;

  /// Hover / press reported by the runner instead of Flutter's pointer.
  final ValueListenable<CaptionButtonState>? native;

  /// Segoe Fluent Icons (Segoe MDL2 Assets on Windows 10) code point.
  final int glyph;
  final VoidCallback onPressed;
  final bool close;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hover = false;
  bool _down = false;
  bool _focused = false;

  static const _closeRed = Color(0xFFE5484D);

  Widget _build(BuildContext context, CaptionButtonState? native) {
    final palette = TokPalette.of(context);
    final hover = native == null ? _hover : native != CaptionButtonState.none;
    final down = native == null ? _down : native == CaptionButtonState.pressed;
    final lit = hover || _focused;
    final fill = widget.close
        ? (down ? _closeRed.withValues(alpha: 0.85) : _closeRed)
        : palette.text.withValues(alpha: down ? 0.14 : 0.08);
    final fg = widget.close && lit ? Colors.white : palette.text;
    return Semantics(
      button: true,
      label: widget.tooltip,
      // No Tooltip: the buttons sit above the Navigator's overlay.
      child: FocusableActionDetector(
        // Tab reaches the buttons; Enter / Space press them.
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed();
              return null;
            },
          ),
        },
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() {
            _hover = false;
            _down = false;
          }),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => setState(() => _down = true),
            onTapCancel: () => setState(() => _down = false),
            onTapUp: (_) => setState(() => _down = false),
            onTap: widget.onPressed,
            child: SizedBox(
              width: _buttonWidth,
              height: captionButtonHeight,
              child: Center(
                child: AnimatedContainer(
                  duration: Motion.of(context, Motion.fast),
                  curve: lit ? Motion.enter : Motion.exit,
                  width: 40,
                  height: 30,
                  decoration: BoxDecoration(
                    color: lit ? fill : fill.withValues(alpha: 0),
                    borderRadius: BorderRadius.circular(8),
                    border: _focused
                        ? Border.all(color: TokColors.accent, width: 1.5)
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    String.fromCharCode(widget.glyph),
                    style: TextStyle(
                      fontFamily: 'Segoe Fluent Icons',
                      fontFamilyFallback: const ['Segoe MDL2 Assets'],
                      fontSize: 10,
                      height: 1,
                      color: fg,
                      // Outside the Navigator there is no Material text
                      // style.
                      decoration: TextDecoration.none,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final native = widget.native;
    if (native == null) return _build(context, null);
    return ValueListenableBuilder<CaptionButtonState>(
      valueListenable: native,
      builder: (context, state, _) => _build(context, state),
    );
  }
}
