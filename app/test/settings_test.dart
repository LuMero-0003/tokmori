import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori_core/tokmori_core.dart';

void main() {
  test('defaults', () {
    const s = Settings();
    expect(s.pollMinutes, 5);
    expect(s.thresholds, [80, 95]);
    expect(s.notifications, isTrue);
    expect(s.themeMode, ThemeMode.system);
    expect(s.launchAtStartup, isTrue);
    expect(s.launchWidgetAtStartup, isFalse);
    expect(s.widgetPin, WidgetPin.desktop);
    expect(s.widgetLocked, isFalse);
    expect(s.showMori, isTrue);
    expect(s.showRemaining, isFalse);
    // DeepSeek needs consent first.
    expect(s.enabled, {
      ProviderId.claude,
      ProviderId.codex,
      ProviderId.antigravity,
    });
    expect(s.providersChecked, isTrue);
    expect(s.deepseekConsent, isFalse);
    expect(s.deepseekHintDismissed, isFalse);
    expect(s.lastMode, WindowMode.dashboard);
    expect(s.bounds, isEmpty);
    expect(s.updatePolicy, UpdatePolicy.auto);
    expect(s.closeToWidget, isTrue);
    expect(s.statsEnabled, isTrue);
    expect(s.diagnosticsExpanded, isFalse);
    expect(s.widgetPeriod, WidgetPeriod.fiveHour);
    // Nothing leaves the PC unless the user links a phone.
    expect(s.mobileGistId, isNull);
  });

  test('round-trips through JSON', () {
    final s = const Settings().copyWith(
      pollMinutes: 15,
      thresholds: [70, 90],
      notifications: false,
      themeMode: ThemeMode.dark,
      launchAtStartup: false,
      launchWidgetAtStartup: true,
      widgetPin: WidgetPin.alwaysOnTop,
      widgetLocked: true,
      showMori: false,
      showRemaining: true,
      enabled: {ProviderId.codex},
      lastMode: WindowMode.widget,
      bounds: {
        'widget': [10, 20, 320, 120],
      },
      updatePolicy: UpdatePolicy.notifyOnly,
      closeToWidget: false,
      statsEnabled: false,
      diagnosticsExpanded: true,
      widgetPeriod: WidgetPeriod.weekly,
    );
    expect(Settings.fromJson(s.toJson()), s);
    expect(s, isNot(s.copyWith(diagnosticsExpanded: false)));
    expect(s, isNot(s.copyWith(widgetPeriod: WidgetPeriod.fiveHour)));
    expect(s, isNot(s.copyWith(closeToWidget: true)));
    expect(s, isNot(s.copyWith(statsEnabled: true)));
  });

  test('a saved choice survives the new defaults', () {
    // A 0.1.0 settings file: written with every field, auto-start off.
    final old = Settings.fromJson({
      'launchAtStartup': false,
      'widgetPin': 'alwaysOnTop',
      'lastMode': 'widget',
    });
    expect(old.launchAtStartup, isFalse);
    expect(old.widgetPin, WidgetPin.alwaysOnTop);
    expect(old.launchWidgetAtStartup, isFalse);
    expect(old.widgetLocked, isFalse);
    // Existing users keep closing the dashboard into the widget.
    expect(old.closeToWidget, isTrue);
    expect(old.statsEnabled, isTrue);
  });

  test(
    'closing: the dashboard follows the setting, the widget never quits',
    () {
      const on = Settings();
      final off = on.copyWith(closeToWidget: false);
      expect(closeAction(WindowMode.dashboard, on), CloseAction.toWidget);
      expect(closeAction(WindowMode.dashboard, off), CloseAction.quit);
      expect(closeAction(WindowMode.widget, on), CloseAction.toWidget);
      expect(closeAction(WindowMode.widget, off), CloseAction.toWidget);
      // No window mode yet (the window is not attached): never quit.
      expect(closeAction(null, off), CloseAction.toWidget);
    },
  );

  group('startupMode', () {
    final widgetOnStart = const Settings().copyWith(
      launchWidgetAtStartup: true,
    );
    test('the run after an update opens the mode it had before', () {
      // An autostart widget (not remembered as lastMode) comes back as one.
      expect(
        startupMode(widgetOnStart, const [], resume: WindowMode.widget),
        WindowMode.widget,
      );
      expect(
        startupMode(
          widgetOnStart.copyWith(lastMode: WindowMode.widget),
          const [],
          resume: WindowMode.dashboard,
        ),
        WindowMode.dashboard,
      );
      expect(
        resumeModeFromArgs(['--after-update', '--resume-widget']),
        WindowMode.widget,
      );
      expect(
        resumeModeFromArgs(['--resume-dashboard', '--after-update']),
        WindowMode.dashboard,
      );
      // Only for the run the swap script started.
      expect(resumeModeFromArgs(['--resume-widget']), isNull);
      expect(resumeModeFromArgs(['--after-update', '--resume-x']), isNull);
      expect(resumeModeFromArgs(['--after-update']), isNull);
    });
    test('a launch by Windows opens the widget when asked', () {
      expect(startupMode(widgetOnStart, [autostartArg]), WindowMode.widget);
    });
    test('a manual launch opens the last mode', () {
      expect(startupMode(widgetOnStart, const []), WindowMode.dashboard);
      expect(
        startupMode(
          widgetOnStart.copyWith(lastMode: WindowMode.widget),
          const [],
        ),
        WindowMode.widget,
      );
    });
    test('without the sub-option a launch by Windows opens the last mode', () {
      expect(
        startupMode(const Settings(), [autostartArg]),
        WindowMode.dashboard,
      );
      // Auto-start off hides the sub-option, which then has no effect.
      expect(
        startupMode(widgetOnStart.copyWith(launchAtStartup: false), [
          autostartArg,
        ]),
        WindowMode.dashboard,
      );
    });
  });

  group('autostartAllowedFor', () {
    const temps = [r'C:\Users\me\AppData\Local\Temp'];
    bool ok(String p) => autostartAllowedFor(p, tempDirs: temps);
    test('a normal install location', () {
      expect(
        ok(r'C:\Users\me\AppData\Local\Programs\Tokenmori\tokmori.exe'),
        isTrue,
      );
      expect(ok(r'D:\Apps\tokenmori-0.1.1\tokmori.exe'), isTrue);
    });
    test('build output, temp and verify copies never register', () {
      expect(
        ok(
          r'C:\1. Proj\tokmori\app\build\windows\x64\runner\Debug\tokmori.exe',
        ),
        isFalse,
      );
      expect(ok(r'C:\Users\me\AppData\Local\Temp\x\app\tokmori.exe'), isFalse);
      expect(ok(r'c:/users/me/appdata/local/temp/run/tokmori.exe'), isFalse);
      expect(
        ok(r'C:\1. Proj\tokmori\dist\verify-0.1.0\app\tokmori.exe'),
        isFalse,
      );
      expect(ok(r'C:\1. Proj\tokmori\dist\preview\tokmori.exe'), isFalse);
    });
  });

  group('autostartAction', () {
    const exe = r'C:\Apps\Tokenmori\tokmori.exe';
    final want = startupCommand(exe);
    test('the command quotes the path and marks the launch', () {
      expect(want, '"C:\\Apps\\Tokenmori\\tokmori.exe" --autostart');
    });
    AutostartAction act({
      required bool on,
      bool changed = false,
      String? current,
      bool? approved,
    }) => autostartAction(
      enabled: on,
      userChanged: changed,
      current: current,
      approved: approved,
      wanted: want,
    );

    test('a launch with the setting on', () {
      // First run of a fresh install: register.
      expect(act(on: true), AutostartAction.write);
      // Already registered: nothing.
      expect(act(on: true, current: want), AutostartAction.none);
      // Turned off in Task Manager: left off and untouched.
      expect(
        act(on: true, current: want, approved: false),
        AutostartAction.none,
      );
      // Moved install: the path is updated, Windows' switch kept as is.
      expect(
        act(on: true, current: r'"D:\Old\tokmori.exe" --autostart'),
        AutostartAction.write,
      );
      expect(
        act(on: true, current: r'D:\Old\tokmori.exe', approved: false),
        AutostartAction.write,
      );
    });

    test('the user turns the setting on in the app', () {
      expect(
        act(on: true, changed: true, current: want, approved: false),
        AutostartAction.writeApproved,
      );
      expect(act(on: true, changed: true), AutostartAction.writeApproved);
    });

    test('the setting off', () {
      expect(act(on: false, current: want), AutostartAction.remove);
      expect(
        act(on: false, changed: true, current: want),
        AutostartAction.remove,
      );
      expect(act(on: false), AutostartAction.none);
    });
  });

  test('empty JSON gives defaults', () {
    expect(Settings.fromJson({}), const Settings());
  });

  test('invalid values fall back per field', () {
    final s = Settings.fromJson({
      'pollMinutes': 7,
      'thresholds': ['x', 200, 90],
      'themeMode': 'purple',
      'enabled': ['claude', 'nope'],
      'bounds': {
        'widget': [1, 2],
        'dashboard': [0, 0, 900, 560],
      },
      'widgetPin': 3,
    });
    expect(s.pollMinutes, 5);
    expect(s.thresholds, [90]);
    expect(s.themeMode, ThemeMode.system);
    expect(s.enabled, {ProviderId.claude});
    expect(s.bounds.keys, ['dashboard']);
    expect(s.widgetPin, WidgetPin.desktop);
  });

  test('store survives garbage and persists', () async {
    SharedPreferences.setMockInitialValues({settingsKey: '{not json'});
    final prefs = await SharedPreferences.getInstance();
    expect(readSettings(prefs), const Settings());
    final s = const Settings().copyWith(pollMinutes: 1);
    await writeSettings(prefs, s);
    expect(readSettings(prefs), s);
  });

  test(
    'a settings value of the wrong type gives defaults and is removed',
    () async {
      for (final bad in <Object>[
        42,
        true,
        1.5,
        <String>['x'],
      ]) {
        SharedPreferences.setMockInitialValues({settingsKey: bad});
        final prefs = await SharedPreferences.getInstance();
        expect(readSettings(prefs), const Settings(), reason: '$bad');
        await Future<void>.delayed(Duration.zero);
        expect(prefs.get(settingsKey), isNull, reason: '$bad');
      }
    },
  );
}
