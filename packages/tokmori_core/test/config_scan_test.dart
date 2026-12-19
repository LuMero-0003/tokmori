import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

const base = ['model_providers', 'deepseek', 'base_url'];
const token = ['model_providers', 'deepseek', 'experimental_bearer_token'];

List<String?>? toml(
  String text, [
  List<List<String>> wanted = const [base, token],
]) => scanTomlStrings(Uint8List.fromList(utf8.encode(text)), wanted);

List<String?>? json(String text, List<List<String>> wanted) =>
    scanJsonStrings(Uint8List.fromList(utf8.encode(text)), wanted);

void main() {
  group('TOML', () {
    test('a multi-line string anywhere refuses the whole file', () {
      // The first review's case: a fake table inside a multi-line string.
      expect(
        toml('''
[model_providers.deepseek]
base_url = "https://other-provider.example"
experimental_bearer_token = "OTHER_PROVIDER_SECRET"

notes = """
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
"""
'''),
        isNull,
      );
      expect(
        toml("""
notes = '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "fake"
'''
"""),
        isNull,
      );
      // Even inside a comment or another string.
      expect(toml('# """\n'), isNull);
      expect(toml("x = \"a'''b\"\n"), isNull);
    });

    test('accepted forms: strings, escapes, comments, scalars', () {
      expect(
        toml(r'''
# [model_providers.deepseek] in a comment
title = "a \"quoted\" [x] # not a comment \u00e9 \U0001F600"
lit = 'C:\path\[y]'
empty = ""
arr = [ "x]", 'y#', [1, 2], { a = "b", c.d = 1 } ,
  # a comment in an array
  -1_000, ]  # trailing
date = 1979-05-27 07:32:00Z
odt = 1979-05-27T00:32:00.999999-07:00
ld = 1979-05-27
lt = 07:32:00
hex = 0xDEAD_beef
oct = 0o755
bin = 0b1101
n = +1_000
fl = 6.626e-34
f = -inf
nn = nan
b = true
opts = { timeout = 10, retry = { max = 3 } }

["model_providers" . deepseek]   # quoted part
base_url = "https://api.deepseek.com/"
experimental_bearer_token = 'sk-A_b.c~d'
'''),
        ['https://api.deepseek.com/', 'sk-A_b.c~d'],
      );
    });

    test('dotted keys name the same path as a table', () {
      expect(
        toml('''
[model_providers]
deepseek.base_url = 'https://api.deepseek.com'
deepseek.experimental_bearer_token = 'k'
'''),
        ['https://api.deepseek.com', 'k'],
      );
      expect(
        toml('''
model_providers.deepseek.base_url = "https://api.deepseek.com"
model_providers.deepseek.experimental_bearer_token = "k"
'''),
        ['https://api.deepseek.com', 'k'],
      );
      // A sub-table of a dotted table may still get a header (TOML 1.0).
      expect(
        toml('''
[model_providers]
deepseek.base_url = "https://api.deepseek.com"
[model_providers.deepseek.extra]
x = 1
'''),
        ['https://api.deepseek.com', null],
      );
    });

    test('CRLF line ends and a BOM at the start', () {
      final text =
          '\uFEFF[model_providers.deepseek]\r\n'
          'base_url = "https://api.deepseek.com"\r\n'
          'experimental_bearer_token = "ab"\r\n';
      expect(toml(text), ['https://api.deepseek.com', 'ab']);
    });

    test('anything outside the accepted subset refuses the whole file', () {
      for (final bad in [
        // defined twice, or redefined
        '[model_providers.deepseek]\nbase_url = "a"\nbase_url = "b"\n',
        '[model_providers.deepseek]\n[model_providers.deepseek]\n',
        '[model_providers.deepseek]\nbase_url = "a"\n'
            '[model_providers]\ndeepseek.base_url = "b"\n',
        '[a.b]\n[a]\nb.c = 1\n',
        '[a]\nb.c = 1\n[a.b]\n',
        'a = 1\na.b = 2\n',
        '[model_providers]\n"deepseek" = 1\n\'deepseek\' = 2\n',
        // a wanted value that is no plain string, or inside an inline table
        '[model_providers.deepseek]\nbase_url = 1\n',
        '[model_providers.deepseek]\nbase_url = "https://a b"\n',
        '[model_providers.deepseek]\nbase_url = "https:\\/\\/x"\n',
        '[model_providers.deepseek]\nbase_url = "\\u0068ttps://x"\n',
        '[model_providers.deepseek]\nbase_url = "https://\u00e9"\n',
        'model_providers = { deepseek = { base_url = "a" } }\n',
        '[model_providers]\ndeepseek = { base_url = "a" }\n',
        '[model_providers]\ndeepseek = ["a"]\n',
        // inside an array of tables
        '[[model_providers.deepseek]]\nbase_url = "a"\n',
        '[[model_providers]]\n',
        // a value extended later
        'model_providers = "x"\n[model_providers.deepseek]\n',
        // syntax
        'x = "unterminated\n',
        'x = hello\n',
        'x = "a" "b"\n',
        '[model_providers.deepseek\n',
        '[ [a] ]\n',
        'x = "bad \\q escape"\n',
        'x = "\\uD800"\n',
        'x = "\\U00110000"\n',
        'x = "\\uFEFF"\n',
        '"\\u0061" = 1\n',
        'x = { a = 1,\n b = 2 }\n',
        'x = { a = 1, }\n',
        'x = "a"\rbase_url = "b"\n',
        'x = 01\n',
        'x = 1__0\n',
        'x = 1_\n',
        'x = +0x1\n',
        'x = 1.\n',
        'x = .5\n',
        'x = 1e\n',
        'x = 1979-13-01\n',
        'x = 1979-05-27T25:00:00\n',
        'x = 07:32\n',
        'x = True\n',
        'ключ = "x"\n',
        // bytes
        'x = "a\u0000"\n',
        'x = 1 # \u0007\n',
        'x = "\u007F"\n',
        'x = "a" \uFEFF\n',
        // caps
        '${'a.' * 16}z = 1\n',
        'x = ${'[' * 20}${']' * 20}\n',
        '#\n' * 20001,
      ]) {
        expect(toml(bad), isNull, reason: bad);
      }
      for (final bytes in [
        [0x78, 0x20, 0x3D, 0x20, 0x22, 0xFF, 0x22], // x = "\xFF"
        [0x23, 0xC0, 0xAF], // overlong in a comment
        [0x23, 0xED, 0xA0, 0x80], // a surrogate in a comment
        [0x23, 0xE2, 0x82], // cut short
      ]) {
        expect(
          scanTomlStrings(Uint8List.fromList(bytes), const [base]),
          isNull,
          reason: '$bytes',
        );
      }
    });

    test('only wanted values become strings; others are only checked', () {
      // An escape in the token: skipping it is fine; taking it (only when
      // the token itself is wanted) refuses.
      const text = '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "sk-\\u00e9"
''';
      expect(toml(text, const [base]), ['https://api.deepseek.com']);
      expect(toml(text), isNull);
    });
  });

  group('JSON', () {
    const env = ['env', 'ANTHROPIC_BASE_URL'];
    const auth = ['env', 'ANTHROPIC_AUTH_TOKEN'];

    test('values at the wanted paths only', () {
      expect(
        json(
          r'{"model":"x","permissions":{"allow":["a\"}\u00e9\ud83d\ude00"]},'
          r'"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
          r'"ANTHROPIC_AUTH_TOKEN":"sk-1~2","N":-1.5e3,"T":[true,false,null]}}',
          const [env, auth],
        ),
        ['https://api.deepseek.com', 'sk-1~2'],
      );
      expect(json('{"other":{"ANTHROPIC_BASE_URL":"x"}}', const [env]), [null]);
      expect(json('\uFEFF{"env":{}}', const [env]), [null]);
    });

    test('anything outside the accepted subset refuses', () {
      for (final bad in [
        '{"env":{"ANTHROPIC_BASE_URL":"a","ANTHROPIC_BASE_URL":"b"}}',
        '{"env":{"ANTHROPIC_BASE_URL":"a"},"env":{}}',
        '{"env":{"X":1,"X":2}}',
        r'{"env":{},"\u0065nv":{}}',
        r'{"env":{"ANTHROPIC_BASE_URL":"a","ANTHROPIC_BASE\u005fURL":"b"}}',
        '{"env":{"ANTHROPIC_BASE_URL":1}}',
        r'{"env":{"ANTHROPIC_BASE_URL":"https:\/\/x"}}',
        '{"env":{"ANTHROPIC_BASE_URL":"a b"}}',
        '{"env":{"ANTHROPIC_BASE_URL":"\u00e9"}}',
        '{"env":{"ANTHROPIC_BASE_URL":"a"}',
        '{"env":{}} x',
        '{"a":01}',
        '{"a":-}',
        '{"a":1.}',
        '{"a":1e}',
        '{"a":+1}',
        "{'env':{}}",
        '{"a":"\\x"}',
        r'{"a":"\ud800"}',
        r'{"a":"\udc00"}',
        r'{"a":"\ufeff"}',
        '{"a":"\t"}',
        '{"a":"\u007F"}',
        '{"a":1}\u0000',
        '{"a":"\uFEFF"}',
        '${'[' * 18}${']' * 18}',
      ]) {
        expect(json(bad, const [env]), isNull, reason: bad);
      }
    });

    test('only wanted values become strings; others are only checked', () {
      const text =
          r'{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
          r'"ANTHROPIC_AUTH_TOKEN":"sk-\u00e9"}}';
      expect(json(text, const [env]), ['https://api.deepseek.com']);
      expect(json(text, const [env, auth]), isNull);
    });
  });

  group('second review, exact inputs', () {
    const env = ['env', 'ANTHROPIC_BASE_URL'];
    const auth = ['env', 'ANTHROPIC_AUTH_TOKEN'];

    test('C1: U+FEFF inside a key never selects another field', () {
      // A and B as escapes, then as the literal character.
      for (final bom in [r'\uFEFF', '\uFEFF']) {
        expect(
          json(
            '{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
            '"${bom}ANTHROPIC_AUTH_TOKEN":"OTHER_SECRET"}}',
            const [env, auth],
          ),
          isNull,
          reason: 'A $bom',
        );
        expect(
          json(
            '{"env":{"${bom}ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
            '"ANTHROPIC_AUTH_TOKEN":"OTHER_SECRET"}}',
            const [env, auth],
          ),
          isNull,
          reason: 'B $bom',
        );
        expect(
          toml(
            '[model_providers."${bom}deepseek"]\n'
            'base_url = "https://api.deepseek.com"\n'
            'experimental_bearer_token = "OTHER_SECRET"\n',
          ),
          isNull,
          reason: 'C $bom',
        );
        // A value that starts with U+FEFF is never changed.
        expect(
          toml(
            '[model_providers.deepseek]\n'
            'base_url = "https://api.deepseek.com"\n'
            'experimental_bearer_token = "${bom}KEY"\n',
          ),
          isNull,
          reason: 'value $bom',
        );
      }
    });

    test('I1-A: a dotted-key table redefined by a header', () {
      expect(
        toml('''
model_providers.deepseek.base_url = "https://api.deepseek.com"

[model_providers.deepseek]
experimental_bearer_token = "KEY"
'''),
        isNull,
      );
    });

    test('I1-B: invalid numbers', () {
      for (final n in ['1oops', '01']) {
        expect(
          toml('''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
n = $n
'''),
          isNull,
          reason: n,
        );
      }
    });

    test('I1-C: an invalid escape or byte in a skipped string', () {
      expect(
        toml(r'''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
notes = "\uD800"
'''),
        isNull,
      );
      final bytes = Uint8List.fromList([
        ...utf8.encode(
          '{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",'
          '"ANTHROPIC_AUTH_TOKEN":"KEY","NOTE":"',
        ),
        0xFF,
        ...utf8.encode('"}}'),
      ]);
      expect(scanJsonStrings(bytes, const [env, auth]), isNull);
    });

    test('I2: a 100000-part dotted key is refused quickly', () {
      final input = '${'a.' * 100000}z = 1\n';
      final watch = Stopwatch()..start();
      expect(toml(input), isNull);
      expect(watch.elapsedMilliseconds, lessThan(1000));
    });

    test('M3: an unrelated inline table is fine', () {
      expect(
        toml('''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "KEY"
options = { timeout = 10 }
'''),
        ['https://api.deepseek.com', 'KEY'],
      );
    });
  });

  test('files over the size cap are not read', () async {
    final dir = Directory.systemTemp.createTempSync('tokmori_cap_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final f = File(p.join(dir.path, 'big'))..writeAsBytesSync([1, 2, 3, 4]);
    expect(await readCappedBytes(f.path, cap: 3), isNull);
    expect(await readCappedBytes(f.path, cap: 4), [1, 2, 3, 4]);
    expect(await readCappedBytes(p.join(dir.path, 'missing')), isNull);
    expect(maxConfigBytes, 1 << 20);
  });
}
