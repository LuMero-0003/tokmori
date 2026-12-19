import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// The largest secret (in bytes) the store and [DpapiCodec] accept.
const maxSecretBytes = 8 * 1024;

/// Encrypts and decrypts small secrets for this Windows user only.
abstract class SecretCodec {
  /// Null when it cannot encrypt.
  Uint8List? protect(Uint8List plain);

  /// Null when [sealed] cannot be decrypted here (another user or PC,
  /// another app's entropy, damaged).
  Uint8List? unprotect(Uint8List sealed);
}

/// Windows DPAPI (`CryptProtectData` / `CryptUnprotectData`) for the
/// current user, with [entropy] binding the data to this app, and no UI.
/// Native buffers that held plaintext are zeroed before they are freed.
class DpapiCodec implements SecretCodec {
  DpapiCodec(this.entropy);

  final String entropy;

  /// Sealed data is somewhat larger than the plaintext.
  static const _maxSealed = maxSecretBytes + 1024;

  @override
  Uint8List? protect(Uint8List plain) =>
      Platform.isWindows && plain.length <= maxSecretBytes
      ? _dpapi.run(plain, entropy, protect: true)
      : null;

  @override
  Uint8List? unprotect(Uint8List sealed) =>
      Platform.isWindows && sealed.length <= _maxSealed
      ? _dpapi.run(sealed, entropy, protect: false)
      : null;
}

/// DATA_BLOB.
final class _Blob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _ProtectC = Int32 Function(
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  Uint32,
  Pointer<_Blob>,
);
typedef _ProtectDart = int Function(
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<_Blob>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  Pointer<_Blob>,
);
typedef _LocalAllocC = Pointer<Void> Function(Uint32, IntPtr);
typedef _LocalAllocDart = Pointer<Void> Function(int, int);
typedef _LocalFreeC = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void>);

/// CRYPTPROTECT_UI_FORBIDDEN: never show a prompt.
const _uiForbidden = 0x1;

/// LPTR: fixed, zero-initialised.
const _lptr = 0x40;

final _dpapi = _Dpapi();

class _Dpapi {
  late final _k32 = DynamicLibrary.open('kernel32.dll');
  late final _crypt32 = DynamicLibrary.open('crypt32.dll');
  late final _protect = _crypt32.lookupFunction<_ProtectC, _ProtectDart>(
    'CryptProtectData',
  );
  late final _unprotect = _crypt32.lookupFunction<_ProtectC, _ProtectDart>(
    'CryptUnprotectData',
  );
  late final _alloc = _k32.lookupFunction<_LocalAllocC, _LocalAllocDart>(
    'LocalAlloc',
  );
  late final _free = _k32.lookupFunction<_LocalFreeC, _LocalFreeDart>(
    'LocalFree',
  );

  void _zero(Pointer<Uint8> at, int length) {
    if (at.address == 0) return;
    at.asTypedList(length).fillRange(0, length, 0);
  }

  Pointer<Uint8> _copy(List<int> bytes) {
    final at = _alloc(_lptr, bytes.isEmpty ? 1 : bytes.length).cast<Uint8>();
    if (at.address == 0) throw StateError('LocalAlloc failed');
    at.asTypedList(bytes.length).setAll(0, bytes);
    return at;
  }

  Uint8List? run(Uint8List data, String entropy, {required bool protect}) {
    final salt = utf8.encode(entropy);
    final blobs = _alloc(_lptr, sizeOf<_Blob>() * 3).cast<_Blob>();
    if (blobs.address == 0) return null;
    final input = blobs, extra = blobs + 1, output = blobs + 2;
    Pointer<Uint8> inBytes = nullptr, saltBytes = nullptr;
    try {
      inBytes = _copy(data);
      saltBytes = _copy(salt);
      input.ref
        ..cbData = data.length
        ..pbData = inBytes;
      extra.ref
        ..cbData = salt.length
        ..pbData = saltBytes;
      final call = protect ? _protect : _unprotect;
      final ok = call(
        input,
        nullptr,
        extra,
        nullptr,
        nullptr,
        _uiForbidden,
        output,
      );
      if (ok == 0) return null;
      final out = output.ref.pbData;
      final length = output.ref.cbData;
      try {
        return Uint8List.fromList(out.asTypedList(length));
      } finally {
        // Decrypted plaintext (or ciphertext) leaves no copy behind.
        _zero(out, length);
        _free(out.cast());
      }
    } on Object catch (e) {
      // Never the data: only the kind of failure.
      stderr.writeln(
        'secret: ${protect ? 'seal' : 'open'} failed '
        '(${e.runtimeType})',
      );
      return null;
    } finally {
      // The input may be the plaintext.
      _zero(inBytes, data.length);
      if (inBytes != nullptr) _free(inBytes.cast());
      if (saltBytes != nullptr) _free(saltBytes.cast());
      _free(blobs.cast());
    }
  }
}

