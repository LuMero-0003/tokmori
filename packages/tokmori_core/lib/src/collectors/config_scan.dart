import 'dart:io';
import 'dart:typed_data';

/// Largest config file read (settings.json, config.toml). A bigger file is
/// not read at all.
const maxConfigBytes = 1 << 20;

// Caps of the accepted subset (0.3.0 design doc, "설정 파일 스캐너").
const _maxDepth = 16; // key path parts; object, array and table nesting
const _maxLines = 20000;
const _maxItems = 100000; // keys and values
const _maxKeyBytes = 1024;
const _maxValueBytes = 4096; // a wanted value

/// The bytes of [path], or null when it is missing, unreadable or larger
/// than [cap]. Reads at most `cap + 1` bytes, off the UI thread's sync I/O.
/// [proceed] is asked before opening and after each step (open, length,
/// read); once it says no, nothing more is read and null is returned. The
/// file is closed in any case.
Future<Uint8List?> readCappedBytes(
  String path, {
  int cap = maxConfigBytes,
  bool Function()? proceed,
}) async {
  final go = proceed ?? () => true;
  if (!go()) return null;
  RandomAccessFile? f;
  try {
    f = await File(path).open();
    if (!go() || await f.length() > cap || !go()) return null;
    final bytes = await f.read(cap + 1);
    return !go() || bytes.length > cap ? null : bytes;
  } on FileSystemException {
    return null;
  } finally {
    await f?.close();
  }
}

/// Thrown inside the scanners for anything outside the accepted subset;
/// never leaves this file (the scanners return null instead).
class _Refuse implements Exception {
  const _Refuse();
}

