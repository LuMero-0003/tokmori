import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart' show LogicalKeyboardKey;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/chart_tip.dart';
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/desktop/stats_page.dart';
import 'package:tokmori/main.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori/stats_state.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';
import 'support/temp_tree.dart';

/// A home folder with synthetic Claude and Codex logs (no real content).
void writeLogs(String home) {
  final claude = Directory(p.join(home, '.claude', 'projects', 'p1'))
    ..createSync(recursive: true);
  String line(String id, int input, int output, String cwd, String model) =>
      jsonEncode({
        'type': 'assistant',
        'timestamp': fixedNow
            .subtract(const Duration(hours: 3))
            .toIso8601String(),
        'cwd': cwd,
        'requestId': 'r$id',
        'message': {
          'id': 'm$id',
          'model': model,
          'usage': {'input_tokens': input, 'output_tokens': output},
        },
      });
  File(p.join(claude.path, 's.jsonl')).writeAsStringSync(
    '${[line('1', 1000000, 0, r'C:\work\alpha', 'claude-opus-5-5'), line('1', 1000000, 0, r'C:\work\alpha', 'claude-opus-5-5'), line('2', 0, 100000, r'C:\work\beta', 'claude-sonnet-5-5')].join('\n')}\n',
  );
  final codex = Directory(p.join(home, '.codex', 'sessions', '2026'))
    ..createSync(recursive: true);
  File(p.join(codex.path, 'r.jsonl')).writeAsStringSync(
    '${[
      jsonEncode({
        'type': 'turn_context',
        'payload': {'model': 'codex-auto-review', 'cwd': r'C:\work\gamma'},
      }),
      jsonEncode({
        'timestamp': fixedNow.subtract(const Duration(hours: 2)).toIso8601String(),
        'type': 'event_msg',
        'payload': {
          'type': 'token_count',
          'info': {
            'total_token_usage': {'input_tokens': 5000},
            'last_token_usage': {'input_tokens': 5000},
          },
        },
      }),
    ].join('\n')}\n',
  );
}

void writeHistory(String dir) {
  final h = UsageHistory(dir);
  for (var i = 0; i < 6; i++) {
    h.record(
      ProviderSnapshot(
        provider: ProviderId.claude,
        windows: [
          UsageWindow(
            id: '5h',
            label: '5시간',
            usedPercent: 40.0 + i * 10,
            resetAt: fixedNow.add(const Duration(hours: 4)),
          ),
        ],
        fetchedAt: fixedNow,
        status: SnapshotStatus.ok,
      ),
      fixedNow.subtract(Duration(minutes: 50 - i * 10)),
    );
  }
}

/// Summaries worked out in place: a widget test's fake clock does not wait
/// for other isolates.
Future<StatsSummary> inPlace(SummaryInput i) async => i.run();

ProviderSnapshot snapAt(DateTime at, {ProviderId id = ProviderId.claude}) =>
    ProviderSnapshot(
      provider: id,
      windows: [win('5h', '5시간', 10)],
      fetchedAt: at,
      status: SnapshotStatus.ok,
    );