/// What is saved: nothing, a key, or one that cannot be opened here.
enum SavedKey { none, saved, unreadable }

/// What [SecretFile.read] found. [toString] never shows [value], so it
/// cannot reach a log, an error or a diagnostics dump.
class SecretRead {
  const SecretRead(this.state, [this.value]);

  final SavedKey state;
  final String? value;

  @override
  String toString() => 'SecretRead(${state.name})';
}

/// One secret kept encrypted ([SecretCodec]) as base64 in its own file,
/// `secrets\<name>.key` under the app's settings folder — never in the
/// settings file, so a later settings export or sync must leave the
/// `secrets` folder out. With no [dir] nothing is kept (tests).
class SecretFile {
  SecretFile({required this.dir, required this.name, required this.codec});

  final String? dir;
  final String name;
  final SecretCodec codec;

  String? get path => dir == null ? null : p.join(dir!, '$name.key');

  /// Whether a key file exists (it is not opened for this).
  bool get exists {
    final at = path;
    return at != null && File(at).existsSync();
  }

  /// The secret, or why there is none. Never throws.
  SecretRead read() {
    final at = path;
    if (at == null) return const SecretRead(SavedKey.none);
    Uint8List? plain;
    try {
      final file = File(at);
      if (!file.existsSync()) return const SecretRead(SavedKey.none);
      // A key file is tiny; anything big is not ours.
      if (file.lengthSync() > 16 * 1024) {
        return const SecretRead(SavedKey.unreadable);
      }
      final sealed = base64.decode(file.readAsStringSync().trim());
      plain = codec.unprotect(sealed);
      if (plain == null) return const SecretRead(SavedKey.unreadable);
      return SecretRead(SavedKey.saved, utf8.decode(plain));
    } on FormatException {
      return const SecretRead(SavedKey.unreadable);
    } on FileSystemException catch (e) {
      stderr.writeln('secret: not readable (${e.osError?.errorCode})');
      return const SecretRead(SavedKey.unreadable);
    } finally {
      plain?.fillRange(0, plain.length, 0);
    }
  }

  /// Encrypts and writes [value]. False when it could not be kept or is
  /// longer than [maxSecretBytes].
  bool write(String value) {
    final at = path;
    if (at == null) return false;
    // utf8.encode already returns a fresh Uint8List: the only plain copy,
    // zeroed below.
    final plain = utf8.encode(value);
    if (plain.length > maxSecretBytes) {
      plain.fillRange(0, plain.length, 0);
      return false;
    }
    try {
      final sealed = codec.protect(plain);
      if (sealed == null) return false;
      Directory(p.dirname(at)).createSync(recursive: true);
      final tmp = File('$at.tmp');
      tmp.writeAsStringSync(base64.encode(sealed), flush: true);
      tmp.renameSync(at);
      return true;
    } on FileSystemException catch (e) {
      stderr.writeln('secret: not written (${e.osError?.errorCode})');
      return false;
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// Removes the key file. False when it is still there.
  bool delete() {
    final at = path;
    if (at == null) return true;
    try {
      for (final f in [File(at), File('$at.tmp')]) {
        if (f.existsSync()) f.deleteSync();
      }
      return true;
    } on FileSystemException catch (e) {
      stderr.writeln('secret: not deleted (${e.osError?.errorCode})');
      return false;
    }
  }
}
