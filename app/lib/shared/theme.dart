import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

/// Fixed colours from the spec (§5.1, §6).
abstract final class TokColors {
  static const green = Color(0xFF5BB974);
  static const yellow = Color(0xFFF2C94C);
  static const red = Color(0xFFEB5757);
  static const stale = Color(0xFFB8B0A8);
  static const accent = Color(0xFFF2994A);

  static const lightBackground = Color(0xFFFFF8EC);
  static const lightCard = Color(0xFFFFFFFF);
  static const lightText = Color(0xFF4A3728);

  static const darkBackground = Color(0xFF221B16);
  static const darkCard = Color(0xFF2E2620);
  static const darkText = Color(0xFFF5E9DC);

  /// Text on accent surfaces.
  static const onAccent = Color(0xFF4A3728);
}

Color colorForLevel(UsageLevel level) => switch (level) {
  UsageLevel.low => TokColors.green,
  UsageLevel.mid => TokColors.yellow,
  UsageLevel.high => TokColors.red,
  UsageLevel.stale => TokColors.stale,
};

/// The surface of the app's menus and tooltips, the same as the native
/// widget menu (`windows/runner/popup_menu.cpp`): the card colour, a thin
/// edge, a soft shadow.
BoxDecoration menuDecoration(
  TokPalette palette, {
  required bool dark,
  double radius = 12,
}) => BoxDecoration(
  color: palette.card,
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: dark ? palette.cardOutline : palette.divider),
  boxShadow: [
    BoxShadow(
      color: Colors.black.withValues(alpha: dark ? 0.45 : 0.18),
      blurRadius: 12,
      offset: const Offset(0, 3),
    ),
  ],
);

/// Theme-dependent colours that Material's scheme does not name.
@immutable
class TokPalette extends ThemeExtension<TokPalette> {
  final Color background;
  final Color card;
  final Color text;
  final Color mutedText;
  final Color track;
  final Color divider;
  final Color shadow;

  /// Card edge (dark theme only; transparent in light).
  final Color cardOutline;

  /// Links, control icons and the keyboard focus ring.
  final Color link;

  const TokPalette({
    required this.background,
    required this.card,
    required this.text,
    required this.mutedText,
    required this.track,
    required this.divider,
    required this.shadow,
    required this.cardOutline,
    required this.link,
  });

  static const light = TokPalette(
    background: TokColors.lightBackground,
    card: TokColors.lightCard,
    text: TokColors.lightText,
    // Opaque, ≥ 4.5:1 on background and card (motion spec §7 P0).
    mutedText: Color(0xFF776353),
    track: Color(0xFFF2ECE5),
    divider: Color(0xFFEADFD3),
    shadow: Color(0x1A8C5A2B),
    cardOutline: Color(0x00493B31),
    link: Color(0xFF98500F),
  );

  static const dark = TokPalette(
    background: TokColors.darkBackground,
    card: TokColors.darkCard,
    text: TokColors.darkText,
    mutedText: Color(0xFFCDBBAA),
    track: Color(0xFF57483E),
    divider: Color(0xFF59493E),
    shadow: Color(0x40000000),
    cardOutline: Color(0xFF493B31),
    link: Color(0xFFFFBC76),
  );

  static TokPalette of(BuildContext context) =>
      Theme.of(context).extension<TokPalette>() ?? light;

  @override
  TokPalette copyWith({
    Color? background,
    Color? card,
    Color? text,
    Color? mutedText,
    Color? track,
    Color? divider,
    Color? shadow,
    Color? cardOutline,
    Color? link,
  }) => TokPalette(
    background: background ?? this.background,
    card: card ?? this.card,
    text: text ?? this.text,
    mutedText: mutedText ?? this.mutedText,
    track: track ?? this.track,
    divider: divider ?? this.divider,
    shadow: shadow ?? this.shadow,
    cardOutline: cardOutline ?? this.cardOutline,
    link: link ?? this.link,
  );

