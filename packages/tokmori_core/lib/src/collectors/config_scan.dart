import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Largest config file read (settings.json, config.toml). A bigger file is
/// not read at all.
const maxConfigBytes = 1 << 20;

/// The bytes of [path], or null when it is missing, unreadable or larger
/// than [cap]. Reads at most `cap + 1` bytes, off the UI thread's sync I/O.
Future<Uint8List?> readCappedBytes(
  String path, {
  int cap = maxConfigBytes,
}) async {
  RandomAccessFile? f;
  try {
    f = await File(path).open();
    if (await f.length() > cap) return null;
    final bytes = await f.read(cap + 1);
    return bytes.length > cap ? null : bytes;
  } on FileSystemException {
    return null;
  } finally {
    await f?.close();
  }
}

/// Thrown inside the scanners for anything not fully understood; never
/// leaves this file (the scanners return null instead).
class _Refuse implements Exception {
  const _Refuse();
}

String _join(List<String> path) => path.join('\u0000');

bool _isPrefix(List<String> a, List<String> b) {
  if (a.length > b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Writes the code point [c] as UTF-8; refuses surrogates and values past
/// U+10FFFF.
void _addCodePoint(BytesBuilder out, int c) {
  if (c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF)) throw const _Refuse();
  out.add(utf8.encode(String.fromCharCode(c)));
}

String _decodeUtf8(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw const _Refuse();
  }
}

const _hex = '0123456789abcdefABCDEF';

int _hexValue(int b) {
  final i = _hex.indexOf(String.fromCharCode(b));
  if (i < 0) throw const _Refuse();
  return i < 16 ? i : i - 6;
}

// ---------------------------------------------------------------- JSON --

/// The string values at [wanted] paths (object keys from the root) of the
/// JSON document [bytes], in the order of [wanted]; null for a path that is
/// absent. Returns null for the whole document when it is not valid JSON,
/// nested deeper than 64, has a wanted value that is not a string, or
/// defines a wanted path (or one of its objects) twice.
///
/// Only object keys on the way to a wanted path and the wanted values
/// themselves are decoded into strings; every other string is only
/// checked and skipped, so a secret elsewhere in the file never becomes a
/// Dart string.
List<String?>? scanJsonStrings(Uint8List bytes, List<List<String>> wanted) {
  final s = _JsonScan(bytes, wanted);
  try {
    s.run();
    return s.found;
  } on _Refuse {
    return null;
  }
}

class _JsonScan {
  _JsonScan(this.b, this.wanted) : found = List.filled(wanted.length, null);

  final Uint8List b;
  final List<List<String>> wanted;
  final List<String?> found;
  final _seen = <String>{};
  int i = 0;

