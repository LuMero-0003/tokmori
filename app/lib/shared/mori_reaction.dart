import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'mori_lines.dart';
import 'provider_meta.dart';

/// A short automatic line in Mori's speech bubble (motion spec §6).
@immutable
class MoriReaction {
  const MoriReaction(this.id, this.icon, this.text);

  /// New for every reaction, so the same text can show twice.
  final int id;
  final IconData icon;
  final String text;
}

/// Decides when Mori reacts to new usage: a reset, the stage going up, or
/// going down (in that priority), one at a time.
///
/// Reacts only to two consecutive fresh samples of the same shown
/// services. A reset is a drop after the old reset time, or a drop of 20
/// points or more when there is no reset time; each reset plays once.
/// After a reaction, the next [quiet] is ignored.
class MoriReactions {
  /// With [chatter] the lines vary (see [MoriLines]); without, they are
  /// the plain first line of each pool.
  MoriReactions({this.chatter});

  final MoriChatter? chatter;

  static const quiet = Duration(seconds: 5);

  Map<ProviderId, ProviderSnapshot>? _prev;
  DateTime? _lastAt;
  int _ids = 0;
  final _played = <String>{};

  /// The reaction for [shown] (the services on screen), or null. With
  /// [suppressed] (hidden window, settings open, Mori off) only the sample
  /// is remembered.
  MoriReaction? update(
    Map<ProviderId, ProviderSnapshot> all,
    DateTime now, {
    bool suppressed = false,
  }) {
    // A balance has no limits to react to.
    final shown = {
      for (final e in all.entries)
        if (!isBalanceProvider(e.key)) e.key: e.value,
    };
    final prev = _prev;
    _prev = shown;
    if (suppressed || prev == null) return null;
    if (!setEquals(prev.keys.toSet(), shown.keys.toSet())) return null;
    bool fresh(ProviderSnapshot s) =>
        s.status == SnapshotStatus.ok && s.windows.isNotEmpty;
    if (!shown.values.every(fresh) || !prev.values.every(fresh)) return null;
    final last = _lastAt;
    if (last != null && now.difference(last) < quiet) return null;

    MoriReaction? out;
    for (final id in ProviderId.values) {
      final a = prev[id];
      final b = shown[id];
      if (a == null || b == null) continue;
      for (final w in b.windows) {
        final old = a.windows.where((x) => x.id == w.id).firstOrNull;
        if (old == null || w.usedPercent >= old.usedPercent) continue;
        final r = old.resetAt;
        final reset = r != null
            ? !now.isBefore(r)
            : old.usedPercent - w.usedPercent >= 20;
        if (!reset) continue;
        if (!_played.add('${id.name}|${w.id}|${r?.toIso8601String()}')) {
          continue;
        }
        out ??= MoriReaction(
          ++_ids,
          Icons.auto_awesome_rounded,
          chatter?.resetLine(providerName(id)) ??
              '${providerName(id)} 한도가 리셋됐어요',
        );
      }
    }
    if (out == null) {
      final from = moriStageFor(prev.values);
      final to = moriStageFor(shown.values);
      if (to.index > from.index) {
        out = MoriReaction(
          ++_ids,
          Icons.priority_high_rounded,
          to == MoriStage.asleep
              ? chatter?.fullLine() ?? '한도를 다 썼어요'
              : chatter?.risingLine() ?? '한도가 줄었어요',
        );
      } else if (to.index < from.index) {
        out = MoriReaction(
          ++_ids,
          Icons.auto_awesome_rounded,
          chatter?.easingLine() ?? '여유가 생겼어요',
        );
      }
    }
    if (out != null) _lastAt = now;
    return out;
  }
}
