// Regressions for docs/reviews/2026-12-19-0.3.1-review-gpt.md (I-1 .. I-6,
// M-1, M-3), with the real poller and collectors where the review asked.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/dashboard_page.dart';
import 'package:tokmori/desktop/opencode_ui.dart';
import 'package:tokmori/desktop/secret_store.dart';
import 'package:tokmori/opencode_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/balance_strip.dart';
import 'package:tokmori/shared/mori.dart';
import 'package:tokmori/shared/summary.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';
import 'support/mori_fixture.dart';
import 'support/temp_tree.dart';

const marker = 'oc_sk_MARKER0123456789abcdef';

class _XorCodec implements SecretCodec {
  @override
  Uint8List? protect(Uint8List plain) =>
      Uint8List.fromList([for (final b in plain) b ^ 0x5a]);
  @override
  Uint8List? unprotect(Uint8List sealed) =>
      Uint8List.fromList([for (final b in sealed) b ^ 0x5a]);
}

String usageBody(int percent) => jsonEncode({
  'usage': {
    'rolling': {
      'status': 'ok',
      'percent': percent,
      'resetsAt': '2026-12-18T15:00:00Z',
    },
  },
});

/// The answers of the fake OpenCode endpoint, one per request, in order;
/// a request past the list waits for [hold].
class _Server {
  _Server(this.answers);
  final List<http.Response> answers;
  final sent = <http.Request>[];
  Completer<http.Response>? hold;

  late final client = MockClient((r) async {
    sent.add(r);
    if (sent.length <= answers.length) return answers[sent.length - 1];
    hold ??= Completer<http.Response>();
    return hold!.future;
  });
}

/// Settings whose writes wait for [gate].
class _SlowSettings extends SettingsNotifier {
  _SlowSettings(this.gate);
  final Completer<void> gate;

