// Widget mode: the 5시간 / 주간 view.
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_lines.dart';
import 'package:tokmori/shared/usage_period.dart';
import 'package:tokmori/shared/widget_reset.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

ProviderSnapshot snap(ProviderId id, List<UsageWindow> windows) =>
    ProviderSnapshot(
      provider: id,
      windows: windows,
      fetchedAt: fixedNow.subtract(const Duration(minutes: 1)),
      status: SnapshotStatus.ok,
    );

const h5 = Duration(hours: 5);
const d7 = Duration(days: 7);

void main() {
  group('periodView', () {
    test('keeps the windows of one period, the outer ring follows the '
        'usual rule within it', () {
      final c = claudeSnap();
      expect(
        selectRings(periodView(c, WidgetPeriod.fiveHour).windows).outer!.id,
        '5h',
      );
      // The unscoped weekly one, not the per-model one.
      expect(
        selectRings(periodView(c, WidgetPeriod.weekly).windows).outer!.id,
        '7d',
      );
      // Only scoped weekly windows: the fullest is the outer ring.
      expect(
        selectRings(periodView(scopedOnlySnap(), WidgetPeriod.weekly).windows)
            .outer!
            .id,
        '7d:fable',
      );
      expect(
        periodView(scopedOnlySnap(), WidgetPeriod.fiveHour).windows,
        isEmpty,
      );
      // Antigravity reports a weekly window only.
      expect(periodView(agySnap(), WidgetPeriod.fiveHour).windows, isEmpty);
      expect(periodView(agySnap(), WidgetPeriod.weekly).windows, hasLength(1));
    });

    test('other lengths belong to neither; a missing length goes by id', () {
      final s = snap(ProviderId.opencodeGo, [
        win('5h', '5시간', 10, duration: h5),
        win('7d', '주간', 20, duration: d7),
        win('30d', '월간', 30, duration: const Duration(days: 30)),
        win('24h', '24시간', 40, duration: const Duration(hours: 24)),
      ]);
      expect(
        [for (final w in periodView(s, WidgetPeriod.fiveHour).windows) w.id],
        ['5h'],
      );
      expect(
        [for (final w in periodView(s, WidgetPeriod.weekly).windows) w.id],
        ['7d'],
      );
      final cached = snap(ProviderId.claude, [
        win('5h', '5시간', 10),
        win('7d:fable', '주간 · Fable', 20),
        win('weekly', '주간', 30),
      ]);
      expect(
        [for (final w in periodView(cached, WidgetPeriod.weekly).windows) w.id],
        ['7d:fable', 'weekly'],
      );
      expect(
        [
          for (final w in periodView(cached, WidgetPeriod.fiveHour).windows)
            w.id,
        ],
        ['5h'],
      );
    });

    test('a balance and everything else of the snapshot stay', () {
      final ds = dsSnap();
      expect(identical(periodView(ds, WidgetPeriod.weekly), ds), isTrue);
      final c = claudeSnap(status: SnapshotStatus.stale);
      final v = periodView(c, WidgetPeriod.weekly);
      expect(v.status, SnapshotStatus.stale);
      expect(v.fetchedAt, c.fetchedAt);
      expect(v.plan, c.plan);
    });
  });

  group('widgetReset (review A5)', () {
    test('a reset time already past is never picked over one ahead', () {
      final s = snap(ProviderId.codex, [
        win(
          '5h',
          '5시간',
          90,
          duration: h5,
          resetIn: const Duration(minutes: -5),
        ),
        win('7d', '주간', 60, duration: d7, resetIn: const Duration(days: 2)),
      ]);
      expect(
        widgetReset([s], fixedNow)!.at,
        fixedNow.add(const Duration(days: 2)),
      );
      // Only past ones: the soonest of them ("갱신 대기").
      final past = snap(ProviderId.codex, [
        win(
          '5h',
          '5시간',
          90,
          duration: h5,
          resetIn: const Duration(minutes: -5),
        ),
      ]);
      expect(widgetCountdown([past], fixedNow), '갱신 대기');
    });
  });

  group('page', () {
    Future<List<int>> pumpPage(
      WidgetTester t,
      Map<ProviderId, ProviderSnapshot> snaps, {
      WidgetPeriod period = WidgetPeriod.fiveHour,
      List<ProviderId> providers = limitProviderIds,
      bool reduce = false,
      VoidCallback? onDragStart,
      Size size = const Size(320, 120),
      double dpr = 1,
    }) async {
      t.view.physicalSize = size * dpr;
      t.view.devicePixelRatio = dpr;
      addTearDown(t.view.reset);
      final taps = <int>[];
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
            clockProvider.overrideWithValue(() => fixedNow),
          ],
          child: MediaQuery(
            data: MediaQueryData(disableAnimations: reduce),
            child: MaterialApp(
              theme: tokTheme(Brightness.light),
              home: _Host(
                period: period,
                providers: providers,
                onPeriodTap: () => taps.add(1),
                onDragStart: onDragStart ?? () {},
              ),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      return taps;
    }

    testWidgets('5시간: the label, 5-hour rings, the 5-hour reset', (t) async {
      await pumpPage(t, allSnaps());
      expect(find.text('5시간'), findsOneWidget);
      expect(find.text('42%'), findsOneWidget);
      expect(find.text('87%'), findsOneWidget);
      // Antigravity has no 5-hour window: an empty ring, not its weekly.
      expect(find.text('20%'), findsNothing);
      expect(find.text('—'), findsOneWidget);
      expect(find.text('35분'), findsOneWidget);
      expect(find.text('Codex'), findsOneWidget);
    });

    testWidgets('주간: weekly rings and the soonest weekly reset among '
        'those at 50 %+', (t) async {
      await pumpPage(t, allSnaps(), period: WidgetPeriod.weekly);
      expect(find.text('주간'), findsOneWidget);
      expect(find.text('55%'), findsOneWidget);
      expect(find.text('31%'), findsOneWidget);
      expect(find.text('20%'), findsOneWidget);
      expect(find.text('42%'), findsNothing);
      expect(find.text('87%'), findsNothing);
      expect(find.text('—'), findsNothing);
      // Claude's weekly (55 %) is the only one at 50 %+.
      expect(find.text('3일 8시간'), findsOneWidget);
      expect(find.text('Claude'), findsOneWidget);
    });

    testWidgets('the label sits on the line of the clock\'s provider name, '
        'in its style, clear of the rings and the clock', (t) async {
      for (final providers in [
        limitProviderIds,
        const [
          ProviderId.claude,
          ProviderId.codex,
          ProviderId.antigravity,
          ProviderId.opencodeGo,
          ProviderId.deepseek,
        ],
      ]) {
        for (final (size, dpr) in [
          (const Size(240, 90), 1.0),
          (const Size(320, 120), 1.5),
          (const Size(1280, 480), 1.0),
        ]) {
          await pumpPage(
            t,
            allSnaps(),
            providers: providers,
            size: size,
            dpr: dpr,
          );
          final label = t.getRect(find.text('5시간'));
          final name = t.getRect(find.text('Codex'));
          expect(label.top, closeTo(name.top, 0.01));
          expect(label.height, closeTo(name.height, 0.01));
          final a = t.widget<Text>(find.text('5시간')).style!;
          final b = t.widget<Text>(find.text('Codex')).style!;
          expect(a.fontSize, b.fontSize);
          expect(a.fontWeight, b.fontWeight);
          final page = t.getRect(find.byType(WidgetPage));
          expect((label.center.dx - (page.center.dx)).abs(), lessThan(0.5));
          expect(label.overlaps(name), isFalse);
          for (final ring in t.widgetList(
            find.byKey(const ValueKey('ring-circle')),
          )) {
            final r = t.getRect(find.byWidget(ring));
            expect(label.bottom, lessThanOrEqualTo(r.top + 0.01));
          }
          final clock = t.getRect(find.byKey(const ValueKey('widget-reset')));
          expect(label.right, lessThan(clock.left));
        }
      }
    });

    testWidgets('the label is a button: click, hover, tooltip, keyboard; it '
        'never starts a drag', (t) async {
      var drags = 0;
      final taps = await pumpPage(t, allSnaps(), onDragStart: () => drags++);
      final label = find.text('5시간');
      expect(
        t.getSemantics(label),
        isSemantics(isButton: true, label: '5시간', tooltip: '주간 보기'),
      );
      await t.tap(label);
      await t.pump(const Duration(milliseconds: 400));
      expect(taps, hasLength(1));
      await t.drag(label, const Offset(40, 0));
      await t.pump(const Duration(milliseconds: 400));
      expect(drags, 0);
      // Pointer cursor and a hover state.
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(t.getCenter(label));
      await t.pump(const Duration(milliseconds: 300));
      expect(
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
        SystemMouseCursors.click,
      );
      expect(find.byKey(const ValueKey('period-hover')), findsOneWidget);
      // Focusable: Enter switches.
      Focus.of(t.element(label)).requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pump();
      expect(taps, hasLength(2));
    });

    testWidgets('switching animates the rings and cross-fades the label; '
        'reduced motion snaps', (t) async {
      for (final reduce in [false, true]) {
        await pumpPage(t, allSnaps(), reduce: reduce);
        final host = t.state<_HostState>(find.byType(_Host));
        host.set(WidgetPeriod.weekly);
        await t.pump();
        await t.pump(const Duration(milliseconds: 60));
        if (reduce) {
          expect(t.hasRunningAnimations, isFalse);
          expect(find.text('5시간'), findsNothing);
          expect(find.text('55%'), findsOneWidget);
        } else {
          // Both labels while they cross-fade; the ring between 42 and 55.
          expect(find.text('5시간'), findsOneWidget);
          expect(find.text('주간'), findsOneWidget);
          expect(t.hasRunningAnimations, isTrue);
          expect(find.text('55%'), findsNothing);
        }
        await t.pumpAndSettle();
        expect(find.text('5시간'), findsNothing);
        expect(find.text('55%'), findsOneWidget);
        expect(find.text('31%'), findsOneWidget);
      }
    });
  });

  test('Mori and the ring click follow the view', () {
    final weekly = {
      for (final e in allSnaps().entries)
        e.key: periodView(e.value, WidgetPeriod.weekly),
    };
    expect(
      periodRingSummary(
        ProviderId.codex,
        codexSnap(),
        WidgetPeriod.weekly,
        fixedNow,
      ),
      startsWith('Codex 주간 31% 사용'),
    );
    expect(moriStageFor(weekly.values), MoriStage.puffed);
    expect(
      periodRingSummary(
        ProviderId.antigravity,
        agySnap(),
        WidgetPeriod.fiveHour,
        fixedNow,
      ),
      'Gemini 5시간 한도 정보가 없어요',
    );
    // Without values the usual line (why there is none).
    expect(
      periodRingSummary(ProviderId.codex, null, WidgetPeriod.weekly, fixedNow),
      ringSummary(ProviderId.codex, null, fixedNow),
    );
    expect(periodLabel(WidgetPeriod.fiveHour), '5시간');
    expect(periodLabel(WidgetPeriod.weekly), '주간');
  });
}

class _Host extends StatefulWidget {
  const _Host({
    required this.period,
    required this.providers,
    required this.onPeriodTap,
    required this.onDragStart,
  });
  final WidgetPeriod period;
  final List<ProviderId> providers;
  final VoidCallback onPeriodTap;
  final VoidCallback onDragStart;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late WidgetPeriod period = widget.period;
  void set(WidgetPeriod p) => setState(() => period = p);

  @override
  Widget build(BuildContext context) => WidgetPage(
    providers: widget.providers,
    period: period,
    onPeriodTap: widget.onPeriodTap,
    onDragStart: widget.onDragStart,
  );
}
