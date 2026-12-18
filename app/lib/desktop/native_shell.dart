import 'dart:io';

import 'package:flutter/services.dart';

/// The Windows runner's `tokmori/window` channel (see
/// `windows/runner/flutter_window.cpp`).
///
/// The runner turns every WM_CLOSE into [onCloseRequested] and only lets the
/// window close after [quit]. A second app launch arrives as
/// [onShowDashboard].
class NativeShell {
  NativeShell({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('tokmori/window');

  final MethodChannel _channel;

  void listen({
    required Future<void> Function() onCloseRequested,
    required Future<void> Function() onShowDashboard,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'closeRequested':
          await onCloseRequested();
        case 'showDashboard':
          await onShowDashboard();
        default:
          throw MissingPluginException('tokmori/window: ${call.method}');
      }
    });
  }

  /// The runner's top-level window handle, or null when there is no runner.
  Future<int?> windowHandle() async {
    try {
      return await _channel.invokeMethod<int>('hwnd');
    } on MissingPluginException {
      return null;
    }
  }

  /// Closes the window for real, which ends the process. Without a runner
  /// (or if the call fails) the process exits directly.
  Future<void> quit() async {
    _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('quit');
    } on MissingPluginException {
      exit(0);
    } on PlatformException catch (e) {
      stderr.writeln('quit: runner refused (${e.code})');
      exit(0);
    }
  }
}
