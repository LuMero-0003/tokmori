import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../settings.dart' show readStringPref;

/// All the phone keeps: which Gist it reads, what was read last, when
/// GitHub was asked, and the display settings.
const phoneLinkKey = 'phone.link';
const phonePayloadKey = 'phone.payload';
const phoneRequestsKey = 'phone.requests';
const phoneSettingsKey = 'phone.settings';

/// Why the latest refresh brought nothing.
enum PhoneProblem {
  offline,

  /// The Gist is not there any more: unlinked on the PC.
  gone,
  rateLimited,

  /// Written by a newer PC app than this app can read.
  newer,
  unreadable,
}

/// The linked Gist. [generation] is another one for each linking, so an
/// answer to an earlier link is never taken for this one's, not even when
/// the same code was linked again.
class PhoneLinkRecord {
  const PhoneLinkRecord(this.gistId, this.generation);
  final String gistId;
  final int generation;
}

/// What the Gist said last.
class PhoneContent {
  const PhoneContent({this.payload, this.problem, this.etag});

  /// The last one that could be read; kept through every [problem].
  final SyncPayload? payload;

  /// Lasting ones only (gone, newer, unreadable): still so when GitHub
  /// answers "not modified", and in the next run.
  final PhoneProblem? problem;
  final String? etag;
}

/// Reads the linked Gist and keeps the answer. The app and the background
/// job each have one; what they share (the link, the answer with its etag,
/// the requests made) is on disk and read again before every use.
class PhoneSync {
  const PhoneSync({
    required this.prefs,
    required this.reader,
    required this.clock,
  });

  final SharedPreferences prefs;
  final GistReader reader;
  final DateTime Function() clock;

  /// Of the 60 an hour GitHub allows without a sign-in; the rest is left
  /// to others behind the same address.
  static const requestsPerHour = 40;

  /// The wait after a rate limit that did not say how long.
  static const _rateLimitWait = Duration(minutes: 15);

  /// No saved wait is longer: the reader caps it, a clock change may not.
  static const _maxWait = Duration(hours: 1);

  Map<String, dynamic>? _json(String key) {
    try {
      final json = jsonDecode(readStringPref(prefs, key) ?? 'null');
      return json is Map<String, dynamic> ? json : null;
    } on FormatException {
      return null;
    }
  }

  PhoneLinkRecord? get link => switch (_json(phoneLinkKey)) {
    {'id': final String id, 'generation': final int generation}
        when isGistId(id) =>
      PhoneLinkRecord(id, generation),
    _ => null,
  };

  /// Empty when what is kept is another link's or cannot be read.
  PhoneContent content(PhoneLinkRecord link) {
    final json = _json(phonePayloadKey);
    if (json == null || json['generation'] != link.generation) {
      return const PhoneContent();
    }
    final text = json['payload'];
    final payload = text is String ? _decode(text) : null;
    final problem = PhoneProblem.values.asNameMap()[json['problem']];
    final etag = json['etag'];
    // The etag speaks for content that is really here.
    final known = text == null ? problem != null : payload != null;
    return PhoneContent(
      payload: payload,
      problem: problem,
      etag: known && etag is String ? etag : null,
    );
  }

  SyncPayload? _decode(String text) =>
      switch (decodeSyncPayload(text, now: clock())) {
        SyncPayloadRead(:final payload) => payload,
        _ => null,
      };

  /// When the linked Gist was asked for last; null for never, and for a
  /// time ahead of the clock.
  DateTime? get refreshedAt {
    final at = readTime(_json(phoneRequestsKey)?['refreshedAt']);
    return at == null || at.isAfter(clock()) ? null : at;
  }

