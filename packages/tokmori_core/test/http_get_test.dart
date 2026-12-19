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
}
