// Manual smoke check against the real CLIs and endpoints on this machine.
// Prints percentages only: never tokens, emails or ids.
// Run: dart run tool/live_probe.dart
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:tokmori_core/tokmori_core.dart';

Future<void> main() async {
  final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'];
  if (home == null) {
    stderr.writeln('home directory not found');
    exitCode = 2;
    return;
  }
  final client = http.Client();
  final run = defaultProcessRunner();
  final collectors = <UsageCollector>[
    ClaudeCollector(client: client, run: run, homeDir: home),
    CodexCollector(client: client, run: run, homeDir: home),
    AntigravityCollector(run: run),
  ];
  final now = DateTime.now().toUtc();
  final results = await Future.wait(collectors.map((c) => c.collect()));
  for (final s in results) {
    stdout.writeln('${s.provider.name}: ${s.status.name} plan=${s.plan} ${s.message ?? ''}');
    for (final w in s.windows) {
      stdout.writeln(
        '  ${w.id} "${w.label}" ${w.usedPercent.toStringAsFixed(1)}% reset=${formatCountdown(w.resetAt, now)}',
      );
    }
  }
  stdout.writeln('mori: ${moriStageFor(results).name}');
  client.close();
}
