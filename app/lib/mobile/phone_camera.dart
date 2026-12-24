import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'native.dart';

/// The camera's picture; reads QR codes on the phone itself
/// (`ScannerView.kt`). Asks for the permission first; the camera is let go
/// with this widget and while the app is away.
class PhoneCamera extends StatefulWidget {
  const PhoneCamera({super.key, required this.onText, required this.trouble});

  final void Function(String text) onText;

  /// Shown in place of the picture when there is none.
  final Widget Function(bool permissionDenied) trouble;

  @override
  State<PhoneCamera> createState() => _PhoneCameraState();
}

enum _Camera { asking, on, denied, broken }

class _PhoneCameraState extends State<PhoneCamera> {
  var _camera = _Camera.asking;
  MethodChannel? _channel;

  @override
  void initState() {
    super.initState();
    unawaited(_ask());
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _ask() async {
    final granted = await askForCamera();
    if (mounted) {
      setState(() => _camera = granted ? _Camera.on : _Camera.denied);
    }
  }

  void _start(int id) {
    if (!mounted) return;
    final channel = _channel = MethodChannel('tokmori/camera_$id');
    channel.setMethodCallHandler((call) async {
      if (!mounted) return;
      switch (call.method) {
        case 'text':
          widget.onText(call.arguments as String);
        case 'trouble':
          setState(() => _camera = _Camera.broken);
      }
    });
    unawaited(channel.invokeMethod<void>('start'));
  }

  @override
  Widget build(BuildContext context) => switch (_camera) {
    _Camera.asking => const SizedBox.expand(),
    _Camera.on => AndroidView(
      viewType: 'tokmori/camera',
      onPlatformViewCreated: _start,
    ),
    _Camera.denied => widget.trouble(true),
    _Camera.broken => widget.trouble(false),
  };
}
