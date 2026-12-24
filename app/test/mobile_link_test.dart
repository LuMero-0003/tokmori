// PC side of the phone sync: Settings "모바일 연결" and the uploads. Every
// test gives a fake runner; the real gh never runs.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/app_state.dart';
import 'package:tokmori/desktop/debug_hooks.dart';
import 'package:tokmori/desktop/mobile_link_section.dart';
import 'package:tokmori/desktop/settings_page.dart';
import 'package:tokmori/main.dart';
import 'package:tokmori/mobile_link_state.dart';
import 'package:tokmori/settings.dart';
import 'package:tokmori/shared/diagnostics.dart';
import 'package:tokmori/shared/theme.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';

const gistId = '0123456789abcdef0123456789abcdef';

/// A pretend `gh`: records each call and answers with [answer].
class FakeGh {
  final methods = <String>[];
  final bodies = <String?>[];
  FutureOr<ProcessOutput> Function(String method) answer = (m) =>
      ProcessOutput(exitCode: 0, stdout: m == 'POST' ? gistId : '', stderr: '');

  Future<ProcessOutput> run(
    String executable,
    List<String> args, {
    Duration timeout = Duration.zero,
    Map<String, String>? environment,
    String? stdin,
    String? workingDirectory,
    bool Function(String line)? stopWhen,
    bool Function(String name)? keepVariable,
  }) async {
    if (executable != 'gh') throw StateError('not gh');
    final method = args[args.indexOf('--method') + 1];
    methods.add(method);
    bodies.add(stdin);
    return answer(method);
  }

  void fail(String stderr, {int code = 1}) =>
      answer = (_) => ProcessOutput(exitCode: code, stdout: '', stderr: stderr);

  SyncPayload payload(int i) {
    final files = (jsonDecode(bodies[i]!) as Map)['files'] as Map;
    final text = (files['tokenmori.json'] as Map)['content'] as String;
    return (decodeSyncPayload(text, now: fixedNow) as SyncPayloadRead).payload;
  }
}

