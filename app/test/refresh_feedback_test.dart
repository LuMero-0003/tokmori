import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/refresh_glyph.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

ProviderSnapshot failed(ProviderSnapshot s) => ProviderSnapshot(
  provider: s.provider,
  plan: s.plan,
  windows: s.windows,
  fetchedAt: s.fetchedAt,
  status: SnapshotStatus.stale,
  message: '가져오지 못했어요',
);

Widget host(Widget child, {bool reduced = false}) => MaterialApp(
  theme: tokTheme(Brightness.light),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduced),
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  for (final reduced in [false, true]) {
    testWidgets('a finished refresh shows a check (reduced: $reduced)', (
      t,
    ) async {
      Widget glyph(bool busy) =>
          host(RefreshGlyph(busy: busy, confirm: true), reduced: reduced);
      await t.pumpWidget(glyph(true));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      await t.pumpWidget(glyph(false));
      await t.pump(const Duration(milliseconds: 200));
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await t.pump(RefreshGlyph.confirmShown);
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      expect(find.byIcon(Icons.refresh_rounded), findsOneWidget);
    });
  }

  testWidgets('without confirm no check appears', (t) async {
    await t.pumpWidget(host(const RefreshGlyph(busy: true)));
    await t.pump(const Duration(milliseconds: 300));
    await t.pumpWidget(host(const RefreshGlyph(busy: false)));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.byIcon(Icons.check_rounded), findsNothing);
  });

  test('a manual refresh reports the providers that failed', () async {
    final poller = UsagePoller(
      collectors: [
        FakeCollector(claudeSnap()),
        FakeCollector(failed(codexSnap())),
      ],
    );
    addTearDown(poller.dispose);
    final c = ProviderContainer(
      overrides: [pollerProvider.overrideWithValue(poller)],
    );
    addTearDown(c.dispose);
    expect(c.read(refreshOutcomeProvider), isNull);
    await c.read(refreshingProvider.notifier).run();
    final first = c.read(refreshOutcomeProvider)!;
    expect(first.failed, {ProviderId.codex});
    await c.read(providerRefreshingProvider.notifier).run(ProviderId.claude);
    final second = c.read(refreshOutcomeProvider)!;
    expect(second.seq, greaterThan(first.seq));
    expect(second.failed, isEmpty);
    await c.read(providerRefreshingProvider.notifier).run(ProviderId.codex);
    expect(c.read(refreshOutcomeProvider)!.failed, {ProviderId.codex});
  });

  test('a forgotten per-card refresh reports nothing', () async {
    final gate = Completer<void>();
    final poller = UsagePoller(
      collectors: [_Gated(failed(codexSnap()), gate.future)],
    );
    addTearDown(poller.dispose);
    final c = ProviderContainer(
      overrides: [pollerProvider.overrideWithValue(poller)],
    );
    addTearDown(c.dispose);
    final run = c
        .read(providerRefreshingProvider.notifier)
        .run(ProviderId.codex);
    // Turned off meanwhile.
    c.read(providerRefreshingProvider.notifier).forget(ProviderId.codex);
    gate.complete();
    await run;
    expect(c.read(refreshOutcomeProvider), isNull);
  });

  for (final reduced in [false, true]) {
    testWidgets('a failed card pulses its status line once '
        '(reduced: $reduced)', (t) async {
      final snap = failed(codexSnap());
      Widget card(int? pulse) => host(
        SizedBox(
          width: 300,
          height: 420,
          child: ProviderCard(snapshot: snap, now: fixedNow, failPulse: pulse),
        ),
        reduced: reduced,
      );
      double alpha() {
        final box = t.widget<DecoratedBox>(
          find.byKey(const ValueKey('status-pulse')),
        );
        return ((box.decoration as BoxDecoration).color?.a ?? 0);
      }

      await t.pumpWidget(card(null));
      await t.pumpAndSettle();
      expect(alpha(), 0);
      await t.pumpWidget(card(1));
      await t.pump(RefreshGlyph.confirmShown ~/ 4);
      if (reduced) {
        expect(alpha(), 0);
      } else {
        expect(alpha(), greaterThan(0));
      }
      await t.pumpAndSettle();
      expect(alpha(), 0);
      // The same outcome again (a rebuild) does not pulse.
      await t.pumpWidget(card(1));
      await t.pump(const Duration(milliseconds: 100));
      expect(alpha(), 0);
    });
  }
}

class _Gated implements UsageCollector {
  _Gated(this.snapshot, this.gate);
  final ProviderSnapshot snapshot;
  final Future<void> gate;
  @override
  ProviderId get id => snapshot.provider;
  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    await gate;
    return snapshot;
  }
}
