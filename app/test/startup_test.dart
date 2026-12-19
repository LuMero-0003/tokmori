import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/main.dart';

void main() {
  testWidgets('a debug run can hold back the first frame', (t) async {
    final binding = t.binding;
    expect(delayFirstFrameForDebug(binding, const {}, debug: true), isNull);
    expect(
      delayFirstFrameForDebug(binding, const {
        'TOKMORI_DEBUG_FIRST_FRAME_DELAY_MS': '300',
      }, debug: false),
      isNull,
    );
    expect(binding.sendFramesToEngine, isTrue);
    expect(
      delayFirstFrameForDebug(binding, const {
        'TOKMORI_DEBUG_FIRST_FRAME_DELAY_MS': '300',
      }, debug: true),
      const Duration(milliseconds: 300),
    );
    expect(binding.sendFramesToEngine, isFalse);
    await t.pump(const Duration(milliseconds: 300));
    expect(binding.sendFramesToEngine, isTrue);
  });
}
