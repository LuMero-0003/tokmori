import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Deletes a test's temp folder. On Windows a file that was just deleted
/// stays "delete pending" while another program (an antivirus scanner, the
/// indexer) still has it open, and removing its folder then fails with
/// error 145, "directory not empty" (seen in a full run on 2026-12-20). The
/// cleanup is retried a few times; an assertion never is. A retry is
/// printed with its error code and path.
void deleteTempTree(Directory dir) {
  final seen = <String>[];
  for (var attempt = 1; ; attempt++) {
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
      if (seen.isNotEmpty) {
        // ignore: avoid_print
        print('temp cleanup retried: ${seen.join('; ')}');
      }
      return;
    } on FileSystemException catch (e) {
      seen.add(
        '#$attempt os error ${e.osError?.errorCode} at ${e.path ?? dir.path}',
      );
      if (attempt == 5) {
        fail('temp cleanup failed after $attempt attempts: ${seen.join('; ')}');
      }
      sleep(const Duration(milliseconds: 200));
    }
  }
}
