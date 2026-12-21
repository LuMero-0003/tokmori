import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/choice_bar.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

void main() {
  Future<SharedPreferences> pumpSettings(
    WidgetTester t,
    Size size, {
    Settings initial = const Settings(),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(prefs, initial);
    final snaps = allSnaps();
    final collectors = <UsageCollector>[
      for (final s in snaps.values) FakeCollector(s),
    ];
    final poller = UsagePoller(collectors: collectors, initial: snaps);
    addTearDown(poller.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          pollerProvider.overrideWithValue(poller),
          collectorsProvider.overrideWithValue(collectors),
          snapshotsProvider.overrideWith((ref) => Stream.value(snaps)),
          clockProvider.overrideWithValue(() => fixedNow),
          deepSeekHintProvider.overrideWith((ref) async => DeepSeekHint.none),
        ],
        child: MaterialApp(
          theme: tokTheme(Brightness.light),
          home: const SettingsPage(),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    return prefs;
  }

  const labels = ['갱신 주기', '표시 방식', '테마', '고정 방식', '업데이트'];

  for (final width in [640.0, 900.0]) {
    testWidgets('settings at $width px: the five choice rows are one size, '
        'right-aligned, beside their labels, as tall as a switch row', (
      t,
    ) async {
      await pumpSettings(t, Size(width, 3000));
      final bars = find.byWidgetPredicate((w) => w is ChoiceBar);
      expect(bars, findsNWidgets(5));
      expect(find.byType(SegmentedButton<int>), findsNothing);
      final rects = [
        for (final e in bars.evaluate()) t.getRect(find.byWidget(e.widget)),
      ];
      for (final r in rects) {
        expect(r.size, const Size(ChoiceBar.width, ChoiceBar.height));
        expect(r.right, rects.first.right, reason: 'edges line up');
      }
      for (var i = 0; i < labels.length; i++) {
        final label = t.getRect(find.text(labels[i]));
        expect(label.right, lessThan(rects[i].left), reason: labels[i]);
        expect(
          label.center.dy,
          closeTo(rects[i].center.dy, 1),
          reason: '${labels[i]} on the same line',
        );
      }
      // Same row height as a switch row (44).
      final row = t.getRect(
        find
            .ancestor(of: bars.first, matching: find.byType(ConstrainedBox))
            .first,
      );
      expect(row.height, 44);
    });
  }

  testWidgets('choosing in a bar saves the setting', (t) async {
    final prefs = await pumpSettings(t, const Size(900, 3000));
    await t.tap(find.text('15분'));
    await t.pumpAndSettle();
    expect(readSettings(prefs).pollMinutes, 15);
    await t.tap(find.text('다크'));
    await t.pumpAndSettle();
    expect(readSettings(prefs).themeMode, ThemeMode.dark);
    await t.tap(find.text('항상 위'));
    await t.pumpAndSettle();
    expect(readSettings(prefs).widgetPin, WidgetPin.alwaysOnTop);
  });

  testWidgets('가장자리에 붙이기 is on by default and saves when turned off', (
    t,
  ) async {
    final prefs = await pumpSettings(t, const Size(900, 3000));
    expect(readSettings(prefs).snapEdges, isTrue);
    final row = find.ancestor(
      of: find.text('가장자리에 붙이기'),
      matching: find.byType(Row),
    );
    final toggle = find.descendant(
      of: row.first,
      matching: find.byType(Switch),
    );
    expect(t.widget<Switch>(toggle).value, isTrue);
    await t.tap(toggle);
    await t.pumpAndSettle();
    expect(readSettings(prefs).snapEdges, isFalse);
  });

  testWidgets('창 위치 초기화 forgets the places on every display layout', (t) async {
    final prefs = await pumpSettings(
      t,
      const Size(900, 3000),
      initial: const Settings(
        layoutBounds: {
          'one': {
            'widget': [0, 10, 20, 312, 112, 96],
          },
        },
      ),
    );
    final reset = find.widgetWithText(OutlinedButton, '창 위치 초기화');
    expect(t.widget<OutlinedButton>(reset).onPressed, isNotNull);
    await t.tap(reset);
    await t.pumpAndSettle();
    expect(readSettings(prefs).layoutBounds, isEmpty);
    expect(readSettings(prefs).bounds, isEmpty);
  });
}
