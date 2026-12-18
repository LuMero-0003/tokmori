import 'dart:convert';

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
        'browser_download_url': 'https://example.com/z.zip',
        'size': 1234,
      },
      {
        'name': 'SHA256SUMS.txt',
        'browser_download_url': 'https://example.com/SHA256SUMS.txt',
        'size': 80,
      },
      {'name': 'broken'},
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
    expect(r.assets.first.url, Uri.parse('https://example.com/z.zip'));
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

  test('pickAsset finds the zip by suffix', () {
    final r = ReleaseInfo(
      version: '1.2.0',
      notes: '',
      assets: [
        ReleaseAsset(
          name: 'SHA256SUMS.txt',
          url: Uri.parse('https://x/s'),
          size: 1,
        ),
        ReleaseAsset(
          name: 'tokenmori-1.2.0-windows-x64.zip',
          url: Uri.parse('https://x/z'),
          size: 2,
        ),
      ],
    );
    expect(
      pickAsset(r, suffix: '-windows-x64.zip')!.name,
      'tokenmori-1.2.0-windows-x64.zip',
    );
    expect(pickAsset(r, suffix: '.apk'), isNull);
  });

  test('sha256For parses checksum lines', () {
    const text =
        'ab12  tokenmori-1.0.0-windows-x64.zip\n'
        'CD34 *other.zip\r\n';
    expect(sha256For(text, 'tokenmori-1.0.0-windows-x64.zip'), 'ab12');
    expect(sha256For(text, 'other.zip'), 'cd34');
    expect(sha256For(text, 'missing.zip'), isNull);
  });

  test('verifySha256', () {
    const abc =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    expect(verifySha256(utf8.encode('abc'), abc), isTrue);
    expect(verifySha256(utf8.encode('abc'), abc.toUpperCase()), isTrue);
    expect(verifySha256(utf8.encode('abd'), abc), isFalse);
  });
}
