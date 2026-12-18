import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../shared/motion.dart';
import '../shared/theme.dart';

/// Width of the window buttons group (three 44 px buttons, 8 px margin).
const captionButtonsWidth = 3 * 44.0 + 8;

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
  });

  final ValueListenable<bool> maximized;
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
  });

  final String tooltip;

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

  static const _closeRed = Color(0xFFE5484D);

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final fill = widget.close
        ? (_down ? _closeRed.withValues(alpha: 0.85) : _closeRed)
        : palette.text.withValues(alpha: _down ? 0.14 : 0.08);
    final fg = widget.close && _hover ? Colors.white : palette.text;
    return Semantics(
      button: true,
      label: widget.tooltip,
      // No Tooltip: the buttons sit above the Navigator's overlay.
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
            width: 44,
            height: 34,
            child: Center(
              child: AnimatedContainer(
                duration: Motion.of(context, Motion.fast),
                curve: _hover ? Motion.enter : Motion.exit,
                width: 40,
                height: 30,
                decoration: BoxDecoration(
                  color: _hover ? fill : fill.withValues(alpha: 0),
                  borderRadius: BorderRadius.circular(8),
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
                    // Outside the Navigator there is no Material text style.
                    decoration: TextDecoration.none,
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
