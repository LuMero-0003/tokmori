import 'dart:async';
import 'dart:convert';
import 'dart:io' show IOException;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'collectors/http_get.dart';
import 'github_limit.dart';

class ReleaseAsset {
  final String name;
  final Uri url;
  final int size;
  const ReleaseAsset({
    required this.name,
    required this.url,
    required this.size,
  });

  @override
  String toString() => 'ReleaseAsset($name, $size)';
}

class ReleaseInfo {
  /// Without the leading "v".
  final String version;
  final String notes;
  final List<ReleaseAsset> assets;
  const ReleaseInfo({
    required this.version,
    required this.notes,
    required this.assets,
  });
}

final _releaseVersion = RegExp(r'^[vV]?(\d{1,9})\.(\d{1,9})\.(\d{1,9})$');

/// `x.y.z` for a tag like `v1.2.3` or `1.2.3`; null for anything else
/// (pre-releases, extra parts, spaces, path characters).
String? parseReleaseVersion(String tag) {
  final m = _releaseVersion.firstMatch(tag);
  if (m == null) return null;
  return [for (var i = 1; i <= 3; i++) int.parse(m.group(i)!)].join('.');
}

/// Hosts a release download may be served from: the asset URL itself
/// (github.com) and the hosts GitHub redirects asset downloads to.
const allowedDownloadHosts = {
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
};

bool _plainHttps(Uri u) =>
    u.scheme == 'https' && u.port == 443 && u.userInfo.isEmpty;

/// The URL of the asset [name] of the release [tag] as the GitHub API gives
/// it: `https://github.com/<owner>/<repo>/releases/download/<tag>/<name>`,
/// and nothing else.
bool isAllowedAssetUrl(
  Uri u, {
  required String owner,
  required String repo,
  required String tag,
  required String name,
}) =>
    _plainHttps(u) &&
    u.host == 'github.com' &&
    !u.hasQuery &&
    !u.hasFragment &&
    _samePath(u.pathSegments, [owner, repo, 'releases', 'download', tag, name]);

/// GitHub takes the owner and the repository in any case.
bool _samePath(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final same = i < 2
        ? a[i].toLowerCase() == b[i].toLowerCase()
        : a[i] == b[i];
    if (!same) return false;
  }
  return true;
}

/// Where the download of [asked] may be redirected to: GitHub's file hosts,
/// or on github.com the same file.
bool isAllowedRedirectUrl(Uri u, {required Uri asked}) =>
    _plainHttps(u) &&
    allowedDownloadHosts.contains(u.host) &&
    (u.host != 'github.com' ||
        (asked.host == 'github.com' &&
            _samePath(u.pathSegments, asked.pathSegments)));

String _stripV(String v) {
  final t = v.trim();
  return t.startsWith('v') || t.startsWith('V') ? t.substring(1) : t;
}

