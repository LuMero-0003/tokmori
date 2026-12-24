import 'dart:convert';

import 'display_rules.dart';
import 'models.dart';
import 'plan_rules.dart' show canonicalPlan;
import 'safe_values.dart';

/// The one file of the sync Gist.
const syncFileName = 'tokenmori.json';

/// A payload larger than this is neither written nor read.
const syncPayloadMaxBytes = 64 * 1024;

const _version = 1;

/// What the PC says of a service: [stale] = its last values are old (or it
/// could not be asked), [needsLogin] = the user has to sign in on the PC
/// (or a key was refused), [none] = nothing to show (not installed).
enum SyncStatus { ok, stale, needsLogin, none }

/// One service in a [SyncPayload]. [windows] is empty and [fetchedAt] null
/// when the PC had no values of its own to send.
class SyncEntry {
  SyncEntry({
    required this.status,
    this.plan,
    this.fetchedAt,
    List<UsageWindow> windows = const [],
  }) : windows = List.unmodifiable(windows);

  final SyncStatus status;

  /// Only a plan `planDisplayName` knows.
  final String? plan;

  /// UTC, when the PC got [windows].
  final DateTime? fetchedAt;
  final List<UsageWindow> windows;
}

/// What the PC uploads and the phone reads.
class SyncPayload {
  SyncPayload._({
    required this.uploadedAt,
    required Map<ProviderId, SyncEntry> providers,
  }) : providers = Map.unmodifiable(providers);

  /// The enabled services' [snaps]: per service its [SyncStatus] and
  /// sanitised values ([safeWindows]). Never a message, a failure or a
  /// balance; DeepSeek (which has nothing else) is left out. Values
  /// restored from the last run (`cached`) are not sent, only the
  /// service's status.
  factory SyncPayload.of(
    Iterable<ProviderSnapshot> snaps, {
    required DateTime uploadedAt,
  }) {
    final at = uploadedAt.toUtc();
    return SyncPayload._(
      uploadedAt: at,
      providers: {
        for (final s in snaps)
          if (s.provider != ProviderId.deepseek) s.provider: _entryOf(s, at),
      },
    );
  }

  /// UTC, by the PC's clock.
  final DateTime uploadedAt;
  final Map<ProviderId, SyncEntry> providers;

  /// The one text this payload has, read by [decodeSyncPayload]. [marker]
  /// is the PC's mark in its own Gist (see `GistClient`); readers ignore
  /// it.
  String encode({String? marker}) {
    String text({required bool values}) => jsonEncode({
      'version': _version,
      'marker': ?marker,
      'uploadedAt': uploadedAt.toIso8601String(),
      'providers': {
        for (final MapEntry(key: id, value: e) in providers.entries)
          id.name: {
            'status': e.status.name,
            if (e.fetchedAt case final at? when values)
              ...safeValuesJson(
                plan: e.plan,
                fetchedAt: at,
                windows: e.windows,
              ),
          },
      },
    });
    final whole = text(values: true);
    // Cannot happen with the limits of [safeWindows]; never upload what is
    // not read.
    return utf8.encode(whole).length > syncPayloadMaxBytes
        ? text(values: false)
        : whole;
  }
}

SyncEntry _entryOf(ProviderSnapshot s, DateTime at) {
  final status = _statusOf(s, at);
  final windows = s.cached
      ? const <UsageWindow>[]
      : safeWindows(s.windows, s.fetchedAt);
  if (windows.isEmpty) return SyncEntry(status: status);
  final fetched = s.fetchedAt.toUtc();
  return SyncEntry(
    status: status,
    plan: canonicalPlan(s.plan),
    fetchedAt: fetched.isAfter(at) ? at : fetched,
    windows: windows,
  );
}

/// Values kept through a passing failure count as current, as on the PC
/// ([inGrace]).
SyncStatus _statusOf(ProviderSnapshot s, DateTime now) => switch (s.status) {
  SnapshotStatus.ok => s.windows.isEmpty ? SyncStatus.none : SyncStatus.ok,
  _ when inGrace(s, now) && !s.cached => SyncStatus.ok,
  SnapshotStatus.stale || SnapshotStatus.error => SyncStatus.stale,
  SnapshotStatus.needsLogin || SnapshotStatus.rejected => SyncStatus.needsLogin,
  SnapshotStatus.notInstalled => SyncStatus.none,
};

/// What [decodeSyncPayload] made of a text.
sealed class SyncPayloadResult {
  const SyncPayloadResult();
}

class SyncPayloadRead extends SyncPayloadResult {
  const SyncPayloadRead(this.payload);
  final SyncPayload payload;
}

/// Written by a newer app than this one.
class SyncPayloadNewer extends SyncPayloadResult {
  const SyncPayloadNewer();
}

/// Damaged, too large or something else altogether.
class SyncPayloadUnreadable extends SyncPayloadResult {
  const SyncPayloadUnreadable();
}

/// How far the PC's clock may be ahead of the reader's.
const syncClockTolerance = Duration(minutes: 5);

/// Reads [SyncPayload.encode]'s text at [now]. Unknown services and fields
/// are ignored, unless there is no known service among those given; anything malformed or out of range in what is known, or an
/// upload from the future, makes the whole text unreadable, so that damage
/// never looks like a service without values. Never throws.
SyncPayloadResult decodeSyncPayload(String text, {required DateTime now}) {
  const bad = SyncPayloadUnreadable();
  if (text.length > syncPayloadMaxBytes ||
      utf8.encode(text).length > syncPayloadMaxBytes) {
    return bad;
  }
  final Object? json;
  try {
    json = jsonDecode(text);
  } on FormatException {
    return bad;
  }
  if (json is! Map<String, dynamic>) return bad;
  final version = json['version'];
  if (version is! int || version < _version) return bad;
  if (version > _version) return const SyncPayloadNewer();
  final uploadedAt = readTime(json['uploadedAt']);
  final providers = json['providers'];
  if (uploadedAt == null || providers is! Map<String, dynamic>) return bad;
  if (uploadedAt.isAfter(now.add(syncClockTolerance))) return bad;
  final read = <ProviderId, SyncEntry>{};
  for (final id in ProviderId.values) {
    if (id == ProviderId.deepseek || !providers.containsKey(id.name)) continue;
    final entry = _entry(providers[id.name], uploadedAt);
    if (entry == null) return bad;
    read[id] = entry;
  }
  // An empty map says that nothing is turned on; this one does not.
  if (read.isEmpty && providers.isNotEmpty) return bad;
  return SyncPayloadRead(
    SyncPayload._(uploadedAt: uploadedAt, providers: read),
  );
}

SyncEntry? _entry(Object? json, DateTime uploadedAt) {
  if (json is! Map<String, dynamic>) return null;
  final status = json['status'];
  final known = status is String ? SyncStatus.values.asNameMap()[status] : null;
  if (known == null) return null;
  // A status alone, or with all of the values.
  if (!json.containsKey('windows')) {
    return json.containsKey('fetchedAt') || json.containsKey('plan')
        ? null
        : SyncEntry(status: known);
  }
  final values = readSafeValues(json);
  if (values == null || values.windows.isEmpty) return null;
  if (values.fetchedAt.isAfter(uploadedAt)) return null;
  return SyncEntry(
    status: known,
    plan: values.plan,
    fetchedAt: values.fetchedAt,
    windows: values.windows,
  );
}
