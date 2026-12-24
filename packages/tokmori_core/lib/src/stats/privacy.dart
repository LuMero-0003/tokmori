import 'dart:convert';

import 'package:crypto/crypto.dart';

/// What the statistics may keep of a log or a poll. Free text from a log
/// (paths, names, labels) never reaches the store or the screen as is: a
/// model id must look like one, a limit window must be one the app knows,
/// and a project keeps only a hash of its folder and the folder's name.

final _modelId = RegExp(r'^[A-Za-z0-9._:\-]{1,64}$');
final _email = RegExp(r'[^@\s]+@[^@\s]+');

/// [raw] when it looks like a model id, else `unknown`.
String safeModel(Object? raw) =>
    raw is String && _modelId.hasMatch(raw) && !_email.hasMatch(raw)
    ? raw
    : 'unknown';

bool looksLikeEmail(String s) => _email.hasMatch(s);

String _hash(String s) =>
    sha256.convert(utf8.encode(s)).toString().substring(0, 16);

/// Lower case, `\` separators, no `\\?\` prefix or trailing separator.
String normalizePath(String path) {
  var s = path.replaceAll('/', r'\');
  if (s.startsWith(r'\\?\UNC\')) s = '\\\\${s.substring(8)}';
  if (s.startsWith(r'\\?\')) s = s.substring(4);
  while (s.length > 3 && s.endsWith(r'\')) {
    s = s.substring(0, s.length - 1);
  }
  return s.toLowerCase();
}

/// Grouping key of a working folder: a hash of the normalised path ('' for
/// none). The path itself is not kept.
String projectId(String cwd) => cwd.isEmpty ? '' : _hash(normalizePath(cwd));

/// What is shown for a project: its folder's name and, to tell two folders
/// of the same name apart, the name of the folder above (only when that is
/// not the user's profile folder or a drive root).
class ProjectInfo {
  final String leaf;
  final String? parent;
  const ProjectInfo(this.leaf, [this.parent]);

  List<String> toJson() => [leaf, ?parent];

  static ProjectInfo? fromJson(Object? j) {
    if (j is! List || j.isEmpty || j.length > 2) return null;
    final leaf = j[0];
    final parent = j.length == 2 ? j[1] : null;
    if (leaf is! String || (parent != null && parent is! String)) return null;
    return ProjectInfo(
      _safeName(leaf),
      parent is String && !looksLikeEmail(parent) && parent.length <= 128
          ? parent
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProjectInfo && other.leaf == leaf && other.parent == parent;

  @override
  int get hashCode => Object.hash(leaf, parent);
}

const projectPlaceholder = '프로젝트';
const homeFolderName = '홈 폴더';

String _safeName(String s) =>
    s.isEmpty || looksLikeEmail(s) || s.length > 128 ? projectPlaceholder : s;

final _driveRoot = RegExp(r'^[A-Za-z]:$');

/// The display parts of [cwd]. [home] is the user's profile folder: its
/// name (often the person's name) is never kept.
ProjectInfo projectInfo(String cwd, {required String home}) {
  final parts = cwd
      .split(RegExp(r'[\\/]'))
      .where((s) => s.isNotEmpty && s != '?')
      .toList();
  if (parts.isEmpty) return const ProjectInfo('');
  final homeKey = normalizePath(home);
  if (homeKey.isNotEmpty && normalizePath(cwd) == homeKey) {
    return const ProjectInfo(homeFolderName);
  }
  final homeLeaf = homeKey.split(r'\').last;
  final last = parts.last;
  if (_driveRoot.hasMatch(last)) return ProjectInfo('$last\\');
  final leaf = last.toLowerCase() == homeLeaf
      ? homeFolderName
      : _safeName(last);
  String? parent;
  if (parts.length >= 2) {
    final p = parts[parts.length - 2];
    if (!_driveRoot.hasMatch(p) &&
        p.toLowerCase() != homeLeaf &&
        !looksLikeEmail(p) &&
        p.length <= 128) {
      parent = p;
    }
  }
  return ProjectInfo(leaf, parent);
}

// Limit windows -------------------------------------------------------------

final _base = RegExp(r'^(\d{1,3})h$|^7d$|^30d$');

/// Words a per-model or per-group window may be named with.
const _scopeWords = {
  'claude',
  'opus',
  'sonnet',
  'haiku',
  'fable',
  'gemini',
  'pro',
  'flash',
  'lite',
  'ultra',
  'gpt',
  'codex',
  'mini',
  'max',
  'models',
  'model',
  'all',
  'image',
  'agent',
  'tab',
  'premium',
  'standard',
};

final _modelScope = RegExp(
  // Words, with at most one version ("opus-4.5", "gpt-5.1-codex").
  '^(?:${_scopeWords.join('|')})(?:-(?:${_scopeWords.join('|')}))*'
  r'(?:-\d(?:[.-]\d)?'
  '(?:-(?:${_scopeWords.join('|')}))*)?\$',
);

/// Whether [scope] is made only of model words and at most one version
/// number: no other digits or words, which could name an account.
bool isModelScope(String scope) =>
    scope.length <= 40 && _modelScope.hasMatch(scope);

String _baseLabel(String base) => switch (base) {
  '7d' => '주간',
  '30d' => '월간',
  _ => '${int.parse(base.substring(0, base.length - 1))}시간',
};

String _title(String w) =>
    RegExp(r'^\d').hasMatch(w) ? w : '${w[0].toUpperCase()}${w.substring(1)}';

/// The id and label a limit window is recorded under: known windows keep
/// their id with a label made here (no text from the provider); anything
/// else becomes "기타 한도" under a hashed id.
///
/// For ids as a provider gives them (Gemini's "weekly" is the weekly window
/// "7d"); an id read back from the history goes through [storedWindow].
({String id, String label}) safeWindow(String id) {
  final colon = id.indexOf(':');
  var base = colon < 0 ? id : id.substring(0, colon);
  if (base == 'weekly') base = '7d';
  if (!_base.hasMatch(base)) {
    return (id: _hashedWindow(id), label: '기타 한도');
  }
  final baseLabel = _baseLabel(base);
  if (colon < 0) return (id: base, label: baseLabel);
  final scope = id.substring(colon + 1);
  final words = scope.split('-');
  final known =
      scope.isNotEmpty &&
      scope.length <= 40 &&
      words.every(
        (w) =>
            _scopeWords.contains(w) || RegExp(r'^\d{1,3}(\.\d)?$').hasMatch(w),
      );
  if (known) {
    return (
      id: '$base:$scope',
      label: '$baseLabel · ${words.map(_title).join(' ')}',
    );
  }
  return (id: '$base:${_hashedWindow(scope)}', label: '$baseLabel · 기타 한도');
}

/// The id and label of a window id read back from the history: what
/// [safeWindow] made of it when it was recorded stays as it is (a hashed id
/// is not hashed again); anything else is treated like a provider's id.
/// [gemini]: the line is Gemini's, whose weekly window older versions
/// recorded under other ids (see [_rehashedWeekly]).
({String id, String label}) storedWindow(String id, {bool gemini = false}) {
  if (gemini && _rehashedWeekly.contains(id)) return safeWindow('7d');
  if (_hashedId.hasMatch(id)) return (id: id, label: '기타 한도');
  final colon = id.indexOf(':');
  if (colon > 0 && _hashedId.hasMatch(id.substring(colon + 1))) {
    final base = safeWindow(id.substring(0, colon));
    // A base that is not a known window: the whole id is hashed below.
    if (!_hashedId.hasMatch(base.id)) {
      return (
        id: '${base.id}:${id.substring(colon + 1)}',
        label: '${base.label} · 기타 한도',
      );
    }
  }
  return safeWindow(id);
}

String _hashedWindow(String s) => 'x${_hash(s).substring(0, 8)}';

/// What [_hashedWindow] returns.
final _hashedId = RegExp(r'^x[0-9a-f]{8}$');

/// Up to 0.3.1 "weekly" was not a known window, so it was recorded hashed,
/// and hashed once more every time the history was read back and written
/// again (each start of the app): one window became a new "기타 한도" a
/// day. These are those ids: 512 generations, where a history of a few
/// months of daily starts holds about a hundred. Only Gemini had a "weekly"
/// window, so only its lines are read this way.
final Set<String> _rehashedWeekly = () {
  final ids = <String>{};
  var id = 'weekly';
  for (var i = 0; i < 512; i++) {
    ids.add(id = _hashedWindow(id));
  }
  return ids;
}();
