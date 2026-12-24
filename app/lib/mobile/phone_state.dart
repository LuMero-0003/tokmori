import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../settings.dart' show readStringPref, sharedPrefsProvider;
import '../shared/clock_state.dart';

/// All the phone keeps: the Gist's id, the last payload that was read (as
/// it came) and the display settings.
const phoneLinkKey = 'phone.link';
const phonePayloadKey = 'phone.payload';
const phoneSettingsKey = 'phone.settings';

/// How old the last request may get while the app is on screen (GitHub
/// allows 60 an hour without a sign-in).
const phoneRefreshEvery = Duration(minutes: 3);

/// The wait after a rate limit that did not say how long.
const _rateLimitWait = Duration(minutes: 15);

@immutable
class PhoneSettings {
  const PhoneSettings({
    this.themeMode = ThemeMode.system,
    this.showRemaining = false,
  });

  final ThemeMode themeMode;
  final bool showRemaining;

  PhoneSettings copyWith({ThemeMode? themeMode, bool? showRemaining}) =>
      PhoneSettings(
        themeMode: themeMode ?? this.themeMode,
        showRemaining: showRemaining ?? this.showRemaining,
      );

  static PhoneSettings read(SharedPreferences prefs) {
    final Object? json;
    try {
      json = jsonDecode(readStringPref(prefs, phoneSettingsKey) ?? '{}');
    } on FormatException {
      return const PhoneSettings();
    }
    if (json is! Map) return const PhoneSettings();
    return PhoneSettings(
      themeMode:
          ThemeMode.values.asNameMap()[json['themeMode']] ?? ThemeMode.system,
      showRemaining: json['showRemaining'] == true,
    );
  }

  Future<void> write(SharedPreferences prefs) => prefs.setString(
    phoneSettingsKey,
    jsonEncode({'themeMode': themeMode.name, 'showRemaining': showRemaining}),
  );
}

class PhoneSettingsNotifier extends Notifier<PhoneSettings> {
  @override
  PhoneSettings build() => PhoneSettings.read(ref.watch(sharedPrefsProvider));

  /// [change] gets the settings as they are now, not as a page last drew
  /// them.
  Future<void> update(PhoneSettings Function(PhoneSettings s) change) {
    state = change(state);
    return state.write(ref.read(sharedPrefsProvider));
  }
}

final phoneSettingsProvider =
    NotifierProvider<PhoneSettingsNotifier, PhoneSettings>(
      PhoneSettingsNotifier.new,
    );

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

@immutable
class PhoneLinkState {
  const PhoneLinkState({
    this.gistId,
    this.payload,
    this.problem,
    this.busy = false,
  });

  /// Null while not linked.
  final String? gistId;

  /// The last one read, also from an earlier run; kept through every
  /// [problem].
  final SyncPayload? payload;
  final PhoneProblem? problem;
  final bool busy;
}

final gistReaderProvider = Provider<GistReader>(
  (ref) => GistReader(
    client: ref.watch(httpClientProvider),
    clock: ref.watch(clockProvider),
  ),
);

class PhoneLink extends Notifier<PhoneLinkState> {
  /// The refresh under way, shared by everyone who asks meanwhile.
  Future<void>? _running;
  DateTime? _askedAt;

  /// No request before this: GitHub said to wait.
  DateTime? _blockedUntil;

  /// Of the last answer with content, and what was wrong with it (still
  /// so when GitHub answers "not modified").
  String? _etag;
  PhoneProblem? _contentProblem;

  @override
  PhoneLinkState build() {
    final prefs = ref.read(sharedPrefsProvider);
    final id = readStringPref(prefs, phoneLinkKey);
    if (id == null || !isGistId(id)) return const PhoneLinkState();
    final saved = readStringPref(prefs, phonePayloadKey);
    return PhoneLinkState(
      gistId: id,
      payload: switch (saved == null
          ? null
          : decodeSyncPayload(saved, now: _now())) {
        SyncPayloadRead(:final payload) => payload,
        _ => null,
      },
    );
  }