  @override
  TokPalette lerp(TokPalette? other, double t) {
    if (other == null) return this;
    return TokPalette(
      background: Color.lerp(background, other.background, t)!,
      card: Color.lerp(card, other.card, t)!,
      text: Color.lerp(text, other.text, t)!,
      mutedText: Color.lerp(mutedText, other.mutedText, t)!,
      track: Color.lerp(track, other.track, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
      cardOutline: Color.lerp(cardOutline, other.cardOutline, t)!,
      link: Color.lerp(link, other.link, t)!,
    );
  }
}

/// Korean glyphs fall back to Malgun Gothic on Windows.
const _fontFallback = ['Segoe UI', 'Malgun Gothic'];

ThemeData tokTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final palette = dark ? TokPalette.dark : TokPalette.light;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: TokColors.accent,
        brightness: brightness,
      ).copyWith(
        primary: TokColors.accent,
        surface: palette.card,
        onSurface: palette.text,
      );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: palette.background,
    canvasColor: palette.background,
    dividerColor: palette.divider,
    extensions: [palette],
  );
  // Pointer and keyboard feedback (motion spec §5): accent 8 % on hover,
  // 16 % pressed, an inner 2 px focus line, no ripples.
  final overlay = WidgetStateProperty.resolveWith<Color?>((states) {
    if (states.contains(WidgetState.disabled)) return null;
    if (states.contains(WidgetState.pressed)) {
      return TokColors.accent.withValues(alpha: 0.16);
    }
    if (states.contains(WidgetState.hovered)) {
      return TokColors.accent.withValues(alpha: 0.08);
    }
    return null;
  });
  final focusSide = WidgetStateProperty.resolveWith<BorderSide?>(
    (states) => states.contains(WidgetState.focused)
        ? BorderSide(color: palette.link, width: 2)
        : null,
  );
  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: palette.text,
      displayColor: palette.text,
      fontFamilyFallback: _fontFallback,
    ),
    iconTheme: IconThemeData(color: palette.text),
    splashFactory: NoSplash.splashFactory,
    hoverColor: TokColors.accent.withValues(alpha: 0.08),
    highlightColor: TokColors.accent.withValues(alpha: 0.16),
    focusColor: Colors.transparent,
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        overlayColor: overlay,
        side: focusSide,
        minimumSize: const WidgetStatePropertyAll(Size(40, 40)),
        iconSize: const WidgetStatePropertyAll(24),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(12)),
          ),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        overlayColor: overlay,
        side: focusSide,
        foregroundColor: WidgetStatePropertyAll(
          dark ? palette.link : TokColors.onAccent,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        overlayColor: overlay,
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? null : palette.link,
        ),
        side: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.focused)
              ? BorderSide(color: palette.link, width: 2)
              : BorderSide(color: palette.divider),
        ),
      ),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        overlayColor: overlay,
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? TokColors.accent.withValues(alpha: 0.20)
              : null,
        ),
        foregroundColor: WidgetStatePropertyAll(palette.text),
        side: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.focused)
              ? BorderSide(color: palette.link, width: 2)
              : BorderSide(color: palette.divider),
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      selectedColor: TokColors.accent.withValues(alpha: 0.20),
      checkmarkColor: palette.text,
      side: BorderSide(color: palette.divider),
      labelStyle: TextStyle(color: palette.text),
    ),
    switchTheme: SwitchThemeData(
      overlayColor: overlay,
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? TokColors.onAccent : null,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) =>
            s.contains(WidgetState.selected) ? TokColors.accent : palette.track,
      ),
    ),
    // Drawn like the app's menus (the widget menu, a card's menu): the
    // card colour, a thin edge and a soft shadow, rounded.
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 500),
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      margin: const EdgeInsets.all(8),
      textStyle: TextStyle(
        fontSize: 12.5,
        height: 18 / 12.5,
        fontWeight: FontWeight.w600,
        color: palette.text,
      ),
      decoration: menuDecoration(palette, dark: dark, radius: 10),
    ),
  );
}
