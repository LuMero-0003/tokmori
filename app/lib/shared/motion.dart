import 'package:material_ui/material_ui.dart';

/// Motion tokens and playback policy (motion spec §1).
abstract final class Motion {
  static const tap = Duration(milliseconds: 80);
  static const fast = Duration(milliseconds: 120);
  static const base = Duration(milliseconds: 180);
  static const change = Duration(milliseconds: 240);
  static const fill = Duration(milliseconds: 320);

  /// Stagger unit: one card apart, the inner ring two units after its outer.
  static const step = Duration(milliseconds: 24);

  /// Refresh icon: one turn per [spin], shown at least [minSpin].
  static const spin = Duration(milliseconds: 800);
  static const minSpin = Duration(milliseconds: 400);

  static const Curve enter = Curves.easeOutCubic;
  static const Curve exit = Curves.easeInCubic;
  static const Curve blend = Curves.easeInOut;
  static const Curve linear = Curves.linear;

  /// True when the user asked for less motion (Windows "animation effects"
  /// off, reaching Flutter through [MediaQueryData.disableAnimations]).
  static bool reduced(BuildContext context) =>
      MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  /// [d], or zero under reduced motion (the `snap` token).
  static Duration of(BuildContext context, Duration d) =>
      reduced(context) ? Duration.zero : d;
}
