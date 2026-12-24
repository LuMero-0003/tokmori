import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'collectors/http_get.dart';
import 'collectors/process_runner.dart';
import 'sync_payload.dart';

/// The fixed description of the Gist the PC creates.
const gistDescription = 'Tokenmori usage sync';

const _host = 'github.com';
const _apiHost = 'api.github.com';

final _gistId = RegExp(r'^[0-9a-f]{20,64}$');

/// Whether [id] looks like a Gist id. Only such an id is ever put into a
/// URL or on a command line.
bool isGistId(String id) => _gistId.hasMatch(id);

String _checked(String id) => isGistId(id)
    ? id
    // The value is not repeated: it may be an address.
    : throw ArgumentError('not a gist id');

/// The link the PC shows as a QR code and as text.
String syncLink(String gistId) => 'tokenmori://link?g=${_checked(gistId)}';

/// The Gist id in a scanned or typed [text]: a [syncLink] or the bare id;
/// null for anything else.
String? gistIdFromLink(String text) {
  final t = text.trim().toLowerCase();
  if (isGistId(t)) return t;
  final m = RegExp(r'^tokenmori://link/?\?g=([0-9a-f]+)$').firstMatch(t);
  final id = m?.group(1);
  return id != null && isGistId(id) ? id : null;
}

/// Why a Gist could not be written or read. Never carries output of `gh`
/// or GitHub.
enum GistFailure {
  /// The GitHub CLI is not installed (writing only).
  ghMissing,

  /// `gh` is not signed in, or its sign-in was refused.
  notLoggedIn,

  /// The sign-in may not write Gists (`gh auth refresh -s gist`).
  missingScope,

  /// There is no such Gist (deleted, or for writing another account's).
  gone,
  rateLimited,

  /// No connection, no answer in time or trouble at GitHub (5xx).
  network,
  unknown,
}

sealed class GistResult {
  const GistResult();
}

class GistOk extends GistResult {
  const GistOk(this.id);
  final String id;
}

class GistFailed extends GistResult {
  const GistFailed(this.reason);
  final GistFailure reason;
}

/// Creates, updates and deletes the sync Gist through the user's own
/// GitHub CLI (`gh api`). The app never sees the sign-in: `gh` finds it
/// itself, and nothing `gh` prints is kept beyond the new Gist's id and
/// the [GistFailure] made of an error. The payload goes in on stdin.
class GistClient {
  const GistClient({
    required this.run,
    this.timeout = const Duration(seconds: 30),
  });

  final ProcessRunner run;
  final Duration timeout;

  /// A new secret Gist holding [payload]; its id on success.
  Future<GistResult> create(String payload) => _call(
    'POST',
    'gists',
    body: {'description': gistDescription, 'public': false, ..._files(payload)},
  );

  Future<GistResult> update(String id, String payload) =>
      _call('PATCH', 'gists/${_checked(id)}', id: id, body: _files(payload));

  Future<GistResult> delete(String id) =>
      _call('DELETE', 'gists/${_checked(id)}', id: id);

  Map<String, Object> _files(String payload) => {
    'files': {
      syncFileName: {'content': payload},
    },
  };

  /// [id]: the Gist written to; null when one is created.
  Future<GistResult> _call(
    String method,
    String path, {
    String? id,
    Map<String, Object>? body,
  }) async {
    final ProcessOutput o;
    try {
      o = await run(
        'gh',
        [
          'api',
          // Whatever GH_HOST says: the phone reads from github.com.
          '--hostname',
          _host,
          '--method',
          method,
          path,
          if (id == null) ...['--jq', '.id'] else '--silent',
          if (body != null) ...['--input', '-'],
        ],
        timeout: timeout,
        stdin: body == null ? null : _ascii(jsonEncode(body)),
        keepVariable: ghVariable,
      );
    } on ExecutableNotFound {
      return const GistFailed(GistFailure.ghMissing);
    } on ProcessException {
      return const GistFailed(GistFailure.unknown);
    }
    if (o.timedOut || o.exitCode != 0) {
      return GistFailed(_failureOf(o, creating: id == null));
    }
    if (id != null) return GistOk(id);
    final created = RegExp(r'(?<![0-9a-f])[0-9a-f]{20,64}(?![0-9a-f])')
        .firstMatch(o.stdout)
        ?.group(0);
    return created == null
        ? const GistFailed(GistFailure.unknown)
        : GistOk(created);
  }
}

/// [json] with everything beyond ASCII escaped, so no console code page
/// can change it on the way in.
String _ascii(String json) => json.replaceAllMapped(
  RegExp(r'[^\x00-\x7f]'),
  (m) => '\\u${m[0]!.codeUnitAt(0).toRadixString(16).padLeft(4, '0')}',
);

const _ghVariables = {
  // Windows and Go.
  'PATH', 'SYSTEMROOT', 'USERPROFILE', 'APPDATA', 'LOCALAPPDATA',
  'TEMP', 'TMP', 'HOMEDRIVE', 'HOMEPATH',
  'HTTP_PROXY', 'HTTPS_PROXY', 'NO_PROXY', 'ALL_PROXY',
  // Where gh may keep its settings (gh help environment), and the user's
  // no to its telemetry.
  'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME',
  'DO_NOT_TRACK',
};