  /// Notes one more request to GitHub; false when none may be made now.
  /// Everything that asks api.github.com goes through here.
  Future<bool> reserveRequest({bool refresh = false}) async {
    await prefs.reload();
    final now = clock().toUtc();
    final json = _json(phoneRequestsKey) ?? const {};
    final blocked = readTime(json['blockedUntil']);
    if (blocked != null &&
        blocked.isAfter(now) &&
        !blocked.isAfter(now.add(_maxWait))) {
      return false;
    }
    final asked = json['asked'];
    final recent = [
      if (asked is List)
        for (final t in asked.map(readTime))
          if (t != null &&
              !t.isAfter(now) &&
              now.difference(t) < const Duration(hours: 1))
            t.toIso8601String(),
    ];
    if (recent.length >= requestsPerHour) return false;
    await prefs.setString(
      phoneRequestsKey,
      jsonEncode({
        'asked': [...recent, now.toIso8601String()],
        'refreshedAt': ?refresh ? now.toIso8601String() : json['refreshedAt'],
      }),
    );
    return true;
  }

  Future<void> _block(Duration? wait) => prefs.setString(
    phoneRequestsKey,
    jsonEncode({
      ...?_json(phoneRequestsKey),
      'blockedUntil': clock()
          .toUtc()
          .add(wait ?? _rateLimitWait)
          .toIso8601String(),
    }),
  );

  /// Links to [id] when its Gist can be read; otherwise nothing changes
  /// and the reason is given. [wanted] is asked once GitHub has answered:
  /// false drops the answer.
  Future<PhoneProblem?> linkTo(String id, {bool Function()? wanted}) async {
    if (!await reserveRequest(refresh: true)) return PhoneProblem.rateLimited;
    final (content, problem) = await _take(
      await reader.read(id),
      const PhoneContent(),
    );
    if (problem != null && problem != PhoneProblem.newer) return problem;
    if (!(wanted?.call() ?? true)) return null;
    final link = PhoneLinkRecord(id, Random.secure().nextInt(1 << 32));
    // The content first: without its link it counts for nothing.
    await _keep(link, content);
    await prefs.setString(
      phoneLinkKey,
      jsonEncode({'id': id, 'generation': link.generation}),
    );
    return null;
  }

  Future<void> unlink() async {
    await prefs.remove(phoneLinkKey);
    await prefs.remove(phonePayloadKey);
  }

  /// Asks for [link]'s Gist: what is known now, and what is wrong at the
  /// moment. Null when it is not the link any more.
  Future<(PhoneContent, PhoneProblem?)?> refresh(PhoneLinkRecord link) async {
    final allowed = await reserveRequest(refresh: true);
    if (this.link?.generation != link.generation) return null;
    final before = content(link);
    if (!allowed) return (before, PhoneProblem.rateLimited);
    final answer = await reader.read(link.gistId, etag: before.etag);
    await prefs.reload();
    final taken = await _take(answer, before);
    if (this.link?.generation != link.generation) return null;
    if (!identical(taken.$1, before)) await _keep(link, taken.$1);
    return taken;
  }

  /// What [r] makes of [before].
  Future<(PhoneContent, PhoneProblem?)> _take(
    GistReadResult r,
    PhoneContent before,
  ) async {
    switch (r) {
      case GistContent(:final text, :final etag):
        final read = decodeSyncPayload(text, now: clock());
        final problem = switch (read) {
          SyncPayloadRead() => null,
          SyncPayloadNewer() => PhoneProblem.newer,
          SyncPayloadUnreadable() => PhoneProblem.unreadable,
        };
        return (
          PhoneContent(
            payload: read is SyncPayloadRead ? read.payload : before.payload,
            problem: problem,
            etag: etag,
          ),
          problem,
        );
      case GistNotModified():
        return (before, before.problem);
      case GistReadFailed(reason: GistFailure.gone):
        return (
          PhoneContent(payload: before.payload, problem: PhoneProblem.gone),
          PhoneProblem.gone,
        );
      case GistReadFailed(reason: GistFailure.rateLimited, :final retryAfter):
        await _block(retryAfter);
        return (before, PhoneProblem.rateLimited);
      case GistReadFailed(reason: GistFailure.network):
        return (before, PhoneProblem.offline);
      case GistReadFailed():
        // An answer the reader did not know.
        return (before, PhoneProblem.unreadable);
    }
  }

  Future<void> _keep(PhoneLinkRecord link, PhoneContent c) => prefs.setString(
    phonePayloadKey,
    jsonEncode({
      'generation': link.generation,
      'payload': ?c.payload?.encode(),
      'problem': ?c.problem?.name,
      'etag': ?c.etag,
    }),
  );
}
