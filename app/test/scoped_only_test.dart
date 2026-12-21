// A snapshot whose only windows are per-model (scoped) limits (review A3):
// every surface shows the fullest one instead of failing.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/app_menu.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/summary.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_lines.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';
import 'widget_page_test.dart' show pumpWidgetPage;

void main() {
  testWidgets('the card puts the fullest scoped limit on the ring', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: tokTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 280,
              height: 520,
              child: ProviderCard(snapshot: scopedOnlySnap(), now: fixedNow),
            ),
          ),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    expect(t.takeException(), isNull);
    expect(find.text('주간 · Fable'), findsWidgets);
    // Centre and legend.
    expect(find.text('40%'), findsNWidgets(2));
    expect(find.text('주간 · Opus'), findsOneWidget);
    expect(find.text('12%'), findsOneWidget);
    expect(find.text('리셋 2일'), findsOneWidget);
  });

  testWidgets('the widget ring shows the fullest scoped limit', (t) async {
    await pumpWidgetPage(t, {
      ProviderId.claude: scopedOnlySnap(),
    }, period: WidgetPeriod.weekly);
    expect(t.takeException(), isNull);
    expect(find.text('40%'), findsOneWidget);
    // Weekly limits only: nothing in the 5시간 view.
    await pumpWidgetPage(
      t,
      {ProviderId.claude: scopedOnlySnap()},
      providers: const [ProviderId.claude],
    );
    expect(find.text('40%'), findsNothing);
    expect(find.text('—'), findsOneWidget);
  });

  test('tray tooltip, tray menu line and Mori name the scoped limit', () {
    final s = scopedOnlySnap();
    expect(providerLine(s), 'Claude 주간 · Fable 40%');
    expect(
      trayTooltip({ProviderId.claude: s}, const [ProviderId.claude]),
      ['토큰모리', 'Claude 주간 · Fable 40%'].join('\n'),
    );
    expect(
      trayUsageLine(ProviderId.claude, s, fixedNow, const Settings()),
      'Claude 40% · 2일',
    );
    expect(
      ringSummary(ProviderId.claude, s, fixedNow),
      startsWith('Claude 주간 · Fable 40% 사용'),
    );
    expect(providerSummary(ProviderId.claude, s, fixedNow), contains('40%'));
  });

  test('a scoped window counts for the tooltip order', () {
    final text = trayTooltip(
      {ProviderId.claude: scopedOnlySnap(), ProviderId.antigravity: agySnap()},
      const [ProviderId.antigravity, ProviderId.claude],
    );
    expect(text.split('\n')[1], startsWith('Claude'));
  });
}