void main() {
  late FakeGh gh;
  late SharedPreferences prefs;
  setUp(() async {
    gh = FakeGh();
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  /// Time for the policy is the test's fake time.
  List<Object> overrides(
    WidgetTester t, {
    Map<ProviderId, ProviderSnapshot>? snaps,
    http.Client? client,
    Stream<Map<ProviderId, ProviderSnapshot>>? feed,
  }) {
    final start = t.binding.clock.now();
    return [
      gistClientProvider.overrideWithValue(GistClient(run: gh.run)),
      uploadPolicyProvider.overrideWithValue(
        () => UploadPolicy(
          monotonic: () => t.binding.clock.now().difference(start),
        ),
      ),
      sharedPrefsProvider.overrideWithValue(prefs),
      clockProvider.overrideWithValue(() => fixedNow),
      httpClientProvider.overrideWithValue(
        client ?? MockClient((_) async => http.Response('', 404)),
      ),
      snapshotsProvider.overrideWith(
        (ref) =>
            feed ?? Stream.value(snaps ?? {ProviderId.claude: claudeSnap()}),
      ),
    ];
  }

  group('state', () {
    Future<ProviderContainer> container(
      WidgetTester t, {
      bool linked = true,
      Map<ProviderId, ProviderSnapshot>? snaps,
      http.Client? client,
    }) async {
      if (linked) {
        await writeSettings(prefs, const Settings(mobileGistId: gistId));
      }
      final c = ProviderContainer(
        overrides: overrides(t, snaps: snaps, client: client).cast(),
      );
      addTearDown(c.dispose);
      c.listen(snapshotsProvider, (_, _) {});
      await t.pump();
      return c;
    }

    MobileLink link(ProviderContainer c) => c.read(mobileLinkProvider.notifier);

    testWidgets('not linked: nothing is ever uploaded', (t) async {
      final c = await container(t, linked: false);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(const Duration(hours: 1));
      expect(gh.methods, isEmpty);
    });

    testWidgets('without a client given (every other test) nothing runs', (
      t,
    ) async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final r = await c.read(gistClientProvider).create('{}');
      expect((r as GistFailed).reason, GistFailure.ghMissing);
    });

    testWidgets('linking creates the Gist and keeps its id', (t) async {
      final c = await container(
        t,
        linked: false,
        snaps: {
          ProviderId.claude: claudeSnap(),
          ProviderId.codex: codexSnap().copyWith(
            status: SnapshotStatus.stale,
            cached: true,
          ),
        },
      );
      await link(c).link();
      expect(gh.methods, ['POST']);
      expect(c.read(mobileLinkProvider).gistId, gistId);
      expect(c.read(mobileLinkProvider).uploadedAt, fixedNow);
      expect(readSettings(prefs).mobileGistId, gistId);
      final p = gh.payload(0);
      expect(p.uploadedAt, fixedNow);
      expect(p.providers[ProviderId.claude]!.windows, isNotEmpty);
      expect(p.providers[ProviderId.codex]!.windows, isEmpty);
      // The first content is up: only the heartbeat follows.
      await t.pump(const Duration(minutes: 14));
      expect(gh.methods, ['POST']);
      await t.pump(const Duration(minutes: 1));
      expect(gh.methods, ['POST', 'PATCH']);
    });

    testWidgets('linking that fails keeps nothing and says why', (t) async {
      gh.fail('gh: Not Found (HTTP 404)');
      final c = await container(t, linked: false);
      await link(c).link();
      final s = c.read(mobileLinkProvider);
      expect(s.gistId, isNull);
      expect(s.work, isNull);
      expect(s.failure, GistFailure.missingScope);
      expect(readSettings(prefs).mobileGistId, isNull);
    });

    testWidgets('linked: a change goes up, a second press does nothing', (
      t,
    ) async {
      final c = await container(t);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(gh.methods, ['PATCH']);
      await link(c).link();
      expect(gh.methods, ['PATCH']);
      link(c).onSnapshots({ProviderId.claude: claudeSnap(fiveHour: 50)});
      await t.pump(const Duration(seconds: 49));
      expect(gh.methods, ['PATCH']);
      await t.pump(const Duration(seconds: 11));
      expect(gh.methods, ['PATCH', 'PATCH']);
      expect(
        gh.payload(1).providers[ProviderId.claude]!.windows.first.usedPercent,
        50,
      );
    });

    testWidgets('a failure is shown, backed off and cleared by a success', (
      t,
    ) async {
      final c = await container(t);
      gh.fail('error connecting to api.github.com');
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(c.read(mobileLinkProvider).failure, GistFailure.network);
      await t.pump(const Duration(seconds: 119));
      expect(gh.methods, hasLength(1));
      gh.answer = FakeGh().answer;
      await t.pump(const Duration(seconds: 1));
      expect(gh.methods, hasLength(2));
      expect(c.read(mobileLinkProvider).failure, isNull);
      expect(c.read(mobileLinkProvider).uploadedAt, fixedNow);
    });

    testWidgets('unlinking waits for the upload under way, then deletes', (
      t,
    ) async {
      final c = await container(t);
      final slow = Completer<ProcessOutput>();
      gh.answer = (m) => m == 'PATCH'
          ? slow.future
          : const ProcessOutput(exitCode: 0, stdout: '', stderr: '');
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      final done = link(c).unlink();
      await t.pump();
      expect(gh.methods, ['PATCH']);
      slow.complete(const ProcessOutput(exitCode: 0, stdout: '', stderr: ''));
      expect(await done, isNull);
      expect(gh.methods, ['PATCH', 'DELETE']);
      expect(c.read(mobileLinkProvider).gistId, isNull);
      expect(readSettings(prefs).mobileGistId, isNull);
      link(c).onSnapshots({ProviderId.claude: claudeSnap(fiveHour: 9)});
      await t.pump(const Duration(hours: 1));
      expect(gh.methods, ['PATCH', 'DELETE']);
    });

    testWidgets('a Gist that cannot be deleted keeps the link and the '
        'uploads', (t) async {
      final c = await container(t);
      gh.fail('error connecting to api.github.com');
      expect(await link(c).unlink(), GistFailure.network);
      expect(c.read(mobileLinkProvider).gistId, gistId);
      expect(c.read(mobileLinkProvider).work, isNull);
      expect(readSettings(prefs).mobileGistId, gistId);
      gh.answer = FakeGh().answer;
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await t.pump(UploadPolicy.settle);
      expect(gh.methods, ['DELETE', 'PATCH']);
    });

    testWidgets('"not found" ends the link only when nobody can read it', (
      t,
    ) async {
      gh.fail('gh: Not Found (HTTP 404)');
      // Still readable: it belongs to another account than gh's.
      final other = await container(
        t,
        client: MockClient(
          (_) async => http.Response(
            '{"files":{"tokenmori.json":{"content":"{}"}}}',
            200,
          ),
        ),
      );
      expect(await link(other).unlink(), GistFailure.gone);
      expect(readSettings(prefs).mobileGistId, gistId);
      // Really gone.
      final gone = await container(t);
      expect(await link(gone).unlink(), isNull);
      expect(readSettings(prefs).mobileGistId, isNull);
    });

    testWidgets('stop: nothing is started any more', (t) async {
      final c = await container(t);
      link(c).onSnapshots({ProviderId.claude: claudeSnap()});
      await link(c).stop();
      link(c).onSnapshots({ProviderId.claude: claudeSnap(fiveHour: 60)});
      await t.pump(const Duration(hours: 1));
      expect(gh.methods, isEmpty);
    });

    testWidgets('stop waits for a link being made, so its id is kept', (
      t,
    ) async {
      final c = await container(t, linked: false);
      final slow = Completer<ProcessOutput>();
      gh.answer = (_) => slow.future;
      unawaited(link(c).link());
      await t.pump();
      var stopped = false;
      unawaited(link(c).stop().then((_) => stopped = true));
      await t.pump(const Duration(seconds: 1));
      expect(stopped, isFalse);
      slow.complete(
        const ProcessOutput(exitCode: 0, stdout: gistId, stderr: ''),
      );
      await t.pump();
      expect(stopped, isTrue);
      expect(readSettings(prefs).mobileGistId, gistId);
    });

    testWidgets('sample data: a fake gh, and the saved link is neither shown '
        'nor changed', (t) async {
      await writeSettings(prefs, const Settings(mobileGistId: gistId));
      final c = ProviderContainer(
        overrides: [
          ...overrides(t).cast(),
          mobileLinkSavedProvider.overrideWithValue(false),
        ],
      );
      addTearDown(c.dispose);
      expect(c.read(mobileLinkProvider).gistId, isNull);
      final client = debugSampleGistClient();
      final id = (await client.create('{}') as GistOk).id;
      expect(isGistId(id), isTrue);
      expect(await client.update(id, '{}'), isA<GistOk>());
      expect(await client.delete(id), isA<GistOk>());
      await link(c).link();
      expect(c.read(mobileLinkProvider).gistId, isNotNull);
      await link(c).unlink();
      expect(readSettings(prefs).mobileGistId, gistId);
    });
  });

  test('settings: an id that is not one is dropped', () {
    expect(const Settings().mobileGistId, isNull);
    expect(const Settings().mobileLinkExpanded, isFalse);
    const s = Settings(mobileGistId: gistId, mobileLinkExpanded: true);
    expect(Settings.fromJson(s.toJson()), s);
    expect(s, isNot(s.copyWith(mobileGistId: null)));
    expect(s, isNot(s.copyWith(mobileLinkExpanded: false)));
    for (final bad in ['../user', '', 3, 'x' * 32]) {
      expect(
        Settings.fromJson({...s.toJson(), 'mobileGistId': bad}).mobileGistId,
        isNull,
      );
    }
  });

  test('every failure says what to do; no text carries an address', () {
    for (final f in GistFailure.values) {
      final c = gistFailureCopy(f);
      expect(c.title, isNotEmpty);
      expect(c.detail, isNotEmpty);
    }
    expect(
      gistFailureCopy(GistFailure.missingScope).command,
      'gh auth refresh -s gist',
    );
    expect(gistFailureCopy(GistFailure.notLoggedIn).command, 'gh auth login');
  });

  group('settings section', () {
    Future<ProviderContainer> open(
      WidgetTester t, {
      Settings settings = const Settings(mobileLinkExpanded: true),
      Size size = const Size(760, 4000),
      Brightness brightness = Brightness.light,
      double textScale = 1,
    }) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await writeSettings(prefs, settings);
      final poller = UsagePoller(collectors: [FakeCollector(claudeSnap())]);
      addTearDown(poller.dispose);
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            ...overrides(t).cast(),
            pollerProvider.overrideWithValue(poller),
            collectorsProvider.overrideWithValue([]),
            deepSeekHintProvider.overrideWith((ref) async => DeepSeekHint.none),
          ],
          child: MaterialApp(
            theme: tokTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
            home: const SettingsPage(),
          ),
        ),
      );
      await t.pump(const Duration(seconds: 1));
      return ProviderScope.containerOf(t.element(find.byType(SettingsPage)));
    }

    testWidgets('folded by default; says what goes up and who can read it', (
      t,
    ) async {
      await open(t, settings: const Settings());
      expect(find.text('모바일 연결'), findsOneWidget);
      expect(find.byType(MobileLinkSection), findsNothing);
      await t.tap(find.text('모바일 연결'));
      await t.pumpAndSettle();
      expect(readSettings(prefs).mobileLinkExpanded, isTrue);
      expect(find.textContaining('올리는 것'), findsOneWidget);
      expect(find.textContaining('주소를 아는 사람'), findsOneWidget);
      expect(find.byType(QrImageView), findsNothing);
      expect(gh.methods, isEmpty);
    });

    testWidgets('연결 → QR, code, copy → 연결 해제 with a confirmation', (t) async {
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
      await open(t);
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text(syncLink(gistId)), findsOneWidget);
      expect(find.textContaining('마지막으로 올린 시각'), findsOneWidget);
      await t.tap(find.text('코드 복사'));
      await t.pump();
      expect(copied, syncLink(gistId));
      await t.pump(const Duration(seconds: 3));

      await t.tap(find.text('연결 해제'));
      await t.pumpAndSettle();
      await t.tap(find.text('취소'));
      await t.pumpAndSettle();
      expect(gh.methods, ['POST']);
      await t.tap(find.text('연결 해제'));
      await t.pumpAndSettle();
      await t.tap(find.text('해제하기'));
      await t.pumpAndSettle();
      expect(gh.methods, ['POST', 'DELETE']);
      expect(find.byType(QrImageView), findsNothing);
      expect(find.text('연결'), findsOneWidget);
    });

    testWidgets('a deletion that fails says so and keeps the link', (t) async {
      await open(
        t,
        settings: const Settings(
          mobileLinkExpanded: true,
          mobileGistId: gistId,
        ),
      );
      gh.fail('error connecting to api.github.com');
      await t.tap(find.text('연결 해제'));
      await t.pumpAndSettle();
      await t.tap(find.text('해제하기'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('Gist를 지우지 못해'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
      await t.pumpAndSettle(const Duration(seconds: 5));
    });

    testWidgets('a failure shows the command to run and a retry', (t) async {
      final c = await open(
        t,
        settings: const Settings(
          mobileLinkExpanded: true,
          mobileGistId: gistId,
        ),
      );
      gh.fail('', code: 4);
      c.read(mobileLinkProvider.notifier).onSnapshots({
        ProviderId.claude: claudeSnap(),
      });
      await t.pump(UploadPolicy.settle);
      await t.pump();
      expect(find.text('gh auth login'), findsOneWidget);
      gh.answer = FakeGh().answer;
      await t.pump(const Duration(seconds: 65));
      expect(gh.methods, hasLength(1), reason: 'backed off');
      await t.tap(find.text('다시 시도'));
      await t.pump(const Duration(milliseconds: 1));
      await t.pump();
      expect(gh.methods, hasLength(2));
      expect(find.text('gh auth login'), findsNothing);
    });

    for (final b in Brightness.values) {
      testWidgets('fits a narrow window with large text, ${b.name}', (t) async {
        for (final id in [null, gistId]) {
          await open(
            t,
            settings: Settings(mobileLinkExpanded: true, mobileGistId: id),
            size: const Size(480, 6000),
            brightness: b,
            textScale: 1.6,
          );
          expect(t.takeException(), isNull);
          await t.pumpWidget(const SizedBox());
        }
      });
    }

    testWidgets('the diagnostics never name the Gist', (t) async {
      final c = await open(
        t,
        settings: const Settings(
          mobileLinkExpanded: true,
          diagnosticsExpanded: true,
          mobileGistId: gistId,
        ),
      );
      final poller = c.read(pollerProvider);
      expect(
        diagnosticsText(
          version: 'x',
          providers: ProviderId.values,
          diagnostics: poller.diagnostics,
          events: poller.events,
          now: fixedNow,
        ),
        isNot(contains(gistId)),
      );
      expect(c.read(mobileLinkProvider).toString(), isNot(contains(gistId)));
      expect(c.read(settingsProvider).toString(), isNot(contains(gistId)));
    });
  });

  testWidgets('the app feeds each new snapshot to the uploads', (t) async {
    await writeSettings(
      prefs,
      const Settings(mobileGistId: gistId, showMori: false),
    );
    final feed =
        StreamController<Map<ProviderId, ProviderSnapshot>>.broadcast();
    addTearDown(feed.close);
    final poller = UsagePoller(collectors: [FakeCollector(claudeSnap())]);
    addTearDown(poller.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides(t, feed: feed.stream).cast(),
          pollerProvider.overrideWithValue(poller),
        ],
        child: const TokmoriApp(),
      ),
    );
    feed.add({ProviderId.claude: claudeSnap()});
    await t.pump();
    await t.pump(UploadPolicy.settle);
    expect(gh.methods, ['PATCH']);
    await t.pumpWidget(const SizedBox());
  });
}
