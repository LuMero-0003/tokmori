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

/// The user's idle state. Anything unreadable counts as present and busy,
/// so an update never swaps on a guess. Not Windows: never idle.
UserIdle readUserIdle() {
  if (!Platform.isWindows) return (idle: Duration.zero, busy: true);
  final k32 = DynamicLibrary.open('kernel32.dll');
  final user32 = DynamicLibrary.open('user32.dll');
  final shell32 = DynamicLibrary.open('shell32.dll');
  final lastInput = user32
      .lookupFunction<_GetLastInputInfoC, _GetLastInputInfoDart>(
        'GetLastInputInfo',
      );
  final tickCount = k32.lookupFunction<_GetTickCountC, _GetTickCountDart>(
    'GetTickCount',
  );
  final queryState = shell32.lookupFunction<_QueryStateC, _QueryStateDart>(
    'SHQueryUserNotificationState',
  );
  final alloc = k32.lookupFunction<_LocalAllocC, _LocalAllocDart>('LocalAlloc');
  final free = k32.lookupFunction<_LocalFreeC, _LocalFreeDart>('LocalFree');
  const lptr = 0x0040; // LMEM_ZEROINIT | LMEM_FIXED
  // LASTINPUTINFO {UINT cbSize; DWORD dwTime;} and one DWORD for the state.
  final buf = alloc(lptr, 12);
  if (buf.address == 0) throw StateError('LocalAlloc failed');
  try {
    buf[0] = 8;
    var idle = Duration.zero;
    if (lastInput(buf) != 0) {
      // Both are 32-bit tick counts: the difference survives a wrap.
      idle = Duration(milliseconds: (tickCount() - buf[1]) & 0xFFFFFFFF);
    }
    final state = (buf + 2);
    final busy = queryState(state) != 0 || _busyStates.contains(state.value);
    return (idle: idle, busy: busy);
  } finally {
    free(buf);
  }
}
