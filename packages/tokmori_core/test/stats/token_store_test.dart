import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:tokmori_core/src/stats/line_reader.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../support/temp_tree.dart';

String claude(
  String id, {
  int input = 10,
  int output = 5,
  String cwd = r'C:\w\alpha',
  String ts = '2026-12-01T01:00:00Z',
  String model = 'claude-opus-5-5',
  bool withRequest = true,
}) => jsonEncode({
  'type': 'assistant',
  'timestamp': ts,
  'cwd': cwd,
  if (withRequest) 'requestId': 'req_$id',
  'message': {
    'id': 'msg_$id',
    'model': model,
    'content': [
      {'type': 'text', 'text': 'hello'},
    ],
    'usage': {'input_tokens': input, 'output_tokens': output},
  },
});

String codexCount(
  int total,
  int last, {
  String? ts = '2026-12-01T02:00:00Z',
  int cached = 0,
  int written = 0,
}) => jsonEncode({
  'timestamp': ?ts,
  'type': 'event_msg',
  'payload': {
    'type': 'token_count',
    'info': {
      'total_token_usage': {'input_tokens': total, 'output_tokens': 0},
      'last_token_usage': {
        'input_tokens': last,
        'cached_input_tokens': cached,
        'cache_write_input_tokens': written,
        'output_tokens': 0,
      },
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
  late String home;
  late String claudeDir;
  late String codexDir;
  late String archiveDir;
  late TokenScanner scanner;

  TokenScanner scannerWith({int chunkSize = 1 << 20}) => TokenScanner(
    roots: [
      LogRoot(ProviderId.claude, claudeDir),
      LogRoot(ProviderId.codex, codexDir),
      LogRoot(ProviderId.codex, archiveDir),
    ],
    prices: defaultPriceTable,
    home: home,
    chunkSize: chunkSize,
  );

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('tokmori_stats_');
    home = p.join(tmp.path, 'Users', 'kim.minsu');
    claudeDir = p.join(home, '.claude', 'projects');
    codexDir = p.join(home, '.codex', 'sessions');
    archiveDir = p.join(home, '.codex', 'archived_sessions');
    Directory(p.join(claudeDir, 'proj', 'sess', 'subagents'))
        .createSync(recursive: true);
    Directory(p.join(codexDir, '2026', '12', '01')).createSync(recursive: true);
    Directory(archiveDir).createSync(recursive: true);
    scanner = scannerWith();
  });
  tearDown(() => deleteTempTree(tmp));

  TokenStore fresh() =>
      TokenStore(variantRules: defaultPriceTable.variantRulesVersion);
  int total(TokenStore s, [ProviderId? only]) => s
      .merged()
      .entries
      .where((e) => only == null || e.key.provider == only)
      .fold(0, (a, e) => a + e.value.total);
  File write(String path, String text, {FileMode mode = FileMode.write}) =>
      File(path)..writeAsStringSync(text, mode: mode);
  String rollout(String dir) =>
      p.join(dir, 'rollout-2026-12-01T00-00-00-0193abcd-aaaa.jsonl');

  test('reads nested folders and counts each Claude request once', () {
    final main = p.join(claudeDir, 'proj', 'sess.jsonl');
    write(main, '${claude('a')}\n${claude('a')}\n${claude('b', input: 100)}\n');
    write(p.join(claudeDir, 'proj', 'resumed.jsonl'), '${claude('a')}\n');
    write(
      p.join(claudeDir, 'proj', 'sess', 'subagents', 'agent-1.jsonl'),
      '${claude('c', input: 1000)}\n',
    );
    final s = fresh();
    final r = scanner.scan(s);
    expect(r.files, 3);
    expect(total(s), 15 + 105 + 1005);
    expect(scanner.scan(s).bytesRead, 0);
    expect(total(s), 1125);
  });

  test('a request with and without its request id counts once', () {
    write(
      p.join(claudeDir, 'proj', 'a.jsonl'),
      '${claude('m')}\n${claude('m', withRequest: false)}\n',
    );
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 15);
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
    write(f, '${claude('4', input: 2)}\n${claude('5', input: 2)}\n');
    scanner.scan(s);
    expect(total(s), 14);
  });

  test('a replacement with the same first bytes is noticed too', () {
    final f = p.join(claudeDir, 'proj', 'same-head.jsonl');
    final first = claude('h');
    write(f, '$first\n${claude('old', input: 100)}\n');
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 15 + 105);
    // Same start, same length so far, different record before the offset.
    write(f, '$first\n${claude('new', input: 200)}\n');
    scanner.scan(s);
    expect(total(s), 15 + 205);
  });

  test('a replaced Claude file does not lose requests copied elsewhere', () {
    final a = p.join(claudeDir, 'proj', 'a.jsonl');
    final b = p.join(claudeDir, 'proj', 'b.jsonl');
    write(a, '${claude('x', input: 100)}\n');
    write(b, '${claude('x', input: 100)}\n');
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 105);
    write(a, '${claude('y', input: 1)}\n');
    scanner.scan(s);
    // x (still in b) and y, each once.
    expect(total(s), 105 + 6);
  });

  test('a file that cannot be read right now keeps what was counted', () {
    final f = p.join(claudeDir, 'proj', 'locked.jsonl');
    write(f, '${claude('l')}\n');
    final s = fresh();
    scanner.scan(s);
    final raf = File(f).openSync(mode: FileMode.append);
    raf.lockSync(FileLock.exclusive);
    try {
      scanner.scan(s);
      expect(total(s), 15);
    } finally {
      raf.unlockSync();
      raf.closeSync();
    }
    write(f, '${claude('m')}\n', mode: FileMode.append);
    scanner.scan(s);
    expect(total(s), 30);
  }, testOn: 'windows');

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
    final f = rollout(p.join(codexDir, '2026', '12', '01'));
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
    final k = s.merged().keys.single;
    expect(k.model, 'gpt-6-sol');
    expect(s.projects[k.project]!.leaf, 'beta');
    write(
      f,
      '${codexCount(130, 30)}\n${codexCount(150, 20)}\n',
      mode: FileMode.append,
    );
    scanner.scan(s);
    expect(total(s, ProviderId.codex), 150);
  });

  test('Codex: a session moved to the archive is not counted twice', () {
    final f = rollout(p.join(codexDir, '2026', '12', '01'));
    write(
      f,
      '${codexTurn('gpt-6-sol', r'C:\w\beta')}\n${codexCount(100, 100)}\n',
    );
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 100);
    final moved = rollout(archiveDir);
    File(f).renameSync(moved);
    scanner.scan(s);
    expect(total(s), 100);
    write(moved, '${codexCount(160, 60)}\n', mode: FileMode.append);
    scanner.scan(s);
    expect(total(s), 160);
    // Still the session's project after the move and a saved store.
    expect(s.merged().keys.map((k) => k.project).toSet().length, 1);
  });

  test('Codex: a broken event does not hide a good one with its total', () {
    final f = rollout(p.join(codexDir, '2026', '12', '01'));
    write(
      f,
      '${[codexTurn('gpt-6-sol', r'C:\w\beta'), codexCount(50, 50, ts: null), codexCount(50, 50)].join('\n')}\n',
    );
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 50);
  });

  test('Codex: fields in another order are still read', () {
    final f = rollout(p.join(codexDir, '2026', '12', '01'));
    final reordered = jsonEncode({
      'payload': {
        'info': {
          'last_token_usage': {'input_tokens': 7},
          'total_token_usage': {'input_tokens': 7},
        },
        'pad': 'p' * 400,
        'type': 'token_count',
      },
      'timestamp': '2026-12-01T02:00:00Z',
      'type': 'event_msg',
    });
    write(f, '$reordered\n');
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 7);
  });

  test('Codex: cached input and cache writes are parts of input', () {
    final f = rollout(p.join(codexDir, '2026', '12', '01'));
    write(
      f,
      '${codexTurn('gpt-6-sol', r'C:\w\beta')}\n'
      '${codexCount(1000, 1000, cached: 600, written: 100)}\n',
    );
    final s = fresh();
    scanner.scan(s);
    final c = s.merged().values.single;
    expect(c, const TokenCounts(input: 300, cacheRead: 600, cacheWrite: 100));
    expect(
      defaultPriceTable
          .cost(ProviderId.codex, 'gpt-6-sol', PriceVariant.standard, c)
          .usd,
      closeTo((300 * 2 + 600 * 0.2 + 100 * 2.5) / 1e6, 1e-12),
    );
  });

  test('buckets by UTC hour, model, project and price variant', () {
    final f = p.join(claudeDir, 'proj', 'k.jsonl');
    write(
      f,
      [
        claude('1', ts: '2026-12-01T01:10:00Z'),
        claude('2', ts: '2026-12-01T01:50:00+09:00'),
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
    expect(m.length, 5);
    expect(m.keys.map((k) => k.hour).toSet(), {
      '2026-12-01T01',
      '2026-11-30T16',
      '2026-12-01T02',
    });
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
    expect(TokenStore.load(path, variantRules: 2).files, isEmpty);
    File(path).writeAsStringSync('{"v":2,"files":');
    expect(TokenStore.load(path, variantRules: 1).files, isEmpty);
    // Format 1 (paths as keys, local hours) is dropped and rebuilt.
    File(path).writeAsStringSync('{"v":1,"variantRules":1,"files":{}}');
    expect(TokenStore.load(path, variantRules: 1).files, isEmpty);
  });

  test('review A9: a scan that found nothing new does not rewrite the '
      'store', () {
    write(p.join(claudeDir, 'proj', 'a.jsonl'), '${claude('a')}\n');
    final path = p.join(tmp.path, 'stats', 'tokens.json');
    final first = fresh();
    scanner.scan(first);
    expect(first.saveIfChanged(path), isTrue);
    expect(first.saveIfChanged(path), isFalse);

    final loaded = TokenStore.load(path, variantRules: 1);
    final stamp = DateTime(2020);
    File(path).setLastModifiedSync(stamp);
    scanner.scan(loaded);
    expect(loaded.saveIfChanged(path), isFalse);
    expect(File(path).lastModifiedSync(), stamp);

    write(p.join(claudeDir, 'proj', 'b.jsonl'), '${claude('b')}\n');
    scanner.scan(loaded);
    expect(loaded.saveIfChanged(path), isTrue);
    expect(total(TokenStore.load(path, variantRules: 1)), 30);
  });

  test('review A9: an unreadable store is always written', () {
    final path = p.join(tmp.path, 'stats', 'tokens.json');
    Directory(p.dirname(path)).createSync(recursive: true);
    File(path).writeAsStringSync('{"v":2,"files":');
    final s = TokenStore.load(path, variantRules: 1);
    expect(s.saveIfChanged(path), isTrue);
    expect(TokenStore.load(path, variantRules: 1).files, isEmpty);
    expect(File(path).readAsStringSync(), startsWith('{"v":2,'));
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

  test('a Codex scan cancelled halfway resumes from the saved store', () {
    final small = scannerWith(chunkSize: 300);
    final f = rollout(p.join(codexDir, '2026', '12', '01'));
    final lines = [codexTurn('gpt-6-sol', r'C:\w\beta')];
    for (var i = 1; i <= 100; i++) {
      lines.add(codexCount(i * 10, 10));
      lines.add(codexCount(i * 10, 10)); // a repeat, skipped
    }
    write(f, '${lines.join('\n')}\n');
    final path = p.join(tmp.path, 'stats', 'tokens.json');
    final s = fresh();
    var checks = 0;
    expect(
      () => small.scan(s, cancelled: () => ++checks > 20),
      throwsA(isA<ScanCancelled>()),
    );
    s.save(path);
    final loaded = TokenStore.load(path, variantRules: 1);
    expect(total(loaded), inExclusiveRange(0, 1000));
    small.scan(loaded);
    expect(total(loaded), 1000);
  });

  test('the store keeps no path, account or content, in keys or values', () {
    // A profile folder named like an e-mail address, and secrets in every
    // field the readers skip or check.
    home = p.join(tmp.path, 'Users', 'kim@example.com');
    claudeDir = p.join(home, '.claude', 'projects');
    codexDir = p.join(home, '.codex', 'sessions');
    archiveDir = p.join(home, '.codex', 'archived_sessions');
    final proj = p.join(claudeDir, 'C--Users-kim-example-com-secret-proj');
    Directory(proj).createSync(recursive: true);
    Directory(codexDir).createSync(recursive: true);
    const secrets = [
      'kim@example.com',
      'kim-example-com',
      'sk-ant-SECRET',
      'acct_123',
      'TOPSECRETPROMPT',
      'org-XYZ',
      'Users',
      'msg_s',
      'req_s',
      'rollout',
    ];
    write(
      p.join(proj, 'session-acct_123.jsonl'),
      '${jsonEncode({
        'type': 'assistant',
        'timestamp': '2026-12-01T01:00:00Z',
        'cwd': p.join(home, 'work', 'secret-proj'),
        'sessionId': 'acct_123',
        'userEmail': 'kim@example.com',
        'requestId': 'req_s',
        'message': {
          'id': 'msg_s',
          'model': 'claude-opus-5-5',
          'content': [
            {'type': 'text', 'text': 'TOPSECRETPROMPT sk-ant-SECRET'},
          ],
          'usage': {'input_tokens': 7, 'output_tokens': 1, 'note': 'org-XYZ'},
        },
      })}\n${jsonEncode({
        'type': 'assistant',
        'timestamp': '2026-12-01T01:00:00Z',
        'cwd': home,
        'requestId': 'req_t',
        'message': {
          'id': 'msg_t',
          'model': 'kim@example.com',
          'usage': {'input_tokens': 1},
        },
      })}\n',
    );
    write(
      p.join(codexDir, 'rollout-acct_123.jsonl'),
      [
        jsonEncode({
          'type': 'session_meta',
          'payload': {
            'cwd': r'C:\kim@example.com',
            'account': 'acct_123',
            'instructions': 'TOPSECRETPROMPT',
          },
        }),
        jsonEncode({
          'type': 'turn_context',
          'payload': {'model': 'sk-ant-SECRET key', 'user': 'kim@example.com'},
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
    scanner = scannerWith();
    final s = fresh();
    scanner.scan(s);
    expect(total(s), 18);
    final path = p.join(tmp.path, 'stats', 'tokens.json');
    s.save(path);
    final saved = File(path).readAsStringSync();
    for (final x in secrets) {
      expect(saved.toLowerCase(), isNot(contains(x.toLowerCase())), reason: x);
    }
    // Every key and every string value is a known word, a model id, a
    // folder name, an hour or a hash.
    final strings = <String>{};
    void walk(Object? o) {
      if (o is String) strings.add(o);
      if (o is List) o.forEach(walk);
      if (o is Map) {
        for (final e in o.entries) {
          walk(e.key);
          walk(e.value);
        }
      }
    }

    walk(jsonDecode(saved));
    const words = {
      'v',
      'variantRules',
      'files',
      'projects',
      'p',
      'off',
      'head',
      'headLen',
      'tail',
      'tailLen',
      'gone',
      'ids',
      'codex',
      'b',
      'model',
      'project',
      'total',
      'claude',
      'claude-opus-5-5',
      'unknown',
      '',
      'work',
      'secret-proj',
      '홈 폴더',
      '프로젝트',
    };
    for (final x in strings) {
      expect(
        words.contains(x) ||
            RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}$').hasMatch(x) ||
            RegExp(r'^[0-9a-f]{16,64}$').hasMatch(x),
        isTrue,
        reason: x,
      );
    }
    final infos = s.projects.values.toList();
    expect(infos.map((i) => i.leaf), containsAll(['secret-proj', '홈 폴더']));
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

    test('a line over the limit ending in the last chunk is skipped', () {
      final f = File(p.join(tmp.path, 'm.txt'))
        ..writeAsStringSync('${'k' * 50}\nok\n');
      final raf = f.openSync();
      final got = <String>[];
      readLines(
        raf,
        0,
        f.lengthSync(),
        wanted: (_) => true,
        onLine: (l) => got.add(utf8.decode(l)),
        chunkSize: 4096,
        maxLine: 20,
      );
      raf.closeSync();
      expect(got, ['ok']);
    });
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
}
