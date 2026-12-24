import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

enum WindowMode { dashboard, widget }

enum WidgetPin { desktop, alwaysOnTop }

enum UpdatePolicy { auto, notifyOnly }

/// Which limit the widget's rings and reset clock show.
enum WidgetPeriod { fiveHour, weekly }

const allowedPollMinutes = [1, 5, 15];
const settingsKey = 'settings.v1';

const Object _unset = Object();

/// User settings, persisted as JSON in shared_preferences under
/// [settingsKey]. Unreadable fields fall back to their defaults one by one.
@immutable
class Settings {
  final int pollMinutes;
  final List<int> thresholds;
  final bool notifications;
  final ThemeMode themeMode;
  final bool launchAtStartup;

  /// A launch at Windows startup opens the widget (only with
  /// [launchAtStartup]).
  final bool launchWidgetAtStartup;
  final WidgetPin widgetPin;

  /// The widget cannot be moved or resized.
  final bool widgetLocked;
  final bool showMori;
  final bool showRemaining;
  final Set<ProviderId> enabled;
  final WindowMode lastMode;

  /// Per mode name: `[x, y, w, h]` in logical pixels, where the user last
  /// put the window before 0.3.6. Read once, when [layoutBounds] has
  /// nothing for that mode yet; never written again.
  final Map<String, List<double>> bounds;

  /// Per display layout ([layoutKeyOf] in window_geometry.dart), per mode
  /// name: the visible rect chosen on that layout, as
  /// `[monitor, x, y, w, h, dpi]` ([SavedPlace]: physical px relative to
  /// that monitor). At most [maxRememberedLayouts], the most recently used
  /// last.
  final Map<String, Map<String, List<double>>> layoutBounds;

  /// A dragged window (and the widget's resized edge) sticks to the
  /// screens' edges ("가장자리에 붙이기").
  final bool snapEdges;
  final UpdatePolicy updatePolicy;

  /// Last release version the user chose to skip in notify-only mode.
  final String? skippedVersion;

  /// Closing the dashboard switches to the widget; off, it quits the app.
  final bool closeToWidget;

  /// Usage statistics: limit usage is recorded and local logs are read
  /// (only while the statistics page is open).
  final bool statsEnabled;

  /// The first-run connection check is done (or was never needed: a file
  /// saved before 0.3.0 reads as true). False only for a fresh install.
  final bool providersChecked;

  /// The user agreed that the app reads the DeepSeek API key stored on
  /// this PC. Turning DeepSeek off clears it.
  final bool deepseekConsent;

  /// The dashboard's "DeepSeek을 연결할 수 있어요" notice was closed.
  final bool deepseekHintDismissed;

  /// Settings' "진단" section is unfolded.
  final bool diagnosticsExpanded;

  /// The widget shows the 5-hour or the weekly limits.
  final WidgetPeriod widgetPeriod;

  /// The Gist the phone reads (see `MobileLink`); null while not linked.
  /// Never part of the diagnostics or a log.
  final String? mobileGistId;

  /// Settings' "모바일 연결" section is unfolded.
  final bool mobileLinkExpanded;

  const Settings({
    this.pollMinutes = 5,
    this.thresholds = const [80, 95],
    this.notifications = true,
    this.themeMode = ThemeMode.system,
    this.launchAtStartup = true,
    this.launchWidgetAtStartup = false,
    this.widgetPin = WidgetPin.desktop,
    this.widgetLocked = false,
    this.showMori = true,
    this.showRemaining = false,
    this.enabled = const {
      ProviderId.claude,
      ProviderId.codex,
      ProviderId.antigravity,
    },
    this.lastMode = WindowMode.dashboard,
    this.bounds = const {},
    this.layoutBounds = const {},
    this.snapEdges = true,
    this.updatePolicy = UpdatePolicy.auto,
    this.skippedVersion,
    this.closeToWidget = true,
    this.statsEnabled = true,
    this.providersChecked = true,
    this.deepseekConsent = false,
    this.deepseekHintDismissed = false,
    this.diagnosticsExpanded = false,
    this.widgetPeriod = WidgetPeriod.fiveHour,
    this.mobileGistId,
    this.mobileLinkExpanded = false,
  });