  void run() {
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) i = 3;
    _ws();
    _value(const [], 0);
    _ws();
    if (i != b.length) throw const _Refuse();
  }

  /// Whether [path] leads to (or is) a wanted path.
  bool _relevant(List<String> path) => wanted.any((w) => _isPrefix(path, w));

  void _ws() {
    while (i < b.length &&
        (b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D)) {
      i++;
    }
  }

  void _value(List<String>? path, int depth) {
    if (depth > 64 || i >= b.length) throw const _Refuse();
    final w = path == null ? -1 : _wantedIndex(path);
    final c = b[i];
    if (c == 0x22) {
      if (w >= 0) {
        found[w] = _string(decode: true);
      } else {
        _string(decode: false);
      }
      return;
    }
    if (w >= 0) throw const _Refuse(); // a wanted value that is no string
    if (c == 0x7B) return _object(path, depth);
    if (c == 0x5B) return _array(depth);
    if (_literal('true') || _literal('false') || _literal('null')) return;
    _number();
  }

  int _wantedIndex(List<String> path) {
    for (var k = 0; k < wanted.length; k++) {
      final x = wanted[k];
      if (x.length == path.length && _isPrefix(path, x)) return k;
    }
    return -1;
  }

  void _object(List<String>? path, int depth) {
    i++; // {
    _ws();
    if (i < b.length && b[i] == 0x7D) {
      i++;
      return;
    }
    final track = path != null && _relevant(path);
    while (true) {
      _ws();
      if (i >= b.length || b[i] != 0x22) throw const _Refuse();
      // Keys are names, not secrets; decoded only where they matter.
      final key = track ? _string(decode: true) : null;
      if (!track) _string(decode: false);
      _ws();
      if (i >= b.length || b[i] != 0x3A) throw const _Refuse();
      i++;
      _ws();
      List<String>? child;
      if (key != null) {
        child = [...path!, key];
        if (_relevant(child) && !_seen.add(_join(child))) {
          throw const _Refuse(); // defined twice: which one counts is unclear
        }
      }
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

  bool _literal(String word) {
    if (i + word.length > b.length) return false;
    for (var k = 0; k < word.length; k++) {
      if (b[i + k] != word.codeUnitAt(k)) return false;
    }
    i += word.length;
    return true;
  }

  static final _numberPattern = RegExp(
    r'^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$',
  );

  void _number() {
    final start = i;
    while (i < b.length &&
        (b[i] >= 0x30 && b[i] <= 0x39 ||
            b[i] == 0x2D ||
            b[i] == 0x2B ||
            b[i] == 0x2E ||
            b[i] == 0x65 ||
            b[i] == 0x45)) {
      i++;
    }
    if (start == i) throw const _Refuse();
    final text = String.fromCharCodes(b, start, i);
    if (!_numberPattern.hasMatch(text)) throw const _Refuse();
  }

  /// A JSON string at [i]; its text only when [decode].
  String? _string({required bool decode}) {
    i++; // "
    final out = decode ? BytesBuilder(copy: false) : null;
    while (true) {
      if (i >= b.length) throw const _Refuse();
      final c = b[i];
      if (c == 0x22) {
        i++;
        return out == null ? null : _decodeUtf8(out.takeBytes());
      }
      if (c < 0x20) throw const _Refuse();
      if (c != 0x5C) {
        out?.addByte(c);
        i++;
        continue;
      }
      if (i + 1 >= b.length) throw const _Refuse();
      final e = b[i + 1];
      i += 2;
      switch (e) {
        case 0x22 || 0x5C || 0x2F:
          out?.addByte(e);
        case 0x62:
          out?.addByte(0x08);
        case 0x66:
          out?.addByte(0x0C);
        case 0x6E:
          out?.addByte(0x0A);
        case 0x72:
          out?.addByte(0x0D);
        case 0x74:
          out?.addByte(0x09);
        case 0x75:
          var code = _hex4();
          if (code >= 0xD800 && code <= 0xDBFF) {
            // A surrogate pair: \uD83D\uDE00.
            if (i + 1 >= b.length || b[i] != 0x5C || b[i + 1] != 0x75) {
              throw const _Refuse();
            }
            i += 2;
            final low = _hex4();
            if (low < 0xDC00 || low > 0xDFFF) throw const _Refuse();
            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
          }
          if (out != null) _addCodePoint(out, code);
        default:
          throw const _Refuse();
      }
    }
  }

  int _hex4() {
    if (i + 4 > b.length) throw const _Refuse();
    var v = 0;
    for (var k = 0; k < 4; k++) {
      v = v * 16 + _hexValue(b[i + k]);
    }
    i += 4;
    return v;
  }
}

// ---------------------------------------------------------------- TOML --

/// The string values at [wanted] paths (dotted, from the root) of the TOML
/// document [bytes], in the order of [wanted]; null for a path that is
/// absent. A value may be given under a table header (`[a.b]` + `c = ..`)
/// or as a dotted key (`a.b.c = ..`); both name the same path.
///
/// Returns null for the whole document when anything is not understood:
/// a syntax error, a line it cannot lex (all four string forms, comments,
/// arrays, inline tables and plain scalars are lexed), a key or table
/// defined twice, a wanted value that is not a string, or a wanted path
/// that lies inside an inline table, an array or an array of tables.
///
/// Like [scanJsonStrings], only keys and the wanted values are decoded;
/// other strings are checked and skipped without becoming Dart strings.
List<String?>? scanTomlStrings(Uint8List bytes, List<List<String>> wanted) {
  final s = _TomlScan(bytes, wanted);
  try {
    s.run();
    return s.found;
  } on _Refuse {
    return null;
  }
}

class _TomlScan {
  _TomlScan(this.b, this.wanted) : found = List.filled(wanted.length, null);

  final Uint8List b;
  final List<List<String>> wanted;
  final List<String?> found;
  int i = 0;

  /// Paths given a value (including inline tables and arrays).
  final _values = <String>{};

  /// Every proper prefix of a path in [_values] (tables made by dotted keys
  /// or headers that hold values).
  final _valueParents = <String>{};

  /// Tables opened by a header.
  final _headers = <String>{};

  /// Array-of-tables paths and how many elements each has.
  final _arrays = <String, int>{};
  List<String> _table = const [];
  int _anonymous = 0;

  void run() {
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) i = 3;
    while (true) {
      _ws();
      if (i >= b.length) return;
      final c = b[i];
      if (c == 0x23) {
        _comment();
      } else if (c == 0x0A || c == 0x0D) {
        // blank line
      } else if (c == 0x5B) {
        _header();
      } else {
        _keyValue(_table, 0, inline: false);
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
      final c = b[i];
      if (c < 0x20 && c != 0x09 || c == 0x7F) throw const _Refuse();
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

  /// Whether a wanted path is [path] or lies under it.
  bool _covers(List<String> path) => wanted.any((w) => _isPrefix(path, w));

  void _header() {
    final array = i + 1 < b.length && b[i + 1] == 0x5B;
    i += array ? 2 : 1;
    _ws();
    final raw = _key();
    _ws();
    for (var k = 0; k < (array ? 2 : 1); k++) {
      if (i >= b.length || b[i] != 0x5D) throw const _Refuse();
      i++;
    }
    final path = _inArrays(raw);
    final key = _join(path);
    for (var n = 1; n <= path.length; n++) {
      if (_values.contains(_join(path.sublist(0, n)))) throw const _Refuse();
    }
    if (array) {
      if (_headers.contains(key) || _covers(raw)) throw const _Refuse();
      _arrays[key] = (_arrays[key] ?? 0) + 1;
      _table = [...path, '#${_arrays[key]}'];
    } else {
      if (!_headers.add(key) || _arrays.containsKey(key)) {
        throw const _Refuse();
      }
      _table = path;
    }
  }

  /// [raw] with each array-of-tables prefix pointing at its last element.
  List<String> _inArrays(List<String> raw) {
    final out = <String>[];
    for (final part in raw) {
      out.add(part);
      final n = _arrays[_join(out)];
      if (n != null && out.length < raw.length) out.add('#$n');
    }
    return out;
  }

  /// `key = value` at [table]; in an inline table when [inline].
  void _keyValue(List<String> table, int depth, {required bool inline}) {
    final path = [...table, ..._key()];
    _ws();
    if (i >= b.length || b[i] != 0x3D) throw const _Refuse();
    i++;
    _ws();
    final key = _join(path);
    if (!_values.add(key) ||
        _headers.contains(key) ||
        _arrays.containsKey(key) ||
        _valueParents.contains(key)) {
      throw const _Refuse();
    }
    for (var n = 1; n < path.length; n++) {
      final parent = _join(path.sublist(0, n));
      if (_values.contains(parent)) throw const _Refuse();
      _valueParents.add(parent);
    }
    final w = inline ? -1 : _wantedIndex(path);
    if (inline && _covers(path)) throw const _Refuse();
    if (i >= b.length) throw const _Refuse();
    final c = b[i];
    if (c == 0x22 || c == 0x27) {
      final text = _string(decode: w >= 0);
      if (w >= 0) found[w] = text;
      return;
    }
    if (w >= 0) throw const _Refuse(); // a wanted value that is no string
    if (c == 0x5B || c == 0x7B) {
      // Not looked into: nothing wanted may sit inside.
      if (_covers(path)) throw const _Refuse();
      if (c == 0x5B) {
        _array(depth + 1);
      } else {
        _inlineTable(path, depth + 1);
      }
      return;
    }
    _scalar();
  }

  int _wantedIndex(List<String> path) {
    for (var k = 0; k < wanted.length; k++) {
      final x = wanted[k];
      if (x.length == path.length && _isPrefix(path, x)) return k;
    }
    return -1;
  }

  /// A dotted key: bare, "basic" or 'literal' parts.
  List<String> _key() {
    final parts = <String>[];
    while (true) {
      _ws();
      if (i >= b.length) throw const _Refuse();
      final c = b[i];
      if (c == 0x22 || c == 0x27) {
        if (i + 2 < b.length && b[i + 1] == c && b[i + 2] == c) {
          throw const _Refuse(); // no multi-line keys
        }
        parts.add(_string(decode: true)!);
      } else {
        final start = i;
        while (i < b.length && _isBare(b[i])) {
          i++;
        }
        if (start == i) throw const _Refuse();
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
      c >= 0x30 && c <= 0x39 ||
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
    if (depth > 32) throw const _Refuse();
    i++; // [
    while (true) {
      _gap();
      if (i >= b.length) throw const _Refuse();
      if (b[i] == 0x5D) {
        i++;
        return;
      }
      _arrayValue(depth);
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

  void _arrayValue(int depth) {
    final c = b[i];
    if (c == 0x22 || c == 0x27) {
      _string(decode: false);
    } else if (c == 0x5B) {
      _array(depth + 1);
    } else if (c == 0x7B) {
      // Its keys live in an anonymous table: never a wanted path.
      _inlineTable(['#item${++_anonymous}'], depth + 1);
    } else {
      _scalar();
    }
  }

  void _inlineTable(List<String> path, int depth) {
    if (depth > 32) throw const _Refuse();
    i++; // {
    _ws();
    if (i < b.length && b[i] == 0x7D) {
      i++;
      return;
    }
    while (true) {
      _ws();
      _keyValue(path, depth, inline: true);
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
      throw const _Refuse(); // also a newline: not allowed in TOML 1.0
    }
  }

  static final _scalarPattern = RegExp(
    r'^(true|false|[+-]?(inf|nan)|[+-]?[0-9][0-9A-Za-z_+\-.:]*'
    r'|\d{4}-\d{2}-\d{2} [0-9][0-9A-Za-z_+\-.:]*)$',
  );
  static final _datePattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// A boolean, number or date-time.
  void _scalar() {
    final start = i;
    while (i < b.length && _isScalar(b[i])) {
      i++;
    }
    // "1979-05-27 07:32:00": a date, one space, then a time.
    if (_datePattern.hasMatch(String.fromCharCodes(b, start, i)) &&
        i + 1 < b.length &&
        b[i] == 0x20 &&
        b[i + 1] >= 0x30 &&
        b[i + 1] <= 0x39) {
      i++;
      while (i < b.length && _isScalar(b[i])) {
        i++;
      }
    }
    if (start == i) throw const _Refuse();
    final text = String.fromCharCodes(b, start, i);
    if (!_scalarPattern.hasMatch(text)) throw const _Refuse();
  }

  static bool _isScalar(int c) =>
      _isBare(c) || c == 0x2B || c == 0x2E || c == 0x3A;

  /// One of the four string forms at [i]; its text only when [decode].
  String? _string({required bool decode}) {
    final q = b[i];
    final multi = i + 2 < b.length && b[i + 1] == q && b[i + 2] == q;
    final out = decode ? BytesBuilder(copy: false) : null;
    if (multi) {
      i += 3;
      // A newline right after the opening quotes is not part of the text.
      if (i < b.length && (b[i] == 0x0A || b[i] == 0x0D)) _newline();
    } else {
      i++;
    }
    while (true) {
      if (i >= b.length) throw const _Refuse();
      final c = b[i];
      if (c == q) {
        if (!multi) {
          i++;
          break;
        }
        var run = 0;
        while (i + run < b.length && b[i + run] == q) {
          run++;
        }
        if (run >= 3) {
          // Up to two quotes may stand right before the closing three.
          if (run > 5) throw const _Refuse();
          for (var k = 0; k < run - 3; k++) {
            out?.addByte(q);
          }
          i += run;
          break;
        }
        for (var k = 0; k < run; k++) {
          out?.addByte(q);
        }
        i += run;
        continue;
      }
      if (c == 0x0A || c == 0x0D) {
        if (!multi) throw const _Refuse();
        final from = i;
        _newline();
        if (from == i) throw const _Refuse();
        out?.add(b.sublist(from, i));
        continue;
      }
      if (c < 0x20 && c != 0x09 || c == 0x7F) throw const _Refuse();
      if (c == 0x5C && q == 0x22) {
        _escape(out, multi: multi);
        continue;
      }
      out?.addByte(c);
      i++;
    }
    return out == null ? null : _decodeUtf8(out.takeBytes());
  }

  void _escape(BytesBuilder? out, {required bool multi}) {
    if (i + 1 >= b.length) throw const _Refuse();
    final e = b[i + 1];
    i += 2;
    switch (e) {
      case 0x22 || 0x5C:
        out?.addByte(e);
      case 0x62:
        out?.addByte(0x08);
      case 0x66:
        out?.addByte(0x0C);
      case 0x6E:
        out?.addByte(0x0A);
      case 0x72:
        out?.addByte(0x0D);
      case 0x74:
        out?.addByte(0x09);
      case 0x75 || 0x55:
        final len = e == 0x75 ? 4 : 8;
        if (i + len > b.length) throw const _Refuse();
        var v = 0;
        for (var k = 0; k < len; k++) {
          v = v * 16 + _hexValue(b[i + k]);
        }
        i += len;
        if (out != null) _addCodePoint(out, v);
      case 0x20 || 0x09 || 0x0A || 0x0D when multi:
        // A line-ending backslash: drops the line end and the whitespace
        // (also newlines) after it. Only whitespace may follow it on its line.
        i -= 1;
        _ws();
        if (i >= b.length || b[i] != 0x0A && b[i] != 0x0D) {
          throw const _Refuse();
        }
        while (i < b.length &&
            (b[i] == 0x20 || b[i] == 0x09 || b[i] == 0x0A || b[i] == 0x0D)) {
          if (b[i] == 0x0D) {
            _newline();
          } else {
            i++;
          }
        }
      default:
        throw const _Refuse();
    }
  }
}
