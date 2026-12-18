import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/desktop/window_caption.dart';
import 'package:tokmori/shared/theme.dart';

void main() {
  testWidgets('caption buttons work above the navigator (no overlay)', (
    t,
  ) async {
    final max = ValueNotifier(false);
    addTearDown(max.dispose);
    final calls = <String>[];
    for (final b in [Brightness.light, Brightness.dark]) {
      await t.pumpWidget(
        MaterialApp(
          theme: tokTheme(b),
          // Same place as in the app: MaterialApp.builder, outside the
          // Navigator and its Overlay.
          builder: (context, child) => Stack(
            children: [
              child!,
              Positioned(
                top: 15,
                right: 0,
                child: WindowCaptionButtons(
                  maximized: max,
                  onMinimize: () => calls.add('min'),
                  onToggleMaximize: () => calls.add('max'),
                  onClose: () => calls.add('close'),
                ),
              ),
            ],
          ),
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );
      expect(t.takeException(), isNull);
    }
    final buttons = find.byType(GestureDetector);
    expect(buttons, findsNWidgets(3));
    await t.tap(buttons.at(0));
    await t.tap(buttons.at(1));
    await t.tap(buttons.at(2));
    expect(calls, ['min', 'max', 'close']);
    expect(
      t.getSize(find.byType(WindowCaptionButtons)).width,
      captionButtonsWidth,
    );
    // Maximized: the middle button restores.
    expect(find.text(String.fromCharCode(0xE922)), findsOneWidget);
    max.value = true;
    await t.pump();
    expect(find.text(String.fromCharCode(0xE923)), findsOneWidget);
  });
}
