import 'dart:convert';

import 'display_rules.dart';
import 'models.dart';
import 'plan_rules.dart';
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

/// What the phone reads.
class SyncPayload {
  SyncPayload({
    required this.uploadedAt,
    required Map<ProviderId, SyncEntry> providers,
  }) : providers = Map.unmodifiable(providers);

  /// UTC, by the PC's clock.
  final DateTime uploadedAt;
  final Map<ProviderId, SyncEntry> providers;
}

/// The text the PC uploads for the enabled services' [snaps]: the format
/// version, [uploadedAt] and per service its [SyncStatus] and sanitised
/// values ([safeValuesJson]). Never a message, a failure or a balance;
/// DeepSeek (which has nothing else) is left out. Values restored from the
/// last run (`cached`) are not sent, only the service's status.
String encodeSyncPayload(
  Iterable<ProviderSnapshot> snaps, {
  required DateTime uploadedAt,
}) {
  String encode({required bool values}) => jsonEncode({
    'version': _version,
    'uploadedAt': uploadedAt.toUtc().toIso8601String(),
    'providers': {
      for (final s in snaps)
        if (s.provider != ProviderId.deepseek)
          s.provider.name: {
            'status': _statusOf(s, uploadedAt).name,
            if (values && !s.cached && s.windows.isNotEmpty)
              ...safeValuesJson(s),
          },
    },
  });
  final text = encode(values: true);
  // Cannot happen with the limits of [safeValuesJson]; never upload what
  // is not read.
  return utf8.encode(text).length > syncPayloadMaxBytes
      ? encode(values: false)
      : text;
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

/// Reads [encodeSyncPayload]'s text. Unknown services and fields are
/// ignored and a service that cannot be read is skipped. Never throws.
SyncPayloadResult decodeSyncPayload(String text) {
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
  final uploadedAt = DateTime.tryParse('${json['uploadedAt']}');
  final providers = json['providers'];
  if (uploadedAt == null || providers is! Map<String, dynamic>) return bad;
  return SyncPayloadRead(
    SyncPayload(
      uploadedAt: uploadedAt.toUtc(),
      providers: {
        for (final id in ProviderId.values)
          if (id != ProviderId.deepseek) id: ?_entry(providers[id.name]),
      },
    ),
  );
}

SyncEntry? _entry(Object? json) {
  if (json is! Map<String, dynamic>) return null;
  final status = SyncStatus.values.asNameMap()[json['status']];
  if (status == null) return null;
  if (!json.containsKey('windows')) return SyncEntry(status: status);
  final values = readSafeValues(json);
  if (values == null) return null;
  return SyncEntry(
    status: status,
    plan: planDisplayName(values.plan) == null ? null : values.plan,
    fetchedAt: values.fetchedAt,
    windows: values.windows,
  );
}
