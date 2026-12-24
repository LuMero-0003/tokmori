import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import '../settings.dart'
    show WidgetPeriod, readStringPref, sharedPrefsProvider;
import '../shared/clock_state.dart';
import 'home_widget_host.dart';
import 'phone_sync.dart';

export 'phone_sync.dart';

/// How old the last request may get while the app is on screen (GitHub
/// allows 60 an hour without a sign-in).
const phoneRefreshEvery = Duration(minutes: 3);

@immutable
class PhoneSettings {
  const PhoneSettings({
    this.themeMode = ThemeMode.system,
    this.showRemaining = false,
    this.widgetPeriod = WidgetPeriod.fiveHour,
    this.hideOnLockScreen = false,
  });

  final ThemeMode themeMode;
  final bool showRemaining;

  /// Which limits a widget shows until its own label is tapped.
  final WidgetPeriod widgetPeriod;

  /// A widget on the lock screen shows no usage.
  final bool hideOnLockScreen;

  PhoneSettings copyWith({
    ThemeMode? themeMode,
    bool? showRemaining,
    WidgetPeriod? widgetPeriod,
    bool? hideOnLockScreen,
  }) => PhoneSettings(
    themeMode: themeMode ?? this.themeMode,
    showRemaining: showRemaining ?? this.showRemaining,
    widgetPeriod: widgetPeriod ?? this.widgetPeriod,
    hideOnLockScreen: hideOnLockScreen ?? this.hideOnLockScreen,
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
      widgetPeriod:
          WidgetPeriod.values.asNameMap()[json['widgetPeriod']] ??
          WidgetPeriod.fiveHour,
      hideOnLockScreen: json['hideOnLockScreen'] == true,
    );
  }

  Future<bool> write(SharedPreferences prefs) => prefs.setString(
    phoneSettingsKey,
    jsonEncode({
      'themeMode': themeMode.name,
      'showRemaining': showRemaining,
      'widgetPeriod': widgetPeriod.name,
      'hideOnLockScreen': hideOnLockScreen,
    }),
  );
}

class PhoneSettingsNotifier extends Notifier<PhoneSettings> {
  @override
  PhoneSettings build() => PhoneSettings.read(ref.watch(sharedPrefsProvider));

  /// Done once what [state] holds is saved, where the widget reads it.
  Future<void> saved = Future.value();

  /// [change] gets the settings as they are now, not as a page last drew
  /// them. What cannot be saved is taken back.
  Future<void> update(PhoneSettings Function(PhoneSettings s) change) {
    final before = state;
    final after = change(before);
    saved = _save(after, before);
    state = after;
    return saved;
  }

  Future<void> _save(PhoneSettings after, PhoneSettings before) async {
    if (await after.write(ref.read(sharedPrefsProvider))) return;
    debugPrint('phone: the settings could not be saved');
    if (ref.mounted && identical(state, after)) state = before;
  }
}

final phoneSettingsProvider =
    NotifierProvider<PhoneSettingsNotifier, PhoneSettings>(
      PhoneSettingsNotifier.new,
    );

@immutable
class PhoneLinkState {
  const PhoneLinkState({
    this.link,
    this.payload,
    this.problem,
    this.busy = false,
  });

  /// Null while not linked.
  final PhoneLinkRecord? link;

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

final phoneSyncProvider = Provider<PhoneSync>(
  (ref) => PhoneSync(
    prefs: ref.watch(sharedPrefsProvider),
    reader: ref.watch(gistReaderProvider),
    clock: ref.watch(clockProvider),
  ),
);

class PhoneLink extends Notifier<PhoneLinkState> {
  /// The refresh under way, shared by everyone who asks meanwhile.
  Future<void>? _running;

  /// Counts linking and unlinking: an attempt that is not the latest is
  /// dropped.
  int _attempt = 0;

  PhoneSync get _sync => ref.read(phoneSyncProvider);

  @override
  PhoneLinkState build() => _saved();

  PhoneLinkState _saved({bool busy = false}) {
    final link = _sync.link;
    if (link == null) return const PhoneLinkState();
    final c = _sync.content(link);
    return PhoneLinkState(
      link: link,
      payload: c.payload,
      problem: c.problem,
      busy: busy,
    );
  }

  /// Links to [id] when its Gist can be read; otherwise nothing changes
  /// and the reason is returned.
  Future<PhoneProblem?> link(String id) async {
    final attempt = ++_attempt;
    final problem = await _sync.linkTo(
      id,
      wanted: () => ref.mounted && attempt == _attempt,
    );
    if (ref.mounted && problem == null) {
      _running = null;
      state = _saved();
    }
    return problem;
  }

  Future<void> unlink() async {
    _attempt++;
    _running = null;
    // The widget first: ended here, it shows nothing any more. Then the
    // disk: the widget reads it as soon as the state changes.
    await ref.read(homeWidgetProvider)(null, ref.read(phoneSettingsProvider));
    final done = await _sync.unlink();
    if (!ref.mounted) return;
    state = done
        ? const PhoneLinkState()
        : PhoneLinkState(
            link: state.link,
            payload: state.payload,
            problem: PhoneProblem.unsaved,
          );
  }

  /// Takes up what the background job stored, then asks when the last
  /// request is [phoneRefreshEvery] old.
  Future<void> refreshIfDue() async {
    final attempt = _attempt;
    await ref.read(sharedPrefsProvider).reload();
    if (!ref.mounted || attempt != _attempt) return;
    final now = state;
    if (now.link == null || now.busy) return;
    final saved = _saved();
    // What is wrong only at the moment stays until the next request.
    state = PhoneLinkState(
      link: saved.link,
      // What the phone could not store is still known here.
      payload:
          saved.payload ??
          (saved.link?.generation == now.link?.generation ? now.payload : null),
      problem: saved.problem ?? now.problem,
    );
    final asked = _sync.refreshedAt;
    if (asked != null &&
        ref.read(clockProvider)().difference(asked) < phoneRefreshEvery) {
      return;
    }
    await refresh();
  }

  Future<void> refresh() {
    final link = state.link;
    if (link == null) return Future.value();
    final running = _running;
    if (running != null) return running;
    late final Future<void> f;
    f = _refresh(link).whenComplete(() {
      if (identical(_running, f)) _running = null;
    });
    return _running = f;
  }

  Future<void> _refresh(PhoneLinkRecord link) async {
    bool current() => ref.mounted && state.link?.generation == link.generation;
    PhoneLinkState next(
      SyncPayload? payload,
      PhoneProblem? problem, {
      bool busy = false,
    }) => PhoneLinkState(
      link: link,
      payload: payload,
      problem: problem,
      busy: busy,
    );
    state = next(state.payload, state.problem, busy: true);
    try {
      final r = await _sync.refresh(link);
      // Unlinked, or linked anew, meanwhile.
      if (r == null || !current()) return;
      state = next(r.$1.payload, r.$2);
    } finally {
      if (current() && state.busy) state = next(state.payload, state.problem);
    }
  }
}

final phoneLinkProvider = NotifierProvider<PhoneLink, PhoneLinkState>(
  PhoneLink.new,
);
