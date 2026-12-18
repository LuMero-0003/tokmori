import 'dart:async';

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/dashboard_page.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/tok_menu.dart';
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

    final one = c
        .read(providerRefreshingProvider.notifier)
        .run(ProviderId.claude);
    expect(c.read(providerRefreshingProvider), {ProviderId.claude});
    // A second click while it runs is ignored.
    unawaited(
      c.read(providerRefreshingProvider.notifier).run(ProviderId.claude),
    );
    await one;
    expect(c.read(providerRefreshingProvider), isEmpty);
    expect(claude.calls, 1);
    expect(codex.calls, 0);

    // During a global refresh a retry shares its collection.
    claude.gate = Completer<void>();
    final all = c.read(refreshingProvider.notifier).run();
    final retry = c
        .read(providerRefreshingProvider.notifier)
        .run(ProviderId.claude);
    claude.gate.complete();
    await Future.wait([all, retry]);
    expect(claude.calls, 2);
    expect(codex.calls, 1);
  });

  test('turned off and on mid-refresh: the card can retry at once', () async {
    final claude = GatedCollector(ProviderId.claude, claudeSnap());
    final poller = UsagePoller(collectors: [claude]);
    addTearDown(poller.dispose);
    final c = ProviderContainer(
      overrides: [pollerProvider.overrideWithValue(poller)],
    );
    addTearDown(c.dispose);
    final refreshing = c.read(providerRefreshingProvider.notifier);

    // A manual refresh hangs on a slow collection.
    claude.gate = Completer<void>();
    final old = refreshing.run(ProviderId.claude);
    expect(c.read(providerRefreshingProvider), {ProviderId.claude});

    // The user turns Claude off and on in the settings.
    const on = Settings(enabled: {ProviderId.claude});
    const off = Settings(enabled: {});
    applySettingsToPoller(poller, on, off, onDisabled: refreshing.forget);
    applySettingsToPoller(poller, off, on, onDisabled: refreshing.forget);
    expect(c.read(providerRefreshingProvider), isEmpty);

    // The new card's retry is not blocked by the old request.
    final slow = claude.gate;
    claude.gate = Completer<void>();
    final retry = refreshing.run(ProviderId.claude);
    expect(c.read(providerRefreshingProvider), {ProviderId.claude});
    expect(claude.calls, 2);

    // The old request ending does not clear the new one.
    slow.complete();
    await old;
    expect(c.read(providerRefreshingProvider), {ProviderId.claude});
    claude.gate.complete();
    await retry;
    expect(c.read(providerRefreshingProvider), isEmpty);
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

  testWidgets('dashboard: a card menu refreshes only that provider', (t) async {
    t.view.physicalSize = const Size(900, 560);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final claude = GatedCollector(ProviderId.claude, claudeSnap());
    final codex = GatedCollector(ProviderId.codex, codexSnap());
    final poller = UsagePoller(
      collectors: [claude, codex],
      initial: {ProviderId.claude: claudeSnap(), ProviderId.codex: codexSnap()},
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
    final at = t.getCenter(card);
    await t.tapAt(at, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    // The app's menu style (like the widget menu), opened at the click.
    final menu = find.byType(TokMenu<String>);
    expect(menu, findsOneWidget);
    expect(t.getTopLeft(menu), at);
    final deco =
        t
                .widget<DecoratedBox>(
                  find
                      .descendant(of: menu, matching: find.byType(DecoratedBox))
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(deco.color, TokPalette.light.card);
    expect(deco.borderRadius, BorderRadius.circular(12));
    // The app's text style (no fallback underline), no row lit on open.
    final label = t.renderObject<RenderParagraph>(find.text('Codex 새로고침'));
    expect(label.text.style?.decoration, isNot(TextDecoration.underline));
    final rows = find.descendant(
      of: menu,
      matching: find.byType(AnimatedContainer),
    );
    final row = t.widget<AnimatedContainer>(rows.first);
    expect((row.decoration! as BoxDecoration).color!.a, 0);
    // Escape closes it without a refresh.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(menu, findsNothing);
    expect(codex.calls, 0);

    // From the keyboard: Tab to the row, Enter.
    await t.tapAt(at, buttons: kSecondaryButton);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.tab);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump(const Duration(seconds: 1));
    expect(codex.calls, 1);
    expect(claude.calls, 0);
  });
}
