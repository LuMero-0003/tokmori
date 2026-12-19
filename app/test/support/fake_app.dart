// Stand-in for tokmori.exe in the swap script tests, compiled with
// `dart compile exe` (see updater_test.dart). It is a real exe, so Windows
// keeps it locked while it runs, like the app.
//
// Files next to it decide what it does:
//   cnativeapi.dll  (a text file here) "old" or "new": appended to ..\started.txt when started
//   crash      present: exits at once, before confirming its start
// With --after-update it confirms its start like the app does (writes
// `<install folder>.update-ok`), then runs three seconds. With --hold N it
// is the running app being replaced: it runs N seconds and records nothing.
// Started (not with --hold), it also appends to ..\keys.txt whether it got
// the OpenCode key variable ("seen" or "clean").
//
// Copied as PING.EXE into a fake %SystemRoot%\System32, it stands in for
// the script's delay: it appends "seen" or "clean" to ..\..\ping.txt and
// waits a second.
import 'dart:io';

void main(List<String> args) {
  final dir = File(Platform.resolvedExecutable).parent.path;
  final key = Platform.environment.keys.any(
    (k) => k.toUpperCase() == 'TOKENMORI_OPENCODE_GO_KEY',
  );
  if (Platform.resolvedExecutable.toUpperCase().endsWith(r'\PING.EXE')) {
    File('${Directory(dir).parent.path}\\ping.txt').writeAsStringSync(
      '${key ? 'seen' : 'clean'}\n',
      mode: FileMode.append,
      flush: true,
    );
    sleep(const Duration(seconds: 1));
    return;
  }
  final hold = args.indexOf('--hold');
  if (hold >= 0) {
    sleep(Duration(seconds: int.parse(args[hold + 1])));
    return;
  }
  final label = File('$dir\\cnativeapi.dll').readAsStringSync().trim();
  File('${Directory(dir).parent.path}\\started.txt')
      .writeAsStringSync('$label\n', mode: FileMode.append, flush: true);
  File('${Directory(dir).parent.path}\\keys.txt').writeAsStringSync(
    '${key ? 'seen' : 'clean'}\n',
    mode: FileMode.append,
    flush: true,
  );
  if (File('$dir\\crash').existsSync()) exit(3);
  if (args.contains('--after-update')) {
    File('$dir.update-ok').writeAsStringSync('ok', flush: true);
  }
  sleep(const Duration(seconds: 3));
}
