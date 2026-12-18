import 'package:flutter_test/flutter_test.dart';
import 'package:tokmori/shared/summary.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

void main() {
  test('tray tooltip has one line per visible provider', () {
    final text = trayTooltip(allSnaps(), const [
      ProviderId.claude,
      ProviderId.antigravity,
    ]);
    expect(text.split('\n'), [
      '토큰모리',
      'Claude 5시간 42% · 주간 55%',
      'Antigravity 주간 20%',
    ]);
  });

  test('provider line without windows shows the status', () {
    final s = ProviderSnapshot(
      provider: ProviderId.codex,
      windows: const [],
      fetchedAt: fixedNow,
      status: SnapshotStatus.needsLogin,
      message: 'Codex를 한 번 실행해 주세요',
    );
    expect(providerLine(s), 'Codex: 로그인이 필요해요 · Codex에 로그인해 주세요');
  });
}
