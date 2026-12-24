import 'package:flutter/services.dart';

/// What only the phone's own code can do (`MainActivity.kt`).
const _channel = MethodChannel('tokmori/phone');

/// Whether the camera may be used, after the system's question if needed.
Future<bool> askForCamera() async =>
    await _channel.invokeMethod<bool>('askForCamera') ?? false;

/// After a refusal: whether asking for the camera again shows the question
/// (false once the user said no for good).
Future<bool> canAskForCamera() async =>
    await _channel.invokeMethod<bool>('canAskForCamera') ?? false;

/// The system's settings of this app, with its permissions.
Future<void> openAppSettings() =>
    _channel.invokeMethod<void>('openAppSettings');

/// Whether Android lets this app open its installer.
Future<bool> mayInstallApps() async =>
    await _channel.invokeMethod<bool>('mayInstallApps') ?? false;

/// Opens the setting for that; [mayInstallApps] once the user is back.
Future<bool> askToInstallApps() async =>
    await _channel.invokeMethod<bool>('askToInstallApps') ?? false;

/// Where to put a downloaded APK: the one place [installUpdate] takes it
/// from, empty now.
Future<String> newUpdateFile() async =>
    (await _channel.invokeMethod<String>('newUpdateFile'))!;

/// Has Android install the file at [newUpdateFile], if it is a newer
/// version of this very app, signed the same, and named [version]. Says how
/// it went (`UpdateInstaller.kt`).
Future<String> installUpdate(String version) async =>
    (await _channel.invokeMethod<String>('installUpdate', version))!;

/// This app's latest release on GitHub, in the browser.
Future<void> openReleasePage() =>
    _channel.invokeMethod<void>('openReleasePage');
