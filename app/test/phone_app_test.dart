// The phone app (shared Dart, no plugins): linking, refreshing, states and
// layout. GitHub is a MockClient; nothing goes out.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tokmori/mobile/background_job.dart';
import 'package:tokmori/mobile/home_widget_host.dart';
import 'package:tokmori/mobile/link_page.dart';
import 'package:tokmori/mobile/phone_app.dart';
import 'package:tokmori/mobile/phone_copy.dart';
import 'package:tokmori/mobile/phone_dashboard.dart';
import 'package:tokmori/mobile/phone_mori.dart';
import 'package:tokmori/mobile/phone_state.dart';
import 'package:tokmori/mobile/phone_update.dart';
import 'package:tokmori/mobile/qr_scanner.dart';
import 'package:tokmori/settings.dart' show WidgetPeriod, sharedPrefsProvider;
import 'package:tokmori/shared/bubble_tail.dart';
import 'package:tokmori/shared/clock_state.dart';
import 'package:tokmori/shared/mori.dart';
import 'package:tokmori/shared/mori_lines.dart';
import 'package:tokmori/shared/provider_card.dart';
import 'package:tokmori/shared/usage_ring.dart';
import 'package:tokmori_core/tokmori_core.dart';

import 'support/fixtures.dart';
import 'support/temp_tree.dart';

const gistId = '0123456789abcdef0123456789abcdef';

/// A pretend api.github.com.
class FakeGitHub {
  final asked = <http.BaseRequest>[];

  /// The answer to the question for the latest release.
  http.Response? release;

  /// The files of the release by name, behind a redirect to [fileHost].
  final files = <String, List<int>>{};
  var fileHost = 'release-assets.githubusercontent.com';
  FutureOr<http.Response> Function(http.Request r) answer = (_) =>
      http.Response('', 404);

  late final client = MockClient((r) async {
    asked.add(r);
    if (r.url.path.startsWith('/repos/')) {
      return release ?? http.Response('', 500);
    }
    if (r.url.host == 'github.com') {
      final name = r.url.pathSegments.last;
      return http.Response(
        '',
        302,
        headers: {'location': 'https://$fileHost/$name?sig=x'},
      );
    }
    if (r.url.host == fileHost) {
      final file = files[r.url.pathSegments.last];
      return file == null
          ? http.Response('', 404)
          : http.Response.bytes(file, 200);
    }
    return answer(r);
  });

  void text(String content, {String etag = '"1"'}) => answer = (r) =>
      r.headers['If-None-Match'] == etag
      ? http.Response('', 304)
      : http.Response.bytes(
          utf8.encode(
            jsonEncode({
              'files': {
                syncFileName: {'content': content},
              },
            }),
          ),
          200,
          headers: {
            'content-type': 'application/json; charset=utf-8',
            'etag': etag,
          },
        );

  void status(int code, {Map<String, String> headers = const {}}) =>
      answer = (_) => http.Response('', code, headers: headers);

  void offline() => answer = (_) => throw http.ClientException('offline');
}

class FakeJob implements PhoneJob {
  final calls = <String>[];
  @override
  Future<void> start() async => calls.add('start');
  @override
  Future<void> stop() async => calls.add('stop');
}

class FakeScanner implements QrScanner {
  FakeScanner(this.result);
  final String? result;
  @override
  bool get available => true;
  @override
  Future<String?> scan(BuildContext context) async => result;
}

/// [disk] with [beforeWrite] run between the decision to write and the
/// write, as another engine may; [full] (or [fullFor] a key) refuses it.
class _SlowPrefs extends Fake implements SharedPreferences {
  _SlowPrefs(this.disk);
  final SharedPreferences disk;
  Future<void> Function() beforeWrite = () async {};
  bool full = false;
  Set<String>? fullFor;

  bool _refuses(String key) => fullFor?.contains(key) ?? full;

  @override
  Future<void> reload() => disk.reload();
  @override
  bool containsKey(String key) => disk.containsKey(key);
  @override
  Object? get(String key) => disk.get(key);
  @override
  String? getString(String key) => disk.getString(key);
  @override
  Future<bool> setString(String key, String value) async {
    final run = beforeWrite;
    await run();
    return _refuses(key) ? false : disk.setString(key, value);
  }

  @override
  Future<bool> remove(String key) async =>
      _refuses(key) ? false : disk.remove(key);
}

String payload({
  Iterable<ProviderSnapshot>? snaps,
  Duration ago = const Duration(minutes: 3),
}) => SyncPayload.of(
  snaps ?? [claudeSnap(), codexSnap(), agySnap()],
  uploadedAt: fixedNow.subtract(ago),
).encode();

Future<bool> loadFonts() async {
  const w = r'C:\Windows\Fonts\';
  final icons = File(
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}'
    r'\material_fonts\materialicons-regular.otf',
  );
  final files = {
    'Roboto': ['${w}segoeui.ttf', '${w}segoeuib.ttf'],
    'Segoe UI': ['${w}segoeui.ttf', '${w}segoeuib.ttf'],
    'Malgun Gothic': ['${w}malgun.ttf', '${w}malgunbd.ttf'],
    if (icons.existsSync()) 'MaterialIcons': [icons.path],
  };
  if (!files.values.expand((f) => f).every((f) => File(f).existsSync())) {
    return false;
  }
  for (final e in files.entries) {
    final l = FontLoader(e.key);
    for (final f in e.value) {
      l.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
    }
    await l.load();
  }
  return true;
}