  @override
  Future<void> update(Settings Function(Settings s) change) async {
    await gate.future;
    return super.update(change);
  }
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('tokmori_ocr_'));
  tearDown(() => deleteTempTree(dir));

  /// The app's providers with the real poller and collectors; only
  /// OpenCode Go is on, so no other collector (and no CLI) ever runs.
  Future<ProviderContainer> pumpReal(
    WidgetTester t,
    _Server server, {
    Map<String, String> env = const {},
    SettingsNotifier Function()? settings,
  }) async {
    t.view.physicalSize = const Size(900, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await writeSettings(
      prefs,
      const Settings(enabled: {ProviderId.opencodeGo}),
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          homeDirProvider.overrideWithValue(dir.path),
          httpClientProvider.overrideWithValue(server.client),
          secretsDirProvider.overrideWithValue(dir.path),
          secretCodecProvider.overrideWithValue(_XorCodec()),
          environmentProvider.overrideWithValue(env),
          userAgentProvider.overrideWithValue('tokenmori/test'),
          if (settings != null) settingsProvider.overrideWith(settings),
        ],
        child: MaterialApp(
          theme: tokTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => unawaited(showOpenCodeKeyDialog(context)),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final c = ProviderScope.containerOf(t.element(find.text('open')));
    c.read(pollerProvider);
    await t.pump();
    // Disposing the scope stops the poller and its timers.
    addTearDown(() => t.pumpWidget(const SizedBox()));
    return c;
  }

  ProviderSnapshot? oc(ProviderContainer c) =>
      c.read(pollerProvider).current[ProviderId.opencodeGo];

  Future<void> typeKey(WidgetTester t, String key) async {
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('opencode-key-field')), key);
    await t.pump();
  }

  group('I-3 / I-4: a new key with the real poller', () {
    testWidgets('save: the check is the first snapshot, one request; '
        '403 kept anyway: the wait holds; delete: no key at once', (t) async {
      final server = _Server([
        http.Response(usageBody(42), 200),
        http.Response('', 403),
      ]);
      final c = await pumpReal(t, server);
      expect(oc(c)!.message, openCodeGoNoKeyMessage);
      expect(server.sent, isEmpty);

      await typeKey(t, marker);
      await t.tap(find.text('확인하고 저장'));
      await t.pumpAndSettle();
      expect(find.byType(OpenCodeKeyDialog), findsNothing);
      expect(oc(c)!.status, SnapshotStatus.ok, reason: 'not the old state');
      expect(oc(c)!.windows.single.usedPercent, 42);
      expect(server.sent, hasLength(1), reason: 'check and poll share it');

      await typeKey(t, '${marker}2');
      await t.tap(find.text('확인하고 저장'));
      await t.pumpAndSettle();
      await t.tap(find.text('그래도 저장'));
      await t.pumpAndSettle();
      expect(oc(c)!.message, openCodeGoNotSubscribedMessage);
      expect(oc(c)!.windows, isEmpty, reason: 'no values of the old key');
      expect(server.sent, hasLength(2), reason: 'the 60-minute wait holds');

      expect(c.read(openCodeKeyProvider.notifier).delete(), isTrue);
      await t.pumpAndSettle();
      expect(oc(c)!.message, openCodeGoNoKeyMessage);
      expect(server.sent, hasLength(2));
    });
  });

  group('I-2: closing the dialog ends the check', () {
    for (final (how, close) in <(String, Future<void> Function(WidgetTester))>[
      ('취소', (t) => t.tap(find.text('취소'))),
      ('Esc', (t) => t.sendKeyEvent(LogicalKeyboardKey.escape)),
      ('a tap outside', (t) => t.tapAt(const Offset(5, 5))),
    ]) {
      testWidgets('closed by $how while checking: nothing kept or turned on, '
          'the page stays', (t) async {
        final server = _Server([]);
        final c = await pumpReal(t, server);
        await c
            .read(settingsProvider.notifier)
            .update((s) => s.copyWith(enabled: const {}));
        await typeKey(t, marker);
        await t.tap(find.text('확인하고 저장'));
        await t.pump();
        expect(server.sent, hasLength(1));
        await close(t);
        await t.pump();
        // The answer comes after the close (it is aborted, or ignored).
        if (!server.hold!.isCompleted) {
          server.hold!.complete(http.Response(usageBody(1), 200));
        }
        await t.pumpAndSettle();
        expect(find.byType(OpenCodeKeyDialog), findsNothing);
        expect(find.text('open'), findsOneWidget, reason: 'page not popped');
        expect(c.read(openCodeKeyProvider).saved, SavedKey.none);
        expect(
          c.read(settingsProvider).enabled,
          isNot(contains(ProviderId.opencodeGo)),
        );
      });
    }

    testWidgets('그래도 저장 twice: stored once, the checked key', (t) async {
      final server = _Server([http.Response('', 403)]);
      final c = await pumpReal(t, server);
      await typeKey(t, '  $marker  ');
      await t.tap(find.text('확인하고 저장'));
      await t.pumpAndSettle();
      final before = c.read(openCodeKeyProvider).revision;
      final keep = find.text('그래도 저장');
      await t.tap(keep);
      await t.tap(keep, warnIfMissed: false);
      await t.pumpAndSettle();
      expect(c.read(openCodeKeyProvider).revision, before + 1);
      expect(c.read(openCodeKeyFileProvider).read().value, marker);
    });
  });

  testWidgets('review 2 I-3: closing while the save finishes never pops '
      'the page below', (t) async {
    final gate = Completer<void>();
    final server = _Server([http.Response(usageBody(1), 200)]);
    final c = await pumpReal(t, server, settings: () => _SlowSettings(gate));
    // The dialog is opened from a page above the first one.
    unawaited(
      Navigator.of(t.element(find.text('open'))).push(
        MaterialPageRoute<void>(
          builder: (context) => Scaffold(
            body: Column(
              children: [
                const Text('below'),
                TextButton(
                  onPressed: () => unawaited(showOpenCodeKeyDialog(context)),
                  child: const Text('open'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await typeKey(t, marker);
    await t.tap(find.text('확인하고 저장'));
    await t.pump();
    await t.pump();
    expect(c.read(openCodeKeyProvider).saved, isNot(SavedKey.none));
    // The settings write is still under way: every way out is tried.
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pump(const Duration(milliseconds: 20));
    await t.tapAt(const Offset(5, 5));
    await t.pump(const Duration(milliseconds: 20));
    await t.tap(find.text('취소'), warnIfMissed: false);
    await t.pump(const Duration(milliseconds: 20));
    gate.complete();
    await t.pumpAndSettle();
    expect(find.byType(OpenCodeKeyDialog), findsNothing);
    expect(find.text('below'), findsOneWidget, reason: 'page below kept');
    expect(c.read(settingsProvider).enabled, contains(ProviderId.opencodeGo));
  });

  group('I-1: no key text in diagnostics', () {
    test('SecretFile.read and the key lookup hide the key', () async {
      final f = SecretFile(dir: dir.path, name: 'k', codec: _XorCodec());
      expect(f.write(marker), isTrue);
      final read = f.read();
      expect(read.value, marker);
      expect(read.toString(), isNot(contains('MARKER')));
      final found = await AppOpenCodeKeys(file: f, env: const {}).lookupKey();
      expect(found.key, marker);
      expect(found.toString(), isNot(contains('MARKER')));
    });

    testWidgets('the typed key is not in the widget, element or render '
        'dumps', (t) async {
      await pumpReal(t, _Server([]));
      await typeKey(t, marker);
      final field = t.widget<TextField>(
        find.byKey(const ValueKey('opencode-key-field')),
      );
      expect(field.controller!.text, marker);
      expect(field.controller.toString(), isNot(contains('MARKER')));
      final dumps = [
        t.binding.rootElement!.toStringDeep(),
        RendererBinding.instance.renderViews.first.toStringDeep(),
        t.binding.focusManager.toStringDeep(),
      ];
      for (final d in dumps) {
        expect(d.contains('MARKER'), isFalse);
      }
    });
  });

  group('I-6: small cards and the key dialog at larger text', () {
    final manifest = loadMoriManifest();
    ProviderSnapshot failed(ProviderId id, SnapshotStatus s, String m) =>
        ProviderSnapshot(
          provider: id,
          windows: const [],
          fetchedAt: fixedNow,
          status: s,
          message: m,
        );

    for (final size in const [Size(640, 420), Size(900, 560)]) {
      testWidgets('error cards, the bottom strip and the banner at 2x '
          'text, $size', (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        t.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final snaps = {
          ProviderId.claude: failed(
            ProviderId.claude,
            SnapshotStatus.error,
            '사용량을 가져오지 못했어요',
          ),
          ProviderId.codex: failed(
            ProviderId.codex,
            SnapshotStatus.notInstalled,
            '설치되어 있지 않아요',
          ),
          ProviderId.antigravity: failed(
            ProviderId.antigravity,
            SnapshotStatus.needsLogin,
            '로그인이 필요해요',
          ),
          ProviderId.opencodeGo: failed(
            ProviderId.opencodeGo,
            SnapshotStatus.needsLogin,
            openCodeGoNotSubscribedMessage,
          ),
          // The balance strip under the rings (review 2 M-6).
          ProviderId.deepseek: dsSnap(),
        };
        final collectors = [for (final s in snaps.values) FakeCollector(s)];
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
            ],
            child: MaterialApp(
              theme: tokTheme(Brightness.light),
              home: DashboardPage(
                providers: snaps.keys.toList(),
                // Mori as in main (review 2 M-6: not a stand-in).
                bottom: (h) => Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 160, 0),
                  child: Mori(
                    stage: MoriStage.calm,
                    summary: '사용량을 가져오지 못했어요',
                    height: math.min(72, h),
                    manifest: manifest,
                    random: math.Random(1),
                  ),
                ),
                banner: const SizedBox(height: 48),
                bannerShown: true,
              ),
            ),
          ),
        );
        await t.pump(const Duration(seconds: 2));
        await t.pump(const Duration(seconds: 2));
        expect(t.takeException(), isNull, reason: 'no overflow');
        expect(find.byType(Mori), findsOneWidget);
        expect(find.byType(BalanceStrip), findsOneWidget);
      });
    }

    testWidgets('the key dialog scrolls at 2x text in a small window', (
      t,
    ) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final c = await pumpReal(t, _Server([http.Response('', 503)]));
      t.view.physicalSize = const Size(480, 360);
      await t.pump();
      await typeKey(t, marker);
      await t.tap(find.text('확인하고 저장'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull, reason: 'no overflow');
      expect(find.text('그래도 저장'), findsOneWidget);
      expect(c.read(openCodeKeyProvider).saved, SavedKey.none);
    });
  });

  testWidgets('OpenCode card: 5시간 outer, 주간 inner, 월간 row, legend in '
      'that order', (t) async {
    t.view.physicalSize = const Size(900, 560);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final snaps = {
      ProviderId.opencodeGo: ProviderSnapshot(
        provider: ProviderId.opencodeGo,
        windows: [
          win('5h', '5시간', 42, duration: const Duration(hours: 5)),
          win('7d', '주간', 18, duration: const Duration(days: 7)),
          win('30d', '월간', 7, duration: const Duration(days: 30)),
        ],
        fetchedAt: fixedNow,
        status: SnapshotStatus.ok,
      ),
    };
    final collectors = [for (final s in snaps.values) FakeCollector(s)];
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
        ],
        child: MaterialApp(
          theme: tokTheme(Brightness.light),
          home: DashboardPage(providers: snaps.keys.toList()),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 2));
    double top(String key) => t.getRect(find.byKey(ValueKey(key))).top;
    expect(top('legend-outer'), lessThan(top('legend-inner')));
    expect(top('legend-inner'), lessThan(top('extra-30d')));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('legend-inner')),
        matching: find.textContaining('주간'),
      ),
      findsOneWidget,
    );
  });

  group('M-1: the tray names every OpenCode window', () {
    test('5시간, 주간 and 월간 within the tooltip limit', () {
      final s = ProviderSnapshot(
        provider: ProviderId.opencodeGo,
        windows: [
          win('30d', '월간', 12, duration: const Duration(days: 30)),
          win('7d', '주간', 55, duration: const Duration(days: 7)),
          win('5h', '5시간', 42, duration: const Duration(hours: 5)),
        ],
        fetchedAt: fixedNow,
        status: SnapshotStatus.ok,
      );
      expect(providerLine(s), 'OpenCode 5시간 42% · 주간 55% · 월간 12%');
      final tip = trayTooltip(
        {...allSnaps(), ProviderId.opencodeGo: s},
        [...limitProviderIdsForTest, ProviderId.opencodeGo],
      );
      expect(tip.length, lessThanOrEqualTo(127));
      expect(tip, contains('월간 12%'));
    });

    test('Claude keeps its two windows (scoped ones stay out)', () {
      expect(providerLine(claudeSnap()), isNot(contains('·  ')));
      expect(
        providerLine(claudeSnap()).split(' · '),
        hasLength(2),
        reason: providerLine(claudeSnap()),
      );
    });
  });

  group('M-3: limits where the key is kept', () {
    test('save refuses a key that is not plausible', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          secretsDirProvider.overrideWithValue(dir.path),
          secretCodecProvider.overrideWithValue(_XorCodec()),
        ],
      );
      addTearDown(c.dispose);
      final n = c.read(openCodeKeyProvider.notifier);
      expect(n.save('with space'), isFalse);
      expect(n.save('x' * 513), isFalse);
      expect(c.read(openCodeKeyFileProvider).exists, isFalse);
      expect(n.save(' $marker '), isTrue);
      expect(c.read(openCodeKeyFileProvider).read().value, marker);
    });

    test('the store and DPAPI refuse oversized input', () {
      final f = SecretFile(dir: dir.path, name: 'k', codec: _XorCodec());
      expect(f.write('x' * (maxSecretBytes + 1)), isFalse);
      expect(f.exists, isFalse);
      if (Platform.isWindows) {
        final codec = DpapiCodec('tokmori-test-a');
        final big = Uint8List(maxSecretBytes + 1);
        expect(codec.protect(big), isNull);
        // A real sealed value, then the same past the sealed size limit
        // (review 2 M-6): DPAPI itself would still open it (it ignores
        // what follows the blob), so only the limit refuses it.
        final sealed = codec.protect(Uint8List.fromList([1, 2, 3]))!;
        expect(codec.unprotect(sealed), [1, 2, 3]);
        final padded = Uint8List(maxSecretBytes + 1024 + 1)..setAll(0, sealed);
        expect(codec.unprotect(padded), isNull);
      }
    });
  });
}

/// Claude, Codex and Gemini: the ring services that are on by default.
const limitProviderIdsForTest = [
  ProviderId.claude,
  ProviderId.codex,
  ProviderId.antigravity,
];
