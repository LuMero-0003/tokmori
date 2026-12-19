// Differential checks for the config scanners: each input is either
// refused or read exactly as a reference interpretation reads it.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

const base = ['model_providers', 'deepseek', 'base_url'];
const token = ['model_providers', 'deepseek', 'experimental_bearer_token'];
const env = ['env', 'ANTHROPIC_BASE_URL'];
const auth = ['env', 'ANTHROPIC_AUTH_TOKEN'];
const url = 'https://api.deepseek.com';

Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));

/// One corpus entry; [expected] is written by hand (null: refused).
typedef Case = ({String name, Uint8List input, List<String?>? expected});

Case c(String name, String input, List<String?>? expected) =>
    (name: name, input: bytesOf(input), expected: expected);

void main() {
  group('differential corpus', () {
    // TOML, wanted [base, token].
    final tomlCases = <Case>[
      c('review 1: fake table in a multi-line string', '''
[model_providers.deepseek]
base_url = "https://other-provider.example"
experimental_bearer_token = "OTHER_PROVIDER_SECRET"

notes = """
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
"""
''', null),
      c('review 2 C1-C: escaped U+FEFF in a table name', '''
[model_providers."\\uFEFFdeepseek"]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "OTHER_SECRET"
''', null),
      c('review 2 C1-C: literal U+FEFF in a table name', '''
[model_providers."\uFEFFdeepseek"]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "OTHER_SECRET"
''', null),
      c('review 2 C1: a token that starts with U+FEFF', '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "\uFEFFKEY"
''', null),
      c('review 2 I1-A: dotted table redefined by a header', '''
model_providers.deepseek.base_url = "https://api.deepseek.com"

[model_providers.deepseek]
experimental_bearer_token = "KEY"
''', null),
      for (final n in ['1oops', '01'])
        c('review 2 I1-B: n = $n', '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
n = $n
''', null),
      c('review 2 I1-C: \\uD800 in a skipped string', r'''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
notes = "\uD800"
''', null),
      c('review 2 I2: 100000-part dotted key', '${'a.' * 100000}z = 1\n', null),
      c('review 2 M1: unquoted number in TOML', '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = 123456789012
''', null),
      c(
        'review 2 M3: unrelated inline table',
        '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
options = { timeout = 10 }
''',
        [url, 'KEY'],
      ),
      c(
        'quoted table part',
        '''
[model_providers."deepseek"]
base_url = "https://api.deepseek.com"
experimental_bearer_token = 'KEY'
''',
        [url, 'KEY'],
      ),
      c(
        'dotted and quoted keys',
        '''
[model_providers]
"deepseek".base_url = "https://api.deepseek.com"
deepseek . 'experimental_bearer_token' = "KEY"
''',
        [url, 'KEY'],
      ),
      c(
        'parent table declared after its child',
        '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
[model_providers]
model = "x"
''',
        [url, 'KEY'],
      ),
      c('same table twice', '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
[model_providers.deepseek]
experimental_bearer_token = "KEY"
''', null),
      c('inline table on the wanted path', '''
[model_providers]
deepseek = { base_url = "https://api.deepseek.com", experimental_bearer_token = "KEY" }
''', null),
      c('array of tables on the wanted path', '''
[[model_providers.deepseek]]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
''', null),
      c(
        'brackets and quotes in comments',
        '''
# [model_providers.deepseek] "x" 'y'
[model_providers.deepseek] # base_url = "https://evil.example"
base_url = "https://api.deepseek.com" # ]
experimental_bearer_token = "KEY" # "
''',
        [url, 'KEY'],
      ),
      c(
        'BOM at the start',
        '\uFEFF[model_providers.deepseek]\n'
            'base_url = "https://api.deepseek.com"\n'
            'experimental_bearer_token = "KEY"\n',
        [url, 'KEY'],
      ),
      c('escaped key equal to a wanted part', '''
[model_providers."deep\\u0073eek"]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
''', null),
      c('the same key bare and quoted', '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
"base_url" = "https://api.deepseek.com"
''', null),
      c(
        'another table with the wanted names',
        '''
[model_providers.other]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "NOT_THIS"
''',
        [null, null],
      ),
      c(
        'the wanted table inside an array of tables',
        '''
[[profiles]]
model_providers.deepseek.base_url = "https://api.deepseek.com"
model_providers.deepseek.experimental_bearer_token = "NOT_THIS"
''',
        [null, null],
      ),
      c('an escape in the token', r'''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "sk-\"x"
''', null),
      c('a backslash in a literal token', r'''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = 'sk-\x'
''', null),
      c(
        'a value given to a wanted table',
        '''
model_providers.deepseek = "x"
''',
        [null, null],
      ),
      c('header over a value', '''
model_providers.deepseek = "x"
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
''', null),
      c('dotted key into a header table', '''
[model_providers.deepseek.x]
[model_providers]
deepseek.base_url = "https://api.deepseek.com"
''', null),
      c(
        'CR without LF',
        '[model_providers.deepseek]\r'
            'base_url = "https://api.deepseek.com"\n',
        null,
      ),
    ];
    for (final t in tomlCases) {
      test('TOML: ${t.name}', () {
        expect(scanTomlStrings(t.input, const [base, token]), t.expected);
      });
    }

    final jsonCases = <Case>[
      for (final bom in [r'\uFEFF', '\uFEFF']) ...[
        c(
          'review 2 C1-A ($bom)',
          '{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
              '"${bom}ANTHROPIC_AUTH_TOKEN":"OTHER_SECRET"}}',
          null,
        ),
        c(
          'review 2 C1-B ($bom)',
          '{"env":{"${bom}ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
              '"ANTHROPIC_AUTH_TOKEN":"OTHER_SECRET"}}',
          null,
        ),
      ],
      (
        name: 'review 2 I1-C: 0xFF in a skipped string',
        input: Uint8List.fromList([
          ...utf8.encode(
            '{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
            '"ANTHROPIC_AUTH_TOKEN":"KEY","NOTE":"',
          ),
          0xFF,
          ...utf8.encode('"}}'),
        ]),
        expected: null,
      ),
      c(
        'review 2 M1: a number at the token',
        '{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
            '"ANTHROPIC_AUTH_TOKEN":123456789012}}',
        null,
      ),
      c(
        'duplicate wanted key',
        '{"env":{"ANTHROPIC_AUTH_TOKEN":"A","ANTHROPIC_AUTH_TOKEN":"B"}}',
        null,
      ),
      c(
        'duplicate through an escape',
        r'{"env":{"ANTHROPIC_AUTH_TOKEN":"A","ANTHROPIC_AUTH\u005fTOKEN":"B"}}',
        null,
      ),
      c(
        'surrogate pair in a skipped string',
        r'{"x":"\ud83d\ude00","env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com"}}',
        [url, null],
      ),
      c('NUL byte', '{"env":{}}\u0000', null),
      c('nesting past the cap', '{"x":${'[' * 17}${']' * 17}}', null),
      c(
        'the same names in another object',
        '{"other":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com"}}',
        [null, null],
      ),
      c(
        'env inside an array',
        '{"x":[{"env":{"ANTHROPIC_AUTH_TOKEN":"NOT_THIS"}}]}',
        [null, null],
      ),
      (
        name: 'exactly 1 MiB',
        input: () {
          const head =
              '{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
              '"PAD":"';
          const tail = '"}}';
          return bytesOf(
            head + 'x' * (maxConfigBytes - head.length - tail.length) + tail,
          );
        }(),
        expected: [url, null],
      ),
    ];
    for (final t in jsonCases) {
      test('JSON: ${t.name}', () {
        if (t.name == 'exactly 1 MiB') expect(t.input.length, maxConfigBytes);
        expect(scanJsonStrings(t.input, const [env, auth]), t.expected);
      });
    }
  });

  group('adversarial 1 MiB inputs finish quickly', () {
    String fill(String head, String unit, String tail) =>
        head +
        unit * ((maxConfigBytes - head.length - tail.length) ~/ unit.length) +
        tail;

    final toml = {
      'dotted key': '${'a.' * 100000}z = 1\n',
      'long string': fill('x = "', 'a', '"\n'),
      'long key': fill('', 'a', ' = 1\n'),
      'flat array': fill('x = [', '1,', ']\n'),
      'inline tables': fill('x = [', '{a=1},', ']\n'),
      'nested arrays': fill('x = ', '[', ''),
      'many lines': fill('', 'k = 1\n', ''),
      'escapes': fill('x = "', r'\u00e9', '"\n'),
      'tables': List.generate(19000, (k) => '[t$k]').join('\n'),
    };
    final json = {
      'deep': fill('', '[', ''),
      'many keys in env': fill('{"env":{', '"k":1,', '"z":1}}'),
      'distinct keys in env':
          '{"env":{${List.generate(90000, (k) => '"k$k":1').join(',')}}}',
      'long key in env': fill('{"env":{"', 'a', '":1}}'),
      'long string': fill('{"a":"', 'a', '"}'),
      'array': fill('{"a":[', '1,', '1]}'),
      'escapes': fill('{"a":"', r'\ud83d\ude00', '"}'),
    };
    for (final e in toml.entries) {
      test('TOML ${e.key}', () {
        final b = bytesOf(e.value);
        final w = Stopwatch()..start();
        scanTomlStrings(b, const [base, token]);
        expect(w.elapsedMilliseconds, lessThan(500));
      });
    }
    for (final e in json.entries) {
      test('JSON ${e.key}', () {
        final b = bytesOf(e.value);
        final w = Stopwatch()..start();
        scanJsonStrings(b, const [env, auth]);
        expect(w.elapsedMilliseconds, lessThan(500));
      });
    }
  });

  group('seeded fuzz', () {
    test('TOML: canonical files with injected noise', () {
      final r = Random(20261219);
      var exact = 0;
      for (var n = 0; n < 4000; n++) {
        final clean = _canonicalToml(r);
        final mutated = n.isEven ? clean : _mutate(r, clean);
        final got = scanTomlStrings(mutated, const [base, token]);
        final ref = _referenceToml(mutated, const [base, token]);
        final why = latin1.decode(mutated, allowInvalid: true);
        if (ref == null) {
          _assertLiteral(got, mutated, why);
        } else if (ref.refuse) {
          expect(got, isNull, reason: why);
        } else {
          if (identical(mutated, clean)) {
            expect(got, ref.values, reason: why);
          } else {
            expect(got == null || _same(got, ref.values!), isTrue, reason: why);
          }
          if (got != null && got.any((v) => v != null)) exact++;
        }
      }
      // The noise must not hide everything: many files gave values.
      expect(exact, greaterThan(250));
    });

    test('JSON: canonical files with injected noise', () {
      final r = Random(20261219);
      var exact = 0;
      for (var n = 0; n < 4000; n++) {
        final doc = {
          'model': _value(r),
          if (r.nextInt(10) < 8)
            'env': {
              if (r.nextInt(4) > 0) 'ANTHROPIC_BASE_URL': _value(r),
              if (r.nextInt(4) > 0) 'ANTHROPIC_AUTH_TOKEN': _value(r),
              'x': _canonicalJson(r, 1),
            },
          'x': _canonicalJson(r, 0),
        };
        final clean = bytesOf(jsonEncode(doc));
        final mutated = n.isEven ? clean : _mutate(r, clean);
        final got = scanJsonStrings(mutated, const [env, auth]);
        final ref = _referenceJson(mutated, const [env, auth]);
        final why = latin1.decode(mutated, allowInvalid: true);
        if (ref.refuse) {
          expect(got, isNull, reason: why);
        } else {
          if (identical(mutated, clean)) {
            expect(got, ref.values, reason: why);
          } else {
            expect(got == null || _same(got, ref.values!), isTrue, reason: why);
          }
          if (got != null && got.any((v) => v != null)) exact++;
        }
      }
      expect(exact, greaterThan(400));
    });
  });
}

bool _same(List<String?> a, List<String?> b) =>
    a.length == b.length &&
    [for (var k = 0; k < a.length; k++) a[k] == b[k]].every((x) => x);

/// Without a reference reading: every value given must at least stand in
/// the file as a quoted literal.
void _assertLiteral(List<String?>? got, Uint8List file, String why) {
  if (got == null) return;
  final text = latin1.decode(file, allowInvalid: true);
  for (final v in got.whereType<String>()) {
    expect(text.contains('"$v"') || text.contains("'$v'"), isTrue, reason: why);
  }
}

// ------------------------------------------------------------ generators --

const _tomlWords = [
  'model_providers',
  'deepseek',
  'base_url',
  'experimental_bearer_token',
  'other',
];
const _jsonWords = [
  'env',
  'ANTHROPIC_BASE_URL',
  'ANTHROPIC_AUTH_TOKEN',
  'model',
  'x',
];
const _safe =
    '!#\$%&()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[]^_`'
    'abcdefghijklmnopqrstuvwxyz{|}~';

String _value(Random r) => switch (r.nextInt(4)) {
  0 => url,
  1 => 'KEY',
  2 => 'OTHER_SECRET',
  _ => String.fromCharCodes(
    List.generate(
      1 + r.nextInt(8),
      (_) => _safe.codeUnitAt(r.nextInt(_safe.length)),
    ),
  ),
};

String _tomlKey(Random r) => List.generate(
  1 + r.nextInt(3),
  (_) => _tomlWords[r.nextInt(_tomlWords.length)],
).join('.');

Uint8List _canonicalToml(Random r) {
  final lines = <String>[];
  for (var k = 0, n = 2 + r.nextInt(5); k < n; k++) {
    // Half the lines aim at the wanted paths, so they are often defined
    // (and often twice).
    final wantedName = r.nextBool() ? 'base_url' : 'experimental_bearer_token';
    lines.add(switch (r.nextInt(14)) {
      0 || 1 => '[${_tomlKey(r)}]',
      2 || 3 => '[model_providers.deepseek]',
      4 => '# ${_value(r)}',
      5 => '',
      6 => '${_tomlKey(r)} = ${r.nextInt(100)}',
      7 || 8 || 9 => '$wantedName = "${_value(r)}"',
      10 => 'model_providers.deepseek.$wantedName = "${_value(r)}"',
      11 => "deepseek.$wantedName = '${_value(r)}'",
      _ => '${_tomlKey(r)} = "${_value(r)}"',
    });
  }
  return bytesOf('${lines.join('\n')}\n');
}

Object? _canonicalJson(Random r, int depth) {
  final roll = r.nextInt(10);
  if (depth >= 3 || roll < 4) {
    return switch (roll % 4) {
      0 => r.nextInt(1000),
      1 => r.nextBool(),
      _ => _value(r),
    };
  }
  if (roll == 4) {
    return [
      for (var k = r.nextInt(3); k > 0; k--) _canonicalJson(r, depth + 1),
    ];
  }
  return {
    for (var k = r.nextInt(4); k > 0; k--)
      _jsonWords[r.nextInt(_jsonWords.length)]: _canonicalJson(r, depth + 1),
  };
}

const _noise = <List<int>>[
  [0xEF, 0xBB, 0xBF], // U+FEFF
  [0x5C, 0x75, 0x46, 0x45, 0x46, 0x46], // \uFEFF
  [0x5C, 0x75, 0x30, 0x30, 0x34, 0x31], // \u0041
  [0x22], [0x27], [0x22, 0x22, 0x22], [0x27, 0x27, 0x27], [0x5C],
  [0x2E], [0x5B], [0x5D], [0x5B, 0x5B], [0x3D], [0x23], [0x0A], [0x0D],
  [0x09], [0x20], [0x00], [0xC3, 0xA9], [0x7B], [0x7D], [0x2C], [0x3A],
  [0x30], [0x61], [0xFF], [0xC0, 0xAF], [0xED, 0xA0, 0x80],
];

/// [clean] with one to three insertions, replacements or deletions.
Uint8List _mutate(Random r, Uint8List clean) {
  final out = clean.toList();
  for (var k = 1 + r.nextInt(3); k > 0; k--) {
    final at = r.nextInt(out.length + 1);
    final piece = _noise[r.nextInt(_noise.length)];
    switch (r.nextInt(3)) {
      case 0:
        out.insertAll(at, piece);
      case 1:
        if (at < out.length) out.removeAt(at);
        out.insertAll(min(at, out.length), piece);
      default:
        if (at < out.length) out.removeAt(at);
    }
  }
  return Uint8List.fromList(out);
}

// ------------------------------------------------------------ references --

/// A reference reading: [refuse] when the scanner must give null (the
/// file is invalid, or a wanted value is no string), else the [values].
typedef Ref = ({bool refuse, List<String?>? values});

/// JSON by `dart:convert`: an invalid document must be refused; a valid
/// one read exactly as [jsonDecode] reads it (or refused).
Ref _referenceJson(Uint8List bytes, List<List<String>> wanted) {
  Object? doc;
  try {
    doc = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    return (refuse: true, values: null);
  }
  final values = <String?>[];
  for (final w in wanted) {
    Object? cur = doc;
    var present = true;
    for (final part in w) {
      if (cur is Map && cur.containsKey(part)) {
        cur = cur[part];
      } else {
        present = false;
        break;
      }
    }
    if (!present) {
      values.add(null);
    } else if (cur is String) {
      values.add(cur);
    } else {
      return (refuse: true, values: null);
    }
  }
  return (refuse: false, values: values);
}

/// TOML, for a small line grammar (bare or quoted key parts without
/// escapes, plain strings and integers, comments): null when the file is
/// outside it; else TOML 1.0's reading, by a separate implementation (a
/// map of joined paths).
Ref? _referenceToml(Uint8List bytes, List<List<String>> wanted) {
  if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB) return null;
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    return (refuse: true, values: null); // TOML must be valid UTF-8
  }
  if (text.contains('\r')) return null;
  const implicit = 0, header = 1, dotted = 2, value = 3;
  final kinds = <String, int>{};
  final strings = <String, String?>{}; // null: a value that is no string
  var table = <String>[];
  String join(List<String> p) => p.join('\u0001');
  for (final line in text.split('\n')) {
    final l = _Line(line);
    l.ws();
    if (l.done || l.peek == '#') {
      if (!l.comment()) return null;
      continue;
    }
    if (l.peek == '[') {
      l.pos++;
      final parts = l.key();
      l.ws();
      if (parts == null || !l.eat(']') || !l.comment()) return null;
      for (var n = 1; n < parts.length; n++) {
        final k = join(parts.sublist(0, n));
        final kind = kinds[k];
        if (kind == null) {
          kinds[k] = implicit;
        } else if (kind == value) {
          return (refuse: true, values: null);
        }
      }
      final k = join(parts);
      final kind = kinds[k];
      if (kind == null || kind == implicit) {
        kinds[k] = header;
      } else {
        return (refuse: true, values: null);
      }
      table = parts;
      continue;
    }
    final parts = l.key();
    l.ws();
    if (parts == null || !l.eat('=')) return null;
    l.ws();
    final v = l.value();
    if (v == null || !l.comment()) return null;
    final full = [...table, ...parts];
    for (var n = table.length + 1; n < full.length; n++) {
      final k = join(full.sublist(0, n));
      final kind = kinds[k];
      if (kind == null) {
        kinds[k] = dotted;
      } else if (kind != dotted) {
        return (refuse: true, values: null);
      }
    }
    final k = join(full);
    if (kinds.containsKey(k)) return (refuse: true, values: null);
    kinds[k] = value;
    strings[k] = v.string;
  }
  final values = <String?>[];
  for (final w in wanted) {
    final k = join(w);
    if (!strings.containsKey(k)) {
      values.add(null);
    } else if (strings[k] == null) {
      return (refuse: true, values: null);
    } else {
      values.add(strings[k]);
    }
  }
  return (refuse: false, values: values);
}

/// One line of the reference grammar; methods return null/false when the
/// line is outside it.
class _Line {
  _Line(this.s);
  final String s;
  int pos = 0;

  bool get done => pos >= s.length;
  String get peek => s[pos];

  void ws() {
    while (!done && (peek == ' ' || peek == '\t')) {
      pos++;
    }
  }

  bool eat(String c) {
    if (done || peek != c) return false;
    pos++;
    return true;
  }

  static bool _plain(int c) => c >= 0x20 && c != 0x7F || c == 0x09;

  /// The rest is whitespace and an optional comment without control chars.
  bool comment() {
    ws();
    if (done) return true;
    if (peek != '#') return false;
    return s.codeUnits.skip(pos + 1).every(_plain);
  }

  /// A quoted part's text, without escapes; null if it has any.
  String? _quoted() {
    final q = peek;
    final end = s.indexOf(q, pos + 1);
    if (end < 0) return null;
    final body = s.substring(pos + 1, end);
    if (!body.codeUnits.every(_plain) || (q == '"' && body.contains('\\'))) {
      return null;
    }
    pos = end + 1;
    return body;
  }

  List<String>? key() {
    final parts = <String>[];
    while (true) {
      ws();
      if (done) return null;
      if (peek == '"' || peek == "'") {
        final part = _quoted();
        if (part == null) return null;
        parts.add(part);
      } else {
        final m = RegExp('[A-Za-z0-9_-]+').matchAsPrefix(s, pos);
        if (m == null) return null;
        parts.add(m[0]!);
        pos = m.end;
      }
      ws();
      if (!eat('.')) return parts;
    }
  }

  ({String? string})? value() {
    if (done) return null;
    if (peek == '"' || peek == "'") {
      final v = _quoted();
      return v == null ? null : (string: v);
    }
    final m = RegExp('(0|[1-9][0-9]*)(?![0-9A-Za-z_.:+-])')
        .matchAsPrefix(s, pos);
    if (m == null) return null;
    pos = m.end;
    return (string: null);
  }
}
