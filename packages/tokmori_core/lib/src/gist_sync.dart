import 'dart:convert';
import 'dart:io';
import 'dart:math';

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

  /// The Gist is not (or no longer) the one the app made: it is neither
  /// written nor deleted.
  notOurs,

  /// Whether a creation without an answer made a Gist, and which, cannot
  /// be told ([GistClient.find] only).
  unconfirmed,

  /// No connection, no answer in time or trouble at GitHub (5xx).
  network,
  unknown,
}

final _marker = RegExp(r'^[0-9a-f]{32}$');

/// Whether [s] is a mark as [newGistMarker] makes it.
bool isGistMarker(String s) => _marker.hasMatch(s);

/// A random mark the PC puts into the payload of the Gist it creates and
/// keeps with the link: the proof that a Gist is that one.
String newGistMarker() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

sealed class GistResult {
  const GistResult();
}

/// The app's own Gist, as just seen. It may be changed right after, so
/// this allows nothing: [GistClient.update] and [GistClient.delete] look
/// again.
class GistOwn extends GistResult {
  const GistOwn(this.id, this.content);
  final String id;

  /// The text of [syncFileName].
  final String content;
}

/// Written or deleted.
class GistDone extends GistResult {
  const GistDone();
}

/// Not written: the caller did not want it any more.
class GistUnwanted extends GistResult {
  const GistUnwanted();
}

class GistFailed extends GistResult {
  const GistFailed(this.reason);
  final GistFailure reason;

  @override
  bool operator ==(Object other) =>
      other is GistFailed && other.reason == reason;

  @override
  int get hashCode => reason.hashCode;
}

/// Creates, updates and deletes the sync Gist through the user's own
/// GitHub CLI (`gh api`), with the sign-in `gh auth login` stored. The app
/// never sees it, and nothing `gh` prints is kept beyond the Gist's id and
/// the [GistFailure] made of an error. The payload goes in on stdin.
///
/// A Gist counts as the app's own only when it has the id asked for, is
/// secret, has the fixed description and holds nothing but the sync file
/// with the link's marker ([verify]). That is looked at right before every
/// change. Whose Gist it is needs no check: `gh` can change only those of
/// the account it is signed in with.
class GistClient {
  const GistClient({
    required this.run,
    this.timeout = const Duration(seconds: 30),
  });

  final ProcessRunner run;
  final Duration timeout;

  // jq programs without a quote, which command lines treat differently.
  static const _gistFields =
      '{id, public, description, '
      'files: [.files[] | {filename, truncated, content}]}';
  static const _listFields =
      '{n: length, gists: [.[] | [.id, .public, .description, '
      '(.files | keys)]]}';
  static const _pageSize = 100;
  static const _maxPages = 10;

  /// A new secret Gist holding [payload], which contains [marker]. After
  /// [GistFailure.network] or [GistFailure.unknown] it may exist all the
  /// same: [find] tells.
  Future<GistResult> create(String payload, {required String marker}) async {
    final (out, failure) = await _call(
      'POST',
      'gists',
      jq: _gistFields,
      body: {
        'description': gistDescription,
        'public': false,
        ..._files(payload),
      },
    );
    if (failure != null) return GistFailed(failure);
    return _own(out!, marker) ?? const GistFailed(GistFailure.unknown);
  }

  /// Asks GitHub whether [id] is the Gist created with [marker].
  Future<GistResult> verify(String id, String marker) async {
    final (out, failure) = await _call(
      'GET',
      'gists/${_checked(id)}',
      jq: _gistFields,
    );
    if (failure != null) return GistFailed(failure);
    final own = _own(out!, marker);
    return own?.id == id ? own! : const GistFailed(GistFailure.notOurs);
  }

  /// Looks for the Gist created with [marker] among all of the account's.
  /// It counts as found only when it is the one with that marker and
  /// nothing was left unread. Anything else, also none at all, is
  /// [GistFailure.unconfirmed]: `gh` may be signed in with another account
  /// by now, and GitHub's list may lag behind.
  Future<GistResult> find(String marker) async {
    const unconfirmed = GistFailed(GistFailure.unconfirmed);
    final found = <String, GistOwn>{};
    for (var page = 1; page <= _maxPages; page++) {
      final (out, failure) = await _call(
        'GET',
        'gists',
        query: {'per_page': '$_pageSize', 'page': '$page'},
        jq: _listFields,
      );
      if (failure != null) return GistFailed(failure);
      final json = _json(out!);
      final n = json?['n'];
      final gists = json?['gists'];
      if (n is! int || gists is! List) return unconfirmed;
      for (final g in gists) {
        if (g is! List) return unconfirmed;
        switch (g) {
          case [final String id, false, gistDescription, [syncFileName]]
              when isGistId(id):
            final (out, failure) = await _call(
              'GET',
              'gists/$id',
              jq: _gistFields,
            );
            // Gone since the list was made.
            if (failure == GistFailure.gone) continue;
            if (failure != null) return GistFailed(failure);
            if (_own(out!, marker) case final own? when own.id == id) {
              found[id] = own;
            } else if (!_isAnotherLinks(out, marker)) {
              return unconfirmed;
            }
          case [String(), bool(), String() || null, List()]:
            continue; // Some other Gist of the user's.
          default:
            return unconfirmed;
        }
      }
      if (n < _pageSize) {
        return found.length == 1 ? found.values.single : unconfirmed;
      }
    }
    return unconfirmed;
  }

