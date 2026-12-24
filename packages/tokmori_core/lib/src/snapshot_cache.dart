import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'safe_values.dart';

/// A cache file larger than this is not read.
const snapshotCacheMaxBytes = 64 * 1024;

const _version = 1;

/// The last good snapshot of each provider, kept across restarts so the
/// app has something to show before the first answer (review A2). Only a
/// snapshot with status ok and limits is kept, and of it only the plan,
/// the windows and `fetchedAt`: no message, failure, balance (DeepSeek's
/// money is never written) or anything from the provider's answer beyond
/// those values. No text from the provider is written either (see
/// [safeValuesJson]). What is written passes the reader's limits.
String encodeSnapshotCache(Iterable<ProviderSnapshot> snaps) {
  final providers = <String, Object>{};
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok || s.windows.isEmpty) continue;
    if (s.balances.isNotEmpty || s.provider == ProviderId.deepseek) continue;
    providers[s.provider.name] = safeValuesJson(
      plan: s.plan,
      fetchedAt: s.fetchedAt,
      windows: s.windows,
    );
  }
  final text = jsonEncode({'version': _version, 'providers': providers});
  // Cannot happen with the limits above; never write what is not read.
  if (utf8.encode(text).length > snapshotCacheMaxBytes) {
    return jsonEncode({'version': _version, 'providers': const {}});
  }
  return text;
}

/// The snapshots in [text] (see [encodeSnapshotCache]), each with status
/// stale and `cached` set; an entry that cannot be read is skipped, and
/// text that is not a cache of this version gives none.
Map<ProviderId, ProviderSnapshot> decodeSnapshotCache(String text) {
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    return const {};
  }
  if (json is! Map<String, dynamic> || json['version'] != _version) {
    return const {};
  }
  final providers = json['providers'];
  if (providers is! Map<String, dynamic>) return const {};
  final out = <ProviderId, ProviderSnapshot>{};
  for (final e in providers.entries) {
    final id = ProviderId.values.asNameMap()[e.key];
    final entry = e.value;
    if (id == null || id == ProviderId.deepseek) continue;
    if (entry is! Map<String, dynamic>) continue;
    final s = _entry(id, entry);
    if (s != null) out[id] = s;
  }
  return out;
}

ProviderSnapshot? _entry(ProviderId id, Map<String, dynamic> json) {
  final values = readSafeValues(json);
  if (values == null || values.windows.isEmpty) return null;
  return ProviderSnapshot(
    provider: id,
    plan: values.plan,
    windows: values.windows,
    fetchedAt: values.fetchedAt,
    status: SnapshotStatus.stale,
    cached: true,
  );
}

/// [decodeSnapshotCache] of the file at [path]; empty when it is missing,
/// unreadable or larger than [snapshotCacheMaxBytes].
Map<ProviderId, ProviderSnapshot> readSnapshotCache(String path) {
  final file = File(path);
  try {
    if (file.lengthSync() > snapshotCacheMaxBytes) return const {};
    return decodeSnapshotCache(file.readAsStringSync());
  } on FileSystemException {
    return const {};
  }
}

/// Writes [snaps] (see [encodeSnapshotCache]) to [path] through a temp
/// file and a rename, so a reader never sees half a file. Throws
/// [FileSystemException] when it cannot be written.
Future<void> writeSnapshotCache(
  String path,
  Iterable<ProviderSnapshot> snaps,
) async {
  final text = encodeSnapshotCache(snaps);
  final file = File(path);
  await file.parent.create(recursive: true);
  final tmp = File('$path.tmp');
  await tmp.writeAsString(text, flush: true);
  await tmp.rename(path);
}
