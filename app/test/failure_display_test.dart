// Passing failures with recent values look normal; old values say why
// (review A1). No decision depends on message text.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/provider_meta.dart';
import 'package:tokmori/shared/summary.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_lines.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

/// Claude's last good values (3 minutes old), then a failed request.
ProviderSnapshot failed(
  FailureReason reason, {
  Duration grace = const Duration(minutes: 5),
}) => claudeSnap(status: SnapshotStatus.stale, message: 'x').copyWith(
  failure: reason,
  graceUntil: reason.transient
      ? fixedNow.subtract(const Duration(minutes: 3)).add(grace)
      : null,
);

Widget card(ProviderSnapshot s, {DateTime? now}) => MaterialApp(
  theme: tokTheme(Brightness.light),
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 280,
        height: 520,
        child: ProviderCard(
          snapshot: s,
          now: now ?? fixedNow,
          onRefresh: () {},
        ),
      ),
    ),
  ),
);

void main() {
  group('statusCopy', () {
    test('in grace: nothing to say, a quiet hint only', () {
      for (final r in FailureReason.values.where((r) => r.transient)) {
        final s = failed(r);
        expect(statusCopy(s, fixedNow), isNull, reason: r.name);
        expect(graceHint(s, fixedNow), isNotEmpty, reason: r.name);
      }
      expect(
        graceHint(failed(FailureReason.rateLimited), fixedNow),
        '잠시 후 자동으로 다시 시도해요',
      );
      expect(graceHint(claudeSnap(), fixedNow), isNull);
    });

    test('past the grace: old values with the reason', () {
      final later = fixedNow.add(const Duration(minutes: 3));
      final copy = statusCopy(failed(FailureReason.rateLimited), later)!;
      expect(copy.title, '이전 값 · 6분 전 갱신');
      expect(copy.detail, contains('잠시 후 자동으로 다시 시도해요'));
      expect(graceHint(failed(FailureReason.rateLimited), later), isNull);
    });

    test('each lasting reason says what to do', () {
      String detail(FailureReason r) => statusCopy(failed(r), fixedNow)!.detail;
      expect(detail(FailureReason.auth), contains('Claude Code를 한 번 실행해'));
      expect(detail(FailureReason.cliMissing), contains('Claude Code를 설치해'));
      expect(detail(FailureReason.cliTimeout), contains('Claude Code'));
      expect(detail(FailureReason.badResponse), contains('업데이트'));
      // An unknown failure keeps the plain "old values" line.
      expect(detail(FailureReason.unknown), isEmpty);
    });

    test('the text of the message no longer decides anything', () {
      // The old "실행해" match: a message alone gives no hint now.
      final s = claudeSnap(
        status: SnapshotStatus.stale,
        message: 'Claude Code를 한 번 실행해 주세요',
      );
      expect(statusCopy(s, fixedNow)!.detail, isNot(contains('실행해')));
    });

    test('without values: the reason itself', () {
      final s = staleFrom(
        ProviderId.claude,
        null,
        SnapshotStatus.stale,
        'x',
        fixedNow,
        failure: FailureReason.rateLimited,
      );
      final copy = statusCopy(s, fixedNow)!;
      expect(copy.title, '요청이 잠시 제한됐어요');
      expect(copy.detail, '잠시 후 자동으로 다시 시도해요');
    });
  });

  testWidgets('a card in grace keeps its colours and numbers', (t) async {
    await t.pumpWidget(card(failed(FailureReason.rateLimited)));
    await t.pump(const Duration(seconds: 1));
    expect(t.widget<UsageRing>(find.byType(UsageRing)).stale, isFalse);
    expect(find.text('42%'), findsNWidgets(2));
    expect(find.textContaining('이전 값'), findsNothing);
    expect(find.text('잠시 후 자동으로 다시 시도해요'), findsOneWidget);
    // Nothing to retry by hand: it is retried soon by itself.
    expect(find.byTooltip('다시 시도'), findsNothing);
  });

  testWidgets('past the grace the card is grey and says why', (t) async {
    await t.pumpWidget(
      card(
        failed(FailureReason.rateLimited),
        now: fixedNow.add(const Duration(minutes: 3)),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    expect(t.widget<UsageRing>(find.byType(UsageRing)).stale, isTrue);
    expect(find.text('이전 값 · 6분 전 갱신'), findsOneWidget);
    expect(find.byTooltip('다시 시도'), findsOneWidget);
  });

  test('tray and Mori lines treat grace values as current', () {
    final s = failed(FailureReason.network);
    expect(providerLine(s, now: fixedNow), 'Claude 5시간 42% · 주간 55%');
    expect(
      providerLine(s, now: fixedNow.add(const Duration(minutes: 3))),
      endsWith('(오래된 값)'),
    );
    expect(
      resetSummary(const [ProviderId.claude], {ProviderId.claude: s}, fixedNow),
      isNot(contains('이전 값')),
    );
  });

  test('review 0.3.5 #9: shortened tray lines keep the stale marker', () {
    final later = fixedNow.add(const Duration(minutes: 3));
    final s = failed(FailureReason.network);
    // Five providers' worth of long lines: the tooltip falls back to short
    // lines, which must still say the values are old.
    final snaps = {
      for (final id in [
        ProviderId.claude,
        ProviderId.codex,
        ProviderId.antigravity,
        ProviderId.opencodeGo,
      ])
        id: s.copyWith(provider: id),
    };
    final tip = trayTooltip(snaps, snaps.keys.toList(), now: later);
    for (final line in tip.split('\n').skip(1)) {
      if (line.startsWith('외 ')) continue;
      expect(line, endsWith('(오래된 값)'), reason: line);
    }
    expect(tip.length, lessThanOrEqualTo(trayTooltipMax));
  });

  test('review 0.3.5 #9: the tooltip knows when grace runs out', () {
    final s = failed(FailureReason.network);
    final snaps = {ProviderId.claude: s};
    expect(
      nextTooltipChange(snaps, fixedNow),
      s.graceUntil!.difference(fixedNow),
    );
    expect(nextTooltipChange(snaps, s.graceUntil!), isNull);
    expect(
      nextTooltipChange({ProviderId.claude: claudeSnap()}, fixedNow),
      isNull,
    );
  });
}
