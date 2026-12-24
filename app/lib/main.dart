import 'dart:async';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'app_state.dart';
import 'desktop/dashboard_page.dart';
import 'desktop/debug_hooks.dart';
import 'desktop/deepseek_ui.dart';
import 'desktop/menu_presenter.dart';
import 'desktop/user_idle.dart';
import 'desktop/native_shell.dart';
import 'desktop/pet_sound.dart';
import 'desktop/notifier.dart';
import 'desktop/settings_page.dart';
import 'desktop/stats_page.dart';
import 'desktop/tray_controller.dart';
import 'desktop/update_controller.dart';
import 'desktop/updater.dart';
import 'desktop/widget_page.dart';
import 'desktop/window_caption.dart';
import 'desktop/window_controller.dart';
import 'mobile_link_state.dart';
import 'settings.dart';
import 'shared/app_menu.dart';
import 'shared/mori.dart';
import 'shared/mori_lines.dart';
import 'shared/mori_reaction.dart';
import 'shared/mori_sprites.dart';
import 'shared/motion.dart';
import 'shared/summary.dart';
import 'shared/theme.dart';
import 'shared/usage_lines.dart';
import 'shared/usage_period.dart';
import 'opencode_state.dart';
import 'stats_state.dart';

Future<void> main(List<String> args) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  delayFirstFrameForDebug(binding, Platform.environment);
  final prefs = await SharedPreferences.getInstance();
  await MoriSprites.load(rootBundle);
  final info = await PackageInfo.fromPlatform();
  final home = Platform.environment['USERPROFILE'] ?? '';
  final env = Platform.environment;
  final fakeDeepSeek = debugFakeDeepSeek(const [], env) != null;
  final fakeOpenCode = debugFakeOpenCode(const [], env) != null;
  final sample = debugSampleDir(env);
  if (sample != null) {
    runApp(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          homeDirProvider.overrideWithValue('$sample\\home'),
          statsDirProvider.overrideWithValue('$sample\\stats'),
          snapshotCacheFileProvider.overrideWithValue(
            lastUsageFile('$sample\\stats'),
          ),
          secretsDirProvider.overrideWithValue(null),
          userAgentProvider.overrideWithValue('tokenmori/${info.version}'),
          collectorsProvider.overrideWith((ref) => debugSampleCollectors()),
          deepSeekKeysProvider.overrideWithValue(debugNoKeys),
          environmentProvider.overrideWithValue(const {}),
          httpClientProvider.overrideWithValue(debugSampleHttpClient()),
          ...mobileLinkOverrides(
            env,
            sample: true,
            fakeServices: false,
            realRunner: defaultProcessRunner(),
          ),
        ],
        child: TokmoriApp(desktop: true, launchArgs: args),
      ),
    );
    return;
  }
  runApp(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        statsDirProvider.overrideWithValue(defaultStatsDir(home)),
        // Faked services never replace the saved real values.
        snapshotCacheFileProvider.overrideWithValue(
          fakeDeepSeek || fakeOpenCode
              ? null
              : lastUsageFile(defaultStatsDir(home)),
        ),
        // Faking OpenCode: the real key file is never looked at.
        secretsDirProvider.overrideWithValue(
          fakeOpenCode ? null : defaultSecretsDir(home),
        ),
        userAgentProvider.overrideWithValue('tokenmori/${info.version}'),
        if (fakeDeepSeek || fakeOpenCode)
          collectorsProvider.overrideWith((ref) {
            final real = buildCollectors(ref);
            final ds = debugFakeDeepSeek(real, env) ?? real;
            return debugFakeOpenCode(ds, env) ?? ds;
          }),
        ...mobileLinkOverrides(
          env,
          sample: false,
          fakeServices: fakeDeepSeek || fakeOpenCode,
          realRunner: defaultProcessRunner(),
        ),
        // No real key place is looked at while faking.
        if (fakeDeepSeek) deepSeekKeysProvider.overrideWithValue(debugNoKeys),
        if (fakeOpenCode) environmentProvider.overrideWithValue(const {}),
      ],
      child: TokmoriApp(desktop: true, launchArgs: args),
    ),
  );
}

/// Debug builds only: `TOKMORI_DEBUG_FIRST_FRAME_DELAY_MS` holds back the
/// first frame, to try the runner's path for a window shown before
/// anything was drawn (as when the app starts while the display is off).
/// Returns the delay applied.
Duration? delayFirstFrameForDebug(
  WidgetsBinding binding,
  Map<String, String> env, {
  bool debug = kDebugMode,
}) {
  if (!debug) return null;
  final ms = int.tryParse(env['TOKMORI_DEBUG_FIRST_FRAME_DELAY_MS'] ?? '');
  if (ms == null || ms <= 0) return null;
  final delay = Duration(milliseconds: ms);
  binding.deferFirstFrame();
  Timer(delay, binding.allowFirstFrame);
  return delay;
}

/// Root widget. With [desktop] it drives the native window, tray and
/// autostart; widget tests leave it off and only render pages.
class TokmoriApp extends ConsumerStatefulWidget {
  const TokmoriApp({
    super.key,
    this.desktop = false,
    this.launchArgs = const [],
    this.chatter,
  });

  final bool desktop;

  /// Command line; [autostartArg] marks a launch at Windows sign-in.
  final List<String> launchArgs;

  /// Mori's line picker; tests pass one with a fixed Random.
  final MoriChatter? chatter;