void main() {
  late FakeGitHub github;
  late SharedPreferences prefs;
  late DateTime now;
  late FakeJob job;
  var version = '0.4.0';
  PhoneContent? widgetShows;
  void Function()? onWidget;
  var realFonts = false;
  setUpAll(() async => realFonts = await loadFonts());
  setUp(() async {
    github = FakeGitHub();
    now = fixedNow;
    job = FakeJob();
    version = '0.4.0';
    widgetShows = null;
    onWidget = null;
    // Asked for the latest release just now, except in its own tests.
    SharedPreferences.setMockInitialValues({
      phoneUpdateKey: jsonEncode({
        'checkedAt': now.toIso8601String(),
        'latest': null,
      }),
    });
    prefs = await SharedPreferences.getInstance();
  });

  /// Linked by an earlier run, which last asked long ago.
  Future<void> linked([String? content]) async {
    await prefs.setString(phoneLinkKey, '{"id":"$gistId","generation":7}');
    await prefs.remove(phoneRequestsKey);
    if (content == null) {
      await prefs.remove(phonePayloadKey);
    } else {
      await prefs.setString(
        phonePayloadKey,
        jsonEncode({'id': gistId, 'generation': 7, 'payload': content}),
      );
    }
  }

  PhoneSync sync() => PhoneSync(
    prefs: prefs,
    reader: GistReader(client: github.client, clock: () => now),
    clock: () => now,
  );
  String? savedPayload() {
    final link = sync().link;
    return link == null ? null : sync().content(link).payload?.encode();
  }

  final shot = GlobalKey();
  Future<ProviderContainer> open(
    WidgetTester t, {
    Size size = const Size(360, 800),
    double dpr = 1,
    double textScale = 1,
    QrScanner scanner = const NoQrScanner(),
    SharedPreferences? store,
  }) async {
    t.view.physicalSize = size * dpr;
    t.view.devicePixelRatio = dpr;
    t.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    await t.pumpWidget(
      RepaintBoundary(
        key: shot,
        child: ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(store ?? prefs),
            httpClientProvider.overrideWithValue(github.client),
            clockProvider.overrideWithValue(() => now),
            qrScannerProvider.overrideWithValue(scanner),
            phoneVersionProvider.overrideWith((ref) async => version),
            phoneJobProvider.overrideWithValue(job),
            homeWidgetProvider.overrideWithValue((sync, settings) async {
              final link = sync?.link;
              widgetShows = link == null ? null : sync!.content(link);
              onWidget?.call();
            }),
          ],
          child: const TokmoriPhoneApp(),
        ),
      ),
    );
    await t.pumpAndSettle();
    return ProviderScope.containerOf(t.element(find.byType(MaterialApp)));
  }

  group('linking', () {
    testWidgets('first run asks for the code; a good one opens the cards', (
      t,
    ) async {
      github.text(payload());
      await open(t);
      expect(find.byType(PhoneLinkPage), findsOneWidget);
      expect(github.asked, isEmpty);
      expect(find.text('QR 코드 찍기'), findsNothing);
      await t.enterText(find.byType(TextField), syncLink(gistId));
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.byType(PhoneDashboard), findsOneWidget);
      expect(find.text('3분 전 갱신'), findsOneWidget);
      expect(sync().link!.gistId, gistId);
      expect(savedPayload(), payload());
      expect(prefs.getKeys(), {
        phoneLinkKey,
        phonePayloadKey,
        phoneRequestsKey,
        phoneUpdateKey,
      });
    });

    testWidgets('text that is no code is refused without a request', (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), 'https://example.com');
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.textContaining('코드 형식'), findsOneWidget);
      expect(github.asked, isEmpty);
    });

    testWidgets('a dead code or no connection links nothing', (t) async {
      await open(t);
      await t.enterText(find.byType(TextField), gistId);
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.textContaining('이 코드의 연결을 찾지 못했어요'), findsOneWidget);
      github.offline();
      await t.tap(find.text('연결'));
      await t.pumpAndSettle();
      expect(find.textContaining('인터넷'), findsOneWidget);
      expect(prefs.getKeys(), {phoneRequestsKey, phoneUpdateKey});
    });

    testWidgets('a scanner, when there is one, links by itself', (t) async {
      github.text(payload());
      await open(t, scanner: FakeScanner(syncLink(gistId)));
      await t.tap(find.text('QR 코드 찍기'));
      await t.pumpAndSettle();
      expect(find.byType(PhoneDashboard), findsOneWidget);
    });

    testWidgets('unlinking forgets the link and the values', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      await t.tap(find.byTooltip('설정'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.text('연결 해제'), 200);
      await t.pumpAndSettle();
      await t.tap(find.text('연결 해제'));
      await t.pumpAndSettle();
      await t.tap(find.text('해제하기'));
      await t.pumpAndSettle();
      expect(find.byType(PhoneLinkPage), findsOneWidget);
      expect(prefs.getString(phoneLinkKey), isNull);
      expect(prefs.getString(phonePayloadKey), isNull);
    });

    testWidgets('a damaged saved link counts as none', (t) async {
      await linked(payload());
      await prefs.setString(phoneLinkKey, '{"id":"../user","generation":7}');
      await open(t);
      expect(find.byType(PhoneLinkPage), findsOneWidget);
      expect(github.asked, isEmpty);
    });
  });

  group('refreshing', () {
    testWidgets('at start, by pulling, and while open; asks with the etag', (
      t,
    ) async {
      await linked();
      github.text(payload());
      final c = await open(t);
      expect(github.asked, hasLength(1));
      github.text(payload(snaps: [claudeSnap(fiveHour: 77)]), etag: '"2"');
      await t.drag(find.byType(ListView), const Offset(0, 400));
      await t.pumpAndSettle();
      expect(github.asked, hasLength(2));
      expect(github.asked[1].headers['If-None-Match'], '"1"');
      expect(find.text('77%'), findsWidgets);
      // Open for a while: asked again, unchanged.
      now = now.add(phoneRefreshEvery);
      await t.pump(NowTicker.period);
      await t.pumpAndSettle();
      expect(github.asked, hasLength(3));
      expect(github.asked[2].headers['If-None-Match'], '"2"');
      expect(c.read(phoneLinkProvider).problem, isNull);
      expect(find.text('77%'), findsWidgets);
      // In the background: nothing.
      c.read(appVisibleProvider.notifier).set(false);
      now = now.add(const Duration(hours: 1));
      await t.pump(const Duration(hours: 1));
      expect(github.asked, hasLength(3));
      c.read(appVisibleProvider.notifier).set(true);
      await t.pumpAndSettle();
      expect(github.asked, hasLength(4));
    });

    testWidgets('offline: the last values stay, with a note', (t) async {
      await linked(payload());
      github.offline();
      await open(t);
      expect(find.byType(ProviderCard), findsWidgets);
      expect(find.text('42%'), findsWidgets);
      expect(find.textContaining('인터넷'), findsOneWidget);
    });

    testWidgets('rate limited: no request until GitHub allows one', (t) async {
      await linked(payload());
      github.status(403, headers: {'retry-after': '1200'});
      final c = await open(t);
      expect(find.textContaining('잠시 제한'), findsOneWidget);
      expect(find.text('42%'), findsWidgets);
      github.text(payload());
      now = now.add(const Duration(minutes: 19));
      await c.read(phoneLinkProvider.notifier).refresh();
      expect(github.asked, hasLength(1));
      now = now.add(const Duration(minutes: 1));
      await c.read(phoneLinkProvider.notifier).refresh();
      await t.pumpAndSettle();
      expect(github.asked, hasLength(2));
      expect(find.textContaining('잠시 제한'), findsNothing);
    });

    testWidgets('gone: says so and offers to link again; the link is kept '
        'until then', (t) async {
      await linked(payload());
      github.status(404);
      await open(t);
      expect(find.text('연결이 끊어졌어요'), findsOneWidget);
      expect(find.byType(ProviderCard), findsNothing);
      expect(sync().link!.gistId, gistId);
      await t.tap(find.text('다시 연결하기'));
      await t.pumpAndSettle();
      expect(find.byType(PhoneLinkPage), findsOneWidget);
      expect(prefs.getKeys(), {phoneRequestsKey, phoneUpdateKey});
    });

    testWidgets('a newer format asks for an update, also after a 304', (
      t,
    ) async {
      await linked(payload());
      github.text('{"version":2}');
      final c = await open(t);
      expect(find.text('앱을 업데이트하세요'), findsOneWidget);
      expect(find.text('42%'), findsWidgets, reason: 'last values kept');
      expect(savedPayload(), payload());
      await c.read(phoneLinkProvider.notifier).refresh();
      await t.pumpAndSettle();
      expect(github.asked.last.headers['If-None-Match'], '"1"');
      expect(find.text('앱을 업데이트하세요'), findsOneWidget);
    });

    testWidgets('an unreadable file changes nothing', (t) async {
      await linked(payload());
      github.text('{{{');
      await open(t);
      expect(find.text('42%'), findsWidgets);
      expect(find.textContaining('읽지 못했어요'), findsOneWidget);
      expect(savedPayload(), payload());
    });

    testWidgets('an answer after unlinking is dropped', (t) async {
      await linked(payload());
      github.text(payload());
      final c = await open(t);
      final slow = Completer<http.Response>();
      github.answer = (_) => slow.future;
      final done = c.read(phoneLinkProvider.notifier).refresh();
      await c.read(phoneLinkProvider.notifier).unlink();
      slow.complete(http.Response('', 404));
      await done;
      await t.pumpAndSettle();
      expect(c.read(phoneLinkProvider).link, isNull);
      expect(c.read(phoneLinkProvider).problem, isNull);
      expect(prefs.getKeys(), {phoneRequestsKey, phoneUpdateKey});
    });

    testWidgets('an answer to the link before is not taken for the new one, '
        'even to the same Gist', (t) async {
      await linked(payload());
      github.text(payload());
      final c = await open(t);
      final notifier = c.read(phoneLinkProvider.notifier);
      final slow = Completer<http.Response>();
      github.answer = (_) => slow.future;
      final old = notifier.refresh();
      await notifier.unlink();
      github.text(payload(snaps: [claudeSnap(fiveHour: 9)]));
      expect(await notifier.link(gistId), isNull);
      slow.complete(http.Response('', 404));
      await old;
      await t.pumpAndSettle();
      expect(c.read(phoneLinkProvider).problem, isNull);
      expect(c.read(phoneLinkProvider).busy, isFalse);
      expect(find.text('9%'), findsWidgets);
      expect(savedPayload(), payload(snaps: [claudeSnap(fiveHour: 9)]));
    });

    testWidgets('unlinking while a code is tried links nothing', (t) async {
      final c = await open(t);
      final slow = Completer<http.Response>();
      github.answer = (_) => slow.future;
      final done = c.read(phoneLinkProvider.notifier).link(gistId);
      await c.read(phoneLinkProvider.notifier).unlink();
      github.text(payload());
      slow.complete(await github.client.get(Uri.https('x')));
      await done;
      expect(c.read(phoneLinkProvider).link, isNull);
      expect(sync().link, isNull);
    });

    testWidgets('back on screen: what the background job read is there', (
      t,
    ) async {
      void go(List<AppLifecycleState> states) {
        for (final s in states) {
          t.binding.handleAppLifecycleStateChanged(s);
        }
      }

      await linked(payload());
      github.text(payload());
      final c = await open(t);
      expect(github.asked, hasLength(1));
      go([
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      expect(c.read(appVisibleProvider), isFalse);
      now = now.add(const Duration(minutes: 15));
      await t.pump(const Duration(minutes: 15));
      expect(github.asked, hasLength(1));
      github.text(payload(snaps: [claudeSnap(fiveHour: 66)]), etag: '"2"');
      await sync().refresh(sync().link!);
      expect(github.asked, hasLength(2));
      expect(github.asked[1].headers['If-None-Match'], '"1"');
      now = now.add(const Duration(minutes: 1));
      go([
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await t.pumpAndSettle();
      expect(find.text('66%'), findsWidgets);
      expect(github.asked, hasLength(2), reason: 'asked a minute ago');
    });

    test('one budget for everything that asks, also across restarts', () async {
      github.text(payload());
      await linked(payload());
      var allowed = 0;
      for (var i = 0; i < 59; i++) {
        now = now.add(const Duration(minutes: 1));
        // The app, the job, linking: each its own object.
        final before = github.asked.length;
        if (i.isEven) {
          await sync().refresh(sync().link!);
        } else {
          await sync().linkTo(gistId);
        }
        allowed += github.asked.length - before;
      }
      expect(allowed, PhoneSync.requestsPerHour);
      expect(await sync().linkTo(gistId), PhoneProblem.rateLimited);
      expect(await sync().reserveRequest(), isFalse);
      now = now.add(const Duration(minutes: 5));
      expect(await sync().reserveRequest(), isTrue);
    });

    test(
      'a rate limit is kept; a clock put back does not stretch it',
      () async {
        await linked(payload());
        github.status(403, headers: {'retry-after': '1200'});
        await sync().refresh(sync().link!);
        github.text(payload());
        now = now.add(const Duration(minutes: 19));
        final r = await sync().refresh(sync().link!);
        expect(r!.$2, PhoneProblem.rateLimited);
        expect(github.asked, hasLength(1));
        now = now.subtract(const Duration(days: 3));
        expect(await sync().reserveRequest(), isTrue);
      },
    );

    test('the etag is only used for content that is there', () async {
      Future<String?> asked(Map<String, Object> content) async {
        await linked();
        await prefs.setString(
          phonePayloadKey,
          jsonEncode({
            'id': gistId,
            'generation': 7,
            'etag': '"1"',
            ...content,
          }),
        );
        github.text('{"version":2}');
        await sync().refresh(sync().link!);
        return github.asked.last.headers['If-None-Match'];
      }

      expect(await asked({'payload': payload()}), '"1"');
      expect(await asked({'problem': 'newer'}), '"1"');
      expect(await asked({}), isNull);
      expect(await asked({'payload': '{{{'}), isNull);
      expect(await asked({'payload': payload(), 'generation': 8}), isNull);
      expect(await asked({'payload': payload(), 'id': 'f' * 32}), isNull);
    });

    test('one engine: two at once do not both get the last request', () async {
      await linked(payload());
      for (var i = 1; i < PhoneSync.requestsPerHour; i++) {
        expect(await sync().reserveRequest(), isTrue);
      }
      final s = sync();
      expect(
        await Future.wait([s.reserveRequest(), s.reserveRequest()]),
        unorderedEquals([true, false]),
      );
    });

    group('the app and the background job, each an engine of its own', () {
      late SharedPreferences jobPrefs;
      late PhoneSync job;

      /// Another instance with a cache of its own, on the same disk.
      Future<void> startJob() async {
        SharedPreferences.resetStatic();
        jobPrefs = await SharedPreferences.getInstance();
        expect(identical(jobPrefs, prefs), isFalse);
        job = PhoneSync(
          prefs: jobPrefs,
          reader: GistReader(client: github.client, clock: () => now),
          clock: () => now,
        );
      }

      test('requests and waits of both count', () async {
        await linked(payload());
        await startJob();
        for (var i = 0; i < PhoneSync.requestsPerHour; i++) {
          expect(await (i.isEven ? job : sync()).reserveRequest(), isTrue);
        }
        expect(await job.reserveRequest(), isFalse);
        expect(await sync().reserveRequest(), isFalse);
        now = now.add(const Duration(hours: 1));
        await job.block(const Duration(minutes: 20));
        await sync().block(const Duration(minutes: 5));
        now = now.add(const Duration(minutes: 19));
        expect(await sync().reserveRequest(), isFalse, reason: 'the longer');
        now = now.add(const Duration(minutes: 1));
        expect(await sync().reserveRequest(), isTrue);
      });

      test('noting a request takes no wait away', () async {
        await linked(payload());
        await startJob();
        final slow = _SlowPrefs(prefs);
        final app = PhoneSync(
          prefs: slow,
          reader: GistReader(client: github.client, clock: () => now),
          clock: () => now,
        );
        // The app has looked, and writes only after the job was told to wait.
        slow.beforeWrite = () => job.block(const Duration(minutes: 20));
        expect(await app.reserveRequest(), isTrue);
        expect(await app.reserveRequest(), isFalse);
      });

      for (final (name, act) in <(String, Future<void> Function())>[
        ('unlinking', () => sync().unlink()),
        (
          'linking anew',
          () async {
            github.text(payload(ago: Duration.zero), etag: '"2"');
            expect(await sync().linkTo(gistId), isNull);
          },
        ),
      ]) {
        test('$name while the job waits for an answer drops it', () async {
          await linked(payload(ago: const Duration(minutes: 9)));
          await startJob();
          final asked = Completer<void>();
          final answer = Completer<http.Response>();
          github.answer = (_) {
            asked.complete();
            return answer.future;
          };
          final reading = job.refresh(job.link!);
          await asked.future;
          await act();
          final before = prefs.getString(phonePayloadKey);
          answer.complete(
            http.Response.bytes(
              utf8.encode(
                jsonEncode({
                  'files': {
                    syncFileName: {'content': payload()},
                  },
                }),
              ),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            ),
          );
          expect(await reading, isNull);
          await prefs.reload();
          expect(prefs.getString(phonePayloadKey), before);
        });
      }

      test('an answer written too late counts for nothing', () async {
        await linked(payload(ago: const Duration(minutes: 9)));
        await startJob();
        github.text(payload());
        final slow = _SlowPrefs(jobPrefs);
        final late = PhoneSync(
          prefs: slow,
          reader: GistReader(client: github.client, clock: () => now),
          clock: () => now,
        );
        // The first write notes the request, the second is the answer.
        var writes = 0;
        slow.beforeWrite = () async {
          if (++writes == 2) await sync().linkTo('f' * 32);
        };
        await late.refresh(late.link!);
        await prefs.reload();
        expect(sync().link!.gistId, 'f' * 32);
        expect(savedPayload(), isNull);
      });
    });

    test('a phone that stores nothing: said, and no request unnoted', () async {
      await linked(payload(ago: const Duration(minutes: 9)));
      github.text(payload());
      final slow = _SlowPrefs(prefs)..full = true;
      final s = PhoneSync(
        prefs: slow,
        reader: GistReader(client: github.client, clock: () => now),
        clock: () => now,
      );
      expect((await s.refresh(s.link!))!.$2, PhoneProblem.unsaved);
      expect(github.asked, isEmpty);
      expect(await s.unlink(), isFalse);
      expect(s.link, isNotNull);
      slow.fullFor = {phonePayloadKey};
      final r = await s.refresh(s.link!);
      expect(r!.$1.payload!.encode(), payload());
      expect(r.$2, PhoneProblem.unsaved);
      expect(await s.linkTo(gistId), PhoneProblem.unsaved);
      expect(s.link!.generation, 7);
    });
  });

  group('a newer app', () {
    const apkName = 'tokenmori-0.5.0-android.apk';
    final apkBytes = List.generate(5000, (i) => i % 251);

    /// The release [tag] with the phone app [apk], if any, whose [digest] is
    /// in the list of checksums, if there is a list.
    void release(
      String tag, {
      String? apk = apkName,
      bool sums = true,
      String? digest,
    }) {
      github.files
        ..clear()
        ..['tokenmori-0.5.0-windows-x64.zip'] = [1, 2, 3];
      if (apk != null) github.files[apk] = apkBytes;
      if (sums) {
        github.files['SHA256SUMS.txt'] = utf8.encode(
          '${'a' * 64}  tokenmori-0.5.0-windows-x64.zip\n'
          '${digest ?? sha256.convert(apkBytes)}  $apk\n',
        );
      }
      github.release = http.Response(
        jsonEncode({
          'tag_name': tag,
          'assets': [
            for (final f in github.files.entries)
              {
                'name': f.key,
                'browser_download_url':
                    'https://github.com/LuMero-0003/tokmori/releases/download/'
                    '$tag/${f.key}',
                'size': f.value.length,
              },
          ],
        }),
        200,
      );
    }

    // Android's side.
    late List<String> native;
    late File file;
    late bool allowed;
    late bool allowedAfterwards;
    late Future<String> Function() installer;
    List<int>? handedOver;
    Object? handedSum;
    String? beginFails;
    Iterable<http.BaseRequest> checks() =>
        github.asked.where((r) => r.url.path.startsWith('/repos/'));

    setUp(() async {
      await prefs.remove(phoneUpdateKey);
      await linked(payload());
      github.text(payload());
      native = [];
      allowed = allowedAfterwards = true;
      installer = () async => 'aborted';
      handedOver = handedSum = beginFails = null;
      final folder = Directory.systemTemp.createTempSync('tokmori_apk');
      addTearDown(() => deleteTempTree(folder));
      file = File('${folder.path}${Platform.pathSeparator}update.apk');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const channel = MethodChannel('tokmori/phone');
      messenger.setMockMethodCallHandler(channel, (c) async {
        final args = c.arguments;
        native.add(
          [c.method, ?(args is Map ? args['version'] : args)].join(' '),
        );
        switch (c.method) {
          case 'mayInstallApps':
            return allowed;
          case 'askToInstallApps':
            return allowed = allowedAfterwards;
          case 'beginUpdate':
            if (beginFails case final code?) {
              throw PlatformException(code: code);
            }
            return (file..createSync()).path;
          case 'endUpdate':
            if (file.existsSync()) file.deleteSync();
          case 'installUpdate':
            handedSum = (args as Map)['sha256'];
            handedOver = file.readAsBytesSync();
            return installer();
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    });

    Future<ProviderContainer> openSettings(WidgetTester t) async {
      final c = await open(t);
      await t.tap(find.byTooltip('설정'));
      await t.pumpAndSettle();
      return c;
    }

    /// The end of a download's stream is a real event, which the fake time
    /// of a widget test does not bring about.
    Future<void> settle(WidgetTester t) async {
      final c = ProviderScope.containerOf(t.element(find.byType(MaterialApp)));
      for (var i = 0; i < 50; i++) {
        await t.pump(const Duration(milliseconds: 50));
        if (!c.read(phoneUpdateProvider).busy) break;
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      await t.pumpAndSettle();
    }

    Future<void> press(WidgetTester t, String label) async {
      await t.ensureVisible(find.text(label));
      await t.pumpAndSettle();
      await t.tap(find.text(label));
      await settle(t);
    }

    testWidgets('is told of, once a day asked for', (t) async {
      release('v0.5.0');
      await open(t);
      expect(
        checks().single.url.toString(),
        'https://api.github.com/repos/LuMero-0003/tokmori/releases/latest',
      );
      expect(find.text('새 버전이 있어요 (0.5.0)'), findsOneWidget);
      expect(native, isEmpty);
      await t.tap(find.text('GitHub에서 보기'));
      expect(native, ['openReleasePage']);
      // The next start of the day knows it without asking.
      await t.pumpWidget(const SizedBox());
      now = now.add(const Duration(hours: 23));
      await open(t);
      expect(find.text('새 버전이 있어요 (0.5.0)'), findsOneWidget);
      expect(checks(), hasLength(1));
      // Installed.
      await t.pumpWidget(const SizedBox());
      version = '0.5.0';
      now = now.add(const Duration(hours: 1));
      await open(t);
      expect(find.textContaining('새 버전'), findsNothing);
      expect(checks(), hasLength(2));
    });

    testWidgets('the notice downloads, checks and installs it', (t) async {
      release('v0.5.0');
      await open(t);
      await press(t, '새 버전이 있어요 (0.5.0)');
      expect(native, [
        'beginUpdate',
        'mayInstallApps',
        'installUpdate 0.5.0',
        'endUpdate',
      ]);
      expect(handedOver, apkBytes);
      expect(handedSum, '${sha256.convert(apkBytes)}');
      expect(file.existsSync(), isFalse);
      expect(find.text('설치를 취소했어요'), findsOneWidget);
    });

    testWidgets('one of an earlier run is looked up again first', (t) async {
      await prefs.setString(
        phoneUpdateKey,
        jsonEncode({
          'checkedAt': now.toIso8601String(),
          'answeredAt': now.toIso8601String(),
          'latest': '0.5.0',
        }),
      );
      await open(t);
      expect(checks(), isEmpty);
      github.release = http.Response('', 500);
      await press(t, '새 버전이 있어요 (0.5.0)');
      expect(find.text('업데이트 서버에 문제가 있어 확인하지 못했어요'), findsOneWidget);
      expect(native, isEmpty);
      release('v0.5.0');
      await press(t, '새 버전이 있어요 (0.5.0)');
      expect(checks(), hasLength(2));
      expect(native, contains('installUpdate 0.5.0'));
    });

    testWidgets('the settings check when asked, whatever the day', (t) async {
      release('v0.4.0', apk: 'tokenmori-0.4.0-android.apk');
      await openSettings(t);
      expect(checks(), hasLength(1));
      expect(find.text('현재 버전 0.4.0'), findsOneWidget);
      expect(find.text('최신 버전이에요 · 방금 확인'), findsOneWidget);
      expect(find.text('GitHub에서 보기'), findsNothing);
      now = now.add(const Duration(minutes: 5));
      github.release = http.Response('', 500);
      await press(t, '업데이트 확인');
      await t.pump(const Duration(minutes: 1));
      expect(checks(), hasLength(2));
      expect(
        find.text('업데이트 서버에 문제가 있어 확인하지 못했어요 · 마지막 확인 5분 전'),
        findsOneWidget,
      );
      release('v0.5.0');
      await press(t, '업데이트 확인');
      expect(find.text('새 버전이 있어요 (0.5.0)'), findsOneWidget);
      expect(find.text('업데이트 하기'), findsOneWidget);
      expect(find.text('업데이트 확인'), findsNothing);
      await press(t, 'GitHub에서 보기');
      expect(native, ['openReleasePage']);
    });

    testWidgets('a check asked for waits out a rate limit and the budget', (
      t,
    ) async {
      github.release = http.Response('', 429, headers: {'retry-after': '600'});
      await openSettings(t);
      now = now.add(const Duration(minutes: 9));
      await press(t, '업데이트 확인');
      expect(checks(), hasLength(1));
      expect(find.text('확인 요청이 잠시 제한돼 확인하지 못했어요'), findsOneWidget);
      release('v0.4.0', apk: 'tokenmori-0.4.0-android.apk');
      now = now.add(const Duration(minutes: 1));
      var before = 1;
      for (var i = 0; i < 100; i++) {
        await press(t, '업데이트 확인');
        if (checks().length == before) break;
        before = checks().length;
      }
      expect(before, inInclusiveRange(2, 60));
      expect(find.textContaining('확인 요청이 잠시 제한돼'), findsOneWidget);
    });

    testWidgets('shows how far the download is, then the installation', (
      t,
    ) async {
      release('v0.5.0');
      final done = Completer<String>();
      installer = () => done.future;
      final c = await openSettings(t);
      final seen = <int>{};
      c.listen(phoneUpdateProvider, (_, s) {
        if (s.progress case final p?) seen.add((p * 100).round());
      });
      await t.ensureVisible(find.text('업데이트 하기'));
      await t.pumpAndSettle();
      await t.tap(find.text('업데이트 하기'));
      for (var i = 0; i < 20; i++) {
        await t.pump(const Duration(milliseconds: 50));
        await t.runAsync(() => Future<void>.delayed(Duration.zero));
      }
      expect(seen, containsAll([0, 100]));
      expect(find.text('설치 중'), findsOneWidget);
      expect(find.text('설치가 끝나면 앱이 닫혀요. 다시 열어 주세요'), findsOneWidget);
      done.complete('aborted');
      await t.pumpAndSettle();
      expect(find.text('설치를 취소했어요'), findsOneWidget);
      expect(find.text('업데이트 하기'), findsOneWidget);
    });

    testWidgets('a wrong checksum: not handed over, and deleted', (t) async {
      release('v0.5.0', digest: 'b' * 64);
      await openSettings(t);
      await press(t, '업데이트 하기');
      expect(find.text('업데이트 파일 검증에 실패해서 설치를 취소했어요'), findsOneWidget);
      expect(native, ['beginUpdate', 'mayInstallApps', 'endUpdate']);
      expect(file.existsSync(), isFalse);
    });

    testWidgets('a redirect to another host: nothing is asked there', (
      t,
    ) async {
      release('v0.5.0');
      github.fileHost = 'example.com';
      await openSettings(t);
      await press(t, '업데이트 하기');
      expect(find.text('허용되지 않은 주소로 연결돼서 업데이트를 취소했어요'), findsOneWidget);
      expect(github.asked.where((r) => r.url.host == 'example.com'), isEmpty);
      expect(native, ['beginUpdate', 'mayInstallApps', 'endUpdate']);
    });

    testWidgets('one without checksums is not offered yet', (t) async {
      release('v0.5.0', sums: false);
      await openSettings(t);
      expect(find.text('새 버전 파일이 아직 준비되지 않아 확인하지 못했어요'), findsOneWidget);
      expect(find.text('업데이트 하기'), findsNothing);
    });

    testWidgets('without leave to install: explains, asks, goes on', (t) async {
      release('v0.5.0');
      allowed = false;
      await openSettings(t);
      // Its button turns while the question is open.
      Future<void> ask() async {
        await t.ensureVisible(find.text('업데이트 하기'));
        await t.pumpAndSettle();
        await t.tap(find.text('업데이트 하기'));
        for (var i = 0; i < 10; i++) {
          await t.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('설치를 허용해 주세요'), findsOneWidget);
      }

      Future<void> answer(String label) async {
        await t.tap(find.text(label));
        await settle(t);
      }

      await ask();
      await answer('취소');
      expect(native, ['beginUpdate', 'mayInstallApps', 'endUpdate']);
      expect(find.text('업데이트 하기'), findsOneWidget);
      expect(find.text('새 버전이 있어요 (0.5.0)'), findsOneWidget);
      // Came back without it.
      allowedAfterwards = false;
      await ask();
      await answer('설정 열기');
      expect(find.text('이 앱의 설치를 허용해야 업데이트할 수 있어요'), findsOneWidget);
      expect(github.asked.where((r) => r.url.host == 'github.com'), isEmpty);
      expect(file.existsSync(), isFalse);
      allowedAfterwards = true;
      native.clear();
      await ask();
      await answer('설정 열기');
      expect(native, [
        'beginUpdate',
        'mayInstallApps',
        'askToInstallApps',
        'installUpdate 0.5.0',
        'endUpdate',
      ]);
    });

    testWidgets(
      'review 0.4.1 #11: one update at a time, from its question on',
      (t) async {
        release('v0.5.0');
        final c = await open(t);
        final asked = Completer<InstallLeave>();
        var questions = 0;
        Future<InstallLeave> leave() {
          questions++;
          return asked.future;
        }

        final update = c.read(phoneUpdateProvider.notifier);
        final first = update.install(leave);
        await t.pump();
        expect(c.read(phoneUpdateProvider).busy, isTrue);
        await update.install(leave);
        await update.checkNow();
        expect(questions, 1);
        asked.complete(InstallLeave.notNow);
        await first;
        expect(native, ['beginUpdate', 'endUpdate']);
        expect(c.read(phoneUpdateProvider).busy, isFalse);
        await t.pumpAndSettle();
      },
    );

    for (final (code, text) in [
      ('busy', '이미 업데이트하는 중이에요'),
      ('no_file', '업데이트를 시작하지 못했어요'),
    ]) {
      testWidgets('review 0.4.1 #11: not begun ($code) is told', (t) async {
        release('v0.5.0');
        beginFails = code;
        await openSettings(t);
        await press(t, '업데이트 하기');
        expect(find.text(text), findsOneWidget);
        // Not of ours: another update's is not ended.
        expect(native, ['beginUpdate']);
      });
    }

    for (final (word, text) in [
      ('signer', '받은 파일의 서명이 이 앱과 달라서 취소했어요'),
      ('package', '받은 파일이 토큰모리가 아니라서 취소했어요'),
      ('changed', '받은 파일이 확인한 것과 달라져서 취소했어요'),
      ('version', '받은 파일의 버전이 릴리스와 달라서 취소했어요'),
      ('unreadable', '받은 파일이 설치 파일이 아니라서 취소했어요'),
      ('blocked', '휴대폰이 설치를 막았어요. 보안 설정을 확인해 주세요'),
      ('storage', '저장 공간이 부족해서 설치하지 못했어요'),
      ('failed', '설치하지 못했어요'),
    ]) {
      testWidgets('not installed ($word): says why', (t) async {
        release('v0.5.0');
        installer = () async => word;
        await openSettings(t);
        await press(t, '업데이트 하기');
        expect(find.text(text), findsOneWidget);
        expect(file.existsSync(), isFalse);
      });
    }

    testWidgets("Samsung's Auto Blocker is named once there is an update", (
      t,
    ) async {
      const help = '갤럭시에서 설치가 막히면 설정 → 보안 및 개인정보 보호 → 보안 위험 자동 차단을 잠시 꺼 주세요.';
      await openSettings(t);
      expect(find.text(help), findsNothing);
      release('v0.5.0');
      await press(t, '업데이트 확인');
      expect(find.text(help), findsOneWidget);
    });

    testWidgets('the section fits a small phone with large text', (t) async {
      release('v0.5.0');
      await open(t, size: const Size(360, 640), textScale: 2);
      await t.tap(find.byTooltip('설정'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.text('업데이트 하기'), 200);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      await press(t, '업데이트 하기');
      expect(t.takeException(), isNull);
      expect(find.text('설치를 취소했어요'), findsOneWidget);
    });

    testWidgets('a release without the phone app is none', (t) async {
      release('v0.5.0', apk: null);
      await open(t);
      expect(checks(), hasLength(1));
      expect(find.textContaining('새 버전'), findsNothing);
    });

    testWidgets('a rate limit there holds back the Gist too', (t) async {
      github.release = http.Response('', 429, headers: {'retry-after': '600'});
      final c = await open(t);
      expect(checks(), hasLength(1));
      final asked = github.asked.length;
      now = now.add(const Duration(minutes: 9));
      await c.read(phoneLinkProvider.notifier).refresh();
      expect(github.asked, hasLength(asked));
      now = now.add(const Duration(minutes: 1));
      await c.read(phoneLinkProvider.notifier).refresh();
      expect(github.asked, hasLength(asked + 1));
      await t.pumpAndSettle();
    });

    testWidgets('a failed check is quiet and waits a day', (t) async {
      await open(t);
      expect(checks(), hasLength(1));
      expect(find.textContaining('새 버전'), findsNothing);
      await t.pumpWidget(const SizedBox());
      await open(t);
      expect(checks(), hasLength(1));
    });
  });

  group('background job', () {
    testWidgets('runs while linked, and the widget follows the app', (t) async {
      github.text(payload());
      final c = await open(t);
      expect(job.calls, isEmpty);
      await c.read(phoneLinkProvider.notifier).link(gistId);
      await t.pumpAndSettle();
      expect(job.calls, ['start']);
      expect(widgetShows!.payload!.encode(), payload());
      await c.read(phoneLinkProvider.notifier).refresh();
      await t.pumpAndSettle();
      expect(job.calls, ['start']);
      github.status(404);
      await c.read(phoneLinkProvider.notifier).refresh();
      await t.pumpAndSettle();
      expect(widgetShows!.problem, PhoneProblem.gone);
      await c.read(phoneLinkProvider.notifier).unlink();
      await t.pumpAndSettle();
      expect(job.calls, ['start', 'stop']);
      expect(widgetShows, isNull);
    });

    testWidgets('unlinking clears the widget before the link', (t) async {
      await linked(payload());
      github.text(payload());
      final c = await open(t);
      final seen = <(bool, bool)>[];
      onWidget = () => seen.add((widgetShows == null, sync().link == null));
      await c.read(phoneLinkProvider.notifier).unlink();
      expect(seen.first, (true, false));
      await t.pumpAndSettle();
      expect(seen.last, (true, true));
    });

    testWidgets('is seen to at each start', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      expect(job.calls, ['start']);
      expect(widgetShows, isNotNull);
    });

    test('one run: etag and wait are shared, the widget is told', () async {
      var updates = 0;
      Future<void> run() => runPhoneJob(
        prefs: prefs,
        client: github.client,
        clock: () => now,
        updateWidget: (sync, _) async {
          updates++;
          final link = sync!.link;
          widgetShows = link == null ? null : sync.content(link);
        },
      );
      await run();
      expect(github.asked, isEmpty, reason: 'not linked');
      expect(updates, 1, reason: 'the widget may still show a former link');
      await linked();
      github.text(payload());
      await run();
      expect(widgetShows!.payload, isNotNull);
      await run();
      expect(github.asked.last.headers['If-None-Match'], '"1"');
      github.status(429, headers: {'retry-after': '600'});
      await run();
      await run();
      expect(github.asked, hasLength(3));
      expect(updates, 5);
      expect(widgetShows!.payload, isNotNull);
    });
  });

  group('what the cards say', () {
    testWidgets('dimmed after 30 minutes', (t) async {
      double opacity() => t
          .widget<Opacity>(find.byKey(const ValueKey('phone-cards-dim')).first)
          .opacity;
      await linked(payload(ago: const Duration(minutes: 30)));
      github.offline();
      final c = await open(t);
      expect(opacity(), 1);
      now = now.add(const Duration(minutes: 1));
      c.invalidate(nowProvider);
      await t.pumpAndSettle();
      expect(find.text('31분 전 갱신'), findsOneWidget);
      expect(opacity(), lessThan(1));
    });

    test('a time still to come is never "just now"', () {
      DateTime at(int minutes) => fixedNow.add(Duration(minutes: minutes));
      expect(phoneUpdatedText(at(4), fixedNow), '방금 갱신');
      expect(phoneIsOld(at(4), fixedNow), isFalse);
      expect(phoneUpdatedText(at(6), fixedNow), '갱신 시각을 알 수 없어요');
      expect(phoneIsOld(at(6), fixedNow), isTrue);
    });

    testWidgets('a passed reset waits for the PC, the value stays', (t) async {
      await linked(payload(ago: const Duration(hours: 1)));
      github.offline();
      now = now.add(const Duration(minutes: 36)); // Codex: 35 min
      await open(t, size: const Size(360, 2400));
      expect(find.text('PC 갱신 대기'), findsOneWidget);
      expect(find.text('87%'), findsWidgets);
    });

    test('states are worded for the phone', () {
      for (final status in SyncStatus.values) {
        for (final values in [true, false]) {
          final s = phoneSnapshot(
            ProviderId.claude,
            SyncEntry(
              status: status,
              fetchedAt: values ? fixedNow : null,
              windows: values ? claudeSnap().windows : const [],
            ),
            uploadedAt: fixedNow,
          );
          final copy = phoneStatusCopy(s, fixedNow);
          if (status == SyncStatus.ok && values) {
            expect(copy, isNull);
            continue;
          }
          expect('$copy', contains('PC'), reason: '$status $values');
        }
      }
    });
  });

  group('Mori', () {
    Mori mori(WidgetTester t) => t.widget(find.byType(Mori));

    /// What the bubble says once typed, for screen readers too.
    Finder says(String text) => find.descendant(
      of: find.byKey(const ValueKey('mori-bubble')),
      matching: find.byWidgetPredicate(
        (w) =>
            w is Semantics &&
            w.properties.liveRegion == true &&
            (w.properties.label ?? '').contains(text),
      ),
    );

    testWidgets('sits above the cards and scrolls with them', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      expect(mori(t).stage, MoriStage.bursting);
      final y = t.getTopLeft(find.byType(Mori)).dy;
      expect(
        t.getBottomLeft(find.byType(Mori)).dy,
        lessThanOrEqualTo(t.getTopLeft(find.byType(ProviderCard).first).dy),
      );
      await t.drag(find.byType(ListView), const Offset(0, -60));
      await t.pumpAndSettle();
      expect(t.getTopLeft(find.byType(Mori)).dy, lessThan(y));
    });

    testWidgets('a tap tells the fullest limit; nothing pets it', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      expect(
        t.getSemantics(find.bySemanticsLabel('모리')),
        isSemantics(label: '모리', isButton: true, hasTapAction: true),
      );
      expect(mori(t).petLine, isNull);
      expect(mori(t).petSound, isNull);
      final sprite = find.descendant(
        of: find.byType(Mori),
        matching: find.byType(Image),
      );
      await t.tap(sprite, buttons: kSecondaryButton);
      await t.pump(const Duration(seconds: 2));
      expect(says(''), findsNothing);
      await t.tap(sprite);
      await t.pump(const Duration(seconds: 2));
      expect(says('Codex 5시간 87% 사용 · 35분 뒤 리셋'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pump(const Duration(seconds: 6));
    });

    testWidgets('a tapped card is told, while Mori is in view', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      await t.tap(find.byType(ProviderCard).first);
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      expect(says('Claude 주간 55% 사용'), findsOneWidget);
      await t.pump(const Duration(seconds: 6));
      await t.drag(find.byType(ListView), const Offset(0, -320));
      await t.pumpAndSettle();
      await t.tap(find.byType(ProviderCard).at(1));
      await t.pump();
      await t.pump(const Duration(seconds: 2));
      expect(says(''), findsNothing);
    });

    testWidgets('old values: a calm face, no numbers', (t) async {
      await linked(payload(ago: const Duration(minutes: 31)));
      github.text(payload(ago: const Duration(minutes: 31)));
      await open(t);
      expect(mori(t).stage, MoriStage.calm);
      expect(mori(t).summary, PhoneMoriState.old.lines.first);
      expect(mori(t).reaction, isNull);
      // Mori is dimmed like the cards, its words are not.
      expect(mori(t).opacity, 0.6);
      t.state<PhoneMoriRow>(find.byType(PhoneMori)).say('…');
      await t.pump();
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      final above = find.ancestor(
        of: find.descendant(
          of: find.byKey(const ValueKey('mori-bubble')),
          matching: find.byType(TailedBubble),
        ),
        matching: find.byType(Opacity),
      );
      for (final o in t.widgetList<Opacity>(above)) {
        expect(o.opacity, 1);
      }
    });

    testWidgets("a service the PC got nothing new of: neither Mori's words nor "
        'its face go by it', (t) async {
      final stale = codexSnap().copyWith(status: SnapshotStatus.stale);
      final snaps = [claudeSnap(fiveHour: 10, week: 5), stale];
      await linked(payload(snaps: snaps));
      github.text(payload(snaps: snaps));
      await open(t);
      expect(mori(t).stage, MoriStage.calm);
      expect(mori(t).summary, startsWith('Claude '));
      await t.pumpWidget(const SizedBox());
      await linked(payload(snaps: [stale]));
      github.text(payload(snaps: [stale]), etag: '"2"');
      await open(t);
      expect(mori(t).stage, MoriStage.calm);
      expect(mori(t).summary, PhoneMoriState.stale.lines.first);
    });

    testWidgets('a limit is not quoted a moment longer than its reset', (
      t,
    ) async {
      // Codex: 35 minutes from fixedNow.
      github.text(payload(ago: const Duration(minutes: -20)));
      await linked(payload(ago: const Duration(minutes: -20)));
      now = fixedNow.add(const Duration(minutes: 34, seconds: 50));
      await open(t);
      expect(mori(t).summary, contains('87%'));
      now = fixedNow.add(const Duration(minutes: 35));
      await t.pump(const Duration(seconds: 10));
      expect(mori(t).summary, PhoneMoriState.waiting.lines.first);
    });

    testWidgets('new values: reacts as on the PC, not to old ones', (t) async {
      await linked(payload(snaps: [claudeSnap(fiveHour: 20, week: 10)]));
      github.text(payload(snaps: [claudeSnap(fiveHour: 85, week: 10)]));
      final c = await open(t);
      expect(MoriLines.rising, contains(mori(t).reaction?.text));
      final id = mori(t).reaction!.id;
      github.text(
        payload(
          snaps: [claudeSnap(fiveHour: 100, week: 10)],
          ago: const Duration(minutes: 40),
        ),
        etag: '"2"',
      );
      now = now.add(const Duration(minutes: 1));
      await c.read(phoneLinkProvider.notifier).refresh();
      await t.pumpAndSettle();
      expect(mori(t).reaction?.id, id);
    });

    testWidgets('now and then a line of its own that fits', (t) async {
      await linked(payload(ago: const Duration(minutes: 40)));
      github.offline();
      await open(t);
      final own = {
        ...PhoneMoriState.offline.lines,
        ...MoriLines.idle,
        ...MoriLines.mutter,
      };
      MoriSay? last;
      for (var i = 0; i < 40; i++) {
        await t.pump(MoriChatter.maxIdle);
        final say = mori(t).say!;
        expect(say.id, isNot(last?.id));
        expect(say.userAsked, isFalse);
        expect(own, contains(say.text));
        expect(phoneMoriSkips, isNot(contains(say.text)));
        expect(phoneMoriSkipsWithoutNumbers, isNot(contains(say.text)));
        last = say;
      }
    });

    testWidgets('is there without a link and after it is gone', (t) async {
      await open(t);
      expect(mori(t).summary, PhoneMoriState.unlinked.lines.first);
      await t.pumpWidget(const SizedBox());
      await linked(payload());
      github.status(404);
      await open(t);
      expect(mori(t).summary, PhoneMoriState.gone.lines.first);
      expect(mori(t).stage, MoriStage.calm);
    });

    testWidgets('holds still when animations are off', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await linked(payload());
      github.text(payload());
      await open(t);
      final sprite = find.descendant(
        of: find.byType(Mori),
        matching: find.byType(Image),
      );
      final at = t.getTopLeft(sprite);
      await t.pump(const Duration(seconds: 30));
      expect(t.getTopLeft(sprite), at);
      expect(t.binding.hasScheduledFrame, isFalse);
      await t.tap(sprite);
      await t.pump();
      expect(says('87% 사용'), findsOneWidget);
      await t.pump(const Duration(seconds: 6));
    });

    for (final width in [360.0, 412.0]) {
      for (final scale in [1.0, 2.0]) {
        testWidgets('a bubble covers no other text: $width at $scale x', (
          t,
        ) async {
          void check(String text, {bool long = false, bool stands = false}) {
            final bubble = find.descendant(
              of: find.byKey(const ValueKey('mori-bubble')),
              matching: find.byType(TailedBubble),
            );
            expect(bubble, findsOneWidget, reason: text);
            final r = t.getRect(bubble);
            expect(r.left, greaterThanOrEqualTo(0));
            expect(r.right, lessThanOrEqualTo(width));
            if (long) expect(r.height, greaterThan(scale * 40));
            final others = find.byWidgetPredicate(
              (w) => w is Text || w is IconButton || w is ProviderCard,
            );
            var seen = 0;
            for (final e in others.evaluate()) {
              if (find
                  .descendant(
                    of: find.byType(Mori),
                    matching: find.byWidget(e.widget),
                  )
                  .evaluate()
                  .isNotEmpty) {
                continue;
              }
              final box = e.renderObject! as RenderBox;
              final o = box.localToGlobal(Offset.zero) & box.size;
              expect(o.overlaps(r), isFalse, reason: '${e.widget} / $text');
              seen++;
            }
            expect(seen, greaterThan(3));
            final sprite = t.getRect(
              find.descendant(
                of: find.byType(Mori),
                matching: find.byType(Image),
              ),
            );
            expect(r.bottom, lessThanOrEqualTo(sprite.top));
            final shape = t.renderObject<RenderTailedBubble>(bubble);
            // Not painted yet in the first frame of fading in.
            if (shape.lastTail == null && !stands) return;
            expect(shape.lastTail!.side, AxisDirection.down);
            expect(
              shape.localToGlobal(Offset(shape.lastTail!.at, 0)).dx,
              inInclusiveRange(sprite.left, sprite.right),
            );
          }

          await prefs.setString(
            phoneUpdateKey,
            jsonEncode({'checkedAt': now.toIso8601String(), 'latest': '9.9.9'}),
          );
          await linked(payload(ago: const Duration(minutes: 50)));
          github.offline();
          await open(t, size: Size(width, 1600), textScale: scale);
          expect(find.textContaining('PC가 꺼져 있거나'), findsOneWidget);
          expect(find.textContaining('새 버전이 있어요'), findsOneWidget);
          final row = t.state<PhoneMoriRow>(find.byType(PhoneMori));
          final lines = [for (final s in PhoneMoriState.values) ...s.lines]
            ..sort((a, b) => b.length - a.length);
          for (final (text, long) in [
            (lines.first, false),
            ('${lines.first}. ${lines[1]}. ${lines[2]}', true),
          ]) {
            row.say(text);
            // While it opens and types, and once it stands.
            for (var i = 0; i < 40; i++) {
              await t.pump(const Duration(milliseconds: 50));
              if (i > 0) check(text);
            }
            check(text, long: long, stands: true);
            await t.pump(const Duration(seconds: 8));
            await t.pump(const Duration(seconds: 1));
            expect(find.byKey(const ValueKey('mori-bubble')), findsNothing);
          }
        });
      }
    }

    testWidgets('one line fits without moving the cards', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      final card = find.byType(ProviderCard).first;
      final y = t.getTopLeft(card).dy;
      t.state<PhoneMoriRow>(find.byType(PhoneMori)).say('리셋됐어요');
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('mori-bubble')), findsOneWidget);
      expect(t.getTopLeft(card).dy, y);
      await t.pump(const Duration(seconds: 6));
    });

    testWidgets('asked for while its room is scrolled off: comes back', (
      t,
    ) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      await t.drag(find.byType(ListView), const Offset(0, -80));
      await t.pumpAndSettle();
      await t.tap(find.byType(ProviderCard).first);
      await t.pump();
      await t.pumpAndSettle();
      final top = t.getTopLeft(find.byType(ListView)).dy;
      expect(
        t.getTopLeft(find.byKey(const ValueKey('mori-bubble'))).dy,
        greaterThanOrEqualTo(top),
      );
      await t.pump(const Duration(seconds: 6));
    });

    test('which state', () {
      SyncPayload p({int ago = 3, List<ProviderSnapshot>? snaps}) =>
          SyncPayload.of(
            snaps ?? [claudeSnap(), codexSnap()],
            uploadedAt: fixedNow.subtract(Duration(minutes: ago)),
          );
      const link = PhoneLinkRecord(gistId, 1);
      PhoneMoriState of(
        SyncPayload? p, [
        PhoneProblem? problem,
        int later = 0,
      ]) => phoneMoriState(
        PhoneLinkState(link: link, payload: p, problem: problem),
        fixedNow.add(Duration(minutes: later)),
      );
      expect(phoneMoriState(const PhoneLinkState(), fixedNow).name, 'unlinked');
      expect(of(null), PhoneMoriState.loading);
      expect(of(p()), PhoneMoriState.current);
      expect(of(p(ago: 30)), PhoneMoriState.current);
      expect(of(p(ago: 31)), PhoneMoriState.old);
      expect(of(p(ago: -20)), PhoneMoriState.old);
      expect(of(p(ago: -20), null, 35), PhoneMoriState.waiting);
      expect(of(p(snaps: [])), PhoneMoriState.empty);
      expect(
        of(p(snaps: [codexSnap().copyWith(status: SnapshotStatus.needsLogin)])),
        PhoneMoriState.empty,
      );
      final stale = codexSnap().copyWith(status: SnapshotStatus.stale);
      expect(of(p(snaps: [stale])), PhoneMoriState.stale);
      expect(of(p(snaps: [stale, claudeSnap()])), PhoneMoriState.current);
      // Codex's reset has passed; its old values are not waited for.
      expect(
        of(p(ago: 0, snaps: [stale, claudeSnap()]), null, 30),
        PhoneMoriState.current,
      );
      for (final problem in PhoneProblem.values) {
        if (problem == PhoneProblem.unsaved) {
          expect(of(p(), problem), PhoneMoriState.current);
          continue;
        }
        expect(of(p(), problem).name, problem.name);
        expect(of(null, problem).name, problem.name);
      }
    });

    test('the lines: short, for the phone, no numbers', () {
      for (final s in PhoneMoriState.values) {
        expect(s.lines.isEmpty, s == PhoneMoriState.current);
        for (final l in s.lines) {
          expect(l.length, lessThanOrEqualTo(32), reason: l);
          expect(l, isNot(matches(RegExp('[0-9%]|새로고침'))));
        }
      }
      // Skipped lines are lines Mori has.
      expect([
        ...MoriLines.idle,
        ...MoriLines.mutter,
      ], containsAll({...phoneMoriSkips, ...phoneMoriSkipsWithoutNumbers}));
    });

    test('a card: only limits whose reset is still ahead', () {
      String line(ProviderSnapshot s, {int later = 0}) => phoneCardLine(
        s,
        fixedNow.add(Duration(minutes: later)),
        uploadedAt: fixedNow,
      );
      expect(line(codexSnap()), 'Codex 5시간 87% 사용 · 35분 뒤 리셋');
      // 5h (87 %) has passed at 35 min, and the rest is old after 30.
      expect(line(codexSnap(), later: 36), contains('31% 사용 · 이전 값'));
      final five = codexSnap().copyWith(windows: [codexSnap().windows.first]);
      expect(line(five, later: 36), 'Codex 리셋 시각이 지났어요 · PC 갱신 대기');
      expect(
        line(five.copyWith(status: SnapshotStatus.needsLogin, windows: [])),
        'Codex · PC 로그인이 필요해요',
      );
    });
  });

  group('settings', () {
    testWidgets('theme and used / remaining are kept', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      await t.tap(find.byTooltip('설정'));
      await t.pumpAndSettle();
      await t.tap(find.text('다크'));
      await t.tap(find.text('남은 양'));
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('58%'), findsWidgets);
      expect(
        Theme.of(t.element(find.byType(PhoneDashboard))).brightness,
        Brightness.dark,
      );
      final saved = PhoneSettings.read(prefs);
      expect(saved.themeMode, ThemeMode.dark);
      expect(saved.showRemaining, isTrue);
    });

    testWidgets('the widgets: the period to start with, and no usage on the '
        'lock screen', (t) async {
      await linked(payload());
      github.text(payload());
      await open(t);
      await t.tap(find.byTooltip('설정'));
      await t.pumpAndSettle();
      expect(PhoneSettings.read(prefs).hideOnLockScreen, isFalse);
      var drawn = 0;
      onWidget = () => drawn++;
      await t.tap(find.text('주간'));
      await t.pumpAndSettle();
      expect(PhoneSettings.read(prefs).widgetPeriod, WidgetPeriod.weekly);
      final hide = find.text('잠금화면에서 사용량 숨기기');
      await t.ensureVisible(hide);
      await t.tap(hide);
      await t.pumpAndSettle();
      expect(PhoneSettings.read(prefs).hideOnLockScreen, isTrue);
      expect(drawn, 2);
      await t.tap(find.byType(Switch));
      await t.pumpAndSettle();
      expect(PhoneSettings.read(prefs).hideOnLockScreen, isFalse);
    });

    testWidgets('review 0.4.1 #4: the widget is drawn once hiding is saved, '
        'and what is not saved is taken back', (t) async {
      final slow = _SlowPrefs(prefs);
      final c = await open(t, store: slow);
      final settings = c.read(phoneSettingsProvider.notifier);
      final seen = <bool>[];
      onWidget = () => seen.add(PhoneSettings.read(prefs).hideOnLockScreen);
      final written = Completer<void>();
      slow.beforeWrite = () => written.future;
      unawaited(settings.update((s) => s.copyWith(hideOnLockScreen: true)));
      await t.pumpAndSettle();
      expect(c.read(phoneSettingsProvider).hideOnLockScreen, isTrue);
      expect(seen, isEmpty);
      written.complete();
      await t.pumpAndSettle();
      expect(seen, [true]);
      slow.full = true;
      await settings.update((s) => s.copyWith(hideOnLockScreen: false));
      await t.pumpAndSettle();
      expect(c.read(phoneSettingsProvider).hideOnLockScreen, isTrue);
      expect(seen, everyElement(isTrue));
    });

    test('unreadable settings are the defaults', () async {
      await prefs.setString(phoneSettingsKey, '{{{');
      expect(PhoneSettings.read(prefs).themeMode, ThemeMode.system);
      await prefs.setString(phoneSettingsKey, '{"themeMode":3}');
      expect(PhoneSettings.read(prefs).showRemaining, isFalse);
    });
  });

  group('layout', () {
    testWidgets('large text: the ring keeps its number on one line', (t) async {
      await linked();
      github.text(payload());
      await open(t, textScale: 2);
      final number = find.descendant(
        of: find.byType(UsageRing).first,
        matching: find.text('42%'),
      );
      final p = t.renderObject<RenderParagraph>(
        find.descendant(of: number, matching: find.byType(RichText)),
      );
      expect(p.size.height, lessThan(p.size.width));
    });

    final states = {
      'cards': [claudeSnap(), codexSnap(), agySnap(), ocSnap()],
      'trouble': [
        claudeSnap(status: SnapshotStatus.stale),
        ProviderSnapshot(
          provider: ProviderId.codex,
          windows: const [],
          fetchedAt: fixedNow,
          status: SnapshotStatus.needsLogin,
        ),
        ProviderSnapshot(
          provider: ProviderId.antigravity,
          windows: const [],
          fetchedAt: fixedNow,
          status: SnapshotStatus.notInstalled,
        ),
      ],
    };

    Future<void> capture(WidgetTester t, String name) async {
      if (!realFonts) return;
      await t.runAsync(() async {
        for (final e in find.byType(Image).evaluate()) {
          await precacheImage((e.widget as Image).image, e);
        }
      });
      await t.pumpAndSettle();
      final boundary =
          shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final f = File('../dist/shots/v040_phone_$name.png');
        await f.parent.create(recursive: true);
        await f.writeAsBytes(png!.buffer.asUint8List());
      });
    }

    for (final size in const [Size(360, 800), Size(412, 915)]) {
      for (final theme in [ThemeMode.light, ThemeMode.dark]) {
        for (final scale in [1.0, 2.0]) {
          final tag =
              '${size.width.toInt()}_${theme.name}${scale == 1 ? '' : '_large'}';
          testWidgets('every screen at $tag', (t) async {
            await PhoneSettings(themeMode: theme).write(prefs);
            await open(t, size: size, textScale: scale);
            expect(t.takeException(), isNull);
            await capture(t, 'link_$tag');
            for (final e in states.entries) {
              await t.pumpWidget(const SizedBox());
              await linked();
              github.text(payload(snaps: e.value));
              await open(t, size: size, textScale: scale);
              expect(t.takeException(), isNull);
              await capture(t, '${e.key}_$tag');
              await t.tap(find.byType(ProviderCard).first);
              await t.pump();
              await t.pump(const Duration(seconds: 2));
              expect(t.takeException(), isNull);
              await capture(t, 'mori_${e.key}_$tag');
              await t.drag(find.byType(ListView), const Offset(0, -900));
              await t.pumpAndSettle();
              await t.drag(find.byType(ListView), const Offset(0, -3000));
              await t.pumpAndSettle();
              expect(t.takeException(), isNull);
            }
            await capture(t, 'trouble_end_$tag');
            await t.pumpWidget(const SizedBox());
            await linked();
            github.status(404);
            await open(t, size: size, textScale: scale);
            expect(t.takeException(), isNull);
            await capture(t, 'gone_$tag');
            await t.tap(find.byTooltip('설정'));
            await t.pumpAndSettle();
            expect(t.takeException(), isNull);
            await capture(t, 'settings_$tag');
            await t.pumpWidget(const SizedBox());
            await linked(payload(ago: const Duration(minutes: 50)));
            github.offline();
            await open(t, size: size, textScale: scale);
            expect(t.takeException(), isNull);
            await capture(t, 'old_offline_$tag');
            await t.tap(
              find.descendant(
                of: find.byType(Mori),
                matching: find.byType(Image),
              ),
            );
            await t.pump(const Duration(seconds: 2));
            expect(t.takeException(), isNull);
            await capture(t, 'mori_offline_$tag');
          });
        }
      }
    }
  });

  test('the phone entry reaches no Windows-only code', () {
    // Every library reachable from lib/main_mobile.dart, through packages
    // too (Flutter's own aside).
    final config = jsonDecode(
      File('.dart_tool/package_config.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final base = File('.dart_tool/package_config.json').absolute.uri;
    final roots = {
      for (final p in config['packages'] as List)
        (p as Map)['name'] as String: base
            .resolve('${p['rootUri']}/')
            .resolve('${p['packageUri'] ?? ''}'),
    };
    final seen = <Uri>{};
    final packages = <String>{};
    final direct = <String>{};
    void visit(Uri file) {
      if (!seen.add(file)) return;
      final text = File.fromUri(file).readAsStringSync();
      for (final directive in RegExp(
        r'^\s*(?:import|export|part)\s[^;]*;',
        multiLine: true,
      ).allMatches(text)) {
        // Each URI, those of conditional imports too.
        for (final m in RegExp(
          "[\"']([^\"']+)[\"']",
        ).allMatches(directive[0]!)) {
          final uri = Uri.parse(m[1]!);
          if (uri.scheme == 'dart') continue;
          if (uri.scheme != 'package') {
            final to = file.resolveUri(uri);
            if (File.fromUri(to).existsSync()) visit(to);
            continue;
          }
          final name = uri.pathSegments.first;
          packages.add(name);
          if (file.path.contains('/app/lib/')) direct.add(name);
          if (name == 'flutter' || !roots.containsKey(name)) continue;
          visit(roots[name]!.resolve(uri.pathSegments.skip(1).join('/')));
        }
      }
    }

    visit(File('lib/main_mobile.dart').absolute.uri);
    final own = seen.where((u) => u.path.contains('/app/lib/'));
    expect(own.length, greaterThan(10));
    expect(own.where((u) => u.path.contains('/desktop/')), isEmpty);
    // What the app itself uses there, whole: a new package is looked at
    // whatever its name, and a directive not read here is noticed.
    expect(direct, {
      'flutter',
      'flutter_riverpod',
      'home_widget',
      'http',
      'material_ui',
      'package_info_plus',
      'shared_preferences',
      'tokmori_core',
      'workmanager',
    });
    expect(
      packages.intersection({
        'window_manager',
        'tray_manager',
        'nativeapi',
        'cnativeapi',
        'local_notifier',
      }),
      isEmpty,
    );
  });
}