  DateTime _now() => ref.read(clockProvider)();

  /// Links to [id] when its Gist can be read; otherwise nothing changes
  /// and the reason is returned.
  Future<PhoneProblem?> link(String id) async {
    if (_blocked) return PhoneProblem.rateLimited;
    _askedAt = _now();
    final r = await ref.read(gistReaderProvider).read(id);
    if (!ref.mounted) return null;
    final (problem, text) = _take(r);
    if (problem != null && problem != PhoneProblem.newer) {
      _etag = null;
      return problem;
    }
    final prefs = ref.read(sharedPrefsProvider);
    state = PhoneLinkState(
      gistId: id,
      payload: _payloadIn(text),
      problem: problem,
    );
    await prefs.setString(phoneLinkKey, id);
    if (state.payload != null) {
      await prefs.setString(phonePayloadKey, state.payload!.encode());
    }
    return null;
  }

  Future<void> unlink() async {
    _etag = null;
    _running = null;
    state = const PhoneLinkState();
    final prefs = ref.read(sharedPrefsProvider);
    await prefs.remove(phoneLinkKey);
    await prefs.remove(phonePayloadKey);
  }

  bool get _blocked => _blockedUntil?.isAfter(_now()) ?? false;

  /// Asks when the last request is [phoneRefreshEvery] old.
  Future<void> refreshIfDue() async {
    final asked = _askedAt;
    if (asked != null && _now().difference(asked) < phoneRefreshEvery) return;
    await refresh();
  }

  Future<void> refresh() {
    final id = state.gistId;
    if (id == null || _blocked) return Future.value();
    final running = _running;
    if (running != null) return running;
    late final Future<void> f;
    f = _refresh(id).whenComplete(() {
      if (identical(_running, f)) _running = null;
    });
    return _running = f;
  }

  Future<void> _refresh(String id) async {
    final old = state;
    state = PhoneLinkState(
      gistId: id,
      payload: old.payload,
      problem: old.problem,
      busy: true,
    );
    _askedAt = _now();
    final r = await ref.read(gistReaderProvider).read(id, etag: _etag);
    // Unlinked (or linked to another PC) meanwhile.
    if (!ref.mounted || state.gistId != id) return;
    final (problem, text) = _take(r);
    final payload = _payloadIn(text);
    state = PhoneLinkState(
      gistId: id,
      payload: payload ?? old.payload,
      problem: problem,
    );
    if (payload != null) {
      await ref
          .read(sharedPrefsProvider)
          .setString(phonePayloadKey, state.payload!.encode());
    }
  }

  SyncPayload? _payloadIn(String? text) =>
      switch (text == null ? null : decodeSyncPayload(text, now: _now())) {
        SyncPayloadRead(:final payload) => payload,
        _ => null,
      };

  /// What is wrong with an answer, and its text when it had one.
  (PhoneProblem?, String?) _take(GistReadResult r) {
    switch (r) {
      case GistContent(:final text, :final etag):
        _etag = etag;
        _contentProblem = switch (decodeSyncPayload(text, now: _now())) {
          SyncPayloadRead() => null,
          SyncPayloadNewer() => PhoneProblem.newer,
          SyncPayloadUnreadable() => PhoneProblem.unreadable,
        };
        return (_contentProblem, text);
      case GistNotModified():
        return (_contentProblem, null);
      case GistReadFailed(:final reason, :final retryAfter):
        if (reason == GistFailure.rateLimited) {
          _blockedUntil = _now().add(retryAfter ?? _rateLimitWait);
        }
        return (
          switch (reason) {
            GistFailure.gone => PhoneProblem.gone,
            GistFailure.rateLimited => PhoneProblem.rateLimited,
            GistFailure.network => PhoneProblem.offline,
            // The reader reports no other; an answer it did not know.
            _ => PhoneProblem.unreadable,
          },
          null,
        );
    }
  }
}

final phoneLinkProvider = NotifierProvider<PhoneLink, PhoneLinkState>(
  PhoneLink.new,
);
