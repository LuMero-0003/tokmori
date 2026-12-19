// Run by process_runner_test.dart in a process whose environment holds the
// OpenCode key variable: kills a child with killProcessTree through the
// stand-in taskkill given as the first argument.
import 'dart:io';

import 'package:tokmori_core/src/collectors/process_runner.dart';

Future<void> main(List<String> args) async {
  final child = await Process.start('ping', ['-n', '30', '127.0.0.1']);
  await killProcessTree(child, taskkill: args.first);
}
