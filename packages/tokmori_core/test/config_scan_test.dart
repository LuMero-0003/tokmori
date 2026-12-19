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
    test('a fake table inside a multi-line string is text, not config', () {
      // The case from the review: the real host is another service.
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
        ['https://other-provider.example', 'OTHER_PROVIDER_SECRET'],
      );
      expect(
        toml("""
notes = '''
[model_providers.deepseek]
base_url = "https://api.deepseek.com"
experimental_bearer_token = "fake"
'''
"""),
        [null, null],
      );
    });

    test('every string form, escapes and comments', () {
      expect(
        toml(r'''
# [model_providers.deepseek] in a comment
title = "a \"quoted\" [x] # not a comment"
lit = 'C:\path\[y]'
multi = """
one \
   two "" three"""""
mlit = """""" 
arr = [ "x]", 'y#', """z
]""", [1, 2], { a = "b" } ]  # trailing
date = 1979-05-27 07:32:00Z
n = +1_000
f = -inf
b = true

["model_providers" . deepseek]   # quoted part
base_url = "https://api.deepseek.com/"
experimental_bearer_token = "sk-\u0041\tB"
'''),
        ['https://api.deepseek.com/', 'sk-A\tB'],
      );
    });

    test('dotted keys name the same path as a table', () {
      expect(
        toml('''
model_providers.deepseek.base_url = "https://api.deepseek.com"
[model_providers.deepseek]
experimental_bearer_token = "k"
'''),
        ['https://api.deepseek.com', 'k'],
      );
      expect(
        toml('''
[model_providers]
deepseek.base_url = 'https://api.deepseek.com'
deepseek.experimental_bearer_token = 'k'
'''),
        ['https://api.deepseek.com', 'k'],
      );
    });

    test('CRLF line ends and a BOM', () {
      final text =
          '\uFEFF[model_providers.deepseek]\r\n'
          'base_url = "https://api.deepseek.com"\r\n'
          'experimental_bearer_token = """a\r\nb"""\r\n';
      expect(toml(text), ['https://api.deepseek.com', 'a\r\nb']);
    });

    test('anything not understood refuses the whole file', () {
      for (final bad in [
        // defined twice
        '[model_providers.deepseek]\nbase_url = "a"\nbase_url = "b"\n',
        '[model_providers.deepseek]\n[model_providers.deepseek]\n',
        '[model_providers.deepseek]\nbase_url = "a"\n'
            '[model_providers]\ndeepseek.base_url = "b"\n',
        // a wanted value that is no string, or inside an inline table
        '[model_providers.deepseek]\nbase_url = 1\n',
        'model_providers = { deepseek = { base_url = "a" } }\n',
        '[model_providers]\ndeepseek = { base_url = "a" }\n',
        // inside an array of tables
        '[[model_providers.deepseek]]\nbase_url = "a"\n',
        // a value extended later
        'model_providers = "x"\n[model_providers.deepseek]\n',
        // syntax
        'notes = """\nnever closed\n',
        'x = "unterminated\n',
        'x = hello\n',
        'x = "a" "b"\n',
        '[model_providers.deepseek\n',
        'x = "bad \\q escape"\n',
        'x = { a = 1,\n b = 2 }\n',
        'x = "a"\rbase_url = "b"\n',
        'x = """too many quotes""""""\n',
        'ключ = "x"\n',
      ]) {
        expect(toml(bad), isNull, reason: bad);
      }
    });

    test('a skipped string is never decoded', () {
      // Invalid UTF-8 inside the token: skipping it is fine, decoding it
      // (only when the token itself is wanted) refuses.
      final bytes = Uint8List.fromList([
        ...utf8.encode('[model_providers.deepseek]\n'),
        ...utf8.encode('base_url = "https://api.deepseek.com"\n'),
        ...utf8.encode('experimental_bearer_token = "sk-'),
        0xFF,
        0xFE,
        ...utf8.encode('"\n'),
      ]);
      expect(scanTomlStrings(bytes, const [base]), [
        'https://api.deepseek.com',
      ]);
      expect(scanTomlStrings(bytes, const [base, token]), isNull);
    });
  });

  group('JSON', () {
    const env = ['env', 'ANTHROPIC_BASE_URL'];
    const auth = ['env', 'ANTHROPIC_AUTH_TOKEN'];

    test('values at the wanted paths only', () {
      expect(
        json(
          r'{"model":"x","permissions":{"allow":["a\"}"]},'
          r'"env":{"ANTHROPIC_BASE_URL":"https:\/\/api.deepseek.com",'
          r'"ANTHROPIC_AUTH_TOKEN":"sk-\u00e9\ud83d\ude00","N":1.5e3}}',
          const [env, auth],
        ),
        ['https://api.deepseek.com', 'sk-é😀'],
      );
      expect(json('{"other":{"ANTHROPIC_BASE_URL":"x"}}', const [env]), [null]);
    });

    test('anything not understood refuses', () {
      for (final bad in [
        '{"env":{"ANTHROPIC_BASE_URL":"a","ANTHROPIC_BASE_URL":"b"}}',
        '{"env":{"ANTHROPIC_BASE_URL":"a"},"env":{}}',
        '{"env":{"ANTHROPIC_BASE_URL":1}}',
        '{"env":{"ANTHROPIC_BASE_URL":"a"}',
        '{"env":{}} x',
        '{"a":01}',
        "{'env':{}}",
        '{"a":"\\x"}',
        '${'[' * 70}${']' * 70}',
      ]) {
        expect(json(bad, const [env]), isNull, reason: bad);
      }
    });

    test('a skipped string is never decoded', () {
      final bytes = Uint8List.fromList([
        ...utf8.encode(
          '{"env":{"ANTHROPIC_BASE_URL":"https://api.deepseek.com",',
        ),
        ...utf8.encode('"ANTHROPIC_AUTH_TOKEN":"sk-'),
        0xFF,
        ...utf8.encode('"}}'),
      ]);
      expect(scanJsonStrings(bytes, const [env]), ['https://api.deepseek.com']);
      expect(scanJsonStrings(bytes, const [env, auth]), isNull);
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
