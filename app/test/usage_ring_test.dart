import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

void main() {
  test('ringColorFor follows the percent bands and stale', () {
    expect(ringColorFor(10, stale: false), TokColors.green);
    expect(ringColorFor(50, stale: false), TokColors.yellow);
    expect(ringColorFor(79.9, stale: false), TokColors.yellow);
    expect(ringColorFor(80, stale: false), TokColors.red);
    expect(ringColorFor(90, stale: true), TokColors.stale);
  });

  testWidgets('centre shows used percent and the outer label', (t) async {
    final sel = selectRings(claudeSnap().windows);
    await t.pumpWidget(
      MaterialApp(
        theme: tokTheme(Brightness.light),
        home: Scaffold(body: UsageRing(selection: sel, stale: false)),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    expect(find.text('42%'), findsOneWidget);
    expect(find.text('5시간'), findsOneWidget);
  });

  testWidgets('showRemaining flips the centre number', (t) async {
    final sel = selectRings(claudeSnap().windows);
    await t.pumpWidget(
      MaterialApp(
        theme: tokTheme(Brightness.light),
        home: Scaffold(
          body: UsageRing(selection: sel, stale: false, showRemaining: true),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    expect(find.text('58%'), findsOneWidget);
    expect(find.text('5시간 남음'), findsOneWidget);
  });

  testWidgets('no windows shows no percent', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: tokTheme(Brightness.light),
        home: const Scaffold(
          body: UsageRing(selection: RingSelection(), stale: true),
        ),
      ),
    );
    expect(find.textContaining('%'), findsNothing);
  });
}
