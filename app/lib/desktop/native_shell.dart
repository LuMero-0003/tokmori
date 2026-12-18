import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

/// The Windows runner's `tokmori/window` channel (see
/// `windows/runner/flutter_window.cpp`).
///
/// The runner turns every WM_CLOSE into [onCloseRequested] and only lets the
/// window close after [quit]. A second app launch arrives as
/// [onShowDashboard]. The runner starts with its window hidden: Dart shows
/// it once the first frame of the saved mode is drawn ([waitForFrame]), or
/// through [show] when the window cannot be controlled otherwise.
class NativeShell {
  NativeShell({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('tokmori/window');

  final MethodChannel _channel;

  void listen({
    required Future<void> Function() onCloseRequested,
    required Future<void> Function() onShowDashboard,
    void Function(bool reduce)? onReduceMotionChanged,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'closeRequested':
          await onCloseRequested();
        case 'showDashboard':
          await onShowDashboard();
        case 'reduceMotionChanged':
          onReduceMotionChanged?.call(call.arguments == true);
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

  /// Whether Windows "animation effects" are off; false without a runner.
  Future<bool> reduceMotion() async {
    try {
      return await _channel.invokeMethod<bool>('reduceMotion') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Completes once the runner has drawn the next frame (at most
  /// [timeout]; false when it timed out or there is no runner).
  Future<bool> waitForFrame({
    Duration timeout = const Duration(milliseconds: 400),
  }) async {
    try {
      await _channel.invokeMethod<void>('waitForFrame').timeout(timeout);
      return true;
    } on MissingPluginException {
      return false;
    } on TimeoutException {
      return false;
    }
  }

  /// Shows the runner's window directly (used when nativeapi cannot find
  /// it, so the app is never left invisible).
  Future<void> show() async {
    try {
      await _channel.invokeMethod<void>('show');
    } on MissingPluginException {
      stderr.writeln('window: no runner to show the window');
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
