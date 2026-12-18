import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/mori.dart';
import 'package:tokmori/shared/mori_sprites.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Widget host(Widget child, {double width = 600}) => MaterialApp(
  theme: tokTheme(Brightness.light),
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomLeft,
      child: SizedBox(width: width, height: 120, child: child),
    ),
  ),
);

String? assetOf(WidgetTester t) {
  final img = t.widget<Image>(find.byType(Image));
  final p = img.image;
  return p is AssetImage ? p.assetName : null;
}

void main() {
  test('sprite paths', () {
    expect(MoriSprites.idle(MoriStage.asleep), 'assets/mori/asleep_idle.png');
    expect(MoriSprites.walk(MoriStage.calm, 2), 'assets/mori/calm_walk_2.png');
    expect(MoriSprites.walk(MoriStage.calm, 6), 'assets/mori/calm_walk_2.png');
  });

  test('moriSummary names the highest window', () {
    expect(
      moriSummary(allSnaps(), fixedNow),
      'Codex 5시간 한도 87%, 35분 뒤 리셋',
    );
    expect(moriSummary(const {}, fixedNow), '아직 사용량을 못 읽었어요');
  });

  testWidgets('asleep Mori shows the idle sprite', (t) async {
    await t.pumpWidget(
      host(const Mori(stage: MoriStage.asleep, summary: 'zz')),
    );
    expect(assetOf(t), 'assets/mori/asleep_idle.png');
    final img = t.widget<Image>(find.byType(Image));
    expect(img.filterQuality, FilterQuality.none);
    expect(img.isAntiAlias, isFalse);
  });

  testWidgets('roaming Mori walks and moves', (t) async {
    await t.pumpWidget(host(const Mori(stage: MoriStage.calm, summary: 's')));
    expect(assetOf(t), startsWith('assets/mori/calm_walk_'));
    final x0 = t.getTopLeft(find.byType(Image)).dx;
    await t.pump(const Duration(seconds: 1));
    final x1 = t.getTopLeft(find.byType(Image)).dx;
    expect(x1, isNot(x0));
  });

  testWidgets('roam false shows idle only', (t) async {
    await t.pumpWidget(
      host(const Mori(stage: MoriStage.calm, summary: 's', roam: false)),
    );
    expect(assetOf(t), 'assets/mori/calm_idle.png');
  });

  testWidgets('tapping Mori shows the summary for 4 seconds', (t) async {
    await t.pumpWidget(
      host(const Mori(stage: MoriStage.asleep, summary: 'Codex 87%')),
    );
    await t.tap(find.byType(Image));
    await t.pump();
    expect(find.text('Codex 87%'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    expect(find.text('Codex 87%'), findsNothing);
  });
}
