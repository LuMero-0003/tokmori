import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/helpers.dart';

const id = '0123456789abcdef0123456789abcdef';
const marker = 'a0b1c2d3a0b1c2d3a0b1c2d3a0b1c2d3';

String payload(String marker, {String extra = ''}) =>
    jsonEncode({'version': 1, 'marker': marker, 'x': extra});

class _Written implements Stdout {
  String text = '';
  @override
  void write(Object? object) => text += '$object';
  @override
  void writeln([Object? object = '']) => text += '$object\n';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Every request goes through fakes: the real `gh` and GitHub are never
/// asked.
void main() {
  group('link code', () {
    test('round trip, and the bare id', () {
      expect(syncLink(id), 'tokenmori://link?g=$id');
      expect(gistIdFromLink(syncLink(id)), id);
      expect(gistIdFromLink('  $id\n'), id);
      expect(gistIdFromLink(id.toUpperCase()), id);
      expect(gistIdFromLink('TOKENMORI://link?g=${id.toUpperCase()}'), id);
    });

    test('anything else is no link', () {
      for (final text in [
        '',
        'abc',
        '$id/../../user',
        '../$id',
        'g' * 32,
        '0' * 19,
        '0' * 65,
        'https://gist.github.com/$id',
        'https://evil.example/link?g=$id',
        'tokenmori://other?g=$id',
        'tokenmori://link',
        'tokenmori://link?g=',
        'tokenmori://link?g=%zz',
        'tokenmori://link:99999999/?g=$id',
      ]) {
        expect(gistIdFromLink(text), isNull, reason: text);
      }
    });
  });

  group('GistClient', () {
    late List<RunCall> calls;
    setUp(() => calls = []);

    GistClient client(ProcessOutput answer) =>
        GistClient(run: fakeRunner(calls, (_) async => answer));

    ProcessOutput failed(String stderr, {int code = 1, String stdout = ''}) =>
        ProcessOutput(exitCode: code, stdout: stdout, stderr: stderr);

    /// A Gist as `gh api … --jq` prints it.
    String gist({
      String gid = id,
      Object? public = false,
      Object? description = gistDescription,
      String mark = marker,
      List<Map<String, Object?>>? files,
    }) => jsonEncode({
      'id': gid,
      'public': public,
      'description': description,
      'files':
          files ??
          [
            {
              'filename': 'tokenmori.json',
              'truncated': false,
              'content': payload(mark),
            },
          ],
    });

    test('a marker is 128 random bits', () {
      expect(isGistMarker(newGistMarker()), isTrue);
      expect(newGistMarker(), isNot(newGistMarker()));
      for (final bad in ['', 'x' * 32, 'a' * 31, 'A' * 32]) {
        expect(isGistMarker(bad), isFalse);
      }
    });

    test('create: a secret gist, the body on stdin', () async {
      final text = payload(marker, extra: '주간');
      final r = await client(
        out(
          gist(
            files: [
              {
                'filename': 'tokenmori.json',
                'truncated': false,
                'content': text,
              },
            ],
          ),
        ),
      ).create(text, marker: marker);
      expect((r as GistOwn).id, id);
      final c = calls.single;
      expect(c.executable, 'gh');
      expect(c.args.take(3), ['api', '--hostname', 'github.com']);
      expect(c.args, containsAllInOrder(['--method', 'POST', 'gists']));
      expect(c.args, containsAllInOrder(['--input', '-']));
      expect(c.args.join(' '), isNot(contains('주간')));
      expect(c.args.join(' '), isNot(contains('"')), reason: 'no quoting');
      expect(c.stdin, isNot(contains('주')), reason: 'plain ASCII');
      expect(jsonDecode(c.stdin!), {
        'description': gistDescription,
        'public': false,
        'files': {
          'tokenmori.json': {'content': text},
        },
      });
      expect(c.environment, {
        'GH_PROMPT_DISABLED': '1',
        'GH_NO_UPDATE_NOTIFIER': '1',
      });
    });

    test('created, but the answer is not our Gist: not known which', () async {
      for (final answer in [
        '',
        id,
        'see $id',
        gist(gid: 'x'),
        gist(public: true),
        gist(mark: 'f' * 32),
      ]) {
        final r = await client(out(answer))
            .create(payload(marker), marker: marker);
        expect((r as GistFailed).reason, GistFailure.unknown, reason: answer);
      }
    });

    test('each update and deletion looks at the gist first', () async {
      final ok = client(out(gist()));
      for (var i = 0; i < 2; i++) {
        expect(
          await ok.update(
            id,
            marker: marker,
            payload: payload(marker),
            wanted: () => true,
          ),
          isA<GistDone>(),
        );
      }
      expect(await ok.delete(id, marker: marker), isA<GistDone>());
      expect(calls, hasLength(6));
      for (final i in [0, 2, 4]) {
        expect(
          calls[i].args,
          containsAllInOrder(['--method', 'GET', 'gists/$id']),
        );
      }
      expect(
        calls[1].args,
        containsAllInOrder(['--method', 'PATCH', 'gists/$id', '--silent']),
      );
      expect(jsonDecode(calls[1].stdin!), {
        'files': {
          'tokenmori.json': {'content': payload(marker)},
        },
      });
      expect(calls[3].args, contains('PATCH'));
      expect(
        calls[5].args,
        containsAllInOrder(['--method', 'DELETE', 'gists/$id', '--silent']),
      );
      expect(calls[5].stdin, isNull);
      expect(calls[5].args, isNot(contains('--input')));
    });

    test(
      'an update not wanted any more after the look writes nothing',
      () async {
        final r = await client(out(gist())).update(
          id,
          marker: marker,
          payload: payload(marker),
          wanted: () {
            expect(calls, hasLength(1));
            return false;
          },
        );
        expect(r, isA<GistUnwanted>());
        expect(calls.single.args, contains('GET'));
      },
    );

    test('another gist, even the user\'s own, is refused', () async {
      final file = {
        'filename': 'tokenmori.json',
        'truncated': false,
        'content': payload(marker),
      };
      for (final (why, answer) in [
        ('another id', gist(gid: 'f' * 32)),
        ('public', gist(public: true)),
        ('no visibility', gist(public: null)),
        ('description', gist(description: 'my notes')),
        ('marker', gist(mark: 'f' * 32)),
        ('no file', gist(files: [])),
        (
          'other file',
          gist(
            files: [
              {...file, 'filename': 'a.txt'},
            ],
          ),
        ),
        (
          'one more file',
          gist(
            files: [
              file,
              {...file, 'filename': 'a.txt'},
            ],
          ),
        ),
        (
          'cut off',
          gist(
            files: [
              {...file, 'truncated': true},
            ],
          ),
        ),
        (
          'not json',
          gist(
            files: [
              {...file, 'content': '{{{'},
            ],
          ),
        ),
        (
          'marker of another type',
          gist(
            files: [
              {...file, 'content': '{"marker":["$marker"]}'},
            ],
          ),
        ),
        ('output cut off', '${gist().substring(0, 60)}\n[tokmori] output'),
        ('nothing', ''),
      ]) {
        final c = client(out(answer));
        for (final r in [
          await c.verify(id, marker),
          await c.update(
            id,
            marker: marker,
            payload: payload(marker),
            wanted: () => true,
          ),
          await c.delete(id, marker: marker),
        ]) {
          expect((r as GistFailed).reason, GistFailure.notOurs, reason: why);
        }
        expect(calls.every((c) => c.args.contains('GET')), isTrue);
      }
    });

    test('finding the gist of a creation whose answer was lost', () async {
      const other = 'ffffffffffffffffffffffffffffffff';
      String page(List<List<Object?>> gists, {int? n}) =>
          jsonEncode({'n': n ?? gists.length, 'gists': gists});
      List<Object?> row(String gid, {Object? desc = gistDescription}) => [
        gid,
        false,
        desc,
        ['tokenmori.json'],
      ];
      GistClient asked(Map<String, String> answers) => GistClient(
        run: fakeRunner(calls, (c) async {
          final page = c.args.where((a) => a.startsWith('page='));
          final path = c.args[c.args.indexOf('--method') + 2] + page.join();
          return out(answers[path] ?? fail('asked for $path'));
        }),
      );
      // On the second page, next to a link of another PC.
      final found = await asked({
        'gistspage=1': page([
          [
            other,
            true,
            gistDescription,
            ['tokenmori.json'],
          ],
          row('1' * 32, desc: 'notes'),
        ], n: 100),
        'gistspage=2': page([row(other), row(id)], n: 2),
        'gists/$other': gist(gid: other, mark: 'e' * 32),
        'gists/$id': gist(),
      }).find(marker);
      expect((found as GistOwn).id, id);
      expect(found.content, payload(marker));
      expect(calls.every((c) => c.args.contains('GET')), isTrue);

      final file = {
        'filename': 'tokenmori.json',
        'truncated': false,
        'content': payload(marker),
      };
      for (final (why, answers) in <(String, Map<String, String>)>[
        ('none', {'gistspage=1': page([])}),
        (
          "only another link's",
          {
            'gistspage=1': page([row(other)]),
            'gists/$other': gist(gid: other, mark: 'e' * 32),
          },
        ),
        (
          'two with the marker',
          {
            'gistspage=1': page([row(id), row(other)]),
            'gists/$id': gist(),
            'gists/$other': gist(gid: other),
          },
        ),
        (
          'the second on a later page',
          {
            'gistspage=1': page([row(id)], n: 100),
            'gistspage=2': page([row(other)], n: 1),
            'gists/$id': gist(),
            'gists/$other': gist(gid: other),
          },
        ),
        (
          'one next to it is cut off',
          {
            'gistspage=1': page([row(id), row(other)]),
            'gists/$id': gist(),
            'gists/$other': gist(
              gid: other,
              files: [
                {...file, 'truncated': true},
              ],
            ),
          },
        ),
        (
          'one next to it has no marker',
          {
            'gistspage=1': page([row(id), row(other)]),
            'gists/$id': gist(),
            'gists/$other': gist(
              gid: other,
              files: [
                {...file, 'content': '{}'},
              ],
            ),
          },
        ),
        (
          'the answer about one says nothing',
          {
            'gistspage=1': page([row(id), row(other)]),
            'gists/$id': gist(),
            'gists/$other': '',
          },
        ),
        (
          'more pages than are read',
          {
            for (var i = 1; i <= 10; i++)
              'gistspage=$i': page([if (i == 1) row(id)], n: 100),
            'gists/$id': gist(),
          },
        ),
        ('a list that cannot be read', {'gistspage=1': 'nope'}),
        (
          'a row that cannot be read',
          {
            'gistspage=1': page([
              row(id),
              [5, false, gistDescription, <String>[]],
            ]),
            'gists/$id': gist(),
          },
        ),
      ]) {
        expect(
          await asked(answers).find(marker),
          const GistFailed(GistFailure.unconfirmed),
          reason: why,
        );
      }
    });

    test('an id that is not one is never put on a command line', () async {
      final c = GistClient(run: neverRun);
      expect(() => c.verify('../user', marker), throwsArgumentError);
      expect(() => c.verify('--help', marker), throwsArgumentError);
      expect(() => c.delete('--help', marker: marker), throwsArgumentError);
      expect(neverRunCalls, 0);
    });

    test('gets only the variables gh needs, no token', () async {
      await client(out('')).verify(id, marker);
      final keep = calls.single.keepVariable!;
      for (final name in [
        'PATH',
        'Path',
        'SystemRoot',
        'USERPROFILE',
        'APPDATA',
        'LOCALAPPDATA',
        'TEMP',
        'TMP',
        'HOMEDRIVE',
        'HOMEPATH',
        'https_proxy',
        'NO_PROXY',
        'GH_CONFIG_DIR',
        'XDG_CONFIG_HOME',
        'DO_NOT_TRACK',
      ]) {
        expect(keep(name), isTrue, reason: name);
      }
      for (final name in [
        'GH_TOKEN',
        'gh_token',
        'GITHUB_TOKEN',
        'GH_ENTERPRISE_TOKEN',
        'GITHUB_ENTERPRISE_TOKEN',
        'GH_DEBUG',
        'GH_HOST',
        'GH_REPO',
        'GITHUB_ACTIONS',
        'ANTHROPIC_API_KEY',
        'OPENAI_API_KEY',
        'DEEPSEEK_API_KEY',
        openCodeGoKeyVariable,
        'USERNAME',
        'GHOST',
      ]) {
        expect(keep(name), isFalse, reason: name);
      }
    });

    group('failures', () {
      Future<GistFailure> reason(
        ProcessOutput o, {
        bool create = false,
      }) async => switch (await (create
          ? client(o).create(payload(marker), marker: marker)
          : client(o).verify(id, marker))) {
        GistFailed(:final reason) => reason,
        _ => fail('ok'),
      };

      test('no gh', () async {
        final c = GistClient(
          run: fakeRunner(calls, (_) async => throw ExecutableNotFound('gh')),
        );
        expect(
          (await c.create('{}', marker: marker) as GistFailed).reason,
          GistFailure.ghMissing,
        );
      });

      test('gh cannot be started', () async {
        final c = GistClient(
          run: fakeRunner(
            calls,
            (_) async => throw const ProcessException('gh', [], 'denied', 5),
          ),
        );
        expect(
          (await c.create('{}', marker: marker) as GistFailed).reason,
          GistFailure.unknown,
        );
      });

      test('not signed in', () async {
        // gh help exit-codes: 4 = requires authentication.
        expect(
          await reason(failed('To get started with GitHub CLI…', code: 4)),
          GistFailure.notLoggedIn,
        );
        expect(
          await reason(failed('gh: Bad credentials (HTTP 401)\n')),
          GistFailure.notLoggedIn,
        );
      });

      test('no gist scope', () async {
        const hint =
            'gh: This API operation needs the "gist" scope. To request it, '
            'run:  gh auth refresh -h github.com -s gist\n';
        for (final create in [true, false]) {
          expect(
            await reason(
              failed('gh: Not Found (HTTP 404)\n$hint'),
              create: create,
            ),
            GistFailure.missingScope,
          );
        }
        // Creating has nothing that could be gone.
        expect(
          await reason(failed('gh: Not Found (HTTP 404)\n'), create: true),
          GistFailure.missingScope,
        );
        expect(
          await reason(
            failed(
              'gh: Resource not accessible by personal access token '
              '(HTTP 403)\n',
            ),
          ),
          GistFailure.missingScope,
        );
      });

      test('gone', () async {
        expect(
          await reason(failed('gh: Not Found (HTTP 404)\n')),
          GistFailure.gone,
        );
        expect(await reason(failed('gh: HTTP 404\n')), GistFailure.gone);
      });

      test('rate limited', () async {
        expect(
          await reason(
            failed('gh: API rate limit exceeded for user ID 1. (HTTP 403)\n'),
          ),
          GistFailure.rateLimited,
        );
        expect(
          await reason(
            failed('gh: You have exceeded a secondary rate limit (HTTP 403)'),
          ),
          GistFailure.rateLimited,
        );
        expect(
          await reason(failed('gh: slow down (HTTP 429)')),
          GistFailure.rateLimited,
        );
      });

      test('network', () async {
        for (final o in [
          failed(
            'error connecting to api.github.com\n'
            'check your internet connection or https://githubstatus.com\n',
          ),
          failed(
            'Patch "https://api.github.com/gists/$id": dial tcp: '
            'connectex: No connection could be made\n',
          ),
          failed('gh: HTTP 502\n'),
          const ProcessOutput(
            exitCode: -1,
            stdout: '',
            stderr: '',
            timedOut: true,
          ),
        ]) {
          expect(await reason(o), GistFailure.network, reason: o.stderr);
        }
      });

      test('anything not recognised is unknown', () async {
        for (final o in [
          failed(''),
          failed('unknown flag: --hostname'),
          failed('gh: Validation Failed (HTTP 422)'),
          failed('gh: Forbidden (HTTP 403)'),
        ]) {
          expect(await reason(o), GistFailure.unknown, reason: o.stderr);
        }
        // Created, but which one is not known.
        expect(await reason(out(''), create: true), GistFailure.unknown);
      });

      test('a failure is one of a closed set, nothing else', () async {
        // The type holds an enum value alone: no text can be carried.
        final type = RegExp(
          r'class GistFailed .*?\n}',
          dotAll: true,
        ).firstMatch(File('lib/src/gist_sync.dart').readAsStringSync())![0]!;
        expect(
          [for (final m in RegExp(r'final .*;').allMatches(type)) m[0]],
          ['final GistFailure reason;'],
        );
        // Nor is any written anywhere.
        final written = _Written();
        final r = await IOOverrides.runZoned(
          () => runZoned(
            () => client(
              failed(
                'gh: someone@example.com (HTTP 418)',
                stdout: 'someone@example.com',
              ),
            ).verify(id, marker),
            zoneSpecification: ZoneSpecification(
              print: (_, _, _, line) => written.write(line),
            ),
          ),
          stdout: () => written,
          stderr: () => written,
        );
        expect(r, const GistFailed(GistFailure.unknown));
        expect('$r', isNot(contains('someone')));
        expect(written.text, isEmpty);
      });
    });
  });

  group('GistReader', () {
    late List<http.BaseRequest> asked;
    setUp(() => asked = []);

    GistReader reader(
      FutureOr<http.Response> Function(http.Request r) answer, {
      DateTime? now,
    }) => GistReader(
      client: MockClient((r) async {
        asked.add(r);
        return answer(r);
      }),
      clock: () => now ?? DateTime.utc(2026, 12, 24),
    );

    http.Response gist(
      Object? files, {
      Map<String, String> headers = const {},
    }) => http.Response.bytes(
      utf8.encode(
        jsonEncode({
          'files': files,
          'owner': {'login': 'x'},
        }),
      ),
      200,
      headers: {'content-type': 'application/json; charset=utf-8', ...headers},
    );

    test('reads the file, without credentials or redirects', () async {
      final r = await reader(
        (_) => gist(
          {
            'tokenmori.json': {'content': '{"주간":1}', 'truncated': false},
          },
          headers: {'etag': 'W/"abc"'},
        ),
      ).read(id);
      expect((r as GistContent).text, '{"주간":1}');
      expect(r.etag, 'W/"abc"');
      final q = asked.single;
      expect(q.method, 'GET');
      expect('${q.url}', 'https://api.github.com/gists/$id');
      expect(q.followRedirects, isFalse);
      final names = q.headers.keys.map((k) => k.toLowerCase());
      expect(names, isNot(contains('authorization')));
      expect(names, isNot(contains('if-none-match')));
    });

    test('asks with the etag; 304 is not modified', () async {
      final r = await reader((_) => http.Response('', 304))
          .read(id, etag: 'W/"abc"');
      expect(r, isA<GistNotModified>());
      expect(asked.single.headers['If-None-Match'], 'W/"abc"');
    });

    test('304 to a question without an etag says nothing', () async {
      final r = await reader((_) => http.Response('', 304)).read(id);
      expect((r as GistReadFailed).reason, GistFailure.unknown);
    });

    test('an id that is not one is never asked for', () async {
      expect(
        () => GistReader(client: noHttp()).read('../user'),
        throwsArgumentError,
      );
      expect(noHttpCalls, 0);
    });

    Future<GistReadFailed> failure(http.Response res, {DateTime? now}) async =>
        await reader((_) => res, now: now).read(id) as GistReadFailed;

    test('gone', () async {
      expect((await failure(http.Response('', 404))).reason, GistFailure.gone);
      expect((await failure(http.Response('', 410))).reason, GistFailure.gone);
    });

    test('rate limited: how long, from either header', () async {
      final now = DateTime.utc(2026, 12, 24, 10);
      final reset =
          now.add(const Duration(minutes: 20)).millisecondsSinceEpoch ~/ 1000;
      var f = await failure(
        http.Response(
          '',
          403,
          headers: {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset': '$reset',
          },
        ),
        now: now,
      );
      expect(f.reason, GistFailure.rateLimited);
      expect(f.retryAfter, const Duration(minutes: 20));
      f = await failure(
        http.Response('', 403, headers: {'retry-after': '90'}),
        now: now,
      );
      expect(f.reason, GistFailure.rateLimited);
      expect(f.retryAfter, const Duration(seconds: 90));
      f = await failure(http.Response('', 429), now: now);
      expect(f.reason, GistFailure.rateLimited);
      expect(f.retryAfter, isNull);
      f = await failure(
        http.Response(
          '',
          429,
          headers: {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset': '${reset + 999999}',
          },
        ),
        now: now,
      );
      expect(f.retryAfter, const Duration(hours: 1), reason: 'capped');
      f = await failure(
        http.Response('', 403, headers: {'x-ratelimit-remaining': '12'}),
        now: now,
      );
      expect(f.reason, GistFailure.unknown);
    });

    test('network, server trouble and a stalled answer', () async {
      final broken = GistReader(
        client: MockClient((_) async => throw http.ClientException('no')),
      );
      expect(
        (await broken.read(id) as GistReadFailed).reason,
        GistFailure.network,
      );
      expect(
        (await failure(http.Response('', 503))).reason,
        GistFailure.network,
      );
      final hanging = HangingClient();
      final r = await GistReader(
        client: hanging,
        timeout: const Duration(milliseconds: 20),
      ).read(id);
      expect((r as GistReadFailed).reason, GistFailure.network);
      expect(hanging.aborted, 1);
    });

    test('a redirect is not followed', () async {
      final f = await failure(
        http.Response('', 302, headers: {'location': 'https://evil.example/'}),
      );
      expect(f.reason, GistFailure.unknown);
      expect(asked, hasLength(1));
    });

    test('an answer without our file, or too large, is unknown', () async {
      for (final res in [
        gist(null),
        gist({
          'other.json': {'content': '{}'},
        }),
        gist({
          'tokenmori.json': {'content': 3},
        }),
        gist({
          'tokenmori.json': {'content': '{', 'truncated': true},
        }),
        http.Response('[]', 200),
        http.Response('{{{', 200),
        http.Response('x' * (GistReader.maxBytes + 1), 200),
      ]) {
        expect((await failure(res)).reason, GistFailure.unknown);
      }
    });

    test('an etag that could not be sent back is dropped', () async {
      final r = await reader(
        (_) => gist(
          {
            'tokenmori.json': {'content': '{}'},
          },
          headers: {'etag': '"${'a' * 300}"'},
        ),
      ).read(id);
      expect((r as GistContent).etag, isNull);
    });
  });
}
