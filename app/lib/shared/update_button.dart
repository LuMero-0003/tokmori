import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'motion.dart';
import 'theme.dart';

/// What the settings page says about a check that failed (A14): never
/// "up to date", never the address or the answer.
String releaseCheckMessage(ReleaseCheckException e) => switch (e.kind) {
  ReleaseCheckFailure.network => '인터넷에 연결할 수 없어 확인하지 못했어요',
  ReleaseCheckFailure.timeout => '응답이 늦어 확인하지 못했어요',
  ReleaseCheckFailure.rateLimited => '확인 요청이 잠시 제한돼 확인하지 못했어요',
  ReleaseCheckFailure.server => '업데이트 서버에 문제가 있어 확인하지 못했어요',
  ReleaseCheckFailure.badResponse => '응답을 읽지 못해 확인하지 못했어요',
  ReleaseCheckFailure.incomplete => '새 버전 파일이 아직 준비되지 않아 확인하지 못했어요',
};

/// What the settings page's one update button does.
enum UpdateButtonKind { check, checking, preparing, install, installing }

String updateButtonLabel(UpdateButtonKind k) => switch (k) {
  UpdateButtonKind.check => '업데이트 확인',
  UpdateButtonKind.checking => '확인 중',
  UpdateButtonKind.preparing => '준비 중',
  UpdateButtonKind.install => '업데이트 하기',
  UpdateButtonKind.installing => '설치 중',
};

/// "3시간 전" for the last successful check.
String checkedAgo(DateTime at, DateTime now) {
  final ago = now.difference(at);
  if (ago < const Duration(minutes: 1)) return '방금';
  if (ago < const Duration(hours: 1)) return '${ago.inMinutes}분 전';
  if (ago < const Duration(days: 1)) return '${ago.inHours}시간 전';
  return '${ago.inDays}일 전';
}

/// The line under the version: [text] to show, [key] that changes only
/// when the meaning does (the line fades then, not on every percent or
/// minute), and whether it reports a [problem].
typedef UpdateStatusLine = ({String text, String key, bool problem});

/// The update button of the settings: its label cross-fades and its width
/// eases to the new one; nothing moves while it rests.
class UpdateButton extends StatefulWidget {
  const UpdateButton({
    super.key,
    required this.kind,
    required this.progress,
    required this.onPressed,
    this.label,
  });

  final UpdateButtonKind kind;
  final double? progress;
  final VoidCallback? onPressed;

  /// Instead of [updateButtonLabel]; may change without a cross-fade.
  final String? label;

  /// The same feel as ChoiceBar's thumb.
  static const morph = Duration(milliseconds: 190);
  static const pulse = Duration(milliseconds: 420);

  @override
  State<UpdateButton> createState() => _UpdateButtonState();
}

class _UpdateButtonState extends State<UpdateButton>
    with SingleTickerProviderStateMixin {
  // Runs once when the button becomes "업데이트 하기"; idle otherwise.
  late final _pulse = AnimationController(
    vsync: this,
    duration: UpdateButton.pulse,
  );

  @override
  void didUpdateWidget(UpdateButton old) {
    super.didUpdateWidget(old);
    if (widget.kind == UpdateButtonKind.install &&
        old.kind != UpdateButtonKind.install &&
        !Motion.reduced(context)) {
      _pulse.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = TokPalette.of(context);
    final kind = widget.kind;
    final install = kind == UpdateButtonKind.install;
    final busy =
        kind == UpdateButtonKind.checking ||
        kind == UpdateButtonKind.preparing ||
        kind == UpdateButtonKind.installing;
    final reduced = Motion.reduced(context);
    final morph = Motion.of(context, UpdateButton.morph);
    final fg = install ? TokColors.onAccent : null;
    // Reduced motion: a still hourglass, like the dashboard banner.
    final Widget lead = busy && reduced
        ? const Icon(Icons.hourglass_empty_rounded, size: 16)
        : busy
        ? SizedBox.square(
            dimension: 14,
            child: RepaintBoundary(
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: palette.mutedText,
              ),
            ),
          )
        : Icon(
            install ? Icons.system_update_alt_rounded : Icons.refresh_rounded,
            size: 16,
          );
    final label = Row(
      key: ValueKey(kind),
      mainAxisSize: MainAxisSize.min,
      children: [
        lead,
        const SizedBox(width: 6),
        Text(widget.label ?? updateButtonLabel(kind)),
      ],
    );
    final progress = widget.progress;
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: install ? TokColors.accent : Colors.transparent),
      duration: morph,
      curve: Motion.enter,
      builder: (context, fill, child) => AnimatedBuilder(
        key: const ValueKey('update-pulse'),
        animation: _pulse,
        builder: (context, child) => Transform.scale(
          // One gentle swell and back.
          scale: 1 + 0.05 * math.sin(math.pi * _pulse.value),
          child: child,
        ),
        child: Stack(
          children: [
            OutlinedButton(
              key: const ValueKey('update-button'),
              onPressed: widget.onPressed,
              style: OutlinedButton.styleFrom(
                backgroundColor: fill,
                foregroundColor: fg,
                disabledForegroundColor: palette.mutedText,
                side: install
                    ? BorderSide(color: fill ?? TokColors.accent)
                    : null,
              ),
              child: reduced
                  // States switch directly (AnimatedSize cannot run at
                  // zero duration).
                  ? label
                  : AnimatedSize(
                      duration: morph,
                      curve: Motion.enter,
                      child: AnimatedSwitcher(
                        duration: morph,
                        switchInCurve: Motion.enter,
                        switchOutCurve: Motion.blend,
                        // The new label alone sets the size, so the width
                        // eases while the labels cross-fade; the old one
                        // is clipped by AnimatedSize.
                        layoutBuilder: (current, previous) => Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.center,
                          children: [
                            // Fading out: not read out, not clickable.
                            for (final p in previous)
                              Positioned.fill(
                                child: ExcludeSemantics(
                                  child: OverflowBox(
                                    maxWidth: double.infinity,
                                    child: p,
                                  ),
                                ),
                              ),
                            ?current,
                          ],
                        ),
                        child: label,
                      ),
                    ),
            ),
            if (progress != null)
              Positioned(
                left: 10,
                right: 10,
                bottom: 4,
                height: 2,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(1),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(end: progress),
                    duration: morph,
                    curve: Motion.enter,
                    builder: (context, v, _) => LinearProgressIndicator(
                      value: v,
                      semanticsLabel: '내려받기',
                      semanticsValue: '${(progress * 100).round()}%',
                      minHeight: 2,
                      color: TokColors.accent,
                      backgroundColor: palette.track,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
