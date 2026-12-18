import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Widget host(Widget child) => MaterialApp(
  theme: tokTheme(Brightness.light),
  home: Scaffold(
    body: Center(child: SizedBox(width: 280, child: child)),
  ),
);

void main() {
  testWidgets('claude card shows name, rings, legend and extras', (t) async {
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow)),
    );
    expect(find.textContaining('Claude'), findsOneWidget);
    expect(find.textContaining('Pro'), findsOneWidget);
    expect(find.text('42%'), findsOneWidget);
    expect(find.textContaining('주간 55%'), findsOneWidget);
    expect(find.textContaining('5시간 42%'), findsOneWidget);
    expect(find.textContaining('리셋 2시간 10분'), findsOneWidget);
    expect(find.text('주간 · Fable 5%'), findsOneWidget);
  });

  testWidgets('showRemaining shows 58% in the centre', (t) async {
    await t.pumpWidget(
      host(
        ProviderCard(
          snapshot: claudeSnap(),
          showRemaining: true,
          now: fixedNow,
        ),
      ),
    );
    expect(find.text('58%'), findsOneWidget);
  });

  testWidgets('needsLogin without windows shows the message and no 0%', (
    t,
  ) async {
    final snap = ProviderSnapshot(
      provider: ProviderId.claude,
      windows: const [],
      fetchedAt: fixedNow,
      status: SnapshotStatus.needsLogin,
      message: 'Claude Code에 로그인해 주세요',
    );
    await t.pumpWidget(host(ProviderCard(snapshot: snap, now: fixedNow)));
    expect(find.text('Claude Code에 로그인해 주세요'), findsOneWidget);
    expect(find.textContaining('0%'), findsNothing);
  });

  testWidgets('stale snapshot paints the ring grey', (t) async {
    final snap = claudeSnap(
      status: SnapshotStatus.stale,
      message: 'Claude 사용량을 가져오지 못했어요',
    );
    await t.pumpWidget(host(ProviderCard(snapshot: snap, now: fixedNow)));
    final ring = t.widget<UsageRing>(find.byType(UsageRing));
    expect(ring.stale, isTrue);
    // What the painter actually draws: both arcs grey.
    final painted = t.renderObject(
      find.descendant(
        of: find.byType(UsageRing),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(
      painted,
      paints
        ..circle()
        ..arc(color: TokColors.stale)
        ..circle()
        ..arc(color: TokColors.stale),
    );
    expect(find.text('Claude 사용량을 가져오지 못했어요'), findsOneWidget);
    // Last good value is still shown, never 0%.
    expect(find.text('42%'), findsOneWidget);
  });

  testWidgets('a fresh snapshot paints by usage, not grey', (t) async {
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow)),
    );
    final painted = t.renderObject(
      find.descendant(
        of: find.byType(UsageRing),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(
      painted,
      paints
        ..circle()
        ..arc(color: ringColorFor(42, stale: false))
        ..circle()
        ..arc(color: ringColorFor(55, stale: false)),
    );
    expect(ringColorFor(42, stale: false), isNot(TokColors.stale));
  });

  testWidgets('antigravity with one window has one ring and no inner legend', (
    t,
  ) async {
    await t.pumpWidget(host(ProviderCard(snapshot: agySnap(), now: fixedNow)));
    final ring = t.widget<UsageRing>(find.byType(UsageRing));
    expect(ring.selection.outer?.id, 'weekly');
    expect(ring.selection.inner, isNull);
    expect(find.byKey(const ValueKey('legend-inner')), findsNothing);
    expect(find.byKey(const ValueKey('legend-outer')), findsOneWidget);
    expect(find.textContaining('주간 20%'), findsOneWidget);
  });
}
