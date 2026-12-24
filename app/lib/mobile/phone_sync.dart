import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../settings.dart' show readStringPref;

/// All the phone keeps: which Gist it reads, what was read last, when
/// GitHub was asked, and the display settings.
const phoneLinkKey = 'phone.link';
const phonePayloadKey = 'phone.payload';
const phoneRequestsKey = 'phone.requests';

/// Until when GitHub wants no request: apart from [phoneRequestsKey], so
/// that noting a request never takes it away.
const phoneBlockedKey = 'phone.blocked';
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

  /// The phone could not store what was read or changed.
  unsaved,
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
/// job each have one, in Flutter engines of their own; what they share (the
/// link, the answer with its etag, the requests made) is on disk, read
/// again right before every change and merged with it.
///
/// There is no lock between the two. What can still go wrong when both act
/// within the same few milliseconds: one of two requests is not counted
/// ([requestsPerHour] leaves room for that), or an answer to the link
/// before takes the place of the new link's, which then counts as nothing
/// read ([content]) until the next refresh.
class PhoneSync {
  PhoneSync({required this.prefs, required this.reader, required this.clock});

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

  /// What this engine does with the requests goes one after the other.
  Future<void> _turn = Future.value();

  Future<T> _inTurn<T>(Future<T> Function() step) {
    final done = _turn.then((_) => step());
    // The caller gets an error; the next step does not wait for one.
    _turn = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<bool> _write(String key, String value) async {
    final ok = await prefs.setString(key, value);
    if (!ok) debugPrint('phone: $key could not be saved');
    return ok;
  }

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
    if (json == null ||
        json['id'] != link.gistId ||
        json['generation'] != link.generation) {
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

  /// Until when GitHub wants no request, when that is still to come.
  DateTime? _blockedUntil(DateTime now) {
    final t = readTime(readStringPref(prefs, phoneBlockedKey));
    return t != null && t.isAfter(now) && !t.isAfter(now.add(_maxWait))
        ? t
        : null;
  }

  /// Notes one more request to GitHub; false when none may be made now, or
  /// when it could not be noted. Everything that asks api.github.com goes
  /// through here.
  Future<bool> reserveRequest() async =>
      await _inTurn(() => _reserve(refresh: false)) == null;

  /// Null when the request may go out.
  Future<PhoneProblem?> _reserve({required bool refresh}) async {
    await prefs.reload();
    final now = clock().toUtc();
    if (_blockedUntil(now) != null) return PhoneProblem.rateLimited;
    final json = _json(phoneRequestsKey) ?? const {};
    final asked = json['asked'];
    final recent = [
      if (asked is List)
        for (final t in asked.map(readTime))
          if (t != null &&
              !t.isAfter(now) &&
              now.difference(t) < const Duration(hours: 1))
            t.toIso8601String(),
    ];
    if (recent.length >= requestsPerHour) return PhoneProblem.rateLimited;
    final noted = await _write(
      phoneRequestsKey,
      jsonEncode({
        'asked': [...recent, now.toIso8601String()],
        'refreshedAt': ?refresh ? now.toIso8601String() : json['refreshedAt'],
      }),
    );
    return noted ? null : PhoneProblem.unsaved;
  }

  /// GitHub wants no request for [wait]; never shortens a longer one.
  Future<void> block(Duration? wait) => _inTurn(() async {
    await prefs.reload();
    final now = clock().toUtc();
    final until = now.add(wait ?? _rateLimitWait);
    final before = _blockedUntil(now);
    if (before != null && !until.isAfter(before)) return;
    // Not saved: the next request is told the same again.
    await _write(phoneBlockedKey, until.toIso8601String());
  });

  /// Links to [id] when its Gist can be read; otherwise nothing changes
  /// and the reason is given. [wanted] is asked once GitHub has answered:
  /// false drops the answer.
  Future<PhoneProblem?> linkTo(String id, {bool Function()? wanted}) async {
    final refused = await _inTurn(() => _reserve(refresh: true));
    if (refused != null) return refused;
    final (content, problem) = await _take(
      await reader.read(id),
      const PhoneContent(),
    );
    if (problem != null && problem != PhoneProblem.newer) return problem;
    if (!(wanted?.call() ?? true)) return null;
    final link = PhoneLinkRecord(id, Random.secure().nextInt(1 << 32));
    // The content first: without its link it counts for nothing.
    final saved =
        await _keep(link, content) &&
        await _write(
          phoneLinkKey,
          jsonEncode({'id': id, 'generation': link.generation}),
        );
    // A reload under way meanwhile may have brought back what was before.
    await prefs.reload();
    return saved ? null : PhoneProblem.unsaved;
  }

  /// False when the link could not be taken off the disk.
  Future<bool> unlink() async {
    final done = await prefs.remove(phoneLinkKey);
    // Without its link it counts for nothing.
    if (done && !await prefs.remove(phonePayloadKey)) {
      debugPrint('phone: $phonePayloadKey could not be removed');
    }
    await prefs.reload();
    return done;
  }

  bool _isLink(PhoneLinkRecord l) => switch (link) {
    final now? => now.gistId == l.gistId && now.generation == l.generation,
    null => false,
  };

  /// Asks for [link]'s Gist: what is known now, and what is wrong at the
  /// moment. Null when it is not the link any more.
  Future<(PhoneContent, PhoneProblem?)?> refresh(PhoneLinkRecord link) async {
    final refused = await _inTurn(() => _reserve(refresh: true));
    if (!_isLink(link)) return null;
    final before = content(link);
    if (refused != null) return (before, refused);
    final answer = await reader.read(link.gistId, etag: before.etag);
    final taken = await _take(answer, before);
    await prefs.reload();
    if (!_isLink(link)) return null;
    if (identical(taken.$1, before) || await _keep(link, taken.$1)) {
      return taken;
    }
    return (taken.$1, taken.$2 ?? PhoneProblem.unsaved);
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
        await block(retryAfter);
        return (before, PhoneProblem.rateLimited);
      case GistReadFailed(reason: GistFailure.network):
        return (before, PhoneProblem.offline);
      case GistReadFailed():
        // An answer the reader did not know.
        return (before, PhoneProblem.unreadable);
    }
  }

  /// In one piece with the link it is of: another link never shows it.
  Future<bool> _keep(PhoneLinkRecord link, PhoneContent c) => _write(
    phonePayloadKey,
    jsonEncode({
      'id': link.gistId,
      'generation': link.generation,
      'payload': ?c.payload?.encode(),
      'problem': ?c.problem?.name,
      'etag': ?c.etag,
    }),
  );
}
