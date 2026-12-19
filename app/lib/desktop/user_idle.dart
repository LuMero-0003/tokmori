import 'dart:ffi';
import 'dart:io';

/// How long the user has been away and whether a fullscreen app or a
/// presentation runs. Read-only Win32 calls, no hooks:
/// `GetLastInputInfo` (last keyboard or mouse input in this session) and
/// `SHQueryUserNotificationState`.
typedef UserIdle = ({Duration idle, bool busy});

typedef _GetLastInputInfoC = Int32 Function(Pointer<Uint32>);
typedef _GetLastInputInfoDart = int Function(Pointer<Uint32>);
typedef _GetTickCountC = Uint32 Function();
typedef _GetTickCountDart = int Function();
typedef _QueryStateC = Int32 Function(Pointer<Uint32>);
typedef _QueryStateDart = int Function(Pointer<Uint32>);
typedef _LocalAllocC = Pointer<Uint32> Function(Uint32, IntPtr);
typedef _LocalAllocDart = Pointer<Uint32> Function(int, int);
typedef _LocalFreeC = IntPtr Function(Pointer<Uint32>);
typedef _LocalFreeDart = int Function(Pointer<Uint32>);

/// QUNS_BUSY, QUNS_RUNNING_D3D_FULL_SCREEN, QUNS_PRESENTATION_MODE.
const _busyStates = {2, 3, 4};

/// [read], or "present and busy" when it throws: an update never swaps
/// on a guess.
UserIdle safeUserIdle(UserIdle Function() read) {
  try {
    return read();
  } on Object catch (e) {
    stderr.writeln('idle: not readable (${e.runtimeType})');
    return (idle: Duration.zero, busy: true);
  }
}

/// The user's idle state; see [safeUserIdle]. Not Windows: never idle.
UserIdle readUserIdle() => Platform.isWindows
    ? safeUserIdle(() => _native.read())
    : (idle: Duration.zero, busy: true);

/// The Win32 functions, looked up once (a failure is thrown again on every
/// use and caught by [safeUserIdle]).
final _native = _Native();

class _Native {
  late final _k32 = DynamicLibrary.open('kernel32.dll');
  late final _lastInput = DynamicLibrary.open('user32.dll')
      .lookupFunction<_GetLastInputInfoC, _GetLastInputInfoDart>(
        'GetLastInputInfo',
      );
  late final _tickCount = _k32
      .lookupFunction<_GetTickCountC, _GetTickCountDart>('GetTickCount');
  late final _queryState = DynamicLibrary.open('shell32.dll')
      .lookupFunction<_QueryStateC, _QueryStateDart>(
        'SHQueryUserNotificationState',
      );
  late final _alloc = _k32.lookupFunction<_LocalAllocC, _LocalAllocDart>(
    'LocalAlloc',
  );
  late final _free = _k32.lookupFunction<_LocalFreeC, _LocalFreeDart>(
    'LocalFree',
  );

  UserIdle read() {
    const lptr = 0x0040; // LMEM_ZEROINIT | LMEM_FIXED
    // LASTINPUTINFO {UINT cbSize; DWORD dwTime;} and one DWORD for the state.
    final buf = _alloc(lptr, 12);
    if (buf.address == 0) throw StateError('LocalAlloc failed');
    try {
      buf[0] = 8;
      // No input time: counts as present.
      if (_lastInput(buf) == 0) return (idle: Duration.zero, busy: true);
      // Both are 32-bit tick counts: the difference survives a wrap.
      final idle = Duration(milliseconds: (_tickCount() - buf[1]) & 0xFFFFFFFF);
      final state = buf + 2;
      final busy = _queryState(state) != 0 || _busyStates.contains(state.value);
      return (idle: idle, busy: busy);
    } finally {
      _free(buf);
    }
  }
}
