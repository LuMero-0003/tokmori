import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/dashboard_page.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

Future<void> pumpAt(
  WidgetTester t,
  Size size,
  Brightness brightness,
  Widget page,
  Map<ProviderId, ProviderSnapshot> snaps,
) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final poller = UsagePoller(
    collectors: [for (final s in snaps.values) FakeCollector(s)],
    initial: snaps,
  );
  addTearDown(poller.dispose);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        pollerProvider.overrideWithValue(poller),
        snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
        clockProvider.overrideWithValue(() => fixedNow),
      ],
      child: MaterialApp(theme: tokTheme(brightness), home: page),
    ),
  );
  await t.pump();
}

void main() {
  final cases = {
    'all ok': allSnaps(),
    'mixed states': {
      ProviderId.claude: claudeSnap(
        status: SnapshotStatus.stale,
        message: 'Claude 사용량을 가져오지 못했어요',
      ),
      ProviderId.codex: ProviderSnapshot(
        provider: ProviderId.codex,
        windows: const [],
        fetchedAt: fixedNow,
        status: SnapshotStatus.notInstalled,
        message: 'Codex CLI를 설치하고 로그인해 주세요',
      ),
      ProviderId.antigravity: agySnap(week: 100),
    },
    'empty': <ProviderId, ProviderSnapshot>{},
  };

  for (final b in Brightness.values) {
    for (final e in cases.entries) {
      testWidgets('dashboard 900x560 ${b.name} ${e.key}', (t) async {
        await pumpAt(
          t,
          const Size(900, 560),
          b,
          const DashboardPage(),
          e.value,
        );
        expect(t.takeException(), isNull);
        expect(find.text('토큰모리'), findsOneWidget);
      });
      testWidgets('dashboard 640x420 ${b.name} ${e.key}', (t) async {
        await pumpAt(
          t,
          const Size(640, 420),
          b,
          const DashboardPage(),
          e.value,
        );
        expect(t.takeException(), isNull);
      });
    }
  }

  test('updatedAgoText', () {
    expect(updatedAgoText(fixedNow, fixedNow), '방금 갱신');
    expect(
      updatedAgoText(fixedNow.subtract(const Duration(minutes: 3)), fixedNow),
      '3분 전 갱신',
    );
    expect(
      updatedAgoText(fixedNow.subtract(const Duration(hours: 2)), fixedNow),
      '2시간 전 갱신',
    );
  });

  testWidgets('dashboard shows minutes since last update', (t) async {
    await pumpAt(
      t,
      const Size(900, 560),
      Brightness.light,
      const DashboardPage(),
      allSnaps(),
    );
    expect(find.text('3분 전 갱신'), findsOneWidget);
  });
}
