// Settings "진단" (review A8).
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/diagnostics_section.dart';
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/opencode_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/diagnostics.dart';
import 'package:tokmori/shared/fold_section.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

class _Scripted implements UsageCollector {
  _Scripted(this.id, this.answers);
  @override
  final ProviderId id;
  final List<ProviderSnapshot Function(ProviderSnapshot?)> answers;
  var _n = 0;
  @override
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous}) async =>
      answers[_n++ % answers.length](previous);
}

ProviderSnapshot limited(ProviderSnapshot? prev) => staleFrom(
  ProviderId.claude,
  prev,
  SnapshotStatus.stale,
  'Claude 사용량을 가져오지 못했어요',
  fixedNow,
  failure: FailureReason.rateLimited,
  httpStatus: 429,
);

void main() {
  test('lines per provider: source, times, failure and the next try', () {
    final d = ProviderDiagnostics(
      lastAttemptAt: DateTime.utc(2026, 12, 20, 5, 5, 9),
      lastDuration: const Duration(milliseconds: 820),
      lastSuccessAt: DateTime.utc(2026, 12, 20, 5),
      failures: 2,
      failure: FailureReason.rateLimited,
      httpStatus: 429,
      nextAttemptIn: const Duration(seconds: 30),
      coolingDown: true,
    );
    final now = DateTime.utc(2026, 12, 20, 5, 5, 10);
    final lines = diagnosticsLines(ProviderId.claude, d, now);
    expect(lines[0], '출처: Claude Code 로그인 · 사용량 API');
    expect(lines[1], '마지막 성공: ${clockSeconds(d.lastSuccessAt!)}');
    expect(lines[2], '마지막 시도: ${clockSeconds(d.lastAttemptAt!)} (0.8초)');
    expect(lines[3], '실패: 요청이 잠시 제한됐어요 (HTTP 429) · 연속 2회');
    expect(
      lines[4],
      '다음 시도: ${clockSeconds(now.add(const Duration(seconds: 30)))} '
      '(요청 제한 대기 중)',
    );
  });

  test('the copied text holds only fixed wording, times and codes', () async {
    final poller = UsagePoller(
      collectors: [
        _Scripted(ProviderId.claude, [(_) => claudeSnap(), limited]),
      ],
      clock: () => fixedNow,
    );
    addTearDown(poller.dispose);
    await poller.refreshNow();
    await poller.refreshNow();
    final text = diagnosticsText(
      version: 'tokenmori/0.3.5',
      providers: const [ProviderId.claude],
      diagnostics: poller.diagnostics,
      events: poller.events,
      now: fixedNow,
    );
    expect(text, contains('[Claude]'));
    expect(text, contains('HTTP 429'));
    expect(text, contains('최근 기록 (2)'));
    expect(text, contains('성공'));
    // The collector's message, paths and similar never appear.
    expect(text, isNot(contains('가져오지 못했어요')));
    expect(text, isNot(contains(r':\')));
    expect(text, isNot(contains('Users')));
  });

  testWidgets('settings end with 진단; copying puts the text on the '
      'clipboard', (t) async {
    t.view.physicalSize = const Size(760, 4000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(
      prefs,
      const Settings().copyWith(enabled: {ProviderId.claude}),
    );
    final collectors = <UsageCollector>[
      _Scripted(ProviderId.claude, [(_) => claudeSnap(), limited]),
      for (final s in allSnaps().values)
        if (s.provider != ProviderId.claude) FakeCollector(s),
    ];
    final poller = UsagePoller(collectors: collectors, clock: () => fixedNow);
    for (final id in ProviderId.values) {
      poller.setEnabled(id, id == ProviderId.claude);
    }
    addTearDown(poller.dispose);
    await t.runAsync(() async {
      await poller.refreshNow();
      await poller.refreshNow();
    });
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          pollerProvider.overrideWithValue(poller),
          collectorsProvider.overrideWithValue(collectors),
          snapshotsProvider.overrideWith((ref) => Stream.value(poller.current)),
          clockProvider.overrideWithValue(() => fixedNow),
          userAgentProvider.overrideWithValue('tokenmori/0.3.5'),
          deepSeekHintProvider.overrideWith((ref) async => DeepSeekHint.none),
        ],
        child: MaterialApp(
          theme: tokTheme(Brightness.light),
          home: const SettingsPage(),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    expect(find.text('진단'), findsOneWidget);
    // Folded by default: nothing of it is built.
    expect(find.text('출처: Claude Code 로그인 · 사용량 API'), findsNothing);
    expect(find.text('진단 정보 복사'), findsNothing);
    await t.tap(find.text('진단'));
    await t.pumpAndSettle();
    expect(find.text('출처: Claude Code 로그인 · 사용량 API'), findsOneWidget);
    expect(find.textContaining('실패: 요청이 잠시 제한됐어요'), findsOneWidget);
    await t.tap(find.text('진단 정보 복사'));
    await t.pump();
    expect(copied, startsWith('토큰모리 진단 · tokenmori/0.3.5'));
    expect(copied, contains('HTTP 429'));
    expect(find.text('복사했어요'), findsOneWidget);
    await t.pump(const Duration(seconds: 3));
    expect(find.text('진단 정보 복사'), findsOneWidget);
  });

  testWidgets('review 0.3.5 #11: times come from the real clock, not the '
      'last 30 s tick', (t) async {
    t.view.physicalSize = const Size(760, 1200);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(
      prefs,
      const Settings().copyWith(
        enabled: {ProviderId.claude},
        diagnosticsExpanded: true,
      ),
    );
    var clock = fixedNow;
    final collectors = <UsageCollector>[
      _Scripted(ProviderId.claude, [(_) => claudeSnap(), limited]),
    ];
    final poller = UsagePoller(collectors: collectors, clock: () => clock);
    for (final id in ProviderId.values) {
      poller.setEnabled(id, id == ProviderId.claude);
    }
    addTearDown(poller.dispose);
    await t.runAsync(() async {
      await poller.refreshNow();
      await poller.refreshNow();
    });
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          pollerProvider.overrideWithValue(poller),
          collectorsProvider.overrideWithValue(collectors),
          snapshotsProvider.overrideWith((ref) => Stream.value(poller.current)),
          clockProvider.overrideWithValue(() => clock),
          appVisibleProvider.overrideWith(_Hidden.new),
          userAgentProvider.overrideWithValue('tokenmori/0.3.5'),
        ],
        child: MaterialApp(
          theme: tokTheme(Brightness.light),
          home: const Scaffold(
            body: SingleChildScrollView(child: DiagnosticsSection()),
          ),
        ),
      ),
    );
    await t.pump();
    // 25 s later, no clock tick in between (the window is hidden).
    clock = fixedNow.add(const Duration(seconds: 25));
    await t.tap(find.text('진단 정보 복사'));
    await t.pump();
    expect(
      copied,
      startsWith(
        '토큰모리 진단 · tokenmori/0.3.5 · '
        '${clockSeconds(clock)}',
      ),
    );
    await t.pump(const Duration(seconds: 3));
  });

  group('folding', () {
    Future<SharedPreferences> pumpPage(
      WidgetTester t, {
      bool expanded = false,
      bool reduce = false,
    }) async {
      t.view.physicalSize = const Size(760, 4000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await writeSettings(
        prefs,
        const Settings().copyWith(
          enabled: {ProviderId.claude},
          diagnosticsExpanded: expanded,
        ),
      );
      final collectors = <UsageCollector>[
        _Scripted(ProviderId.claude, [(_) => claudeSnap()]),
      ];
      final poller = UsagePoller(collectors: collectors, clock: () => fixedNow);
      for (final id in ProviderId.values) {
        poller.setEnabled(id, id == ProviderId.claude);
      }
      addTearDown(poller.dispose);
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            pollerProvider.overrideWithValue(poller),
            collectorsProvider.overrideWithValue(collectors),
            snapshotsProvider.overrideWith(
              (ref) => Stream.value(poller.current),
            ),
            clockProvider.overrideWithValue(() => fixedNow),
            userAgentProvider.overrideWithValue('tokenmori/0.3.5'),
            deepSeekHintProvider.overrideWith((ref) async => DeepSeekHint.none),
          ],
          child: MediaQuery(
            data: MediaQueryData(disableAnimations: reduce),
            child: MaterialApp(
              theme: tokTheme(Brightness.light),
              home: const SettingsPage(),
            ),
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      return prefs;
    }

    Finder header() => find.bySemanticsLabel('진단');
    Finder section() => find.widgetWithText(FoldSection, '진단');

    testWidgets('a header with a chevron, folded by default; unfolding is '
        'remembered and animated', (t) async {
      final prefs = await pumpPage(t);
      expect(
        t.getSemantics(header()),
        isSemantics(isButton: true, hasExpandedState: true, isExpanded: false),
      );
      expect(
        find.descendant(
          of: section(),
          matching: find.byIcon(Icons.expand_more_rounded),
        ),
        findsOneWidget,
      );
      expect(find.text('진단 정보 복사'), findsNothing);
      await t.tap(find.text('진단'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 90));
      // Half way: built, but not yet at its full height.
      final mid = t.getSize(section()).height;
      await t.pumpAndSettle();
      final full = t.getSize(section()).height;
      expect(mid, lessThan(full));
      expect(find.text('진단 정보 복사'), findsOneWidget);
      expect(t.getSemantics(header()), isSemantics(isExpanded: true));
      expect(readSettings(prefs).diagnosticsExpanded, isTrue);
      // Folded again: once the animation ends nothing of it is left.
      await t.tap(find.text('진단'));
      await t.pumpAndSettle();
      expect(find.text('진단 정보 복사'), findsNothing);
      expect(find.textContaining('출처:'), findsNothing);
      expect(readSettings(prefs).diagnosticsExpanded, isFalse);
    });

    testWidgets('Enter and Space on the focused header fold and unfold it', (
      t,
    ) async {
      await pumpPage(t);
      final focus = Focus.of(t.element(find.text('진단')));
      focus.requestFocus();
      await t.pump();
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await t.pumpAndSettle();
      expect(find.text('진단 정보 복사'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await t.pumpAndSettle();
      expect(find.text('진단 정보 복사'), findsNothing);
    });

    testWidgets('reduced motion: it snaps open', (t) async {
      await pumpPage(t, reduce: true);
      await t.tap(find.text('진단'));
      await t.pump();
      await t.pump();
      expect(find.text('진단 정보 복사'), findsOneWidget);
      expect(t.hasRunningAnimations, isFalse);
    });

    testWidgets('opened before: open at once', (t) async {
      await pumpPage(t, expanded: true);
      expect(find.text('진단 정보 복사'), findsOneWidget);
    });
  });
}

class _Hidden extends AppVisible {
  @override
  bool build() => false;
}
