import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/desktop/notifier.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/shared/mori.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/usage_lines.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

String hm(DateTime t) {
  final l = t.toLocal();
  return '${l.hour.toString().padLeft(2, '0')}:'
      '${l.minute.toString().padLeft(2, '0')}';
}

void main() {
  group('providerSummary (card click)', () {
    test("the clicked provider's highest window", () {
      expect(
        providerSummary(ProviderId.claude, claudeSnap(), fixedNow),
        'Claude 주간 55% 사용 · 3일 8시간 뒤 리셋',
      );
      expect(
        providerSummary(ProviderId.codex, codexSnap(), fixedNow),
        'Codex 5시간 87% 사용 · 35분 뒤 리셋',
      );
      expect(
        providerSummary(
          ProviderId.codex,
          codexSnap(),
          fixedNow,
          showRemaining: true,
        ),
        'Codex 5시간 13% 남음 · 35분 뒤 리셋',
      );
    });

    test('loading and failures say so', () {
      expect(
        providerSummary(ProviderId.antigravity, null, fixedNow),
        'Antigravity 사용량을 읽는 중이에요',
      );
      final login = ProviderSnapshot(
        provider: ProviderId.codex,
        windows: const [],
        fetchedAt: fixedNow,
        status: SnapshotStatus.needsLogin,
      );
      expect(
        providerSummary(ProviderId.codex, login, fixedNow),
        'Codex · 로그인이 필요해요',
      );
    });
  });

  group('ringSummary (widget ring click)', () {
    test('the window the ring shows, not the most used one', () {
      // Claude's ring is the 5-hour window (42 %); the week is at 55 %.
      expect(
        ringSummary(ProviderId.claude, claudeSnap(), fixedNow),
        'Claude 5시간 42% 사용 · 2시간 10분 뒤 리셋',
      );
      expect(
        ringSummary(ProviderId.codex, codexSnap(), fixedNow),
        'Codex 5시간 87% 사용 · 35분 뒤 리셋',
      );
    });

    test('no window or a failure: as on the dashboard', () {
      expect(
        ringSummary(ProviderId.antigravity, null, fixedNow),
        'Antigravity 사용량을 읽는 중이에요',
      );
      final login = claudeSnap(status: SnapshotStatus.needsLogin);
      expect(
        ringSummary(ProviderId.claude, login, fixedNow),
        providerSummary(ProviderId.claude, login, fixedNow),
      );
    });
  });

  group('resetSummary (widget clock click)', () {
    test('old windows of a failed provider are not shown as current', () {
      for (final status in [
        SnapshotStatus.needsLogin,
        SnapshotStatus.notInstalled,
        SnapshotStatus.error,
      ]) {
        final text = resetSummary(
          [ProviderId.claude],
          {ProviderId.claude: claudeSnap(status: status)},
          fixedNow,
        );
        expect(text, isNot(contains('뒤')), reason: '$status');
        expect(text, startsWith('Claude '), reason: '$status');
      }
      // Stale data still shows, marked as an earlier value.
      final stale = resetSummary(
        [ProviderId.claude],
        {ProviderId.claude: claudeSnap(status: SnapshotStatus.stale)},
        fixedNow,
      );
      expect(stale, contains('뒤'));
      expect(stale, endsWith('(이전 값)'));
    });

    test('one line per shown provider, soonest reset', () {
      final text = resetSummary(
        [ProviderId.claude, ProviderId.codex],
        {ProviderId.claude: claudeSnap(), ProviderId.codex: codexSnap()},
        fixedNow,
      );
      final c = fixedNow.add(const Duration(hours: 2, minutes: 10));
      final x = fixedNow.add(const Duration(minutes: 35));
      String line(String name, String left, DateTime at) {
        final sameDay = at.toLocal().day == fixedNow.toLocal().day;
        return sameDay ? '$name $left 뒤 · ${hm(at)}' : '$name $left 뒤';
      }

      expect(
        text,
        '${line('Claude', '2시간 10분', c)}\n${line('Codex', '35분', x)}',
      );
    });

    test('a provider without data or resets', () {
      final text = resetSummary(
        [ProviderId.antigravity, ProviderId.codex],
        {
          ProviderId.antigravity: ProviderSnapshot(
            provider: ProviderId.antigravity,
            windows: const [],
            fetchedAt: fixedNow,
            status: SnapshotStatus.notInstalled,
          ),
        },
        fixedNow,
      );
      expect(text, 'Antigravity 설치가 필요해요\nCodex 불러오는 중');
      expect(resetSummary(const [], const {}, fixedNow), '켜진 서비스가 없어요');
    });
  });

  test('clockText adds the date when not today', () {
    final later = fixedNow.add(const Duration(days: 3));
    final l = later.toLocal();
    expect(clockText(later, fixedNow), '${l.month}/${l.day} ${hm(later)}');
  });

  test('a reset time that has passed reads 갱신 대기 everywhere', () {
    final w = win('5h', '5시간', 90, resetIn: const Duration(minutes: -5));
    final snap = ProviderSnapshot(
      provider: ProviderId.codex,
      windows: [w],
      fetchedAt: fixedNow.subtract(const Duration(minutes: 1)),
      status: SnapshotStatus.ok,
    );
    final snaps = {ProviderId.codex: snap};
    // Card (fresh or cached alike), widget, Mori, the reset summary.
    expect(resetText(w, fixedNow), '갱신 대기');
    expect(widgetCountdown([snap], fixedNow), '갱신 대기');
    expect(windowLine(w, fixedNow), '5시간 90% 사용 · 갱신 대기');
    expect(moriSummary(snaps, fixedNow), endsWith('· 갱신 대기'));
    expect(
      resetSummary(const [ProviderId.codex], snaps, fixedNow),
      'Codex 갱신 대기',
    );
    AlertEvent alert(UsageWindow w) => AlertEvent(
      provider: ProviderId.codex,
      window: w,
      kind: AlertKind.threshold,
      threshold: 80,
    );
    // A notification does not promise a reset that is already past.
    expect(alertBody(alert(w), fixedNow), '리셋 시각이 지나 갱신을 기다리고 있어요');
    // Under a minute ahead is still "about to reset".
    final soon = win('5h', '5시간', 90, resetIn: const Duration(seconds: 30));
    expect(resetText(soon, fixedNow), '곧 갱신');
    expect(windowLine(soon, fixedNow), '5시간 90% 사용 · 곧 리셋');
    expect(alertBody(alert(soon), fixedNow), '곧 리셋돼요');
  });
}
