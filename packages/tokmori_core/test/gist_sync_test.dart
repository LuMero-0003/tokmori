import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/helpers.dart';

const id = '0123456789abcdef0123456789abcdef';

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

    test('create: a secret gist, the body on stdin', () async {
      final r = await client(out('$id\n')).create('{"주간":1}');
      expect((r as GistOk).id, id);
      final c = calls.single;
      expect(c.executable, 'gh');
      expect(c.args.take(3), ['api', '--hostname', 'github.com']);
      expect(c.args, containsAllInOrder(['--method', 'POST', 'gists']));
      expect(c.args, containsAllInOrder(['--input', '-']));
      expect(c.args.join(' '), isNot(contains('주간')));
      expect(c.stdin, isNot(contains('주')), reason: 'plain ASCII');
      expect(jsonDecode(c.stdin!), {
        'description': gistDescription,
        'public': false,
        'files': {
          'tokenmori.json': {'content': '{"주간":1}'},
        },
      });
      expect(c.environment, isNull);
    });

    test('update and delete name the gist, and print nothing', () async {
      final ok = client(out(''));
      expect(((await ok.update(id, '{}')) as GistOk).id, id);
      expect(((await ok.delete(id)) as GistOk).id, id);
      expect(
        calls[0].args,
        containsAllInOrder(['--method', 'PATCH', 'gists/$id', '--silent']),
      );
      expect(jsonDecode(calls[0].stdin!), {
        'files': {
          'tokenmori.json': {'content': '{}'},
        },
      });
      expect(
        calls[1].args,
        containsAllInOrder(['--method', 'DELETE', 'gists/$id', '--silent']),
      );
      expect(calls[1].stdin, isNull);
      expect(calls[1].args, isNot(contains('--input')));
    });

    test('an id that is not one is never put on a command line', () async {
      final c = GistClient(run: neverRun);
      expect(() => c.update('../user', '{}'), throwsArgumentError);
      expect(() => c.delete('--help'), throwsArgumentError);
      expect(neverRunCalls, 0);
    });

    test('gets only the variables gh needs', () async {
      await client(out(id)).create('{}');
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
        'GH_TOKEN',
        'GH_CONFIG_DIR',
        'GITHUB_TOKEN',
        'XDG_CONFIG_HOME',
        'DO_NOT_TRACK',
      ]) {
        expect(keep(name), isTrue, reason: name);
      }
      for (final name in [
        'ANTHROPIC_API_KEY',
        'OPENAI_API_KEY',
        'DEEPSEEK_API_KEY',
        openCodeGoKeyVariable,
        'USERNAME',
        'GHOST',
        'MY_GH_TOKEN',
      ]) {
        expect(keep(name), isFalse, reason: name);
      }
    });

    group('failures', () {
      Future<GistFailure> reason(
        ProcessOutput o, {
        bool create = false,
      }) async => switch (await (create
          ? client(o).create('{}')
          : client(o).update(id, '{}'))) {
        GistFailed(:final reason) => reason,
        GistOk() => fail('ok'),
      };

      test('no gh', () async {
        final c = GistClient(
          run: fakeRunner(calls, (_) async => throw ExecutableNotFound('gh')),
        );
        expect(
          (await c.create('{}') as GistFailed).reason,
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
          (await c.create('{}') as GistFailed).reason,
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

      test('results never carry gh output', () async {
        final r = await client(failed('gh: someone@example.com (HTTP 418)'))
            .create('{}');
        expect('$r', isNot(contains('example.com')));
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
