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
    expect(s.launchAtStartup, isFalse);
    expect(s.widgetPin, WidgetPin.desktop);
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
      launchAtStartup: true,
      widgetPin: WidgetPin.alwaysOnTop,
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
