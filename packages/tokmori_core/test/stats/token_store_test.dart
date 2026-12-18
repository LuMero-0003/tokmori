import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/src/stats/line_reader.dart';
import 'package:tokmori_core/tokmori_core.dart';

String claude(
  String id, {
  int input = 10,
  int output = 5,
  String cwd = r'C:\w\alpha',
  String ts = '2026-12-01T01:00:00Z',
  String model = 'claude-opus-5-5',
}) => jsonEncode({
  'type': 'assistant',
  'timestamp': ts,
  'cwd': cwd,
  'requestId': 'req_$id',
  'message': {
    'id': 'msg_$id',
    'model': model,
    'content': [
      {'type': 'text', 'text': 'hello'},
    ],
    'usage': {'input_tokens': input, 'output_tokens': output},
  },
});

String codexCount(int total, int last, {String ts = '2026-12-01T02:00:00Z'}) =>
    jsonEncode({
      'timestamp': ts,
      'type': 'event_msg',
      'payload': {
        'type': 'token_count',
        'info': {
          'total_token_usage': {'input_tokens': total, 'output_tokens': 0},
          'last_token_usage': {'input_tokens': last, 'output_tokens': 0},
        },
      },
    });

String codexTurn(String model, String cwd) => jsonEncode({
  'timestamp': '2026-12-01T02:00:00Z',
  'type': 'turn_context',
  'payload': {'model': model, 'cwd': cwd},
});

