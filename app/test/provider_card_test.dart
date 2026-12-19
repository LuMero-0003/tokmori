import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Widget host(Widget child, {bool reduced = false}) => MaterialApp(
  theme: tokTheme(Brightness.light),
  home: Builder(
    builder: (context) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
      child: Scaffold(
        body: Center(child: SizedBox(width: 280, height: 520, child: child)),
      ),
    ),
  ),
);

Future<void> settle(WidgetTester t) => t.pump(const Duration(seconds: 1));

RenderObject ringPaint(WidgetTester t) => t.renderObject(
  find.descendant(
    of: find.byType(UsageRing),
    matching: find.byType(CustomPaint),
  ),
);

void main() {
  testWidgets('claude card shows name, rings, legend and extras', (t) async {
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow)),
    );
    await settle(t);
    expect(find.textContaining('Claude'), findsOneWidget);
    expect(find.textContaining('Pro'), findsOneWidget);
    // Centre and legend show the same number.
    expect(find.text('42%'), findsNWidgets(2));
    expect(find.text('55%'), findsOneWidget);
    expect(find.text('리셋 2시간 10분'), findsOneWidget);
    expect(find.text('주간 · Fable'), findsOneWidget);
    expect(find.text('5%'), findsOneWidget);
  });

  testWidgets('hovering a reset time shows when it is (local time)', (t) async {
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow)),
    );
    await settle(t);
    final at = fixedNow.add(const Duration(hours: 2, minutes: 10));
    final label = resetClockLabel(at, fixedNow);
    expect(find.text(label), findsNothing);

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.text('리셋 2시간 10분')));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text(label), findsOneWidget);
    // Drawn like the app's menus: the card colour, not an inverted box.
    final box = t.widget<Container>(
      find
          .ancestor(of: find.text(label), matching: find.byType(Container))
          .first,
    );
    final deco = box.decoration! as BoxDecoration;
    expect(deco.color, TokPalette.light.card);
    expect(deco.boxShadow, isNotEmpty);

    // A passed reset says so and has no time to show.
    await mouse.moveTo(Offset.zero);
    await t.pump(const Duration(seconds: 1));
    final passed = claudeSnap().copyWith(
      windows: [win('5h', '5시간', 42, resetIn: const Duration(minutes: -1))],
    );
    await t.pumpWidget(host(ProviderCard(snapshot: passed, now: fixedNow)));
    await settle(t);
    expect(find.text('갱신 대기'), findsOneWidget);
    await mouse.moveTo(t.getCenter(find.text('갱신 대기')));
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('오늘'), findsNothing);
    expect(find.textContaining('리셋'), findsNothing);
  });

  testWidgets('showRemaining shows 58% in the centre and legend', (t) async {
    await t.pumpWidget(
      host(
        ProviderCard(
          snapshot: claudeSnap(),
          showRemaining: true,
          now: fixedNow,
        ),
      ),
    );
    await settle(t);
    expect(find.text('58%'), findsNWidgets(2));
    expect(find.text('5시간 남음'), findsNWidgets(2));
  });

  testWidgets('loading: dashed ring, dash and no 0 %', (t) async {
    await t.pumpWidget(
      host(const ProviderCard(provider: ProviderId.codex, now: null)),
    );
    await settle(t);
    expect(find.text('—'), findsOneWidget);
    expect(find.text('불러오는 중…'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    // 12 dashes, no track circle.
    expect(ringPaint(t), paintsExactlyCountTimes(#drawArc, 12));
    expect(ringPaint(t), paintsExactlyCountTimes(#drawCircle, 0));
  });

  testWidgets('first values fill from the loading card, never via 0 %', (
    t,
  ) async {
    await t.pumpWidget(
      host(const ProviderCard(provider: ProviderId.claude, now: null)),
    );
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow)),
    );
    final seen = <String>{};
    for (var ms = 0; ms <= 600; ms += 16) {
      await t.pump(const Duration(milliseconds: 16));
      final centre = t
          .widgetList<Text>(
            find.descendant(
              of: find.byType(UsageRing),
              matching: find.byType(Text),
            ),
          )
          .first
          .data!;
      seen.add(centre);
    }
    expect(seen, isNot(contains('0%')));
    expect(seen.first, '—');
    expect(seen.last, '42%');
    // It counted up through values in between.
    expect(seen.length, greaterThan(3));
  });

  testWidgets('a new value tweens from the drawn one; reduced motion snaps', (
    t,
  ) async {
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow)),
    );
    await settle(t);
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(fiveHour: 90), now: fixedNow)),
    );
    await t.pump(const Duration(milliseconds: 100));
    final mid = int.parse(
      t
          .widgetList<Text>(find.textContaining('%'))
          .first
          .data!
          .replaceAll('%', ''),
    );
    expect(mid, inExclusiveRange(42, 90));
    await settle(t);
    expect(find.text('90%'), findsNWidgets(2));

    // Reduced motion: the final value in the first frame.
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow), reduced: true),
    );
    expect(find.text('42%'), findsNWidgets(2));
  });

  testWidgets('remaining mode keeps the colour of the used share', (t) async {
    await t.pumpWidget(
      host(
        ProviderCard(
          snapshot: codexSnap(fiveHour: 87),
          showRemaining: true,
          now: fixedNow,
        ),
      ),
    );
    await settle(t);
    expect(find.text('13%'), findsNWidgets(2));
    expect(
      ringPaint(t),
      paints
        ..circle()
        ..arc(color: TokColors.red),
    );
  });

  testWidgets('needsLogin without windows shows the fix and no 0%', (t) async {
    final snap = ProviderSnapshot(
      provider: ProviderId.claude,
      windows: const [],
      fetchedAt: fixedNow,
      status: SnapshotStatus.needsLogin,
      message: 'Claude Code에 로그인해 주세요',
    );
    await t.pumpWidget(host(ProviderCard(snapshot: snap, now: fixedNow)));
    await settle(t);
    expect(find.text('로그인이 필요해요'), findsOneWidget);
    expect(find.text('Claude Code를 실행해 주세요'), findsOneWidget);
    expect(find.byIcon(Icons.login_rounded), findsOneWidget);
    expect(find.textContaining('0%'), findsNothing);
  });

  testWidgets('stale snapshot paints the ring grey and keeps its values', (
    t,
  ) async {
    final snap = claudeSnap(
      status: SnapshotStatus.stale,
      message: 'Claude 사용량을 가져오지 못했어요',
    );
    await t.pumpWidget(host(ProviderCard(snapshot: snap, now: fixedNow)));
    // A cache is drawn at once, without a fill.
    expect(find.text('42%'), findsNWidgets(2));
    final ring = t.widget<UsageRing>(find.byType(UsageRing));
    expect(ring.stale, isTrue);
    expect(
      ringPaint(t),
      paints
        ..circle()
        ..arc(color: TokColors.stale)
        ..circle()
        ..arc(color: TokColors.stale),
    );
    expect(find.text('이전 값 · 3분 전 갱신'), findsOneWidget);
    expect(find.byIcon(Icons.history_rounded), findsOneWidget);
  });

  testWidgets('a fresh snapshot paints by usage, not grey', (t) async {
    await t.pumpWidget(
      host(ProviderCard(snapshot: claudeSnap(), now: fixedNow)),
    );
    await settle(t);
    expect(
      ringPaint(t),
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
    await settle(t);
    final ring = t.widget<UsageRing>(find.byType(UsageRing));
    expect(ring.selection.outer?.id, 'weekly');
    expect(ring.selection.inner, isNull);
    expect(find.byKey(const ValueKey('legend-inner')), findsNothing);
    expect(find.byKey(const ValueKey('legend-outer')), findsOneWidget);
    expect(find.text('20%'), findsNWidgets(2));
    expect(find.text('주간 한도만 제공'), findsOneWidget);
  });

  test('status copy is fixed Korean text per state', () {
    ProviderSnapshot s(
      SnapshotStatus st,
      ProviderId id, {
      bool cached = false,
    }) => ProviderSnapshot(
      provider: id,
      windows: cached ? claudeSnap().windows : const [],
      fetchedAt: fixedNow.subtract(const Duration(minutes: 8)),
      status: st,
      message: 'raw: something internal',
    );
    expect(
      statusCopy(
        s(SnapshotStatus.notInstalled, ProviderId.codex),
        fixedNow,
      ).toString(),
      '설치가 필요해요 · Codex CLI를 설치해 주세요',
    );
    expect(
      statusCopy(
        s(SnapshotStatus.needsLogin, ProviderId.antigravity),
        fixedNow,
      ).toString(),
      '로그인이 필요해요 · Antigravity CLI(agy)에 로그인해 주세요',
    );
    expect(
      statusCopy(
        s(SnapshotStatus.error, ProviderId.claude),
        fixedNow,
      ).toString(),
      '사용량을 못 읽었어요 · 새로고침해 주세요',
    );
    expect(
      statusCopy(s(SnapshotStatus.ok, ProviderId.claude), fixedNow).toString(),
      '사용량을 못 읽었어요 · 새로고침해 주세요',
    );
    expect(
      statusCopy(
        s(SnapshotStatus.stale, ProviderId.claude, cached: true),
        fixedNow,
      ).toString(),
      '이전 값 · 8분 전 갱신',
    );
    expect(
      statusCopy(
        s(SnapshotStatus.stale, ProviderId.claude),
        fixedNow,
      ).toString(),
      '갱신하지 못했어요',
    );
    // Raw collector text never reaches the UI.
    for (final st in SnapshotStatus.values) {
      final c = statusCopy(s(st, ProviderId.claude), fixedNow);
      expect(c?.toString() ?? '', isNot(contains('raw')));
    }
  });

  test('ring size follows the card (spec §7 P1)', () {
    expect(cardRingSize(cardWidth: 280, minHeight: 355, extras: 1), 178);
    expect(cardRingSize(cardWidth: 280, minHeight: 600), 180);
    expect(cardRingSize(cardWidth: 150, minHeight: 600), 118);
    expect(cardRingSize(cardWidth: 280, minHeight: 100), 140);
  });

  testWidgets('hovering the name shows the full service name', (t) async {
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final (snap, full) in [
      (claudeSnap(), 'Claude Code'),
      (codexSnap(), 'ChatGPT Codex'),
      (agySnap(), 'Gemini Antigravity'),
    ]) {
      await t.pumpWidget(host(ProviderCard(snapshot: snap, now: fixedNow)));
      await settle(t);
      await mouse.moveTo(
        t.getCenter(find.textContaining(providerName(snap.provider))),
      );
      await t.pump(const Duration(milliseconds: 600));
      await t.pump(const Duration(milliseconds: 200));
      expect(find.text(full), findsOneWidget, reason: full);
      await mouse.moveTo(Offset.zero);
      await t.pump(const Duration(seconds: 1));
    }
  });
}
