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

/// This app's latest release on GitHub, in the browser.
Future<void> openReleasePage() =>
    _channel.invokeMethod<void>('openReleasePage');
