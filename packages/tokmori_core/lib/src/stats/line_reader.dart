import 'dart:io';
import 'dart:typed_data';

/// Thrown by a reader when its `cancelled` callback says so.
class ScanCancelled implements Exception {
  const ScanCancelled();
}

/// Reads the complete lines of [file] between byte [start] and [end] in
/// chunks, so a file of any size is never held in memory. A last line
/// without its newline (still being written) is left for the next read.
///
/// [wanted] sees the first [headSize] bytes of each line; lines it rejects
/// are skipped without being buffered (Codex writes lines of megabytes).
/// Lines longer than [maxLine] are skipped. [onLine] gets the line without
/// its line end. [onChunk] gets the bytes read and the offset just after
/// the last line handed to [onLine] so far (where a cancelled read would
/// resume). Returns that offset at the end.
int readLines(
  RandomAccessFile file,
  int start,
  int end, {
  required bool Function(Uint8List head) wanted,
  required void Function(Uint8List line) onLine,
  bool Function()? cancelled,
  void Function(int bytes, int consumed)? onChunk,
  int chunkSize = 1 << 20,
  int headSize = 256,
  int maxLine = 64 << 20,
}) {
  var consumed = start;
  var at = start;
  final buf = Uint8List(chunkSize);
  var line = BytesBuilder(copy: true);
  var skipping = false;
  var decided = false; // the current line's head was checked and wanted
  file.setPositionSync(start);
  while (at < end) {
    if (cancelled != null && cancelled()) throw const ScanCancelled();
    final want = end - at < chunkSize ? end - at : chunkSize;
    final n = file.readIntoSync(buf, 0, want);
    if (n <= 0) break;
    final chunkStart = at;
    at += n;
    var pos = 0;
    while (pos < n) {
      final nl = _indexOfNewline(buf, pos, n);
      if (skipping) {
        if (nl < 0) break;
        skipping = false;
        decided = false;
        consumed = chunkStart + nl + 1;
        pos = nl + 1;
        continue;
      }
      final segEnd = nl < 0 ? n : nl;
      if (segEnd > pos) line.add(Uint8List.sublistView(buf, pos, segEnd));
      if (nl < 0) {
        if (!decided && line.length >= headSize) {
          final bytes = line.toBytes();
          if (wanted(Uint8List.sublistView(bytes, 0, headSize))) {
            decided = true;
          } else {
            line = BytesBuilder(copy: true);
            skipping = true;
          }
        }
        if (line.length > maxLine) {
          line = BytesBuilder(copy: true);
          skipping = true;
        }
        break;
      }
      var bytes = line.takeBytes();
      if (bytes.isNotEmpty && bytes.last == 13) {
        bytes = Uint8List.sublistView(bytes, 0, bytes.length - 1);
      }
      final head = bytes.length > headSize
          ? Uint8List.sublistView(bytes, 0, headSize)
          : bytes;
      if (bytes.isNotEmpty &&
          bytes.length <= maxLine &&
          (decided || wanted(head))) {
        onLine(bytes);
      }
      decided = false;
      consumed = chunkStart + nl + 1;
      pos = nl + 1;
    }
    onChunk?.call(n, consumed);
  }
  return consumed;
}

int _indexOfNewline(Uint8List b, int from, int to) {
  for (var i = from; i < to; i++) {
    if (b[i] == 10) return i;
  }
  return -1;
}

/// Whether [needle] occurs in [hay].
bool containsBytes(Uint8List hay, List<int> needle) {
  final n = needle.length;
  final last = hay.length - n;
  final first = needle[0];
  outer:
  for (var i = 0; i <= last; i++) {
    if (hay[i] != first) continue;
    for (var j = 1; j < n; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}
