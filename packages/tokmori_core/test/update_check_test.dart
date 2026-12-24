import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  group('compareVersions', () {
    test('numeric, not lexical', () {
      expect(compareVersions('v1.2.10', '1.2.9'), greaterThan(0));
    });
    test('build metadata is ignored', () {
      expect(compareVersions('1.0.0', '1.0.0+3'), 0);
    });
    test('missing parts count as zero', () {
      expect(compareVersions('0.9', '1.0.0'), lessThan(0));
      expect(compareVersions('1.0', '1.0.0'), 0);
    });
    test('pre-release sorts before release', () {
      expect(compareVersions('1.0.0-beta', '1.0.0'), lessThan(0));
    });
  });

  final releaseJson = {
    'tag_name': 'v1.2.0',
    'body': '고친 것들',
    'assets': [
      {
        'name': 'tokenmori-1.2.0-windows-x64.zip',
        'browser_download_url':
            'https://github.com/o/r/releases/download/v1.2.0/'
            'tokenmori-1.2.0-windows-x64.zip',
        'size': 1234,
      },
      {
        'name': 'SHA256SUMS.txt',
        'browser_download_url':
            'https://github.com/o/r/releases/download/v1.2.0/SHA256SUMS.txt',
        'size': 80,
      },
      {'name': 'still uploading'},
    ],
  };

  test('fetchLatestRelease parses the GitHub response', () async {
    late http.Request seen;
    final client = MockClient((req) async {
      seen = req;
      return http.Response.bytes(utf8.encode(jsonEncode(releaseJson)), 200);
    });
    final r = await fetchLatestRelease(client, owner: 'o', repo: 'r');
    expect(
      seen.url.toString(),
      'https://api.github.com/repos/o/r/releases/latest',
    );
    expect(r, isNotNull);
    expect(r!.version, '1.2.0');
    expect(r.notes, '고친 것들');
    expect(r.assets.length, 2);
    expect(
      r.assets.first.url,
      Uri.parse(
        'https://github.com/o/r/releases/download/v1.2.0/'
        'tokenmori-1.2.0-windows-x64.zip',
      ),
    );
    expect(r.assets.first.size, 1234);
  });

  test(
    'fetchLatestRelease returns null on 404, 403, garbage, network error',
    () async {
      for (final client in [
        MockClient((_) async => http.Response('nope', 404)),
        MockClient((_) async => http.Response('rate', 403)),
        MockClient((_) async => http.Response('not json', 200)),
        MockClient((_) async => throw http.ClientException('offline')),
      ]) {
        expect(await fetchLatestRelease(client, owner: 'o', repo: 'r'), isNull);
      }
    },
  );

  test(
    'settings A14: a failed check says why; no release is not a failure',
    () async {
      Future<Object?> outcome(MockClient c) async {
        try {
          return await checkLatestRelease(
            c,
            owner: 'o',
            repo: 'r',
            timeout: const Duration(milliseconds: 50),
          );
        } on ReleaseCheckException catch (e) {
          return (e.kind, e.statusCode);
        }
      }

      expect(
        await outcome(MockClient((_) async => http.Response('nope', 404))),
        isNull,
      );
      expect(
        await outcome(MockClient((_) async => http.Response('rate', 403))),
        (ReleaseCheckFailure.rateLimited, 403),
      );
      expect(
        await outcome(MockClient((_) async => http.Response('rate', 429))),
        (ReleaseCheckFailure.rateLimited, 429),
      );
      expect(await outcome(MockClient((_) async => http.Response('x', 502))), (
        ReleaseCheckFailure.server,
        502,
      ));
      expect(
        await outcome(MockClient((_) async => http.Response('not json', 200))),
        (ReleaseCheckFailure.badResponse, null),
      );
      expect(
        await outcome(
          MockClient((_) async => throw http.ClientException('offline')),
        ),
        (ReleaseCheckFailure.network, null),
      );
      expect(
        await outcome(
          MockClient((_) async {
            await Future<void>.delayed(const Duration(seconds: 1));
            return http.Response('{}', 200);
          }),
        ),
        (ReleaseCheckFailure.timeout, null),
      );
      final ok = await outcome(
        MockClient(
          (_) async =>
              http.Response.bytes(utf8.encode(jsonEncode(releaseJson)), 200),
        ),
      );
      expect((ok! as ReleaseInfo).version, '1.2.0');
      // The message names neither the address nor the body.
      const e = ReleaseCheckException(ReleaseCheckFailure.server, 502);
      expect(e.toString(), isNot(contains('github')));
    },
  );

  test(
    'review 0.3.5 #3: TLS and other transport errors are a failed check',
    () async {
      for (final error in <Object>[
        const HandshakeException('bad certificate'),
        const SocketException('reset'),
        const HttpException('closed'),
      ]) {
        final c = MockClient((_) async => throw error);
        await expectLater(
          checkLatestRelease(c, owner: 'o', repo: 'r'),
          throwsA(
            isA<ReleaseCheckException>().having(
              (e) => e.kind,
              'kind',
              ReleaseCheckFailure.network,
            ),
          ),
          reason: '${error.runtimeType}',
        );
      }
    },
  );

  test(
    'review 0.3.5 #8: an answer without a usable tag is no conclusion',
    () async {
      for (final body in [
        <String, Object?>{},
        {...releaseJson, 'tag_name': 'nightly'},
      ]) {
        final c = MockClient(
          (_) async => http.Response.bytes(utf8.encode(jsonEncode(body)), 200),
        );
        await expectLater(
          checkLatestRelease(c, owner: 'o', repo: 'r'),
          throwsA(
            isA<ReleaseCheckException>().having(
              (e) => e.kind,
              'kind',
              ReleaseCheckFailure.badResponse,
            ),
          ),
        );
      }
    },
  );

  group('bounded, for the phone', () {
    Future<Object?> outcome(
      FutureOr<http.StreamedResponse> Function(http.BaseRequest r) answer,
    ) async {
      try {
        return await checkLatestReleaseBounded(
          MockClient.streaming((r, _) async => answer(r)),
          owner: 'o',
          repo: 'r',
          now: DateTime.utc(2026, 12, 24),
          timeout: const Duration(milliseconds: 50),
          maxBytes: 4096,
        );
      } on ReleaseCheckException catch (e) {
        return (e.kind, e.statusCode, e.retryAfter);
      }
    }

    http.StreamedResponse answer(
      int code, [
      String body = '',
      Map<String, String> headers = const {},
    ]) => http.StreamedResponse(
      Stream.value(utf8.encode(body)),
      code,
      headers: headers,
    );

    test('reads the release, and asks one host only', () async {
      late http.BaseRequest asked;
      final r = await outcome((q) {
        asked = q;
        return answer(200, jsonEncode(releaseJson));
      });
      expect((r as ReleaseInfo).version, '1.2.0');
      expect(asked.followRedirects, isFalse);
      expect(asked.url.host, 'api.github.com');
      expect(
        await outcome((_) => answer(302, '', {'location': 'https://x/'})),
        (ReleaseCheckFailure.server, 302, null),
      );
      expect(await outcome((_) => answer(404)), isNull);
    });

    test('too large, damaged or without a version is no conclusion', () async {
      const bad = (ReleaseCheckFailure.badResponse, null, null);
      expect(await outcome((_) => answer(200, 'x' * 4097)), bad);
      expect(await outcome((_) => answer(200, '[]')), bad);
      expect(await outcome((_) => answer(200, '{"tag_name":5}')), bad);
    });

    test('a rate limit says how long; no answer is told apart', () async {
      expect(await outcome((_) => answer(429, '', {'retry-after': '90'})), (
        ReleaseCheckFailure.rateLimited,
        429,
        const Duration(seconds: 90),
      ));
      final reset = DateTime.utc(2026, 12, 24, 0, 10).millisecondsSinceEpoch;
      expect(
        await outcome(
          (_) => answer(403, '', {
            'x-ratelimit-remaining': '0',
            'x-ratelimit-reset': '${reset ~/ 1000}',
          }),
        ),
        (ReleaseCheckFailure.rateLimited, 403, const Duration(minutes: 10)),
      );
      expect(await outcome((_) => answer(403)), (
        ReleaseCheckFailure.server,
        403,
        null,
      ));
      expect(await outcome((_) => throw http.ClientException('offline')), (
        ReleaseCheckFailure.network,
        null,
        null,
      ));
      expect(await outcome((_) => Completer<http.StreamedResponse>().future), (
        ReleaseCheckFailure.timeout,
        null,
        null,
      ));
    });
  });

  test('assetNamed matches the whole name only', () {
    final r = ReleaseInfo(
      version: '1.2.0',
      notes: '',
      assets: [
        ReleaseAsset(
          name: 'evil-tokenmori-1.2.0-windows-x64.zip',
          url: Uri.parse('https://x/e'),
          size: 2,
        ),
        ReleaseAsset(
          name: 'tokenmori-1.2.0-windows-x64.zip',
          url: Uri.parse('https://x/z'),
          size: 2,
        ),
      ],
    );
    expect(
      assetNamed(r, 'tokenmori-1.2.0-windows-x64.zip')!.url,
      Uri.parse('https://x/z'),
    );
    expect(assetNamed(r, 'SHA256SUMS.txt'), isNull);
  });

  group('release validation', () {
    test('parseReleaseVersion accepts only x.y.z with an optional v', () {
      expect(parseReleaseVersion('v1.2.3'), '1.2.3');
      expect(parseReleaseVersion('1.2.3'), '1.2.3');
      expect(parseReleaseVersion('v01.02.003'), '1.2.3');
      for (final bad in [
        '1.2',
        '1.2.3.4',
        '1.2.3-beta',
        '1.2.3+4',
        ' 1.2.3',
        r'1.2.3\..\x',
        '1.2.3&calc',
        'v1.2.3/..',
        '',
      ]) {
        expect(parseReleaseVersion(bad), isNull, reason: bad);
      }
    });

    Future<ReleaseInfo?> fetchWith(Map<String, Object?> json) =>
        fetchLatestRelease(
          MockClient(
            (_) async =>
                http.Response.bytes(utf8.encode(jsonEncode(json)), 200),
          ),
          owner: 'o',
          repo: 'r',
        );

    test('a release with a bad tag is ignored', () async {
      expect(await fetchWith({...releaseJson, 'tag_name': 'v1.2.0&x'}), isNull);
      expect(await fetchWith({...releaseJson, 'tag_name': '1.2'}), isNull);
    });

    test('an asset is at its own place on GitHub, or it is none', () {
      bool ok(String u) => isAllowedAssetUrl(
        Uri.parse(u),
        owner: 'LuMero-0003',
        repo: 'tokmori',
        tag: 'v1.0.0',
        name: 'a.zip',
      );
      const at = 'https://github.com/LuMero-0003/tokmori/releases/download';
      expect(ok('$at/v1.0.0/a.zip'), isTrue);
      expect(
        ok(
          'https://github.com/lumero-0003/TOKMORI/releases/download/v1.0.0/a.zip',
        ),
        isTrue,
      );
      for (final bad in [
        '$at/v1.0.1/a.zip',
        '$at/V1.0.0/a.zip',
        '$at/v1.0.0/b.zip',
        '$at/v1.0.0/A.zip',
        '$at/v1.0.0/x/a.zip',
        '$at/v1.0.0/a.zip/',
        '$at/v1.0.0/a.zip?x=1',
        '$at/v1.0.0/a.zip#x',
        '$at/v1.0.0',
        '$at/v1.0.0%2Fa.zip',
        'http://github.com/LuMero-0003/tokmori/releases/download/v1.0.0/a.zip',
        'https://github.com:8443/LuMero-0003/tokmori/releases/download/v1.0.0/a.zip',
        'https://evil.com/LuMero-0003/tokmori/releases/download/v1.0.0/a.zip',
        'https://github.com.evil.com/LuMero-0003/tokmori/releases/download/v1.0.0/a.zip',
        'https://u:p@github.com/LuMero-0003/tokmori/releases/download/v1.0.0/a.zip',
        'https://github.com/other/tokmori/releases/download/v1.0.0/a.zip',
        'https://github.com/LuMero-0003/tokmori/archive/v1.0.0.zip',
        'https://api.github.com/repos/LuMero-0003/tokmori/releases/assets/1',
      ]) {
        expect(ok(bad), isFalse, reason: bad);
      }
    });

    test(
      'review 0.4.1 #1: a release with an odd asset is no conclusion',
      () async {
        const at = 'https://github.com/o/r/releases/download';
        final whole = releaseJson['assets'] as List;
        Map<String, Object?> asset(
          String name,
          String url, [
          Object? size = 5,
        ]) => {'name': name, 'browser_download_url': url, 'size': ?size};
        Future<List<String>?> names(Map<String, Object?> json) async {
          final r = await fetchWith({...releaseJson, ...json});
          return r == null ? null : [for (final a in r.assets) a.name];
        }

        final both = ['tokenmori-1.2.0-windows-x64.zip', 'SHA256SUMS.txt'];
        expect(await names({'draft': false, 'prerelease': false}), both);
        // Still uploading: left out, not odd.
        expect(
          await names({
            'assets': [
              ...whole,
              asset('nosize.zip', '$at/v1.2.0/nosize.zip', null),
              asset('empty.zip', '$at/v1.2.0/empty.zip', 0),
            ],
          }),
          both,
        );
        for (final odd in <Map<String, Object?>>[
          {'draft': true},
          {'prerelease': true},
          {'prerelease': 'x'},
          {'assets': null},
          {'assets': <String, Object?>{}},
          for (final a in <Object?>[
            5,
            null,
            {'name': 5},
            whole.first,
            {'name': 'SHA256SUMS.txt'},
            asset(
              'x.zip',
              'https://evil.com/o/r/releases/download/v1.2.0/x.zip',
            ),
            asset('x.zip', '$at/v1.2.0/y.zip'),
            asset('x.zip', '$at/v1.1.0/x.zip'),
            asset(
              'x.zip',
              'https://github.com/o/s/releases/download/v1.2.0/x.zip',
            ),
            asset('x.zip', '::'),
          ])
            {
              'assets': [...whole, a],
            },
        ]) {
          expect(await names(odd), isNull, reason: '$odd');
        }
      },
    );

    test('redirect targets', () {
      final asked = Uri.parse('https://github.com/o/r/releases/download/v1/a');
      bool ok(String u) => isAllowedRedirectUrl(Uri.parse(u), asked: asked);
      for (final good in [
        'https://objects.githubusercontent.com/x',
        // As GitHub answers for a release's file.
        'https://release-assets.githubusercontent.com/github-production-release-asset/1/2-3?sp=r&sv=2018-11-09&sig=x%3D&jwt=a.b.c&response-content-disposition=attachment%3B%20filename%3Da',
        'https://github.com/o/r/releases/download/v1/a',
        'https://github.com/O/R/releases/download/v1/a',
      ]) {
        expect(ok(good), isTrue, reason: good);
      }
      for (final bad in [
        'https://github.com/o/s/releases/download/v1/a',
        'https://github.com/o/r/releases/download/v2/a',
        'https://github.com/o/r/releases/download/v1/b',
        'https://github.com/login',
        'http://objects.githubusercontent.com/x',
        'https://evil.githubusercontent.com/x',
        'https://objects.githubusercontent.com:444/x',
        'file:///C:/x',
      ]) {
        expect(ok(bad), isFalse, reason: bad);
      }
    });
  });

  group('downloadHashed', () {
    final asset = Uri.parse(
      'https://github.com/o/r/releases/download/v1/a.zip',
    );
    const abc =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

    Future<(String, List<int>)> run(
      MockClient client, {
      int maxBytes = 100,
      int? expectedBytes,
      Duration idleTimeout = const Duration(seconds: 60),
      Duration deadline = const Duration(minutes: 30),
    }) async {
      final got = <int>[];
      final hash = await downloadHashed(
        client,
        asset,
        got.addAll,
        maxBytes: maxBytes,
        expectedBytes: expectedBytes,
        idleTimeout: idleTimeout,
        deadline: deadline,
      );
      return (hash, got);
    }

    test('follows allowed redirects and hashes the body', () async {
      final seen = <Uri>[];
      final client = MockClient((req) async {
        seen.add(req.url);
        expect(req.followRedirects, isFalse);
        if (req.url.host == 'github.com') {
          return http.Response(
            '',
            302,
            headers: {
              'location':
                  'https://release-assets.githubusercontent.com/asset/1?sig=x',
            },
          );
        }
        return http.Response('abc', 200);
      });
      final (hash, body) = await run(client, expectedBytes: 3);
      expect(hash, abc);
      expect(utf8.decode(body), 'abc');
      expect(seen.last.host, 'release-assets.githubusercontent.com');
    });

    test('refuses a redirect to another host', () async {
      final client = MockClient(
        (_) async => http.Response(
          '',
          302,
          headers: {'location': 'https://evil.example/a.zip'},
        ),
      );
      await expectLater(
        run(client),
        throwsA(
          isA<DownloadException>().having(
            (e) => e.kind,
            'kind',
            DownloadFailure.redirect,
          ),
        ),
      );
    });

    test('refuses a redirect to another file on GitHub', () async {
      final seen = <Uri>[];
      final client = MockClient((req) async {
        seen.add(req.url);
        return http.Response(
          '',
          302,
          headers: {'location': '/o/other/releases/download/v1/a.zip'},
        );
      });
      await expectLater(
        run(client),
        throwsA(
          isA<DownloadException>().having(
            (e) => e.kind,
            'kind',
            DownloadFailure.redirect,
          ),
        ),
      );
      expect(seen, [asset]);
    });

    test('stops after too many redirects', () async {
      var n = 0;
      final client = MockClient((_) async {
        n++;
        return http.Response(
          '',
          301,
          headers: {'location': 'https://objects.githubusercontent.com/$n'},
        );
      });
      await expectLater(run(client), throwsA(isA<DownloadException>()));
      expect(n, 6);
    });

    test('size limits and declared size', () async {
      final big = MockClient((_) async => http.Response('x' * 101, 200));
      await expectLater(
        run(big),
        throwsA(
          isA<DownloadException>().having(
            (e) => e.kind,
            'kind',
            DownloadFailure.tooLarge,
          ),
        ),
      );
      final short = MockClient((_) async => http.Response('abc', 200));
      await expectLater(
        run(short, expectedBytes: 4),
        throwsA(
          isA<DownloadException>().having(
            (e) => e.kind,
            'kind',
            DownloadFailure.size,
          ),
        ),
      );
      await expectLater(
        run(short, maxBytes: 10, expectedBytes: 11),
        throwsA(isA<DownloadException>()),
      );
    });

    Matcher fails(DownloadFailure kind) =>
        throwsA(isA<DownloadException>().having((e) => e.kind, 'kind', kind));

    /// A body that goes on until it is cancelled ([ended]).
    http.StreamedResponse endless(
      int code, {
      required void Function() ended,
      Map<String, String> headers = const {},
      int? contentLength,
      Duration? every,
    }) {
      Timer? timer;
      final body = StreamController<List<int>>(
        onCancel: () {
          timer?.cancel();
          ended();
        },
      );
      if (every != null) timer = Timer.periodic(every, (_) => body.add([1]));
      return http.StreamedResponse(
        body.stream,
        code,
        headers: headers,
        contentLength: contentLength,
      );
    }

    test(
      'review 0.4.1 #5: the body of a redirect or an error is not waited for',
      () async {
        var ended = 0;
        await expectLater(
          run(
            MockClient.streaming(
              (_, _) async => endless(404, ended: () => ended++),
            ),
          ),
          fails(DownloadFailure.status),
        );
        expect(ended, 1);
        final (hash, _) = await run(
          MockClient.streaming(
            (r, _) async => r.url == asset
                ? endless(
                    302,
                    ended: () => ended++,
                    headers: {
                      'location': 'https://objects.githubusercontent.com/1',
                    },
                  )
                : http.StreamedResponse(Stream.value(utf8.encode('abc')), 200),
          ),
        );
        expect(hash, abc);
        expect(ended, 2);
        await expectLater(
          run(
            MockClient.streaming(
              (_, _) async =>
                  endless(200, ended: () => ended++, contentLength: 101),
            ),
          ),
          fails(DownloadFailure.tooLarge),
        );
        expect(ended, 3);
      },
      timeout: const Timeout(Duration(seconds: 10)),
    );

    test(
      'review 0.4.1 #5: stalled, trickling and too long bodies end',
      () async {
        var ended = 0;
        MockClient client(Duration? every) => MockClient.streaming(
          (_, _) async => endless(200, ended: () => ended++, every: every),
        );
        await expectLater(
          run(client(null), idleTimeout: const Duration(milliseconds: 30)),
          fails(DownloadFailure.timeout),
        );
        expect(ended, 1);
        await expectLater(
          run(
            client(const Duration(milliseconds: 1)),
            maxBytes: 1 << 30,
            deadline: const Duration(milliseconds: 50),
          ),
          fails(DownloadFailure.timeout),
        );
        expect(ended, 2);
        // Not only at its end, which never comes.
        await expectLater(
          run(client(const Duration(milliseconds: 1)), expectedBytes: 3),
          fails(DownloadFailure.size),
        );
        expect(ended, 3);
      },
      timeout: const Timeout(Duration(seconds: 10)),
    );

    test('non-200 and network errors', () async {
      await expectLater(
        run(MockClient((_) async => http.Response('no', 404))),
        throwsA(
          isA<DownloadException>()
              .having((e) => e.kind, 'kind', DownloadFailure.status)
              .having((e) => e.statusCode, 'code', 404),
        ),
      );
      await expectLater(
        run(MockClient((_) async => throw http.ClientException('offline'))),
        throwsA(
          isA<DownloadException>().having(
            (e) => e.kind,
            'kind',
            DownloadFailure.network,
          ),
        ),
      );
    });
  });

  test('sha256For parses checksum lines', () {
    final a = 'ab' * 32;
    final c = 'CD' * 32;
    final text =
        '$a  tokenmori-1.0.0-windows-x64.zip\n'
        '$c *other.zip\r\n'
        'ab12  short.zip\n';
    expect(sha256For(text, 'tokenmori-1.0.0-windows-x64.zip'), a);
    expect(sha256For(text, 'other.zip'), c.toLowerCase());
    expect(sha256For(text, 'short.zip'), isNull);
    expect(sha256For(text, 'missing.zip'), isNull);
  });

  test('review 0.4.1 #6: lines that disagree, or are not quite right', () {
    final a = 'ab' * 32;
    final b = 'cd' * 32;
    expect(sha256For('$a  x.apk\n$b  x.apk\n', 'x.apk'), isNull);
    expect(sha256For('$b  x.apk\n$a *x.apk\n', 'x.apk'), isNull);
    expect(sha256For('$a  x.apk\r\n${a.toUpperCase()} *x.apk', 'x.apk'), a);
    for (final odd in [
      '$a  x.apk ',
      '$a   x.apk',
      '$a x.apk',
      ' $a  x.apk',
      '$a\t x.apk',
      '$a  ./x.apk',
      '$a  X.apk',
      '${a}0  x.apk',
    ]) {
      expect(sha256For(odd, 'x.apk'), isNull, reason: odd);
    }
  });

  test('sha256For picks the zip line of a release with an installer', () {
    // dist\\SHA256SUMS.txt as tool/release_windows.ps1 writes it.
    final zip = '0a' * 32;
    final setup = '1b' * 32;
    final text =
        '$zip  tokenmori-0.1.4-windows-x64.zip\n'
        '$setup  tokenmori-0.1.4-setup.exe\n';
    expect(sha256For(text, 'tokenmori-0.1.4-windows-x64.zip'), zip);
    expect(sha256For(text, 'tokenmori-0.1.4-setup.exe'), setup);
    // In either order.
    final swapped = const LineSplitter().convert(text).reversed.join('\n');
    expect(sha256For(swapped, 'tokenmori-0.1.4-windows-x64.zip'), zip);
  });

  test('sha256OfStream', () async {
    expect(
      await sha256OfStream(
        Stream.fromIterable([utf8.encode('a'), utf8.encode('bc')]),
      ),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });

  test('verifySha256', () {
    const abc =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    expect(verifySha256(utf8.encode('abc'), abc), isTrue);
    expect(verifySha256(utf8.encode('abc'), abc.toUpperCase()), isTrue);
    expect(verifySha256(utf8.encode('abd'), abc), isFalse);
  });
}
