import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'qr_scanner.dart';

/// Scans with the phone's camera; asks for the permission when the page
/// opens.
class CameraQrScanner implements QrScanner {
  const CameraQrScanner();

  @override
  bool get available => true;

  @override
  Future<String?> scan(BuildContext context) =>
      Navigator.of(context)
          .push(MaterialPageRoute<String>(builder: (_) => const ScannerPage()));
}

/// [text] of a scanned code when it is a PC's: the whole link, not just an
/// id as may be typed.
String? scannedLink(String? text) =>
    text != null &&
        text.startsWith('tokenmori://') &&
        gistIdFromLink(text) != null
    ? text
    : null;

enum CameraTrouble { denied, deniedForGood, other }

/// The camera's picture; reports each text it reads, or why there is none.
typedef CameraView = Widget Function({
  required void Function(String text) onText,
  required Widget Function(bool permissionDenied) trouble,
});

Widget _mobileScanner({
  required void Function(String text) onText,
  required Widget Function(bool permissionDenied) trouble,
}) => MobileScanner(
  onDetect: (capture) {
    for (final code in capture.barcodes) {
      if (code.rawValue case final text?) onText(text);
    }
  },
  errorBuilder: (_, e) =>
      trouble(e.errorCode == MobileScannerErrorCode.permissionDenied),
);

class ScannerPage extends StatefulWidget {
  const ScannerPage({super.key, this.camera = _mobileScanner});

  final CameraView camera;

  @override
  State<ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<ScannerPage> with WidgetsBindingObserver {
  static const _channel = MethodChannel('tokmori/camera');

  /// Another number: another camera, which asks again.
  int _attempt = 0;
  bool _inSettings = false;
  bool _done = false;
  bool _wrongCode = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only after our own button: the permission dialog also comes and goes.
    if (state == AppLifecycleState.resumed && _inSettings) {
      _inSettings = false;
      _retry();
    }
  }

  void _retry() => setState(() => _attempt++);

  void _openSettings() {
    _inSettings = true;
    unawaited(_channel.invokeMethod<void>('openSettings'));
  }

  void _onText(String text) {
    if (_done || !mounted) return;
    final link = scannedLink(text);
    if (link == null) {
      if (!_wrongCode) setState(() => _wrongCode = true);
      return;
    }
    _done = true;
    Navigator.of(context).pop(link);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      title: const Text('QR 코드 찍기'),
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
    ),
    body: Column(
      children: [
        Expanded(
          child: KeyedSubtree(
            key: ValueKey(_attempt),
            child: widget.camera(
              onText: _onText,
              trouble: (denied) => denied
                  ? FutureBuilder(
                      future: _askAgain(),
                      builder: (_, s) => s.hasData
                          ? _trouble(
                              s.data!
                                  ? CameraTrouble.denied
                                  : CameraTrouble.deniedForGood,
                            )
                          : const SizedBox.expand(),
                    )
                  : _trouble(CameraTrouble.other),
            ),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              _wrongCode
                  ? '토큰모리의 코드가 아니에요. PC의 설정 → 모바일 연결에 보이는 QR 코드를 비춰 주세요.'
                  : 'PC의 설정 → 모바일 연결에 보이는 QR 코드를 비춰 주세요.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                height: 22 / 15,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ],
    ),
  );

  /// Asked once for each camera.
  Future<bool> _askAgain() => _asked[_attempt] ??= _channel
      .invokeMethod<bool>('canAskAgain')
      .then((v) => v ?? false);
  final _asked = <int, Future<bool>>{};

  Widget _trouble(CameraTrouble t) {
    final (title, detail, action, onAction) = switch (t) {
      CameraTrouble.denied => (
        '카메라를 쓸 수 있게 허용해 주세요',
        'QR 코드를 찍는 데만 써요. 허용하지 않아도 뒤로 가서 연결 코드를 입력할 수 있어요.',
        '다시 시도',
        _retry,
      ),
      CameraTrouble.deniedForGood => (
        '카메라 권한이 꺼져 있어요',
        '앱 설정의 권한에서 카메라를 허용해 주세요. 뒤로 가서 연결 코드를 입력해도 돼요.',
        '설정 열기',
        _openSettings,
      ),
      CameraTrouble.other => (
        '카메라를 열지 못했어요',
        '다른 앱이 카메라를 쓰고 있는지 확인해 주세요. 뒤로 가서 연결 코드를 입력해도 돼요.',
        '다시 시도',
        _retry,
      ),
    };
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.no_photography_outlined,
              size: 40,
              color: Colors.white70,
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 18,
                height: 26 / 18,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              detail,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 14,
                height: 21 / 14,
                color: Colors.white70,
              ),
            ),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: onAction,
              style: OutlinedButton.styleFrom(
                foregroundColor: Colors.white,
                side: const BorderSide(color: Colors.white54),
                minimumSize: const Size(0, 48),
              ),
              child: Text(action),
            ),
          ],
        ),
      ),
    );
  }
}