  @override
  ConsumerState<TokmoriApp> createState() => _TokmoriAppState();
}

class _TokmoriAppState extends ConsumerState<TokmoriApp>
    with WidgetsBindingObserver {
  final _navigatorKey = GlobalKey<NavigatorState>();
  Route<void>? _settingsRoute;

  /// The mode the UI is built for. Separate from the saved `lastMode`,
  /// which is written only once that mode is really on screen.
  WindowMode _renderMode = WindowMode.dashboard;
  WindowMode? _pendingMode;
  bool _switching = false;
  late final _chatter = widget.chatter ?? MoriChatter();
  late final _petSound = ShellPetSound(_shell);
  late final _reactions = MoriReactions(chatter: _chatter);
  MoriReaction? _reaction;

  /// A card click or an idle line for Mori (see [MoriSay]).
  MoriSay? _say;
  int _sayIds = 0;
  Timer? _idleTimer;

  /// Refreshes the tray tooltip when a grace period runs out.
  Timer? _trayRefresh;
  bool _settingsOpen = false;
  Route<void>? _statsRoute;
  bool _statsOpen = false;
  final _shell = NativeShell();
  WindowController? _window;
  Timer? _windowRetry;
  int? _hwnd;
  TrayController? _tray;
  AlertService? _alerts;
  late final _menus = MenuPresenter(
    show: (entries, {required tray}) {
      Future<int?> show() => _shell.showMenu(
        [for (final e in entries) PopupItem.of(e)],
        _popupTheme(),
        reduceMotion: ref.read(reduceMotionProvider),
        tray: tray,
        trayIcon: tray ? _tray?.iconId : null,
      );
      final icon = _tray;
      return tray && icon != null ? icon.withoutTooltip(show) : show();
    },
    context: _menuContext,
    run: _runMenuChoice,
    systemMenu: (entries) {
      stderr.writeln('tray: popup not shown, using the system menu');
      _tray?.openSystemMenu(entries);
    },
  );
  bool _quitting = false;

  /// For the tray menu's title; known once the package info is read.
  String _appVersion = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // After the first frame: it changes provider state.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(mobileLinkProvider.notifier).resume();
    });
    if (widget.desktop) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _initDesktop());
    }
  }

  Future<void> _initDesktop() async {
    // Every close of the window (X, Alt+F4, taskbar, WM_CLOSE) lands here;
    // the app only exits through _quit.
    _shell.listen(
      onCloseRequested: () async {
        if (_window != null) await _close();
      },
      onShowDashboard: () => _switchMode(WindowMode.dashboard),
      // The installer (or Windows' Restart Manager) asks the app to quit.
      onQuitRequested: _quit,
      onReduceMotionChanged: (v) =>
          ref.read(reduceMotionProvider.notifier).set(v),
      onMaximizedChanged: (v) => _window?.onMaximizedChanged(v),
      onMaxButton: (s) => _window?.maxButton.value = s,
      onDisplayChanged: () => _window?.onDisplayChanged(),
      onUserPlaced: (p) => _window?.onUserPlaced(p),
      onWindowNormal: () => _window?.onWindowNormal(),
    );
    final reduce = await _shell.reduceMotion();
    if (!mounted) return;
    ref.read(reduceMotionProvider.notifier).set(reduce);
    _hwnd = await _shell.windowHandle();
    if (!mounted) return;
    if (!await _attachWindow()) {
      logNoWindow();
      // The runner keeps its window hidden for Dart; show the plain
      // dashboard rather than nothing.
      await _shell.show();
      // Keep trying in the background; until then the UI stays a plain
      // dashboard (see build) instead of a widget inside a big window.
      _windowRetry = Timer.periodic(const Duration(seconds: 3), (t) async {
        if (_window != null || !mounted) return t.cancel();
        if (await _attachWindow(timeout: Duration.zero)) t.cancel();
      });
    }

    final t = TrayController(
      onToggle: () => _window?.toggleVisible(),
      onMenu: () => unawaited(_menus.open(tray: true)),
      onAction: (a) => unawaited(_menus.choseFromSystemMenu(a)),
    );
    if (t.init()) _tray = t;
    _updateTray();
    unawaited(_applyAutostart(ref.read(settingsProvider).launchAtStartup));

    await localNotifier.setup(
      appName: '토큰모리',
      shortcutPolicy: ShortcutPolicy.requireCreate,
    );
    _alerts = AlertService(prefs: ref.read(sharedPrefsProvider), send: _notify);
    _evaluateAlerts();

    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    _appVersion = info.version;
    unawaited(_syncUninstallEntry(info.version));
    final updates = ref.read(updateProvider.notifier)
      ..isHidden = _isHidden
      ..autoSwapNow = _autoSwapNow
      ..currentMode = (() => _window?.mode)
      ..notify = _notify;
    final debugReady = debugUpdateReady(Platform.environment);
    if (debugReady != null) {
      updates.debugShowReady(debugReady, info.version);
      return;
    }
    await updates.start(
      Updater(
        client: ref.read(httpClientProvider),
        currentVersion: info.version,
      ),
      onReadyToExit: () {
        unawaited(_notify('토큰모리 업데이트', '새 버전으로 바꾸고 다시 켤게요'));
        unawaited(_quit());
      },
      afterUpdate: widget.launchArgs.contains(afterUpdateArg),
    );
  }

  /// After a self-update the installer's Apps & features entry still names
  /// the installed version; this run's version replaces it (only the entry
  /// whose InstallLocation is this exe's folder, see [uninstallVersionStale]).
  Future<void> _syncUninstallEntry(String version) async {
    final stale = uninstallVersionStale(
      await _shell.uninstallEntry(),
      installDir: File(Platform.resolvedExecutable).parent.path,
      version: version,
    );
    if (!stale) return;
    if (!await _shell.setUninstallVersion(version)) {
      stderr.writeln('uninstall entry: version not updated');
    }
  }

  /// Wraps the runner's window once nativeapi can see it.
  Future<bool> _attachWindow({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final w = await resolveAppWindow(hwnd: _hwnd, timeout: timeout);
    if (w == null || !mounted || _window != null || _quitting) return false;
    final c = WindowController(
      w,
      shell: _shell,
      frameFor: _frameFor,
      readSettings: () => ref.read(settingsProvider),
      writeSettings: (s) => ref.read(settingsProvider.notifier).set(s),
      onVisibilityChanged: (v) => ref.read(appVisibleProvider.notifier).set(v),
    )..onClose = () => unawaited(_close());
    _window = c;
    final settings = ref.read(settingsProvider);
    final start = startupMode(
      settings,
      widget.launchArgs,
      resume: resumeModeFromArgs(widget.launchArgs),
    );
    // The widget a sign-in launch opens is not the user's choice: the next
    // manual launch still opens the last mode the user used.
    if (start != settings.lastMode) _notRemembered = start;
    try {
      await _switchMode(start);
    } on Object catch (e, st) {
      // Whatever went wrong placing it, the app is never left running
      // without a window (and the tray below is still set up).
      stderr.writeln('window: first placement failed: $e\n$st');
      await c.showAtDefault();
    }
    return true;
  }

  /// Whether the `auto` update policy may swap now ([autoSwapAllowed]).
  bool _autoSwapNow() {
    final w = _window;
    final view = w == null
        ? null
        : appViewOf(
            visible: w.isVisible,
            trayHidden: w.trayHidden,
            switching: w.switching || _switching,
            mode: w.mode,
          );
    if (view == null) return false;
    if (view != AppView.widget) {
      return autoSwapAllowed(view, idle: Duration.zero, busy: false);
    }
    final u = readUserIdle();
    return autoSwapAllowed(view, idle: u.idle, busy: u.busy);
  }

  /// The widget menu's and the tray's "업데이트 설치": the banner's path.
  void _installUpdate() {
    if (ref.read(updateProvider.notifier).offeredVersion == null) return;
    unawaited(ref.read(updateProvider.notifier).installNow());
  }

  /// The widget's update dot: Mori says how to install it.
  void _onUpdateTap() {
    final v = ref.read(updateProvider.notifier).offeredVersion;
    if (v == null || !ref.read(settingsProvider).showMori) return;
    setState(
      () => _say = MoriSay(++_sayIds, updateMoriLine(v), userAsked: true),
    );
  }

  /// The window is really off screen (tray only), not just minimized.
  bool _isHidden() {
    final w = _window;
    return w != null && !w.isVisible;
  }

  Future<void> _notify(String title, String body) async {
    try {
      await LocalNotification(title: title, body: body).show();
    } on Exception catch (e) {
      stderr.writeln('notify: ${e.runtimeType}');
    }
  }

  /// The shown providers' snapshots, in the user's order.
  Map<ProviderId, ProviderSnapshot> _shown(
    Settings s,
    Map<ProviderId, ProviderSnapshot> snaps,
  ) => {
    for (final id in s.visibleProviders)
      if (snaps[id] != null) id: snaps[id]!,
  };

  /// The mode on screen (on the desktop switched by [_applyMode]; tests
  /// follow the saved mode directly).
  WindowMode _modeShown(Settings s) =>
      widget.desktop ? _renderMode : s.lastMode;

  /// What Mori looks at: [_shown], in the widget only the windows of its
  /// 5시간 / 주간 view (as its rings).
  Map<ProviderId, ProviderSnapshot> _moriView(
    Settings s,
    Map<ProviderId, ProviderSnapshot> snaps,
  ) {
    final shown = _shown(s, snaps);
    if (_modeShown(s) != WindowMode.widget) return shown;
    return {
      for (final e in shown.entries) e.key: periodView(e.value, s.widgetPeriod),
    };
  }

  /// Mori's reactions compare samples of one view: a change of the mode
  /// or the widget's period only starts a new baseline.
  (WindowMode, WidgetPeriod)? _reactionBasis;

  /// The widget's 5시간 / 주간 label (and its menu item).
  void _togglePeriod() => unawaited(
    ref
        .read(settingsProvider.notifier)
        .update(
          (s) => s.copyWith(
            widgetPeriod: s.widgetPeriod == WidgetPeriod.weekly
                ? WidgetPeriod.fiveHour
                : WidgetPeriod.weekly,
          ),
        ),
  );

  void _evaluateAlerts() {
    final a = _alerts;
    if (a == null) return;
    final settings = ref.read(settingsProvider);
    final snaps = ref.read(snapshotsProvider).value ?? const {};
    a.onSnapshots(
      _shown(settings, snaps),
      thresholds: settings.thresholds,
      // Paused: crossings are still recorded, so none arrive afterwards.
      notify: alertsAllowed(
        enabled: settings.notifications,
        mute: ref.read(alertMuteProvider.notifier),
      ),
    );
  }

  void _maybeAutoUpdate() => ref.read(updateProvider.notifier).maybeProceed();

  void _refresh() => unawaited(ref.read(refreshingProvider.notifier).run());

  /// Closing the window: to the widget, or out of the app when the user
  /// turned "대시보드를 닫으면 위젯으로 전환" off (see [closeAction]).
  Future<void> _close() async {
    final s = ref.read(settingsProvider);
    switch (closeAction(_window?.mode ?? _renderMode, s)) {
      case CloseAction.quit:
        await _quit();
      case CloseAction.toWidget:
        await _switchMode(WindowMode.widget);
    }
  }

  /// The only real exit (tray "종료", widget menu "종료", update restart,
  /// closing the dashboard with "대시보드를 닫으면 위젯으로 전환" off).
  /// Runs [action] on the usage recorder. A failure there (no statistics
  /// folder, a broken file) is logged and never reaches the dashboard.
  void _stats(String what, Future<void> Function(UsageRecorder r) action) {
    Future<void> run() async => action(ref.read(usageRecorderProvider));
    unawaited(
      run().catchError((Object e) {
        stderr.writeln('stats: $what (${e.runtimeType})');
      }),
    );
  }

  /// Stops new work, writes what is pending, then closes the window,
  /// which ends the process.
  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    _windowRetry?.cancel();
    // An install that has not started its swap script gives up, so a quit
    // by the user is not followed by a restart into the new version.
    await ref.read(updateProvider.notifier).stop();
    // No new collections start; one already running is abandoned (the
    // collectors bound their own child processes with deadlines).
    ref.read(pollerProvider).stop();
    try {
      await ref.read(mobileLinkProvider.notifier).stop();
    } on Object catch (e) {
      stderr.writeln('quit: phone uploads not stopped (${e.runtimeType})');
    }
    try {
      // A drop queued just before (service off, OpenCode key changed) must
      // be on disk, or old values would come back at the next start.
      await ref.read(snapshotCacheWriterProvider)?.close();
    } on Object catch (e) {
      stderr.writeln('quit: last usage not flushed (${e.runtimeType})');
    }
    try {
      await ref.read(statsProvider.notifier).stop();
    } on Object catch (e) {
      stderr.writeln('quit: statistics not stopped (${e.runtimeType})');
    }
    try {
      await _window?.flushBounds();
      await _alerts?.flush();
      await ref.read(settingsProvider.notifier).flush();
    } on Exception catch (e) {
      stderr.writeln('quit: saving failed (${e.runtimeType})');
    }
    _idleTimer?.cancel();
    _trayRefresh?.cancel();
    _tray?.dispose();
    _tray = null;
    _window?.dispose();
    await _shell.quit();
  }

  /// Switches between dashboard and widget. Requests are serialised; while
  /// one runs, further ones collapse into the last destination.
  Future<void> _switchMode(WindowMode m) async {
    if (_quitting) return;
    _pendingMode = m;
    if (_switching) return;
    _switching = true;
    try {
      while (_pendingMode != null && !_quitting && mounted) {
        final next = _pendingMode!;
        _pendingMode = null;
        await _applyMode(next);
      }
    } finally {
      _switching = false;
    }
  }

  /// One switch: hide, re-frame, build the target page at the new size,
  /// wait until that frame is drawn, then show. Only then is the mode saved.
  Future<void> _applyMode(WindowMode m) async {
    final w = _window;
    if (w == null) {
      await _saveMode(m);
      return;
    }
    if (w.mode == m && _renderMode == m) {
      await w.show();
      await _saveMode(m);
      return;
    }
    // Leave the settings page without its pop animation (hidden anyway),
    // and close a menu or other popup the old mode left open (a
    // card's menu), so it never sits over the other mode.
    for (final route in [_settingsRoute, _statsRoute]) {
      if (route != null && route.isActive) {
        _navigatorKey.currentState?.removeRoute(route);
      }
    }
    _settingsRoute = null;
    _statsRoute = null;
    _navigatorKey.currentState?.popUntil((r) => r.isFirst);
    _settingsOpen = false;
    _statsOpen = false;
    await w.place(m);
    if (!mounted) return;
    setState(() => _renderMode = m);
    await _waitForSize(w);
    if (!await _shell.waitForFrame()) {
      stderr.writeln('window: frame not confirmed, showing anyway');
    }
    if (!mounted || _quitting) return;
    await w.show();
    await _saveMode(m);
  }

  /// Waits (at most 400 ms) until Flutter's view has the window's client
  /// size and a frame at that size has been built.
  Future<void> _waitForSize(WindowController w) async {
    final deadline = DateTime.now().add(const Duration(milliseconds: 400));
    final view = View.of(context);
    while (mounted) {
      await WidgetsBinding.instance.endOfFrame;
      final now = view.physicalSize / view.devicePixelRatio;
      final want = w.contentSize;
      if ((now.width - want.width).abs() <= 1.5 &&
          (now.height - want.height).abs() <= 1.5) {
        return;
      }
      if (DateTime.now().isAfter(deadline)) {
        stderr.writeln('window: view size did not settle');
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 16));
    }
  }

  /// The mode opened at Windows sign-in, which is not saved as lastMode.
  WindowMode? _notRemembered;

  Future<void> _saveMode(WindowMode m) async {
    final skip = _notRemembered;
    _notRemembered = null;
    if (skip == m) return;
    if (ref.read(settingsProvider).lastMode == m) return;
    await ref
        .read(settingsProvider.notifier)
        .update((s) => s.copyWith(lastMode: m));
  }

  bool _isDark() => switch (ref.read(settingsProvider).themeMode) {
    ThemeMode.dark => true,
    ThemeMode.light => false,
    ThemeMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness ==
          Brightness.dark,
  };

  /// The dashboard's caption: the header row (the settings page's app bar
  /// while it is open) minus its buttons drags the window.
  ({double height, double left, double right}) _caption() {
    if (_settingsOpen) {
      return (height: kToolbarHeight, left: 56, right: captionButtonsWidth);
    }
    if (_statsOpen) {
      return (
        height: kToolbarHeight,
        left: 56,
        right: captionButtonsWidth + statsActionsWidth,
      );
    }
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final size = view == null
        ? dashboardSize
        : view.physicalSize / view.devicePixelRatio;
    final compact = isCompact(size);
    return (
      height: compact ? 52 : 64,
      left: 0,
      // Statistics, refresh and settings buttons (48 each) left of the
      // window buttons.
      right:
          captionButtonsWidth +
          (ref.read(settingsProvider).statsEnabled ? 3 : 2) * 48 +
          4,
    );
  }

  FrameSpec _frameFor(WindowMode m) {
    final s = ref.read(settingsProvider);
    if (m == WindowMode.widget) {
      return FrameSpec.widget(
        dark: _isDark(),
        resizable: !s.widgetLocked,
        aspect: widgetAspect,
        minSize: widgetMinSize,
        maxSize: widgetMaxSize,
        shapeWidth: widgetSize.width,
        shapeInset: WidgetLayout.outer,
        shapeRadius: WidgetLayout.radius,
        snapEdges: s.snapEdges,
      );
    }
    final c = _caption();
    return FrameSpec.dashboard(
      dark: _isDark(),
      captionHeight: c.height,
      captionLeftInset: c.left,
      captionRightInset: c.right,
      maxButton: maxButtonArea(c.height),
      minSize: dashboardMinSize,
      snapEdges: ref.read(settingsProvider).snapEdges,
    );
  }

  /// Mori tells the clicked provider's usage.
  void _onCardTap(ProviderId id) => _tell(id, providerSummary);

  /// Mori tells the window the clicked widget ring shows (of the widget's
  /// 5시간 / 주간 view).
  void _onRingTap(ProviderId id) => _tell(
    id,
    (id, snap, now, {showRemaining = false}) => periodRingSummary(
      id,
      snap,
      ref.read(settingsProvider).widgetPeriod,
      now,
      showRemaining: showRemaining,
    ),
  );

  void _tell(
    ProviderId id,
    String Function(
      ProviderId,
      ProviderSnapshot?,
      DateTime, {
      bool showRemaining,
    })
    summary,
  ) {
    final s = ref.read(settingsProvider);
    if (!s.showMori) return;
    final snaps = ref.read(snapshotsProvider).value ?? const {};
    setState(
      () => _say = MoriSay(
        ++_sayIds,
        summary(
          id,
          snaps[id],
          ref.read(clockProvider)().toUtc(),
          showRemaining: s.showRemaining,
        ),
        userAsked: true,
      ),
    );
  }

  /// Mori lists the reset times of the shown providers (widget clock),
  /// of the widget's 5시간 / 주간 view.
  void _onResetTap() {
    final s = ref.read(settingsProvider);
    if (!s.showMori) return;
    final snaps = {
      for (final e in (ref.read(snapshotsProvider).value ?? const {}).entries)
        e.key: periodView(e.value, s.widgetPeriod),
    };
    setState(
      () => _say = MoriSay(
        ++_sayIds,
        resetSummary(
          s.visibleProviders,
          snaps,
          ref.read(clockProvider)().toUtc(),
        ),
        userAsked: true,
      ),
    );
  }

  /// Every 2-5 minutes while the dashboard is on screen, Mori says
  /// something small (never over a bubble the user opened; see [Mori]).
  void _syncIdleChatter(bool active) {
    if (!active) {
      _idleTimer?.cancel();
      _idleTimer = null;
      return;
    }
    if (_idleTimer?.isActive ?? false) return;
    _idleTimer = Timer(_chatter.nextIdleDelay(), () {
      _idleTimer = null;
      if (!mounted || !_idleActive()) return;
      final snaps = ref.read(snapshotsProvider).value ?? const {};
      final s = ref.read(settingsProvider);
      final stage = moriStageFor([
        for (final id in s.visibleProviders) ?snaps[id],
      ]);
      setState(
        () => _say = MoriSay(
          ++_sayIds,
          _chatter.idleLine(stage, ref.read(clockProvider)().toLocal()),
        ),
      );
      _syncIdleChatter(_idleActive());
    });
  }

  /// The dashboard's window buttons are drawn by the app (desktop only).
  bool get _captionShown =>
      widget.desktop && _window != null && _renderMode == WindowMode.dashboard;

  bool _idleActive() =>
      (widget.desktop ? _renderMode : ref.read(settingsProvider).lastMode) ==
          WindowMode.dashboard &&
      !_settingsOpen &&
      ref.read(settingsProvider).showMori &&
      ref.read(appVisibleProvider);

  void _openSettings() {
    final nav = _navigatorKey.currentState;
    if (nav == null || _bringForward(nav, _settingsRoute)) return;
    final reduced = Motion.reduced(nav.context);
    final route = settingsRoute(
      reduced: reduced,
      builder: (_) => SettingsPage(
        onSwitchToWidget: () => _switchMode(WindowMode.widget),
        onResetPlaces: _window == null
            ? null
            : () => unawaited(_window?.forgetPlaces()),
        extra: const UpdateSettingsTile(),
      ),
    );
    _settingsRoute = route;
    setState(() => _settingsOpen = true);
    unawaited(
      nav.push(route).whenComplete(() {
        if (!mounted || !identical(_settingsRoute, route)) return;
        _settingsRoute = null;
        setState(() => _settingsOpen = false);
      }),
    );
  }

  /// When [route] is open: true, and it is on top (pages above it close).
  bool _bringForward(NavigatorState nav, Route<void>? route) {
    if (route == null || !route.isActive) return false;
    if (!route.isCurrent) nav.popUntil((r) => identical(r, route));
    return true;
  }

  /// The statistics page, in the same window; back (or Esc) returns.
  void _openStats() {
    final nav = _navigatorKey.currentState;
    if (nav == null || _bringForward(nav, _statsRoute)) return;
    final route = settingsRoute(
      reduced: Motion.reduced(nav.context),
      // Built again whenever the app rebuilds (the navigator passes that
      // on), so Mori follows the same state as on the dashboard.
      builder: (_) => StatsPage(
        bottom: ref.read(settingsProvider).showMori ? _mori : null,
        captionRightInset: _captionShown ? captionButtonsWidth : 0,
        onOpenSettings: _openSettings,
      ),
    );
    _statsRoute = route;
    setState(() => _statsOpen = true);
    unawaited(
      nav.push(route).whenComplete(() {
        if (!mounted || !identical(_statsRoute, route)) return;
        _statsRoute = null;
        setState(() => _statsOpen = false);
      }),
    );
  }

  /// Mori on the statistics page.
  Widget _mori(double height) {
    final s = ref.read(settingsProvider);
    final snaps = ref.read(snapshotsProvider).value ?? const {};
    final shown = _shown(s, snaps);
    return Mori(
      stage: moriStageFor(shown.values),
      summary: moriSummary(
        shown,
        ref.read(nowProvider).toUtc(),
        showRemaining: s.showRemaining,
      ),
      height: math.min(72, height),
      lookUpKey: latestFetch(shown.values),
      reaction: _reaction,
      say: _say,
      pokeLine: _chatter.pokeLine,
      petLine: _chatter.pettedLine,
      petSound: _petSound,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref.read(appVisibleProvider.notifier).setLifecycle(state);
  }

  /// Keeps the Windows startup entry, which launches the app with
  /// [autostartArg], in line with the setting (see [autostartAction]): at
  /// launch it is only created or its path updated, so turning it off in
  /// Task Manager sticks; [userChanged] (the setting was switched in the
  /// app) also switches it on in Windows. A copy running from a build, temp,
  /// verify or preview folder never touches the entry
  /// ([autostartAllowedFor]).
  Future<void> _applyAutostart(bool enabled, {bool userChanged = false}) async {
    if (!widget.desktop) return;
    final exe = Platform.resolvedExecutable;
    final env = Platform.environment;
    final temps = [Directory.systemTemp.path, ?env['TEMP'], ?env['TMP']];
    if (!autostartAllowedFor(exe, tempDirs: temps)) {
      stderr.writeln('autostart: not an installed copy, entry left as is');
      return;
    }
    final entry = await _shell.startupEntry();
    if (entry == null) {
      stderr.writeln('autostart: not available');
      return;
    }
    final wanted = startupCommand(exe);
    final action = autostartAction(
      enabled: enabled,
      userChanged: userChanged,
      current: entry.command,
      approved: entry.approved,
      wanted: wanted,
    );
    final ok = switch (action) {
      AutostartAction.none => true,
      AutostartAction.write => await _shell.setStartupEntry(
        wanted,
        approve: false,
      ),
      AutostartAction.writeApproved => await _shell.setStartupEntry(
        wanted,
        approve: true,
      ),
      AutostartAction.remove => await _shell.removeStartupEntry(),
    };
    if (!ok) stderr.writeln('autostart: change refused by the system');
  }

  void _updateTray() {
    _trayRefresh?.cancel();
    _trayRefresh = null;
    final t = _tray;
    if (t == null) return;
    final settings = ref.read(settingsProvider);
    final snaps = ref.read(snapshotsProvider).value ?? const {};
    final now = ref.read(clockProvider)().toUtc();
    t.setTooltip(trayTooltip(snaps, settings.visibleProviders, now: now));
    // A value kept through a passing failure turns old without a new
    // snapshot: refresh then, also while the window is hidden.
    final next = nextTooltipChange(snaps, now);
    if (next != null) {
      _trayRefresh = Timer(next + const Duration(seconds: 1), _updateTray);
    }
  }

  /// What the widget's and the tray's menus are built from (see
  /// `shared/app_menu.dart`).
  MenuContext _menuContext() {
    final pause = ref.read(alertMuteProvider.notifier);
    return MenuContext(
      mode: _window?.mode ?? _renderMode,
      windowShown: _window?.isVisible ?? true,
      settings: ref.read(settingsProvider),
      appVersion: _appVersion,
      snapshots: ref.read(snapshotsProvider).value ?? const {},
      now: ref.read(clockProvider)(),
      offeredVersion: ref.read(updateProvider.notifier).offeredVersion,
      muteLeft: pause.active ? pause.left : null,
    );
  }

  PopupTheme _popupTheme() {
    final dark = _isDark();
    final p = dark ? TokPalette.dark : TokPalette.light;
    return PopupTheme(
      background: p.card,
      text: p.text,
      muted: p.mutedText,
      hover: TokColors.accent.withValues(alpha: dark ? 0.22 : 0.16),
      accent: TokColors.accent,
      border: dark ? p.cardOutline : p.divider,
      shadow: Colors.black.withValues(alpha: dark ? 0.45 : 0.18),
    );
  }

  /// The widget's right-click menu (see [MenuPresenter]).
  Future<void> _showWidgetMenu() => _menus.open(tray: false);

  Future<void> _runMenuChoice(MenuChoice choice) async {
    if (!mounted || _quitting) return;
    final settings = ref.read(settingsProvider.notifier);
    final on = choice.turnOn;
    switch (choice.action) {
      case MenuAction.refresh:
        _refresh();
      case MenuAction.pinDesktop:
        await settings.update((s) => s.copyWith(widgetPin: WidgetPin.desktop));
      case MenuAction.pinTop:
        await settings.update(
          (s) => s.copyWith(widgetPin: WidgetPin.alwaysOnTop),
        );
      case MenuAction.lockPosition:
        await settings.update((s) => s.copyWith(widgetLocked: on));
      case MenuAction.showRemaining:
        await settings.update((s) => s.copyWith(showRemaining: on));
      case MenuAction.showWeekly:
        await settings.update(
          (s) => s.copyWith(
            widgetPeriod: on! ? WidgetPeriod.weekly : WidgetPeriod.fiveHour,
          ),
        );
      case MenuAction.mute:
        ref.read(alertMuteProvider.notifier).set(on: on!);
      case MenuAction.resetSize:
        await _window?.resetWidgetSize();
      case MenuAction.openDashboard:
        await _switchMode(WindowMode.dashboard);
      case MenuAction.switchToWidget:
        await _switchMode(WindowMode.widget);
      case MenuAction.openStats:
        await _switchMode(WindowMode.dashboard);
        if (mounted && ref.read(settingsProvider).statsEnabled) _openStats();
      case MenuAction.openSettings:
        await _switchMode(WindowMode.dashboard);
        if (mounted) _openSettings();
      case MenuAction.quit:
        await _quit();
      case MenuAction.installUpdate:
        _installUpdate();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _windowRetry?.cancel();
    _idleTimer?.cancel();
    _trayRefresh?.cancel();
    _tray?.dispose();
    _window?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final visible = ref.watch(appVisibleProvider);
    final mode0 = widget.desktop ? _renderMode : settings.lastMode;
    // Rebuild on window size changes (compact caption).
    MediaQuery.maybeSizeOf(context);

    ref.listen(snapshotsProvider, (_, next) {
      final snaps = next.value;
      if (snaps == null) return;
      // Uploads for the phone, only while linked.
      ref.read(mobileLinkProvider.notifier).onSnapshots(snaps);
      final s = ref.read(settingsProvider);
      final basis = (_modeShown(s), s.widgetPeriod);
      final rebased = _reactionBasis != null && _reactionBasis != basis;
      _reactionBasis = basis;
      final r = _reactions.update(
        _moriView(s, snaps),
        ref.read(clockProvider)().toUtc(),
        // No reactions nobody would see, or to changes made on purpose.
        suppressed:
            rebased ||
            !ref.read(appVisibleProvider) ||
            !s.showMori ||
            (_settingsRoute?.isActive ?? false),
      );
      if (r != null) setState(() => _reaction = r);
    });

    if (widget.desktop) {
      ref.listen(updateProvider, (_, _) => _updateTray());
      ref.listen(snapshotsProvider, (_, next) {
        _updateTray();
        _evaluateAlerts();
        final snaps = next.value;
        // The recorder writes only while statistics are on.
        if (snaps != null) {
          _stats('usage not recorded', (r) => r.record(snaps.values));
        }
      });
      ref.listen(settingsProvider.select((s) => s.statsEnabled), (_, on) {
        _stats(
          'recording not switched',
          (r) async =>
              r.setEnabled(on, ref.read(snapshotsProvider).value?.values ?? []),
        );
      });
      ref.listen(settingsProvider, (prev, next) {
        if (prev?.widgetPin != next.widgetPin) {
          unawaited(_window?.applyPin(next.widgetPin));
        }
        if (prev != null && prev.launchAtStartup != next.launchAtStartup) {
          unawaited(_applyAutostart(next.launchAtStartup, userChanged: true));
        }
        if (prev?.widgetLocked != next.widgetLocked ||
            prev?.snapEdges != next.snapEdges ||
            prev?.themeMode != next.themeMode) {
          unawaited(_window?.refreshFrame());
        }
        if (prev?.enabled != next.enabled) _updateTray();
        if (prev?.lastMode != next.lastMode ||
            prev?.updatePolicy != next.updatePolicy) {
          _maybeAutoUpdate();
        }
      });
      ref.listen(appVisibleProvider, (_, _) {
        _maybeAutoUpdate();
        ref.read(alertMuteProvider.notifier).sync();
      });
    }

    if (widget.desktop) {
      // Caption layout follows the window size and the settings page.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_window?.refreshFrame());
      });
    }
    _syncIdleChatter(
      mode0 == WindowMode.dashboard &&
          !_settingsOpen &&
          settings.showMori &&
          visible,
    );

    final providers = settings.visibleProviders;
    final snaps = ref.watch(snapshotsProvider).value ?? const {};
    final shown = _moriView(settings, snaps);
    final stage = moriStageFor(shown.values);
    final summary = moriSummary(
      shown,
      ref.watch(nowProvider).toUtc(),
      showRemaining: settings.showRemaining,
    );
    final fetched = latestFetch(shown.values);
    // On the desktop the mode on screen is switched by _applyMode (the
    // dashboard until the native window is found); tests follow the saved
    // mode directly.
    final mode = widget.desktop ? _renderMode : settings.lastMode;
    void menuKey() {
      if (widget.desktop) unawaited(_showWidgetMenu());
    }

    // Rebuilt when the update status changes (the widget's dot).
    ref.watch(updateProvider);
    final offeredUpdate = ref.read(updateProvider.notifier).offeredVersion;
    final Widget home = mode == WindowMode.widget
        // The menu key or Shift+F10 opens the widget's menu (keyboard only
        // users can unlock or pin it).
        ? CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.contextMenu): menuKey,
              const SingleActivator(LogicalKeyboardKey.f10, shift: true):
                  menuKey,
            },
            child: Focus(
              autofocus: true,
              child: WidgetPage(
                providers: providers,
                showRemaining: settings.showRemaining,
                period: settings.widgetPeriod,
                onPeriodTap: _togglePeriod,
                mori: settings.showMori
                    ? Mori(
                        stage: stage,
                        summary: summary,
                        height: 60,
                        roam: false,
                        lookUpKey: fetched,
                        reaction: _reaction,
                        say: _say,
                        pokeLine: _chatter.pokeLine,
                      )
                    : null,
                // Without Mori there is no one to tell: not clickable at all.
                onRingTap: settings.showMori ? _onRingTap : null,
                onResetTap: settings.showMori ? _onResetTap : null,
                updateVersion: offeredUpdate,
                onUpdateTap: settings.showMori ? _onUpdateTap : null,
                onDoubleTap: () => _switchMode(WindowMode.dashboard),
                onSecondaryTap: widget.desktop
                    ? (_) => unawaited(_showWidgetMenu())
                    : null,
                onDragStart: () => _window?.startDragging(),
              ),
            ),
          )
        // F5 refreshes, Ctrl+, opens the settings (only while the window
        // has focus; a page pushed over it has its own keys).
        : CallbackShortcuts(
            bindings: {
              const SingleActivator(
                LogicalKeyboardKey.f5,
                includeRepeats: false,
              ): () =>
                  unawaited(ref.read(refreshingProvider.notifier).run()),
              const SingleActivator(
                LogicalKeyboardKey.comma,
                control: true,
                includeRepeats: false,
              ): _openSettings,
            },
            child: Focus(
              autofocus: true,
              child: DashboardPage(
                providers: providers,
                showRemaining: settings.showRemaining,
                bottom: settings.showMori
                    ? (h) => Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 160, 0),
                        child: Mori(
                          stage: stage,
                          summary: summary,
                          height: math.min(72, h),
                          lookUpKey: fetched,
                          reaction: _reaction,
                          say: _say,
                          pokeLine: _chatter.pokeLine,
                          petLine: _chatter.pettedLine,
                          petSound: _petSound,
                        ),
                      )
                    : null,
                onCardTap: settings.showMori ? _onCardTap : null,
                captionRightInset: _captionShown ? captionButtonsWidth : 0,
                banner: const UpdateBanner(),
                bannerShown: bannerShown(ref.watch(updateProvider)),
                onOpenSettings: _openSettings,
                onOpenStats: settings.statsEnabled ? _openStats : null,
                checking: ref.watch(firstRunProvider),
                notice: const DeepSeekNotice(),
              ),
            ),
          );

    return TickerMode(
      enabled: visible,
      child: MaterialApp(
        navigatorKey: _navigatorKey,
        title: '토큰모리',
        debugShowCheckedModeBanner: false,
        theme: tokTheme(Brightness.light),
        darkTheme: tokTheme(Brightness.dark),
        themeMode: settings.themeMode,
        // A theme change swaps every colour in one frame (no low-contrast
        // in-between).
        themeAnimationDuration: Duration.zero,
        builder: (context, child) {
          final mq = MediaQuery.of(context);
          final reduce = ref.watch(reduceMotionProvider);
          final w = _window;
          Widget body = child!;
          if (_captionShown && w != null) {
            final caption = _caption();
            body = Stack(
              children: [
                body,
                Positioned(
                  top: (caption.height - captionButtonHeight) / 2,
                  right: 0,
                  child: WindowCaptionButtons(
                    maximized: w.maximized,
                    onMinimize: w.minimize,
                    onToggleMaximize: w.toggleMaximize,
                    maxButton: w.maxButton,
                    onClose: () => unawaited(_close()),
                  ),
                ),
              ],
            );
          }
          return MediaQuery(
            data: mq.copyWith(
              disableAnimations: mq.disableAnimations || reduce,
            ),
            child: body,
          );
        },
        home: home,
      ),
    );
  }
}
