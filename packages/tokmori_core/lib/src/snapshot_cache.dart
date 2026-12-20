import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'plan_rules.dart';
import 'stats/privacy.dart';

/// A cache file larger than this is not read.
const snapshotCacheMaxBytes = 64 * 1024;

const _version = 1;
const _maxWindows = 16;
const _maxText = 64;

/// The last good snapshot of each provider, kept across restarts so the
/// app has something to show before the first answer (review A2). Only a
/// snapshot with status ok and limits is kept, and of it only the plan,
/// the windows and `fetchedAt`: no message, failure, balance (DeepSeek's
/// money is never written) or anything from the provider's answer beyond
/// those values. No text from the provider is written either: window ids
/// and labels are made by [safeWindow] (a model or group name it does not
/// know becomes "기타 한도" under a hashed id), and only a known plan
/// ([planDisplayName]) is kept. What is written passes the reader's
/// limits.
String encodeSnapshotCache(Iterable<ProviderSnapshot> snaps) {
  final providers = <String, Object>{};
  for (final s in snaps) {
    if (s.status != SnapshotStatus.ok || s.windows.isEmpty) continue;
    if (s.balances.isNotEmpty || s.provider == ProviderId.deepseek) continue;
    final plan = s.plan;
    providers[s.provider.name] = {
      if (plan != null && planDisplayName(plan) != null) 'plan': plan,
      'fetchedAt': s.fetchedAt.toIso8601String(),
      'windows': [
        for (final w in s.windows.take(_maxWindows)) _safe(w).toJson(),
      ],
    };
  }
  final text = jsonEncode({'version': _version, 'providers': providers});
  // Cannot happen with the limits above; never write what is not read.
  if (utf8.encode(text).length > snapshotCacheMaxBytes) {
    return jsonEncode({'version': _version, 'providers': const {}});
  }
  return text;
}

UsageWindow _safe(UsageWindow w) {
  final safe = safeWindow(w.id);
  return UsageWindow(
    id: safe.id,
    label: safe.label,
    duration: w.duration,
    usedPercent: w.usedPercent,
    resetAt: w.resetAt,
  );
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
  final windows = json['windows'];
  final fetchedAt = DateTime.tryParse('${json['fetchedAt']}');
  final plan = json['plan'];
  if (windows is! List || windows.isEmpty || fetchedAt == null) return null;
  final read = <UsageWindow>[];
  try {
    for (final w in windows.take(_maxWindows)) {
      if (w is! Map<String, dynamic>) return null;
      final window = UsageWindow.fromJson(w);
      if (window.id.length > _maxText || window.label.length > _maxText) {
        return null;
      }
      read.add(window);
    }
  } on FormatException {
    return null;
  }
  return ProviderSnapshot(
    provider: id,
    plan: plan is String && plan.length <= _maxText ? plan : null,
    windows: read,
    fetchedAt: fetchedAt,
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
