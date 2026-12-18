import 'dart:async';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';
import 'package:tray_manager/tray_manager.dart' as tray;

import 'app_state.dart';
import 'desktop/dashboard_page.dart';
import 'desktop/native_shell.dart';
import 'desktop/notifier.dart';
import 'desktop/settings_page.dart';
import 'desktop/tray_controller.dart';
import 'desktop/update_controller.dart';
import 'desktop/updater.dart';
import 'desktop/widget_page.dart';
import 'desktop/window_controller.dart';
import 'settings.dart';
import 'shared/mori.dart';
import 'shared/mori_reaction.dart';
import 'shared/mori_sprites.dart';
import 'shared/motion.dart';
import 'shared/summary.dart';
import 'shared/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  await MoriSprites.load(rootBundle);
  runApp(
    ProviderScope(
      overrides: [sharedPrefsProvider.overrideWithValue(prefs)],
      child: const TokmoriApp(desktop: true),
    ),
  );
}

/// Root widget. With [desktop] it drives the native window, tray and
/// autostart; widget tests leave it off and only render pages.
class TokmoriApp extends ConsumerStatefulWidget {
  const TokmoriApp({super.key, this.desktop = false});

  final bool desktop;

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
  final _reactions = MoriReactions();
  MoriReaction? _reaction;
  final _shell = NativeShell();
  WindowController? _window;
  Timer? _windowRetry;
  int? _hwnd;
  TrayController? _tray;
  AlertService? _alerts;
  tray.Menu? _widgetMenu;
  final List<tray.MenuItem> _widgetMenuItems = [];
  bool _quitting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.desktop) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _initDesktop());
    }
  }

  Future<void> _initDesktop() async {
    // Every close of the window (X, Alt+F4, taskbar, WM_CLOSE) lands here;
    // the app only exits through _quit.
    _shell.listen(
      onCloseRequested: () async {
        if (_window != null) await _switchMode(WindowMode.widget);
      },
      onShowDashboard: () => _switchMode(WindowMode.dashboard),
      onReduceMotionChanged: (v) =>
          ref.read(reduceMotionProvider.notifier).set(v),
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
      onDashboard: () => _switchMode(WindowMode.dashboard),
      onWidget: () => _switchMode(WindowMode.widget),
      onRefresh: _refresh,
      onQuit: () => unawaited(_quit()),
      onToggle: () => _window?.toggleVisible(),
    );
    if (t.init()) _tray = t;
    _updateTray();
    _applyAutostart(ref.read(settingsProvider).launchAtStartup);

    await localNotifier.setup(
      appName: '토큰모리',
      shortcutPolicy: ShortcutPolicy.requireCreate,
    );
    _alerts = AlertService(prefs: ref.read(sharedPrefsProvider), send: _notify);
    _evaluateAlerts();

    final info = await PackageInfo.fromPlatform();
    if (!mounted) return;
    final updates = ref.read(updateProvider.notifier)
      ..isHidden = _isHidden
      ..notify = _notify;
    await updates.start(
      Updater(
        client: ref.read(httpClientProvider),
        currentVersion: info.version,
      ),
      onReadyToExit: () {
        unawaited(_notify('토큰모리 업데이트', '새 버전으로 바꾸고 다시 켤게요'));
        unawaited(_quit());
      },
    );
  }

  /// Wraps the runner's window once nativeapi can see it.
  Future<bool> _attachWindow({
    Duration timeout = const Duration(seconds: 4),
  }) async {
    final w = await resolveAppWindow(hwnd: _hwnd, timeout: timeout);
    if (w == null || !mounted || _window != null || _quitting) return false;
    final c = WindowController(
      w,
      readSettings: () => ref.read(settingsProvider),
      writeSettings: (s) => ref.read(settingsProvider.notifier).set(s),
      onVisibilityChanged: (v) => ref.read(appVisibleProvider.notifier).set(v),
    )..onCloseToWidget = () => _switchMode(WindowMode.widget);
    _window = c;
    await _switchMode(ref.read(settingsProvider).lastMode);
    return true;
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

  void _evaluateAlerts() {
    final a = _alerts;
    if (a == null) return;
    final settings = ref.read(settingsProvider);
    final snaps = ref.read(snapshotsProvider).value ?? const {};
    a.onSnapshots(
      {
        for (final id in settings.visibleProviders)
          if (snaps[id] != null) id: snaps[id]!,
      },
      thresholds: settings.thresholds,
      notify: settings.notifications,
    );
  }

  void _maybeAutoUpdate() => ref.read(updateProvider.notifier).maybeProceed();

  void _refresh() => unawaited(ref.read(refreshingProvider.notifier).run());

  /// The only real exit (tray "종료", widget menu "종료", update restart).
  /// Stops new work, writes what is pending, then closes the window,
  /// which ends the process.
  Future<void> _quit() async {
    if (_quitting) return;
    _quitting = true;
    _windowRetry?.cancel();
    ref.read(updateProvider.notifier).stop();
    // No new collections start; one already running is abandoned (the
    // collectors bound their own child processes with deadlines).
    ref.read(pollerProvider).stop();
    try {
      await _window?.flushBounds();
      await _alerts?.flush();
      await ref.read(settingsProvider.notifier).flush();
    } on Exception catch (e) {
      stderr.writeln('quit: saving failed (${e.runtimeType})');
    }
    _disposeWidgetMenu();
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
      w.show();
      await _saveMode(m);
      return;
    }
    // Leave the settings page without its pop animation (hidden anyway).
    final route = _settingsRoute;
    if (route != null && route.isActive) {
      _navigatorKey.currentState?.removeRoute(route);
    }
    _settingsRoute = null;
    w.dashboardBackground = _background();
    await w.place(m);
    if (!mounted) return;
    setState(() => _renderMode = m);
    await _waitForSize(w);
    if (!await _shell.waitForFrame()) {
      stderr.writeln('window: frame not confirmed, showing anyway');
    }
    if (!mounted || _quitting) return;
    w.show();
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

  Future<void> _saveMode(WindowMode m) async {
    if (ref.read(settingsProvider).lastMode == m) return;
    await ref
        .read(settingsProvider.notifier)
        .update((s) => s.copyWith(lastMode: m));
  }

  /// The dashboard's background in the current theme (what the native
  /// window shows before Flutter paints).
  Color _background() {
    final mode = ref.read(settingsProvider).themeMode;
    final dark = switch (mode) {
      ThemeMode.dark => true,
      ThemeMode.light => false,
      ThemeMode.system =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark,
    };
    return (dark ? TokPalette.dark : TokPalette.light).background;
  }

  void _openSettings() {
    final nav = _navigatorKey.currentState;
    if (nav == null || (_settingsRoute?.isActive ?? false)) return;
    final reduced = Motion.reduced(nav.context);
    final route = settingsRoute(
      reduced: reduced,
      builder: (_) => SettingsPage(
        onSwitchToWidget: () => _switchMode(WindowMode.widget),
        extra: const UpdateSettingsTile(),
      ),
    );
    _settingsRoute = route;
    unawaited(nav.push(route));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    ref.read(appVisibleProvider.notifier).setLifecycle(state);
  }

  void _applyAutostart(bool enabled) {
    if (!widget.desktop || !LaunchAtLogin.isSupported()) return;
    final l = LaunchAtLogin.createWithIdAndDisplayName(
      'io.github.lumero.tokmori',
      'Tokenmori',
    );
    if (l == null) {
      stderr.writeln('autostart: not available');
      return;
    }
    try {
      l.setProgram(Platform.resolvedExecutable, const []);
      final ok = enabled ? l.enable() : l.disable();
      if (!ok) stderr.writeln('autostart: change refused by the system');
    } finally {
      l.dispose();
    }
  }

  void _updateTray() {
    final t = _tray;
    if (t == null) return;
    final settings = ref.read(settingsProvider);
    final snaps = ref.read(snapshotsProvider).value ?? const {};
    final visible = [
      for (final id in settings.visibleProviders)
        if (snaps[id] != null) snaps[id]!,
    ];
    t.update(
      moriStageFor(visible),
      trayTooltip(snaps, settings.visibleProviders),
    );
  }

  void _showWidgetMenu() {
    final s = ref.read(settingsProvider);
    _disposeWidgetMenu();
    final menu = tray.Menu.create();
    if (menu == null) return;
    void add(String label, void Function() action) {
      final item = tray.MenuItem.createWithLabelAndType(
        label,
        tray.MenuItemType.normal,
      );
      if (item == null) return;
      item.addListener((e) {
        if (e is tray.MenuItemClickedEvent) action();
      });
      _widgetMenuItems.add(item);
      menu.addItem(item);
    }

    add('새로고침', _refresh);
    final otherPin = s.widgetPin == WidgetPin.desktop
        ? WidgetPin.alwaysOnTop
        : WidgetPin.desktop;
    add(
      otherPin == WidgetPin.alwaysOnTop ? '항상 위' : '바탕화면에 붙이기',
      () => ref
          .read(settingsProvider.notifier)
          .update((s) => s.copyWith(widgetPin: otherPin)),
    );
    add('대시보드 열기', () => _switchMode(WindowMode.dashboard));
    menu.addSeparator();
    add('종료', () => unawaited(_quit()));
    _widgetMenu = menu;
    final at = tray.PositioningStrategy.cursorPosition();
    if (at != null) menu.open(at, tray.Placement.bottomStart);
  }

  void _disposeWidgetMenu() {
    _widgetMenu?.dispose();
    for (final i in _widgetMenuItems) {
      i.dispose();
    }
    _widgetMenuItems.clear();
    _widgetMenu = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _windowRetry?.cancel();
    _disposeWidgetMenu();
    _tray?.dispose();
    _window?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final visible = ref.watch(appVisibleProvider);

    ref.listen(snapshotsProvider, (_, next) {
      final snaps = next.value;
      if (snaps == null) return;
      final s = ref.read(settingsProvider);
      final r = _reactions.update(
        {
          for (final id in s.visibleProviders)
            if (snaps[id] != null) id: snaps[id]!,
        },
        ref.read(clockProvider)().toUtc(),
        // No reactions nobody would see, or to changes made on purpose.
        suppressed:
            !ref.read(appVisibleProvider) ||
            !s.showMori ||
            (_settingsRoute?.isActive ?? false),
      );
      if (r != null) setState(() => _reaction = r);
    });

    if (widget.desktop) {
      ref.listen(snapshotsProvider, (_, _) {
        _updateTray();
        _evaluateAlerts();
      });
      ref.listen(settingsProvider, (prev, next) {
        if (prev?.widgetPin != next.widgetPin) {
          unawaited(_window?.applyPin(next.widgetPin));
        }
        if (prev?.launchAtStartup != next.launchAtStartup) {
          _applyAutostart(next.launchAtStartup);
        }
        if (prev?.enabled != next.enabled) _updateTray();
        if (prev?.lastMode != next.lastMode ||
            prev?.updatePolicy != next.updatePolicy) {
          _maybeAutoUpdate();
        }
      });
      ref.listen(appVisibleProvider, (_, _) => _maybeAutoUpdate());
    }

    final providers = settings.visibleProviders;
    final snaps = ref.watch(snapshotsProvider).value ?? const {};
    final shown = {
      for (final id in providers)
        if (snaps[id] != null) id: snaps[id]!,
    };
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
    final Widget home = mode == WindowMode.widget
        ? WidgetPage(
            providers: providers,
            showRemaining: settings.showRemaining,
            mori: settings.showMori
                ? Mori(
                    stage: stage,
                    summary: summary,
                    height: 60,
                    roam: false,
                    lookUpKey: fetched,
                    reaction: _reaction,
                  )
                : null,
            onDoubleTap: () => _switchMode(WindowMode.dashboard),
            onSecondaryTap: widget.desktop ? (_) => _showWidgetMenu() : null,
            onDragStart: () => _window?.startDragging(),
          )
        : DashboardPage(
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
                    ),
                  )
                : null,
            banner: const UpdateBanner(),
            bannerShown: bannerShown(ref.watch(updateProvider)),
            onOpenSettings: _openSettings,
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
          return MediaQuery(
            data: mq.copyWith(
              disableAnimations: mq.disableAnimations || reduce,
            ),
            child: child!,
          );
        },
        home: home,
      ),
    );
  }
}
