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
}

Color colorForLevel(UsageLevel level) => switch (level) {
  UsageLevel.low => TokColors.green,
  UsageLevel.mid => TokColors.yellow,
  UsageLevel.high => TokColors.red,
  UsageLevel.stale => TokColors.stale,
};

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

  const TokPalette({
    required this.background,
    required this.card,
    required this.text,
    required this.mutedText,
    required this.track,
    required this.divider,
    required this.shadow,
  });

  static const light = TokPalette(
    background: TokColors.lightBackground,
    card: TokColors.lightCard,
    text: TokColors.lightText,
    mutedText: Color(0xFF8C7A6B),
    track: Color(0x264A3728), // text at 15 %
    divider: Color(0x1A4A3728),
    shadow: Color(0x1A8C5A2B),
  );

  static const dark = TokPalette(
    background: TokColors.darkBackground,
    card: TokColors.darkCard,
    text: TokColors.darkText,
    mutedText: Color(0xFFB3A393),
    track: Color(0x26F5E9DC),
    divider: Color(0x1FF5E9DC),
    shadow: Color(0x40000000),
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
  }) => TokPalette(
    background: background ?? this.background,
    card: card ?? this.card,
    text: text ?? this.text,
    mutedText: mutedText ?? this.mutedText,
    track: track ?? this.track,
    divider: divider ?? this.divider,
    shadow: shadow ?? this.shadow,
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
  return base.copyWith(
    textTheme: base.textTheme.apply(
      bodyColor: palette.text,
      displayColor: palette.text,
      fontFamilyFallback: _fontFallback,
    ),
    iconTheme: IconThemeData(color: palette.text),
  );
}
