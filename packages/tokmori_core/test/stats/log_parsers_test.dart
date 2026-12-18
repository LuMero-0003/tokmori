import 'package:test/test.dart';
import 'package:tokmori_core/tokmori_core.dart';

Map<String, Object?> claudeLine({
  String type = 'assistant',
  String? msgId = 'msg_1',
  String? reqId = 'req_1',
  String model = 'claude-opus-5-5',
  Object? usage,
  String ts = '2026-12-01T03:04:05.000Z',
  String cwd = r'C:\work\alpha',
}) => {
  'type': type,
  'timestamp': ts,
  'cwd': cwd,
  'requestId': ?reqId,
  'message': {
    'id': ?msgId,
    'model': model,
    'usage':
        usage ??
        {
          'input_tokens': 3,
          'output_tokens': 40,
          'cache_creation_input_tokens': 500,
          'cache_read_input_tokens': 9000,
          'cache_creation': {
            'ephemeral_5m_input_tokens': 200,
            'ephemeral_1h_input_tokens': 300,
          },
        },
  },
};

void main() {
  group('Claude', () {
    test('reads counts, splitting 5m and 1h cache writes', () {
      final u = parseClaudeLine(claudeLine())!;
      expect(u.dedupeKey, 'm:msg_1');
      expect(
        u.record.counts,
        const TokenCounts(
          input: 3,
          cacheRead: 9000,
          cacheWrite: 200,
          cacheWrite1h: 300,
          output: 40,
        ),
      );
      expect(u.record.model, 'claude-opus-5-5');
      expect(u.record.cwd, r'C:\work\alpha');
      expect(u.record.time, DateTime.utc(2026, 12, 1, 3, 4, 5));
    });

    test('without the split all cache writes are 5 minute writes', () {
      final u = parseClaudeLine(
        claudeLine(
          usage: {'input_tokens': 1, 'cache_creation_input_tokens': 70},
        ),
      )!;
      expect(u.record.counts.cacheWrite, 70);
      expect(u.record.counts.cacheWrite1h, 0);
    });

    test('skips non-assistant, synthetic, id-less and empty lines', () {
      expect(parseClaudeLine(claudeLine(type: 'user')), isNull);
      expect(parseClaudeLine(claudeLine(model: '<synthetic>')), isNull);
      expect(parseClaudeLine(claudeLine(msgId: null, reqId: null)), isNull);
      expect(parseClaudeLine(claudeLine(usage: {'input_tokens': 0})), isNull);
      expect(parseClaudeLine(claudeLine(ts: 'yesterday')), isNull);
    });

    test(
      'negative or non-numeric counts become 0; absurd ones drop the line',
      () {
        final u = parseClaudeLine(
          claudeLine(
            usage: {
              'input_tokens': -5,
              'output_tokens': '12',
              'cache_read_input_tokens': 8.0,
            },
          ),
        )!;
        expect(u.record.counts, const TokenCounts(cacheRead: 8));
        expect(
          parseClaudeLine(claudeLine(usage: {'input_tokens': 999999999999})),
          isNull,
        );
      },
    );

    test('a model id that does not look like one becomes unknown', () {
      final u = parseClaudeLine(claudeLine(model: 'kim@example.com'))!;
      expect(u.record.model, 'unknown');
    });

    test('fast mode is flagged', () {
      final u = parseClaudeLine(
        claudeLine(usage: {'input_tokens': 1, 'speed': 'fast'}),
      )!;
      expect(u.record.fast, isTrue);
    });
  });

  group('Codex', () {
    Map<String, Object?> tc(
      List<int> total,
      List<int> last, {
      String ts = '2026-12-01T00:00:00Z',
    }) => {
      'timestamp': ts,
      'type': 'event_msg',
      'payload': {
        'type': 'token_count',
        'info': {
          'total_token_usage': _usage(total),
          'last_token_usage': _usage(last),
        },
      },
    };

    test('counts only events whose running total changed', () {
      final p = CodexSessionParser();
      p.feed({
        'timestamp': '2026-12-01T00:00:00Z',
        'type': 'session_meta',
        'payload': {'cwd': r'C:\work\beta', 'instructions': 'x'},
      });
      p.feed({
        'timestamp': '2026-12-01T00:00:00Z',
        'type': 'turn_context',
        'payload': {'model': 'gpt-6-sol', 'cwd': r'C:\work\beta'},
      });
      final a = p.feed(tc([100, 60, 0, 10, 4], [100, 60, 0, 10, 4]))!;
      expect(a.counts, const TokenCounts(input: 40, cacheRead: 60, output: 10));
      expect(a.model, 'gpt-6-sol');
      expect(a.cwd, r'C:\work\beta');
      // The same total again: a repeat of the request above.
      expect(p.feed(tc([100, 60, 0, 10, 4], [100, 60, 0, 10, 4])), isNull);
      final b = p.feed(tc([250, 160, 0, 30, 4], [150, 100, 0, 20, 0]))!;
      expect(
        b.counts,
        const TokenCounts(input: 50, cacheRead: 100, output: 20),
      );
    });

    test('a sub-thread starting from an inherited total counts its deltas', () {
      final p = CodexSessionParser(model: 'm');
      final r = p.feed(tc([90000, 80000, 0, 900, 0], [500, 100, 0, 30, 0]))!;
      expect(r.counts.total, 530);
    });

    test('model changes with turn_context; null info is skipped', () {
      final p = CodexSessionParser();
      expect(
        p.feed({
          'timestamp': '2026-12-01T00:00:00Z',
          'type': 'event_msg',
          'payload': {'type': 'token_count', 'info': null},
        }),
        isNull,
      );
      final r = p.feed(tc([5, 0, 0, 1, 0], [5, 0, 0, 1, 0]))!;
      expect(r.model, 'unknown');
      p.feed({
        'type': 'turn_context',
        'payload': {'model': 'gpt-6.2-astra'},
      });
      expect(
        p.feed(tc([9, 0, 0, 2, 0], [4, 0, 0, 1, 0]))!.model,
        'gpt-6.2-astra',
      );
    });

    test('state survives a save and load', () {
      final p = CodexSessionParser();
      p.feed({
        'type': 'turn_context',
        'payload': {'model': 'gpt-6-sol', 'cwd': 'D:\\x'},
      });
      p.feed(tc([5, 0, 0, 1, 0], [5, 0, 0, 1, 0]));
      final q = CodexSessionParser.fromJson(p.toJson());
      expect(q.model, 'gpt-6-sol');
      expect(q.feed(tc([5, 0, 0, 1, 0], [5, 0, 0, 1, 0])), isNull);
    });
  });
}

Map<String, Object?> _usage(List<int> v) => {
  'input_tokens': v[0],
  'cached_input_tokens': v[1],
  'cache_write_input_tokens': v[2],
  'output_tokens': v[3],
  'reasoning_output_tokens': v[4],
  'total_tokens': v[0] + v[3],
};
