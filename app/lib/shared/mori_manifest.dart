import 'dart:convert';

import 'package:tokmori_core/tokmori_core.dart';

/// Clip names in `assets/mori/manifest.json`.
abstract final class MoriClips {
  static const walk = 'walk';
  static const idle = 'idle';
  static const blink = 'blink';
  static const fidget = 'fidget';
  static const lookupIn = 'lookup_in';
  static const lookupHold = 'lookup_hold';
  static const lookupOut = 'lookup_out';
  static const sleep = 'sleep';
  static const sleepTwitch = 'sleep_twitch';

  static const awake = [
    walk,
    idle,
    blink,
    fidget,
    lookupIn,
    lookupHold,
    lookupOut,
  ];
  static const asleep = [sleep, sleepTwitch];
}

/// One sprite frame: a file next to the manifest, shown for [ms].
class MoriFrame {
  const MoriFrame(this.file, this.ms);
  final String file;
  final int ms;
}

class MoriClip {
  const MoriClip(this.frames, {required this.loop});
  final List<MoriFrame> frames;
  final bool loop;

  int get totalMs => frames.fold(0, (a, f) => a + f.ms);
}

/// The sprite set: per stage, clip name to frames. Pure Dart so the state
/// machine and its tests need no Flutter.
class MoriManifest {
  MoriManifest(this.frameSize, this._clips);

  /// Native sprite size in art pixels (the PNGs are this times the scale).
  final int frameSize;
  final Map<MoriStage, Map<String, MoriClip>> _clips;

  MoriClip clip(MoriStage stage, String name) => _clips[stage]![name]!;

  /// Every frame file of [stage].
  Iterable<String> files(MoriStage stage) =>
      _clips[stage]!.values.expand((c) => c.frames.map((f) => f.file));

  Iterable<String> get allFiles => MoriStage.values.expand(files).toSet();

  /// Throws [FormatException] when a stage or clip is missing or a frame
  /// has no positive duration.
  static MoriManifest parse(String source) {
    final json = jsonDecode(source);
    if (json is! Map<String, dynamic>) {
      throw const FormatException('mori manifest: not an object');
    }
    final clips = json['clips'];
    if (clips is! Map<String, dynamic>) {
      throw const FormatException('mori manifest: no clips');
    }
    final out = <MoriStage, Map<String, MoriClip>>{};
    for (final stage in MoriStage.values) {
      final s = clips[stage.name];
      if (s is! Map<String, dynamic>) {
        throw FormatException('mori manifest: no stage ${stage.name}');
      }
      final names = stage == MoriStage.asleep
          ? MoriClips.asleep
          : MoriClips.awake;
      out[stage] = {
        for (final name in names) name: _clip(s[name], '${stage.name}.$name'),
      };
    }
    final size = json['frameSize'];
    return MoriManifest(size is int ? size : 32, out);
  }

  static MoriClip _clip(Object? c, String where) {
    if (c is! Map<String, dynamic>) {
      throw FormatException('mori manifest: no clip $where');
    }
    final frames = c['frames'];
    if (frames is! List || frames.isEmpty) {
      throw FormatException('mori manifest: $where has no frames');
    }
    return MoriClip([
      for (final f in frames)
        if (f is Map<String, dynamic> &&
            f['file'] is String &&
            f['ms'] is int &&
            (f['ms'] as int) > 0)
          MoriFrame(f['file'] as String, f['ms'] as int)
        else
          throw FormatException('mori manifest: bad frame in $where'),
    ], loop: c['loop'] == true);
  }
}