/// The variables `gh` is started with: no other program's keys.
bool ghVariable(String name) {
  final n = name.toUpperCase();
  return _ghVariables.contains(n) ||
      n.startsWith('GH_') ||
      n.startsWith('GITHUB_');
}

/// From gh's exit code (`gh help exit-codes`) and the lines `gh api`
/// writes to stderr: `gh: Not Found (HTTP 404)` or `gh: HTTP 404`, then a
/// hint naming a missing scope. What is not recognised is
/// [GistFailure.unknown].
GistFailure _failureOf(ProcessOutput o, {required bool creating}) {
  if (o.timedOut) return GistFailure.network;
  if (o.exitCode == 4) return GistFailure.notLoggedIn;
  final err = o.stderr;
  if (RegExp(r'needs the "gist" scope').hasMatch(err)) {
    return GistFailure.missingScope;
  }
  final m = RegExp(
    r'^gh: (.*?)\(?HTTP (\d{3})\)?\s*$',
    multiLine: true,
  ).firstMatch(err);
  if (m == null) {
    // No answer at all: gh's own text for a failed name lookup, or Go's
    // `Post "https://api.github.com/…": <cause>`.
    return err.contains('error connecting to ') ||
            RegExp('^\\w+ "https://$_apiHost/', multiLine: true).hasMatch(err)
        ? GistFailure.network
        : GistFailure.unknown;
  }
  final message = m.group(1)!.toLowerCase();
  return switch (int.parse(m.group(2)!)) {
    401 => GistFailure.notLoggedIn,
    // GitHub answers a missing permission with 404; a new Gist has no
    // address that could be wrong.
    404 => creating ? GistFailure.missingScope : GistFailure.gone,
    410 => GistFailure.gone,
    429 => GistFailure.rateLimited,
    403 when message.contains('rate limit') => GistFailure.rateLimited,
    403 when message.contains('not accessible by') => GistFailure.missingScope,
    >= 500 => GistFailure.network,
    _ => GistFailure.unknown,
  };
}

sealed class GistReadResult {
  const GistReadResult();
}

/// The text of [syncFileName], and the etag to ask with next time.
class GistContent extends GistReadResult {
  const GistContent(this.text, {this.etag});
  final String text;
  final String? etag;
}

/// Nothing new since the etag asked with.
class GistNotModified extends GistReadResult {
  const GistNotModified();
}

class GistReadFailed extends GistReadResult {
  const GistReadFailed(this.reason, {this.retryAfter});
  final GistFailure reason;

  /// With [GistFailure.rateLimited], when GitHub said how long (at most an
  /// hour).
  final Duration? retryAfter;
}

/// Reads the sync Gist without signing in (60 requests an hour per
/// address). One fixed host, no redirects, a bounded answer.
class GistReader {
  const GistReader({
    required this.client,
    this.timeout = const Duration(seconds: 15),
    this.clock = DateTime.now,
  });

  final http.Client client;
  final Duration timeout;
  final DateTime Function() clock;

  /// GitHub wraps the file (at most 64 KiB) in the Gist's description,
  /// owner and list of revisions.
  static const maxBytes = 1024 * 1024;

  static const _maxEtag = 200;

  Future<GistReadResult> read(String id, {String? etag}) async {
    final now = clock();
    final res = await boundedGet(
      client,
      Uri.https(_apiHost, '/gists/${_checked(id)}'),
      {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'tokenmori',
        'If-None-Match': ?etag,
      },
      timeout,
      maxBytes: maxBytes,
      now: now,
      keepHeaders: const {'etag', 'x-ratelimit-remaining', 'x-ratelimit-reset'},
    );
    switch (res.statusCode) {
      case null:
        return const GistReadFailed(GistFailure.network);
      case 200:
        final text = _fileIn(res.body);
        if (text == null) return const GistReadFailed(GistFailure.unknown);
        final tag = res.headers['etag'];
        return GistContent(
          text,
          etag:
              tag != null &&
                  tag.length <= _maxEtag &&
                  RegExp(r'^(W/)?"[\x21\x23-\x7e]*"$').hasMatch(tag)
              ? tag
              : null,
        );
      case 304:
        return const GistNotModified();
      case 404 || 410:
        return const GistReadFailed(GistFailure.gone);
      case 403 || 429:
        final spent = res.headers['x-ratelimit-remaining'] == '0';
        if (res.statusCode == 403 && !spent && res.retryAfter == null) {
          return const GistReadFailed(GistFailure.unknown);
        }
        return GistReadFailed(
          GistFailure.rateLimited,
          retryAfter:
              res.retryAfter ??
              (spent ? _until(res.headers['x-ratelimit-reset'], now) : null),
        );
      case >= 500:
        return const GistReadFailed(GistFailure.network);
      default:
        return const GistReadFailed(GistFailure.unknown);
    }
  }

  /// GitHub gives the reset as seconds since 1970.
  static Duration? _until(String? reset, DateTime now) {
    final at = int.tryParse(reset ?? '');
    return at == null
        ? null
        : parseRetryAfter('${at - now.millisecondsSinceEpoch ~/ 1000}', now);
  }

  static String? _fileIn(String? body) {
    if (body == null) return null;
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return null;
    }
    final files = json is Map ? json['files'] : null;
    final file = files is Map ? files[syncFileName] : null;
    if (file is! Map || file['truncated'] == true) return null;
    final content = file['content'];
    return content is String ? content : null;
  }
}
