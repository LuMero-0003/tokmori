import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:tokmori_core/tokmori_core.dart';

/// `--dart-define=TOKMORI_FAKE_GITHUB=true` in a debug build: a pretend
/// api.github.com, so that an emulator can show every state without a
/// request going out. Null in every other build.
http.Client? debugGitHub() =>
    kDebugMode && const bool.fromEnvironment('TOKMORI_FAKE_GITHUB')
    ? _FakeGitHub()
    : null;

/// The Gist ids it knows: 32 times this digit.
const _answers = {
  '1': 'values, 3 minutes old',
  '2': 'values, 50 minutes old, one reset passed',
  '3': 'gone',
  '4': 'a newer format',
  '5': 'a rate limit',
  '6': 'as 1, little used',
  '7': 'as 1, a limit used up',
  '8': 'as 1, half used',
  '9': 'as 1, one reset passed since',
};

class _FakeGitHub extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    http.StreamedResponse answer(int status, [Object? json]) =>
        http.StreamedResponse(
          Stream.value(json == null ? const [] : utf8.encode(jsonEncode(json))),
          status,
        );
    final path = request.url.pathSegments;
    debugPrint('fake GitHub: ${path.first}');
    if (path.first == 'repos') {
      return answer(200, {
        'tag_name': 'v9.9.9',
        'body': '',
        'assets': [
          {
            'name': 'tokenmori-9.9.9-android.apk',
            'browser_download_url':
                'https://github.com/${path[1]}/${path[2]}/releases/download/'
                'v9.9.9/tokenmori-9.9.9-android.apk',
            'size': 1,
          },
        ],
      });
    }
    final kind = _answers.keys.where((k) => path.last == k * 32).firstOrNull;
    if (kind == '5') return answer(429);
    if (kind == null || kind == '3') return answer(404);
    return answer(200, {
      'files': {
        syncFileName: {
          'content': kind == '4' ? '{"version":99}' : _payload(kind).encode(),
        },
      },
    });
  }

  static SyncPayload _payload(String kind) {
    final at = DateTime.now().toUtc().subtract(
      Duration(minutes: kind == '2' ? 50 : 3),
    );
    final (claude, codex) = switch (kind) {
      '6' => (18.0, 31.0),
      '7' => (42.0, 100.0),
      '8' => (42.0, 74.0),
      _ => (42.0, 87.0),
    };
    ProviderSnapshot snap(
      ProviderId id,
      double five,
      double week, {
      required int resetIn,
      String? plan,
    }) => ProviderSnapshot(
      provider: id,
      plan: plan,
      fetchedAt: at,
      status: SnapshotStatus.ok,
      windows: [
        UsageWindow(
          id: '5h',
          label: '',
          usedPercent: five,
          duration: const Duration(hours: 5),
          resetAt: at.add(Duration(minutes: resetIn)),
        ),
        UsageWindow(
          id: '7d',
          label: '',
          usedPercent: week,
          duration: const Duration(days: 7),
          resetAt: at.add(Duration(days: 3, minutes: resetIn)),
        ),
      ],
    );
    return SyncPayload.of([
      snap(ProviderId.claude, claude, claude + 19, resetIn: 130, plan: 'max'),
      snap(
        ProviderId.codex,
        codex,
        35,
        resetIn: kind == '9' ? 2 : 38,
        plan: 'plus',
      ),
      snap(ProviderId.antigravity, 20, 12, resetIn: 200),
    ], uploadedAt: at);
  }
}
