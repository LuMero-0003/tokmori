import 'package:tokmori_core/tokmori_core.dart';

/// Asset paths of Mori's 256x256 pixel-art sprites.
abstract final class MoriSprites {
  static const frames = 4;

  static String walk(MoriStage s, int frame) =>
      'assets/mori/${s.name}_walk_${frame % frames}.png';

  static String idle(MoriStage s) => 'assets/mori/${s.name}_idle.png';
}
