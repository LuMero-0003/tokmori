// The phone's camera widget against a pretend native side.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/mobile/phone_camera.dart';

void main() {
  late bool granted;
  late int? view;
  final started = <String>[];
  final disposed = <int>[];
  final texts = <String>[];

  setUp(() {
    granted = true;
    view = null;
    started.clear();
    disposed.clear();
    texts.clear();
  });

  Future<void> open(WidgetTester t) async {
    final messenger = t.binding.defaultBinaryMessenger;
    void mock(MethodChannel c, Future<Object?> Function(MethodCall) f) {
      messenger.setMockMethodCallHandler(c, f);
      addTearDown(() => messenger.setMockMethodCallHandler(c, null));
    }

    mock(const MethodChannel('tokmori/phone'), (c) async {
      expect(c.method, 'askForCamera');
      return granted;
    });
    mock(SystemChannels.platform_views, (c) async {
      final args = c.arguments;
      switch (c.method) {
        case 'create':
          expect((args as Map)['viewType'], 'tokmori/camera');
          final id = view = args['id'] as int;
          mock(MethodChannel('tokmori/camera_$id'), (c) async {
            started.add(c.method);
            return null;
          });
          return 1;
        case 'resize':
          return {'width': 1.0, 'height': 1.0};
        case 'dispose':
          disposed.add((args as Map)['id'] as int);
      }
      return null;
    });
    await t.pumpWidget(
      MaterialApp(
        home: PhoneCamera(
          onText: texts.add,
          trouble: (denied) => Text(denied ? 'denied' : 'broken'),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> fromNative(WidgetTester t, String method, [Object? args]) async {
    await t.binding.defaultBinaryMessenger.handlePlatformMessage(
      'tokmori/camera_$view',
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
    await t.pumpAndSettle();
  }

  testWidgets('allowed: starts once, passes on what it reads', (t) async {
    await open(t);
    expect(started, ['start']);
    await fromNative(t, 'text', 'a');
    await fromNative(t, 'text', 'b');
    expect(texts, ['a', 'b']);
  });

  testWidgets('denied: no camera at all', (t) async {
    granted = false;
    await open(t);
    expect(find.text('denied'), findsOneWidget);
    expect(view, isNull);
  });

  testWidgets('trouble: says so and lets the camera go', (t) async {
    await open(t);
    await fromNative(t, 'trouble');
    expect(find.text('broken'), findsOneWidget);
    expect(disposed, [view]);
  });

  testWidgets('leaving lets the camera go', (t) async {
    await open(t);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    expect(disposed, [view]);
    await fromNative(t, 'text', 'late');
    expect(texts, isEmpty);
  });
}
