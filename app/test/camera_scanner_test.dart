// The scanner page with a pretend camera; the real one is only on a phone.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/mobile/camera_scanner.dart';
import 'package:tokmori_core/tokmori_core.dart' show syncLink;

const id = '0123456789abcdef0123456789abcdef';

void main() {
  late void Function(String) read;
  late bool denied;
  late bool broken;
  late bool canAskAgain;
  late int cameras;
  final native = <String>[];
  final results = <String?>[];

  Widget camera({
    required void Function(String text) onText,
    required Widget Function(bool permissionDenied) trouble,
  }) {
    read = onText;
    return _Camera(
      onOpen: () => cameras++,
      child: denied || broken ? trouble(denied) : const SizedBox.expand(),
    );
  }

  setUp(() {
    denied = broken = canAskAgain = false;
    cameras = 0;
    native.clear();
    results.clear();
  });

  Future<void> open(WidgetTester t, {double textScale = 1}) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    const channel = MethodChannel('tokmori/phone');
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      c,
    ) async {
      native.add(c.method);
      return c.method == 'canAskForCamera' ? canAskAgain : null;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => results.add(
              await Navigator.of(context).push<String>(
                MaterialPageRoute(builder: (_) => ScannerPage(camera: camera)),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
  }

  test('only the PC\'s whole link counts', () {
    expect(scannedLink(syncLink(id)), syncLink(id));
    for (final other in [
      null,
      '',
      id,
      'https://example.com/?g=$id',
      'tokenmori://link?g=x',
      'tokenmori://other?g=$id',
      'WIFI:S:x;;',
      'tokenmori://LINK/?G=$id',
      'tokenmori://link/?g=$id',
      'TOKENMORI://link?g=$id',
      'tokenmori://link?g=${'A' * 32}',
      ' tokenmori://link?g=$id',
      'tokenmori://link?g=$id\n',
      'tokenmori://link?g=$id&x=1',
    ]) {
      expect(scannedLink(other), isNull, reason: '$other');
    }
  });

  testWidgets('goes back with the first right code, once', (t) async {
    await open(t);
    read('https://example.com');
    await t.pump();
    expect(find.textContaining('토큰모리의 코드가 아니에요'), findsOneWidget);
    read('tokenmori://link?g=$id');
    read('tokenmori://link?g=$id');
    await t.pumpAndSettle();
    expect(results, ['tokenmori://link?g=$id']);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('denied: asks again', (t) async {
    denied = canAskAgain = true;
    await open(t, textScale: 2);
    expect(t.takeException(), isNull);
    expect(find.text('카메라를 쓸 수 있게 허용해 주세요'), findsOneWidget);
    denied = false;
    await t.ensureVisible(find.text('다시 시도'));
    await t.tap(find.text('다시 시도'));
    await t.pumpAndSettle();
    expect(cameras, 2);
    expect(find.text('다시 시도'), findsNothing);
  });

  testWidgets('denied for good: to the settings, and tried on return', (
    t,
  ) async {
    denied = true;
    await open(t);
    expect(find.text('카메라 권한이 꺼져 있어요'), findsOneWidget);
    void leaveAndReturn() {
      for (final s in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        t.binding.handleAppLifecycleStateChanged(s);
      }
    }

    // The permission dialog also makes the app inactive: no loop.
    leaveAndReturn();
    await t.pumpAndSettle();
    expect(cameras, 1);
    await t.tap(find.text('설정 열기'));
    expect(native, ['canAskForCamera', 'openAppSettings']);
    denied = false;
    leaveAndReturn();
    await t.pumpAndSettle();
    expect(cameras, 2);
    expect(find.text('설정 열기'), findsNothing);
  });

  testWidgets('any other trouble says so', (t) async {
    broken = true;
    await open(t);
    expect(find.text('카메라를 열지 못했어요'), findsOneWidget);
    expect(native, isEmpty);
  });
}

class _Camera extends StatefulWidget {
  const _Camera({required this.onOpen, required this.child});
  final VoidCallback onOpen;
  final Widget child;
  @override
  State<_Camera> createState() => _CameraState();
}

class _CameraState extends State<_Camera> {
  @override
  void initState() {
    super.initState();
    widget.onOpen();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
