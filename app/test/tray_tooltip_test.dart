import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/desktop/tray_controller.dart';

void main() {
  test(
    'no tooltip while the tray menu is open, then the latest text',
    () async {
      final applied = <String>[];
      final tip = TrayTooltip(applied.add)..set('토큰모리');
      final menu = Completer<int?>();
      final open = tip.hiddenWhile(() => menu.future);
      expect(applied, ['토큰모리', '']);
      // A usage update while the menu is open waits for it to close.
      tip.set('Claude 34%');
      expect(applied.last, '');
      menu.complete(3);
      expect(await open, 3);
      expect(applied, ['토큰모리', '', 'Claude 34%']);
    },
  );

  test('the tooltip comes back when the menu fails', () async {
    final applied = <String>[];
    final tip = TrayTooltip(applied.add)..set('토큰모리');
    await expectLater(
      tip.hiddenWhile<int?>(() async => throw StateError('no popup')),
      throwsStateError,
    );
    expect(applied.last, '토큰모리');
  });

  test(
    'a menu opened over an open one restores once, after the outer',
    () async {
      final applied = <String>[];
      final tip = TrayTooltip(applied.add)..set('a');
      final outer = Completer<void>();
      final first = tip.hiddenWhile(() => outer.future);
      await tip.hiddenWhile(() async {});
      expect(applied.last, '', reason: 'the outer menu is still open');
      outer.complete();
      await first;
      expect(applied, ['a', '', 'a']);
    },
  );

  test('the same text is not sent again', () {
    final applied = <String>[];
    TrayTooltip(applied.add)
      ..set('a')
      ..set('a');
    expect(applied, ['a']);
  });
}
