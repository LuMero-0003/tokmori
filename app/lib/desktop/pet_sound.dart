import 'dart:async';
import 'dart:io';

import '../shared/mori.dart';
import 'native_shell.dart';

/// The petting sound through the runner (winmm PlaySoundW on the bundled
/// `assets/pet/pat_<n>.wav`). One that cannot be played is logged once; petting
/// goes on silently.
class ShellPetSound implements MoriPetSound {
  ShellPetSound(this.shell);

  final NativeShell shell;
  bool _warned = false;

  @override
  Future<bool> play(int index) async {
    final ok = await shell.petSound(index);
    if (!ok && !_warned) {
      _warned = true;
      stderr.writeln('pet: sound not played');
    }
    return ok;
  }

  @override
  void stop() => unawaited(shell.petSound(null));
}
