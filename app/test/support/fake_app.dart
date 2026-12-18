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
import 'dart:io';

void main(List<String> args) {
  final dir = File(Platform.resolvedExecutable).parent.path;
  final hold = args.indexOf('--hold');
  if (hold >= 0) {
    sleep(Duration(seconds: int.parse(args[hold + 1])));
    return;
  }
  final label = File('$dir\\cnativeapi.dll').readAsStringSync().trim();
  File('${Directory(dir).parent.path}\\started.txt')
      .writeAsStringSync('$label\n', mode: FileMode.append, flush: true);
  if (File('$dir\\crash').existsSync()) exit(3);
  if (args.contains('--after-update')) {
    File('$dir.update-ok').writeAsStringSync('ok', flush: true);
  }
  sleep(const Duration(seconds: 3));
}
