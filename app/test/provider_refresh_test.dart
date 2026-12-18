import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/dashboard_page.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

class GatedCollector implements UsageCollector {
  GatedCollector(this.id, this.snapshot);
  @override
  final ProviderId id;
  final ProviderSnapshot snapshot;
  Completer<void> gate = Completer<void>()..complete();
  int calls = 0;

  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async {
    calls++;
    await gate.future;
    return snapshot;
  }
}

void main() {
  test('one provider refreshes alone and joins a global refresh', () async {
    final claude = GatedCollector(ProviderId.claude, claudeSnap());
    final codex = GatedCollector(ProviderId.codex, codexSnap());
    final poller = UsagePoller(collectors: [claude, codex]);
    addTearDown(poller.dispose);
    final c = ProviderContainer(
      overrides: [pollerProvider.overrideWithValue(poller)],
    );
    addTearDown(c.dispose);

    final one = c.read(providerRefreshingProvider.notifier).run(
      ProviderId.claude,
    );
    expect(c.read(providerRefreshingProvider), {ProviderId.claude});
    // A second click while it runs is ignored.
    unawaited(c.read(providerRefreshingProvider.notifier).run(ProviderId.claude));
    await one;
    expect(c.read(providerRefreshingProvider), isEmpty);
    expect(claude.calls, 1);
    expect(codex.calls, 0);

    // During a global refresh a retry shares its collection.
    claude.gate = Completer<void>();
    final all = c.read(refreshingProvider.notifier).run();
    final retry = c.read(providerRefreshingProvider.notifier).run(
      ProviderId.claude,
    );
    claude.gate.complete();
    await Future.wait([all, retry]);
    expect(claude.calls, 2);
    expect(codex.calls, 1);
  });

  Widget host(Widget child) => MaterialApp(
    theme: tokTheme(Brightness.light),
    home: Scaffold(
      body: Center(child: SizedBox(width: 280, height: 520, child: child)),
    ),
  );

  testWidgets('a failed or old card offers a retry; a fresh one does not', (
    t,
  ) async {
    var retried = 0;
    for (final status in [SnapshotStatus.stale, SnapshotStatus.error]) {
      await t.pumpWidget(
        host(
          ProviderCard(
            snapshot: claudeSnap(status: status, message: '실패'),
            now: fixedNow,
            onRefresh: () => retried++,
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.byTooltip('다시 시도'));
      await t.pump(const Duration(seconds: 1));
    }
    expect(retried, 2);
    await t.pumpWidget(
      host(
        ProviderCard(
          snapshot: claudeSnap(),
          now: fixedNow,
          onRefresh: () => retried++,
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    expect(find.byTooltip('다시 시도'), findsNothing);
  });

  testWidgets('right-clicking a card reports where', (t) async {
    Offset? at;
    await t.pumpWidget(
      host(
        ProviderCard(
          snapshot: claudeSnap(),
          now: fixedNow,
          onSecondaryTap: (p) => at = p,
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    final centre = t.getCenter(find.byType(ProviderCard));
    await t.tapAt(centre, buttons: kSecondaryButton);
    await t.pump();
    expect(at, centre);
  });

  testWidgets('dashboard: a card menu refreshes only that provider', (
    t,
  ) async {
    t.view.physicalSize = const Size(900, 560);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final claude = GatedCollector(ProviderId.claude, claudeSnap());
    final codex = GatedCollector(ProviderId.codex, codexSnap());
    final poller = UsagePoller(
      collectors: [claude, codex],
      initial: {
        ProviderId.claude: claudeSnap(),
        ProviderId.codex: codexSnap(),
      },
    );
    addTearDown(poller.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          pollerProvider.overrideWithValue(poller),
          clockProvider.overrideWithValue(() => fixedNow),
        ],
        child: MaterialApp(
          theme: tokTheme(Brightness.light),
          home: const DashboardPage(
            providers: [ProviderId.claude, ProviderId.codex],
          ),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 2));
    final card = find.byType(ProviderCard).at(1);
    await t.tapAt(t.getCenter(card), buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.tap(find.text('Codex 새로고침'));
    await t.pump(const Duration(seconds: 1));
    expect(codex.calls, 1);
    expect(claude.calls, 0);
  });
}