bool _isPrefix(List<String> a, List<String> b) {
  if (a.length > b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39;

int _hexValue(int c) {
  if (c >= 0x30 && c <= 0x39) return c - 0x30;
  if (c >= 0x41 && c <= 0x46) return c - 0x37;
  if (c >= 0x61 && c <= 0x66) return c - 0x57;
  throw const _Refuse();
}

/// Shared by both scanners: the byte rules every accepted file meets, and
/// the wanted-value and counting helpers.
abstract class _Scan {
  _Scan(this.b, this.wanted) : found = List.filled(wanted.length, null);

  final Uint8List b;
  final List<List<String>> wanted;
  final List<String?> found;
  int i = 0;
  int _items = 0;

  /// Strict UTF-8 (no overlong forms, surrogates or values past
  /// U+10FFFF); U+FEFF only as the file's first three bytes (skipped:
  /// [i] starts after it); no control byte but tab, CR and LF, no DEL; at
  /// most [_maxLines] lines. Nothing is stripped or rewritten.
  void checkBytes() {
    var k = 0;
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) k = 3;
    i = k;
    // A last line without a line end counts too.
    var lines = b.isNotEmpty && b.last != 0x0A ? 1 : 0;
    while (k < b.length) {
      final c = b[k];
      if (c < 0x80) {
        if (c == 0x0A) {
          if (++lines > _maxLines) throw const _Refuse();
        } else if (c < 0x20 && c != 0x09 && c != 0x0D || c == 0x7F) {
          throw const _Refuse();
        }
        k++;
        continue;
      }
      var lo = 0x80, hi = 0xBF;
      final int need;
      if (c >= 0xC2 && c <= 0xDF) {
        need = 1;
      } else if (c == 0xE0) {
        need = 2;
        lo = 0xA0;
      } else if (c == 0xED) {
        need = 2;
        hi = 0x9F;
      } else if (c >= 0xE1 && c <= 0xEF) {
        need = 2;
      } else if (c == 0xF0) {
        need = 3;
        lo = 0x90;
      } else if (c >= 0xF1 && c <= 0xF3) {
        need = 3;
      } else if (c == 0xF4) {
        need = 3;
        hi = 0x8F;
      } else {
        throw const _Refuse();
      }
      if (k + need >= b.length) throw const _Refuse();
      if (b[k + 1] < lo || b[k + 1] > hi) throw const _Refuse();
      for (var n = 2; n <= need; n++) {
        if (b[k + n] < 0x80 || b[k + n] > 0xBF) throw const _Refuse();
      }
      if (c == 0xEF && b[k + 1] == 0xBB && b[k + 2] == 0xBF) {
        throw const _Refuse(); // U+FEFF past the start
      }
      k += need + 1;
    }
  }

  void item() {
    if (++_items > _maxItems) throw const _Refuse();
  }

  int wantedIndex(List<String> path) {
    for (var k = 0; k < wanted.length; k++) {
      final w = wanted[k];
      if (w.length == path.length && _isPrefix(path, w)) return k;
    }
    return -1;
  }

  /// Whether a wanted path is [path] or lies under it.
  bool covers(List<String> path) => wanted.any((w) => _isPrefix(path, w));

  /// A wanted value: a quoted string (opened by [q] at [i]) of printable
  /// ASCII without spaces, quotes or backslashes, so its bytes are its
  /// text. Anything else (an escape, a space, any other byte) refuses the
  /// whole file rather than guess.
  String wantedString(int q) {
    i++;
    final start = i;
    while (true) {
      if (i >= b.length) throw const _Refuse();
      final c = b[i];
      if (c == q) break;
      if (c < 0x21 || c > 0x7E || c == 0x22 || c == 0x27 || c == 0x5C) {
        throw const _Refuse();
      }
      i++;
    }
    if (i - start > _maxValueBytes) throw const _Refuse();
    final text = String.fromCharCodes(b, start, i);
    i++;
    return text;
  }

  /// A key's identity: its UTF-8 bytes, one char each, after the short
  /// escapes (`\"` `\\` `\b` `\f` `\n` `\r` `\t`, and `\/` when [slash]).
  /// A `\u` escape refuses; nothing else is decoded or normalised, so two
  /// keys are the same exactly when their bytes are.
  String quotedKey({required bool slash, required bool tabs}) {
    i++; // "
    final out = <int>[];
    while (true) {
      if (i >= b.length || out.length > _maxKeyBytes) throw const _Refuse();
      final c = b[i];
      if (c == 0x22) {
        i++;
        return String.fromCharCodes(out);
      }
      if (c < 0x20 && !(tabs && c == 0x09)) throw const _Refuse();
      if (c != 0x5C) {
        out.add(c);
        i++;
        continue;
      }
      if (i + 1 >= b.length) throw const _Refuse();
      final e = b[i + 1];
      i += 2;
      out.add(switch (e) {
        0x22 || 0x5C => e,
        0x2F when slash => e,
        0x62 => 0x08,
        0x66 => 0x0C,
        0x6E => 0x0A,
        0x72 => 0x0D,
        0x74 => 0x09,
        _ => throw const _Refuse(),
      });
    }
  }

  /// The value of [n] hex digits at [i] (an escape's code point).
  int scalarEscape(int n) {
    if (i + n > b.length) throw const _Refuse();
    var v = 0;
    for (var k = 0; k < n; k++) {
      v = v * 16 + _hexValue(b[i + k]);
    }
    i += n;
    return v;
  }

  static bool isScalar(int v) =>
      v <= 0x10FFFF && (v < 0xD800 || v > 0xDFFF) && v != 0xFEFF;

  /// A run of [digit]s with single underscores between them when
  /// [underscores]; the index after it, or -1 when there is no digit at
  /// [k].
  int digitRun(
    int k,
    int end,
    bool Function(int) digit, {
    bool underscores = true,
  }) {
    if (k >= end || !digit(b[k])) return -1;
    k++;
    while (k < end) {
      if (digit(b[k])) {
        k++;
      } else if (underscores &&
          b[k] == 0x5F &&
          k + 1 < end &&
          digit(b[k + 1])) {
        k += 2;
      } else {
        break;
      }
    }
    return k;
  }

  bool word(int s, int e, String w) {
    if (e - s != w.length) return false;
    for (var k = 0; k < w.length; k++) {
      if (b[s + k] != w.codeUnitAt(k)) return false;
    }
    return true;
  }
}

// ---------------------------------------------------------------- JSON --

/// The string values at [wanted] paths (object keys from the root) of the
/// JSON document [bytes], in the order of [wanted]; null for a path that is
/// absent. Returns null for the whole document when it is outside the
/// accepted subset (see the design doc): not strict JSON, invalid UTF-8,
/// U+FEFF past the start, a control byte, nesting deeper than 16, a
/// duplicate key or a `\u` escape in an object on the way to a wanted
/// path, a wanted value that is not a plain ASCII string.
///
/// Only object keys on the way to a wanted path and the wanted values
/// become Dart strings; every other string and number is checked byte by
/// byte and skipped.
List<String?>? scanJsonStrings(Uint8List bytes, List<List<String>> wanted) {
  final s = _Json(bytes, wanted);
  try {
    s.run();
    return s.found;
  } on _Refuse {
    return null;
  }
}

class _Json extends _Scan {
  _Json(super.b, super.wanted);

  void run() {
    checkBytes();
    _ws();
    _value(const [], 0);
    _ws();
    if (i != b.length) throw const _Refuse();
  }

  /// Whether a wanted path lies strictly under [path].
  bool _leads(List<String> path) =>
      wanted.any((w) => w.length > path.length && _isPrefix(path, w));

  void _ws() {
    while (i < b.length &&
        (b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D)) {
      i++;
    }
  }

  /// A value at [depth] containers deep (the root value: 0). At most
  /// [_maxDepth] containers nest, empty ones included.
  void _value(List<String>? path, int depth) {
    if (i >= b.length) throw const _Refuse();
    item();
    final w = path == null ? -1 : wantedIndex(path);
    final c = b[i];
    if (c == 0x22) {
      if (w >= 0) {
        found[w] = wantedString(0x22);
      } else {
        _skipString();
      }
      return;
    }
    if (w >= 0) throw const _Refuse(); // a wanted value that is no string
    if ((c == 0x7B || c == 0x5B) && depth >= _maxDepth) {
      throw const _Refuse();
    }
    if (c == 0x7B) {
      return _object(path != null && _leads(path) ? path : null, depth);
    }
    if (c == 0x5B) return _array(depth);
    for (final lit in const ['true', 'false', 'null']) {
      if (i + lit.length <= b.length && word(i, i + lit.length, lit)) {
        i += lit.length;
        return;
      }
    }
    _number();
  }

  /// An object; its keys are compared only when [path] leads to a wanted
  /// path, and then a key may appear once.
  void _object(List<String>? path, int depth) {
    i++; // {
    _ws();
    if (i < b.length && b[i] == 0x7D) {
      i++;
      return;
    }
    final seen = path == null ? null : <String>{};
    while (true) {
      _ws();
      if (i >= b.length || b[i] != 0x22) throw const _Refuse();
      item(); // keys count like values
      List<String>? child;
      if (seen != null) {
        final key = quotedKey(slash: true, tabs: false);
        if (!seen.add(key)) throw const _Refuse();
        child = [...path!, key];
      } else {
        final start = i;
        _skipString();
        if (i - start - 2 > _maxKeyBytes) throw const _Refuse();
      }
      _ws();
      if (i >= b.length || b[i] != 0x3A) throw const _Refuse();
      i++;
      _ws();
      _value(child, depth + 1);
      _ws();
      if (i >= b.length) throw const _Refuse();
      if (b[i] == 0x2C) {
        i++;
        continue;
      }
      if (b[i] == 0x7D) {
        i++;
        return;
      }
      throw const _Refuse();
    }
  }

  void _array(int depth) {
    i++; // [
    _ws();
    if (i < b.length && b[i] == 0x5D) {
      i++;
      return;
    }
    while (true) {
      _ws();
      _value(null, depth + 1);
      _ws();
      if (i >= b.length) throw const _Refuse();
      if (b[i] == 0x2C) {
        i++;
        continue;
      }
      if (b[i] == 0x5D) {
        i++;
        return;
      }
      throw const _Refuse();
    }
  }

  /// `-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?`, byte by byte.
  void _number() {
    if (i < b.length && b[i] == 0x2D) i++;
    if (i < b.length && b[i] == 0x30) {
      i++;
    } else {
      i = digitRun(i, b.length, _isDigit, underscores: false);
      if (i < 0) throw const _Refuse();
    }
    if (i < b.length && b[i] == 0x2E) {
      i = digitRun(i + 1, b.length, _isDigit, underscores: false);
      if (i < 0) throw const _Refuse();
    }
    if (i < b.length && (b[i] == 0x65 || b[i] == 0x45)) {
      i++;
      if (i < b.length && (b[i] == 0x2B || b[i] == 0x2D)) i++;
      i = digitRun(i, b.length, _isDigit, underscores: false);
      if (i < 0) throw const _Refuse();
    }
  }

  /// A string that is checked, not kept: valid escapes, `\u` escapes that
  /// are paired surrogates or scalar values other than U+FEFF.
  void _skipString() {
    i++; // "
    while (true) {
      if (i >= b.length) throw const _Refuse();
      final c = b[i];
      if (c == 0x22) {
        i++;
        return;
      }
      if (c < 0x20) throw const _Refuse();
      if (c != 0x5C) {
        i++;
        continue;
      }
      if (i + 1 >= b.length) throw const _Refuse();
      final e = b[i + 1];
      i += 2;
      switch (e) {
        case 0x22 || 0x5C || 0x2F || 0x62 || 0x66 || 0x6E || 0x72 || 0x74:
          break;
        case 0x75:
          final v = scalarEscape(4);
          if (v >= 0xD800 && v <= 0xDBFF) {
            if (i + 1 >= b.length || b[i] != 0x5C || b[i + 1] != 0x75) {
              throw const _Refuse();
            }
            i += 2;
            final low = scalarEscape(4);
            if (low < 0xDC00 || low > 0xDFFF) throw const _Refuse();
          } else if (!_Scan.isScalar(v)) {
            throw const _Refuse();
          }
        default:
          throw const _Refuse();
      }
    }
  }
}

// ---------------------------------------------------------------- TOML --

const _implicit = 0; // made by a header on the way to its table
const _header = 1; // opened by [header] (or the root)
const _dotted = 2; // made by a dotted key
const _value = 3; // any value, inline tables and arrays included
const _arrayOfTables = 4;

/// What a TOML key path is defined as, so each table and key is defined
/// once (TOML 1.0). A tree, not joined strings: checking a key costs its
/// own length.
class _Node {
  _Node(this.kind);
  int kind;
  Map<String, _Node>? _kids;
  Map<String, _Node> get kids => _kids ??= {};

  /// The current element of an array of tables.
  _Node? last;
}

/// The string values at [wanted] paths (dotted, from the root) of the TOML
/// document [bytes], in the order of [wanted]; null for a path that is
/// absent. A value may be given under a table header (`[a.b]` + `c = ..`)
/// or as a dotted key (`a.b.c = ..`); both name the same path.
///
/// Returns null for the whole document when it is outside the accepted
/// subset (see the design doc): any multi-line string delimiter, invalid
/// UTF-8, U+FEFF past the start, a control byte, a TOML syntax error
/// (numbers and dates included), a table or key defined twice or a table
/// redefined, a `\u` escape in a key, a key path or nesting deeper than
/// 16, a wanted value that is not a plain ASCII string or that would sit
/// in an inline table, an array or an array of tables.
///
/// Like [scanJsonStrings], only keys and the wanted values become Dart
/// strings; other strings, numbers and dates are checked byte by byte.
List<String?>? scanTomlStrings(Uint8List bytes, List<List<String>> wanted) {
  final s = _Toml(bytes, wanted);
  try {
    s.run();
    return s.found;
  } on _Refuse {
    return null;
  }
}

class _Toml extends _Scan {
  _Toml(super.b, super.wanted);

  final _root = _Node(_header);
  late _Node _table = _root;

  /// The current table's path; null inside an array of tables (nothing
  /// there is ever a wanted path).
  List<String>? _tablePath = const [];

  void run() {
    checkBytes();
    for (var k = i; k + 2 < b.length; k++) {
      final c = b[k];
      if ((c == 0x22 || c == 0x27) && b[k + 1] == c && b[k + 2] == c) {
        throw const _Refuse(); // no multi-line strings anywhere
      }
    }
    while (true) {
      _ws();
      if (i >= b.length) return;
      final c = b[i];
      if (c == 0x23) {
        _comment();
      } else if (c == 0x0A || c == 0x0D) {
        // blank line
      } else if (c == 0x5B) {
        _headerLine();
      } else {
        _keyValue(_table, _tablePath, 0);
      }
      _endOfLine();
    }
  }

  void _ws() {
    while (i < b.length && (b[i] == 0x20 || b[i] == 0x09)) {
      i++;
    }
  }

  void _comment() {
    while (i < b.length && b[i] != 0x0A && b[i] != 0x0D) {
      i++;
    }
  }

  void _newline() {
    if (i < b.length && b[i] == 0x0D) {
      i++;
      if (i >= b.length || b[i] != 0x0A) throw const _Refuse();
    }
    if (i < b.length && b[i] == 0x0A) i++;
  }

  /// Whitespace, an optional comment and a line end (or the end).
  void _endOfLine() {
    _ws();
    if (i < b.length && b[i] == 0x23) _comment();
    if (i >= b.length) return;
    if (b[i] != 0x0A && b[i] != 0x0D) throw const _Refuse();
    _newline();
  }

  void _headerLine() {
    final array = i + 1 < b.length && b[i + 1] == 0x5B;
    i += array ? 2 : 1;
    _ws();
    final parts = _keyParts();
    _ws();
    for (var k = 0; k < (array ? 2 : 1); k++) {
      if (i >= b.length || b[i] != 0x5D) throw const _Refuse();
      i++;
    }
    var node = _root;
    var inArray = false;
    for (var k = 0; k < parts.length - 1; k++) {
      var child = node.kids[parts[k]];
      if (child == null) {
        child = node.kids[parts[k]] = _Node(_implicit);
      } else if (child.kind == _value) {
        throw const _Refuse();
      } else if (child.kind == _arrayOfTables) {
        child = child.last!;
        inArray = true;
      }
      node = child;
    }
    final last = parts.last;
    var child = node.kids[last];
    if (array) {
      if (covers(parts)) throw const _Refuse();
      if (child == null) {
        child = node.kids[last] = _Node(_arrayOfTables);
      } else if (child.kind != _arrayOfTables) {
        throw const _Refuse();
      }
      _table = child.last = _Node(_header);
      _tablePath = null;
      return;
    }
    if (child == null) {
      child = node.kids[last] = _Node(_header);
    } else if (child.kind == _implicit) {
      child.kind = _header;
    } else {
      throw const _Refuse(); // defined twice, or by dotted keys
    }
    _table = child;
    _tablePath = inArray ? null : parts;
  }

  /// `key = value` in [table] (at [tablePath], null when it is no wanted
  /// path's table).
  void _keyValue(_Node table, List<String>? tablePath, int depth) {
    final parts = _keyParts();
    if ((tablePath?.length ?? 0) + parts.length > _maxDepth) {
      throw const _Refuse();
    }
    _ws();
    if (i >= b.length || b[i] != 0x3D) throw const _Refuse();
    i++;
    _ws();
    var node = table;
    for (var k = 0; k < parts.length - 1; k++) {
      var child = node.kids[parts[k]];
      if (child == null) {
        child = node.kids[parts[k]] = _Node(_dotted);
      } else if (child.kind != _dotted) {
        throw const _Refuse();
      }
      node = child;
    }
    if (node.kids.containsKey(parts.last)) throw const _Refuse();
    node.kids[parts.last] = _Node(_value);
    _tomlValue(tablePath == null ? null : [...tablePath, ...parts], depth);
  }

  void _tomlValue(List<String>? path, int depth) {
    if (i >= b.length) throw const _Refuse();
    item();
    final w = path == null ? -1 : wantedIndex(path);
    final c = b[i];
    if (c == 0x22 || c == 0x27) {
      if (w >= 0) {
        found[w] = wantedString(c);
      } else {
        _skipString(c);
      }
      return;
    }
    if (w >= 0) throw const _Refuse(); // a wanted value that is no string
    if (c == 0x5B || c == 0x7B) {
      // Not looked into: nothing wanted may sit inside.
      if (path != null && covers(path)) throw const _Refuse();
      if (c == 0x5B) {
        _array(depth + 1);
      } else {
        _inlineTable(depth + 1);
      }
      return;
    }
    _scalar();
  }

  /// A dotted key: bare, "basic" or 'literal' parts.
  List<String> _keyParts() {
    final parts = <String>[];
    while (true) {
      _ws();
      if (i >= b.length || parts.length >= _maxDepth) throw const _Refuse();
      item();
      final c = b[i];
      if (c == 0x22) {
        parts.add(quotedKey(slash: false, tabs: true));
      } else if (c == 0x27) {
        i++;
        final start = i;
        while (i < b.length && b[i] != 0x27) {
          if (b[i] < 0x20 && b[i] != 0x09) throw const _Refuse();
          i++;
        }
        if (i >= b.length || i - start > _maxKeyBytes) throw const _Refuse();
        parts.add(String.fromCharCodes(b, start, i));
        i++;
      } else {
        final start = i;
        while (i < b.length && _isBare(b[i])) {
          i++;
        }
        if (start == i || i - start > _maxKeyBytes) throw const _Refuse();
        parts.add(String.fromCharCodes(b, start, i));
      }
      _ws();
      if (i < b.length && b[i] == 0x2E) {
        i++;
        continue;
      }
      return parts;
    }
  }

  static bool _isBare(int c) =>
      c >= 0x41 && c <= 0x5A ||
      c >= 0x61 && c <= 0x7A ||
      _isDigit(c) ||
      c == 0x5F ||
      c == 0x2D;

  /// Whitespace, newlines and comments inside an array.
  void _gap() {
    while (i < b.length) {
      final c = b[i];
      if (c == 0x20 || c == 0x09) {
        i++;
      } else if (c == 0x0A || c == 0x0D) {
        _newline();
      } else if (c == 0x23) {
        _comment();
      } else {
        return;
      }
    }
  }

  void _array(int depth) {
    if (depth > _maxDepth) throw const _Refuse();
    i++; // [
    while (true) {
      _gap();
      if (i >= b.length) throw const _Refuse();
      if (b[i] == 0x5D) {
        i++;
        return;
      }
      _tomlValue(null, depth);
      _gap();
      if (i >= b.length) throw const _Refuse();
      if (b[i] == 0x2C) {
        i++;
        continue;
      }
      if (b[i] == 0x5D) {
        i++;
        return;
      }
      throw const _Refuse();
    }
  }

  /// `{ k = v, ... }` on one line. Its keys are defined in a tree of its
  /// own: it is one value of the outer table, sealed once it closes.
  void _inlineTable(int depth) {
    if (depth > _maxDepth) throw const _Refuse();
    i++; // {
    final local = _Node(_header);
    _ws();
    if (i < b.length && b[i] == 0x7D) {
      i++;
      return;
    }
    while (true) {
      _ws();
      _keyValue(local, null, depth);
      _ws();
      if (i >= b.length) throw const _Refuse();
      if (b[i] == 0x2C) {
        i++;
        continue;
      }
      if (b[i] == 0x7D) {
        i++;
        return;
      }
      throw const _Refuse(); // also a newline or a trailing comma
    }
  }

  /// A string that is checked, not kept. Basic: valid escapes, `\u`/`\U`
  /// escapes that are scalar values other than U+FEFF. Literal: no
  /// control bytes but tab. Single-line only.
  void _skipString(int q) {
    i++;
    while (true) {
      if (i >= b.length) throw const _Refuse();
      final c = b[i];
      if (c == q) {
        i++;
        return;
      }
      if (c < 0x20 && c != 0x09) throw const _Refuse();
      if (c != 0x5C || q == 0x27) {
        i++;
        continue;
      }
      if (i + 1 >= b.length) throw const _Refuse();
      final e = b[i + 1];
      i += 2;
      switch (e) {
        case 0x22 || 0x5C || 0x62 || 0x66 || 0x6E || 0x72 || 0x74:
          break;
        case 0x75 || 0x55:
          if (!_Scan.isScalar(scalarEscape(e == 0x75 ? 4 : 8))) {
            throw const _Refuse();
          }
        default:
          throw const _Refuse();
      }
    }
  }

  static bool _isScalarByte(int c) =>
      _isBare(c) || c == 0x2B || c == 0x2E || c == 0x3A;

  /// A boolean, number or date-time, checked byte by byte.
  void _scalar() {
    final start = i;
    while (i < b.length && _isScalarByte(b[i])) {
      i++;
    }
    // "1979-05-27 07:32:00": a date, one space, then a time.
    if (i - start == 10 &&
        _dateTimeEnd(start, i) == i &&
        i + 1 < b.length &&
        b[i] == 0x20 &&
        _isDigit(b[i + 1])) {
      i++;
      while (i < b.length && _isScalarByte(b[i])) {
        i++;
      }
    }
    if (start == i || !_validScalar(start, i)) throw const _Refuse();
  }

  bool _validScalar(int s, int e) {
    if (word(s, e, 'true') || word(s, e, 'false')) return true;
    var k = s;
    if (b[k] == 0x2B || b[k] == 0x2D) k++;
    if (word(k, e, 'inf') || word(k, e, 'nan')) return true;
    if (k == s && e - s > 2 && b[s] == 0x30) {
      final bool Function(int)? digit = switch (b[s + 1]) {
        0x78 => (
          c,
        ) => _isDigit(c) || c >= 0x41 && c <= 0x46 || c >= 0x61 && c <= 0x66,
        0x6F => (c) => c >= 0x30 && c <= 0x37,
        0x62 => (c) => c == 0x30 || c == 0x31,
        _ => null,
      };
      if (digit != null) return digitRun(s + 2, e, digit) == e;
    }
    if (k == s && (_dateTimeEnd(s, e) == e || _timeEnd(s, e) == e)) {
      return true;
    }
    // Decimal integer or float: no leading zeros, `_` between digits.
    if (k < e && b[k] == 0x30) {
      k++;
    } else {
      k = digitRun(k, e, _isDigit);
      if (k < 0) return false;
    }
    if (k < e && b[k] == 0x2E) {
      k = digitRun(k + 1, e, _isDigit);
      if (k < 0) return false;
    }
    if (k < e && (b[k] == 0x65 || b[k] == 0x45)) {
      k++;
      if (k < e && (b[k] == 0x2B || b[k] == 0x2D)) k++;
      k = digitRun(k, e, _isDigit);
      if (k < 0) return false;
    }
    return k == e;
  }

  /// Two digits at [k] as a number no larger than [max], else -1.
  int _two(int k, int e, int max) {
    if (k + 2 > e || !_isDigit(b[k]) || !_isDigit(b[k + 1])) return -1;
    final v = (b[k] - 0x30) * 10 + b[k + 1] - 0x30;
    return v <= max ? v : -1;
  }

  /// The end of `YYYY-MM-DD`, optionally followed by `T`/space and a time
  /// with an optional offset, starting at [s]; -1 when there is none.
  int _dateTimeEnd(int s, int e) {
    if (s + 10 > e) return -1;
    for (final k in const [0, 1, 2, 3]) {
      if (!_isDigit(b[s + k])) return -1;
    }
    if (b[s + 4] != 0x2D || b[s + 7] != 0x2D) return -1;
    final month = _two(s + 5, e, 12);
    final day = _two(s + 8, e, 31);
    if (month < 1 || day < 1 || day > _daysIn(_year(s), month)) return -1;
    var k = s + 10;
    if (k == e) return k;
    if (b[k] != 0x54 && b[k] != 0x74 && b[k] != 0x20) return -1;
    k = _timeEnd(k + 1, e);
    if (k < 0 || k == e) return k;
    if (b[k] == 0x5A || b[k] == 0x7A) return k + 1;
    if (b[k] != 0x2B && b[k] != 0x2D) return -1;
    if (_two(k + 1, e, 23) < 0 ||
        k + 3 >= e ||
        b[k + 3] != 0x3A ||
        _two(k + 4, e, 59) < 0) {
      return -1;
    }
    return k + 6;
  }

  int _year(int s) =>
      (b[s] - 0x30) * 1000 +
      (b[s + 1] - 0x30) * 100 +
      (b[s + 2] - 0x30) * 10 +
      (b[s + 3] - 0x30);

  static int _daysIn(int year, int month) {
    if (month == 2) {
      final leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
      return leap ? 29 : 28;
    }
    return const [4, 6, 9, 11].contains(month) ? 30 : 31;
  }

  /// The end of `HH:MM:SS(.fraction)` at [s]; -1 when there is none. A
  /// leap second (`60`) is refused: whether one existed is not checked.
  int _timeEnd(int s, int e) {
    if (s + 8 > e) return -1;
    if (_two(s, e, 23) < 0 ||
        b[s + 2] != 0x3A ||
        _two(s + 3, e, 59) < 0 ||
        b[s + 5] != 0x3A ||
        _two(s + 6, e, 59) < 0) {
      return -1;
    }
    var k = s + 8;
    if (k < e && b[k] == 0x2E) {
      k = digitRun(k + 1, e, _isDigit, underscores: false);
    }
    return k;
  }
}
