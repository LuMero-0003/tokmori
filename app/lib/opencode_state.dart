import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:tokmori_core/tokmori_core.dart';

import 'desktop/secret_store.dart';
import 'settings.dart';

/// `%APPDATA%\io.github.lumero\Tokenmori\secrets`, next to the settings
/// file. Never part of an export or sync.
String defaultSecretsDir(String home) {
  final appData = Platform.environment['APPDATA'];
  final base = appData != null && appData.isNotEmpty
      ? appData
      : p.join(home, 'AppData', 'Roaming');
  return p.join(base, 'io.github.lumero', 'Tokenmori', 'secrets');
}

/// Where secrets are kept. Null (tests, unless overridden): nowhere, so a
/// test never reads or writes the real one. Set in `main`.
final secretsDirProvider = Provider<String?>((ref) => null);

/// DPAPI with this app's entropy. Overridden in tests.
final secretCodecProvider = Provider<SecretCodec>(
  (ref) => DpapiCodec('io.github.lumero.tokmori/opencode-go'),
);

/// The process environment (for [openCodeGoKeyVariable]). Overridden in
/// tests.
final environmentProvider = Provider<Map<String, String>>(
  (ref) => Platform.environment,
);

/// `tokenmori/<version>`: how the app names itself to OpenCode, as their
/// docs ask. Set in `main` from the installed version.
final userAgentProvider = Provider<String>((ref) => 'tokenmori');

/// The saved OpenCode Go key (encrypted file).
final openCodeKeyFileProvider = Provider<SecretFile>(
  (ref) => SecretFile(
    dir: ref.watch(secretsDirProvider),
    name: 'opencode-go',
    codec: ref.watch(secretCodecProvider),
  ),
);

/// Whether a key is saved ([SavedKey.unreadable] once reading it failed),
/// plus a counter that moves on every save or delete.
typedef OpenCodeKeyState = ({SavedKey saved, int revision});

/// The saved key's state. [save] and [delete] are the only writers; each
/// starts a new consent generation, so work under the old key stops.
class OpenCodeKeyNotifier extends Notifier<OpenCodeKeyState> {
  @override
  OpenCodeKeyState build() => (
    saved: ref.watch(openCodeKeyFileProvider).exists
        ? SavedKey.saved
        : SavedKey.none,
    revision: 0,
  );

  /// Encrypts and keeps [key] (trimmed). False when it is not a plausible
  /// key ([isPlausibleOpenCodeGoKey]; nothing changes then) or could not be
  /// kept.
  bool save(String key) {
    if (!isPlausibleOpenCodeGoKey(key)) return false;
    final ok = ref.read(openCodeKeyFileProvider).write(key.trim());
    state = (
      saved: ok ? SavedKey.saved : state.saved,
      revision: state.revision + 1,
    );
    return ok;
  }

  /// Removes the saved key. False when the file is still there.
  bool delete() {
    final ok = ref.read(openCodeKeyFileProvider).delete();
    state = (
      saved: ok ? SavedKey.none : state.saved,
      revision: state.revision + 1,
    );
    return ok;
  }

  /// A read found the saved key unusable on this PC.
  void markUnreadable() {
    if (state.saved == SavedKey.saved) {
      state = (saved: SavedKey.unreadable, revision: state.revision);
    }
  }
}

final openCodeKeyProvider =
    NotifierProvider<OpenCodeKeyNotifier, OpenCodeKeyState>(
      OpenCodeKeyNotifier.new,
    );

/// The OpenCode Go consent: granted while the service is on (turning it
/// on is the consent to read the saved key or the variable). Turning it
/// off, saving or deleting a key ends the current grant at once, so a
/// fetch under way sends nothing more and its answer is dropped.
final openCodeGoConsentProvider = Provider<ConsentGate>((ref) {
  final gate = ConsentGate();
  bool on() =>
      ref.read(settingsProvider).enabled.contains(ProviderId.opencodeGo);
  ref.listen<Settings>(
    settingsProvider,
    (_, s) => gate.set(s.enabled.contains(ProviderId.opencodeGo)),
    fireImmediately: true,
  );
  ref.listen<OpenCodeKeyState>(openCodeKeyProvider, (prev, next) {
    if (prev?.revision == next.revision) return;
    gate.set(false);
    gate.set(on());
  });
  return gate;
});

/// The key, in order: the saved one, then [openCodeGoKeyVariable]. Read
/// only when the collector holds a consent ticket.
class AppOpenCodeKeys implements OpenCodeGoKeySource {
  AppOpenCodeKeys({required this.file, required this.env, this.onUnreadable});

  final SecretFile file;
  final Map<String, String> env;
  final void Function()? onUnreadable;

  @override
  Future<OpenCodeGoKey> lookupKey({bool Function()? proceed}) async {
    if (proceed != null && !proceed()) return const OpenCodeGoKey.none();
    final saved = file.read();
    if (saved.value != null && isPlausibleOpenCodeGoKey(saved.value!)) {
      return OpenCodeGoKey(saved.value!.trim());
    }
    final unreadable = saved.state != SavedKey.none;
    if (unreadable) onUnreadable?.call();
    final fromEnv = env[openCodeGoKeyVariable];
    if (fromEnv != null && isPlausibleOpenCodeGoKey(fromEnv)) {
      return OpenCodeGoKey(fromEnv.trim());
    }
    return OpenCodeGoKey.none(unreadable: unreadable);
  }
}