  /// Whether [out] is read well enough to say that the Gist is that of a
  /// link with a marker other than [marker] (another PC's, or an old one).
  static bool _isAnotherLinks(String out, String marker) {
    if (_json(out) case {
      'files': [{'truncated': false, 'content': final String content}],
    }) {
      final other = _json(content)?['marker'];
      return other is String && isGistMarker(other) && other != marker;
    }
    return false;
  }

  /// Writes [payload] into the Gist [id] created with [marker]. [wanted]
  /// is asked once the Gist has been looked at, right before writing.
  Future<GistResult> update(
    String id, {
    required String marker,
    required String payload,
    required bool Function() wanted,
  }) => _change('PATCH', id, marker, wanted: wanted, body: _files(payload));

  Future<GistResult> delete(String id, {required String marker}) =>
      _change('DELETE', id, marker);

  Future<GistResult> _change(
    String method,
    String id,
    String marker, {
    bool Function()? wanted,
    Map<String, Object>? body,
  }) async {
    final seen = await verify(id, marker);
    if (seen is! GistOwn) return seen;
    if (!(wanted?.call() ?? true)) return const GistUnwanted();
    final (_, failure) = await _call(method, 'gists/$id', body: body);
    return failure == null ? const GistDone() : GistFailed(failure);
  }

  Map<String, Object> _files(String payload) => {
    'files': {
      syncFileName: {'content': payload},
    },
  };

  /// A Gist printed with [_gistFields] when it is the app's own.
  static GistOwn? _own(String out, String marker) {
    if (_json(out)
        case {
          'id': final String id,
          'public': false,
          'description': gistDescription,
          'files': [
            {
              'filename': syncFileName,
              'truncated': false,
              'content': final String content,
            },
          ],
        }
        when isGistId(id) && isGistMarker(marker)) {
      return _json(content)?['marker'] == marker ? GistOwn(id, content) : null;
    }
    return null;
  }

  static Map<String, dynamic>? _json(String text) {
    try {
      final json = jsonDecode(text);
      return json is Map<String, dynamic> ? json : null;
    } on FormatException {
      return null;
    }
  }

  /// What `gh` printed ([jq] applied; nothing without it), or why it
  /// failed.
  Future<(String?, GistFailure?)> _call(
    String method,
    String path, {
    String? jq,
    Map<String, String> query = const {},
    Map<String, Object>? body,
  }) async {
    final ProcessOutput o;
    try {
      o = await run(
        'gh',
        [
          'api',
          '--hostname',
          _host,
          '--method',
          method,
          path,
          // Not in the path: a shell would split it at the "&".
          for (final q in query.entries) ...['-f', '${q.key}=${q.value}'],
          if (jq != null) ...['--jq', jq] else '--silent',
          if (body != null) ...['--input', '-'],
        ],
        timeout: timeout,
        environment: const {
          'GH_PROMPT_DISABLED': '1',
          'GH_NO_UPDATE_NOTIFIER': '1',
        },
        stdin: body == null ? null : _ascii(jsonEncode(body)),
        keepVariable: ghVariable,
      );
    } on ExecutableNotFound {
      return (null, GistFailure.ghMissing);
    } on ProcessException {
      return (null, GistFailure.unknown);
    }
    if (o.timedOut || o.exitCode != 0) {
      return (null, _failureOf(o, creating: method == 'POST'));
    }
    return (o.stdout, null);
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
  'GH_CONFIG_DIR',
  'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_CACHE_HOME',
  'DO_NOT_TRACK',
};

/// The variables `gh` is started with, exactly these: no token or debug
/// switch of its own either, so it uses the stored sign-in and nothing
/// else.
bool ghVariable(String name) => _ghVariables.contains(name.toUpperCase());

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
      case 304 when etag != null:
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