void main() {
  late Directory tmp;
  late String claudeDir;
  late String codexDir;
  late TokenScanner scanner;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('tokmori_stats_');
    claudeDir = p.join(tmp.path, 'claude');
    codexDir = p.join(tmp.path, 'codex');
    Directory(p.join(claudeDir, 'proj', 'sess', 'subagents'))
        .createSync(recursive: true);
    Directory(p.join(codexDir, '2026', '12', '01')).createSync(recursive: true);
    scanner = TokenScanner(
      roots: [
        LogRoot(ProviderId.claude, claudeDir),
        LogRoot(ProviderId.codex, codexDir),
        LogRoot(ProviderId.codex, p.join(tmp.path, 'missing')),
      ],
      prices: defaultPriceTable,
      hourKey: (t) => t.toIso8601String().substring(0, 13),
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  TokenStore fresh() =>
      TokenStore(variantRules: defaultPriceTable.variantRulesVersion);
  int total(TokenStore s, [ProviderId? only]) => s
      .merged()
      .entries
      .where((e) => only == null || e.key.provider == only)
      .fold(0, (a, e) => a + e.value.total);
  File write(String path, String text, {FileMode mode = FileMode.write}) =>
      File(path)..writeAsStringSync(text, mode: mode);

  test('reads nested folders and counts each Claude request once', () {
    final main = p.join(claudeDir, 'proj', 'sess.jsonl');
    // One response split into two lines, then a second response.
    write(main, '${claude('a')}\n${claude('a')}\n${claude('b', input: 100)}\n');
    // A resumed session copying the first request, and a subagent.
    write(p.join(claudeDir, 'proj', 'resumed.jsonl'), '${claude('a')}\n');
    write(
      p.join(claudeDir, 'proj', 'sess', 'subagents', 'agent-1.jsonl'),
      '${claude('c', input: 1000)}\n',
    );
    final s = fresh();
    final r = scanner.scan(s);
    expect(r.files, 3);
    expect(total(s), 15 + 105 + 1005);
    // Nothing new: nothing read, nothing changes.
    expect(scanner.scan(s).bytesRead, 0);
    expect(total(s), 1125);
  });

  test('a line still being written is read once it is complete', () {
    final f = p.join(claudeDir, 'proj', 'live.jsonl');
    final line = claude('x');
    write(f, '${claude('w')}\n${line.substring(0, 20)}');
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 15);
    write(f, '${line.substring(20)}\r\n', mode: FileMode.append);
    scanner.scan(s);
    expect(total(s), 30);
  });

  test('a shrunk or replaced file is read again from the start', () {
    final f = p.join(claudeDir, 'proj', 'r.jsonl');
    write(f, '${claude('1')}\n${claude('2')}\n');
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 30);
    write(f, '${claude('3', input: 1)}\n');
    scanner.scan(s);
    expect(total(s), 6);
    // Same size or larger but different start: replaced, too.
    write(f, '${claude('4', input: 2)}\n${claude('5', input: 2)}\n');
    scanner.scan(s);
    expect(total(s), 14);
  });

  test('a deleted file keeps its totals', () {
    final f = p.join(claudeDir, 'proj', 'gone.jsonl');
    write(f, '${claude('g')}\n');
    final s = fresh();
    scanner.scan(s);
    File(f).deleteSync();
    scanner.scan(s);
    expect(total(s), 15);
  });

  test('Codex: deltas of changed totals, model and folder per turn', () {
    final f = p.join(codexDir, '2026', '12', '01', 'rollout.jsonl');
    final big = jsonEncode({
      'type': 'response_item',
      'payload': {'text': 'z' * (3 << 20)},
    });
    write(
      f,
      [
        codexTurn('gpt-6-sol', r'C:\w\beta'),
        codexCount(100, 100),
        big,
        codexCount(100, 100),
        codexCount(130, 30),
        '',
      ].join('\n'),
    );
    final s = fresh();
    scanner.scan(s);
    expect(total(s, ProviderId.codex), 130);
    final keys = s.merged().keys.toList();
    expect(keys.single.model, 'gpt-6-sol');
    expect(keys.single.project, r'C:\w\beta');
    // Appending continues with the saved total and model.
    write(
      f,
      '${codexCount(130, 30)}\n${codexCount(150, 20)}\n',
      mode: FileMode.append,
    );
    scanner.scan(s);
    expect(total(s, ProviderId.codex), 150);
  });

  test('buckets by hour, model, project and price variant', () {
    final f = p.join(claudeDir, 'proj', 'k.jsonl');
    write(
      f,
      [
        claude('1', ts: '2026-12-01T01:10:00Z'),
        claude('2', ts: '2026-12-01T01:50:00Z'),
        claude('3', ts: '2026-12-01T02:00:00Z'),
        claude('4', ts: '2026-12-01T02:00:00Z', cwd: r'C:\w\other'),
        claude(
          '5',
          ts: '2026-12-01T02:00:00Z',
          model: 'claude-haiku-5-5',
          input: 200000,
        ),
        '',
      ].join('\n'),
    );
    final s = fresh();
    scanner.scan(s);
    final m = s.merged();
    expect(m.length, 4);
    final first = m.entries.firstWhere((e) => e.key.hour == '2026-12-01T01');
    expect(first.value.total, 30);
    final haiku = m.keys.firstWhere((k) => k.model == 'claude-haiku-5-5');
    expect(haiku.variant, PriceVariant.long);
  });

  test('saves and loads; unreadable or old stores start over', () {
    write(p.join(claudeDir, 'proj', 'a.jsonl'), '${claude('a')}\n');
    final s = fresh();
    scanner.scan(s);
    final path = p.join(tmp.path, 'stats', 'tokens.json');
    s.save(path);
    expect(File('$path.tmp').existsSync(), isFalse);
    final loaded = TokenStore.load(path, variantRules: 1);
    expect(total(loaded), 15);
    expect(scanner.scan(loaded).bytesRead, 0);
    // Rules changed: rebuilt.
    expect(TokenStore.load(path, variantRules: 2).files, isEmpty);
    File(path).writeAsStringSync('{"v":1,"files":');
    expect(TokenStore.load(path, variantRules: 1).files, isEmpty);
    File(path).writeAsStringSync('{"v":99,"variantRules":1,"files":{}}');
    expect(TokenStore.load(path, variantRules: 1).files, isEmpty);
  });

  test('a scan can be cancelled and resumed', () {
    final f = p.join(claudeDir, 'proj', 'c.jsonl');
    write(f, List.generate(2000, (i) => claude('$i')).join('\n'));
    final s = fresh();
    expect(
      () => scanner.scan(s, cancelled: () => true),
      throwsA(isA<ScanCancelled>()),
    );
    scanner.scan(s);
    expect(total(s), 1999 * 15);
  });

  test('a scan cancelled halfway through a file counts nothing twice', () {
    final small = TokenScanner(
      roots: scanner.roots,
      prices: defaultPriceTable,
      chunkSize: 1000,
    );
    final f = p.join(claudeDir, 'proj', 'c.jsonl');
    write(f, '${List.generate(300, (i) => claude('$i')).join('\n')}\n');
    final s = fresh();
    var checks = 0;
    expect(
      () => small.scan(s, cancelled: () => ++checks > 20),
      throwsA(isA<ScanCancelled>()),
    );
    expect(total(s), greaterThan(0));
    expect(total(s), lessThan(300 * 15));
    small.scan(s);
    expect(total(s), 300 * 15);
  });

  test('only whitelisted values reach the saved store', () {
    const secrets = [
      'sk-ant-SECRET',
      'user@example.com',
      'acct_123',
      'TOPSECRETPROMPT',
      'org-XYZ',
    ];
    write(
      p.join(claudeDir, 'proj', 's.jsonl'),
      '${jsonEncode({
        'type': 'assistant',
        'timestamp': '2026-12-01T01:00:00Z',
        'cwd': r'C:\w\alpha',
        'sessionId': 'acct_123',
        'userEmail': 'user@example.com',
        'requestId': 'req_s',
        'message': {
          'id': 'msg_s',
          'model': 'claude-opus-5-5',
          'content': [
            {'type': 'text', 'text': 'TOPSECRETPROMPT sk-ant-SECRET'},
          ],
          'usage': {'input_tokens': 7, 'output_tokens': 1, 'note': 'org-XYZ'},
        },
      })}\n',
    );
    write(
      p.join(codexDir, '2026', '12', '01', 's.jsonl'),
      [
        jsonEncode({
          'type': 'session_meta',
          'payload': {
            'cwd': r'C:\w\beta',
            'account': 'acct_123',
            'instructions': 'TOPSECRETPROMPT',
          },
        }),
        jsonEncode({
          'type': 'turn_context',
          'payload': {'model': 'gpt-6-sol', 'user': 'user@example.com'},
        }),
        jsonEncode({
          'timestamp': '2026-12-01T02:00:00Z',
          'type': 'event_msg',
          'payload': {
            'type': 'token_count',
            'info': {
              'total_token_usage': {'input_tokens': 9},
              'last_token_usage': {
                'input_tokens': 9,
                'secret': 'sk-ant-SECRET',
              },
            },
            'rate_limits': {'plan': 'org-XYZ'},
          },
        }),
        '',
      ].join('\n'),
    );
    final s = fresh();
    scanner.scan(s);
    final path = p.join(tmp.path, 'stats', 'tokens.json');
    s.save(path);
    final saved = File(path).readAsStringSync();
    for (final x in secrets) {
      expect(saved, isNot(contains(x)));
    }
    expect(saved, isNot(contains('msg_s')));
    expect(saved, isNot(contains('req_s')));
    expect(total(s), 17);
    // Each stored string is a model, a folder, an hour or a hash.
    final strings = <String>{};
    void walk(Object? o) {
      if (o is String) strings.add(o);
      if (o is List) o.forEach(walk);
      if (o is Map) {
        o.values.forEach(walk);
      }
    }

    final j = jsonDecode(saved) as Map;
    walk((j['files'] as Map).values.toList());
    for (final x in strings) {
      expect(
        x == '' ||
            x == 'claude' ||
            x == 'codex' ||
            x == 'claude-opus-5-5' ||
            x == 'gpt-6-sol' ||
            x == r'C:\w\alpha' ||
            x == r'C:\w\beta' ||
            RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}$').hasMatch(x) ||
            RegExp(r'^[0-9a-f]{16,64}$').hasMatch(x),
        isTrue,
        reason: x,
      );
    }
  });

  test('finds logs nested past the Windows path length limit', () {
    var dir = p.join(claudeDir, 'proj');
    while (dir.length < 300) {
      dir = p.join(dir, 'a-rather-long-session-folder-name');
    }
    final extended = Platform.isWindows ? '\\\\?\\$dir' : dir;
    Directory(extended).createSync(recursive: true);
    File(p.join(extended, 'deep.jsonl')).writeAsStringSync('${claude('d')}\n');
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 15);
  });

  group('readLines', () {
    test('skips unwanted lines without keeping them, keeps CRLF out', () {
      final f = File(p.join(tmp.path, 'l.txt'))
        ..writeAsStringSync('keep 1\r\n${'drop' * 100000}\nkeep 2\npartial');
      final raf = f.openSync();
      final got = <String>[];
      final end = readLines(
        raf,
        0,
        f.lengthSync(),
        wanted: (h) => utf8.decode(h).startsWith('keep'),
        onLine: (Uint8List l) => got.add(utf8.decode(l)),
        chunkSize: 4096,
        headSize: 16,
      );
      raf.closeSync();
      expect(got, ['keep 1', 'keep 2']);
      expect(end, f.lengthSync() - 'partial'.length);
    });
  });
}
