import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tokmori_core/src/collectors/http_get.dart';

void main() {
  final url = Uri.parse('https://example.invalid/usage');
  const timeout = Duration(seconds: 5);

  MockClient serving(int status, int chunks, void Function() onPull) =>
      MockClient.streaming((_, _) async {
        Stream<List<int>> body() async* {
          for (var i = 0; i < chunks; i++) {
            onPull();
            yield List.filled(1024, 0x61);
          }
        }

        return http.StreamedResponse(body(), status);
      });

  test('only the named headers are kept, for any status', () async {
    for (final status in [200, 304, 403]) {
      final r = await boundedGet(
        MockClient(
          (_) async =>
              http.Response('', status, headers: {'etag': '"a"', 'x-b': 'b'}),
        ),
        url,
        const {},
        timeout,
        keepHeaders: const {'etag', 'x-none'},
      );
      expect(r.statusCode, status);
      expect(r.headers, {'etag': '"a"'});
    }
    final r = await boundedGet(serving(200, 1, () {}), url, const {}, timeout);
    expect(r.headers, isEmpty);
  });

  group('boundedGet maxBytes (review 0.3.1 I-5)', () {
    test('a body within the cap is read whole', () async {
      final r = await boundedGet(
        serving(200, 4, () {}),
        url,
        const {},
        timeout,
        maxBytes: 4 * 1024,
      );
      expect(r.statusCode, 200);
      expect(r.body, hasLength(4 * 1024));
    });

    test('one byte over: no body, reading stops at the cap', () async {
      var pulled = 0;
      final r = await boundedGet(
        serving(200, 1000, () => pulled++),
        url,
        const {},
        timeout,
        maxBytes: 4 * 1024 - 1,
      );
      expect(r.statusCode, 200);
      expect(r.body, isNull);
      expect(pulled, lessThanOrEqualTo(5));
    });

    test('an error answer keeps no body; reading stops at the cap', () async {
      var pulled = 0;
      final r = await boundedGet(
        serving(500, 1000, () => pulled++),
        url,
        const {},
        timeout,
        maxBytes: 64 * 1024,
      );
      expect(r.statusCode, 500);
      expect(r.body, isNull);
      expect(pulled, lessThanOrEqualTo(65), reason: '64 KiB, then one more');
    });

    test('an error answer of a plain client keeps its status', () async {
      for (final code in [401, 403, 500]) {
        final r = await boundedGet(
          MockClient((_) async => http.Response('nope', code)),
          url,
          const {},
          timeout,
          maxBytes: 64 * 1024,
        );
        expect(r.statusCode, code);
        expect(r.body, isNull);
      }
    });

    test('without maxBytes the body is read as before', () async {
      final r = await boundedGet(
        serving(200, 100, () {}),
        url,
        const {},
        timeout,
      );
      expect(r.body, hasLength(100 * 1024));
    });
  });

  group('failure kinds and Retry-After (review A1)', () {
    Future<HttpGetResult> answer(int code, Map<String, String> headers) =>
        boundedGet(
          MockClient((_) async => http.Response('', code, headers: headers)),
          url,
          const {},
          timeout,
          now: DateTime.utc(2026, 12, 20, 12),
        );

    test('429 with seconds', () async {
      final r = await answer(429, {'retry-after': '30'});
      expect(r.statusCode, 429);
      expect(r.failure, isNull);
      expect(r.retryAfter, const Duration(seconds: 30));
    });

    test('429 with an HTTP date', () async {
      final r = await answer(429, {
        'retry-after': 'Sun, 20 Dec 2026 12:01:30 GMT',
      });
      expect(r.retryAfter, const Duration(seconds: 90));
    });

    test('a missing, zero, past or invalid Retry-After is null', () async {
      for (final h in [
        <String, String>{},
        {'retry-after': '0'},
        {'retry-after': '-5'},
        {'retry-after': 'soon'},
        {'retry-after': 'Sun, 20 Dec 2026 11:00:00 GMT'},
      ]) {
        expect((await answer(429, h)).retryAfter, isNull, reason: '$h');
      }
    });

    test('an absurd Retry-After is capped at an hour', () async {
      final r = await answer(429, {'retry-after': '999999'});
      expect(r.retryAfter, const Duration(hours: 1));
    });

    test('a timeout says timeout', () async {
      final r = await boundedGet(
        MockClient(
          (_) => Future.delayed(
            const Duration(seconds: 5),
            () => http.Response('', 200),
          ),
        ),
        url,
        const {},
        const Duration(milliseconds: 20),
      );
      expect(r.statusCode, isNull);
      expect(r.failure, HttpFailure.timeout);
    });

    test('a connection error says network', () async {
      final r = await boundedGet(
        MockClient((_) async => throw http.ClientException('refused')),
        url,
        const {},
        timeout,
      );
      expect(r.statusCode, isNull);
      expect(r.failure, HttpFailure.network);
    });
  });

  group('review 0.3.5 #5: a received 429 survives its body', () {
    MockClient limited(Stream<List<int>> Function() body) =>
        MockClient.streaming(
          (_, _) async => http.StreamedResponse(
            body(),
            429,
            headers: {'retry-after': '3600'},
          ),
        );

    test('the body stalls past the timeout', () async {
      final r = await boundedGet(
        limited(() async* {
          yield [0x61];
          await Future<void>.delayed(const Duration(seconds: 5));
        }),
        url,
        const {},
        const Duration(milliseconds: 200),
      );
      expect(r.statusCode, 429);
      expect(r.failure, isNull);
      expect(r.retryAfter, const Duration(hours: 1));
    });

    test('the connection drops in the body', () async {
      final r = await boundedGet(
        limited(() async* {
          yield [0x61];
          throw http.ClientException('connection closed');
        }),
        url,
        const {},
        timeout,
      );
      expect(r.statusCode, 429);
      expect(r.retryAfter, const Duration(hours: 1));
    });
  });
}
