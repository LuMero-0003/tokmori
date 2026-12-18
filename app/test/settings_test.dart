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
    expect(s.enabled, ProviderId.values.toSet());
    expect(s.lastMode, WindowMode.dashboard);
    expect(s.bounds, isEmpty);
    expect(s.updatePolicy, UpdatePolicy.auto);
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
    );
    expect(Settings.fromJson(s.toJson()), s);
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
  });

  group('startupMode', () {
    final widgetOnStart = const Settings().copyWith(
      launchWidgetAtStartup: true,
    );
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
