import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:local_notifier/local_notifier.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori_core/tokmori_core.dart';
import 'package:tray_manager/tray_manager.dart' as tray;

import 'app_state.dart';
import 'desktop/dashboard_page.dart';
import 'desktop/notifier.dart';
import 'desktop/settings_page.dart';
import 'desktop/tray_controller.dart';
import 'desktop/update_controller.dart';
import 'desktop/updater.dart';
import 'desktop/widget_page.dart';
import 'desktop/window_controller.dart';
import 'settings.dart';
import 'shared/mori.dart';
import 'shared/summary.dart';
import 'shared/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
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

class _TokmoriAppState extends ConsumerState<TokmoriApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  WindowController? _window;
  TrayController? _tray;
  AlertService? _alerts;
  tray.Menu? _widgetMenu;
  final List<tray.MenuItem> _widgetMenuItems = [];

  @override
  void initState() {
    super.initState();
    if (widget.desktop) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _initDesktop());
    }
  }

  Future<void> _initDesktop() async {
    final w = await resolveAppWindow();
    if (!mounted) return;
    if (w == null) {
      stderr.writeln('window: app window not found; window modes disabled');
    } else {
      _window = WindowController(
        w,
        readSettings: () => ref.read(settingsProvider),
        writeSettings: (s) => ref.read(settingsProvider.notifier).set(s),
        onVisibilityChanged: (v) =>
            ref.read(appVisibleProvider.notifier).set(v),
      )..onCloseToWidget = () => _switchMode(WindowMode.widget);
      await _window!.setMode(ref.read(settingsProvider).lastMode);
    }

    final t = TrayController(
      onDashboard: () => _switchMode(WindowMode.dashboard),
      onWidget: () => _switchMode(WindowMode.widget),
      onRefresh: _refresh,
      onQuit: _quit,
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
      ..dashboardVisible = () =>
          ref.read(settingsProvider).lastMode == WindowMode.dashboard &&
          ref.read(appVisibleProvider);
    updates.start(
      Updater(
        client: ref.read(httpClientProvider),
        currentVersion: info.version,
      ),
      onReadyToExit: () {
        unawaited(_notify('토큰모리 업데이트', '새 버전으로 바꾸고 다시 켤게요'));
        Timer(const Duration(milliseconds: 800), _quit);
      },
    );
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

  void _maybeAutoUpdate() {
    ref
        .read(updateProvider.notifier)
        .maybeAutoInstall(
          dashboardVisible:
              ref.read(settingsProvider).lastMode == WindowMode.dashboard &&
              ref.read(appVisibleProvider),
        );
  }

  void _refresh() => unawaited(ref.read(pollerProvider).refreshNow());

  void _quit() {
    _tray?.dispose();
    _tray = null;
    final w = _window;
    if (w == null) exit(0);
    w.quit();
  }

  Future<void> _switchMode(WindowMode m) async {
    _navigatorKey.currentState?.popUntil((r) => r.isFirst);
    await ref
        .read(settingsProvider.notifier)
        .update((s) => s.copyWith(lastMode: m));
    await _window?.setMode(m);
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
    add('종료', _quit);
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
    _disposeWidgetMenu();
    _tray?.dispose();
    _window?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final visible = ref.watch(appVisibleProvider);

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
    final summary = moriSummary(shown, ref.watch(clockProvider)().toUtc());
    final Widget home = settings.lastMode == WindowMode.widget
        ? WidgetPage(
            providers: providers,
            showRemaining: settings.showRemaining,
            mori: settings.showMori
                ? Mori(stage: stage, summary: summary, height: 60, roam: false)
                : null,
            onDoubleTap: () => _switchMode(WindowMode.dashboard),
            onSecondaryTap: widget.desktop ? (_) => _showWidgetMenu() : null,
            onDragStart: () => _window?.startDragging(),
          )
        : DashboardPage(
            providers: providers,
            showRemaining: settings.showRemaining,
            bottom: settings.showMori
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(24, 0, 160, 6),
                    child: Mori(stage: stage, summary: summary, height: 72),
                  )
                : null,
            banner: const UpdateBanner(),
            onOpenSettings: () => _navigatorKey.currentState?.push(
              MaterialPageRoute<void>(
                builder: (_) => SettingsPage(
                  onSwitchToWidget: () => _switchMode(WindowMode.widget),
                  extra: const UpdateSettingsTile(),
                ),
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
        home: home,
      ),
    );
  }
}