/// Semantic-ish compare: leading "v" and "+build" are ignored, missing
/// numeric parts count as 0, and "1.0.0-beta" sorts before "1.0.0".
int compareVersions(String a, String b) {
  (List<int>, String?) parse(String v) {
    var s = _stripV(v);
    final plus = s.indexOf('+');
    if (plus >= 0) s = s.substring(0, plus);
    String? pre;
    final dash = s.indexOf('-');
    if (dash >= 0) {
      pre = s.substring(dash + 1);
      s = s.substring(0, dash);
    }
    final nums = [
      for (final p in s.split('.'))
        int.tryParse(p.replaceAll(RegExp(r'\D'), '')) ?? 0,
    ];
    return (nums, pre);
  }

  final (na, pa) = parse(a);
  final (nb, pb) = parse(b);
  final len = na.length > nb.length ? na.length : nb.length;
  for (var i = 0; i < len; i++) {
    final x = i < na.length ? na[i] : 0;
    final y = i < nb.length ? nb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  if (pa == pb) return 0;
  if (pa == null) return 1;
  if (pb == null) return -1;
  return pa.compareTo(pb);
}

/// Why [checkLatestRelease] could not tell whether there is a release.
enum ReleaseCheckFailure {
  network,
  timeout,
  rateLimited,
  server,
  badResponse,

  /// A newer release whose update files are missing (still uploading).
  incomplete,
}

/// A release check that failed (not "no release"). Carries no address,
/// header or body.
class ReleaseCheckException implements Exception {
  final ReleaseCheckFailure kind;
  final int? statusCode;

  /// With [ReleaseCheckFailure.rateLimited], when GitHub said how long
  /// ([checkLatestReleaseBounded] only).
  final Duration? retryAfter;
  const ReleaseCheckException(this.kind, [this.statusCode, this.retryAfter]);

  @override
  String toString() =>
      'ReleaseCheckException(${kind.name}'
      '${statusCode == null ? '' : ', $statusCode'})';
}

/// `GET /repos/<owner>/<repo>/releases/latest`. Any failure (404 when there
/// is no release, 403 rate limit, network, bad JSON) returns null.
Future<ReleaseInfo?> fetchLatestRelease(
  http.Client c, {
  required String owner,
  required String repo,
  Duration timeout = const Duration(seconds: 15),
}) async {
  try {
    return await checkLatestRelease(
      c,
      owner: owner,
      repo: repo,
      timeout: timeout,
    );
  } on ReleaseCheckException {
    return null;
  }
}

/// [fetchLatestRelease] that tells a failed check from "nothing there":
/// null only when there is no release (404), [ReleaseCheckException] when
/// the answer could not be had or does not name a version.
Future<ReleaseInfo?> checkLatestRelease(
  http.Client c, {
  required String owner,
  required String repo,
  Duration timeout = const Duration(seconds: 15),
}) async {
  final uri = _latestRelease(owner, repo);
  final http.Response res;
  try {
    res = await c.get(uri, headers: _releaseHeaders).timeout(timeout);
  } on http.ClientException {
    throw const ReleaseCheckException(ReleaseCheckFailure.network);
  } on IOException {
    // TLS (HandshakeException), sockets and HTTP framing errors that the
    // client does not wrap.
    throw const ReleaseCheckException(ReleaseCheckFailure.network);
  } on TimeoutException {
    throw const ReleaseCheckException(ReleaseCheckFailure.timeout);
  }
  final code = res.statusCode;
  if (code == 404) return null;
  if (code == 403 || code == 429) {
    throw ReleaseCheckException(ReleaseCheckFailure.rateLimited, code);
  }
  if (code != 200) {
    throw ReleaseCheckException(ReleaseCheckFailure.server, code);
  }
  try {
    return _releaseIn(utf8.decode(res.bodyBytes), owner: owner, repo: repo);
  } on FormatException {
    throw const ReleaseCheckException(ReleaseCheckFailure.badResponse);
  }
}

/// [checkLatestRelease] for the phone: asks api.github.com alone (a
/// redirect is a failure) and reads at most [maxBytes].
Future<ReleaseInfo?> checkLatestReleaseBounded(
  http.Client c, {
  required String owner,
  required String repo,
  required DateTime now,
  Duration timeout = const Duration(seconds: 15),
  int maxBytes = 1024 * 1024,
}) async {
  final res = await boundedGet(
    c,
    _latestRelease(owner, repo),
    _releaseHeaders,
    timeout,
    maxBytes: maxBytes,
    now: now,
    keepHeaders: githubLimitHeaders,
  );
  final code = res.statusCode;
  if (code == null) {
    throw ReleaseCheckException(
      res.failure == HttpFailure.timeout
          ? ReleaseCheckFailure.timeout
          : ReleaseCheckFailure.network,
    );
  }
  if (code == 404) return null;
  final (:limited, :wait) = githubLimit(res, now);
  if (limited) {
    throw ReleaseCheckException(ReleaseCheckFailure.rateLimited, code, wait);
  }
  if (code != 200) {
    throw ReleaseCheckException(ReleaseCheckFailure.server, code);
  }
  final body = res.body;
  if (body == null) {
    throw const ReleaseCheckException(ReleaseCheckFailure.badResponse);
  }
  return _releaseIn(body, owner: owner, repo: repo);
}

Uri _latestRelease(String owner, String repo) =>
    Uri.https('api.github.com', '/repos/$owner/$repo/releases/latest');

const _releaseHeaders = {
  'Accept': 'application/vnd.github+json',
  'User-Agent': 'tokmori-updater',
};

/// The release GitHub's answer describes; assets that are not whole (still
/// uploading) are left out. A draft, a pre-release, two assets of one name or
/// one that is not at its own place is none that GitHub gives here.
ReleaseInfo _releaseIn(
  String text, {
  required String owner,
  required String repo,
}) {
  try {
    final json = jsonDecode(text);
    if (json is! Map<String, dynamic>) {
      throw const ReleaseCheckException(ReleaseCheckFailure.badResponse);
    }
    // Without a version the answer tells nothing: not "up to date".
    final tag = json['tag_name'];
    final version = tag is String ? parseReleaseVersion(tag) : null;
    final rawAssets = json['assets'];
    if (tag is! String ||
        version == null ||
        rawAssets is! List ||
        (json['draft'] ?? false) != false ||
        (json['prerelease'] ?? false) != false) {
      throw const ReleaseCheckException(ReleaseCheckFailure.badResponse);
    }
    final body = json['body'];
    final assets = <ReleaseAsset>[];
    final names = <String>{};
    for (final a in rawAssets) {
      final name = a is Map ? a['name'] : null;
      if (a is! Map || name is! String || !names.add(name)) {
        throw const ReleaseCheckException(ReleaseCheckFailure.badResponse);
      }
      final url = a['browser_download_url'];
      final size = a['size'];
      if (url is! String || size is! int || size <= 0) continue;
      final parsed = Uri.tryParse(url);
      if (parsed == null ||
          !isAllowedAssetUrl(
            parsed,
            owner: owner,
            repo: repo,
            tag: tag,
            name: name,
          )) {
        throw const ReleaseCheckException(ReleaseCheckFailure.badResponse);
      }
      assets.add(ReleaseAsset(name: name, url: parsed, size: size));
    }
    return ReleaseInfo(
      version: version,
      notes: body is String ? body : '',
      assets: assets,
    );
  } on FormatException {
    throw const ReleaseCheckException(ReleaseCheckFailure.badResponse);
  }
}

/// The asset named exactly [name].
ReleaseAsset? assetNamed(ReleaseInfo r, String name) {
  for (final a in r.assets) {
    if (a.name == name) return a;
  }
  return null;
}

final _checksumLine = RegExp(r'^([0-9a-fA-F]{64}) [ *](.+)$');

/// The lower-case digest of exactly [fileName] in lines as `sha256sum` writes
/// them (`<hex>  <name>` or `<hex> *<name>`); null without one, or when two
/// lines disagree.
String? sha256For(String checksumsText, String fileName) {
  final found = {
    for (final line in const LineSplitter().convert(checksumsText))
      if (_checksumLine.firstMatch(line) case final m? when m[2] == fileName)
        m[1]!.toLowerCase(),
  };
  return found.length == 1 ? found.single : null;
}

bool verifySha256(List<int> bytes, String expectedHex) =>
    sha256.convert(bytes).toString() == expectedHex.trim().toLowerCase();

enum DownloadFailure { network, timeout, status, redirect, tooLarge, size }

class DownloadException implements Exception {
  final DownloadFailure kind;
  final int? statusCode;
  const DownloadException(this.kind, [this.statusCode]);

  @override
  String toString() => 'DownloadException(${kind.name}, $statusCode)';
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// SHA-256 (lower-case hex) of everything [data] emits.
Future<String> sha256OfStream(Stream<List<int>> data) async {
  final digest = _DigestSink();
  final hasher = sha256.startChunkedConversion(digest);
  await for (final chunk in data) {
    hasher.add(chunk);
  }
  hasher.close();
  return digest.value.toString();
}

/// Downloads [url] and hands every chunk to [onChunk] while hashing it.
/// Returns the SHA-256 (lower-case hex) of what was received.
///
/// Redirects are followed by hand, at most [maxRedirects], and only to
/// [isAllowedRedirectUrl] targets. More than [maxBytes], or a length other
/// than [expectedBytes] when given, fails as soon as it shows. [idleTimeout]
/// applies to the response and to each chunk; [deadline] to all of it, seen
/// at the next of those. The body of any other answer is not read.
Future<String> downloadHashed(
  http.Client client,
  Uri url,
  FutureOr<void> Function(Uint8List chunk) onChunk, {
  required int maxBytes,
  int? expectedBytes,
  int maxRedirects = 5,
  Duration idleTimeout = const Duration(seconds: 60),
  Duration deadline = const Duration(minutes: 30),
}) async {
  var late = false;
  final timer = Timer(deadline, () => late = true);
  try {
    return await _downloadHashed(
      client,
      url,
      onChunk,
      maxBytes: maxBytes,
      expectedBytes: expectedBytes,
      maxRedirects: maxRedirects,
      idleTimeout: idleTimeout,
      late: () => late,
    );
  } finally {
    timer.cancel();
  }
}

/// Lets go of a body that nobody wants; the connection is closed with it.
void _discard(http.StreamedResponse r) =>
    r.stream.listen(null, onError: (Object _) {}).cancel().ignore();

Future<String> _downloadHashed(
  http.Client client,
  Uri url,
  FutureOr<void> Function(Uint8List chunk) onChunk, {
  required int maxBytes,
  required int? expectedBytes,
  required int maxRedirects,
  required Duration idleTimeout,
  required bool Function() late,
}) async {
  if (expectedBytes != null && expectedBytes > maxBytes) {
    throw const DownloadException(DownloadFailure.tooLarge);
  }
  var current = url;
  for (var hop = 0; ; hop++) {
    final req = http.Request('GET', current)
      ..followRedirects = false
      ..headers['User-Agent'] = 'tokmori-updater';
    final http.StreamedResponse res;
    try {
      res = await client.send(req).timeout(idleTimeout);
    } on http.ClientException {
      throw const DownloadException(DownloadFailure.network);
    } on TimeoutException {
      throw const DownloadException(DownloadFailure.timeout);
    }
    final code = res.statusCode;
    if (late()) {
      _discard(res);
      throw const DownloadException(DownloadFailure.timeout);
    }
    if (const {301, 302, 303, 307, 308}.contains(code)) {
      _discard(res);
      final location = res.headers['location'];
      final next = location == null ? null : Uri.tryParse(location);
      if (next == null || hop >= maxRedirects) {
        throw DownloadException(DownloadFailure.redirect, code);
      }
      current = current.resolveUri(next);
      if (!isAllowedRedirectUrl(current, asked: url)) {
        throw DownloadException(DownloadFailure.redirect, code);
      }
      continue;
    }
    if (code != 200) {
      _discard(res);
      throw DownloadException(DownloadFailure.status, code);
    }
    final declared = res.contentLength;
    if (declared != null && declared > maxBytes) {
      _discard(res);
      throw const DownloadException(DownloadFailure.tooLarge);
    }
    final digest = _DigestSink();
    final hasher = sha256.startChunkedConversion(digest);
    var received = 0;
    try {
      await for (final chunk in res.stream.timeout(idleTimeout)) {
        received += chunk.length;
        if (received > maxBytes) {
          throw const DownloadException(DownloadFailure.tooLarge);
        }
        if (expectedBytes != null && received > expectedBytes) {
          throw const DownloadException(DownloadFailure.size);
        }
        if (late()) throw const DownloadException(DownloadFailure.timeout);
        hasher.add(chunk);
        await onChunk(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
      }
    } on http.ClientException {
      throw const DownloadException(DownloadFailure.network);
    } on TimeoutException {
      throw const DownloadException(DownloadFailure.timeout);
    }
    hasher.close();
    if (expectedBytes != null && received != expectedBytes) {
      throw const DownloadException(DownloadFailure.size);
    }
    return digest.value.toString();
  }
}
