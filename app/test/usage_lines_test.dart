import 'package:flutter_test/flutter_test.dart';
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

  group('ringHoverInfo (widget ring hover)', () {
    test('title with the plan and every window', () {
      final (title, lines) = ringHoverInfo(
        ProviderId.claude,
        claudeSnap(),
        fixedNow,
      );
      expect(title, 'Claude · Pro');
      expect(lines, [
        '5시간 42% 사용 · 2시간 10분 뒤 리셋',
        '주간 55% 사용 · 3일 8시간 뒤 리셋',
        '주간 · Fable 5% 사용',
      ]);
    });

    test('no plan label for Antigravity; at most three lines', () {
      final (title, lines) = ringHoverInfo(
        ProviderId.antigravity,
        agySnap(),
        fixedNow,
      );
      expect(title, 'Antigravity');
      expect(lines.length, lessThanOrEqualTo(3));
      final (_, stale) = ringHoverInfo(
        ProviderId.claude,
        claudeSnap(status: SnapshotStatus.stale),
        fixedNow,
      );
      expect(stale.length, 3);
      expect(stale.last, startsWith('이전 값'));
    });
  });

  group('resetHoverLines (widget reset hover)', () {
    test('one line per shown provider with reset times', () {
      final lines = resetHoverLines(
        [ProviderId.claude, ProviderId.codex],
        {ProviderId.claude: claudeSnap(), ProviderId.codex: codexSnap()},
        fixedNow,
      );
      final c5 = fixedNow.add(const Duration(hours: 2, minutes: 10));
      final x5 = fixedNow.add(const Duration(minutes: 35));
      expect(lines, [
        'Claude 5시간 2시간 10분 뒤 (${hm(c5)}) · 주간 3일 8시간 뒤',
        'Codex 5시간 35분 뒤 (${hm(x5)}) · 주간 5일 2시간 뒤',
      ]);
    });

    test('a provider without data or resets', () {
      final lines = resetHoverLines(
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
      expect(lines, ['Antigravity 설치가 필요해요', 'Codex 불러오는 중']);
    });
  });

  test('clockText adds the date when not today', () {
    final later = fixedNow.add(const Duration(days: 3));
    final l = later.toLocal();
    expect(clockText(later, fixedNow), '${l.month}/${l.day} ${hm(later)}');
  });
}