void main() {
  late Directory tmp;
  late String home;
  late String dir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('tokmori_statspage_');
    home = p.join(tmp.path, 'home');
    dir = p.join(tmp.path, 'stats');
  });
  tearDown(() => deleteTempTree(tmp));

  Future<ProviderContainer> pump(
    WidgetTester t, {
    Size size = const Size(900, 700),
    Brightness brightness = Brightness.light,
    double textScale = 1,
    Settings settings = const Settings(),
    Widget page = const StatsPage(),
  }) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(prefs, settings);
    final container = ProviderContainer(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        homeDirProvider.overrideWithValue(home),
        statsDirProvider.overrideWithValue(dir),
        clockProvider.overrideWithValue(() => fixedNow),
        statsSummarizerProvider.overrideWithValue(inPlace),
        // The settings page asks the services; never the real tools here.
        collectorsProvider.overrideWithValue([
          for (final s in allSnaps().values) FakeCollector(s),
        ]),
      ],
    );
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: tokTheme(brightness),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: page,
        ),
      ),
    );
    return container;
  }

  /// Lets the background scan finish (real isolates run outside fake time).
  Future<void> settle(WidgetTester t, ProviderContainer c) async {
    await t.runAsync(() async {
      for (var i = 0; i < 500; i++) {
        final s = c.read(statsProvider);
        if (s.loaded && !s.scanning) return;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail('scan did not finish');
    });
    await t.pumpAndSettle();
  }

  testWidgets('shows the three sections from local logs', (t) async {
    writeLogs(home);
    writeHistory(dir);
    final c = await pump(t);
    await settle(t, c);
    expect(t.takeException(), isNull);
    expect(find.text('한도 여유 추이'), findsOneWidget);
    expect(find.text('프로젝트·모델별 사용량'), findsOneWidget);
    expect(find.text('사용 시간대 패턴'), findsOneWidget);
    // The repeated Claude line counts once: 1M input at $4 + 0.1M output
    // at $10 = $5.00.
    expect(find.text(r'이 기간 환산 $5.00'), findsOneWidget);
    expect(find.text('alpha'), findsOneWidget);
    expect(find.text('1.0M 토큰'), findsOneWidget);
    expect(find.text('단가 없음'), findsOneWidget);
    expect(find.text('단가 없는 모델은 환산 금액에서 빠졌어요.'), findsOneWidget);
    expect(find.textContaining('최고 90%'), findsOneWidget);
    expect(
      find.textContaining('이 속도가 이어지면 리셋 전에 한도에 닿을 수 있어요'),
      findsOneWidget,
    );
    expect(find.byType(CustomPaint), findsWidgets);
    // The store is in the injected folder, not the user's.
    expect(File(p.join(dir, tokenStoreFile)).existsSync(), isTrue);
  });

  testWidgets('empty: no history, no logs', (t) async {
    final c = await pump(t);
    await settle(t, c);
    expect(find.textContaining('기록을 모으는 중이에요'), findsOneWidget);
    expect(find.text('이 기간에 쓴 기록이 없어요'), findsOneWidget);
    expect(find.text('최근 4주에 쓴 기록이 없어요'), findsOneWidget);
  });

  testWidgets('model view and provider filter', (t) async {
    writeLogs(home);
    final c = await pump(t);
    await settle(t, c);
    await t.tap(find.text('모델'));
    await t.pumpAndSettle();
    expect(find.text('claude-opus-5-5'), findsOneWidget);
    expect(find.text('codex-auto-review'), findsOneWidget);
    await t.tap(find.text('Claude + Codex').first);
    await t.pumpAndSettle();
    await t.tap(find.text('Codex').last);
    await t.pumpAndSettle();
    expect(find.text('claude-opus-5-5'), findsNothing);
    expect(find.text('codex-auto-review'), findsOneWidget);
  });

  for (final b in Brightness.values) {
    for (final (size, scale) in [
      (const Size(640, 420), 1.0),
      (const Size(640, 420), 1.5),
      (const Size(1600, 1000), 1.0),
    ]) {
      testWidgets('renders ${b.name} at $size x$scale', (t) async {
        writeLogs(home);
        writeHistory(dir);
        final c = await pump(t, size: size, brightness: b, textScale: scale);
        await settle(t, c);
        expect(t.takeException(), isNull);
        await t.drag(find.byType(ListView), const Offset(0, -2000));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      });
    }
  }

  testWidgets('turned off: says so and reads nothing', (t) async {
    writeLogs(home);
    final c = await pump(
      t,
      settings: const Settings().copyWith(statsEnabled: false),
    );
    await t.pump();
    expect(find.textContaining('통계가 꺼져 있어요'), findsOneWidget);
    expect(c.read(statsProvider).scanning, isFalse);
    expect(Directory(dir).existsSync(), isFalse);
  });

  testWidgets('settings: clearing asks first, then removes the files', (
    t,
  ) async {
    writeHistory(dir);
    File(p.join(dir, tokenStoreFile)).writeAsStringSync('{}');
    File(p.join(dir, 'unrelated.txt')).writeAsStringSync('keep');
    await pump(t, page: const SettingsPage());
    // Built lazily: scroll until it exists, then fully into view.
    await t.scrollUntilVisible(
      find.text('통계 기록 지우기'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await t.ensureVisible(find.text('통계 기록 지우기'));
    await t.pumpAndSettle();
    await t.tap(find.text('통계 기록 지우기'));
    await t.pumpAndSettle();
    await t.tap(find.text('취소'));
    await t.pumpAndSettle();
    expect(File(p.join(dir, UsageHistory.fileName)).existsSync(), isTrue);
    await t.tap(find.text('통계 기록 지우기'));
    await t.pumpAndSettle();
    await t.runAsync(() async {
      await t.tap(find.text('지우기'));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await t.pumpAndSettle();
    expect(File(p.join(dir, UsageHistory.fileName)).existsSync(), isFalse);
    expect(File(p.join(dir, tokenStoreFile)).existsSync(), isFalse);
    expect(File(p.join(dir, 'unrelated.txt')).existsSync(), isTrue);
  });

  testWidgets('no full path anywhere on the page', (t) async {
    writeLogs(home);
    final c = await pump(t);
    await settle(t, c);
    final tips = t.widgetList<Tooltip>(find.byType(Tooltip));
    expect(tips.where((x) => (x.message ?? '').contains('work')), isEmpty);
    expect(find.textContaining(r'C:\'), findsNothing);
    final saved = File(p.join(dir, tokenStoreFile)).readAsStringSync();
    // Folder names only: 'alpha' and the folder above it.
    expect(saved, isNot(contains(r'C:')));
    expect(saved, isNot(contains(r'\\')));
    expect(saved, contains('alpha'));
  });

  testWidgets('a failed first scan says so instead of "reading"', (t) async {
    writeLogs(home);
    // The statistics folder cannot be made: a file has its name.
    File(dir).writeAsStringSync('');
    final c = await pump(t);
    await t.runAsync(() async {
      for (var i = 0; i < 200 && !c.read(statsProvider).failed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await t.pumpAndSettle();
    expect(c.read(statsProvider).failed, isTrue);
    expect(find.text('기록을 읽지 못했어요'), findsWidgets);
    expect(find.text('기록을 읽는 중이에요'), findsNothing);
  });

  testWidgets('period switch, many windows and large amounts fit', (t) async {
    writeLogs(home);
    final bigDir = Directory(p.join(home, '.claude', 'projects', 'p2'))
      ..createSync(recursive: true);
    // 2000 requests of 45M input each: hundreds of thousands of dollars.
    File(p.join(bigDir.path, 'b.jsonl')).writeAsStringSync(
      List.generate(
        2000,
        (i) => jsonEncode({
          'type': 'assistant',
          'timestamp': fixedNow
              .subtract(const Duration(days: 3))
              .toIso8601String(),
          'cwd': r'D:\a-project-with-a-rather-long-folder-name-indeed',
          'requestId': 'rbig$i',
          'message': {
            'id': 'mbig$i',
            'model': 'claude-opus-5-5',
            'usage': {'input_tokens': 45000000, 'output_tokens': 0},
          },
        }),
      ).join('\n'),
    );
    final h = UsageHistory(dir);
    for (final (i, at) in [(0, 50), (1, 40)]) {
      h.record(
        ProviderSnapshot(
          provider: ProviderId.claude,
          windows: [
            for (final id in ['5h', '7d', '7d:fable', '7d:opus', '7d:sonnet'])
              UsageWindow(id: id, label: id, usedPercent: 30.0 + i),
          ],
          fetchedAt: fixedNow,
          status: SnapshotStatus.ok,
        ),
        fixedNow.subtract(Duration(minutes: at)),
      );
    }
    final c = await pump(t, size: const Size(640, 420), textScale: 1.5);
    await settle(t, c);
    expect(t.takeException(), isNull);
    expect(find.textContaining('주간 · Fable'), findsOneWidget);
    final big = find.textContaining(RegExp(r'\$\d{3},\d{3}\.\d\d'));
    expect(big, findsWidgets);
    await t.tap(find.text('오늘'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    // Today has only the small session.
    expect(big, findsNothing);
    expect(find.text(r'이 기간 환산 $5.00'), findsOneWidget);
    await t.drag(find.byType(ListView), const Offset(0, -2000));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  Future<void> pumpApp(
    WidgetTester t,
    Settings settings, {
    bool statsDir = true,
  }) async {
    t.view.physicalSize = const Size(900, 640);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(prefs, settings);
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
          homeDirProvider.overrideWithValue(home),
          if (statsDir) statsDirProvider.overrideWithValue(dir),
          statsSummarizerProvider.overrideWithValue(inPlace),
        ],
        child: const TokmoriApp(),
      ),
    );
    await t.pump();
  }

  testWidgets('the dashboard opens the page in place; back returns', (t) async {
    await pumpApp(t, const Settings());
    await t.tap(find.byTooltip('통계'));
    // Mori and the scan keep animating: step time instead of settling.
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('한도 여유 추이'), findsOneWidget);
    expect(find.byType(StatsPage), findsOneWidget);
    await t.tap(find.byTooltip('뒤로 (Esc)'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('한도 여유 추이'), findsNothing);
    expect(find.text('토큰모리'), findsOneWidget);
    // Closing the page stopped the scan; wait for its isolate to end.
    final c = ProviderScope.containerOf(t.element(find.byType(TokmoriApp)));
    await t.runAsync(() => c.read(statsProvider.notifier).stop());
    await t.pump();
  });

  testWidgets('a broken statistics setup stays on the statistics page', (
    t,
  ) async {
    // No folder for the statistics at all: every use of it throws.
    await pumpApp(t, const Settings(), statsDir: false);
    expect(find.text('토큰모리'), findsOneWidget);
    await t.tap(find.byTooltip('통계'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(t.takeException(), isNull);
    expect(find.text('기록을 읽지 못했어요'), findsWidgets);
    await t.tap(find.byTooltip('뒤로 (Esc)'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text('토큰모리'), findsOneWidget);
  });

  testWidgets('no statistics button when turned off', (t) async {
    await pumpApp(t, const Settings().copyWith(statsEnabled: false));
    expect(find.byTooltip('통계'), findsNothing);
  });

  test('recorder writes each fresh successful poll once', () async {
    final r = UsageRecorder(dir);
    final s = claudeSnap();
    await r.record([s]);
    await r.record([s]);
    await r.record([claudeSnap(status: SnapshotStatus.error)]);
    final lines = UsageHistory(dir).readAll();
    expect(lines.map((x) => x.window).toSet(), {'5h', '7d', '7d:fable'});
    expect(lines.length, 3);
    expect(lines.first.time, s.fetchedAt);
  });

  test('recorder: nothing fetched while off is written after', () async {
    final r = UsageRecorder(dir);
    final t0 = fixedNow;
    await r.record([snapAt(t0)]);
    r.setEnabled(false, const []);
    final whileOff = snapAt(t0.add(const Duration(minutes: 20)));
    await r.record([whileOff]);
    r.setEnabled(true, [whileOff]);
    // The poller hands over the old Claude snapshot with a new Codex one.
    final codex = snapAt(
      t0.add(const Duration(minutes: 21)),
      id: ProviderId.codex,
    );
    await r.record([whileOff, codex]);
    // A write queued before turning off is dropped too.
    final pending = r.record([snapAt(t0.add(const Duration(minutes: 40)))]);
    r.setEnabled(false, const []);
    await pending;
    final lines = UsageHistory(dir).readAll();
    expect(lines.map((x) => (x.provider, x.time)), [
      (ProviderId.claude, t0),
      (ProviderId.codex, codex.fetchedAt),
    ]);
  });

  test('recorder: a clock set back does not stop recording', () async {
    final r = UsageRecorder(dir);
    await r.record([snapAt(fixedNow)]);
    final earlier = fixedNow.subtract(const Duration(hours: 2));
    await r.record([snapAt(earlier)]);
    expect(UsageHistory(dir).readAll().map((x) => x.time), [earlier, fixedNow]);
  });

  test('recorder: tries again after the history could not be read', () async {
    Directory(dir).createSync(recursive: true);
    final file = File(p.join(dir, UsageHistory.fileName))
      ..writeAsStringSync('');
    final lock = file.openSync(mode: FileMode.append)
      ..lockSync(FileLock.exclusive);
    final r = UsageRecorder(dir);
    await r.record([snapAt(fixedNow)]);
    lock
      ..unlockSync()
      ..closeSync();
    final later = fixedNow.add(const Duration(minutes: 1));
    await r.record([snapAt(later)]);
    expect(UsageHistory(dir).readAll().map((x) => x.time), [later]);
  }, testOn: 'windows');

  group('controller', () {
    late ProviderContainer c;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          homeDirProvider.overrideWithValue(home),
          statsDirProvider.overrideWithValue(dir),
        ],
      );
      addTearDown(c.dispose);
      // Enough log to keep a scan busy for a moment.
      writeLogs(home);
      final many = Directory(p.join(home, '.claude', 'projects', 'many'))
        ..createSync(recursive: true);
      for (var f = 0; f < 40; f++) {
        File(p.join(many.path, 's$f.jsonl')).writeAsStringSync(
          List.generate(
            2000,
            (i) => jsonEncode({
              'type': 'assistant',
              'timestamp': '2026-12-01T01:00:00Z',
              'requestId': 'r$f-$i',
              'message': {
                'id': 'm$f-$i',
                'model': 'claude-opus-5-5',
                'usage': {'input_tokens': 1},
              },
            }),
          ).join('\n'),
        );
      }
    });

    test('review 0.3.5 #10: a scan that found nothing new keeps the data '
        'version', () async {
      final ctl = c.read(statsProvider.notifier);
      c.listen(statsProvider, (_, _) {});
      await ctl.scan();
      final first = c.read(statsProvider);
      expect(first.loaded, isTrue);
      expect(first.scannedAt, isNotNull);
      await ctl.scan();
      expect(c.read(statsProvider).version, first.version);
      expect(identical(c.read(statsProvider).buckets, first.buckets), isTrue);
      File(p.join(home, '.claude', 'projects', 'p1', 'new.jsonl'))
          .writeAsStringSync(
            jsonEncode({
              'type': 'assistant',
              'timestamp': '2026-12-02T01:00:00Z',
              'requestId': 'r-new',
              'message': {
                'id': 'm-new',
                'model': 'claude-opus-5-5',
                'usage': {'input_tokens': 5},
              },
            }),
          );
      await ctl.scan();
      expect(c.read(statsProvider).version, greaterThan(first.version));
    });

    test('one scan at a time, however often it is asked for', () async {
      final ctl = c.read(statsProvider.notifier);
      final a = ctl.scan();
      final b = ctl.scan();
      expect(identical(a, b), isTrue);
      await a;
      expect(c.read(statsProvider).loaded, isTrue);
      expect(c.read(statsProvider).failed, isFalse);
    });

    test('turning statistics off stops a running scan', () async {
      final ctl = c.read(statsProvider.notifier);
      final run = ctl.scan();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await c
          .read(settingsProvider.notifier)
          .update((s) => s.copyWith(statsEnabled: false));
      await run;
      expect(c.read(statsProvider).scanning, isFalse);
      expect(c.read(statsProvider).failed, isFalse);
      expect(ctl.scan(), completes);
    });

    test(
      'clearing waits for the scan to end, then nothing comes back',
      () async {
        final ctl = c.read(statsProvider.notifier);
        unawaited(ctl.scan());
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await ctl.clear();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        for (final f in statsFiles(dir)) {
          expect(File(f).existsSync(), isFalse, reason: f);
        }
        expect(c.read(statsProvider).loaded, isFalse);
      },
    );
  });

  testWidgets('hovering the charts shows values', (t) async {
    writeLogs(home);
    writeHistory(dir);
    final c = await pump(t, size: const Size(1000, 1400));
    await settle(t, c);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    // The trend chart: over the last sample (right part of the plot).
    final trend = find.byType(ChartTip).first;
    final painter = t
        .widget<CustomPaint>(
          find.descendant(of: trend, matching: find.byType(CustomPaint)).first,
        )
        .painter;
    final box = t.getRect(trend);
    final paints = TrendPainter.debugPaints + HeatmapPainter.debugPaints;
    // Samples run until now, the axis's right end: search along the plot.
    var shown = false;
    for (var x = box.right - 60; x > box.left && !shown; x -= 4) {
      await mouse.moveTo(Offset(x, box.center.dy));
      await t.pump();
      shown = find.textContaining('5시간 ').evaluate().isNotEmpty;
    }
    expect(shown, isTrue);
    expect(find.textContaining(RegExp(r'5시간 \d+%')), findsOneWidget);
    // Moving the mouse does not rebuild or repaint the chart.
    expect(
      t
          .widget<CustomPaint>(
            find
                .descendant(of: trend, matching: find.byType(CustomPaint))
                .first,
          )
          .painter,
      same(painter),
    );
    expect(TrendPainter.debugPaints + HeatmapPainter.debugPaints, paints);
    await mouse.moveTo(Offset.zero);
    await t.pump();
    expect(find.textContaining('5시간 '), findsNothing);
    // A heatmap cell.
    final heat = t.getRect(find.byType(ChartTip).last);
    await mouse.moveTo(heat.bottomRight - const Offset(4, 4));
    await t.pump();
    expect(find.textContaining('일요일 23시'), findsOneWidget);
  });

  testWidgets('a small window: tips at the edges, gone on another period', (
    t,
  ) async {
    writeLogs(home);
    writeHistory(dir);
    final c = await pump(t, size: const Size(640, 420));
    await settle(t, c);
    expect(t.takeException(), isNull);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    final trend = find.byType(ChartTip).first;
    final box = t.getRect(trend);
    var shown = false;
    for (var x = box.right - 4; x > box.left && !shown; x -= 4) {
      await mouse.moveTo(Offset(x, box.center.dy));
      await t.pump();
      shown = find.textContaining(RegExp(r'5시간 \d+%')).evaluate().isNotEmpty;
    }
    expect(shown, isTrue);
    // The tip stays inside the window.
    final tip = t.getRect(find.textContaining(RegExp(r'5시간 \d+%')));
    expect(tip.left, greaterThanOrEqualTo(0));
    expect(tip.right, lessThanOrEqualTo(640));
    expect(tip.top, greaterThanOrEqualTo(0));
    // Scrolling the page takes the tip away.
    final page = find.byType(Scrollable).first;
    expect(
      t.state<ScrollableState>(page).position.maxScrollExtent,
      greaterThan(0),
    );
    await mouse.moveTo(t.getCenter(page));
    await t.pump();
    await mouse.moveTo(Offset(box.right - 40, box.center.dy));
    await t.pump();
    shown = find.textContaining(RegExp(r'5시간 \d+%')).evaluate().isNotEmpty;
    if (shown) {
      t.state<ScrollableState>(page).position.jumpTo(30);
      await t.pump();
      expect(find.textContaining(RegExp(r'5시간 \d+%')), findsNothing);
      t.state<ScrollableState>(page).position.jumpTo(0);
      await t.pump();
    }
    expect(shown, isTrue);
    // Another period: the old values are not left on screen.
    await t.tap(find.text('30일'));
    await t.pump();
    expect(find.textContaining(RegExp(r'5시간 \d+%')), findsNothing);
    await settle(t, c);
  });

  testWidgets('F5 reads the logs again', (t) async {
    writeLogs(home);
    final c = await pump(t);
    await settle(t, c);
    expect(find.byTooltip('다시 읽기 (F5)'), findsOneWidget);
    expect(find.byTooltip('뒤로 (Esc)'), findsNothing);
    var scans = 0;
    c.listen(
      statsProvider.select((d) => d.scanning),
      (was, now) => now && !was! ? scans++ : null,
    );
    await t.sendKeyDownEvent(LogicalKeyboardKey.f5);
    await settle(t, c);
    for (var r = 0; r < 3; r++) {
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.f5);
      await settle(t, c);
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.f5);
    expect(scans, 1);
  });

  group('chart helpers', () {
    test('trend hit-test: nearest sample by binary search, cached', () {
      final t0 = DateTime.utc(2026, 12, 19, 0);
      List<TrendPoint> pts(int n, double Function(int) pct, int stepMin) => [
        for (var i = 0; i < n; i++)
          TrendPoint(t0.add(Duration(minutes: i * stepMin)), pct(i)),
      ];
      final series = [
        TrendSeries('5h', '5시간', [
          pts(100, (i) => i.toDouble() % 100, 10),
          [
            for (final p in pts(50, (i) => 50, 10))
              TrendPoint(p.time.add(const Duration(hours: 20)), p.percent),
          ],
        ]),
        TrendSeries('7d', '주간', [pts(150, (i) => 30, 10)]),
      ];
      final axis = (
        start: t0.toLocal(),
        end: t0.add(const Duration(hours: 30)).toLocal(),
        ticks: <(DateTime, String)>[],
      );
      final tester = TrendHitTester(series, axis, TextScaler.noScaling);
      const size = Size(600, 180);
      final plot = trendPlot(size, TextScaler.noScaling);
      double xOf(DateTime t) =>
          plot.left +
          plot.width *
              (t.difference(axis.start).inSeconds /
                  axis.end.difference(axis.start).inSeconds);
      final at = t0.add(const Duration(minutes: 100));
      final hit = tester.hit(size, Offset(xOf(at) + 1, plot.center.dy))!;
      expect(hit.text, '${shortTime(at)}\n5시간 10%\n주간 30%');
      // The same sample again: the same result object, no new text.
      expect(tester.hit(size, Offset(xOf(at) - 1, plot.center.dy)), same(hit));
      // Past the weekly line's end only the 5 hour one is near.
      final late = t0.add(const Duration(hours: 28));
      expect(
        tester.hit(size, Offset(xOf(late), plot.center.dy))!.text,
        '${shortTime(late)}\n5시간 50%',
      );
      expect(tester.hit(size, const Offset(-100, 0)), isNull);
    });

    test('long young history: no future tick, at most 7 ticks', () {
      final now = DateTime(2026, 12, 19, 8);
      final range = periodRange(StatsPeriod.month, now);
      for (final days in [3, 10, 29]) {
        final a = trendAxisFor(
          StatsPeriod.month,
          range,
          now.subtract(Duration(days: days)).toUtc(),
        ).axis;
        expect(a.ticks.length, lessThanOrEqualTo(7), reason: '$days');
        expect(a.ticks.length, greaterThanOrEqualTo(2), reason: '$days');
        for (final (t, _) in a.ticks) {
          expect(t.isAfter(a.end), isFalse, reason: '$days');
          expect(t.isBefore(a.start), isFalse, reason: '$days');
        }
      }
    });

    test('a young history shortens the axis to its start', () {
      final now = DateTime(2026, 12, 19, 15, 30);
      final range = periodRange(StatsPeriod.week, now);
      final young = trendAxisFor(
        StatsPeriod.week,
        range,
        DateTime(2026, 12, 19, 8, 16).toUtc(),
      );
      expect(young.since, isNotNull);
      expect(young.axis.start, DateTime(2026, 12, 19, 8));
      expect(young.axis.end, now);
      expect(young.axis.ticks.every((x) => x.$2.endsWith('시')), isTrue);
      expect(young.axis.ticks.length, lessThanOrEqualTo(8));
      expect(sinceLabel(young.since!), '12월 19일부터 기록');
      // At least 6 hours.
      final fresh = trendAxisFor(
        StatsPeriod.week,
        range,
        DateTime(2026, 12, 19, 15).toUtc(),
      );
      expect(fresh.axis.start, DateTime(2026, 12, 19, 9));
      // Three days: one tick a day.
      final days = trendAxisFor(
        StatsPeriod.week,
        range,
        DateTime(2026, 12, 16, 10).toUtc(),
      );
      expect(
        days.axis.ticks.map((x) => x.$2),
        ['화', '수', '목', '금', '토'].sublist(1),
      );
      // History older than the period: the whole period.
      final old = trendAxisFor(
        StatsPeriod.week,
        range,
        DateTime(2026, 12, 1).toUtc(),
      );
      expect(old.since, isNull);
      expect(old.axis.start, range.start);
    });

    test('heatmap cells and bars say what they hold', () {
      final grid = List.generate(7, (_) => List.filled(24, 0));
      grid[1][15] = 12300000;
      final cost = List.generate(7, (_) => List.filled(24, CostSum.zero));
      cost[1][15] = const CostSum(4.1, 0);
      const size = Size(480, 200);
      final c = heatmapCells(size, TextScaler.noScaling);
      final at = Offset(c.left + 15.5 * c.cellW, c.top + 1.5 * c.cellH);
      final hit = heatmapHit(grid, cost, size, TextScaler.noScaling, at)!;
      expect(hit.text, '화요일 15시\n12.3M 토큰 · \$4.10');
      expect(
        heatmapHit(
          grid,
          cost,
          size,
          TextScaler.noScaling,
          Offset(c.left + 1, c.top + 1),
        )!.text,
        '월요일 0시 · 사용 없음',
      );
      expect(
        heatmapHit(grid, cost, size, TextScaler.noScaling, Offset.zero),
        isNull,
      );
      final row = UsageRow(
        label: 'tokmori',
        tokens: const TokenCounts(
          input: 1200,
          output: 300000,
          cacheRead: 41200000,
          cacheWrite: 1000000,
          cacheWrite1h: 100000,
        ),
        cost: const CostSum(88.1, 5),
      );
      expect(
        barTipText('tokmori', row),
        'tokmori\n입력 1.2K · 출력 300K\n캐시 읽기 41.2M · 캐시 쓰기 1.1M\n'
        '환산 \$88.10 · 일부 제외',
      );
    });
  });

  group('formatting', () {
    test('costs say when some tokens have no price', () {
      expect(costText(const CostSum(10, 0)), r'$10.00');
      expect(costText(const CostSum(10, 5)), r'$10.00 · 일부 제외');
      expect(costText(const CostSum(0, 5)), '단가 없음');
    });
    test('empty sections tell failed, reading and nothing apart', () {
      expect(emptyText(const StatsData(), '없음'), '기록을 읽는 중이에요');
      expect(emptyText(const StatsData(failed: true), '없음'), '기록을 읽지 못했어요');
      expect(
        emptyText(const StatsData(loaded: true, failed: true), '없음'),
        '없음',
      );
    });
    test('tokens', () {
      expect(formatTokens(950), '950');
      expect(formatTokens(12400), '12.4K');
      expect(formatTokens(41200000), '41.2M');
      expect(formatTokens(2206073016), '2.2B');
      expect(formatTokens(123456789), '123M');
    });
    test('dollars', () {
      expect(formatUsd(0), r'$0');
      expect(formatUsd(0.004), r'<$0.01');
      expect(formatUsd(88.1), r'$88.10');
      expect(formatUsd(1234567.891), r'$1,234,567.89');
    });
    test('eta', () {
      expect(formatEta(const Duration(seconds: 20)), '1분 미만');
      expect(formatEta(const Duration(minutes: 35)), '35분');
      expect(formatEta(const Duration(minutes: 80)), '1시간 20분');
      expect(formatEta(const Duration(hours: 2)), '2시간');
    });
    test('week axis labels each local day', () {
      final a = axisFor(StatsPeriod.week, DateTime(2026, 12, 14));
      expect(a.ticks.map((x) => x.$2), ['월', '화', '수', '목', '금', '토', '일']);
      expect(a.end, DateTime(2026, 12, 21));
    });
  });
}