  Settings copyWith({
    int? pollMinutes,
    List<int>? thresholds,
    bool? notifications,
    ThemeMode? themeMode,
    bool? launchAtStartup,
    bool? launchWidgetAtStartup,
    WidgetPin? widgetPin,
    bool? widgetLocked,
    bool? showMori,
    bool? showRemaining,
    Set<ProviderId>? enabled,
    WindowMode? lastMode,
    Map<String, List<double>>? bounds,
    Map<String, Map<String, List<double>>>? layoutBounds,
    bool? snapEdges,
    UpdatePolicy? updatePolicy,
    Object? skippedVersion = _unset,
    bool? closeToWidget,
    bool? statsEnabled,
    bool? providersChecked,
    bool? deepseekConsent,
    bool? deepseekHintDismissed,
    bool? diagnosticsExpanded,
    WidgetPeriod? widgetPeriod,
    Object? mobileGistId = _unset,
    bool? mobileLinkExpanded,
  }) => Settings(
    pollMinutes: pollMinutes ?? this.pollMinutes,
    thresholds: thresholds ?? this.thresholds,
    notifications: notifications ?? this.notifications,
    themeMode: themeMode ?? this.themeMode,
    launchAtStartup: launchAtStartup ?? this.launchAtStartup,
    launchWidgetAtStartup: launchWidgetAtStartup ?? this.launchWidgetAtStartup,
    widgetPin: widgetPin ?? this.widgetPin,
    widgetLocked: widgetLocked ?? this.widgetLocked,
    showMori: showMori ?? this.showMori,
    showRemaining: showRemaining ?? this.showRemaining,
    enabled: enabled ?? this.enabled,
    lastMode: lastMode ?? this.lastMode,
    bounds: bounds ?? this.bounds,
    layoutBounds: layoutBounds ?? this.layoutBounds,
    snapEdges: snapEdges ?? this.snapEdges,
    updatePolicy: updatePolicy ?? this.updatePolicy,
    skippedVersion: identical(skippedVersion, _unset)
        ? this.skippedVersion
        : skippedVersion as String?,
    closeToWidget: closeToWidget ?? this.closeToWidget,
    statsEnabled: statsEnabled ?? this.statsEnabled,
    providersChecked: providersChecked ?? this.providersChecked,
    deepseekConsent: deepseekConsent ?? this.deepseekConsent,
    deepseekHintDismissed: deepseekHintDismissed ?? this.deepseekHintDismissed,
    diagnosticsExpanded: diagnosticsExpanded ?? this.diagnosticsExpanded,
    widgetPeriod: widgetPeriod ?? this.widgetPeriod,
    mobileGistId: identical(mobileGistId, _unset)
        ? this.mobileGistId
        : mobileGistId as String?,
    mobileLinkExpanded: mobileLinkExpanded ?? this.mobileLinkExpanded,
  );

  /// Providers to show, in the fixed display order.
  List<ProviderId> get visibleProviders => [
    for (final id in ProviderId.values)
      if (enabled.contains(id)) id,
  ];

