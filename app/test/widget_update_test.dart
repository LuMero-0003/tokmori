import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/update_controller.dart';
import 'package:tokmori/desktop/widget_page.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/shared/usage_lines.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

void main() {
  Future<void> pump(WidgetTester t, Widget page) async {
    t.view.physicalSize = const Size(320, 120);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(prefs, const Settings());
    final snaps = allSnaps();
    final poller = UsagePoller(
      collectors: [for (final s in snaps.values) FakeCollector(s)],
      initial: snaps,
    );
    addTearDown(poller.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          pollerProvider.overrideWithValue(poller),
          snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
          clockProvider.overrideWithValue(() => fixedNow),
        ],
        child: MaterialApp(theme: tokTheme(Brightness.light), home: page),
      ),
    );
    await t.pump(const Duration(seconds: 2));
  }

  test('copy', () {
    expect(updateMenuLabel('0.3.1'), '업데이트 설치 (0.3.1)');
    expect(updateMoriLine('0.3.1'), '새 버전 0.3.1을 설치할 수 있어요 · 우클릭 메뉴에서 설치');
  });

  testWidgets('no dot without an offered update', (t) async {
    await pump(t, const WidgetPage(mori: SizedBox.expand()));
    expect(find.byKey(const ValueKey('widget-update')), findsNothing);
  });

  testWidgets('a dot for a ready update; a click lets Mori speak', (t) async {
    var taps = 0;
    await pump(
      t,
      WidgetPage(
        mori: const SizedBox.expand(),
        updateVersion: '0.3.1',
        onUpdateTap: () => taps++,
      ),
    );
    final dot = find.byKey(const ValueKey('widget-update'));
    expect(dot, findsOneWidget);
    // Inside the card, clear of the clock and the rings.
    final r = t.getRect(dot);
    final clock = t.getRect(find.byKey(const ValueKey('widget-reset')));
    expect(r.overlaps(clock), isFalse);
    expect(r.right, lessThanOrEqualTo(320 - 4));
    expect(r.top, greaterThanOrEqualTo(4));
    await t.tap(dot);
    expect(taps, 1);
    expect(t.takeException(), isNull);
  });

  test('the reset list leaves DeepSeek out', () {
    final text = resetSummary(
      [ProviderId.codex, ProviderId.deepseek],
      {ProviderId.codex: codexSnap(), ProviderId.deepseek: dsSnap()},
      fixedNow,
    );
    expect(text, isNot(contains('DeepSeek')));
    expect(text, contains('Codex'));
  });
}