  Map<String, dynamic> toJson() => {
    'pollMinutes': pollMinutes,
    'thresholds': thresholds,
    'notifications': notifications,
    'themeMode': themeMode.name,
    'launchAtStartup': launchAtStartup,
    'launchWidgetAtStartup': launchWidgetAtStartup,
    'widgetPin': widgetPin.name,
    'widgetLocked': widgetLocked,
    'showMori': showMori,
    'showRemaining': showRemaining,
    'enabled': [for (final id in visibleProviders) id.name],
    'lastMode': lastMode.name,
    'bounds': bounds,
    'layoutBounds': layoutBounds,
    'snapEdges': snapEdges,
    'updatePolicy': updatePolicy.name,
    if (skippedVersion != null) 'skippedVersion': skippedVersion,
    'closeToWidget': closeToWidget,
    'statsEnabled': statsEnabled,
    'providersChecked': providersChecked,
    'deepseekConsent': deepseekConsent,
    'deepseekHintDismissed': deepseekHintDismissed,
    'diagnosticsExpanded': diagnosticsExpanded,
    'widgetPeriod': widgetPeriod.name,
    if (mobileGistId != null) 'mobileGistId': mobileGistId,
    'mobileLinkExpanded': mobileLinkExpanded,
  };

  factory Settings.fromJson(Map<String, dynamic> json) {
    const d = Settings();
    T pick<T extends Enum>(List<T> values, Object? v, T fallback) =>
        v is String ? (values.asNameMap()[v] ?? fallback) : fallback;
    bool flag(Object? v, bool fallback) => v is bool ? v : fallback;

    final poll = json['pollMinutes'];
    final rawThresholds = json['thresholds'];
    final thresholds = rawThresholds is List
        ? ({
            for (final t in rawThresholds)
              if (t is int && t > 0 && t <= 100) t,
          }.toList()..sort())
        : d.thresholds;
    final rawEnabled = json['enabled'];
    final enabled = rawEnabled is List
        ? <ProviderId>{
            for (final e in rawEnabled)
              if (e is String && ProviderId.values.asNameMap()[e] != null)
                ProviderId.values.asNameMap()[e]!,
          }
        : {...d.enabled};
    final bounds = _readBounds(json['bounds']);
    final rawLayouts = json['layoutBounds'];
    final layoutBounds = <String, Map<String, List<double>>>{};
    if (rawLayouts is Map) {
      for (final e in rawLayouts.entries) {
        final key = e.key;
        if (key is! String || key.isEmpty || key.length > maxLayoutKeyLength) {
          continue;
        }
        // Layouts saved in an earlier format (four values) are dropped.
        final b = _readBounds(e.value, lengths: const {6, 7});
        if (b.isNotEmpty) layoutBounds[key] = b;
      }
    }
    // The most recent ones, should a file hold more.
    while (layoutBounds.length > maxRememberedLayouts) {
      layoutBounds.remove(layoutBounds.keys.first);
    }
    final skipped = json['skippedVersion'];
    final gist = json['mobileGistId'];
    final consent = flag(json['deepseekConsent'], d.deepseekConsent);
    // DeepSeek's key is never read without consent.
    if (!consent) enabled.remove(ProviderId.deepseek);

    return Settings(
      pollMinutes: poll is int && allowedPollMinutes.contains(poll)
          ? poll
          : d.pollMinutes,
      thresholds: thresholds.isEmpty ? d.thresholds : thresholds,
      notifications: flag(json['notifications'], d.notifications),
      themeMode: pick(ThemeMode.values, json['themeMode'], d.themeMode),
      // A saved file always has this key, so the new "on" default only
      // reaches fresh installs; a saved choice is kept.
      launchAtStartup: flag(json['launchAtStartup'], d.launchAtStartup),
      launchWidgetAtStartup: flag(
        json['launchWidgetAtStartup'],
        d.launchWidgetAtStartup,
      ),
      widgetPin: pick(WidgetPin.values, json['widgetPin'], d.widgetPin),
      widgetLocked: flag(json['widgetLocked'], d.widgetLocked),
      showMori: flag(json['showMori'], d.showMori),
      showRemaining: flag(json['showRemaining'], d.showRemaining),
      enabled: enabled,
      lastMode: pick(WindowMode.values, json['lastMode'], d.lastMode),
      bounds: bounds,
      layoutBounds: layoutBounds,
      snapEdges: flag(json['snapEdges'], d.snapEdges),
      updatePolicy: pick(
        UpdatePolicy.values,
        json['updatePolicy'],
        d.updatePolicy,
      ),
      skippedVersion: skipped is String ? skipped : null,
      closeToWidget: flag(json['closeToWidget'], d.closeToWidget),
      statsEnabled: flag(json['statsEnabled'], d.statsEnabled),
      // Missing in files saved before 0.3.0: those users are never probed.
      providersChecked: flag(json['providersChecked'], true),
      deepseekConsent: consent,
      deepseekHintDismissed: flag(
        json['deepseekHintDismissed'],
        d.deepseekHintDismissed,
      ),
      diagnosticsExpanded: flag(
        json['diagnosticsExpanded'],
        d.diagnosticsExpanded,
      ),
      widgetPeriod: pick(
        WidgetPeriod.values,
        json['widgetPeriod'],
        d.widgetPeriod,
      ),
      mobileGistId: gist is String && isGistId(gist) ? gist : null,
      mobileLinkExpanded: flag(
        json['mobileLinkExpanded'],
        d.mobileLinkExpanded,
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Settings &&
      other.pollMinutes == pollMinutes &&
      _listEq(other.thresholds, thresholds) &&
      other.notifications == notifications &&
      other.themeMode == themeMode &&
      other.launchAtStartup == launchAtStartup &&
      other.launchWidgetAtStartup == launchWidgetAtStartup &&
      other.widgetPin == widgetPin &&
      other.widgetLocked == widgetLocked &&
      other.showMori == showMori &&
      other.showRemaining == showRemaining &&
      other.enabled.length == enabled.length &&
      other.enabled.containsAll(enabled) &&
      other.lastMode == lastMode &&
      _boundsEq(other.bounds, bounds) &&
      _layoutsEq(other.layoutBounds, layoutBounds) &&
      other.snapEdges == snapEdges &&
      other.updatePolicy == updatePolicy &&
      other.skippedVersion == skippedVersion &&
      other.closeToWidget == closeToWidget &&
      other.statsEnabled == statsEnabled &&
      other.providersChecked == providersChecked &&
      other.deepseekConsent == deepseekConsent &&
      other.deepseekHintDismissed == deepseekHintDismissed &&
      other.diagnosticsExpanded == diagnosticsExpanded &&
      other.widgetPeriod == widgetPeriod &&
      other.mobileGistId == mobileGistId &&
      other.mobileLinkExpanded == mobileLinkExpanded;

  @override
  int get hashCode => Object.hash(
    pollMinutes,
    Object.hashAll(thresholds),
    notifications,
    themeMode,
    launchAtStartup,
    launchWidgetAtStartup,
    widgetPin,
    widgetLocked,
    showMori,
    showRemaining,
    Object.hashAllUnordered(enabled),
    lastMode,
    Object.hash(
      Object.hashAllUnordered(
        bounds.entries.map((e) => Object.hash(e.key, Object.hashAll(e.value))),
      ),
      Object.hashAll(layoutBounds.keys),
      snapEdges,
    ),
    updatePolicy,
    skippedVersion,
    closeToWidget,
    statsEnabled,
    providersChecked,
    deepseekConsent,
    Object.hash(
      deepseekHintDismissed,
      diagnosticsExpanded,
      widgetPeriod,
      mobileGistId,
      mobileLinkExpanded,
    ),
  );
}

enum CloseAction { toWidget, quit }

/// What closing the window does (its X, Alt+F4, the taskbar, WM_CLOSE):
/// the dashboard quits only when [Settings.closeToWidget] is off; the
/// widget (or a window not attached yet) never quits this way.
CloseAction closeAction(WindowMode? mode, Settings s) =>
    mode == WindowMode.dashboard && !s.closeToWidget
    ? CloseAction.quit
    : CloseAction.toWidget;

/// Command line argument the Windows startup entry passes, so a launch at
/// sign-in can be told apart from one by the user.
const autostartArg = '--autostart';

/// The mode to open in: [resume] for the run after an update, the widget
/// for a launch at Windows startup when the user asked for that, otherwise
/// the last mode used.
WindowMode startupMode(Settings s, List<String> args, {WindowMode? resume}) =>
    resume ??
    (args.contains(autostartArg) && s.launchAtStartup && s.launchWidgetAtStartup
        ? WindowMode.widget
        : s.lastMode);

/// The mode the swap script asked for ("--resume-widget"), only in the run
/// it started ("--after-update"); else null.
WindowMode? resumeModeFromArgs(List<String> args) {
  if (!args.contains('--after-update')) return null;
  for (final a in args) {
    if (a.startsWith('--resume-')) {
      return WindowMode.values.asNameMap()[a.substring('--resume-'.length)];
    }
  }
  return null;
}

/// Whether the app at [exePath] may register itself to start with Windows:
/// not a build output (`build\windows\`), not anywhere under one of the
/// temp folders [tempDirs], and not in a `verify*` test copy. A copy running from
/// such a place leaves the startup entry alone (neither adds nor removes
/// it), so a test run never points Windows at a folder that goes away.
bool autostartAllowedFor(String exePath, {required Iterable<String> tempDirs}) {
  String norm(String p) =>
      p.replaceAll('/', r'\').toLowerCase().replaceAll(RegExp(r'\\+$'), '');
  final path = norm(exePath);
  if (path.contains(r'\build\windows\')) return false;
  for (final t in tempDirs.map(norm)) {
    if (t.isNotEmpty && path.startsWith('$t\\')) return false;
  }
  return !path
      .split(r'\')
      .any((p) => p.startsWith('verify') || p.startsWith('preview'));
}

/// The Run command for [exe]: `"C:\...\tokmori.exe" --autostart`.
String startupCommand(String exe) => '"$exe" $autostartArg';

enum AutostartAction {
  none,

  /// Write the command; Windows' own on/off switch is left as it is.
  write,

  /// Write the command and switch it on in Windows too (the user turned
  /// the app's setting on).
  writeApproved,
  remove,
}

/// What to do with the Windows startup entry. At launch ([userChanged]
/// false) the entry is only created (fresh install) or its path updated
/// (moved install): a startup entry the user turned off in Task Manager
/// ([approved] false) stays off. Only turning the setting on in the app
/// switches it on again.
AutostartAction autostartAction({
  required bool enabled,
  required bool userChanged,
  required String? current,
  required bool? approved,
  required String wanted,
}) {
  if (!enabled) {
    return current == null ? AutostartAction.none : AutostartAction.remove;
  }
  if (userChanged) return AutostartAction.writeApproved;
  return current == wanted ? AutostartAction.none : AutostartAction.write;
}

bool _listEq<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// How many display layouts keep their own window places.
const maxRememberedLayouts = 8;

/// Longer layout keys in a file are not read (a key describes a few
/// monitors in well under this).
const maxLayoutKeyLength = 400;

/// `{mode: [x, y, w, h]}`, only well-formed entries.
/// Beyond any desktop Windows can arrange (px, either sign).
const _maxCoordinate = 100000.0;

/// A saved place that could be a window on a real desktop: `[x, y, w, h]`
/// (logical, before 0.3.6), or `[monitor, x, y, w, h, dpi]` with an
/// optional per-mode sequence number.
bool _plausible(List<double> v) {
  final r = v.length >= 6 ? v.sublist(1, 5) : v;
  if (r.any((n) => n.abs() > _maxCoordinate)) return false;
  if (r[2] <= 0 || r[3] <= 0) return false;
  if (v.length == 7) {
    final seq = v[6];
    if (seq < 0 || seq > 1e9 || seq != seq.roundToDouble()) return false;
  }
  if (v.length >= 6) {
    final monitor = v[0], dpi = v[5];
    if (monitor < 0 || monitor > 31 || monitor != monitor.roundToDouble()) {
      return false;
    }
    if (dpi < 48 || dpi > 960) return false;
  }
  return true;
}

Map<String, List<double>> _readBounds(
  Object? raw, {
  Set<int> lengths = const {4},
}) {
  final bounds = <String, List<double>>{};
  if (raw is! Map) return bounds;
  for (final e in raw.entries) {
    final v = e.value;
    if (e.key is! String || v is! List || !lengths.contains(v.length)) {
      continue;
    }
    if (!v.every((n) => n is num && n.isFinite)) continue;
    final b = [for (final n in v) (n as num).toDouble()];
    // Saved by something else, or damaged: never a place to put a window.
    if (!_plausible(b)) continue;
    bounds[e.key as String] = b;
  }
  return bounds;
}

/// Equal entries in the same order (the order is the layouts' recency).
bool _layoutsEq(
  Map<String, Map<String, List<double>>> a,
  Map<String, Map<String, List<double>>> b,
) {
  if (a.length != b.length) return false;
  final ak = a.keys.toList(), bk = b.keys.toList();
  for (var i = 0; i < ak.length; i++) {
    if (ak[i] != bk[i] || !_boundsEq(a[ak[i]]!, b[bk[i]]!)) return false;
  }
  return true;
}

bool _boundsEq(Map<String, List<double>> a, Map<String, List<double>> b) {
  if (a.length != b.length) return false;
  for (final e in a.entries) {
    final o = b[e.key];
    if (o == null || !_listEq(o, e.value)) return false;
  }
  return true;
}

/// Reads [key] as a string. A value of another type (an old or damaged
/// file) is removed so the key recovers on the next write; null then.
String? readStringPref(SharedPreferences prefs, String key) {
  final raw = prefs.get(key);
  if (raw == null || raw is String) return raw as String?;
  unawaited(prefs.remove(key));
  return null;
}

/// Saved settings, or defaults when missing or unreadable. Only a missing
/// file (a fresh install) starts the first-run connection check.
Settings readSettings(SharedPreferences prefs) {
  // A value of the wrong type was still saved once: not a fresh install.
  if (!prefs.containsKey(settingsKey)) {
    return const Settings(providersChecked: false);
  }
  final raw = readStringPref(prefs, settingsKey);
  if (raw == null) return const Settings();
  try {
    final json = jsonDecode(raw);
    return json is Map<String, dynamic>
        ? Settings.fromJson(json)
        : const Settings();
  } on FormatException {
    return const Settings();
  }
}

/// False when the platform reported that the file could not be written.
Future<bool> writeSettings(SharedPreferences prefs, Settings s) =>
    prefs.setString(settingsKey, jsonEncode(s.toJson()));

/// Overridden in `main` with the loaded instance.
final sharedPrefsProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('sharedPrefsProvider must be overridden'),
);

class SettingsNotifier extends Notifier<Settings> {
  Future<void> _saving = Future.value();
  bool _unsaved = false;

  @override
  Settings build() => readSettings(ref.watch(sharedPrefsProvider));

  /// Replaces the settings and persists them. Writes run one after another;
  /// a failed write is retried by the next write or by [flush].
  Future<void> set(Settings next) {
    if (next == state) return _saving;
    state = next;
    _unsaved = true;
    return _saving = _saving.then((_) => _persist());
  }

  Future<void> update(Settings Function(Settings s) change) =>
      set(change(state));

  /// Waits for pending writes and retries one that failed.
  Future<void> flush() {
    if (!_unsaved) return _saving;
    return _saving = _saving.then((_) => _persist());
  }

  Future<void> _persist() async {
    if (!_unsaved) return;
    _unsaved = false;
    final ok = await writeSettings(ref.read(sharedPrefsProvider), state);
    if (!ok) {
      _unsaved = true;
      stderr.writeln('settings: could not be saved');
    }
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, Settings>(
  SettingsNotifier.new,
);
